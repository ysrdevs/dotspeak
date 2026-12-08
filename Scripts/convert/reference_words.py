"""Transcribe a WAV file with the Core ML models of Cohere Transcribe 2 and time
its words (start and end in seconds).

Needs only numpy and coremltools, plus the files of the export:
Frontend, Encoder, Decoder, spec.json, vocab.json (see reference.py) and
Timing.mlmodelc, timing.json (export_timing.py).

  python reference_words.py clip.wav --language en
  python reference_words.py clip.wav --model 2b --encoder Encoder8 --decoder Decoder8 --timing Timing8

The text comes from reference.py, unchanged: same models, same greedy loop.
The times are those of the original's 80 ms mode (the word timestamp head
alone, `return_word_timestamp_logits=True`):

  1. Timing.mlmodelc turns the features of the window into log-probabilities
     of the CTC classes for every encoder frame (80 ms).
  2. The text is cut into words (pieces of the tokenizer for Chinese and
     Japanese) and every word is spelled in CTC classes (`labels`).
  3. A forced alignment (Viterbi, ctc_align.py) says which frames each label
     takes. A word starts with its first label and ends with its last.

Words without a label (punctuation on its own) get no time and are left out.
"""

import argparse
import json
import time
import unicodedata
from pathlib import Path

import numpy as np

import ctc_align
from reference import FOLDERS, Transcriber, detokenize, is_cjk_text, join_chunks, models_folder, read_wav, split_long_audio


# ---------------------------------------------------------------- text to labels

def bpe(ids, merges):
    """Byte-pair merging as in the `tokenizers` library. `ids` are the ids of
    the single characters; `merges` maps (left, right) to (rank, merged id).
    The pair with the lowest rank is merged first, the leftmost first among
    equals. The queue may hold entries that are out of date; one is still used
    if the pair now at its place merges into the same id (as the library does).
    """
    symbols = list(ids)
    count = len(symbols)
    previous = list(range(-1, count - 1))
    following = list(range(1, count)) + [-1]
    alive = [True] * count
    queue = []  # (rank, position, merged id)
    for i in range(count - 1):
        hit = merges.get((symbols[i], symbols[i + 1]))
        if hit:
            queue.append((hit[0], i, hit[1]))
    while queue:
        best = min(range(len(queue)), key=lambda q: queue[q][:2])
        _, at, merged = queue.pop(best)
        if not alive[at] or following[at] == -1:
            continue
        right = following[at]
        hit = merges.get((symbols[at], symbols[right]))
        if hit is None or hit[1] != merged:
            continue
        symbols[at] = merged
        alive[right] = False
        following[at] = following[right]
        if following[at] != -1:
            previous[following[at]] = at
        if previous[at] != -1:
            hit = merges.get((symbols[previous[at]], symbols[at]))
            if hit:
                queue.append((hit[0], previous[at], hit[1]))
        if following[at] != -1:
            hit = merges.get((symbols[at], symbols[following[at]]))
            if hit:
                queue.append((hit[0], at, hit[1]))
    return [s for s, keep in zip(symbols, alive) if keep]


class Tokens:
    """One of the two tokenizers: characters to ids, then merges. A character
    that is not in the vocabulary becomes its UTF-8 bytes (ids byte_first_id + byte)."""

    def __init__(self, vocab, merges, byte_first_id):
        self.single = {token: i for i, token in enumerate(vocab) if token is not None and len(token) == 1}
        self.merges = {(a, b): (rank, c) for rank, (a, b, c) in enumerate(merges)}
        self.byte_first_id = byte_first_id

    def encode(self, text):
        ids = []
        for ch in text:
            if ch in self.single:
                ids.append(self.single[ch])
            else:
                ids.extend(self.byte_first_id + b for b in ch.encode("utf-8"))
        return bpe(ids, self.merges)


def is_digit(ch):
    return unicodedata.category(ch) in ("Nd", "No")


def clusters(text):
    """A character with the combining marks that follow it (enough of Unicode's
    grapheme clusters for the letters of `recompose`; in Swift: a Character)."""
    out = []
    for ch in text:
        if out and unicodedata.category(ch)[0] == "M":
            out[-1] += ch
        else:
            out.append(ch)
    return out


