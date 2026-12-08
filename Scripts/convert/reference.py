"""Transcribe a WAV file with the Core ML models of Cohere Transcribe 2
(Nano, or the 2B model with --model 2b).

Needs only numpy and coremltools, plus the files written by the export:
Frontend.mlmodelc, Encoder.mlmodelc, Decoder.mlmodelc, spec.json, vocab.json.

  python reference.py clip.wav
  python reference.py clip.wav --language en --mode clean --units CPU_AND_GPU
  python reference.py clip.wav --model 2b --encoder Encoder8 --decoder Decoder8

The WAV must be 16-bit PCM at 16 kHz (mono, or it is averaged to mono).
Greedy decoding, one chunk at a time.
"""

import argparse
import json
import math
import time
import unicodedata
import wave
from pathlib import Path

import coremltools as ct
import numpy as np

FOLDERS = {"nano": "transcribe2-nano", "2b": "transcribe2"}


def models_folder(model="nano"):
    return Path(__file__).resolve().parents[2] / "models" / FOLDERS[model]


DEFAULT_MODELS = models_folder("nano")


# ---------------------------------------------------------------- audio

def read_wav(path, sample_rate=16000):
    with wave.open(str(path), "rb") as f:
        if f.getframerate() != sample_rate or f.getsampwidth() != 2:
            raise ValueError("expected 16-bit PCM at 16 kHz")
        data = np.frombuffer(f.readframes(f.getnframes()), dtype="<i2")
        channels = f.getnchannels()
    audio = data.astype(np.float32) / 32768.0
    if channels > 1:
        audio = audio.reshape(-1, channels).mean(axis=1)
    return audio


def split_long_audio(audio, spec):
    """Chunks of at most max_samples. Audio up to max_samples is one chunk.
    Longer audio is cut at the quietest 0.1 s window among the last 5 s of
    each 35 s stretch. No overlap between chunks."""
    c = spec["chunking"]
    chunk, search, window = c["max_samples"], c["search_samples"], c["energy_window_samples"]
    total = len(audio)
    if total <= chunk:
        return [audio]
    chunks = []
    start = 0
    while start < total:
        if start + chunk >= total:
            chunks.append(audio[start:total])
            break
        lo, hi = start + chunk - search, start + chunk
        best, cut = float("inf"), lo
        for i in range(0, (hi - lo) - window, window):
            w = audio[lo + i : lo + i + window]
            energy = float(np.sqrt(np.mean(w * w)))
            if energy < best:
                best, cut = energy, lo + i
        cut = max(start + 1, min(cut, total))
        chunks.append(audio[start:cut])
        start = cut
    return chunks


