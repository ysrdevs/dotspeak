"""Run the Core ML models over the test clips, compare with the PyTorch results
and time them.

  python verify_coreml.py --clips /path/to/clips --torch torch_results.json \
      --units CPU_AND_GPU --out coreml_CPU_AND_GPU.json

Uses reference.py for everything. One compute-unit setting per run so that
load times are those of a fresh process.
"""

import argparse
import json
import resource
import time
from pathlib import Path

from reference import FOLDERS, Transcriber, models_folder, read_wav


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--clips", type=Path, required=True)
    parser.add_argument("--torch", type=Path, required=True)
    parser.add_argument("--model", choices=list(FOLDERS), default="nano")
    parser.add_argument("--models", default=None, help="folder of the Core ML files; models/<the --model folder> if left out")
    parser.add_argument("--units", default="CPU_AND_GPU")
    parser.add_argument("--decoder-units", default=None)
    parser.add_argument("--encoder", default="Encoder")
    parser.add_argument("--decoder", default="Decoder")
    parser.add_argument("--numpy-mel", action="store_true")
    parser.add_argument("--timing-only", action="store_true", help="only the named-language verbatim run of each clip")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    expected = json.loads(args.torch.read_text())
    start = time.perf_counter()
    t = Transcriber(args.models or models_folder(args.model), args.units, args.decoder_units, args.numpy_mel, args.encoder, args.decoder)
    load = dict(t.load_seconds, total=time.perf_counter() - start)
    print("load seconds", {k: round(v, 2) for k, v in load.items()}, flush=True)

    clips = {p.name: read_wav(p) for p in sorted(args.clips.glob("*.wav"))}
    warm = next(iter(clips.values()))
    start = time.perf_counter()
    t.transcribe(warm, "en", "verbatim")
    first_run = time.perf_counter() - start
    t.transcribe(warm, "en", "verbatim")

    results, same_text, same_tokens, total = {}, 0, 0, 0
    for key, ref in expected.items():
        name, language, mode = key.split("|")
        if name not in clips:
            continue
        timed = language != "auto" and mode == "verbatim"
        if args.timing_only and not timed:
            continue
        audio = clips[name]
        language = None if language == "auto" else language
        start = time.perf_counter()
        text, chunks = t.transcribe(audio, language, mode)
        seconds = time.perf_counter() - start
        tokens = [c[1] for c in chunks]
        total += 1
        same_text += text == ref["text"]
        same_tokens += tokens == ref["tokens"]
        results[key] = {
            "text": text,
            "tokens": tokens,
            "text_equal": text == ref["text"],
            "tokens_equal": tokens == ref["tokens"],
            "audio_seconds": len(audio) / 16000,
            "seconds": seconds,
            "features_s": sum(c[3]["features"] for c in chunks),
            "encoder_s": sum(c[3]["encoder"] for c in chunks),
            "decoder_s": sum(c[3]["decoder"] for c in chunks),
            "steps": sum(c[3]["steps"] for c in chunks),
            "min_logprob": min((min(c[2]) for c in chunks if c[2]), default=None),
        }
        if text != ref["text"]:
            print("DIFF", key, "\n  torch :", ref["text"], "\n  coreml:", text, flush=True)
        elif tokens != ref["tokens"]:
            print("TOKENS DIFFER, TEXT EQUAL", key, flush=True)

    peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**20
    summary = {
        "units": args.units,
        "decoder_units": args.decoder_units or args.units,
        "encoder": args.encoder,
        "decoder": args.decoder,
        "load_seconds": load,
        "first_run_seconds": first_run,
        "runs": total,
        "text_equal": same_text,
        "tokens_equal": same_tokens,
        "peak_rss_mb": peak,
    }
    print(json.dumps(summary, indent=1))
    args.out.write_text(json.dumps({"summary": summary, "results": results}, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
