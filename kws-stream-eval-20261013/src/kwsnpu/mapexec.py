"""Running mapping programs (src/kwsnpu/mapping.py) with real weights and inputs.

run_ideal   every beat as the macro's dot products, in numpy: fast, any geometry
lower       beat-level stimulus for one macro with the reference sequencer below; the same stimulus drives the
            Python model (cimmacro.CimMacro) and the RTL testbench (scripts/cim_cosim.py)
run_macro   lower + the beat-accurate model + the adds outside the macro
collect     those adds: acc_out of every REUSE beat, or, for a program that reads its rows at taps, the adder-tree
            nodes that hold the segment sums
acc_fn      hook for bcresnet.run_integer: conv and SSN accumulators computed by mapping programs, so a whole
            network runs from its input to its logits through the macro

Reference sequencer (an assumption of this module, not a controller design): runs are taken in program order and
cut at the epoch. At an idle point it writes a page, the next up to R distinct tiles that are not yet stored
(N / 2 global-write beats each), waits one beat, then triggers. Pieces of equal length follow each other back to
back (cim_en in the last REUSE beat); a piece of another length starts from IDLE, where reuse_count_cfg is sampled.
"""
import math

import numpy as np

from .cimmacro import LATENCY, REUSE, CimMacro, bits, row_write, stim
from .mapping import bundle_convs, map_layer, segment_sums


def _flat(plan, x, w):
    conv = plan.conv
    x, w = np.asarray(x, dtype=np.int64).ravel(), np.asarray(w, dtype=np.int64).ravel()
    if x.size != math.prod(conv.in_shape) or w.size != conv.weights:
        raise ValueError(f"{conv.name}: {x.size} inputs and {w.size} weights, expected "
                         f"{math.prod(conv.in_shape)} and {conv.weights}")
    return np.append(x, 0), np.append(w, 0)              # index -1 reads 0


def run_ideal(plan, x, w):
    """Flat int64 accumulators of the layer (bias not included): per run and beat, acc[y] += sum_l W[l][o] * x[l],
    the sum taken over each segment of lanes when the program reads its rows at taps."""
    xz, wz = _flat(plan, x, w)
    acc = np.zeros(math.prod(plan.conv.out_shape), dtype=np.int64)
    for t, x_idx, y_idx in plan.runs:
        sums = segment_sums(xz[x_idx], wz[plan.tiles[t]], plan.seg)
        got = y_idx >= 0
        np.add.at(acc, y_idx[got], sums[got])
    return acc


def lower(plan, x, w):
    """Stimulus of the reference sequencer for one macro of plan.geo. Returns (stims, tags, stats): tags[b] is
    (run, vector) when beat b drives that vector on xin (its sums are on acc_out LATENCY beats later), else None;
    stats counts beats by kind (write, reload, reuse, other) and rows written. The taps a row is read at do not
    change the stimulus: every lane has its own xin byte, only the place the sums are taken from differs."""
    geo = plan.geo
    N, M, R = geo.N, geo.M, geo.R
    xz, wz = _flat(plan, x, w)
    pieces = [(k, a, min(geo.epoch, len(xi) - a)) for k, (_, xi, _) in enumerate(plan.runs)
              for a in range(0, len(xi), geo.epoch)]
    stims, tags = [], []
    stats = dict(write=0, reload=0, reuse=0, other=0, rows_written=0)
    slot_of, held = {}, [None] * R                       # tile -> row, row -> tile

    def emit(kind, tag=None, **ports):
        stims.append(stim(wsignd_cfg=1, **ports))
        tags.append(tag)
        stats[kind] += 1

    emit("other")
    i = 0
    while i < len(pieces):
        page, j = [], i                                  # distinct tiles of the pieces this page will run
        while j < len(pieces):
            t = plan.runs[pieces[j][0]][0]
            if t not in page:
                if len(page) == R:
                    break
                page.append(t)
            j += 1
        free = [r for r in range(R) if held[r] not in page]
        wrote = False
        for t in page:
            if t not in slot_of:
                r = free.pop(0)
                if held[r] is not None:
                    del slot_of[held[r]]
                held[r], slot_of[t] = t, r
                for beat in row_write(R, r, wz[plan.tiles[t]], wsignd_cfg=1):
                    stims.append(beat)
                    tags.append(None)
                    stats["write"] += 1
                stats["rows_written"] += 1
                wrote = True
        if wrote:
            emit("other")                                # the last write settles before the row is read
        k = i
        while k < j:                                     # bursts of pieces with the same length
            n = pieces[k][2]
            e = k
            while e < j and pieces[e][2] == n:
                e += 1
            emit("other", cim_en=1, cim_row_addr=slot_of[plan.runs[pieces[k][0]][0]], reuse_count_cfg=n - 1)
            for p in range(k, e):
                run, a, _ = pieces[p]
                x_idx = plan.runs[run][1]
                emit("reload", reuse_count_cfg=n - 1)
                for v in range(a, a + n):
                    nxt = {}
                    if v == a + n - 1 and p + 1 < e:
                        nxt = dict(cim_en=1, cim_row_addr=slot_of[plan.runs[pieces[p + 1][0]][0]])
                    emit("reuse", tag=(run, v), xin=xz[x_idx[v]] & 0xFF, reuse_count_cfg=n - 1, **nxt)
            k = e
        i = j
    for _ in range(LATENCY):
        emit("other")
    return stims, tags, stats