def dither_noise(seed, n):
    """Standard normal noise equal to torch.randn(n) from a CPU generator seeded
    with `seed` (MT19937, 24-bit uniforms, Box-Muller in blocks of 16).
    The original seeds it with the number of samples. Any N(0,1) source works
    for the model; this one reproduces the original features."""
    rs = np.random.RandomState(seed)

    def uniform(count):
        raw = rs.randint(0, 1 << 32, size=count, dtype=np.uint32)  # raw MT19937 outputs
        return (raw & 0xFFFFFF).astype(np.float32) * np.float32(2.0**-24)

    def box_muller(block):  # (rows, 16)
        u1 = np.float32(1.0) - block[:, :8]
        u2 = block[:, 8:]
        radius = np.sqrt(np.float32(-2.0) * np.log(u1))
        theta = (2.0 * math.pi * u2.astype(np.float64)).astype(np.float32)
        return np.concatenate([radius * np.cos(theta), radius * np.sin(theta)], axis=1)

    data = uniform(n)
    full = (n // 16) * 16
    data[:full] = box_muller(data[:full].reshape(-1, 16)).reshape(-1)
    if n % 16:
        data[n - 16 :] = box_muller(uniform(16).reshape(1, 16)).reshape(-1)
    return data


def mel_filter_bank(sample_rate=16000, n_fft=512, n_mels=128):
    """Slaney mel scale, slaney area normalisation, 0 Hz to Nyquist. (n_mels, n_fft/2+1)"""

    def hz_to_mel(f):
        f = np.asarray(f, dtype=np.float64)
        return np.where(f >= 1000.0, 15.0 + np.log(np.maximum(f, 1e-10) / 1000.0) * (27.0 / np.log(6.4)), 3.0 * f / 200.0)

    def mel_to_hz(m):
        m = np.asarray(m, dtype=np.float64)
        return np.where(m >= 15.0, 1000.0 * np.exp(np.log(6.4) / 27.0 * (m - 15.0)), 200.0 * m / 3.0)

    freqs = np.linspace(0, sample_rate / 2, n_fft // 2 + 1)
    edges = mel_to_hz(np.linspace(hz_to_mel(0.0), hz_to_mel(sample_rate / 2), n_mels + 2))
    lower = (freqs[None, :] - edges[:-2, None]) / (edges[1:-1] - edges[:-2])[:, None]
    upper = (edges[2:, None] - freqs[None, :]) / (edges[2:] - edges[1:-1])[:, None]
    bank = np.maximum(0.0, np.minimum(lower, upper))
    bank *= (2.0 / (edges[2:] - edges[:-2]))[:, None]
    return bank.astype(np.float32)


def log_mel_numpy(samples, spec):
    """What Frontend.mlmodelc computes, in numpy. `samples` already has dither.
    Returns (input_features (1, max_frames, 128), feature_mask (1, max_frames))."""
    m = spec["mel"]
    n = len(samples)
    x = np.concatenate([samples[:1], samples[1:] - np.float32(m["preemphasis"]) * samples[:-1]])
    x = np.pad(x, (m["n_fft"] // 2, m["n_fft"] // 2))
    frames = 1 + n // m["hop_length"]
    left = (m["n_fft"] - m["win_length"]) // 2
    window = np.zeros(m["n_fft"], dtype=np.float32)
    k = np.arange(m["win_length"])
    window[left : left + m["win_length"]] = 0.5 - 0.5 * np.cos(2.0 * np.pi * k / (m["win_length"] - 1))
    index = np.arange(m["n_fft"])[None, :] + m["hop_length"] * np.arange(frames)[:, None]
    power = (np.abs(np.fft.rfft(x[index] * window, axis=1)) ** 2).astype(np.float32)
    logmel = np.log(power @ mel_filter_bank(m["sample_rate"], m["n_fft"], m["n_mels"]).T + np.float32(m["log_guard"]))
    valid = n // m["hop_length"]  # the last STFT frame is not used
    v = logmel[:valid]
    mean = v.sum(axis=0) / valid
    std = np.sqrt(((v - mean) ** 2).sum(axis=0) / (valid - 1))
    features = np.zeros((1, m["max_frames"], m["n_mels"]), dtype=np.float32)
    features[0, :valid] = (v - mean) / (std + np.float32(m["normalize_eps"]))
    mask = np.zeros((1, m["max_frames"]), dtype=np.float32)
    mask[0, :valid] = 1.0
    return features, mask


# ---------------------------------------------------------------- text

def detokenize(ids, vocab, spec):
    t = spec["tokenizer"]
    first_byte, last_byte = t["byte_token_first_id"], t["byte_token_first_id"] + 255
    data = bytearray()
    for i in ids:
        if i <= t["last_special_id"]:
            continue
        if first_byte <= i <= last_byte:
            data.append(i - first_byte)
        else:
            data += vocab[i].replace(t["space_marker"], " ").encode("utf-8")
    return data.decode("utf-8", errors="replace").strip()


def is_cjk_text(text):
    def cjk(ch):
        c = ord(ch)
        return (
            0x4E00 <= c <= 0x9FFF or 0x3400 <= c <= 0x4DBF or 0x20000 <= c <= 0x2A6DF or 0x2A700 <= c <= 0x2B73F
            or 0x2B740 <= c <= 0x2B81F or 0x2B820 <= c <= 0x2CEAF or 0xF900 <= c <= 0xFAFF or 0x2F800 <= c <= 0x2FA1F
            or 0x3040 <= c <= 0x30FF or 0x31F0 <= c <= 0x31FF or 0xFF66 <= c <= 0xFF9F
        )

    letters = [ch for ch in text if unicodedata.category(ch).startswith("L")]
    return 2 * sum(cjk(ch) for ch in letters) > len(letters)


def join_chunks(texts, language):
    parts = [t.strip() for t in texts if t.strip()]
    if language in ("ja", "zh") or (language is None and is_cjk_text("".join(parts))):
        return "".join(parts)
    return " ".join(parts)


# ---------------------------------------------------------------- models

class Transcriber:
    def __init__(self, models=DEFAULT_MODELS, units="CPU_AND_GPU", decoder_units=None, numpy_mel=False,
                 encoder="Encoder", decoder="Decoder"):
        models = Path(models)
        self.spec = json.loads((models / "spec.json").read_text())
        self.vocab = json.loads((models / "vocab.json").read_text())
        self.numpy_mel = numpy_mel
        self.load_seconds = {}
        self.frontend = None if numpy_mel else self._load(models, "Frontend", "CPU_ONLY")
        self.encoder = self._load(models, encoder, units)
        self.decoder = self._load(models, decoder, decoder_units or units)
        # coremltools releases input arrays from a background thread some time
        # after predict() returns; holding on to them here keeps that harmless.
        # Not needed in Swift.
        self._inputs = []

    def _load(self, models, name, units):
        start = time.perf_counter()
        model = ct.models.CompiledMLModel(str(models / f"{name}.mlmodelc"), compute_units=getattr(ct.ComputeUnit, units))
        self.load_seconds[name] = time.perf_counter() - start
        return model

    def _predict(self, model, inputs, state=None):
        inputs = {name: value.view() for name, value in inputs.items()}
        self._inputs.append(inputs)
        if len(self._inputs) > 1024:
            del self._inputs[:512]
        return model.predict(inputs, state) if state is not None else model.predict(inputs)

    def prompt(self, language, mode):
        p = self.spec["prompt"]
        language_id = p["language_ids"][language] if language else p["auto_language_id"]
        return p["prefix_ids"] + [p["mode_ids"][mode], language_id]

    def features(self, chunk):
        m = self.spec["mel"]
        n = len(chunk)
        samples = chunk.astype(np.float32) + np.float32(m["dither"]) * dither_noise(n, n)
        if self.numpy_mel:
            return log_mel_numpy(samples, self.spec)
        audio = np.zeros((1, m["max_samples"]), dtype=np.float32)
        audio[0, :n] = samples
        out = self._predict(self.frontend, {"audio": audio, "audio_length": np.array([n], dtype=np.int32)})
        return out["input_features"], out["feature_mask"]

    def decode(self, cross_k, cross_v, cross_mask, prompt):
        d = self.spec["decoder"]
        # coremltools only accepts float32 arrays; Swift passes the encoder's
        # float16 outputs straight through.
        cross = {"cross_k": cross_k.astype(np.float32), "cross_v": cross_v.astype(np.float32),
                 "cross_mask": cross_mask.astype(np.float32)}
        state = self.decoder.make_state()  # fresh self-attention cache
        tokens = list(prompt)
        logprobs = []
        position = 0
        while len(tokens) < d["max_tokens"]:
            out = self._predict(
                self.decoder,
                {"token": np.array([[tokens[position]]], dtype=np.int32),
                 "position": np.array([position], dtype=np.int32), **cross},
                state,
            )
            position += 1
            if position < len(tokens):
                continue  # still feeding the prompt
            tokens.append(int(out["next_token"][0]))
            logprobs.append(float(out["next_logprob"][0]))
            if tokens[-1] == d["eos_id"]:
                break
        return tokens, logprobs

    def transcribe_chunk(self, chunk, language=None, mode="verbatim"):
        timing = {}
        start = time.perf_counter()
        features, mask = self.features(chunk)
        timing["features"] = time.perf_counter() - start
        start = time.perf_counter()
        enc = self._predict(self.encoder, {"input_features": features, "feature_mask": mask})
        timing["encoder"] = time.perf_counter() - start
        start = time.perf_counter()
        tokens, logprobs = self.decode(enc["cross_k"], enc["cross_v"], enc["cross_mask"], self.prompt(language, mode))
        timing["decoder"] = time.perf_counter() - start
        timing["steps"] = len(tokens) - 1
        return detokenize(tokens, self.vocab, self.spec), tokens, logprobs, timing

    def transcribe(self, audio, language=None, mode="verbatim"):
        if language == "auto":
            language = None
        min_samples = self.spec["chunking"]["min_samples"]
        if len(audio) < min_samples:
            audio = np.pad(audio, (0, min_samples - len(audio)))
        results = [self.transcribe_chunk(c, language, mode) for c in split_long_audio(audio, self.spec)]
        text = join_chunks([r[0] for r in results], language)
        return text, results


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("wav")
    parser.add_argument("--model", choices=list(FOLDERS), default="nano")
    parser.add_argument("--models", default=None, help="folder of the Core ML files; models/<the --model folder> if left out")
    parser.add_argument("--language", default=None, help="ISO-639-1 code; leave out (or 'auto') to let the model detect it")
    parser.add_argument("--mode", default="verbatim", choices=["verbatim", "clean"])
    parser.add_argument("--units", default="CPU_AND_GPU", choices=["ALL", "CPU_AND_GPU", "CPU_AND_NE", "CPU_ONLY"])
    parser.add_argument("--decoder-units", default=None, choices=["ALL", "CPU_AND_GPU", "CPU_AND_NE", "CPU_ONLY"])
    parser.add_argument("--numpy-mel", action="store_true", help="compute the features in numpy instead of Frontend.mlmodelc")
    parser.add_argument("--encoder", default="Encoder")
    parser.add_argument("--decoder", default="Decoder")
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args()

    models = args.models or models_folder(args.model)
    t = Transcriber(models, args.units, args.decoder_units, args.numpy_mel, args.encoder, args.decoder)
    text, results = t.transcribe(read_wav(args.wav), args.language, args.mode)
    if args.verbose:
        print("load seconds:", {k: round(v, 2) for k, v in t.load_seconds.items()})
        for _, tokens, logprobs, timing in results:
            print("tokens:", tokens)
            print("timing:", {k: (round(v, 4) if isinstance(v, float) else v) for k, v in timing.items()})
    print(text)


if __name__ == "__main__":
    main()
