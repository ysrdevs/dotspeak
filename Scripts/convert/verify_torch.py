"""Transcribe test clips with the original PyTorch model and save the results.

  python verify_torch.py --clips /path/to/clips --out torch_results.json
  python verify_torch.py --model 2b --clips /path/to/clips --out torch_results.json --expected /path/to/clips/expected.json

Each clip (16 kHz WAV) is run in verbatim and clean mode, once with the
language given by the file name prefix (en_, de_, ...) and once with automatic
language detection. Clips named silence_* are run as English and auto.

--expected also writes the results in the layout of testdata/expected.json.
"""

import argparse
import json
import re
import time
from pathlib import Path

import torch
from transformers.models.cohere_asr_v2.processing_cohere_asr_v2 import LANGUAGES

import export
from reference import read_wav

NOTE = (
    "Output of the original PyTorch model (greedy) for each clip. tokens: one list per 35 s chunk, prompt and "
    "end-of-text included. language auto means the unknown-language prompt token."
)


def expected(results):
    """torch_results.json content in the layout of testdata/expected.json."""
    clips = {}
    for key, r in results.items():
        name, language, mode = key.split("|")
        clip = clips.setdefault(name, {"samples": r["samples"], "seconds": round(r["samples"] / 16000, 2), "runs": []})
        clip["runs"].append({"language": language, "mode": mode, "text": r["text"], "tokens": r["tokens"]})
    text = json.dumps({"note": NOTE, "clips": clips}, ensure_ascii=False, indent=1)
    # Keep each token list on one line.
    return re.sub(r"\[\s+([\d,\s]+?)\s+\]", lambda m: "[" + ", ".join(m.group(1).replace(",", " ").split()) + "]", text)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", choices=list(export.MODELS), default="nano")
    parser.add_argument("--clips", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--expected", type=Path, default=None)
    args = parser.parse_args()

    processor, model = export.load(args.model)
    languages = LANGUAGES
    results = {}
    for path in sorted(args.clips.glob("*.wav")):
        audio = read_wav(path)
        prefix = path.name.split("_")[0]
        named = prefix if prefix in languages else "en"
        for language in (named, None):
            for mode in ("verbatim", "clean"):
                inputs = processor.apply_transcription_request(audio, language=language, transcript_mode=mode)
                start = time.perf_counter()
                with torch.no_grad():
                    output = model.generate(**inputs)
                seconds = time.perf_counter() - start
                text = processor.decode(output, skip_special_tokens=True, audio_chunk_index=inputs["audio_chunk_index"])[0]
                pad = model.generation_config.pad_token_id
                tokens = [[t for t in row if t != pad] for row in output.tolist()]
                key = f"{path.name}|{language or 'auto'}|{mode}"
                results[key] = {"text": text, "tokens": tokens, "seconds": seconds, "samples": len(audio)}
                print(key, "->", text, flush=True)
    args.out.write_text(json.dumps(results, ensure_ascii=False, indent=1))
    if args.expected:
        args.expected.write_text(expected(results) + "\n")


if __name__ == "__main__":
    main()
