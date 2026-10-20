"""Frame machine: a BC-ResNet integer bundle executed one feature frame at a time, with explicit state, on a PE of
N lanes x M columns. A model to discuss an execution plane on, not a design: no RTL corresponds to it.

Three layers, each usable alone:

    schedule    static timing of frame-by-frame execution. A node's output frame q is computed when input frame
                q + lag arrives (lag = its cumulative look-ahead). A tensor keeps a ring of its last frames, as
                deep as its slowest reader needs; the frames beyond the newest one are the streaming state.
    program     the steps of one frame in execution order, with what each moves: one step per visit to a weight
                row (the runs of the mapping programs of kwsnpu.mapping), one per node outside the PE, and the
                steps of the decision. Counts only, the same for every frame.
    FrameMachine  executes the program on values: rings, the mapping programs through mapexec.run_ideal, and the
                bundle's own re-quantisation. Its logits must equal streamexec.stream_logits bit for bit.
    cost        cycles of a program under a `build`, a small set of assumed port widths and unit counts.

State policy. `hold` keeps every delayed tensor (what bcresnet.streaming_buffers counts). `recompute` drops the
ring of an add input when that input is a single-frame function of another input of the same add: the other input
is delayed anyway, so the first is computed a second time from it when the add runs. Same arithmetic, less state,
more MAC.

Before a node's first output frame (q < 0) it does not run and its frames read as zero, which is what stream
execution does by zero padding before the first frame of the stream.
"""
import math

import numpy as np

from . import bcresnet as bc
from . import cimsched as cs
from . import mapexec as mx
from . import mapping as mp
from . import streamexec as se
from .utils import ceil_div

POLICIES = ("hold", "recompute")
LAYOUTS = ("cf", "fc")           # byte order inside one frame of a tensor: channel fastest / frequency fastest
CATEGORIES = ("weights", "read", "compute", "requant", "write", "control")


# ---------------------------------------------------------------- schedule

def schedule(bundle, policy="hold"):
    """Static timing. Returns dict(
      order      frame-level node names in graph order; decision: the nodes from the window pool on
      lag        {tensor: frames its newest frame is behind the newest input frame}
      reads      {node: [(tensor, ages)]} with age = frames behind that tensor's newest frame
      redo       {add node: {input tensor: (producer node, its input tensor)}} computed again (policy recompute)
      depth      {tensor: frames its ring holds, the newest included}
      keeper     {tensor: (kind, node) of the reader that sets the depth}; kind line / delay / window
      window     frames of the window pool; pool: its name; src: the tensor it sums)"""
    if policy not in POLICIES:
        raise ValueError(f"policy {policy!r}, expected one of {POLICIES}")
    ctx = bc.cumulative_context(bundle)
    by_name = {n["name"]: n for n in bundle.nodes}
    order = [n["name"] for n in bundle.nodes if ctx[n["name"]] is not None]
    decision = [n["name"] for n in bundle.nodes if ctx[n["name"]] is None]
    lag = {bundle.input_name: 0, **{k: ctx[k][1] for k in order}}
    pools = [k for k in decision if by_name[k]["op"] == "avg_pool2d"]
    if len(pools) != 1 or decision[0] != pools[0]:
        raise NotImplementedError("expected one window pool, followed by the decision nodes")
    pool = by_name[pools[0]]
    if pool["spec"]["kernel_size"][0] != 1:
        raise NotImplementedError("window pool over frequency")
    src, window = pool["inputs"][0], int(pool["spec"]["kernel_size"][1])
    reads, redo, late = {}, {}, {}
    for name in order:
        node = by_name[name]
        taps = bc.time_taps(bundle, node)
        reads[name] = [(k, sorted(lag[name] - lag[k] - j for j in taps)) for k in node["inputs"]]
        for k, ages in reads[name]:
            if max(ages) > 0:
                late.setdefault(k, set()).add(name)
    # recompute: an add computes a delayed input again from another of its inputs instead of keeping its frames.
    # Only where that is sound and saves the ring: the producer is a conv on one frame of one tensor, that tensor
    # is itself read from its ring by this add, and nothing else reads the delayed tensor late.
    for name in order if policy == "recompute" else ():
        node, mine = by_name[name], {}
        if node["op"] != "add":
            continue
        for k in node["inputs"]:
            p = by_name.get(k)
            if p is None or lag[name] == lag[k] or p["op"] not in bc.CONV_OPS or len(p["inputs"]) != 1:
                continue
            j = p["inputs"][0]
            if bc.time_taps(bundle, p) != [0] or j not in node["inputs"] or late.get(k) != {name} or k == src:
                continue
            if j in mine or any(k == source for _, source in mine.values()):
                continue                # a chain: the tensor a recomputation reads must stay in its ring
            mine[k] = (k, j)
        if mine:
            redo[name] = mine
            reads[name] = [(k, a) for k, a in reads[name] if k not in mine]
    depth = {k: 1 for k in lag}
    keeper = {}

    def need(tensor, age, kind, node):
        if age + 1 > depth[tensor]:
            depth[tensor], keeper[tensor] = age + 1, (kind, node)

    for name in order:
        kind = "delay" if by_name[name]["op"] == "add" else "line"
        for k, ages in reads[name]:
            need(k, max(ages), kind, name)
    need(src, window, "window", pool["name"])
    return dict(order=order, decision=decision, lag=lag, reads=reads, redo=redo, depth=depth, keeper=keeper,
                window=window, pool=pool["name"], src=src)


