"""Causal software event rules for a continuous STR1 signed-A8 score stream.

Decode one entire session at a time. Rows are successive 10 ms wall frames,
including invalid rows during sleep. IDs 0 and 1 are silence and unknown.
No function reads target labels, segment boundaries or future frame scores.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np


MARGINS = (0, 1, 2, 4, 6, 8, 12, 16, 20, 24, 32, 48)
FAMILIES = ("immediate", "three", "sum")


@dataclass(frozen=True)
class Rule:
    family: str
    margin: int
    window: int = 5  # Used only by the short-window sum.

    def __post_init__(self):
        if self.family not in FAMILIES:
            raise ValueError(f"Unrecognized decoder family: {self.family!r}")
        if not isinstance(self.margin, (int, np.integer)) or not 0 <= self.margin <= 255:
            raise ValueError("Margin must be an integer A8 score difference in [0, 255]")
        if not isinstance(self.window, (int, np.integer)) or not 1 <= self.window <= 255:
            raise ValueError("Window must be an integer number of frames in [1, 255]")


def candidate_rules(margins=MARGINS, window=5):
    """Same threshold search budget per family, with a prespecified sum length.

    Immediate/0 is the literal single-frame comparison; immediate/>0 is
    confidence-gated, still without temporal confirmation. Three/4 is the
    historical criterion. All thresholds have units of A8 points per frame.
    """
    return tuple(Rule(family, margin, window) for family in FAMILIES for margin in margins)


def _winner_and_gap(values):
    # np.argmax implements deployed tie order (lowest class index). Sorting
    # two equal winners leaves a zero gap; no floating point normalization.
    winner = values.argmax(axis=1)
    largest = np.partition(values, -2, axis=1)[:, -2:]
    return winner, largest[:, 1] - largest[:, 0]


def _window_evidence(scores, valid, window):
    """Causal sum of all 12 classes and eligibility of each window endpoint."""
    length = len(valid)
    totals = np.zeros((length, 12), dtype=np.int32)
    complete = np.zeros(length, dtype=bool)
    if length >= window:
        prefix = np.zeros((length + 1, 12), dtype=np.int64)
        np.cumsum(scores, axis=0, dtype=np.int64, out=prefix[1:])
        totals[window - 1:] = prefix[window:] - prefix[:-window]
        valid_count = np.zeros(length + 1, dtype=np.int64)
        np.cumsum(valid, dtype=np.int64, out=valid_count[1:])
        complete[window - 1:] = valid_count[window:] - valid_count[:-window] == window
    winner, gap = _winner_and_gap(totals)
    return winner, gap, complete


def _emit(labels, eligible, times, refractory):
    # Match the historical per-ID 0.5 s refractory, including across sleep.
    # A held word may re-emit after cooldown; different words are independent.
    last = {}
    emitted = []
    for frame in np.flatnonzero(eligible):
        label = int(labels[frame])
        now = times[frame]
        if label not in last or now - last[label] >= refractory:
            emitted.append((int(frame), label))
            last[label] = float(now)
    return emitted


def decode_many(scores, valid, rules, times=None):
    """Return a mapping of each Rule to ordered (frame index, class ID) pairs.

    Scores have shape (T,12), valid shape (T,). Pass the original wall-clock
    seconds (T,) to reproduce archived floating-point cooldown boundaries.
    All rules compete against all 12 classes, including unknown and silence.
    The sum rule requires a full contiguous valid window and a mean lead of at
    least margin over the runner-up. Its winner need not win any single frame.
    """
    scores = np.asarray(scores)
    valid = np.asarray(valid)
    if scores.ndim != 2 or scores.shape[1] != 12 or valid.shape != (len(scores),):
        raise ValueError("Expected T×12 integer scores and a length-T validity mask")
    if scores.dtype.kind != "i" or (scores.size and (scores.min() < -128 or scores.max() > 127)):
        raise ValueError("Expected signed integer A8 scores in [-128, 127]")
    if valid.dtype.kind != "b" and not np.isin(valid, [0, 1]).all():
        raise ValueError("Expected a Boolean validity mask")
    valid = valid.astype(bool, copy=False)
    if times is None:
        times = np.arange(len(scores), dtype=np.int64)
        refractory = 50
    else:
        times = np.asarray(times)
        refractory = 0.5
        if times.shape != valid.shape or not np.isfinite(times).all() or np.any(np.diff(times) <= 0):
            raise ValueError("Wall-clock timestamps must be finite and strictly increasing")

    winner, gap = _winner_and_gap(scores.astype(np.int32, copy=False))
    raw_keyword = valid & (winner >= 2)
    consecutive_label = (winner[2:] == winner[1:-1]) & (winner[2:] == winner[:-2])
    aggregates = {}
    result = {}
    for rule in rules:
        if rule.family == "sum":
            if rule.window not in aggregates:
                aggregates[rule.window] = _window_evidence(scores, valid, rule.window)
            labels, lead, complete = aggregates[rule.window]
            eligible = complete & (labels >= 2) & (lead >= rule.window * int(rule.margin))
        else:
            labels = winner
            qualified = raw_keyword & (gap >= rule.margin)
            if rule.family == "three":
                eligible = np.zeros(len(scores), dtype=bool)
                eligible[2:] = consecutive_label & qualified[2:] & qualified[1:-1] & qualified[:-2]
            else:
                eligible = qualified
        result[rule] = _emit(labels, eligible, times, refractory)
    return result


def decode(scores, valid, rule, times=None):
    """Decode one session using one rule; see decode_many for the contract."""
    return decode_many(scores, valid, (rule,), times)[rule]
