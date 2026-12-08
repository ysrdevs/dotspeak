"""The two alignment steps of the word timestamps, in numpy.

  forced_align   which CTC class each frame of the word timestamp head stands
                 for, given the labels of the text (Viterbi)
  merge_spans    the frames of each label
  place_word_boundaries
                 the refinement of the original's 10 ms mode (not needed for
                 the 80 ms times of Timing.mlmodelc)

forced_align and merge_spans do what torchaudio.functional.forced_align and
merge_tokens do, which is what the original calls. reference_words.py uses them
with the Core ML files; verify_words_torch.py uses them in place of torchaudio
when torchaudio is not installed.
"""

import math

import numpy as np


def forced_align(log_probs, labels, blank):
    """log_probs (frames, classes) float32 log-probabilities, labels a list of
    class ids without the blank. Returns the class of every frame (the blank
    between labels), the best path that spells `labels` in order.

    States are blank, label 0, blank, label 1, ..., blank (2 * len(labels) + 1).
    A frame stays in its state, moves on one state, or skips the blank between
    two different labels. Ties go to staying, then to moving one state. All
    sums are float32, as in torchaudio.
    """
    log_probs = np.asarray(log_probs, dtype=np.float32)
    frames = log_probs.shape[0]
    count = len(labels)
    repeats = sum(a == b for a, b in zip(labels, labels[1:]))
    if count == 0 or frames < count + repeats:
        raise ValueError(f"{frames} frames are too few for {count} labels with {repeats} repeats")
    states = 2 * count + 1
    state_class = np.full(states, blank, dtype=np.int64)
    state_class[1::2] = labels
    emit = log_probs[:, state_class]  # (frames, states)
    # may_skip[s]: state s is a label that differs from the label before it
    may_skip = np.zeros(states, dtype=bool)
    may_skip[3::2] = np.asarray(labels[1:]) != np.asarray(labels[:-1])

    minus_inf = np.float32(-np.inf)
    alpha = np.full(states, minus_inf, dtype=np.float32)
    alpha[0] = emit[0, 0]
    alpha[1] = emit[0, 1]
    back = np.zeros((frames, states), dtype=np.int8)
    for t in range(1, frames):
        stay = alpha
        step = np.concatenate(([minus_inf], alpha[:-1]))
        skip = np.where(may_skip, np.concatenate(([minus_inf, minus_inf], alpha[:-2])), minus_inf)
        take_skip = (skip > step) & (skip > stay)
        take_step = ~take_skip & (step > stay) & (step > skip)
        best = np.where(take_skip, skip, np.where(take_step, step, stay))
        back[t] = np.where(take_skip, 2, np.where(take_step, 1, 0))
        alpha = (best + emit[t]).astype(np.float32)
    state = states - 1 if alpha[states - 1] > alpha[states - 2] else states - 2
    path = np.empty(frames, dtype=np.int64)
    for t in range(frames - 1, -1, -1):
        path[t] = state_class[state]
        state -= int(back[t, state])
    return path


def merge_spans(path, blank):
    """(first frame, frame after the last) of every label: each run of equal
    non-blank classes in `path`."""
    spans = []
    start = 0
    for t in range(1, len(path) + 1):
        if t == len(path) or path[t] != path[start]:
            if path[start] != blank:
                spans.append((start, t))
            start = t
    return spans


def place_word_boundaries(start_scores, end_scores, anchors, window, penalty, min_duration):
    """The original's _place_word_boundaries: a start and an end for every word,
    start_1 < end_1 <= start_2 < ..., every word at least min_duration frames,
    each within `window` frames of its anchor, maximising the scores minus
    `penalty` per frame moved. Returns [(start, end)] or None."""
    if not anchors:
        return []
    positions_total = len(start_scores)
    unreachable = -1e18
    previous_start = previous_values = previous_best = previous_best_index = None
    backpointers = []
    for boundary in range(2 * len(anchors)):
        anchor = anchors[boundary // 2][boundary % 2]
        low = int(max(0, math.floor(anchor - window)))
        high = int(min(positions_total - 1, math.ceil(anchor + window)))
        if low > high:
            return None
        positions = np.arange(low, high + 1)
        scores = (start_scores if boundary % 2 == 0 else end_scores)[low : high + 1] - penalty * np.abs(positions - anchor)
        if previous_values is None:
            values = scores
            backpointers.append(None)
        else:
            gap = min_duration if boundary % 2 == 1 else 0
            latest = np.minimum(positions - gap, previous_start + len(previous_values) - 1) - previous_start
            reachable = latest >= 0
            latest = np.clip(latest, 0, None)
            best = np.where(reachable, previous_best[latest], unreachable)
            values = np.where(best > unreachable / 2, scores + best, unreachable)
            backpointers.append((previous_start, np.where(reachable, previous_best_index[latest], 0)))
        if values.max() < unreachable / 2:
            return None
        previous_start, previous_values = low, values
        previous_best = np.maximum.accumulate(values)
        indices = np.arange(len(values))
        previous_best_index = np.maximum.accumulate(np.where(values >= previous_best, indices, 0))

    position = previous_start + int(np.argmax(previous_values))
    path = [position]
    window_start = previous_start
    for boundary in range(2 * len(anchors) - 1, 0, -1):
        start, index = backpointers[boundary]
        position = start + int(index[position - window_start])
        window_start = start
        path.append(position)
    path.reverse()
    return [(path[2 * word], path[2 * word + 1]) for word in range(len(anchors))]