def state_table(bundle, sched):
    """One row per tensor that keeps frames beyond its newest: dict(tensor, kind, node, channels, rows,
    bytes_per_frame, frames, bytes), frames = depth - 1."""
    shapes = bc.infer_shapes(bundle)
    out = []
    for k, d in sched["depth"].items():
        if d > 1:
            c, f, _ = shapes[k]
            kind, node = sched["keeper"][k]
            out.append(dict(tensor=k, kind=kind, node=node, channels=c, rows=f, bytes_per_frame=c * f, frames=d - 1,
                            bytes=c * f * (d - 1)))
    return out


# ---------------------------------------------------------------- program

def _plans(bundle, geo, dw="packed"):
    """{conv node: (Conv, mapping program of the frame it computes per hop, that frame's index in the window)}."""
    frames = cs.hop_frames(bundle, "stream", 1)
    by_name = {n["name"]: n for n in bundle.nodes}
    out = {}
    for conv in mp.bundle_convs(bundle):
        fr = frames[conv.name]
        cut = [j for j in bc.time_taps(bundle, by_name[conv.name]) if not 0 <= fr[0] + j < conv.in_shape[2]]
        if cut:
            # the program of that frame would treat these taps as padding at the edge of the window
            raise ValueError(f"{conv.name}: time taps {cut} leave the declared window of {conv.in_shape[2]} frames "
                             f"around frame {fr[0]}; the frame program needs a window that holds the whole kernel")
        out[conv.name] = (conv, mp.map_layer(conv, geo, frames=fr, dw=dw), fr[0])
    return out


