"""Write spec.json, vocab.json and mel_filters.f32 beside the Core ML models.

  python make_spec.py --out /path/to/models/transcribe2-nano
  python make_spec.py --model 2b --out /path/to/models/transcribe2

Run after export.py: the input/output tables are read back from the saved
.mlpackage files so they cannot drift from the models.
"""

import argparse
import json
import re
from pathlib import Path

import coremltools as ct
from transformers import AutoProcessor

import export
import nano_modules as nm

NOTES = {
    "Frontend": {
        "audio": "mono samples in [-1, 1], zero after audio_length; add dither to the valid samples first",
        "audio_length": "number of valid samples, 320...560000",
        "input_features": "normalised log-mel, (1, frame, mel bin); zero from frame audio_length/160 on",
        "feature_mask": "1.0 for the first audio_length/160 frames (integer division), else 0.0",
    },
    "Encoder": {
        "input_features": "output of Frontend (or your own log-mel), zero padded to 3501 frames",
        "feature_mask": "output of Frontend: 1.0 for valid frames, 0.0 for padding",
        "cross_k": "cross-attention keys, (decoder layer, head, encoder frame, head dim); pass to Decoder unchanged",
        "cross_v": "cross-attention values, same layout; pass to Decoder unchanged",
        "cross_mask": "0 for valid encoder frames, -10000 for padding; pass to Decoder unchanged",
    },
    "Decoder": {
        "token": "the token at `position`: prompt tokens first, then each next_token fed back",
        "position": "0 for the first prompt token, +1 on every call; at most 510",
        "cross_k": "from Encoder",
        "cross_v": "from Encoder",
        "cross_mask": "from Encoder",
        "next_token": "argmax token id for position+1",
        "next_logprob": "its natural-log probability",
    },
}

DTYPES = {65568: "float32", 65552: "float16", 131104: "int32", 65600: "float64"}

# Compute units that measured best on the Mac the conversion ran on (see README.md).
UNITS = {
    "nano": {
        "Frontend": "cpuOnly",
        "Encoder": "cpuAndGPU",
        "Decoder": "cpuAndGPU or cpuOnly",
        "Encoder8": "cpuAndGPU",
        "Decoder8": "cpuOnly (slow on the GPU: not cpuAndGPU, not all)",
    },
    "2b": {
        "Frontend": "cpuOnly",
        "Encoder": "cpuOnly (not the GPU: there every launch writes about 30 GB of temporary files and the first call takes 5 to 7 s)",
        "Decoder": "cpuAndGPU or cpuOnly",
        "Encoder8": "cpuAndGPU",
        "Encoder6": "cpuOnly (not the GPU: there every launch writes about 27 GB of temporary files and the first call takes 12 s)",
        "Encoder4": "cpuAndNeuralEngine or cpuAndGPU",
        "Decoder8": "cpuOnly or cpuAndNeuralEngine (slow on the GPU: not cpuAndGPU, not all)",
    },
}

# What the check against the original found for a variant, where it is worth a warning.
WARNINGS = {
    "2b": {
        "Encoder6": "changes punctuation and now and then a word: 123 of 148 test runs as the original",
        "Encoder4": "writes wrong words: 44 of 148 test runs as the original. Kept for measurements only.",
    },
}

# Weight variants from quantize.py: same inputs, outputs and states as the model they replace.
VARIANTS = (
    ("Encoder8", "Encoder", "8-bit k-means palette per tensor"),
    ("Encoder6", "Encoder", "6-bit k-means palette per tensor"),
    ("Encoder4", "Encoder", "4-bit k-means palette per tensor"),
    ("Decoder8", "Decoder", "linear symmetric int8 per channel"),
)


