"""Convert the word timestamp head of Cohere Transcribe 2 to Core ML and write
the tables the alignment needs.

  python export_timing.py --out /path/to/models/transcribe2-nano
  python export_timing.py --model 2b --out /path/to/models/transcribe2

Writes into the output folder, next to the files of export.py and without
touching them:

  Timing.mlpackage, Timing.mlmodelc   float16, the head in float32
  timing.json                         constants, the CTC vocabulary and the
                                      merge tables of the two tokenizers

--only model or --only tables writes one of the two.
`python quantize.py --models <folder> --only Timing` then writes Timing8
(and with --bits 6, Timing6): smaller files with the same inputs and outputs.
"""

import argparse
import base64
import json
import struct
import unicodedata
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil.passes.graph_pass import AbstractGraphPass
from coremltools.converters.mil.mil.passes.helper import block_context_manager
from coremltools.converters.mil.mil.passes.pass_registry import register_pass

import export
import nano_modules as nm
import timing_modules as tm

NOTE = (
    "Tables for word timestamps (see reference_words.py). Ids in `vocab` and `merges` are classes of Timing.mlmodelc; "
    "ids in `text_merges` are token ids of vocab.json. A merge is [left id, right id, merged id]; its rank is its "
    "position in the list. `recompose` is [sequence, replacement] in Unicode code points."
)


@register_pass(namespace="common")
class head_weight_in_float16(AbstractGraphPass):
    """Stores the weight of the head in float16 and has Core ML widen it to
    float32 when the model is loaded (constexpr_cast). The head works in
    float32 (see timing_modules.py); its weight, 14965 rows, does not need the
    extra bytes: 23 MB less for Nano, 38 MB less for the 2B model."""

    replaced = 0

    def apply(self, prog):
        for function in prog.functions.values():
            self.replace(function)

    @staticmethod
    @block_context_manager
    def replace(block):
        for op in list(block.operations):
            if op.op_type == "const" and op.outputs[0].name == "head_weight":
                wide = op.outputs[0]
                narrow = mb.constexpr_cast(source_val=wide.val.astype(np.float16), output_dtype="fp32", before_op=op, name="head_weight_float16")
                block.replace_uses_of_var_after_op(anchor_op=op, old_var=wide, new_var=narrow, force_replace=True)
                block.remove_ops([op])
                head_weight_in_float16.replaced += 1


def export_timing(model, out: Path, which="nano"):
    module = tm.Timing(model, safe_norm=True).eval()
    features = torch.randn(1, nm.MAX_FRAMES, nm.N_MELS)
    mask = torch.zeros(1, nm.MAX_FRAMES)
    mask[:, :1000] = 1.0
    with torch.no_grad():
        traced = torch.jit.trace(module, (features, mask), check_trace=False)

    head = set()  # what the head's operations give out

    def in_float16(op):
        """Everything but the head: the operation that gives one value per
        class and all that follow it stay in float32 (see timing_modules.py)."""
        taken = []
        for value in op.inputs.values():
            taken += value if isinstance(value, (list, tuple)) else [value]
        per_class = any(v.shape is not None and len(v.shape) > 0 and v.shape[-1] == module.classes for v in op.outputs)
        if per_class or any(v.name in head for v in taken):
            head.update(v.name for v in op.outputs)
            return False
        return True

    pipeline = ct.PassPipeline.DEFAULT
    pipeline.append_pass("common::head_weight_in_float16")
    head_weight_in_float16.replaced = 0
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.TensorType(name="input_features", shape=features.shape, dtype=np.float32),
            ct.TensorType(name="feature_mask", shape=mask.shape, dtype=np.float32),
        ],
        outputs=[ct.TensorType(name="ctc_logprobs", dtype=np.float32)],
        minimum_deployment_target=export.TARGET,
        compute_precision=ct.transform.FP16ComputePrecision(op_selector=in_float16),
        pass_pipeline=pipeline,
        convert_to="mlprogram",
    )
    assert head and head_weight_in_float16.replaced == 1, "the head was not found in the converted program"
    export.save(mlmodel, out, "Timing", "log-mel features to CTC log-probabilities per 80 ms frame, for word timestamps", which)


def charsmap_keys(blob):
    """Every (sequence, replacement) of a SentencePiece precompiled character
    map: a double-array trie of UTF-8 keys, then the replacements."""
    size = struct.unpack("<I", blob[:4])[0]
    units = struct.unpack(f"<{size // 4}I", blob[4 : 4 + size])
    strings = blob[4 + size :]
    table = {}

    def offset(unit):
        return (unit >> 10) << ((unit & (1 << 9)) >> 6)

    stack = [(offset(units[0]), b"")]
    while stack:
        position, key = stack.pop()
        for byte in range(1, 256):
            at = position ^ byte
            if at >= len(units) or units[at] & ((1 << 31) | 0xFF) != byte:
                continue
            following = at ^ offset(units[at])
            if (units[at] >> 8) & 1:
                start = units[following] & ((1 << 31) - 1)
                table[(key + bytes([byte])).decode("utf-8")] = strings[start : strings.index(b"\0", start)].decode("utf-8")
            stack.append((following, key + bytes([byte])))
    return table