def collect(plan, tags, outs):
    """Add the sums of every tagged beat into the layer's accumulators (the adder outside the macro). outs[b]
    needs fsm_state, acc_valid and acc_out (ACC_W-bit patterns, as CimMacro.step returns them). A program read at
    plan.seg > 1 taps takes its seg * M sums from outs[b]["nodes"][plan.seg] instead, the adder-tree nodes
    [OC][segment]: they are not ports of the reference macro and stand one beat before acc_out."""
    acc_w = 24
    seg, M = plan.seg, plan.geo.M
    node_w = 17 + (plan.geo.N // seg - 1).bit_length()
    acc = np.zeros(math.prod(plan.conv.out_shape), dtype=np.int64)
    for b, tag in enumerate(tags):
        if (tag is not None) != (outs[b]["fsm_state"] == REUSE):
            raise RuntimeError(f"{plan.conv.name}: beat {b} is not in the state the sequencer expects")
        if tag is None:
            continue
        o = outs[b + LATENCY]
        if not o["acc_valid"]:
            raise RuntimeError(f"{plan.conv.name}: no acc_valid at beat {b + LATENCY}")
        run, v = tag
        y = plan.runs[run][2][v]
        if seg == 1:
            for m in np.nonzero(y >= 0)[0]:
                acc[y[m]] += bits(o["acc_out"][m], acc_w, True)
            continue
        nodes = outs[b + LATENCY - 1]["nodes"][seg]
        for k in np.nonzero(y >= 0)[0]:                  # sum k is segment k // M of OC k % M
            acc[y[k]] += bits(nodes[k % M][k // M], node_w, True)
    return acc


def run_macro(plan, x, w, macro=None):
    """The program on the beat-accurate model. Returns (flat accumulators, stats of `lower`)."""
    geo = plan.geo
    macro = macro or CimMacro(geo.N, geo.M, geo.R, taps=() if plan.seg == 1 else (plan.seg,))
    stims, tags, stats = lower(plan, x, w)
    outs = [macro.step(**s) for s in stims]
    if sum(o["acc_valid"] for o in outs) != stats["reuse"]:
        raise RuntimeError(f"{plan.conv.name}: acc_valid beats differ from REUSE beats")
    return collect(plan, tags, outs), stats


ENGINES = ("ideal", "macro")


def acc_fn(bundle, geo, engine="ideal", dw="packed", macro_samples=None, log=None):
    """acc_fn for bcresnet.run_integer / compare_golden: the accumulator of every conv and SSN node comes from its
    mapping program on `geo` plus the bias. engine "macro" runs the beat-accurate model; a callable
    engine(plan, x, w) -> (flat accumulators, stats) runs anything else that takes the stimulus of `lower`, e.g. the
    RTL (scripts/cim_cosim.py). macro_samples restricts that to some batch indices (the others use "ideal"). log, a
    dict, receives {node: stats summed over samples}."""
    if not callable(engine) and engine not in ENGINES:
        raise ValueError(f"engine {engine!r}, expected one of {ENGINES} or a callable")
    beat_engine = engine if callable(engine) else run_macro if engine == "macro" else None
    convs = {c.name: c for c in bundle_convs(bundle)}
    plans = {}

    def fn(node, x):
        name, spec = node["name"], node["spec"]
        if name not in plans:
            plans[name] = map_layer(convs[name], geo, dw=dw)
        plan, w = plans[name], bundle.ref(spec["weight"])
        out = []
        for k, sample in enumerate(np.asarray(x)):
            if beat_engine is not None and (macro_samples is None or k in macro_samples):
                acc, stats = beat_engine(plan, sample, w)
                if log is not None:
                    total = log.setdefault(name, dict.fromkeys(stats, 0))
                    for key, v in stats.items():
                        total[key] += v
            else:
                acc = run_ideal(plan, sample, w)
            out.append(acc.reshape(plan.conv.out_shape))
        return np.stack(out) + np.asarray(bundle.ref(spec["bias"]), dtype=np.int64).reshape(1, -1, 1, 1)

    return fn
