# Cohere Transcribe 2 to Core ML

Converts the two Cohere Transcribe 2 models (both Apache 2.0) into Core ML:

| `--model` | Hugging Face repo | Converted revision | Output folder | Weights to download |
| --- | --- | --- | --- | --- |
| `nano` (default) | `CohereLabs/cohere-transcribe-2.0-nano` | `5c711e69110b7a9759876fe2e1ad4d831ab7bdc8` | `models/transcribe2-nano/` | 880 MB |
| `2b` | `CohereLabs/cohere-transcribe-2.0` | `48365bd792a8542f8a833ee468c261106a9dc80d` | `models/transcribe2/` | 4.3 GB |

The revisions are pinned in `MODELS` in `export.py`. The two models share the
feature extractor, the tokenizer, the prompt, the 14 languages and the 35 s
window; the 2B model has a wider and deeper encoder (48 layers of 1280 instead
of 24 of 768) and 8 decoder layers instead of 4. Its results are in
[The 2B model](#the-2b-model) below.

## Files

| File | What it does |
| --- | --- |
| `nano_modules.py` | The model rewritten as three fixed-shape torch modules (frontend, encoder, one decoder step) that take their weights from the original. Sizes come from the model's own config, so it serves both models. |
| `export.py` | Downloads the weights, converts the three modules, writes `.mlpackage` and `.mlmodelc`. |
| `make_spec.py` | Writes `spec.json`, `vocab.json`, `mel_filters.f32`. |
| `quantize.py` | Writes the smaller weight variants: `Encoder8` and `Decoder8`, with `--bits` `Encoder6` and `Encoder4`, and with `--only Timing` `Timing8` and `Timing6`. |
| `reference.py` | Transcribes a WAV with the Core ML files only (numpy + coremltools). The one to port. |
| `verify_torch.py` | Runs the original PyTorch model over a folder of clips. |
| `verify_coreml.py` | Runs `reference.py` over the same clips, compares, times. |
| `bench.swift` | The same loop in Swift, for timing, memory and a token check. Not part of the app. |
| `timing_modules.py` | The word timestamp head as one more fixed-shape torch module: the subsampler, the first 9 encoder blocks and the head. |
| `export_timing.py` | Converts it (`Timing`) and writes `timing.json`, the tables the word times need. |
| `ctc_align.py` | The forced alignment in numpy. |
| `reference_words.py` | `reference.py` plus the start and end of every word, with the Core ML files only. The one to port for word times. |
| `verify_words_torch.py` | The original's word times for a folder of clips. |
| `verify_words_coreml.py` | Runs `reference_words.py` over the same clips and compares. |
| `words.swift` | `reference_words.py` in Swift, to check a port against and for timing. Not part of the app. |

## Environment

Python 3.12.9, in a virtual environment of its own:

```sh
python3.12 -m venv venv
venv/bin/pip install torch==2.7.1 coremltools==9.0 numpy==2.3.5 \
    huggingface_hub safetensors==0.8.0 tokenizers==0.23.3 soundfile==0.14.0 librosa==1.0.1
venv/bin/pip install https://github.com/huggingface/transformers/archive/1c5aa9c04e8123fb20d57a86d55d9c2d01d5ff49.zip
```

The model class (`cohere_asr_v2`) was not in a transformers release yet, so
transformers comes from its main branch (reports itself as 5.28.0.dev0).
coremltools warns that torch 2.7.1 and this scikit-learn are untested; both
warnings are harmless here.

`reference.py` and `verify_coreml.py` need only `numpy` and `coremltools`.

Set `HF_HOME` to choose where the weights are cached. Neither repo is gated; no
login is needed.

## Run

```sh
OUT=../../models/transcribe2-nano

python export.py --out $OUT          # Frontend, Encoder, Decoder  (a few minutes)
python make_spec.py --out $OUT       # after export.py; run again after quantize.py to list the variants
python quantize.py --models $OUT     # Encoder8, Decoder8          (a few minutes)
python make_spec.py --out $OUT

python reference.py clip.wav --language en --mode clean
```

The 2B model, the same way:

```sh
OUT=../../models/transcribe2

python export.py --model 2b --out $OUT                  # 2 minutes, 27 GB of memory at its peak
python quantize.py --models $OUT                        # Encoder8, Decoder8   (5 minutes)
python quantize.py --models $OUT --only Encoder --bits 6    # Encoder6         (3 minutes)
python quantize.py --models $OUT --only Encoder --bits 4    # Encoder4         (3 minutes)
python make_spec.py --model 2b --out $OUT

python reference.py clip.wav --model 2b --encoder Encoder8 --decoder Decoder8 --decoder-units CPU_ONLY --language en
```

`export.py --only frontend|encoder|decoder` converts one model.
`export.py --float32` also writes a float32 `Encoder32` for debugging. There is
no float32 decoder: Core ML state has to be float16.

## Check

```sh
CLIPS=$OUT/testdata      # 16 kHz WAVs named <language>_<anything>.wav or silence_<anything>.wav

python verify_torch.py  --clips $CLIPS --out torch_results.json
python verify_coreml.py --clips $CLIPS --torch torch_results.json --units CPU_AND_GPU --out coreml_gpu.json
python verify_coreml.py --clips $CLIPS --torch torch_results.json --units CPU_AND_GPU --decoder-units CPU_ONLY \
    --encoder Encoder8 --decoder Decoder8 --out coreml_8bit.json
```

Add `--model 2b` to both for the 2B model (`verify_coreml.py` then reads
`models/transcribe2/`; `--models <folder>` names any other folder).
`verify_torch.py --expected $CLIPS/expected.json` also writes the results in the
layout of `testdata/expected.json`.

Run the two in separate processes: torch and Core ML in one process crashed here.
`verify_coreml.py` prints how many of the runs gave the same text and the same
token ids as PyTorch, plus load time, per-clip times and peak memory.
`testdata/expected.json` holds the PyTorch results for the bundled clips.

Test clips were made with `say -v <voice> -o clip.wav --data-format=LEI16@16000 "<text>"`;
the others come from `tests/audio` in the model repo.

```sh
xcrun swiftc -O -o /tmp/transcribe-bench bench.swift
/tmp/transcribe-bench $OUT $CLIPS/en_17s.wav CPU_AND_GPU CPU_ONLY en verbatim
/tmp/transcribe-bench $OUT $CLIPS/en_17s.wav CPU_AND_GPU CPU_ONLY en verbatim 8      # Encoder8 + Decoder8
/tmp/transcribe-bench $OUT $CLIPS/en_17s.wav CPU_ONLY CPU_ONLY en verbatim 6 8       # Encoder6 + Decoder8
```

Every program that loads a model leaves Core ML's compiled copy of it in
`~/Library/Caches/<program name>/com.apple.e5rt.e5bundlecache`, one per model
file and compute unit, each about as large as the model (larger on the CPU for
palettized weights, which are stored expanded). Checking every variant of the 2B
model on every unit filled about 100 GB there; delete the folders of `python`
and of the bench program when done.

## Word timestamps

The original times words with two heads on the encoder. The word timestamp head
(CTC, 14965 classes) reads the output of the 9th encoder block and gives, for
every 80 ms encoder frame, a score for each piece of a word; a forced alignment
of the text against these scores says which frames each word takes. The word
boundary head then moves each edge to a 10 ms position, from the output of
block 19 (25 in the 2B model) and the mel features.

`Encoder` and its variants hand out only what the decoder needs, not the output
of block 9, so the times need a model file of their own. `Timing` is the
subsampler, encoder blocks 1 to 9, the word timestamp head and a log-softmax. It
takes the two outputs of `Frontend`, as the encoder does, and returns
`ctc_logprobs`, `(1, 438, 14965)` float32: the original's 80 ms mode
(`return_word_timestamp_logits=True`). It runs beside the encoder and decoder
and changes nothing in the text. `timing.json` holds what the alignment needs
besides: the constants, the CTC vocabulary and the merge tables of the two
tokenizers (the same for both models), so no tokenizer library is needed.

```sh
python export_timing.py --out $OUT                        # Timing, timing.json   (half a minute)
python quantize.py --models $OUT --only Timing            # Timing8
python quantize.py --models $OUT --only Timing --bits 6   # Timing6

python reference_words.py clip.wav --language en --encoder Encoder8 --decoder Decoder8 --decoder-units CPU_ONLY \
    --timing Timing8 --timing-units CPU_ONLY

python verify_words_torch.py  --clips $CLIPS --out torch_words.json
python verify_words_coreml.py --clips $CLIPS --torch torch_words.json --encoder Encoder8 --decoder Decoder8 \
    --decoder-units CPU_ONLY --timing Timing8 --timing-units CPU_ONLY --out coreml_words.json

xcrun swiftc -O -o /tmp/transcribe-words words.swift
/tmp/transcribe-words $OUT $CLIPS/en_17s.wav en verbatim 8 Timing8 CPU_ONLY
```

Add `--model 2b` for the 2B model, as above.

The blocks of `Timing` are float16 like the encoder; the head (the last linear
layer and the log-softmax) is float32, as the original keeps it. Its scores
reach 5500 in the Nano test clips and pass 70000 in the 2B ones, more than
float16 can hold (65504): an all-float16 `Timing` of the 2B model gave no
number at all for such frames and put the last word of three clips 1.4 to 4.2 s
off, and an all-float16 Nano one moved 2 % of the words by a frame on the CPU.
The head's weight is stored in float16 and widened when the model is loaded.
`Timing8` and `Timing6` store the weights of the nine blocks as an 8- or 6-bit
palette and leave the head's weight alone: with it in 8 bits 4 % of the Nano
test words moved by a frame, and with the blocks in 4 bits 39 % moved, some by
half a second.

The original aligns with `torchaudio.functional.forced_align`. torchaudio is not
in the environment above; without it `verify_words_torch.py` uses `ctc_align.py`
for that one step and says so. Run that way it gives the word times published in
the repo's `tests/samples.json` (made with torchaudio) for every word of every
repo clip, in both modes: 676 of 676 with Nano, 675 of 675 with the 2B model.

Compared with PyTorch's 80 ms times, with the text from `Encoder8` (GPU) and
`Decoder8` (CPU) and the runs of the text check (each clip in verbatim and
clean mode, with the language given and with auto). In every run the token ids
were the ones `reference.py` gives without the timing step. Runs whose text
differs from PyTorch's have other words to time and are left out here: none of
Nano's 80 runs on its 20 clips, 5 of its 148 on the 37 clips of the 2B model,
5 of the 2B model's 148. In all the others the words were PyTorch's words and
every one got its times. A word counts as the same when its start and its end
both agree; the mean is over all starts and ends.

| Nano | `.mlmodelc` | 20 clips: same words | Mean, worst | 37 clips: same words | Mean, worst |
| --- | --- | --- | --- | --- | --- |
| `Timing` (GPU) | 296 MB | 2940 of 2940 | 0, 0 ms | | |
| `Timing8` (GPU) | 160 MB | 2936 | 0.05, 80 ms | 4058 of 4070 | 0.12, 80 ms |
| `Timing8` (CPU) | | 2940 | 0, 0 ms | | |
| `Timing8` (Neural Engine) | | 2940 | 0, 0 ms | | |
| `Timing6` (GPU) | 126 MB | 2836 | 1.41, 80 ms | 3918 | 1.49, 80 ms |

| 2B | `.mlmodelc` | 37 clips: same words | Mean, worst |
| --- | --- | --- | --- |
| `Timing` (GPU) | 788 MB | 4027 of 4029 | 0.02, 80 ms |
| `Timing8` (GPU) | 414 MB | 3999 | 0.38, 240 ms |
| `Timing8` (CPU) | | 3997 | 0.40, 240 ms |
| `Timing8` (Neural Engine) | | 3979 | 0.73, 560 ms |
| `Timing6` (GPU) | 320 MB | 3884 | 1.92, 560 ms |
| Nano's `Timing8` (GPU) | 160 MB | 2996 | 12.2, 480 ms |

The last row is Nano's file timing the 2B model's text, which works because the
two models share the features and the CTC classes. It is another model, so a
quarter of the words sit one frame from where the 2B model's own head puts them
and a few further; measured against PyTorch's 10 ms times it is as near as the
2B model's own `Timing8` (23.4 ms on average against 23.0).

What the timing step costs, in Swift on the Mac Studio described below, for one
35 s window:

| `Timing8` | CPU_ONLY | CPU_AND_GPU | CPU_AND_NE |
| --- | --- | --- | --- |
| Nano: one window | 57 ms | 19 ms | 26 ms |
| 2B: one window | 100 ms | 33 ms | 47 ms |
| Nano: load, first time ever / later | 0.6 / 0.01 s | 0.4 / 0.07 s | 5.2 / 0.05 s |
| 2B: load, first time ever / later | 1.2 / 0.01 s | 0.6 / 0.10 s | 7.1 / 0.05 s |
| Nano: memory of its own it adds, peak | 145 MB | 310 MB | 70 MB |
| 2B: memory of its own it adds, peak | 125 MB | 390 MB | 50 MB |

Cutting the text into words and spelling them takes 0.5 ms, the alignment 1 ms
(a full window, 104 words). For comparison, the text of that window takes
0.39 s with Nano and 0.78 s with the 2B model. On the GPU the first call after
every load takes 0.15 s longer. `Timing6` and the float16 `Timing` are for the
CPU and the Neural Engine, where they behave as `Timing8`: on the GPU their peak
resident memory is 2 GB for Nano and 5 to 6 GB for the 2B model, against 0.3 and
0.7 GB for `Timing8` (compare `Encoder6` and `Encoder` under Memory below), and
their first call takes 0.3 to 2 s.

What to use: `Timing8`, on `cpuOnly` or `cpuAndNeuralEngine`. For the 2B model
Nano's `Timing8` is the smaller choice, at the price shown in the table above.

Dotspeak uses Nano's `Timing8` and `timing.json` for both models, on `cpuOnly`,
kept in a folder of their own (`transcribe2-words`) and fetched only when word
times are asked for in Settings. `Sources/Dotspeak/Speech/WordClock.swift` is
`words.swift` as the app has it.

Not converted: the word boundary head. Its 10 ms times would need 19 of the 24
encoder blocks (25 of 48) a second time, or a replacement for `Encoder8` with
two more outputs. In PyTorch the 80 ms times are on average 22 ms from the 10 ms
ones in the Nano runs (at most 240 ms) and 23 ms in the 2B runs (at most 350 ms).

## The 2B model

Converted and measured on a Mac Studio M3 Ultra (24 + 8 cores, 512 GB), macOS
27.2. Minimum system for the models: macOS 15 (the decoder keeps its cache in
Core ML state).

Everything a caller needs is the same as for Nano except the decoder's size:
`cross_k` and `cross_v` are `(8, 8, 438, 128)` instead of `(4, 8, 438, 128)`,
and the decoder has 16 state buffers (`self_k0`...`self_k7`,
`self_v0`...`self_v7`) instead of 8. `spec.json` differs from Nano's in those
shapes and the model id only; `vocab.json` and `mel_filters.f32` are the same
files.

### Size

| Model | Weights | `.mlmodelc` |
| --- | --- | --- |
| `Frontend` | float32 | 3.5 MB |
| `Encoder` | float16 | 3.99 GB |
| `Encoder8` | 8-bit palette | 2.00 GB |
| `Encoder6` | 6-bit palette | 1.50 GB |
| `Encoder4` | 4-bit palette | 1.00 GB |
| `Decoder` | float16 | 269 MB |
| `Decoder8` | linear int8 | 135 MB |

### Same text as the original

37 clips (the 20 of Nano, plus one spoken by `say` and one from the model repo
for each of ar, el, it, ko, nl, pl, pt, vi, and one more zh from the repo), each
in verbatim and clean mode, with the language given and with auto: 148 runs.
The PyTorch results for the 30 runs on repo clips with the language given are
word for word the transcripts published in the repo's `tests/samples.json`.

Runs with the same text as PyTorch float32 (the token ids were the same exactly
when the text was):

| Encoder (on) | Decoder (on) | Same text | Language given: verbatim, clean | Auto: verbatim, clean |
| --- | --- | --- | --- | --- |
| `Encoder` (CPU) | `Decoder` (CPU) | 146 of 148 | 36, 37 of 37 | 37, 36 of 37 |
| `Encoder` (GPU) | `Decoder` (CPU) | 144 | 35, 36 | 37, 36 |
| float32 `Encoder32` (CPU) | `Decoder` (CPU) | 144 | 35, 36 | 37, 36 |
| `Encoder` (CPU) | `Decoder8` (CPU) | 146 | 37, 37 | 36, 36 |
| `Encoder8` (GPU) | `Decoder` (CPU) | 142 | 34, 34 | 37, 37 |
| `Encoder8` (GPU) | `Decoder8` (CPU) | 143 | 36, 34 | 36, 37 |
| `Encoder8` (CPU) | `Decoder8` (CPU) | 143 | 35, 34 | 37, 37 |
| `Encoder6` (CPU) | `Decoder8` (CPU) | 123 | 30, 31 | 31, 31 |
| `Encoder4` (GPU or Neural Engine) | `Decoder8` (CPU) | 44 | 11, 11 | 11, 11 |
| `Encoder8` (GPU) | `Decoder8` (Neural Engine) | 144 | 36, 34 | 37, 37 |
| `Encoder8` (GPU) | `Decoder` (GPU) | 142 | 34, 34 | 37, 37 |
| linear int8 encoder (GPU), not kept | `Decoder8` (CPU) | 137 | 34, 35 | 35, 33 |
| linear int8 encoder (CPU), not kept | `Decoder8` (CPU) | 134 | 34, 34 | 32, 34 |

No variant gives 148 of 148, the float16 and float32 encoders included (the
decoder and what the encoder hands it are float16 in every case). PyTorch
itself is steady on the CPU: run again with its other attention implementation
(`sdpa` instead of `eager`, float32) it gave the same tokens in 148 of 148. So
the few differences come from the Core ML side, not from PyTorch. PyTorch on the
GPU (MPS) could not be compared: the process died after 3 runs (exit 133).

All differences of `Encoder8` + `Decoder8` (encoder on the GPU, decoder on the
CPU), 5 runs in 3 clips:

| Clip, language, mode | PyTorch | Core ML |
| --- | --- | --- |
| `en_us-1852__row_000300.wav`, en, verbatim and clean | `...on particular issues. (RockTiv, 2002)` | `...on particular issues. Eroctive 2002.` |
| `pl_07s.wav`, pl clean and auto verbatim | `Dzień dobry, chciałbym...` | `Dzień dobry. Chciałbym...` |
| `pl_pl-1769__row_000040.wav`, pl, clean | `...w III wieku p.n.e. jest...` | `...w III wieku p.n. erą jest...` |

The speaker of the first says "Oravec 2002"; the repo's `tests/samples.json`
lists this clip as one where Cohere's own two implementations of the model
disagree, NeMo writing `Eroctive 2002.` and transformers `(RockTiv, 2002)`. In
the two Polish clips Core ML writes what PyTorch itself writes for the same clip
in its other runs (`Dzień dobry. Chciałbym` with pl verbatim, `p.n. erą` in the
three other runs).

The float16 pair differs in a comma (`the 14th, at 3:30` in `en_05s.wav`, auto
clean), in the same Polish greeting (a comma where PyTorch has the period, pl
verbatim), and on the GPU in a Japanese comma (`ja_jp-1744__row_000641.wav`).
`Encoder6` goes further, 25 runs in 8 clips: commas and periods, the citation
above, one dropped Arabic word (`أو`), and `p.n.e.` written out as `przed naszą
erą`. `Encoder4` writes other words (`Digital dictation should feel instant`
for `Push to talk dictation should feel instant`). Linear int8 for the encoder,
which lost to the palette for Nano too, loses here as well.

### Speed

Swift (`bench.swift`), best of three runs after the first, no other load on the
Mac. The encoder always works on a full 35 s window, so its time does not depend
on the length of the clip; the 58.7 s clip is two windows. Milliseconds:

| One 35 s window | CPU_ONLY | CPU_AND_GPU | CPU_AND_NE | ALL |
| --- | --- | --- | --- | --- |
| `Encoder` | 463 | 116 | 460 (runs on the CPU) | 116 (GPU) |
| `Encoder8` | 460 | 132 | 460 (runs on the CPU) | 133 (GPU) |
| `Encoder6` | 462 | 116 | 460 (runs on the CPU) | 116 (GPU) |
| `Encoder4` | 642 | 130 | 183 (Neural Engine) | 183 (Neural Engine) |

| One decoder step (one token) | CPU_ONLY | CPU_AND_GPU | CPU_AND_NE | ALL |
| --- | --- | --- | --- | --- |
| `Decoder` | 4.25 | 3.4 | 4.1 | 3.4 |
| `Decoder8` | 4.25 | 9.6 | 3.65 | 9.6 |

Core ML plans no operation of `Encoder`, `Encoder8` or `Encoder6` for the Neural
Engine (`MLComputePlan`); only the 1 GB `Encoder4` runs there.

Seconds from audio to text, the frontend (3 ms) included:

| Encoder (on) + decoder (on) | 5 s clip, 29 steps | 17 s, 76 | 34 s, 147 | 58.7 s, 226 |
| --- | --- | --- | --- | --- |
| `Encoder8` (GPU) + `Decoder8` (CPU) | 0.26 | 0.46 | 0.76 | 1.23 |
| `Encoder8` (GPU) + `Decoder8` (Neural Engine) | 0.25 | 0.41 | 0.68 | 1.09 |
| `Encoder8` (GPU) + `Decoder` (GPU) | 0.23 | 0.39 | 0.64 | 1.03 |
| `Encoder8` (GPU) + `Decoder8` (GPU) | 0.41 | 0.86 | 1.54 | 2.43 |
| `Encoder8` (CPU) + `Decoder8` (CPU) | 0.59 | 0.79 | 1.08 | 1.90 |
| `Encoder8` (CPU_AND_NE) + `Decoder8` (CPU) | 0.59 | 0.78 | 1.10 | 1.91 |
| `Encoder` (GPU) + `Decoder8` (CPU) | 0.25 | 0.46 | 0.74 | 1.20 |
| `Encoder` (CPU) + `Decoder8` (CPU) | 0.59 | 0.79 | 1.10 | 1.93 |
| `Encoder6` (GPU) + `Decoder8` (CPU) | 0.24 | 0.44 | 0.76 | 1.20 |
| `Encoder4` (Neural Engine) + `Decoder8` (CPU) | 0.30 | 0.49 | 0.80 | 1.34 |

The first call after loading is slower on the GPU, in every launch: 1.7 s more
for `Encoder8` and `Encoder4`, 5 to 7 s more for `Encoder`, 12.4 s more for
`Encoder6`. Run one window of silence after loading.

### Loading

Seconds to load one model in a fresh process: the first time ever from its
folder / in later launches. The files were in the system's file cache both
times (reading 2 GB from a cold disk comes on top and was not measured).

| | CPU_ONLY | CPU_AND_GPU | CPU_AND_NE | ALL |
| --- | --- | --- | --- | --- |
| `Encoder` | 8.1 / 0.00 | 9.5 / 0.63 | 9.4 / 0.16 | 10.8 / 0.80 |
| `Encoder8` | 8.8 / 0.00 | 6.1 / 0.33 | 10.7 / 0.17 | 8.0 / 0.52 |
| `Encoder6` | 5.5 / 0.00 | 5.9 / 0.27 | 7.5 / 0.18 | 7.1 / 0.44 |
| `Encoder4` | 7.1 / 0.00 | 4.3 / 0.19 | 36.7 / 0.19 | 38.2 / 0.18 |
| `Decoder` | 0.61 / 0.00 | 0.70 / 0.07 | 2.9 / 0.04 | 1.1 / 0.10 |
| `Decoder8` | 0.48 / 0.00 | 0.50 / 0.06 | 3.9 / 0.04 | 2.1 / 0.08 |

### Memory

Of the Swift bench process with the encoder named and `Decoder8` on the CPU.
"Own" is the process's peak memory footprint (what Activity Monitor shows);
"resident" also counts the pages of mapped weight files, which the system can
drop and read again.

| Encoder (on) | Own, peak | Resident, peak | What the rest is |
| --- | --- | --- | --- |
| `Encoder8` (GPU) | 0.85 GB | 3.8 GB | 2.2 GB of mapped weights; own memory falls to 0.2 GB after the first call |
| `Encoder8` (CPU) | 0.2 GB | 4.3 GB (5.9 GB at the first load ever) | 4.1 GB: Core ML's cached copy, the palette expanded to float16 |
| `Encoder` (CPU) | 0.2 GB | 4.3 GB (7.7 GB at the first load ever) | the float16 weights |
| `Encoder` (GPU) | 0.9 GB | 31.3 GB | 544 temporary files of 64 MB each, written to `TMPDIR` in every launch |
| `Encoder6` (GPU) | 1.0 GB | 26.9 GB | the same kind of temporary files |
| `Encoder6` (CPU) | 0.2 GB | 4.3 GB | as `Encoder8` |
| `Encoder4` (GPU) | 0.9 GB | 1.9 GB | 1.2 GB of mapped weights |
| `Encoder4` (Neural Engine) | 0.1 GB | 0.4 GB (1.1 GB at the first load ever) | plus 1.2 GB held by the Neural Engine outside the process |

So the float16 `Encoder` and `Encoder6` are for the CPU only: on the GPU every
launch writes about 30 GB of temporary files before the first result.

On disk, beside the model files, Core ML keeps its compiled copy in
`~/Library/Caches/<app>/com.apple.e5rt.e5bundlecache`: 2.1 GB for `Encoder8` on
the GPU with `Decoder8` and `Frontend` on the CPU (2.0 GB for the encoder,
0.27 GB for the decoder, whose int8 weights are stored there as float16). With
`Encoder8` on the CPU it is 3.7 GB for the encoder instead.

### What to use

`Encoder8` on `cpuAndGPU` with `Decoder8` on `cpuOnly`, as for Nano: a 2.14 GB
download (2.00 GB + 135 MB + 3.5 MB), 0.46 s for a 17 s recording on this Mac,
under 1 GB of memory of its own and about 3 GB with the mapped weights. Nothing
smaller keeps the text. `Decoder8` on `cpuAndNeuralEngine` is 0.6 ms a token
faster and as good in the check, at the price of 3.9 s more at the first load.
