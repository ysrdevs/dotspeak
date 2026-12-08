"""Export-friendly PyTorch re-statements of Cohere Transcribe 2 Nano.

Three modules, each built from the weights of the transformers model
(CohereAsrV2ForConditionalGeneration, float32):

  Frontend     audio samples            -> normalised log-mel features + frame mask
  Encoder      features + frame mask    -> cross-attention keys/values + additive mask
  DecoderStep  one token + position     -> next token id + log-probability
               (self-attention cache held in two state buffers)

All shapes are fixed. No control flow depends on data.
"""

import math

import torch
import torch.nn as nn
import torch.nn.functional as F

SAMPLE_RATE = 16000
N_FFT = 512
WIN_LENGTH = 400
HOP_LENGTH = 160
N_MELS = 128
PREEMPHASIS = 0.97
LOG_GUARD = 2.0**-24
NORM_EPS = 1e-5
MAX_SECONDS = 35
MAX_SAMPLES = MAX_SECONDS * SAMPLE_RATE  # 560000
MAX_FRAMES = MAX_SAMPLES // HOP_LENGTH + 1  # 3501 (the last one is never valid)
MAX_DECODER_TOKENS = 512
MASK_VALUE = -1.0e4  # additive attention mask for float16


def encoder_frames(mel_frames: int) -> int:
    n = mel_frames
    for _ in range(3):
        n = (n - 1) // 2 + 1
    return n


MAX_ENCODER_FRAMES = encoder_frames(MAX_FRAMES)  # 438


def rms_norm(x: torch.Tensor, weight: torch.Tensor, eps: float, safe: bool) -> torch.Tensor:
    """RMSNorm over the last axis.

    safe=True divides by the largest magnitude first so that the squares stay
    inside float16 range; the result is the same up to the (tiny) eps.
    """
    if safe:
        scale = x.abs().amax(dim=-1, keepdim=True).clamp(min=1e-4)
        y = x / scale
        return weight * (y * torch.rsqrt(y.pow(2).mean(-1, keepdim=True) + 1e-7))
    return weight * (x * torch.rsqrt(x.pow(2).mean(-1, keepdim=True) + eps))


def rotate_half(x: torch.Tensor) -> torch.Tensor:
    half = x.shape[-1] // 2
    return torch.cat((-x[..., half:], x[..., :half]), dim=-1)


def rope_table(head_dim: int, length: int, theta: float) -> tuple[torch.Tensor, torch.Tensor]:
    inv_freq = 1.0 / (theta ** (torch.arange(0, head_dim, 2, dtype=torch.float32) / head_dim))
    freqs = torch.arange(length, dtype=torch.float32)[:, None] * inv_freq[None, :]
    emb = torch.cat((freqs, freqs), dim=-1)
    return emb.cos(), emb.sin()


