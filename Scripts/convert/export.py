"""Convert Cohere Transcribe 2 (Nano or the 2B model) to Core ML.

Writes Frontend, Encoder and Decoder as .mlpackage and compiled .mlmodelc
into the output folder.

  python export.py --out /path/to/models/transcribe2-nano
  python export.py --model 2b --out /path/to/models/transcribe2

The model snapshot is read from the Hugging Face cache (HF_HOME), revision
pinned below.
"""

import argparse
import shutil
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from huggingface_hub import snapshot_download
from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

import nano_modules as nm

MODELS = {
    "nano": {
        "id": "CohereLabs/cohere-transcribe-2.0-nano",
        "revision": "5c711e69110b7a9759876fe2e1ad4d831ab7bdc8",
        "title": "Transcribe 2 Nano",
        "folder": "transcribe2-nano",
    },
    "2b": {
        "id": "CohereLabs/cohere-transcribe-2.0",
        "revision": "48365bd792a8542f8a833ee468c261106a9dc80d",
        "title": "Transcribe 2",
        "folder": "transcribe2",
    },
}
FILES = ["*.json", "*.jinja", "model.safetensors"]
TARGET = ct.target.macOS15


def snapshot(which="nano"):
    m = MODELS[which]
    return snapshot_download(m["id"], revision=m["revision"], allow_patterns=FILES)


def load(which="nano"):
    path = snapshot(which)
    processor = AutoProcessor.from_pretrained(path)
    model = AutoModelForSpeechSeq2Seq.from_pretrained(path, dtype=torch.float32, attn_implementation="eager")
    return processor, model.eval()


def save(mlmodel, out: Path, name: str, description: str, which="nano"):
    mlmodel.short_description = f"{MODELS[which]['title']}: {description}"
    mlmodel.version = MODELS[which]["revision"]
    mlmodel.license = "Apache-2.0"
    package = out / f"{name}.mlpackage"
    if package.exists():
        shutil.rmtree(package)
    mlmodel.save(str(package))
    compiled = out / f"{name}.mlmodelc"
    if compiled.exists():
        shutil.rmtree(compiled)
    ct.utils.compile_model(str(package), str(compiled))
    print("saved", package, "and", compiled)


def export_frontend(processor, out: Path, which="nano"):
    module = nm.Frontend(processor.feature_extractor.mel_filters).eval()
    audio = torch.zeros(1, nm.MAX_SAMPLES)
    audio[0, :48000] = torch.randn(48000) * 0.1
    length = torch.tensor([48000], dtype=torch.int32)
    with torch.no_grad():
        traced = torch.jit.trace(module, (audio, length), check_trace=False)
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.TensorType(name="audio", shape=audio.shape, dtype=np.float32),
            ct.TensorType(name="audio_length", shape=length.shape, dtype=np.int32),
        ],
        outputs=[
            ct.TensorType(name="input_features", dtype=np.float32),
            ct.TensorType(name="feature_mask", dtype=np.float32),
        ],
        minimum_deployment_target=TARGET,
        compute_precision=ct.precision.FLOAT32,
        convert_to="mlprogram",
    )
    save(mlmodel, out, "Frontend", "16 kHz audio to normalised log-mel features (float32)", which)


def export_encoder(model, out: Path, precision=ct.precision.FLOAT16, name="Encoder", which="nano"):
    module = nm.Encoder(model, safe_norm=True).eval()
    features = torch.randn(1, nm.MAX_FRAMES, nm.N_MELS)
    mask = torch.zeros(1, nm.MAX_FRAMES)
    mask[:, :1000] = 1.0
    with torch.no_grad():
        traced = torch.jit.trace(module, (features, mask), check_trace=False)
    state_dtype = np.float16 if precision == ct.precision.FLOAT16 else np.float32
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.TensorType(name="input_features", shape=features.shape, dtype=np.float32),
            ct.TensorType(name="feature_mask", shape=mask.shape, dtype=np.float32),
        ],
        outputs=[
            ct.TensorType(name="cross_k", dtype=state_dtype),
            ct.TensorType(name="cross_v", dtype=state_dtype),
            ct.TensorType(name="cross_mask", dtype=state_dtype),
        ],
        minimum_deployment_target=TARGET,
        compute_precision=precision,
        convert_to="mlprogram",
    )
    save(mlmodel, out, name, "log-mel features to cross-attention keys and values", which)


def export_decoder(model, out: Path, precision=ct.precision.FLOAT16, name="Decoder", which="nano"):
    module = nm.DecoderStep(model, safe_norm=True, stateful=True).eval()
    cfg = model.model.decoder.config
    cross_shape = (cfg.num_hidden_layers, cfg.num_attention_heads, nm.MAX_ENCODER_FRAMES, cfg.head_dim)
    state_shape = (1, cfg.num_key_value_heads, nm.MAX_DECODER_TOKENS, cfg.head_dim)
    token = torch.tensor([[13764]], dtype=torch.int32)
    position = torch.tensor([0], dtype=torch.int32)
    cross_k = torch.randn(cross_shape)
    cross_v = torch.randn(cross_shape)
    cross_mask = torch.zeros(1, 1, 1, nm.MAX_ENCODER_FRAMES)
    with torch.no_grad():
        traced = torch.jit.trace(module, (token, position, cross_k, cross_v, cross_mask), check_trace=False)
    dtype = np.float16 if precision == ct.precision.FLOAT16 else np.float32
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.TensorType(name="token", shape=token.shape, dtype=np.int32),
            ct.TensorType(name="position", shape=position.shape, dtype=np.int32),
            ct.TensorType(name="cross_k", shape=cross_shape, dtype=dtype),
            ct.TensorType(name="cross_v", shape=cross_shape, dtype=dtype),
            ct.TensorType(name="cross_mask", shape=cross_mask.shape, dtype=dtype),
        ],
        outputs=[
            ct.TensorType(name="next_token", dtype=np.int32),
            ct.TensorType(name="next_logprob", dtype=np.float32),
        ],
        states=[
            ct.StateType(wrapped_type=ct.TensorType(shape=state_shape, dtype=dtype), name=f"self_{kind}{i}")
            for i in range(cfg.num_hidden_layers)
            for kind in ("k", "v")
        ],
        minimum_deployment_target=TARGET,
        compute_precision=precision,
        convert_to="mlprogram",
    )
    save(mlmodel, out, name, "one greedy decoder step with the self-attention cache as state", which)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", choices=list(MODELS), default="nano")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--only", choices=["frontend", "encoder", "decoder"], action="append")
    parser.add_argument("--float32", action="store_true", help="also write a float32 Encoder32 for debugging")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    parts = args.only or ["frontend", "encoder", "decoder"]
    which = args.model
    processor, model = load(which)
    if "frontend" in parts:
        export_frontend(processor, args.out, which)
    if "encoder" in parts:
        export_encoder(model, args.out, which=which)
        if args.float32:
            export_encoder(model, args.out, ct.precision.FLOAT32, "Encoder32", which)
    if "decoder" in parts:
        # No float32 decoder: Core ML state has to be float16 ("State only support fp16 dtype").
        export_decoder(model, args.out, which=which)


if __name__ == "__main__":
    main()
