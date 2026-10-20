"""Whole-window recomputation against per-frame streaming: what one decision costs in either form, and how the
comparison moves with the interval between decisions.

Two forms of the same network on a stream of feature frames (one frame per hop):

  window   every decision evaluates the network on the last W frames from scratch; nothing is carried from one
           decision to the next but the W input frames
  stream   every hop computes the one new column of every tensor and keeps the columns later hops read (the
           state); the nodes from the mean over time on run only when a decision is taken

A decision every k hops costs the window form one evaluation and the stream form k hops plus the decision nodes,
so every ratio of the two is `window / (frame x k + decision)` in the unit at hand (MAC, bytes, cycles).  The
first-order uW use the counts and the price list of `kwsnpu.streamform` (its reference designs G0 and G2), so they
are a model on the placeholder constants of that list.
"""
import math

from kwsnpu import streamform as sf

DECISION_KIND = "mean_t"


def advantage(window, frame, decision, interval):
    """Units of one whole-window evaluation over the units the stream form spends per decision when it decides
    every `interval` hops: `frame` per hop, `decision` once per decision."""
    if interval < 1:
        raise ValueError(f"interval {interval!r} is below one hop")
    return window / (frame * interval + decision)


def break_even_interval(window, frame, decision):
    """Interval in hops at which a whole-window evaluation costs what the streamed hops in between cost (the ratio
    of `advantage` is 1); beyond it the window form spends less."""
    return (window - decision) / frame


def per_frame(rows, key, frames, once):
    """Per-frame share of the per-window count `key` of execution descriptors: a descriptor whose kind is in `once`
    runs whole at every decision, every other one runs one of its `frames` columns."""
    return sum(float(r[key]) / (1 if r["kind"] in once else frames) for r in rows)


def clock_hz(cycles, interval, hop_s):
    """Clock that fits `cycles` into `interval` hops."""
    return cycles / (interval * hop_s)


def min_interval(cycles, clock, hop_s):
    """Smallest whole number of hops between decisions of a form that takes `cycles` per decision at `clock` Hz
    and never runs two evaluations at once."""
    return math.ceil(cycles / (clock * hop_s))


def decision_nodes(rows):
    """Names of the nodes only a decision needs: the mean over time and every node that depends on it.  The
    producer of the window the mean reads still runs every hop (it fills the ring)."""
    names = set()
    for r in rows:
        ins = r["inputs"].split("+") if r["inputs"] else []
        if r["kind"] == DECISION_KIND or names.intersection(ins):
            names.add(r["name"])
    if not names:
        raise ValueError(f"no {DECISION_KIND} node in the network")
    return names


def node_counts(rows, names):
    """Per-hop counts, as `streamform.group_uw` takes them, of the nodes `names` (nothing held)."""
    def hop(key):
        return sum(r[key] / r["period"] for r in rows if r["name"] in names)

    return dict(mac=hop("mac"), state_read=hop("old_read"), state_write=hop("write_ring"),
                fresh_read=hop("fresh_read"), scratch_write=hop("write_scratch"), out_elems=hop("out_elems"),
                param_sets=hop("param_sets"), weights_read=hop("weights"), held=0)


def window_uw(t, prices, hop_s, interval, held=None):
    """First-order uW by group of the window form deciding every `interval` hops: the counts of one whole-window
    evaluation (G0 of `streamform`) at 1 / (hop_s x interval) events per second.  `held` overrides the bytes
    retained all the time (default: the input window plus the peak of the live tensors)."""
    g0 = t["g0"]
    c = dict(g0, state_read=0, state_write=0, fresh_read=g0["read"], scratch_write=g0["written"])
    if held is not None:
        c["held"] = held
    return sf.group_uw(c, prices, 1 / (hop_s * interval))


def stream_uw(an, prices, hop_s, interval):
    """First-order uW by group of the stream form (G2 of `streamform`) when the decision nodes run every
    `interval` hops and every other node every hop.  Returns (groups, groups of the decision nodes at one
    decision per hop)."""
    t = an["totals"]
    c = dict(t["g2"], mac=t["mac"], out_elems=t["out_elems"], param_sets=t["param_sets"],
             weights_read=t["weights_read"], held=t["state_bytes"])
    full = sf.group_uw(c, prices, 1 / hop_s)
    names = decision_nodes(an["nodes"])
    if any(r["period"] != 1 for r in an["nodes"] if r["name"] in names):
        raise ValueError("a decision node that does not run every hop: the interval is not defined in hops")
    dec = sf.group_uw(node_counts(an["nodes"], names), prices, 1 / hop_s)
    out = {k: full[k] - dec[k] * (1 - 1 / interval) for k in sf.GROUPS}
    out["total"] = sum(out[k] for k in sf.GROUPS)
    return out, dec


