"""Smaller weight variants of the Encoder and Decoder.

  python quantize.py --models /path/to/models/transcribe2-nano
  python quantize.py --models /path/to/models/transcribe2 --only Encoder --bits 6
  python quantize.py --models /path/to/models/transcribe2-nano --only Timing --bits 6

Reads Encoder.mlpackage / Decoder.mlpackage and writes Encoder8.* / Decoder8.*
(.mlpackage and .mlmodelc). Activations stay float16; only the stored weights
change. Small tensors (under 2048 values) are left alone.

Encoder: 8-bit palette (k-means, 256 values per tensor). Linear int8 changed
one word in one Nano test clip; the palette changed none.
Decoder: linear symmetric int8 per output channel.
Timing (word timestamps, export_timing.py; only with --only Timing): palette
for the encoder blocks, as the encoder. The weight of the head itself is not
touched: export_timing.py stores it in float16 already, and in 8 bits it moved
about 4 % of the Nano test words by one 80 ms frame.

--bits 6 or --bits 4 writes a smaller palette (64 or 16 values per tensor) as
Encoder6 / Encoder4; the name ends in the number of bits unless --suffix says
otherwise. Linear quantization is 8-bit only here.
"""

import argparse
import shutil
from pathlib import Path

import coremltools as ct
import coremltools.optimize.coreml as cto


METHODS = {"Encoder": "palette", "Decoder": "linear", "Timing": "palette"}


def transform(model, method, bits=8):
    if method == "linear":
        if bits != 8:
            raise SystemExit("linear quantization is 8-bit only; use --method palette with --bits")
        op = cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=2048)
        return cto.linear_quantize_weights(model, cto.OptimizationConfig(global_config=op))
    op = cto.OpPalettizerConfig(mode="kmeans", nbits=bits, granularity="per_tensor", weight_threshold=2048)
    return cto.palettize_weights(model, cto.OptimizationConfig(global_config=op))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--models", type=Path, required=True)
    parser.add_argument("--only", choices=["Encoder", "Decoder", "Timing"], action="append")
    parser.add_argument("--method", choices=["linear", "palette"], default=None, help="override the per-model default")
    parser.add_argument("--bits", type=int, choices=[8, 6, 4], default=8)
    parser.add_argument("--suffix", default=None, help="end of the new name; the number of bits if left out")
    args = parser.parse_args()
    if args.suffix is None:
        args.suffix = str(args.bits)

    for name in args.only or ["Encoder", "Decoder"]:
        model = ct.models.MLModel(str(args.models / f"{name}.mlpackage"), skip_model_load=True)
        small = transform(model, args.method or METHODS[name], args.bits)
        package = args.models / f"{name}{args.suffix}.mlpackage"
        compiled = args.models / f"{name}{args.suffix}.mlmodelc"
        for path in (package, compiled):
            if path.exists():
                shutil.rmtree(path)
        small.save(str(package))
        ct.utils.compile_model(str(package), str(compiled))
        print("saved", package, "and", compiled)


if __name__ == "__main__":
    main()
