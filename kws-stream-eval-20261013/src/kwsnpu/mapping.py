"""Mapping programs: the MACs of a layer laid onto an N-lane x M-column x R-row compute-in-memory macro.

Algorithm side. A layer is a set of MACs. Each is a triple (x, w, y) of flat indices: the input element, the weight
element and the output accumulator it adds to. `work` enumerates them from the convolution definition.

Hardware side. With one weight row selected, a beat computes acc[o] = sum_{l < N} W[l][o] * xin[l] for each of the
M columns: one input byte per lane, shared by every column; one weight per (lane, column) cell, fixed for the whole
run; one sum per column (src/kwsnpu/cimmacro.py, docs/design/cim_macro_contract.md).

Mapping. A program is tiles and runs of index arrays that have the hardware's own shape:

    tile  w_idx[N, M]         weight element stored in each cell of a row image; -1 = the cell holds 0
    run   (tile, x_idx[V, N]  input element driven on each lane in each of V beats; -1 = drive 0
                 y_idx[V, M]) accumulator that receives each column's sum in each beat; -1 = discard

Any program of this form can run on the macro: one x per (beat, lane), one w per cell and one y per (beat, column)
hold by construction. Checking a mapping is therefore checking coverage, and `check` compares the MACs a program
delivers with `work`, with no arithmetic involved. `count` reads rows, beats, fill and partial-sum storage off the
same arrays; src/kwsnpu/mapexec.py runs them on the macro model with real weights.

Layout: tensors are (C, F, T) = channels, frequency rows, time frames, flattened in that order (the order of the
BC-ResNet bundle with the batch axis dropped). `frames` restricts a program to some output time frames, which is how
window, cross-window-reuse and frame-by-frame execution become programs of the same layer.

Taps (a what-if of this model, not a port of the reference macro). A geometry may read its adder trees at taps: with
`seg` segments the N lanes form seg groups of N / seg lanes and every column delivers one sum per group, seg * M
sums per beat. The cells, the lanes and the row are the same; only y_idx widens to [V, seg * M], sum s * M + o
being column o over segment s. `segmented` builds such a program from one on (N / seg, M), `map_layer` picks the tap
per layer. mapexec runs it on the ideal engine and on the beat-accurate model, which takes the segment sums from
the nodes inside its adder trees; the reference RTL has those nodes for 2 and 4 segments of its 16 lanes
(scripts/cim_cosim.py, part 4). What it costs to bring them out of a macro is in no model here.
"""
import math
from dataclasses import dataclass, field

import numpy as np

from .cimmacro import EPOCH
from .utils import ceil_div, same_pad_total


class MappingError(ValueError):
    pass


@dataclass(frozen=True)
class Geometry:
    """A macro of the family as the model sees it, not as it exists: the reference RTL (v1) accepts (16, 2, 18)
    with an epoch of 256 only, and its adder trees have nodes for 2 and 4 segments; every other value, a longer
    epoch or taps (1, 8) on N = 16 included, extrapolates the same behaviour (docs/design/cim_macro_contract.md)."""
    N: int                     # input lanes: reduction width of one beat
    M: int                     # output columns: dot products per beat
    R: int = 18                # weight rows that stay in the macro
    epoch: int = EPOCH         # REUSE beats one trigger can cover
    taps: tuple = (1,)         # segment counts the adder trees can be read at; (1,) is the reference macro

    def __post_init__(self):
        if self.N < 2 or self.N % 2 or self.M < 1 or self.R < 1:
            raise ValueError(f"geometry ({self.N}, {self.M}, {self.R}): N must be even and positive, M and R positive")
        object.__setattr__(self, "taps", tuple(sorted(set(self.taps))))
        if 1 not in self.taps or any(s < 1 or self.N % (2 * s) for s in self.taps):
            raise ValueError(f"geometry ({self.N}, {self.M}, {self.R}): taps {self.taps} must include 1 and cut the "
                             f"lanes into segments of whole lane pairs")

    @property
    def cells(self):
        """Multipliers, and weight bytes of one row."""
        return self.N * self.M

    @property
    def weight_bytes(self):
        return self.N * self.M * self.R

    @property
    def write_beats(self):
        """Beats to store one row through the global write port (one ICP = two lanes per beat)."""
        return self.N // 2


