"""Score committed keyword events against the clean-source energy supports of mixed streams.

The scorer is offline. Its windows and labels never enter the decoder. A time in this module
is a 16 kHz sample index or the corresponding FE frame-availability time, not a CPU timestamp.
"""
from dataclasses import dataclass

import numpy as np


SAMPLE_RATE = 16000
OBSERVE_SECONDS = 1
ON_OFF = {6: 7, 7: 6}  # Deployed ABI labels (off=6, on=7).


@dataclass(frozen=True)
class PreparedSession:
    row: dict
    samples: np.ndarray
    words: tuple
    deadline_ms: int


def prepare_session(row, times, deadline_ms=500):
    """Precompute disjoint ownership windows for both intended and out-of-vocabulary words."""
    samples = np.rint(np.asarray(times, dtype=np.float64) * SAMPLE_RATE).astype(np.int64)
    if samples.ndim != 1 or np.any(np.diff(samples) <= 0):
        raise ValueError("Expected strictly increasing FE availability times")
    session_end = int(row["pcm_samples"])
    if samples.size and (samples[0] < 0 or samples[-1] > session_end):
        raise ValueError("Frame outside PCM")
    if not 0 <= deadline_ms <= OBSERVE_SECONDS * 1000:
        raise ValueError("Deadline must fall within observation horizon")
    words = []
    for side in ("a", "b"):
        label = int(row[side + "_label"])
        if label == 0:
            continue
        onset = round(row[side + "_active_start_seconds"] * SAMPLE_RATE)
        end = round(row[side + "_active_end_seconds"] * SAMPLE_RATE)
        if not 0 <= onset < end <= session_end:
            raise ValueError(f"{row['id']} {side}: invalid energy-support bounds")
        words.append(dict(side=side, label=label, speaker=row[side + "_speaker"],
                          source=row[side + "_source"], onset_sample=onset, end_sample=end))
    for index, word in enumerate(words):
        next_onset = words[index + 1]["onset_sample"] if index + 1 < len(words) else session_end + 1
        if word["end_sample"] > next_onset:
            raise ValueError("Speech supports overlap or are out of order")
        # Integer samples make the deadline and +1 s inclusive. A next onset owns its own frame.
        stop = min(word["end_sample"] + OBSERVE_SECONDS * SAMPLE_RATE + 1, next_onset, session_end + 1)
        word["start_frame"] = int(np.searchsorted(samples, word["onset_sample"]))
        word["stop_frame"] = int(np.searchsorted(samples, stop))
        word["body_stop_frame"] = int(np.searchsorted(samples, word["end_sample"]))
    return PreparedSession(row, samples, tuple(words), deadline_ms)


def _end_ms(sample, end):
    return float((sample - end) * 1000 / SAMPLE_RATE)


def score_prepared(prepared, events):
    """Assign each event to at most one word and classify the first committed action.

    Additional events, including repeated correct/wrong actions, remain observable. Pure-negative
    event counts span their entire PCM, including gaps; stray counts can overlap these.
    """
    row, samples, words = prepared.row, prepared.samples, prepared.words
    ev = np.asarray(events)
    if ev.size == 0:
        ev = np.empty((0, 2), dtype=np.int64)
    if (ev.ndim != 2 or ev.shape[1] != 2 or not np.issubdtype(ev.dtype, np.integer)
            or np.any(np.diff(ev[:, 0]) <= 0) or np.any(ev[:, 0] < 0)
            or np.any(ev[:, 0] >= len(samples)) or np.any((ev[:, 1] < 2) | (ev[:, 1] > 11))):
        raise ValueError("Expected one ordered keyword event (frame, label) per emitted frame")
    negative = not any(w["label"] >= 2 for w in words)
    result = dict(id=row["id"], kind=row["kind"], targets=[], oov=[], events=len(ev),
                  negative_seconds=row["pcm_samples"] / SAMPLE_RATE if negative else 0.,
                  negative_events=len(ev) if negative else 0, stray_events=len(ev),
                  extra_target_events=0)
    for w in words:
        low, high = np.searchsorted(ev[:, 0], [w["start_frame"], w["stop_frame"]])
        in_word = ev[low:high]
        result["stray_events"] -= len(in_word)
        if w["label"] == 1:
            body_events = int(np.searchsorted(in_word[:, 0], w["body_stop_frame"]))
            result["oov"].append(dict(side=w["side"], source=w["source"], speaker=w["speaker"],
                                      events=len(in_word), body_events=body_events))
            continue
        labels = in_word[:, 1]
        correct = in_word[labels == w["label"]]
        first = int(in_word[0, 0]) if len(in_word) else None
        first_label = int(in_word[0, 1]) if len(in_word) else None
        first_correct = int(correct[0, 0]) if len(correct) else None
        first_ms = _end_ms(samples[first], w["end_sample"]) if first is not None else None
        first_correct_ms = (_end_ms(samples[first_correct], w["end_sample"])
                            if first_correct is not None else None)
        if first is None:
            status = "no_event"
        elif first_label != w["label"]:
            status = "first_wrong"
        elif first_ms <= prepared.deadline_ms:
            status = "first_correct_ontime"
        else:
            status = "first_correct_late"
        extra = max(0, len(in_word) - 1)
        result["extra_target_events"] += extra
        result["targets"].append(dict(**w, status=status, first_frame=first, first_label=first_label,
            first_end_ms=first_ms, first_correct_frame=first_correct, first_correct_end_ms=first_correct_ms,
            deadline_ms=prepared.deadline_ms, events=len(in_word), wrong_events=int(np.count_nonzero(labels != w["label"])),
            extra_events=extra, duplicate_events=int(len(labels) - len(set(labels.tolist())))))
    return result


