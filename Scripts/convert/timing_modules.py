"""The word timestamp (CTC) head of Cohere Transcribe 2 as one fixed-shape
torch module, built like the ones in nano_modules.py.

  Timing   features + frame mask -> log-probabilities of the CTC classes for
           every encoder frame (80 ms)

The head reads the encoder after block `word_timestamp_layer` (8 in both
models), before the encoder's final norm. Encoder.mlmodelc does not give that
state out, so Timing runs the subsampler and blocks 0...8 again and then the
head: a third of Nano's encoder, a fifth of the 2B model's.

The head's scores are large: up to 5500 in Nano's test clips and past 70000 in
the 2B model's, more than float16 can hold (65504). The original keeps the head
in float32 whatever the rest runs in, and so does export_timing.py.
"""

import torch
import torch.nn.functional as F

import nano_modules as nm


class Timing(nm.Encoder):
    def __init__(self, model, max_frames: int = nm.MAX_FRAMES, safe_norm: bool = True):
        super().__init__(model, max_frames, safe_norm)
        head = model.alignment_head
        self.blocks = head.config.word_timestamp_layer + 1
        conv = head.word_timestamp_head[str(head.config.word_timestamp_layer)]  # Conv1d, kernel 1
        self.classes = conv.out_channels
        self.register_buffer("head_weight", conv.weight.detach()[:, :, 0].clone())  # (classes, hidden)
        self.register_buffer("head_bias", conv.bias.detach().clone())

    def forward(self, input_features: torch.Tensor, feature_mask: torch.Tensor):
        x, mask = self.subsample(input_features, feature_mask)  # (1, T, H), (1, T)
        add_mask = (1.0 - mask)[:, None, None, :] * nm.MASK_VALUE
        for block in self.enc.layers[: self.blocks]:
            x = x + 0.5 * block.feed_forward1(self.norm(x, block.norm_feed_forward1))
            x = x + self.attention(self.norm(x, block.norm_self_att), block.self_attn, add_mask)
            x = x + self.conv_module(self.norm(x, block.norm_conv), block.conv, mask)
            x = x + 0.5 * block.feed_forward2(self.norm(x, block.norm_feed_forward2))
        logits = F.linear(x, self.head_weight, self.head_bias)  # (1, T, classes)
        # log-softmax written out: softmax followed by log would give -inf for
        # the classes whose probability is too small to hold.
        z = logits - logits.amax(dim=-1, keepdim=True)
        return z - torch.log(torch.exp(z).sum(dim=-1, keepdim=True))