@dataclass(frozen=True)
class Conv:
    """A grouped 2-D convolution without its bias: y[oc, f, t] = sum x[c, f*sf - pf + i*df, t*st - pt + j*dt] *
    w[oc, ic, i, j], reads outside the input being zero. pad is the zeros before the first row / frame; out_ft
    gives (OF, OT) when the padding is not symmetric (TensorFlow "same")."""
    name: str
    in_shape: tuple            # (C, F, T)
    cout: int
    kernel: tuple = (1, 1)     # (KF, KT)
    stride: tuple = (1, 1)
    pad: tuple = (0, 0)
    dilation: tuple = (1, 1)
    groups: int = 1
    out_ft: tuple | None = None

    def __post_init__(self):
        c = self.in_shape[0]
        if c % self.groups or self.cout % self.groups:
            raise ValueError(f"{self.name}: {c} -> {self.cout} channels in {self.groups} groups")

    @property
    def cg(self):
        return self.in_shape[0] // self.groups

    @property
    def out_shape(self):
        if self.out_ft is not None:
            return (self.cout, *self.out_ft)
        dims = [(n + 2 * p - d * (k - 1) - 1) // s + 1
                for n, k, s, p, d in zip(self.in_shape[1:], self.kernel, self.stride, self.pad, self.dilation)]
        return (self.cout, *dims)

    @property
    def reduction(self):
        """Products summed into one output element."""
        return self.cg * self.kernel[0] * self.kernel[1]

    @property
    def weights(self):
        return self.cout * self.reduction

    @property
    def macs(self):
        """Project convention: every kernel tap of every output element, taps on padding included."""
        return math.prod(self.out_shape) * self.reduction

    @property
    def depthwise(self):
        return self.groups == self.in_shape[0] == self.cout


@dataclass
class Plan:
    conv: Conv
    geo: Geometry
    tiles: list                                  # w_idx[N, M] per row image
    runs: list                                   # (tile index, x_idx[V, N], y_idx[V, M])
    mapping: dict = field(default_factory=dict)  # mapper name and its parameters
    frames: tuple | None = None                  # output time frames the program computes; None = all
    seg: int = 1                                 # segments its rows are read in: y_idx is [V, seg * M]


# ---------------------------------------------------------------- algorithm side

def _frames(conv, frames):
    ot = conv.out_shape[2]
    ts = list(range(ot)) if frames is None else sorted(set(int(t) for t in frames))
    if ts and not (0 <= ts[0] and ts[-1] < ot):
        raise ValueError(f"{conv.name}: frames outside 0..{ot - 1}")
    return ts