def ctc_text(word, recompose):
    """What the CTC head spells for a word: lower case, no punctuation.
    The steps of the original, in its order:
      - NFKC, then Unicode case folding (ß becomes ss, ς becomes σ)
      - every run of white space becomes one space
      - U+066B (Arabic decimal separator) between two digits becomes "."
      - characters of the Unicode categories C, P and S are dropped, except a
        "." that stands between two digits (category Nd or No), which stays
      - white space at both ends is dropped
      - a few letters that case folding took apart are put together again
        (`recompose`), but only in clusters shorter than 6 UTF-8 bytes
    """
    s = unicodedata.normalize("NFKC", word).casefold()
    out = []
    for ch in s:  # white space
        if ch.isspace():
            if not (out and out[-1] == " "):
                out.append(" ")
        else:
            out.append(ch)
    s = out
    for i in range(1, len(s) - 1):  # Arabic decimal separator
        if s[i] == "٫" and is_digit(s[i - 1]) and is_digit(s[i + 1]):
            s[i] = "."
    kept = []
    for i, ch in enumerate(s):
        if ch == ".":
            if 0 < i < len(s) - 1 and is_digit(s[i - 1]) and is_digit(s[i + 1]):
                kept.append(ch)
        elif unicodedata.category(ch)[0] not in "CPS":
            kept.append(ch)
    s = "".join(kept).strip()
    out = []
    for cluster in clusters(s):
        if len(cluster.encode("utf-8")) < 6:
            hit = next((recompose[cluster[:n]] for n in range(1, len(cluster) + 1) if cluster[:n] in recompose), None)
            if hit is not None:
                cluster = hit  # the shortest sequence that is in the table replaces the whole cluster
        out.append(cluster)
    return "".join(out)


class WordLabels:
    """Cuts a text into words and spells each in CTC classes."""

    def __init__(self, tables, vocab):
        self.blank = tables["ctc"]["blank_id"]
        self.marker = tables["ctc"]["word_start_marker"]
        self.no_space = set(tables["ctc"]["token_by_token_languages"])
        self.recompose = {"".join(map(chr, k)): "".join(map(chr, v)) for k, v in tables["recompose"]}
        self.ctc = Tokens(tables["vocab"], tables["merges"], tables["ctc"]["byte_first_id"])
        self.text = Tokens(vocab, tables["text_merges"], tables["text"]["byte_first_id"])
        self.text_vocab = vocab
        self.text_bytes = range(tables["text"]["byte_first_id"], tables["text"]["byte_first_id"] + 256)

    def token_by_token(self, text, language):
        return language in self.no_space or (language is None and is_cjk_text(text))

    def split(self, text, token_by_token):
        """The words to time. Chinese and Japanese: the pieces the tokenizer
        cuts the text into. Otherwise: what stands between spaces."""
        if not token_by_token:
            return text.split(" ")
        words = []
        for i in self.text.encode(self.marker + text.replace(" ", self.marker)):
            if i in self.text_bytes:
                words.append("�")  # a single byte of a character outside the vocabulary: no label, no time
            else:
                piece = self.text_vocab[i].replace(self.marker, " ")
                words.append(piece[1:] if piece.startswith(" ") else piece)
        return words

    def labels(self, word):
        s = ctc_text(word, self.recompose)
        if not s:
            return []
        ids = self.ctc.encode(self.marker + s.replace(" ", self.marker))
        return [i for i in ids if i != self.blank]

    def words(self, text, language):
        """[(word, labels)] for every word of the text, in order."""
        return [(w, self.labels(w)) for w in self.split(text, self.token_by_token(text, language))]


# ---------------------------------------------------------------- times

def time_words(words, log_probs, valid_mel_frames, tables):
    """words: [(word, labels)]. log_probs: (frames, classes) float32, the first
    ceil(valid_mel_frames / 8) rows of Timing's output.
    Returns ([(word, start, end)], error or None), seconds from the start of
    the window, on the 10 ms grid."""
    c = tables["ctc"]
    factor = c["subsampling_factor"]
    labels = [label for _, word_labels in words for label in word_labels]
    if not labels:
        return [], None
    repeats = sum(a == b for a, b in zip(labels, labels[1:]))
    frames = len(log_probs)
    # A label needs a frame, and one more between two equal labels. If the
    # frames do not suffice (fast speech), every frame is used twice.
    split = next((n for n in (1, 2) if frames * n >= len(labels) + repeats), None)
    if split is None:
        return [], f"{frames} frames are too few for {len(labels)} labels with {repeats} repeats"
    if split > 1:
        log_probs = np.repeat(log_probs, split, axis=0)
    path = ctc_align.forced_align(log_probs, labels, c["blank_id"])
    spans = iter(ctc_align.merge_spans(path, c["blank_id"]))
    step = factor // split  # mel frames per aligned frame
    seconds = c["mel_frame_seconds"]
    timed = []
    for word, word_labels in words:
        mine = [next(spans) for _ in word_labels]
        if mine:
            start = mine[0][0] * step
            end = min(mine[-1][1] * step, valid_mel_frames)  # the last frame can pass the end of the audio
            timed.append((word, round(start * seconds, 2), round(end * seconds, 2)))
    return timed, None


