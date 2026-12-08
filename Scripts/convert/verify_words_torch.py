"""Word timestamps of the original PyTorch model for the test clips.

  python verify_words_torch.py --clips /path/to/clips --out torch_words.json
  python verify_words_torch.py --model 2b --clips /path/to/clips --out torch_words.json

Each clip is run as in verify_torch.py (verbatim and clean, language given and
auto) with generate(return_alignment_logits=True), and each 35 s chunk is timed
with the processor's own align_word_timestamps, twice:

  words      with the word boundary head (the original's 10 ms mode)
  ctc_words  from the word timestamp head alone (its 80 ms mode), which is
             what Timing.mlmodelc reproduces

Times are seconds from the start of the chunk.

align_word_timestamps calls torchaudio's forced_align and merge_tokens. If
torchaudio is not installed, the numpy versions in ctc_align.py stand in for
those two functions and the script says so. Either way the results are compared
with the word times published in the model repo (tests/samples.json), which
were made with torchaudio, for the clips that come from there.
"""

import argparse
import json
from collections import namedtuple
from pathlib import Path

import numpy as np
import torch
from transformers.models.cohere_asr_v2 import processing_cohere_asr_v2 as processing
from transformers.models.cohere_asr_v2.modeling_cohere_asr_v2 import CohereAsrV2AlignmentLogits

import ctc_align
import export
from reference import read_wav


def use_numpy_alignment():
    """Put ctc_align's functions where the processor looks for torchaudio's."""
    Span = namedtuple("Span", "token start end score")

    def forced_align(log_probs, targets, blank=0):
        path = ctc_align.forced_align(log_probs[0].numpy(), targets[0].tolist(), blank)
        path = torch.from_numpy(path)
        scores = log_probs[0].gather(1, path[:, None])[:, 0]
        return path[None], scores[None]

    def merge_tokens(tokens, scores, blank=0):
        tokens = tokens.tolist()
        return [Span(tokens[s], s, e, float(scores[s:e].mean())) for s, e in ctc_align.merge_spans(tokens, blank)]

    processing.forced_align = forced_align
    processing.merge_tokens = merge_tokens


def align(processor, texts, logits, mask, language):
    # __wrapped__: the method itself, without the check that torchaudio is installed
    method = type(processor).align_word_timestamps.__wrapped__
    out = method(processor, texts, logits, mask, language)
    return [out] if isinstance(out, dict) else out


def words_of(result):
    return [[c["text"], c["timestamp"][0], c["timestamp"][1]] for c in result["chunks"]]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", choices=list(export.MODELS), default="nano")
    parser.add_argument("--clips", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--dump", type=Path, default=None, help="folder for the head outputs of every run (.npz), for debugging")
    args = parser.parse_args()

    try:
        import torchaudio  # noqa: F401
        aligner = "torchaudio"
    except ImportError:
        use_numpy_alignment()
        aligner = "ctc_align.py (torchaudio is not installed)"
    print("forced alignment by", aligner, flush=True)

    processor, model = export.load(args.model)
    languages = processing.LANGUAGES
    if args.dump:
        args.dump.mkdir(parents=True, exist_ok=True)
    results = {}
    for path in sorted(args.clips.glob("*.wav")):
        audio = read_wav(path)
        prefix = path.name.split("_")[0]
        named = prefix if prefix in languages else "en"
        for language in (named, None):
            for mode in ("verbatim", "clean"):
                inputs = processor.apply_transcription_request(audio, language=language, transcript_mode=mode)
                with torch.no_grad():
                    output = model.generate(**inputs, return_alignment_logits=True)
                sequences = output.sequences
                text = processor.decode(sequences, skip_special_tokens=True, audio_chunk_index=inputs["audio_chunk_index"])[0]
                row_texts = processor.decode(sequences, skip_special_tokens=True)
                pad = model.generation_config.pad_token_id
                tokens = [[t for t in row if t != pad] for row in sequences.tolist()]
                mask = inputs["attention_mask"]
                logits = output.alignment_logits
                fine = align(processor, row_texts, logits, mask, language)
                ctc_only = CohereAsrV2AlignmentLogits(word_timestamp_logits=logits.word_timestamp_logits)
                coarse = align(processor, row_texts, ctc_only, mask, language)
                rows = []
                for i, row_text in enumerate(row_texts):
                    rows.append({
                        "text": row_text,
                        "frames": int(mask[i].sum()),
                        "words": words_of(fine[i]),
                        "error": fine[i]["alignment_error"],
                        "ctc_words": words_of(coarse[i]),
                        "ctc_error": coarse[i]["alignment_error"],
                    })
                key = f"{path.name}|{language or 'auto'}|{mode}"
                results[key] = {"text": text, "tokens": tokens, "samples": len(audio), "rows": rows}
                print(key, "->", text, "|", sum(len(r["ctc_words"]) for r in rows), "words", flush=True)
                if args.dump:
                    np.savez_compressed(
                        args.dump / (key.replace("|", "__") + ".npz"),
                        ctc_logits=logits.word_timestamp_logits.numpy(),
                        boundary_logits=logits.word_boundary_logits.numpy(),
                        mask=mask.numpy(),
                    )

    # The repo's own results for its test clips.
    samples_file = Path(export.snapshot(args.model)) / "tests" / "samples.json"
    published = {"clips": 0, "runs": 0, "words": 0, "words_equal": 0, "ctc_words": 0, "ctc_words_equal": 0, "text_differs": []}
    if samples_file.exists():
        for sample in json.loads(samples_file.read_text())["samples"]:
            name = Path(sample["audio"]).name
            if f"{name}|{sample['language']}|verbatim" not in results:
                continue
            published["clips"] += 1
            for mode, want in sample["outputs"].items():
                key = f"{name}|{sample['language']}|{mode}"
                got = results[key]
                published["runs"] += 1
                if got["text"] != want["transcript"] or len(got["rows"]) != 1:
                    published["text_differs"].append(key)
                    continue
                for field in ("words", "ctc_words"):
                    ours = [tuple(w) for w in got["rows"][0][field]]
                    theirs = [tuple(w) for w in want[field]]
                    published[field] += len(theirs)
                    same = sum(a == b for a, b in zip(ours, theirs)) if len(ours) == len(theirs) else 0
                    published[field + "_equal"] += same
                    if same != len(theirs):
                        print("DIFFERS FROM tests/samples.json", key, field, "\n  here     :", ours, "\n  published:", theirs, flush=True)
    print("against tests/samples.json:", json.dumps(published))
    args.out.write_text(json.dumps({"aligner": aligner, "published": published, "results": results}, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
