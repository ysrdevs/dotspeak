"""Time the words of the test clips with the Core ML files and compare with the
original's (verify_words_torch.py).

  python verify_words_coreml.py --clips /path/to/clips --torch torch_words.json \
      --encoder Encoder8 --decoder Decoder8 --decoder-units CPU_ONLY --timing Timing8 --out coreml_words.json

Uses reference_words.py for everything. For every run it checks that

  - the tokens are the ones reference.py gives without the timing step,
  - the text is PyTorch's,
  - the words are the same words and how far their times are from PyTorch's
    80 ms times (`ctc_words`), and for information from its 10 ms times.

Runs whose text differs from PyTorch's are left out of the time statistics
(other words, other alignment) and counted.
"""

import argparse
import json
import time
from pathlib import Path

from reference import FOLDERS, models_folder, read_wav, split_long_audio
from reference_words import WordTranscriber


def distances(ours, theirs):
    """Absolute differences in ms of all starts and ends, and how many words agree in both."""
    ms, exact = [], 0
    for (_, s1, e1), (_, s2, e2) in zip(ours, theirs):
        a, b = abs(s1 - s2) * 1000, abs(e1 - e2) * 1000
        ms += [a, b]
        exact += a < 0.5 and b < 0.5
    return ms, exact


def summary(ms):
    if not ms:
        return {"mean_ms": None, "worst_ms": None}
    return {"mean_ms": round(sum(ms) / len(ms), 2), "worst_ms": round(max(ms), 1)}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--clips", type=Path, required=True)
    parser.add_argument("--torch", type=Path, required=True)
    parser.add_argument("--model", choices=list(FOLDERS), default="nano")
    parser.add_argument("--models", default=None, help="folder of the Core ML files; models/<the --model folder> if left out")
    parser.add_argument("--units", default="CPU_AND_GPU")
    parser.add_argument("--decoder-units", default=None)
    parser.add_argument("--timing-units", default=None)
    parser.add_argument("--encoder", default="Encoder")
    parser.add_argument("--decoder", default="Decoder")
    parser.add_argument("--timing", default="Timing")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    expected = json.loads(args.torch.read_text())["results"]
    t = WordTranscriber(args.models or models_folder(args.model), args.units, args.decoder_units, False,
                        args.encoder, args.decoder, args.timing, args.timing_units)
    print("load seconds", {k: round(v, 2) for k, v in t.load_seconds.items()}, flush=True)
    clips = {p.name: read_wav(p) for p in sorted(args.clips.glob("*.wav"))}
    warm = next(iter(clips.values()))
    for _ in range(2):
        t.transcribe_words(warm, "en", "verbatim")

    results = {}
    total = dict(runs=0, tokens_as_without_timing=0, text_equal=0, windows=0, words=0, words_exact=0, word_lists_differ=0, errors=0)
    all_ms, all_fine_ms, per_language = [], [], {}
    model_s, align_s = [], []
    for key, ref in expected.items():
        name, language, mode = key.split("|")
        if name not in clips:
            continue
        audio = clips[name]
        language = None if language == "auto" else language
        text, words, windows = t.transcribe_words(audio, language, mode)
        plain_text, plain = t.transcribe(audio, language, mode)
        tokens = [w[1] for w in windows]
        total["runs"] += 1
        total["tokens_as_without_timing"] += tokens == [c[1] for c in plain] and text == plain_text
        text_equal = text == ref["text"] and tokens == ref["tokens"]
        total["text_equal"] += text_equal
        rows = []
        for (_, _, row_words, error, timing), ref_row in zip(windows, ref["rows"]):
            model_s.append(timing["timing_model"])
            align_s.append(timing["alignment"])
            total["errors"] += error is not None
            row = {"words": [list(w) for w in row_words], "error": error,
                   "timing_model_s": timing["timing_model"], "alignment_s": timing["alignment"]}
            if text_equal:
                total["windows"] += 1
                theirs = [tuple(w) for w in ref_row["ctc_words"]]
                if [w[0] for w in row_words] != [w[0] for w in theirs]:
                    total["word_lists_differ"] += 1
                    print("WORDS DIFFER", key, "\n  torch :", theirs, "\n  coreml:", row_words, flush=True)
                else:
                    ms, exact = distances(row_words, theirs)
                    fine_ms, _ = distances(row_words, [tuple(w) for w in ref_row["words"]])
                    total["words"] += len(theirs)
                    total["words_exact"] += exact
                    all_ms += ms
                    all_fine_ms += fine_ms
                    per_language.setdefault(language or "auto", []).extend(ms)
                    row.update(exact=exact, of=len(theirs), **summary(ms))
                    if exact != len(theirs):
                        moved = [(a[0], a[1:], b[1:]) for a, b in zip(row_words, theirs) if a != b]
                        print("TIMES DIFFER", key, f"{len(theirs) - exact} of {len(theirs)} words (coreml, torch):", moved, flush=True)
            rows.append(row)
        if not text_equal:
            print("TEXT DIFFERS (left out of the time statistics)", key, "\n  torch :", ref["text"], "\n  coreml:", text, flush=True)
        results[key] = {"text": text, "tokens": tokens, "text_equal": text_equal, "rows": rows}

    out = {
        "encoder": args.encoder, "decoder": args.decoder, "timing": args.timing,
        "units": args.units, "decoder_units": args.decoder_units or args.units, "timing_units": args.timing_units or args.units,
        **total,
        "against_80ms_times": summary(all_ms),
        "against_10ms_times": summary(all_fine_ms),
        "per_language": {k: dict(words=len(v) // 2, **summary(v)) for k, v in sorted(per_language.items())},
        "timing_model_ms": {"median": round(sorted(model_s)[len(model_s) // 2] * 1000, 1), "max": round(max(model_s) * 1000, 1)},
        "alignment_ms": {"median": round(sorted(align_s)[len(align_s) // 2] * 1000, 1), "max": round(max(align_s) * 1000, 1)},
    }
    print(json.dumps(out, indent=1))
    args.out.write_text(json.dumps({"summary": out, "results": results}, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