class WordTranscriber(Transcriber):
    def __init__(self, models, units="CPU_AND_GPU", decoder_units=None, numpy_mel=False,
                 encoder="Encoder", decoder="Decoder", timing="Timing", timing_units=None):
        super().__init__(models, units, decoder_units, numpy_mel, encoder, decoder)
        models = Path(models)
        self.tables = json.loads((models / "timing.json").read_text())
        self.word_labels = WordLabels(self.tables, self.vocab)
        self.timing = self._load(models, timing, timing_units or units)

    def transcribe_chunk_words(self, chunk, language=None, mode="verbatim"):
        """One window of at most 35 s: (text, tokens, words, error, timing)."""
        timing = {}
        start = time.perf_counter()
        features, mask = self.features(chunk)
        timing["features"] = time.perf_counter() - start
        start = time.perf_counter()
        enc = self._predict(self.encoder, {"input_features": features, "feature_mask": mask})
        timing["encoder"] = time.perf_counter() - start
        start = time.perf_counter()
        tokens, _ = self.decode(enc["cross_k"], enc["cross_v"], enc["cross_mask"], self.prompt(language, mode))
        timing["decoder"] = time.perf_counter() - start
        text = detokenize(tokens, self.vocab, self.spec)

        start = time.perf_counter()
        log_probs = self._predict(self.timing, {"input_features": features, "feature_mask": mask})["ctc_logprobs"][0]
        timing["timing_model"] = time.perf_counter() - start
        start = time.perf_counter()
        valid = len(chunk) // self.spec["mel"]["hop_length"]
        frames = -(-valid // self.tables["ctc"]["subsampling_factor"])
        words, error = time_words(self.word_labels.words(text, language), log_probs[:frames], valid, self.tables)
        timing["alignment"] = time.perf_counter() - start
        return text, tokens, words, error, timing

    def transcribe_words(self, audio, language=None, mode="verbatim"):
        """(text, [(word, start, end)], per-window results). Windows after the
        first get the length of the windows before them added to their times."""
        if language == "auto":
            language = None
        min_samples = self.spec["chunking"]["min_samples"]
        if len(audio) < min_samples:
            audio = np.pad(audio, (0, min_samples - len(audio)))
        results, words, offset = [], [], 0.0
        for chunk in split_long_audio(audio, self.spec):
            r = self.transcribe_chunk_words(chunk, language, mode)
            results.append(r)
            words += [(w, round(offset + s, 2), round(offset + e, 2)) for w, s, e in r[2]]
            offset += len(chunk) / self.spec["sample_rate"]
        return join_chunks([r[0] for r in results], language), words, results


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("wav")
    parser.add_argument("--model", choices=list(FOLDERS), default="nano")
    parser.add_argument("--models", default=None, help="folder of the Core ML files; models/<the --model folder> if left out")
    parser.add_argument("--language", default=None, help="ISO-639-1 code; leave out (or 'auto') to let the model detect it")
    parser.add_argument("--mode", default="verbatim", choices=["verbatim", "clean"])
    parser.add_argument("--units", default="CPU_AND_GPU", choices=["ALL", "CPU_AND_GPU", "CPU_AND_NE", "CPU_ONLY"])
    parser.add_argument("--decoder-units", default=None, choices=["ALL", "CPU_AND_GPU", "CPU_AND_NE", "CPU_ONLY"])
    parser.add_argument("--timing-units", default=None, choices=["ALL", "CPU_AND_GPU", "CPU_AND_NE", "CPU_ONLY"])
    parser.add_argument("--encoder", default="Encoder")
    parser.add_argument("--decoder", default="Decoder")
    parser.add_argument("--timing", default="Timing")
    parser.add_argument("--json", action="store_true", help="print {text, words} as JSON")
    args = parser.parse_args()

    t = WordTranscriber(args.models or models_folder(args.model), args.units, args.decoder_units, False,
                        args.encoder, args.decoder, args.timing, args.timing_units)
    text, words, results = t.transcribe_words(read_wav(args.wav), args.language, args.mode)
    if args.json:
        print(json.dumps({"text": text, "words": [{"word": w, "start": s, "end": e} for w, s, e in words]}, ensure_ascii=False))
        return
    print(text)
    for word, start, end in words:
        print(f"{start:7.2f} {end:7.2f}  {word}")
    for r in results:
        if r[3]:
            print("not timed:", r[3])


if __name__ == "__main__":
    main()