def merges_as_ids(tokenizer_json):
    vocab = tokenizer_json["model"]["vocab"]
    return [[vocab[a], vocab[b], vocab[a + b]] for a, b in tokenizer_json["model"]["merges"]]


def write_tables(model, out: Path, which="nano"):
    snapshot = Path(export.snapshot(which))
    text_tok = json.loads((snapshot / "tokenizer.json").read_text())
    ctc_tok = json.loads((snapshot / "alignment_tokenizer" / "tokenizer.json").read_text())
    processor = json.loads((snapshot / "processor_config.json").read_text())
    head = model.config.alignment_head_config
    hop = processor["feature_extractor"]["hop_length"] / processor["feature_extractor"]["sampling_rate"]

    ctc_vocab = ctc_tok["model"]["vocab"]
    classes = head.vocab_size
    vocab = [None] * classes
    for token, index in ctc_vocab.items():
        vocab[index] = token
    blank = ctc_vocab[processor.get("word_start_token", "▁")]
    assert blank == classes - 1

    # What the tokenizers' shared character map (SentencePiece nmt_nfkc) still
    # changes in a word that is already NFKC and case-folded and has lost its
    # control characters, punctuation and symbols: the sequences that case
    # folding takes apart again.
    charsmap = next(n for n in ctc_tok["normalizer"]["normalizers"] if n["type"] == "Precompiled")
    table = charsmap_keys(base64.b64decode(charsmap["precompiled_charsmap"]))

    def survives(key):
        kept = all(unicodedata.category(c)[0] not in "CPSZ" for c in key)
        return kept and unicodedata.normalize("NFKC", key).casefold() == key

    recompose = [
        [[ord(c) for c in key], [ord(c) for c in value]]
        for key, value in sorted(table.items())
        if survives(key) and value != key
    ]

    spec = {
        "note": NOTE,
        "model": {"id": export.MODELS[which]["id"], "revision": export.MODELS[which]["revision"], "license": "Apache-2.0"},
        "timing_model": {
            "file": "Timing.mlmodelc",
            "source": "Timing.mlpackage",
            "variants": "Timing8, Timing6: the same with the weights of the encoder blocks stored as an 8- or 6-bit palette (quantize.py --only Timing)",
            "suggested_compute_units": "cpuOnly",
            "precision": "float16; the head (the last linear layer and the log-softmax) in float32, its weight stored in float16",
            "encoder_blocks": head.word_timestamp_layer + 1,
            "inputs": [
                {"name": "input_features", "shape": [1, nm.MAX_FRAMES, nm.N_MELS], "dtype": "float32",
                 "meaning": "output of Frontend, the same array that goes to Encoder"},
                {"name": "feature_mask", "shape": [1, nm.MAX_FRAMES], "dtype": "float32",
                 "meaning": "output of Frontend, the same array that goes to Encoder"},
            ],
            "outputs": [
                {"name": "ctc_logprobs", "shape": [1, nm.MAX_ENCODER_FRAMES, classes], "dtype": "float32",
                 "meaning": "natural-log probability of every CTC class at every encoder frame; use the first "
                            "ceil(valid mel frames / 8) frames"},
            ],
        },
        "ctc": {
            "classes": classes,
            "blank_id": blank,
            "unk_id": ctc_vocab[ctc_tok["model"]["unk_token"]],
            "byte_first_id": ctc_vocab["<0x00>"],
            "subsampling_factor": processor["subsampling_factor"],
            "mel_frame_seconds": hop,
            "frame_seconds": hop * processor["subsampling_factor"],
            "max_frames": nm.MAX_ENCODER_FRAMES,
            "word_start_marker": "▁",
            "token_by_token_languages": ["ja", "zh"],
        },
        "text": {
            "unk_id": text_tok["model"]["vocab"][text_tok["model"]["unk_token"]],
            "byte_first_id": text_tok["model"]["vocab"]["<0x00>"],
        },
        "recompose": recompose,
        "vocab": vocab,
        "merges": merges_as_ids(ctc_tok),
        "text_merges": merges_as_ids(text_tok),
    }
    text = json.dumps(spec, ensure_ascii=False, indent=1)
    # the long lists on one line each
    for name in ("recompose", "vocab", "merges", "text_merges"):
        body = json.dumps(spec[name], ensure_ascii=False, separators=(",", ":"))
        start = text.index(f'\n "{name}": [')
        end = text.index("\n ]", start) + 3
        text = text[:start] + f'\n "{name}": {body}' + text[end:]
    (out / "timing.json").write_text(text + "\n")
    assert json.loads((out / "timing.json").read_text()) == spec
    print("saved", out / "timing.json", f"({len(recompose)} recompose entries, {len(spec['merges'])} + {len(spec['text_merges'])} merges)")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", choices=list(export.MODELS), default="nano")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--only", choices=["model", "tables"], action="append")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    parts = args.only or ["model", "tables"]
    _, model = export.load(args.model)
    if "model" in parts:
        export_timing(model, args.out, args.model)
    if "tables" in parts:
        write_tables(model, args.out, args.model)


if __name__ == "__main__":
    main()