def score_session(row, times, events, deadline_ms=500):
    return score_prepared(prepare_session(row, times, deadline_ms), events)


def summarize(sessions):
    """Aggregate all intended commands, without conditioning on a gate transition or on emitted words."""
    targets = [t for s in sessions for t in s["targets"]]
    oov = [o for s in sessions for o in s["oov"]]
    delays = [t["first_end_ms"] for t in targets if t["first_label"] == t["label"]]
    statuses = ("first_correct_ontime", "first_wrong", "no_event", "first_correct_late")
    counts = {status: sum(t["status"] == status for t in targets) for status in statuses}
    negative = [s for s in sessions if s["negative_seconds"] > 0]
    bg = [s for s in negative if s["kind"] == "background_only"]
    median, p95 = np.percentile(delays, (50, 95)).tolist() if delays else (None, None)
    return dict(targets=len(targets), **counts,
        ever_correct_missed=sum(t["first_correct_frame"] is None for t in targets),
        ever_correct_by_deadline=sum(t["first_correct_end_ms"] is not None
            and t["first_correct_end_ms"] <= t["deadline_ms"] for t in targets),
        wrong_target_events=sum(t["wrong_events"] for t in targets),
        extra_target_events=sum(t["extra_events"] for t in targets),
        duplicate_target_events=sum(t["duplicate_events"] for t in targets),
        oov_utterances=len(oov), oov_with_event=sum(o["events"] > 0 for o in oov),
        oov_events=sum(o["events"] for o in oov),
        oov_body_with_event=sum(o["body_events"] > 0 for o in oov),
        oov_body_events=sum(o["body_events"] for o in oov),
        negative_sessions=len(negative), negative_events=sum(s["negative_events"] for s in negative),
        negative_seconds=sum(s["negative_seconds"] for s in negative),
        background_sessions=len(bg), background_events=sum(s["negative_events"] for s in bg),
        background_seconds=sum(s["negative_seconds"] for s in bg),
        stray_events=sum(s["stray_events"] for s in sessions),
        stray_target_session_events=sum(s["stray_events"] for s in sessions if s["targets"]),
        early_first_correct=sum(delay < 0 for delay in delays), latency_n=len(delays),
        latency_p50_ms=median, latency_p95_ms=p95)


def _longest_run(mask):
    edges = np.diff(np.r_[False, mask, False].astype(np.int8))
    runs = np.flatnonzero(edges == -1) - np.flatnonzero(edges == 1)
    return int(np.max(runs, initial=0))