def _words(conv, x_idx, t0, layout, word):
    """Memory words one run reads for its lanes: per beat, the distinct words of `word` bytes that hold the
    driven input elements, every frame of the tensor starting on a word boundary."""
    c_in, f_in, t_in = conv.in_shape
    ok = x_idx >= 0
    c, fi, tj = x_idx // (f_in * t_in), x_idx // t_in % f_in, x_idx % t_in
    off = fi * c_in + c if layout == "cf" else c * f_in + fi
    span = ceil_div(c_in * f_in, word)
    key = np.where(ok, (tj - t0 + t_in) * span + off // word, -1)
    key = np.sort(key, axis=1)
    new = (key[:, 1:] != key[:, :-1]) & (key[:, 1:] >= 0)
    return int(new.sum() + (key[:, 0] >= 0).sum())


def _pe_steps(name, conv, plan, t0, row0, words, again=False):
    """One step per run of a mapping program. words: the (layout, word bytes) pairs to count lane reads for."""
    ny = math.prod(conv.out_shape)
    first, last = np.full(ny, -1, np.int64), np.full(ny, -1, np.int64)
    for k, (_, _, y) in enumerate(plan.runs):
        ys = np.unique(y[y >= 0])
        first[ys] = np.where(first[ys] < 0, k, first[ys])
        last[ys] = k
    steps = []
    n, m = plan.geo.N, plan.geo.M
    col = (np.arange(n) // (n // plan.seg))[:, None] * m + np.arange(m)      # the sum each cell's product is in
    for k, (t, x, y) in enumerate(plan.runs):
        tile = plan.tiles[t]
        sums = int((y >= 0).sum())
        macs = int(((tile >= 0)[None] & (y[:, col] >= 0)).sum())
        started, done = int((first == k).sum()), int((last == k).sum())
        steps.append(dict(node=name, op="pe", run=k, row=row0 + t, beats=len(x),
                          triggers=ceil_div(len(x), plan.geo.epoch), lanes=int((x >= 0).sum()),
                          lanes_used=int((x >= 0).any(axis=0).sum()), cols_used=int((y >= 0).any(axis=0).sum()),
                          cells=int((tile >= 0).sum()), sums=sums, psum_adds=sums - started, outputs=done,
                          macs=macs,
                          words={f"{lay}{w}": _words(conv, x, t0, lay, w) for lay, w in words}, again=again))
    return steps


def program(bundle, geo, policy="hold", dw="packed", words=(("cf", 4),)):
    """The steps of one frame followed by those of one decision, as dicts. Common keys: node, op, outputs (int8
    elements the step completes), reads [(tensor, ages)], write (tensor or None).
      op "pe"    a run: row (row image, counted over the network), beats, triggers, lanes (input bytes driven),
                 lanes_used / cols_used (of N / M), cells, sums (column sums collected), psum_adds, macs
                 (cells holding a weight x beats that collect their sum: the project's MAC count, taps on padding
                 included), words ({layout + word bytes: memory words read}), again (a recomputed node)
      op "pool" / "add" / "lut"   a node outside the PE: in_bytes it reads (a recomputed input is counted as
                 written to a work buffer and read back), requants (multiplications by a re-quantisation
                 multiplier: one per input element of an add, a broadcast input once per channel; one per output
                 of a pool), lookups
      op "wsum"  the running sum of the window pool: in_bytes (newest and oldest frame), requants
    Returns (steps, rows) with rows the row images the network needs."""
    sched = schedule(bundle, policy)
    shapes = bc.infer_shapes(bundle)
    plans = _plans(bundle, geo, dw)
    by_name = {n["name"]: n for n in bundle.nodes}
    row0, base = {}, 0
    for name, (_, plan, _) in plans.items():
        row0[name], base = base, base + len(plan.tiles)

    def pe(name, reads, again=False):
        conv, plan, t0 = plans[name]
        out = _pe_steps(name, conv, plan, t0, row0[name], words, again)
        for s in out:
            s.update(reads=reads, write=None)
        if not again:
            out[-1]["write"] = name
        return out

    steps = []
    for name in sched["order"]:
        node, (c, f, _) = by_name[name], shapes[name]
        reads = sched["reads"][name]
        if node["op"] in bc.CONV_OPS:
            steps += pe(name, reads)
            continue
        for k, (p, j) in sched["redo"].get(name, {}).items():
            steps += pe(p, [(j, [sched["lag"][name] - sched["lag"][j]])], again=True)
        in_bytes = sum(math.prod(shapes[k][:2]) for k in node["inputs"])
        steps.append(dict(node=name, op={"avg_pool2d": "pool"}.get(node["op"], node["op"]), outputs=c * f,
                          reads=reads, write=name, in_bytes=in_bytes,
                          requants=in_bytes if node["op"] == "add" else 0 if node["op"] == "lut" else c * f,
                          lookups=c * f if node["op"] == "lut" else 0))
    c, f, _ = shapes[sched["src"]]
    steps.append(dict(node=sched["pool"], op="wsum", outputs=c * f, reads=[(sched["src"], [0, sched["window"]])],
                      write=sched["pool"], in_bytes=2 * c * f, requants=c * f, lookups=0))
    for name in sched["decision"][1:]:
        if by_name[name]["op"] not in bc.CONV_OPS:
            raise NotImplementedError(f"{name}: {by_name[name]['op']} after the window pool")
        steps += pe(name, [(by_name[name]["inputs"][0], [0])])
    return steps, base


def totals(steps):
    """Sums over a program: beats (RELOAD + REUSE), row visits, lane bytes, sums, partial-sum adds, outputs by
    place, bytes read outside the PE, re-quantisations, lookups, bytes written to the activation memory."""
    pe = [s for s in steps if s["op"] == "pe"]
    ew = [s for s in steps if s["op"] != "pe"]
    out = dict(visits=len(pe), beats=sum(s["beats"] + s["triggers"] for s in pe),
               lanes=sum(s["lanes"] for s in pe), sums=sum(s["sums"] for s in pe),
               psum_adds=sum(s["psum_adds"] for s in pe), pe_outputs=sum(s["outputs"] for s in pe),
               again_beats=sum(s["beats"] + s["triggers"] for s in pe if s["again"]),
               ew_outputs=sum(s["outputs"] for s in ew), ew_in_bytes=sum(s["in_bytes"] for s in ew),
               ew_requants=sum(s["requants"] for s in ew), lookups=sum(s["lookups"] for s in ew))
    out["written"] = sum(s["outputs"] for s in steps)
    for key in (pe[0]["words"] if pe else {}):
        out["words_" + key] = sum(s["words"][key] for s in pe)
    return out


# ---------------------------------------------------------------- cycles

def cost(steps, geo, build):
    """Cycles of each step under a build, dict(
      word        bytes one activation-memory access moves ("N": as many as the PE has lanes)
      layout      "cf" or "fc", the byte order the lane reads are counted for
      units       re-quantisation units ("M": one per column)
      row_load    cycles to make a row image the active one, beyond its RELOAD beat: 0 (the rows are resident) or
                  "cells" (the weights of the row come from a store, one memory word per cycle)
      pipelined   True: reading, computing, re-quantising and writing overlap and a step takes the longest of
                  the four; False: they follow each other
      ctl         cycles of control per step)
    Per step: read = memory words read (lanes, or the inputs of a node outside the PE); compute = beats of the PE;
    requant = re-quantisations and lookups / units (a PE output is re-quantised once); write = words written;
    weights = row_load per visit. Address generation costs no cycle of its own: every address of a frame is known
    when the program is built.
    Returns one dict per step with the CATEGORIES and `cycles`."""
    word = geo.N if build["word"] == "N" else int(build["word"])
    units = geo.M if build["units"] == "M" else int(build["units"])
    key = f"{build['layout']}{word}"
    stages = ("read", "compute", "requant", "write")
    out = []
    for s in steps:
        if s["op"] == "pe":
            load = ceil_div(s["cells"], word) if build["row_load"] == "cells" else int(build["row_load"])
            c = dict(weights=load, read=s["words"][key], compute=s["beats"] + s["triggers"],
                     requant=ceil_div(s["outputs"], units))
        else:
            c = dict(weights=0, read=ceil_div(s["in_bytes"], word), compute=0,
                     requant=ceil_div(max(s["requants"], s["lookups"]), units))
        c.update(write=ceil_div(s["outputs"], word), control=build["ctl"])
        if build["pipelined"]:
            top = max(stages, key=lambda k: c[k])
            c = {k: (0 if k in stages and k != top else v) for k, v in c.items()}
        c["cycles"] = sum(c[k] for k in CATEGORIES)
        out.append(c)
    return out


# ---------------------------------------------------------------- execution

class FrameMachine:
    """push(column) takes the next feature frame (int8 [F]) and returns the int8 logits of the window that ends
    `lag` frames earlier, or None while no window is complete. projection(q) is what the window pool sums."""

    def __init__(self, bundle, geo, policy="hold", dw="packed"):
        self.bundle, self.geo = bundle, geo
        self.sched = schedule(bundle, policy)
        self.shapes = bc.infer_shapes(bundle)
        self.plans = _plans(bundle, geo, dw)
        self.nodes = {n["name"]: n for n in bundle.nodes}
        graph = bundle.manifest["graph"]
        self.single = {k: bc.Bundle(bundle.root, dict(bundle.manifest, graph=dict(graph, nodes=[n])), bundle.tensors,
                                    bundle.arrays) for k, n in self.nodes.items()}
        self.dummy = np.zeros((1,) + tuple(bundle.input_shape[:2]) + (1,), np.int64)
        self.ring = {k: np.zeros((d,) + self.shapes[k][:2], np.int64) for k, d in self.sched["depth"].items()}
        _, _, _, self.mult, self.shift = se.pool_node(bundle, self.sched["pool"])
        self.sum = np.zeros(self.shapes[self.sched["src"]][:2], np.int64)
        self.n = 0
        self.macs = 0

    @property
    def lag(self):
        """Frames between the last frame of a window and the input frame that completes its decision."""
        return self.sched["lag"][self.sched["src"]]

    def state_bytes(self):
        return sum(r[1:].size for r in self.ring.values())

    def _get(self, tensor, age):
        q = self.n - self.sched["lag"][tensor] - age
        depth = self.sched["depth"][tensor]
        if age >= depth:
            raise RuntimeError(f"{tensor}: age {age} is outside its ring of {depth} frames")
        return self.ring[tensor][q % depth] if q >= 0 else np.zeros(self.shapes[tensor][:2], np.int64)

    def _put(self, tensor, value):
        q = self.n - self.sched["lag"][tensor]
        self.ring[tensor][q % self.sched["depth"][tensor]] = value

    def _conv(self, name, source, ages):
        """Output frame [C, F] of a conv node from frames of `source` at `ages` (oldest first = first tap)."""
        conv, plan, t0 = self.plans[name]
        node = self.nodes[name]
        taps = bc.time_taps(self.bundle, node)
        x = np.zeros(conv.in_shape, np.int64)
        for j, age in zip(taps, sorted(ages, reverse=True)):
            if 0 <= t0 + j < conv.in_shape[2]:
                x[:, :, t0 + j] = source(age)
        spec = node["spec"]
        acc = mx.run_ideal(plan, x, self.bundle.ref(spec["weight"])).reshape(conv.out_shape)[:, :, t0]
        acc = acc + np.asarray(self.bundle.ref(spec["bias"]), np.int64).reshape(-1, 1)
        self.macs += conv.macs // conv.out_shape[2]
        vals, _ = bc.run_integer(self.single[name], self.dummy, feed={node["inputs"][0]: self.dummy[:, :1, :1]},
                                 acc_fn=lambda _n, _x: acc[None, :, :, None])
        return np.asarray(vals[name], np.int64)[0, :, :, 0]

    def _node(self, name):
        node, sched = self.nodes[name], self.sched
        reads = dict(sched["reads"][name])
        if node["op"] in bc.CONV_OPS:
            k = node["inputs"][0]
            return self._conv(name, lambda age: self._get(k, age), reads[k])
        feed = {k: self._get(k, a[0]) for k, a in reads.items()}
        for k, (p, j) in sched["redo"].get(name, {}).items():
            age = sched["lag"][name] - sched["lag"][j]
            feed[k] = self._conv(p, lambda _a: self._get(j, age), [0])
        vals, _ = bc.run_integer(self.single[name], self.dummy, feed={k: v[None, :, :, None] for k, v in feed.items()})
        return np.asarray(vals[name], np.int64)[0, :, :, 0]

    def push(self, column):
        sched = self.sched
        self.ring[self.bundle.input_name][self.n % sched["depth"][self.bundle.input_name]] = (
            np.asarray(column, np.int64).reshape(self.shapes[self.bundle.input_name][:2]))
        for name in sched["order"]:
            if self.n - sched["lag"][name] >= 0:
                self._put(name, self._node(name))
        q = self.n - self.lag
        logits = None
        if q >= 0:
            self.sum += self._get(sched["src"], 0) - self._get(sched["src"], sched["window"])
            if q >= sched["window"] - 1:
                x = se.pool_requant(self.sum, self.mult, self.shift).astype(np.int64)
                for name in sched["decision"][1:]:
                    conv, plan, _ = self.plans[name]
                    spec = self.nodes[name]["spec"]
                    acc = mx.run_ideal(plan, x.reshape(conv.in_shape), self.bundle.ref(spec["weight"]))
                    acc = acc.reshape(conv.out_shape) + np.asarray(self.bundle.ref(spec["bias"]),
                                                                   np.int64).reshape(-1, 1, 1)
                    self.macs += conv.macs
                    vals, _ = bc.run_integer(self.single[name], self.dummy, acc_fn=lambda _n, _x: acc[None],
                                             feed={self.nodes[name]["inputs"][0]: self.dummy[:, :1, :1]})
                    x = np.asarray(vals[name], np.int64)[0]
                logits = x.reshape(-1).astype(np.int8)
        self.n += 1
        return logits

    def projection(self):
        """The newest frame of the tensor the window pool sums, int8 [C]; None before its first frame."""
        if self.n - 1 - self.lag < 0:
            return None
        q = self.n - 1 - self.lag
        return self.ring[self.sched["src"]][q % self.sched["depth"][self.sched["src"]]].reshape(-1).astype(np.int8)


def run(bundle, feat, geo, policy="hold", dw="packed"):
    """Feed feat [F, NF] frame by frame. Returns (logits [W, classes] int8, projection [C, P] int8, machine): row w
    of the logits is the window of frames w .. w + window - 1 of the projection, as streamexec.stream_logits."""
    m = FrameMachine(bundle, geo, policy, dw)
    logits, proj = [], []
    for n in range(feat.shape[1]):
        y = m.push(feat[:, n])
        p = m.projection()
        if p is not None:
            proj.append(p)
        if y is not None:
            logits.append(y)
    return (np.array(logits, np.int8).reshape(len(logits), -1),
            np.array(proj, np.int8).reshape(len(proj), -1).T, m)