class Frontend(nn.Module):
    """Pre-emphasis, STFT power, slaney mel, log, per-feature normalisation.

    The caller adds the dither noise (1e-5 * N(0,1)) to the valid samples
    before calling; everything else of the original feature extractor is here.
    """

    def __init__(self, mel_filters: torch.Tensor, max_samples: int = MAX_SAMPLES):
        super().__init__()
        self.max_samples = max_samples
        self.max_frames = max_samples // HOP_LENGTH + 1
        window = torch.hann_window(WIN_LENGTH, periodic=False, dtype=torch.float64)
        left = (N_FFT - WIN_LENGTH) // 2
        window = F.pad(window, (left, N_FFT - WIN_LENGTH - left))
        n = torch.arange(N_FFT, dtype=torch.float64)[None, :]
        k = torch.arange(N_FFT // 2 + 1, dtype=torch.float64)[:, None]
        angle = 2.0 * math.pi * k * n / N_FFT
        real = torch.cos(angle) * window
        imag = -torch.sin(angle) * window
        self.register_buffer("dft", torch.cat([real, imag], dim=0)[:, None, :].float())  # (514, 1, 512)
        self.register_buffer("mel", mel_filters.float().contiguous())  # (128, 257)
        self.register_buffer("sample_index", torch.arange(max_samples, dtype=torch.int32))
        self.register_buffer("frame_index", torch.arange(self.max_frames, dtype=torch.int32))

    def forward(self, audio: torch.Tensor, audio_length: torch.Tensor):
        # audio (1, max_samples) float32; audio_length (1,) int32
        valid = (self.sample_index < audio_length).to(audio.dtype)[None, :]
        x = audio * valid
        previous = torch.cat([torch.zeros_like(x[:, :1]), x[:, :-1]], dim=1)
        x = (x - PREEMPHASIS * previous) * valid
        x = F.pad(x[:, None, :], (N_FFT // 2, N_FFT // 2))
        spec = F.conv1d(x, self.dft, stride=HOP_LENGTH)  # (1, 514, frames)
        bins = N_FFT // 2 + 1
        power = spec[:, :bins] * spec[:, :bins] + spec[:, bins:] * spec[:, bins:]
        logmel = torch.log(torch.matmul(self.mel, power) + LOG_GUARD).transpose(1, 2)  # (1, frames, 128)

        frames = torch.floor_divide(audio_length, HOP_LENGTH)
        mask = (self.frame_index < frames).to(audio.dtype)[None, :]  # (1, frames)
        m = mask[:, :, None]
        count = frames.to(audio.dtype).reshape(1, 1, 1)
        masked = logmel * m
        mean = masked.sum(dim=1, keepdim=True) / count
        variance = ((masked - mean).pow(2) * m).sum(dim=1, keepdim=True) / (count - 1.0)
        features = (logmel - mean) / (torch.sqrt(variance) + NORM_EPS) * m
        return features, mask


class Encoder(nn.Module):
    """Conformer encoder, the projection to the decoder width and the
    cross-attention key/value projections of every decoder layer."""

    def __init__(self, model, max_frames: int = MAX_FRAMES, safe_norm: bool = True):
        super().__init__()
        enc = model.model.encoder
        cfg = enc.config
        self.enc = enc
        self.projector = model.model.multi_modal_projector
        self.decoder_layers = model.model.decoder.layers
        self.eps = cfg.rms_norm_eps
        self.dec_eps = model.model.decoder.config.rms_norm_eps
        self.safe = safe_norm
        self.heads = cfg.num_attention_heads
        self.head_dim = cfg.head_dim
        self.dec_heads = model.model.decoder.config.num_attention_heads
        self.dec_head_dim = model.model.decoder.config.head_dim
        self.frames = encoder_frames(max_frames)
        cos, sin = rope_table(self.head_dim, self.frames, cfg.rope_parameters["rope_theta"])
        self.register_buffer("cos", cos[None, None])  # (1, 1, T, head_dim)
        self.register_buffer("sin", sin[None, None])

    def norm(self, x, module):
        return rms_norm(x, module.weight, self.eps, self.safe)

    def subsample(self, features, mask):
        # features (1, F, 128), mask (1, F) of ones and zeros
        x = (features * mask[:, :, None])[:, None]  # (1, 1, F, 128)
        for layer in self.enc.subsampler.layers:
            x = layer(x)
            if isinstance(layer, nn.Conv2d) and layer.stride != (1, 1):
                mask = mask[:, ::2]
            if isinstance(layer, nn.Conv2d):
                x = x * mask[:, None, :, None]
        x = x.transpose(1, 2).reshape(1, x.shape[2], -1)
        return self.enc.subsampler.linear(x), mask

    def attention(self, x, attn, add_mask):
        t = x.shape[1]
        q = attn.q_proj(x).view(1, t, self.heads, self.head_dim)
        k = attn.k_proj(x).view(1, t, self.heads, self.head_dim)
        v = attn.v_proj(x).view(1, t, self.heads, self.head_dim).transpose(1, 2)
        q = self.norm(q, attn.q_norm).transpose(1, 2)
        k = self.norm(k, attn.k_norm).transpose(1, 2)
        q = q * self.cos + rotate_half(q) * self.sin
        k = k * self.cos + rotate_half(k) * self.sin
        scores = torch.matmul(q, k.transpose(2, 3)) * attn.scaling + add_mask
        out = torch.matmul(torch.softmax(scores, dim=-1), v)
        return attn.o_proj(out.transpose(1, 2).reshape(1, t, -1))

    def conv_module(self, x, conv, mask):
        x = conv.pointwise_conv1(x.transpose(1, 2))
        a, b = x.chunk(2, dim=1)
        x = a * torch.sigmoid(b) * mask[:, None, :]
        x = conv.pointwise_conv2(conv.activation(conv.norm(conv.depthwise_conv(x))))
        return x.transpose(1, 2)

    def forward(self, input_features: torch.Tensor, feature_mask: torch.Tensor):
        x, mask = self.subsample(input_features, feature_mask)  # (1, T, H), (1, T)
        add_mask = (1.0 - mask)[:, None, None, :] * MASK_VALUE  # (1, 1, 1, T)
        for block in self.enc.layers:
            x = x + 0.5 * block.feed_forward1(self.norm(x, block.norm_feed_forward1))
            x = x + self.attention(self.norm(x, block.norm_self_att), block.self_attn, add_mask)
            x = x + self.conv_module(self.norm(x, block.norm_conv), block.conv, mask)
            x = x + 0.5 * block.feed_forward2(self.norm(x, block.norm_feed_forward2))
        x = self.projector(self.norm(x, self.enc.out_norm))  # (1, T, 1024)

        t = x.shape[1]
        keys, values = [], []
        for layer in self.decoder_layers:
            attn = layer.encoder_attn
            k = attn.k_proj(x).view(1, t, self.dec_heads, self.dec_head_dim)
            k = rms_norm(k, attn.k_norm.weight, self.dec_eps, self.safe).transpose(1, 2)
            v = attn.v_proj(x).view(1, t, self.dec_heads, self.dec_head_dim).transpose(1, 2)
            keys.append(k)
            values.append(v)
        cross_k = torch.cat(keys, dim=0)  # (layers, heads, T, head_dim)
        cross_v = torch.cat(values, dim=0)
        return cross_k, cross_v, add_mask


class DecoderStep(nn.Module):
    """One greedy decoding step. The self-attention keys and values of every
    position seen so far live in per-layer buffers self_k{i} and self_v{i}; the
    step writes row `position` and reads rows 0..position."""

    def __init__(self, model, max_tokens: int = MAX_DECODER_TOKENS, safe_norm: bool = True, stateful: bool = True):
        super().__init__()
        dec = model.model.decoder
        cfg = dec.config
        self.dec = dec
        self.proj_out = model.proj_out
        self.eps = cfg.rms_norm_eps
        self.safe = safe_norm
        self.stateful = stateful
        self.layers = cfg.num_hidden_layers
        self.heads = cfg.num_attention_heads
        self.kv_heads = cfg.num_key_value_heads
        self.groups = self.heads // self.kv_heads
        self.head_dim = cfg.head_dim
        self.max_tokens = max_tokens
        cos, sin = rope_table(self.head_dim, max_tokens, cfg.rope_parameters["rope_theta"])
        self.register_buffer("cos", cos)  # (max_tokens, head_dim)
        self.register_buffer("sin", sin)
        self.register_buffer("index", torch.arange(max_tokens, dtype=torch.int32))
        if stateful:
            shape = (1, self.kv_heads, max_tokens, self.head_dim)
            for i in range(self.layers):
                self.register_buffer(f"self_k{i}", torch.zeros(shape))
                self.register_buffer(f"self_v{i}", torch.zeros(shape))

    def norm(self, x, module):
        return rms_norm(x, module.weight, self.eps, self.safe)

    def run(self, token, position, cross_k, cross_v, cross_mask, cache_k, cache_v):
        x = self.dec.embed_tokens(token)  # (1, 1, H)
        cos = self.cos[position][None, None]  # (1, 1, 1, head_dim)
        sin = self.sin[position][None, None]
        write = (self.index == position).to(x.dtype)[None, None, :, None]  # (1, 1, L, 1)
        keep = 1.0 - write
        self_mask = (self.index > position).to(x.dtype)[None, None, None, :] * MASK_VALUE  # (1, 1, 1, L)

        new_k, new_v = [], []
        for i, layer in enumerate(self.dec.layers):
            attn = layer.self_attn
            h = self.norm(x, layer.input_layernorm)
            q = self.norm(attn.q_proj(h).view(1, 1, self.heads, self.head_dim), attn.q_norm).transpose(1, 2)
            k = self.norm(attn.k_proj(h).view(1, 1, self.kv_heads, self.head_dim), attn.k_norm).transpose(1, 2)
            v = attn.v_proj(h).view(1, 1, self.kv_heads, self.head_dim).transpose(1, 2)
            q = q * cos + rotate_half(q) * sin  # (1, heads, 1, d)
            k = k * cos + rotate_half(k) * sin  # (1, kv_heads, 1, d)
            if self.stateful:
                layer_k = getattr(self, f"self_k{i}")  # (1, kv_heads, L, d)
                layer_v = getattr(self, f"self_v{i}")
                layer_k.mul_(keep).add_(k * write)
                layer_v.mul_(keep).add_(v * write)
            else:
                layer_k = cache_k[i : i + 1] * keep + k * write
                layer_v = cache_v[i : i + 1] * keep + v * write
                new_k.append(layer_k)
                new_v.append(layer_v)
            q = q.reshape(1, self.kv_heads, self.groups, self.head_dim)
            scores = torch.matmul(q, layer_k.transpose(2, 3)) * attn.scaling + self_mask
            out = torch.matmul(torch.softmax(scores, dim=-1), layer_v)  # (1, kv_heads, groups, d)
            x = x + attn.o_proj(out.reshape(1, 1, self.heads * self.head_dim))

            attn = layer.encoder_attn
            h = self.norm(x, layer.post_attention_layernorm)
            q = self.norm(attn.q_proj(h).view(1, 1, self.heads, self.head_dim), attn.q_norm).transpose(1, 2)
            scores = torch.matmul(q, cross_k[i : i + 1].transpose(2, 3)) * attn.scaling + cross_mask
            out = torch.matmul(torch.softmax(scores, dim=-1), cross_v[i : i + 1])  # (1, heads, 1, d)
            x = x + attn.o_proj(out.transpose(1, 2).reshape(1, 1, self.heads * self.head_dim))

            x = x + layer.mlp(self.norm(x, layer.final_layernorm))

        logits = self.proj_out(self.norm(x, self.dec.norm))[:, 0]  # (1, vocab)
        logprobs = torch.log_softmax(logits.float(), dim=-1)
        next_logprob, next_token = torch.max(logprobs, dim=-1)
        if self.stateful:
            return next_token.to(torch.int32), next_logprob
        return next_token.to(torch.int32), next_logprob, torch.cat(new_k, dim=0), torch.cat(new_v, dim=0)

    def forward(self, token, position, cross_k, cross_v, cross_mask, cache_k=None, cache_v=None):
        # token (1, 1) int32, position (1,) int32
        # stateless form: cache_k, cache_v (layers, kv_heads, L, d) in, updated copies out
        return self.run(token, position, cross_k, cross_v, cross_mask, cache_k, cache_v)