def io_table(package: Path, notes: dict):
    spec = ct.models.MLModel(str(package), skip_model_load=True).get_spec()
    d = spec.description

    def rows(items, state=False):
        out = []
        for item in items:
            t = item.type.stateType.arrayType if state else item.type.multiArrayType
            row = {"name": item.name, "shape": list(t.shape), "dtype": DTYPES[t.dataType]}
            if item.name in notes:
                row["meaning"] = notes[item.name]
            out.append(row)
        return out

    table = {"inputs": rows(d.input), "outputs": rows(d.output)}
    if len(d.state):
        table["states"] = rows(d.state, state=True)
    return table


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", choices=list(export.MODELS), default="nano")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    out = args.out
    source = export.MODELS[args.model]
    units = UNITS[args.model]

    snapshot = export.snapshot(args.model)
    processor = AutoProcessor.from_pretrained(snapshot)
    tok = processor.tokenizer
    fe = processor.feature_extractor
    model_config = json.loads((Path(snapshot) / "config.json").read_text())
    generation = json.loads((Path(snapshot) / "generation_config.json").read_text())
    template = json.loads((Path(snapshot) / "processor_config.json").read_text())

    vocab = [tok.convert_ids_to_tokens(i) for i in range(len(tok))]
    (out / "vocab.json").write_text(json.dumps(vocab, ensure_ascii=False, indent=0))
    fe.mel_filters.numpy().astype("<f4").tofile(out / "mel_filters.f32")

    special = sorted(tok.all_special_ids)
    assert special == list(range(special[-1] + 1)), "special ids are expected to be one block from 0"
    first_byte = tok.convert_tokens_to_ids("<0x00>")
    assert [tok.convert_tokens_to_ids(f"<0x{b:02X}>") for b in range(256)] == list(range(first_byte, first_byte + 256))
    languages = template["prompt_slots"]["language"]["values"]
    prefix = ["▁", "<|startofcontext|>", "<|startoftranscript|>", "<|pnc|>"]
    assert template["prompt_template"][:4] == prefix

    models = {}
    for name in ("Frontend", "Encoder", "Decoder"):
        models[name] = {"file": f"{name}.mlmodelc", "source": f"{name}.mlpackage", "suggested_compute_units": units[name]}
        models[name].update(io_table(out / f"{name}.mlpackage", NOTES[name]))
    models["Frontend"]["precision"] = "float32"
    models["Encoder"]["precision"] = "float16"
    models["Decoder"]["precision"] = "float16"
    models["Decoder"]["states_note"] = (
        "self-attention keys/values per layer, (1, kv head, position, head dim). Call makeState() once per chunk "
        "and pass the same MLState to every step. Each step writes row `position` and attends to rows 0...position, "
        "so stale rows above the current position are never read."
    )

    # Weight variants from quantize.py: same inputs, outputs and states, used as a pair or mixed.
    variants = {}
    for name, base, weights in VARIANTS:
        if not (out / f"{name}.mlpackage").exists():
            continue
        assert io_table(out / f"{name}.mlpackage", {}) == io_table(out / f"{base}.mlpackage", {})
        variants[name] = {
            "file": f"{name}.mlmodelc",
            "source": f"{name}.mlpackage",
            "replaces": base,
            "weights": weights,
            "suggested_compute_units": units[name],
        }
        if name in WARNINGS.get(args.model, {}):
            variants[name]["warning"] = WARNINGS[args.model][name]

    spec = {
        "model": {
            "id": source["id"],
            "revision": source["revision"],
            "license": "Apache-2.0",
            "minimum_deployment_target": "macOS 15",
        },
        "sample_rate": nm.SAMPLE_RATE,
        "languages": languages,
        "models": models,
        "variants": variants,
        "mel": {
            "note": "Frontend.mlmodelc does all of this except the dither. Listed for a native implementation.",
            "sample_rate": fe.sampling_rate,
            "dither": fe.dither,
            "dither_rule": "samples[i] += dither * N(0,1) for the valid samples of the chunk, before pre-emphasis. "
            "The original draws the noise with torch.randn from a generator seeded with the chunk's sample count "
            "(see dither_noise in reference.py); any standard normal source gives equivalent features.",
            "preemphasis": fe.preemphasis,
            "preemphasis_rule": "y[0] = x[0]; y[t] = x[t] - preemphasis * x[t-1]",
            "n_fft": fe.n_fft,
            "win_length": fe.win_length,
            "hop_length": fe.hop_length,
            "window": "hann, symmetric (periodic = false), 400 samples, centred in the 512-sample FFT frame (56 zeros each side)",
            "center": True,
            "pad_mode": "256 zeros before and after the audio",
            "spectrum": "power (squared magnitude), 257 bins",
            "n_mels": fe.feature_size,
            "mel_scale": "slaney",
            "mel_norm": "slaney",
            "mel_fmin": 0.0,
            "mel_fmax": fe.sampling_rate / 2,
            "mel_filters_file": "mel_filters.f32",
            "mel_filters_layout": "float32 little-endian, 128 rows of 257 (mel bin, fft bin)",
            "log": "natural log of (mel + log_guard)",
            "log_guard": 2.0**-24,
            "frames_from_stft": "1 + samples / hop_length (integer division)",
            "valid_frames": "samples / hop_length (integer division); the last STFT frame is dropped",
            "normalize": "per mel bin over the valid frames: (x - mean) / (std + normalize_eps), std with N-1 in the "
            "denominator; padding frames are zero",
            "normalize_eps": 1e-5,
            "max_samples": nm.MAX_SAMPLES,
            "max_frames": nm.MAX_FRAMES,
            "layout": "(1, frame, mel bin)",
        },
        "encoder": {
            "max_seconds": nm.MAX_SECONDS,
            "max_feature_frames": nm.MAX_FRAMES,
            "max_encoder_frames": nm.MAX_ENCODER_FRAMES,
            "subsampling_factor": 8,
            "encoder_frames_rule": "n = valid_frames; three times: n = (n - 1) / 2 + 1 (integer division)",
        },
        "chunking": {
            "note": "As the original feature extractor. Audio of at most max_samples is one chunk. Longer audio: "
            "from the current start, look at the last search_samples of the next max_samples, step through it in "
            "windows of energy_window_samples (window starts 0, 1600, ... while start < search_samples - "
            "energy_window_samples), cut at the start of the window with the lowest RMS; the first lowest wins. "
            "Repeat from the cut. Chunks do not overlap. Each chunk is transcribed on its own with the same prompt.",
            "max_samples": nm.MAX_SAMPLES,
            "search_samples": int(round(fe.overlap_chunk_second * fe.sampling_rate)),
            "energy_window_samples": fe.min_energy_window_samples,
            "min_samples": 1600,
            "min_samples_note": "not in the original: shorter audio is zero padded to this so that the "
            "normalisation has frames to work with",
            "join": "strip each chunk's text, drop empty ones, join with one space; join with nothing for ja and zh, "
            "and for auto language when more than half of the letters are CJK ideographs or kana",
        },
        "prompt": {
            "order": prefix + ["<|{verbatim or clean}|>", "<|{language} or unklang|>"],
            "prefix_ids": tok.convert_tokens_to_ids(prefix),
            "mode_ids": {m: tok.convert_tokens_to_ids(f"<|{m}|>") for m in ("verbatim", "clean")},
            "language_ids": {code: tok.convert_tokens_to_ids(f"<|{code}|>") for code in languages},
            "auto_language_id": tok.convert_tokens_to_ids("<|unklang|>"),
            "note": "Six tokens. The first is the decoder start token (a bare word-start marker). There is no "
            "timestamp token: timestamps come from separate heads that are not part of these models. "
            "With auto language the model does not output which language it detected.",
        },
        "decoder": {
            "decoder_start_id": model_config["decoder_start_token_id"],
            "eos_id": generation["eos_token_id"],
            "pad_id": generation["pad_token_id"],
            "nospeech_id": tok.convert_tokens_to_ids("<|nospeech|>"),
            "max_tokens": generation["max_length"],
            "max_tokens_note": "prompt included, as generate(max_length=512): stop when the sequence has 512 tokens",
            "search": "greedy",
            "loop": "feed tokens[position] at position 0, 1, 2...; ignore the outputs while position + 1 < prompt "
            "length; from then on append next_token and stop after appending eos_id",
        },
        "tokenizer": {
            "type": "BPE (SentencePiece style) with byte fallback",
            "vocab_file": "vocab.json",
            "vocab_size": len(vocab),
            "space_marker": "▁",
            "last_special_id": special[-1],
            "special_ids_note": f"ids 0...{special[-1]} are special tokens and are skipped when decoding",
            "byte_token_first_id": first_byte,
            "byte_tokens_note": f"ids {first_byte}...{first_byte + 255} are the raw bytes 0x00...0xFF (pieces '<0xNN>')",
            "decode": "skip special ids; concatenate the UTF-8 bytes of each piece with the space marker replaced by "
            "a space (byte tokens contribute their one byte); decode as UTF-8; trim whitespace at both ends",
        },
    }
    text = json.dumps(spec, ensure_ascii=False, indent=2)
    # Keep lists of numbers on one line.
    text = re.sub(r"\[\s+([\d,\s]+?)\s+\]", lambda m: "[" + ", ".join(m.group(1).replace(",", " ").split()) + "]", text)
    (out / "spec.json").write_text(text + "\n")
    print("wrote", out / "spec.json", out / "vocab.json", out / "mel_filters.f32")


if __name__ == "__main__":
    main()