def dynamic_uw(groups):
    """The part of a first-order total that scales with the event rate: everything but the retention."""
    return groups["total"] - groups["state_retention"]


def crossover_interval(window_1, stream_1, decision_1, same_interval=True):
    """Interval in hops at which the window form and the stream form cost the same first-order uW.  `window_1` and
    `stream_1` are the groups of the two forms at one decision per hop, `decision_1` the groups of the stream
    form's decision nodes at one decision per hop.  With `same_interval` both decide every k hops; without it the
    stream form keeps deciding every hop.  None when the stream form is never the dearer one; 1 when the window
    form is the cheaper one at every interval.  The two forms are equal at the returned (real) interval: the
    window form is the cheaper one from `first_above` of it on."""
    d, r = dynamic_uw(window_1), window_1["state_retention"]
    dec = decision_1["total"] if same_interval else 0.0
    room = stream_1["total"] - dec - r
    return max(1.0, (d - dec) / room) if room > 0 else None


def first_above(v):
    """Smallest whole number strictly above the real `v` (None stays None)."""
    return None if v is None else math.floor(v) + 1


def retention_limit(stream_1, decision_1, held_window, held_stream):
    """Retention price in pW per bit at and above which the window form that retains `held_window` bytes is never
    the cheaper one when both forms decide at the same interval: its retention alone then costs what the stream
    form costs without its decision nodes.  None when the window form retains no more than the stream form."""
    if held_window <= held_stream:
        return None
    return (dynamic_uw(stream_1) - decision_1["total"]) / ((held_window - held_stream) * 8e-6)


def clean_from(lag, window):
    """Index of the first input frame whose decision depends on nothing before the start of the stream, for a
    network whose kernels are symmetric in time: the decision at input frame n reads the pooled frames
    n - lag - (window - 1) .. n - lag, and a pooled frame reaches `lag` input frames back."""
    return 2 * lag + window - 1


def full_from(lag, window):
    """Index of the first input frame whose decision pools `window` computed frames: the pooled frames
    n - lag - (window - 1) .. n - lag all exist.  The first of them still read zeros before the start of the
    stream, as the first frames of a window read the zero padding of its left edge."""
    return lag + window - 1


def cold_start(e_window_pj, e_hop_pj, e_decision_pj, first, window):
    """Energy and input frames up to the first decision from cold.  The window form needs `window` frames and one
    evaluation; the stream form runs every hop from the start and decides once at input frame `first`
    (`full_from` or `clean_from`).  `decisions_even`: the number of decisions one hop apart, from that first one
    on, at which the two forms have spent the same energy (1 when the stream form is ahead from the first);
    `decisions_first`: the first whole number of decisions at which the stream form has spent less."""
    stream = (first + 1) * e_hop_pj + e_decision_pj
    per = e_hop_pj + e_decision_pj
    even = max(1.0, 1 + (stream - e_window_pj) / (e_window_pj - per)) if e_window_pj > per else None
    return dict(window_frames=window, window_pj=e_window_pj, stream_frames=first + 1, stream_pj=stream,
                stream_over_window=stream / e_window_pj, decisions_even=even,
                decisions_first=None if even is None else 1 if stream < e_window_pj else first_above(even))


def breakeven_rate(extra_pw_bit, saved_pj_bit):
    """Deliveries per second of a stored bit above which a cell that leaks `extra_pw_bit` more and saves
    `saved_pj_bit` at every delivery spends less: extra / saved (pW over pJ is 1 / s)."""
    return extra_pw_bit / saved_pj_bit


def store_rows(an, prices, hop_s, running=False):
    """Per kind of ring of the stream form (G2 of `streamform`): bytes held, uW of retention, of the frames read
    and of the frames written, the reads of a held byte per second, and `leak_ceiling` = 1 + traffic / retention:
    how many times more a cell of that store may leak per bit and still break even if it removed all of the
    store's access energy and changed nothing else.  G2 reads the whole window of the mean over time at every
    decision; with `running` the mean is a running sum and only the oldest frame of a window ring is read per
    run (the sum itself is a register outside the ring and is not in these rows)."""
    rd = 8 * prices["read_pj_bit"]
    rows = []
    for kind, k in sf.ring_traffic(an, prices, hop_s).items():
        read = k["read_uw"]
        if running and kind == "window":
            read = sum(g["frame_bytes"] / g["reader_period"] for g in an["rings"]
                       if g["kind"] == kind) * rd / hop_s * 1e-6
        ret = k["bytes"] * 8 * prices["ret_pw_bit"] * 1e-6
        rows.append(dict(kind=kind, bytes=k["bytes"], retention_uw=ret, read_uw=read, write_uw=k["write_uw"],
                         reads_per_byte_s=read / (rd * 1e-6) / k["bytes"] if k["bytes"] else None,
                         leak_ceiling=1 + (read + k["write_uw"]) / ret if ret else None))
    return rows