def opposite_diagnostic(row, target, times, logits, valid, events, active=None):
    """Flat per-case evidence for wrong-first on↔off; attribution is restricted to observable scores."""
    truth = target["label"]
    opp = ON_OFF.get(truth)
    if opp is None or target["first_label"] != opp:
        raise ValueError("Expected a first committed action opposite to the intended on/off")
    scores = np.asarray(logits)
    valid = np.asarray(valid, dtype=bool)
    if scores.shape != (len(valid), 12) or len(times) != len(valid):
        raise ValueError("Expected scores[T,12], valid[T] and times[T]")
    start, stop, commit = target["start_frame"], target["stop_frame"], target["first_frame"]
    samples = np.rint(np.asarray(times) * SAMPLE_RATE).astype(np.int64)
    labels = np.argmax(scores[start:stop], axis=1)
    supported = valid[start:stop]
    true_wins = (labels == truth) & supported
    opp_wins = (labels == opp) & supported
    truth_indices = np.flatnonzero(true_wins) + start
    next_true = truth_indices[truth_indices > commit]
    first_true = int(truth_indices[0]) if len(truth_indices) else None
    commit_t = samples[commit]
    commit_scores = scores[commit].astype(np.int32)
    ordered = np.sort(commit_scores)
    after = (truth_indices > commit) & (samples[truth_indices] <= target["end_sample"] +
                                         target["deadline_ms"] * SAMPLE_RATE / 1000)
    first_later_true = int(next_true[0]) if len(next_true) else None
    within_deadline = (first_true is not None and
        _end_ms(samples[first_true], target["end_sample"]) <= target["deadline_ms"])
    if first_true is None:
        signature = "truth_never_top1"
    elif first_true <= commit:
        signature = "truth_already_top1_before_or_at_wrong_commit"
    elif within_deadline:
        signature = "truth_first_top1_after_wrong_before_deadline"
    else:
        signature = "truth_first_top1_only_after_deadline"
    first_valid = np.flatnonzero(supported)
    true_event = target["first_correct_frame"]
    delta = lambda frame: (_end_ms(samples[frame], commit_t) if frame is not None else None)
    # A contiguous run is broken by invalid columns, even if the ring's last score is retained.
    opp_run = _longest_run(opp_wins)
    raw_at_commit = int(commit_scores.argmax())
    later_events = [int(k) for frame, k in events if commit < frame < stop]
    case = dict(id=row["id"], side=target["side"], source=target["source"], speaker=target["speaker"],
        label=truth, opposite=opp, event_frame=commit, first_end_ms=target["first_end_ms"],
        event_from_onset_ms=_end_ms(commit_t, target["onset_sample"]), snr_db=row.get(target["side"]+"_actual_snr_db"),
        background_source=row.get("background_source"), onset_sample=target["onset_sample"],
        end_sample=target["end_sample"], valid_frames=int(supported.sum()),
        valid_body_frames=int(valid[start:target["body_stop_frame"]].sum()),
        first_valid_from_onset_ms=(_end_ms(samples[start+first_valid[0]], target["onset_sample"])
                                   if first_valid.size else None),
        at_commit_true_score=int(commit_scores[truth]), at_commit_opp_score=int(commit_scores[opp]),
        at_commit_opp_minus_true=int(commit_scores[opp] - commit_scores[truth]),
        at_commit_raw_top=raw_at_commit, at_commit_raw_lead=int(ordered[-1]-ordered[-2]),
        raw_truth_top1_frames=len(truth_indices), raw_opp_top1_frames=int(opp_wins.sum()),
        raw_opp_longest_run=opp_run, raw_truth_longest_run=_longest_run(true_wins),
        raw_truth_at_or_before_wrong_frames=int((truth_indices <= commit).sum()),
        raw_truth_postwrong_by_deadline_frames=int(after.sum()),
        first_raw_truth_minus_wrong_ms=delta(first_true), next_raw_truth_minus_wrong_ms=delta(first_later_true),
        first_correct_event_minus_wrong_ms=delta(true_event), later_committed_events=len(later_events),
        raw_truth_by_deadline=bool(within_deadline), signature=signature)
    if active is not None:
        active = np.asarray(active, dtype=bool)
        if active.shape != valid.shape:
            raise ValueError("Gate mask must match wall frames")
        gated = np.flatnonzero(active[start:target["body_stop_frame"]])
        case["gate_active_body_frames"] = len(gated)
        case["first_active_body_from_onset_ms"] = (_end_ms(samples[start+gated[0]], target["onset_sample"])
                                                    if len(gated) else None)
    return case