def work(conv, frames=None):
    """(x, w, y) index arrays of every MAC with an in-range input, for the given output frames (default all)."""
    c, f_in, t_in = conv.in_shape
    o, of, ot = conv.out_shape
    (kf, kt), (sf, st), (pf, pt), (df, dt) = conv.kernel, conv.stride, conv.pad, conv.dilation
    cg, per = conv.cg, o // conv.groups
    oc, ic, i, j, f, t = np.meshgrid(np.arange(o), np.arange(cg), np.arange(kf), np.arange(kt), np.arange(of),
                                     np.asarray(_frames(conv, frames), dtype=np.int64), indexing="ij", sparse=True)
    fi, tj = f * sf - pf + i * df, t * st - pt + j * dt
    x = ((oc // per) * cg + ic) * (f_in * t_in) + fi * t_in + tj
    w = ((oc * cg + ic) * kf + i) * kt + j
    y = (oc * of + f) * ot + t
    ok = (fi >= 0) & (fi < f_in) & (tj >= 0) & (tj < t_in)
    shape = np.broadcast_shapes(x.shape, w.shape, y.shape)
    ok = np.broadcast_to(ok, shape)
    return tuple(np.broadcast_to(a, shape)[ok] for a in (x, w, y))


# ---------------------------------------------------------------- mappers

def map_dense(conv, geo, frames=None):
    """groups == 1: the C * KF * KT reduction terms take lanes in order, N per row; the output channels take
    columns, M per row. Every tile runs over all output positions, frame by frame; a reduction wider than N lanes
    leaves partial sums to add outside the macro."""
    if conv.groups != 1:
        raise NotImplementedError(f"{conv.name}: map_dense needs groups == 1")
    c, f_in, t_in = conv.in_shape
    o, of, ot = conv.out_shape
    (kf, kt), (sf, st), (pf, pt), (df, dt) = conv.kernel, conv.stride, conv.pad, conv.dilation
    N, M, red = geo.N, geo.M, conv.reduction
    ts = np.repeat(np.asarray(_frames(conv, frames), dtype=np.int64), of)      # time-major vectors
    fs = np.tile(np.arange(of, dtype=np.int64), len(ts) // of if of else 0)
    xs = []
    for lt in range(ceil_div(red, N)):
        q = np.arange(lt * N, lt * N + N)
        ic, i, j = q // (kf * kt), q // kt % kf, q % kt
        fi, tj = fs[:, None] * sf - pf + i * df, ts[:, None] * st - pt + j * dt
        ok = (q < red) & (fi >= 0) & (fi < f_in) & (tj >= 0) & (tj < t_in)
        xs.append(np.where(ok, ic * (f_in * t_in) + fi * t_in + tj, -1))
    tiles, runs = [], []
    for g in range(ceil_div(o, M)):
        oc = np.arange(g * M, g * M + M)
        y = np.where(oc < o, (oc * of + fs[:, None]) * ot + ts[:, None], -1)
        for lt, x in enumerate(xs):
            q = np.arange(lt * N, lt * N + N)
            tiles.append(np.where((q[:, None] < red) & (oc < o), oc * red + q[:, None], -1))
            runs.append((len(tiles) - 1, x, y))
    return Plan(conv, geo, tiles, runs, dict(mapper="dense", lane_tiles=len(xs), oc_tiles=ceil_div(o, M)),
                None if frames is None else tuple(_frames(conv, frames)))


def _spans(indices, step, size):
    """Split sorted indices into (first, count) spans of up to `size` elements exactly `step` apart."""
    by = {}
    for v in indices:
        by.setdefault(v % step, []).append(v)
    out = []
    for r in sorted(by):
        seq, k = by[r], 0
        while k < len(seq):
            n = 1
            while n < size and k + n < len(seq) and seq[k + n] == seq[k] + n * step:
                n += 1
            out.append((seq[k], n))
            k += n
    return out


def _dw_shape(conv, geo, frames, g, ph, pw):
    """Spans, patch offsets and counts of the packed depthwise mapping with g channels x ph x pw output pixels."""
    c, _, _ = conv.in_shape
    of = conv.out_shape[1]
    (kf, kt), (sf, st), (df, dt) = conv.kernel, conv.stride, conv.dilation
    uf, ut = df // math.gcd(sf, df), dt // math.gcd(st, dt)        # output spacing at which pixels share taps
    spans_f, spans_t = _spans(list(range(of)), uf, ph), _spans(frames, ut, pw)
    offs_f = sorted({a * uf * sf + i * df for a in range(ph) for i in range(kf)})
    offs_t = sorted({b * ut * st + j * dt for b in range(pw) for j in range(kt)})
    passes = ceil_div(g * len(offs_f) * len(offs_t), geo.N)
    tiles, vectors = passes * ceil_div(c, g), len(spans_f) * len(spans_t)
    beats = tiles * (ceil_div(vectors, geo.epoch) + vectors)
    return dict(g=g, ph=ph, pw=pw, uf=uf, ut=ut, spans_f=spans_f, spans_t=spans_t, offs_f=offs_f, offs_t=offs_t,
                passes=passes, tiles=tiles, vectors=vectors, beats=beats, lanes=g * len(offs_f) * len(offs_t))


DW_OBJECTIVES = ("beats", "rows")


def map_depthwise(conv, geo, frames=None, pack=None, objective="beats"):
    """groups == channels: a row holds g channels; each channel gets ph x pw output pixels that share one input
    patch, one column per pixel and one lane per patch element (g * ph * pw <= M). Pixels of a patch are spaced so
    that their taps overlap (dilation / gcd(stride, dilation) outputs apart), which lays a time-dilated kernel on
    its polyphase components. A patch wider than N lanes takes several rows whose sums add outside the macro.
    pack = (g, ph, pw) fixes the shape, (1, 1, 1) being one pixel of one channel per beat; otherwise the shape
    with the fewest beats is taken (objective "rows": fewest rows), ties to fewer rows / beats, then fewer lanes."""
    if not conv.depthwise:
        raise NotImplementedError(f"{conv.name}: map_depthwise needs groups == channels == outputs")
    if objective not in DW_OBJECTIVES:
        raise ValueError(f"objective {objective!r}, expected one of {DW_OBJECTIVES}")
    c, f_in, t_in = conv.in_shape
    _, of, ot = conv.out_shape
    (kf, kt), (sf, st), (pf, pt), (df, dt) = conv.kernel, conv.stride, conv.pad, conv.dilation
    N, M = geo.N, geo.M
    ts = _frames(conv, frames)
    if pack is not None:
        if math.prod(pack) > M:
            raise ValueError(f"{conv.name}: pack {pack} needs {math.prod(pack)} columns, M = {M}")
        s = _dw_shape(conv, geo, ts, *pack)
    else:
        s = None
        for g in range(1, min(M, c) + 1):
            for ph in range(1, min(M // g, of) + 1):
                for pw in range(1, min(M // (g * ph), max(len(ts), 1)) + 1):
                    cand = _dw_shape(conv, geo, ts, g, ph, pw)
                    key = ((cand["beats"], cand["tiles"]) if objective == "beats" else (cand["tiles"], cand["beats"]),
                           cand["lanes"])
                    if s is None or key < s["key"]:
                        s = dict(cand, key=key)
        s.pop("key")
    g, ph, pw, uf, ut = s["g"], s["ph"], s["pw"], s["uf"], s["ut"]
    # lanes: (channel slot, patch element); columns: (channel slot, pixel a, pixel b)
    lq, lf, lt = (np.array(v, dtype=np.int64) for v in zip(*[(q, a, b) for q in range(g) for a in s["offs_f"]
                                                              for b in s["offs_t"]]))
    mq, ma, mb = (np.array(v, dtype=np.int64) for v in zip(*[(q, a, b) for q in range(g) for a in range(ph)
                                                              for b in range(pw)]))
    mq, ma, mb = (np.pad(v, (0, M - len(v)), constant_values=-1) for v in (mq, ma, mb))
    # vectors: time-major over (time span, frequency span)
    t0, nt, f0, nf = (np.array(v, dtype=np.int64) for v in zip(*[(a, n, b, m) for a, n in s["spans_t"]
                                                                  for b, m in s["spans_f"]])) if s["vectors"] else \
        (np.zeros(0, dtype=np.int64),) * 4
    # tap (i, j) that pixel (a, b) reads on a lane, where there is one
    ti, tj = lf[:, None] - ma * uf * sf, lt[:, None] - mb * ut * st
    tap = (lq[:, None] == mq) & (ti >= 0) & (ti % df == 0) & (ti // df < kf) & (tj >= 0) & (tj % dt == 0) & \
        (tj // dt < kt)
    tap_w = (ti // df) * kt + tj // dt
    fi, tk = f0[:, None] * sf - pf + lf, t0[:, None] * st - pt + lt
    x_ok = (fi >= 0) & (fi < f_in) & (tk >= 0) & (tk < t_in)
    y_ok = (mq >= 0) & (ma < nf[:, None]) & (mb < nt[:, None])
    tiles, runs = [], []
    for c0 in range(0, c, g):
        ch = np.arange(c0, c0 + g)
        x_all = np.where(x_ok & (ch[lq] < c), ch[lq] * (f_in * t_in) + fi * t_in + tk, -1)
        w_all = np.where(tap & (ch[lq][:, None] < c), ch[lq][:, None] * (kf * kt) + tap_w, -1)
        y = np.where(y_ok & (ch[mq] < c), (ch[mq] * of + f0[:, None] + ma * uf) * ot + t0[:, None] + mb * ut, -1)
        for p in range(s["passes"]):
            w_idx = np.full((N, M), -1, dtype=np.int64)
            x_idx = np.full((s["vectors"], N), -1, dtype=np.int64)
            n = min(N, s["lanes"] - p * N)
            w_idx[:n], x_idx[:, :n] = w_all[p * N:p * N + n], x_all[:, p * N:p * N + n]
            tiles.append(w_idx)
            runs.append((len(tiles) - 1, x_idx, y))
    info = dict(mapper="depthwise", g=g, ph=ph, pw=pw, patch=(len(s["offs_f"]), len(s["offs_t"])),
                lane_tiles=s["passes"], oc_tiles=ceil_div(c, g))
    return Plan(conv, geo, tiles, runs, info, None if frames is None else tuple(ts))


DW_MAPPINGS = ("packed", "naive")


def segmented(plan, seg, geo=None):
    """`seg` runs of a program on (N / seg, M) side by side in one row of N lanes whose adder trees are read at
    `seg` taps: the s-th of them takes the lanes from s * N / seg on, and column o's sum over those lanes is sum
    s * M + o of the beat. Each run of `plan` must have a tile of its own; a shorter run idles until the longest
    of its row is done. geo: the tapped geometry (default: the one with taps (1, seg))."""
    n, M = plan.geo.N, plan.geo.M
    if seg < 2 or plan.seg != 1 or [t for t, _, _ in plan.runs] != list(range(len(plan.tiles))):
        raise ValueError(f"{plan.conv.name}: segmented takes 2 or more segments of an untapped program with one "
                         f"run per tile")
    geo = geo or Geometry(n * seg, M, plan.geo.R, plan.geo.epoch, (1, seg))
    if (geo.N, geo.M) != (n * seg, M) or seg not in geo.taps:
        raise ValueError(f"{plan.conv.name}: {seg} segments of {n} x {M} do not make a row of ({geo.N}, {geo.M}) "
                         f"with taps {geo.taps}")
    tiles, runs = [], []
    for a in range(0, len(plan.runs), seg):
        part = plan.runs[a:a + seg]
        v = max(len(x) for _, x, _ in part)
        w_idx = np.full((geo.N, M), -1, dtype=np.int64)
        x_idx = np.full((v, geo.N), -1, dtype=np.int64)
        y_idx = np.full((v, seg * M), -1, dtype=np.int64)
        for s, (t, x, y) in enumerate(part):
            w_idx[s * n:(s + 1) * n] = plan.tiles[t]
            x_idx[:len(x), s * n:(s + 1) * n] = x
            y_idx[:len(y), s * M:(s + 1) * M] = y
        tiles.append(w_idx)
        runs.append((len(tiles) - 1, x_idx, y_idx))
    return Plan(plan.conv, geo, tiles, runs, dict(plan.mapping, seg=seg), plan.frames, seg)


def _beats(plan):
    return sum(ceil_div(len(x), plan.geo.epoch) + len(x) for _, x, _ in plan.runs)


def map_layer(conv, geo, frames=None, dw="packed", objective="beats", seg=None):
    """Dense mapping for groups == 1; for a depthwise layer the packed mapping, or "naive" (one pixel of one
    channel per beat, the other columns idle). On a geometry with taps the layer is mapped on (N / seg, M) and
    `segmented`. seg None takes the tap with the fewest beats (then rows, then segments) among those whose rows
    leave no more partial sums to add outside the macro than the untapped row does."""
    if dw not in DW_MAPPINGS:
        raise ValueError(f"dw {dw!r}, expected one of {DW_MAPPINGS}")
    if seg is not None and seg not in geo.taps:
        raise ValueError(f"seg {seg}, the geometry has taps {geo.taps}")

    def program(g):
        if conv.groups == 1:
            return map_dense(conv, g, frames)
        return map_depthwise(conv, g, frames, pack=(1, 1, 1) if dw == "naive" else None, objective=objective)

    base = program(geo)
    if seg == 1 or geo.taps == (1,):
        return base
    best = key = None
    for s in geo.taps if seg is None else (seg,):
        plan = base
        if s > 1:
            small = program(Geometry(geo.N // s, geo.M, geo.R, geo.epoch))
            if seg is None and small.mapping["lane_tiles"] > base.mapping["lane_tiles"]:
                continue
            plan = segmented(small, s, geo)
        k = (_beats(plan), len(plan.tiles), s)
        if key is None or k < key:
            best, key = plan, k
    return best


def chunked(plan, beats):
    """The same program with every run cut into pieces of at most `beats` vectors, visiting all tiles for one piece
    before moving to the next: fewer partial sums alive at once, more row changes. Runs must have equal length."""
    lengths = {len(x) for _, x, _ in plan.runs}
    if len(lengths) > 1:
        raise ValueError("runs of different lengths")
    v = lengths.pop() if lengths else 0
    runs = [(t, x[a:a + beats], y[a:a + beats]) for a in range(0, v, beats) for t, x, y in plan.runs]
    return Plan(plan.conv, plan.geo, plan.tiles, runs, dict(plan.mapping, chunk=beats), plan.frames, plan.seg)


# ---------------------------------------------------------------- checking and counting

def validate(plan):
    """Shapes and index ranges of a program (what makes it runnable on the geometry)."""
    conv, (N, M), S = plan.conv, (plan.geo.N, plan.geo.M), plan.seg
    nx, nw, ny = math.prod(conv.in_shape), conv.weights, math.prod(conv.out_shape)
    if S not in plan.geo.taps:
        raise MappingError(f"{conv.name}: {S} segments on a geometry with taps {plan.geo.taps}")
    for k, w in enumerate(plan.tiles):
        if w.shape != (N, M) or w.min() < -1 or w.max() >= nw:
            raise MappingError(f"{conv.name}: tile {k} is not an {N} x {M} array of weight indices")
    for k, (t, x, y) in enumerate(plan.runs):
        if not 0 <= t < len(plan.tiles):
            raise MappingError(f"{conv.name}: run {k} names tile {t}")
        if x.ndim != 2 or x.shape[1] != N or y.shape != (len(x), S * M):
            raise MappingError(f"{conv.name}: run {k} has shapes {x.shape}, {y.shape}")
        if x.size and (x.min() < -1 or x.max() >= nx or y.min() < -1 or y.max() >= ny):
            raise MappingError(f"{conv.name}: run {k} has an index out of range")


def segment_sums(x, w, seg=1):
    """What one beat delivers, for V beats: x[V, N] @ w[N, M] over each segment of N / seg lanes, [V, seg * M]."""
    if seg == 1:
        return x @ w
    n = w.shape[0] // seg
    return np.concatenate([x[:, s * n:(s + 1) * n] @ w[s * n:(s + 1) * n] for s in range(seg)], axis=1)


def delivered(plan):
    """(x, w, y) of every product the program adds into an accumulator, in run order."""
    out = [[], [], []]
    N, M = plan.geo.N, plan.geo.M
    col = (np.arange(N) // (N // plan.seg))[:, None] * M + np.arange(M)      # the sum each cell's product is in
    for t, x, y in plan.runs:
        w = plan.tiles[t]
        dest = y[:, col]                                                     # [V, N, M]
        v, l, m = np.nonzero((x[:, :, None] >= 0) & (w[None] >= 0) & (dest >= 0))
        for acc, a in zip(out, (x[v, l], w[l, m], dest[v, l, m])):
            acc.append(a)
    return tuple(np.concatenate(a) if a else np.zeros(0, dtype=np.int64) for a in out)


def check(plan):
    """Raise MappingError unless the program delivers every MAC of its layer (for its frames) exactly once and
    nothing else. Returns the number of MACs. No weight or input values are involved. The frames are those of
    plan.frames: whether they are the frames a hop has to compute is not checked here (cimsched.hop_frames)."""
    validate(plan)
    conv = plan.conv
    nw, ny = conv.weights, math.prod(conv.out_shape)
    want, got = (np.sort((x.astype(np.int64) * nw + w) * ny + y)
                 for x, w, y in (work(conv, plan.frames), delivered(plan)))
    if want.size != got.size or not np.array_equal(want, got):
        missing, extra = np.setdiff1d(want, got).size, np.setdiff1d(got, want).size
        repeated = got.size - np.unique(got).size
        raise MappingError(f"{conv.name}: {missing} MACs missing, {extra} not in the layer, {repeated} repeated")
    return int(want.size)


def count(plan):
    """Counts read off a program:
    rows, runs      row images, and visits to them
    triggers        cim_en pulses = RELOAD beats (a run longer than the epoch is re-triggered)
    reuse_beats     beats that compute; beats = triggers + reuse_beats
    cells_used      cells holding a weight; fill = cells_used / (rows * N * M)
    products        products added into accumulators (in-range inputs only)
    macs            the layer's MACs for these frames in the project convention (taps on padding included)
    utilization     macs / (beats * N * M)
    xin_bytes       input bytes driven on lanes (-1 lanes not counted)
    acc_writes      sums collected; outputs = distinct accumulators; psum_adds = acc_writes - outputs
    psum_peak       accumulators holding an unfinished sum at a run boundary, at most
    vectors_max     longest run
    seg             segments the rows are read in: up to seg * M sums leave the macro per beat"""
    conv, geo = plan.conv, plan.geo
    ny = math.prod(conv.out_shape)
    triggers = reuse = products = xin = writes = 0
    first, last = np.full(ny, -1, dtype=np.int64), np.full(ny, -1, dtype=np.int64)
    for k, (t, x, y) in enumerate(plan.runs):
        triggers += ceil_div(len(x), geo.epoch)
        reuse += len(x)
        xin += int((x >= 0).sum())
        got = y >= 0
        writes += int(got.sum())
        products += int((segment_sums((x >= 0).astype(np.int64), (plan.tiles[t] >= 0).astype(np.int64), plan.seg)
                         * got).sum())
        ys = np.unique(y[got])
        first[ys] = np.where(first[ys] < 0, k, first[ys])
        last[ys] = k
    seen = first >= 0
    live = np.zeros(len(plan.runs) + 1, dtype=np.int64)
    np.add.at(live, first[seen], 1)
    np.add.at(live, last[seen], -1)
    frames = conv.out_shape[2] if plan.frames is None else len(plan.frames)
    macs = conv.macs // conv.out_shape[2] * frames if conv.out_shape[2] else 0
    beats = triggers + reuse
    used = sum(int((w >= 0).sum()) for w in plan.tiles)
    return dict(rows=len(plan.tiles), runs=len(plan.runs), triggers=triggers, reuse_beats=reuse, beats=beats,
                cells_used=used, fill=used / (len(plan.tiles) * geo.cells) if plan.tiles else 0.0,
                products=products, macs=macs, utilization=macs / (beats * geo.cells) if beats else 0.0,
                xin_bytes=xin, acc_writes=writes, outputs=int(seen.sum()), psum_adds=writes - int(seen.sum()),
                psum_peak=int(np.cumsum(live)[:-1].max()) if len(plan.runs) > 1 else 0,
                vectors_max=max((len(x) for _, x, _ in plan.runs), default=0), seg=plan.seg)


# ---------------------------------------------------------------- networks

def bundle_convs(bundle):
    """The conv2d and ssn_conv2d nodes of a BC-ResNet integer bundle (src/kwsnpu/bcresnet.py) as Conv, in graph
    order. Pooling, add and lut nodes do no MAC and stay outside the macro."""
    from . import bcresnet as bc
    shapes = bc.infer_shapes(bundle)
    out = []
    for node in bundle.nodes:
        if node["op"] in bc.CONV_OPS:
            spec = node["spec"]
            o, _, kf, kt = bundle.ref(spec["weight"]).shape
            out.append(Conv(node["name"], shapes[node["inputs"][0]], o, (kf, kt), tuple(spec["stride"]),
                            tuple(spec["padding"]), tuple(spec["dilation"]), spec["groups"]))
    return out


def dscnn_convs(input_shape, layers):
    """The conv, dwconv, pwconv and fc layers of a DS-CNN description (src/kwsnpu/model.py, shapes (H, W, C) with
    H = time) as Conv with F = W and T = H; fc reads its whole input as one reduction. avgpool does no MAC."""
    from .model import infer_shapes
    out = []
    for layer, (h, w, c), (oh, ow, oc) in infer_shapes(input_shape, layers):
        if layer.kind in ("conv", "dwconv"):
            (kh, kw), (sh, sw) = layer.kernel, layer.stride
            pad = (0, 0)
            if layer.padding == "same":
                pad = (same_pad_total(w, kw, sw) // 2, same_pad_total(h, kh, sh) // 2)
            out.append(Conv(layer.name, (c, w, h), oc, (kw, kh), (sw, sh), pad,
                            groups=c if layer.kind == "dwconv" else 1, out_ft=(ow, oh)))
        elif layer.kind == "pwconv":
            out.append(Conv(layer.name, (c, w, h), oc))
        elif layer.kind == "fc":
            out.append(Conv(layer.name, (c, w, h), oc, (w, h)))
    return out
