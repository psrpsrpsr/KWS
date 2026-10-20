"""Streaming form of keyword-spotting networks: state by kind, traffic, lag, rates, and the price of the data-flow
forms they share (results/kws_patterns).

Pure functions, no file access.  A network is a list of `Node` in execution order over (time, frequency, channels);
the stream delivers one input frame per hop.  Three reference designs are counted for every network:

  G0  whole window: every decision recomputes the whole input window;
  G1  stream with copied state: every held byte is read and written once each time its tensor gets a new frame;
  G2  stream with rings: state stays in place, only the frames at the tap positions are read and one frame per
      ring is written.  G2 is the comparator of every saving.

Definitions (they follow results/frame_plane/frame_plane.md sections 1 and 2):

  reach   ke = d (k - 1) + 1; with `pb` frames of padding before, a node reads pb frames of the past and
          la = ke - 1 - pb frames of the future (its look-ahead);
  lag     output frame q of a node can be computed when input frame q + lag (in hops) has arrived:
          lag_out = lag_in + la x (hops per input frame of the node);
  state   `line`: the ke - 1 past frames of its input a node with a kernel in time must still have;
          `delay`: at an add, the input with the smaller lag waits, ceil(lag difference / hops per frame) frames;
          `window`: a mean over the last W frames keeps W frames of its input (the running sum of the dedicated
          structure is counted apart, see `form_rows`);
  per consumer / per producer: each reader keeps its own ring / one ring per tensor as deep as its slowest reader.

Bytes are INT8 elements (1 byte each).  All energies in pJ, powers in uW; every uW depends on the placeholder
constants handed in as `prices`.
"""
from __future__ import annotations

import math
from dataclasses import dataclass, replace

from . import gapring

WEIGHTED = ("conv", "dw")
STATE_KINDS = ("line", "delay", "window")
K_BUCKETS = ("K<8", "K 8..31", "K=32", "K>32")
GROUPS = ("compute", "state_traffic", "scratch_traffic", "state_retention", "requant", "parameters", "weights")
ACC_BYTES = 4  # a 32-bit accumulator
IN_BUILT, NOT_A_FORM = "already in the built design", "not a data-flow form"


@dataclass(frozen=True)
class Node:
    """One node. kind: input | conv (dense, also 1 x 1 and the classifier) | dw (depthwise) | add | mean_f (mean
    over frequency) | lut (elementwise) | mean_t (mean over the window in time and over what is left of frequency).
    Padding rules: `same` (TensorFlow: total padding from the window length, the odd frame after), `symmetric`
    ((ke - 1) // 2 on each side), `valid`, and in time `causal` (all ke - 1 frames before)."""
    name: str
    kind: str
    inputs: tuple = ()
    cout: int = 0
    freq: int = 0
    kt: int = 1
    kf: int = 1
    st: int = 1
    sf: int = 1
    dt: int = 1
    pad_t: str = "same"
    pad_f: str = "same"
    tag: str = ""


def pad_before(size, ke, stride, rule):
    """Frames of padding in front of the first input frame."""
    if rule == "causal":
        return ke - 1
    if rule == "symmetric":
        return (ke - 1) // 2
    if rule == "same":
        return max((math.ceil(size / stride) - 1) * stride + ke - size, 0) // 2
    if rule == "valid":
        return 0
    raise ValueError(f"unknown padding rule {rule!r}")


def out_len(size, ke, stride, rule):
    """Output length along one axis of `size` inputs."""
    if rule in ("same", "causal"):
        return math.ceil(size / stride)
    if rule == "symmetric":
        return (size + 2 * ((ke - 1) // 2) - ke) // stride + 1
    if rule == "valid":
        return (size - ke) // stride + 1
    raise ValueError(f"unknown padding rule {rule!r}")


# ---------------------------------------------------------------- graphs

def layer_nodes(input_shape, layers, pad_t="same", pad_f="same"):
    """Nodes for a layer list in the format of kwsnpu.model / configs/memcim.json `workloads` (input (T, F, C);
    kinds conv, dwconv, pwconv, avgpool, fc; `input_of` = takes the input of an earlier layer, `add_with` = its
    output is added to that layer's output).  Returns (nodes, window frames)."""
    frames, freq, ch = input_shape
    nodes = [Node("input", "input", cout=ch, freq=freq)]
    cur, src = "input", {}
    for e in layers:
        kind, name = e["kind"], e["name"]
        inp = src[e["input_of"]] if "input_of" in e else cur
        src[name] = inp
        kt, kf = e.get("kernel", (1, 1))
        st, sf = e.get("stride", (1, 1))
        pt, pf = (e.get("padding", "same"),) * 2 if e.get("padding", "same") == "valid" else (pad_t, pad_f)
        if kind == "conv":
            nodes.append(Node(name, "conv", (inp,), cout=e["cout"], kt=kt, kf=kf, st=st, sf=sf, pad_t=pt, pad_f=pf))
        elif kind == "dwconv":
            nodes.append(Node(name, "dw", (inp,), kt=kt, kf=kf, st=st, sf=sf, pad_t=pt, pad_f=pf))
        elif kind in ("pwconv", "fc"):
            nodes.append(Node(name, "conv", (inp,), cout=e["cout"]))
        elif kind == "avgpool":
            nodes.append(Node(name, "mean_t", (inp,)))
        else:
            raise ValueError(f"no node for layer kind {kind!r}")
        cur = name
        if "add_with" in e:
            nodes.append(Node(name + "_add", "add", (e["add_with"], name)))
            cur = name + "_add"
    return nodes, frames


def bcresnet_nodes(spec, add_order="reference"):
    """Nodes of a BC-ResNet from its public table (`spec`: bands, head, stages, tail, classes).  In a block: f2 =
    3 x 1 depthwise over frequency, mean over frequency, f1 = 1 x 3 dilated depthwise over time, a look-up (swish)
    and a 1 x 1 convolution, broadcast add back; the first block of a stage has a 1 x 1 convolution in front and
    no identity.  `add_order` of the blocks with an identity: `reference` = (f2 + f1) + x, two tensors wait for
    f1; `early` = (x + f2) + f1, one tensor waits (another rounding order)."""
    if add_order not in ("reference", "early"):
        raise ValueError(f"unknown add order {add_order!r}")
    h = spec["head"]
    nodes = [Node("input", "input", cout=1, freq=spec["bands"]),
             Node("head", "conv", ("input",), cout=h["channels"], kt=h["kernel"][0], kf=h["kernel"][1],
                  sf=h["freq_stride"], pad_t="symmetric", pad_f="symmetric", tag="head")]
    x = "head"
    for si, s in enumerate(spec["stages"]):
        tag = f"d{s['dilation']}"
        for bi in range(s["blocks"]):
            p = f"s{si}b{bi}"

            def n(name, kind, inputs, **kw):
                nodes.append(Node(f"{p}.{name}", kind, tuple(inputs), tag=tag, pad_t="symmetric",
                                  pad_f="symmetric", **kw))
                return f"{p}.{name}"

            first = bi == 0
            src = n("pw_in", "conv", [x], cout=s["channels"]) if first else x
            f2 = n("dw_f", "dw", [src], kf=3, sf=s["freq_stride"] if first else 1)
            pw = n("pw", "conv", [n("lut", "lut", [n("dw_t", "dw", [n("mean_f", "mean_f", [f2])], kt=3,
                                                    dt=s["dilation"])])], cout=s["channels"])
            if first:
                x = n("add_bc", "add", [f2, pw])
            elif add_order == "reference":
                x = n("add_id", "add", [n("add_bc", "add", [f2, pw]), x])
            else:
                x = n("add_bc", "add", [n("add_id", "add", [x, f2]), pw])
    t = spec["tail"]
    nodes += [Node("tail.dw", "dw", (x,), kt=t["kernel"][0], kf=t["kernel"][1], pad_t="symmetric", pad_f="valid",
                   tag="tail"),
              Node("tail.pw", "conv", ("tail.dw",), cout=t["channels"], tag="tail"),
              Node("pool", "mean_t", ("tail.pw",), tag="tail"),
              Node("cls", "conv", ("pool",), cout=spec["classes"], tag="tail")]
    return nodes


def with_causal(nodes, tags=None):
    """The same graph with every kernel in time (of the nodes whose tag is in `tags`; None = all) reaching into
    the past only.  Another function than the published one: needs retraining."""
    return [replace(n, pad_t="causal") if n.kind in WEIGHTED and n.kt > 1 and (tags is None or n.tag in tags) else n
            for n in nodes]


# ---------------------------------------------------------------- the counter

def analyse(nodes, window, start=0):
    """Count the streaming form of `nodes` for a window of `window` input frames.  Returns dict(nodes, rings,
    totals): per node the shape, timing, work and traffic of one run; per ring (tensor, reader) its kind and depth;
    totals per hop (mean over the hops of the slowest rate) and per decision of G0.

    `start` is the index of the first of the identical input frames of a quiet stretch (its alignment to the
    strides in time); `skip_hop`, `flag_hop` and `write_stop_hop` are hops counted from that frame.  Nothing else
    depends on it."""
    rows, by = [], {}
    for idx, n in enumerate(nodes):
        ins = [by[i] for i in n.inputs]
        r = dict(index=idx, name=n.name, kind=n.kind, tag=n.tag, inputs="+".join(n.inputs), kt=n.kt, dt=n.dt,
                 ke=1, pb=0, la=0, st=1, mac=0,
                 K=0, weights=0, param_sets=0, old_read=0, fresh_read=0, add_elems=0, broadcast=0, bcast_reads=0,
                 bcast_values=0, window=0, needs=[])
        if n.kind == "input":
            r.update(F=n.freq, C=n.cout, T=window, period=1, lag=0, q0=start)
        else:
            a = ins[0]
            r.update(F=a["F"], C=a["C"], T=a["T"], period=a["period"], lag=a["lag"], q0=a["q0"])
        if n.kind in WEIGHTED:
            ke = n.dt * (n.kt - 1) + 1
            pb = pad_before(a["T"], ke, n.st, n.pad_t)
            cin = a["C"]
            r.update(ke=ke, pb=pb, la=ke - 1 - pb, st=n.st, T=out_len(a["T"], ke, n.st, n.pad_t),
                     F=out_len(a["F"], n.kf, n.sf, n.pad_f), C=n.cout if n.kind == "conv" else cin,
                     period=a["period"] * n.st, lag=a["lag"] + (ke - 1 - pb) * a["period"],
                     q0=math.ceil((a["q0"] + pb) / n.st))
            r["K"] = n.kt * n.kf * (cin if n.kind == "conv" else 1)
            r["weights"] = r["K"] * r["C"]
            r["mac"] = r["weights"] * r["F"]
            r["param_sets"] = r["C"]
            r["old_read"], r["fresh_read"] = (n.kt - 1) * a["bytes"], a["bytes"]
            if ke > 1:
                r["needs"].append((a["name"], "line", ke - 1, n.kt - 1, n.kt - 1))
        elif n.kind == "add":
            b = ins[1]
            if a["C"] != b["C"] or a["period"] != b["period"] or (a["F"] != b["F"] and min(a["F"], b["F"]) != 1):
                raise ValueError(f"{n.name}: the inputs of the add do not fit")
            r.update(F=max(a["F"], b["F"]), lag=max(a["lag"], b["lag"]), q0=max(a["q0"], b["q0"]))
            r["add_elems"] = r["F"] * r["C"]
            r["broadcast"] = r["add_elems"] if a["F"] != b["F"] else 0
            for i in ins:
                wait = math.ceil((r["lag"] - i["lag"]) / r["period"])
                if wait:
                    r["needs"].append((i["name"], "delay", wait, 1, 1))
                    r["old_read"] += i["bytes"]
                elif i["F"] != r["F"]:  # the broadcast operand: G2 reads it once per element of the sum
                    r["fresh_read"] += r["add_elems"]
                    r["bcast_reads"], r["bcast_values"] = r["add_elems"], i["bytes"]
                else:
                    r["fresh_read"] += i["bytes"]
        elif n.kind == "mean_f":
            r.update(F=1, fresh_read=a["bytes"])
        elif n.kind == "lut":
            r.update(fresh_read=a["bytes"])
        elif n.kind == "mean_t":
            w = a["T"]
            r.update(F=1, T=1, window=w, q0=a["q0"] + w - 1, old_read=(w - 1) * a["bytes"], fresh_read=a["bytes"])
            r["needs"].append((a["name"], "window", w, w, w - 1))
        elif n.kind != "input":
            raise ValueError(f"unknown node kind {n.kind!r}")
        r["bytes"] = r["F"] * r["C"]
        r["out_elems"] = 0 if n.kind == "input" else r["bytes"]
        # a run is skipped when its taps and the taps of the run before lie in one run of identical frames of its
        # input: reach + stride frames (the run before read `st` frames earlier); q0 + 1 is the first such run
        r["skip_run"] = None if n.kind == "input" else (r["window"] or r["ke"]) + r["st"]
        r["skip_hop"] = None if n.kind == "input" else (r["q0"] + 1) * r["period"] + r["lag"] - start
        rows.append(r)
        by[n.name] = r
    rings = []
    for r in rows:
        for tensor, kind, frames, touched, read in r.pop("needs"):
            t = by[tensor]
            rings.append(dict(tensor=tensor, reader=r["name"], kind=kind, frames=frames, frame_bytes=t["bytes"],
                              bytes=frames * t["bytes"], period=t["period"], reader_period=r["period"],
                              read_frames=read, touched_frames=touched, cold_bytes=(frames - touched) * t["bytes"],
                              cold_bytes_running=(frames - (1 if kind == "window" else touched)) * t["bytes"],
                              flag_hop=(t["q0"] + frames - 1) * t["period"] + t["lag"] - start))
    for r in rows:
        mine = [g for g in rings if g["tensor"] == r["name"]]
        r["rings"] = len(mine)
        r["write_ring"], r["write_scratch"] = (len(mine) * r["bytes"], 0) if mine else (0, r["bytes"])
        # on a constant input the frame need not be written once its rings hold identical frames only
        stop = 1 if r["kind"] == "input" else r["skip_hop"]
        r["write_stop_hop"] = max([stop] + [g["flag_hop"] + 1 for g in mine])
        for k in STATE_KINDS:
            r[k + "_bytes"] = sum(g["bytes"] for g in rings if g["reader"] == r["name"] and g["kind"] == k)
    return dict(nodes=rows, rings=rings, totals=_totals(rows, rings, window))


def _totals(rows, rings, window):
    def hop(key):
        return sum(r[key] / r["period"] for r in rows)

    by = {r["name"]: r for r in rows}
    held = {k: sum(g["bytes"] for g in rings if g["kind"] == k) for k in STATE_KINDS}
    prod = {k: 0 for k in STATE_KINDS}
    for name in {g["tensor"] for g in rings}:
        deepest = max((g for g in rings if g["tensor"] == name), key=lambda g: g["frames"])
        prod[deepest["kind"]] += deepest["bytes"]
    state = sum(held.values())
    moved = sum(g["bytes"] / g["period"] for g in rings)
    periods = sorted({r["period"] for r in rows if r["kind"] != "input"})
    cycle = math.lcm(*periods)
    phase = [sum(r["mac"] for r in rows if r["mac"] and (h - r["lag"]) % r["period"] == 0) for h in range(cycle)]
    mac = hop("mac")
    buckets = {b: 0.0 for b in K_BUCKETS}
    for r in rows:
        if r["mac"] and mac:
            k = r["K"]
            buckets[K_BUCKETS[0 if k < 8 else 1 if k < 32 else 2 if k == 32 else 3]] += r["mac"] / r["period"] / mac
    last = rows[-1]
    t = dict(
        window_frames=window, lag=last["lag"], decision_hops=last["period"], periods=periods, rates=len(periods),
        mac=mac, mac_busiest=max(phase), mac_mean=sum(phase) / cycle,
        busiest_over_mean=max(phase) * cycle / sum(phase) if sum(phase) else None,
        out_elems=hop("out_elems"), add_elems=hop("add_elems"), add_broadcast=hop("broadcast"),
        weight_bytes=sum(r["weights"] for r in rows), weights_read=hop("weights"),
        weights_read_per_position=sum(r["weights"] * r["F"] / r["period"] for r in rows),
        param_sets=hop("param_sets"), state_bytes=state, state_by_kind=held, state_by_kind_producer=prod,
        state_bytes_producer=sum(prod.values()), rings=len(rings), rings_producer=len({g["tensor"] for g in rings}),
        cold_bytes=sum(g["cold_bytes"] for g in rings),
        cold_bytes_running=sum(g["cold_bytes_running"] for g in rings),
        migrate_bytes=sum(g["frame_bytes"] / g["period"] for g in rings if g["cold_bytes"]),
        migrate_bytes_running=sum(g["frame_bytes"] / g["period"] for g in rings if g["cold_bytes_running"]),
        add_chain_elems=add_chain_elements(rows),
        touched_bytes=sum(g["touched_frames"] * g["frame_bytes"] for g in rings),
        bcast_reads=hop("bcast_reads"), bcast_values=hop("bcast_values"),
        g2=dict(state_read=hop("old_read"), state_write=hop("write_ring"), fresh_read=hop("fresh_read"),
                scratch_write=hop("write_scratch")),
        k_share=buckets,
    )
    t["g2"]["read"] = t["g2"]["state_read"] + t["g2"]["fresh_read"]
    t["g2"]["written"] = t["g2"]["state_write"] + t["g2"]["scratch_write"]
    t["g1"] = dict(t["g2"], state_read=t["g2"]["state_read"] + moved, state_write=moved, moved=moved)
    t["g1"]["read"] = t["g1"]["state_read"] + t["g1"]["fresh_read"]
    t["g1"]["written"] = t["g1"]["state_write"] + t["g1"]["scratch_write"]
    # two shares of the held bytes: those accessed at least once in a hop in which every ring runs (the rest is
    # cold), and the bytes read plus written per mean hop (a byte read and written counts twice; it can exceed 1)
    t["touched_share"] = t["touched_bytes"] / state if state else None
    # the same with a running sum on the window of the mean: only its oldest frame is read (and overwritten)
    t["touched_share_running"] = 1 - t["cold_bytes_running"] / state if state else None
    t["traffic_over_held"] = (t["g2"]["state_read"] + t["g2"]["state_write"]) / state if state else None
    t["filled_share"] = filled_share([(r["K"], r["mac"] / r["period"]) for r in rows if r["mac"]])
    # G0: the whole window per decision
    live_until = {r["name"]: r["index"] for r in rows}
    for r in rows:
        for i in r["inputs"].split("+") if r["inputs"] else []:
            live_until[i] = max(live_until[i], r["index"])
    size = {r["name"]: r["bytes"] * r["T"] for r in rows}
    peak = max(sum(size[n] for n, e in live_until.items() if by[n]["index"] <= r["index"] <= e) for r in rows)
    t["g0"] = dict(
        mac=sum(r["mac"] * r["T"] for r in rows), out_elems=sum(r["out_elems"] * r["T"] for r in rows),
        read=sum(by[i]["bytes"] * by[i]["T"] for r in rows for i in (r["inputs"].split("+") if r["inputs"] else [])),
        written=sum(size.values()), held=size[rows[0]["name"]] + peak, peak_live=peak,
        param_sets=sum(r["param_sets"] for r in rows), weights_read=t["weight_bytes"])
    return t


def add_chain_elements(rows):
    """Elements per hop of the sums that are only the first half of an add of three tensors: the output of an add
    that is held in no ring and read by one node, another add.  G2 writes and reads them; an add of three tensors
    in one step reads each of the three once and never stores the intermediate."""
    readers = {}
    for r in rows:
        for i in r["inputs"].split("+") if r["inputs"] else []:
            readers.setdefault(i, []).append(r)
    return sum(r["bytes"] / r["period"] for r in rows if r["kind"] == "add" and r["rings"] == 0
               and [x["kind"] for x in readers.get(r["name"], [])] == ["add"])


def filled_share(pairs, lanes=32):
    """MAC-weighted K / (L x ceil(K / L)) of (K, MAC) pairs: the share of a column of L inputs a reduction fills."""
    total = sum(m for _, m in pairs)
    return sum(m * k / (lanes * math.ceil(k / lanes)) for k, m in pairs) / total if total else None


def recurrent_totals(layers, state_bytes, window_steps, once=0):
    """Totals of a recurrent network given as per-step dense layers (in elements, out elements).  It has no
    line / delay / window: its state is `state_bytes`; every state byte is read and written once per step in G1 and
    in G2 alike.  In G0 the last `once` layers (the classifier) run once per decision, the others once per step of
    the window.  The entries that do not apply are None."""
    mac = sum(i * o for i, o in layers)
    outs = sum(o for _, o in layers)
    tail = layers[len(layers) - once:]
    mac_w = mac * window_steps - sum(i * o for i, o in tail) * (window_steps - 1)
    outs_w = outs * window_steps - sum(o for _, o in tail) * (window_steps - 1)
    buckets = {b: 0.0 for b in K_BUCKETS}
    for i, o in layers:
        buckets[K_BUCKETS[0 if i < 8 else 1 if i < 32 else 2 if i == 32 else 3]] += i * o / mac
    g = dict(state_read=state_bytes, state_write=state_bytes, fresh_read=0, scratch_write=0, read=state_bytes,
             written=state_bytes)
    return dict(
        window_frames=window_steps, lag=0, decision_hops=1, periods=[1], rates=1, mac=mac, mac_busiest=mac,
        mac_mean=mac, busiest_over_mean=1.0, out_elems=outs, add_elems=None, add_broadcast=None, weight_bytes=mac,
        weights_read=mac, weights_read_per_position=mac, param_sets=outs, state_bytes=state_bytes, state_by_kind=None,
        state_by_kind_producer=None, state_bytes_producer=state_bytes, rings=None, rings_producer=None,
        cold_bytes=None, cold_bytes_running=None, migrate_bytes=None, migrate_bytes_running=None,
        add_chain_elems=None, touched_bytes=None, bcast_reads=None, bcast_values=None, g2=g, g1=dict(g, moved=None),
        touched_share=None, touched_share_running=None, traffic_over_held=None, k_share=buckets,
        filled_share=filled_share([(i, i * o) for i, o in layers]),
        g0=dict(mac=mac_w, out_elems=outs_w, read=state_bytes * window_steps,
                written=state_bytes * window_steps, held=state_bytes, peak_live=None, param_sets=outs,
                weights_read=mac))


# ---------------------------------------------------------------- first-order price

def group_uw(c, prices, per_s):
    """uW by group of `per_s` events per second, each with the counts `c` (mac, state_read, state_write, fresh_read,
    scratch_write, out_elems, param_sets, weights_read in elements or bytes; held in bytes, retained all the time)."""
    rd, wr = 8 * prices["read_pj_bit"], 8 * prices["write_pj_bit"]
    g = dict(
        compute=c["mac"] * prices["mac_pj"] * per_s * 1e-6,
        state_traffic=(c["state_read"] * rd + c["state_write"] * wr) * per_s * 1e-6,
        scratch_traffic=(c["fresh_read"] * rd + c["scratch_write"] * wr) * per_s * 1e-6,
        state_retention=c["held"] * 8 * prices["ret_pw_bit"] * 1e-6,
        requant=c["out_elems"] * prices["requant_pj"] * per_s * 1e-6,
        parameters=c["param_sets"] * prices["param_pj"] * per_s * 1e-6,
        weights=c["weights_read"] * prices["weight_pj_byte"] * per_s * 1e-6)
    g["total"] = sum(g[k] for k in GROUPS)
    return g


def first_order(t, prices, hop_s):
    """First-order uW by group of the three reference designs from the totals `t` of a network."""
    out = {}
    for d in ("g1", "g2"):
        c = dict(t[d], mac=t["mac"], out_elems=t["out_elems"], param_sets=t["param_sets"],
                 weights_read=t["weights_read"], held=t["state_bytes"])
        out[d] = group_uw(c, prices, 1 / hop_s)
    g0 = t["g0"]
    c = dict(g0, state_read=0, state_write=0, fresh_read=g0["read"], scratch_write=g0["written"])
    out["g0"] = group_uw(c, prices, 1 / (hop_s * t["decision_hops"]))
    return out


# ---------------------------------------------------------------- the forms

def form_row(form, count, unit, g2, dedicated, cls, note, removed=0, flags=(), **extra):
    return dict(form=form, count=count, count_unit=unit, g2_uw=g2, dedicated_uw=dedicated,
                saving_uw=None if g2 is None or dedicated is None else g2 - dedicated, state_bytes_removed=removed,
                cls=cls, flags=list(flags), note=note, known_as="", known_as_mark="no source in the notes", **extra)


def chain_elements(rows, lanes=32):
    """Elements per hop of the depthwise -> (look-up) -> 1 x 1 chains whose intermediate tensors have one reader
    and are never held across hops: (elements on chains whose tile, the channels of one position, fits a column of
    `lanes` inputs; elements on chains with a larger tile; names of the depthwise nodes with a larger tile)."""
    readers = {}
    for r in rows:
        for i in r["inputs"].split("+") if r["inputs"] else []:
            readers.setdefault(i, []).append(r)
    fit = wide = 0.0
    names = []
    for r in rows:
        if r["kind"] != "dw":
            continue
        chain, cur = [], r
        while cur["rings"] == 0 and len(readers.get(cur["name"], [])) == 1:
            chain.append(cur)
            cur = readers[cur["name"]][0]
            if cur["kind"] != "lut":
                break
        if chain and cur["kind"] == "conv" and cur["K"] == chain[-1]["C"] and cur is not chain[-1]:
            elems = sum(c["bytes"] / c["period"] for c in chain)
            if r["C"] <= lanes:
                fit += elems
            else:
                wide += elems
                names.append(r["name"])
    return fit, wide, names


def foldable_add_elements(rows):
    """Elements per hop of the adds one of whose inputs is a convolution of the same shape that is the last to
    arrive: only there can the other input be the start value of the accumulator."""
    by = {r["name"]: r for r in rows}
    total = 0.0
    for r in rows:
        if r["kind"] == "add":
            ins = [by[i] for i in r["inputs"].split("+")]
            if any(i["kind"] in WEIGHTED and i["F"] == r["F"] and i["lag"] == r["lag"] for i in ins):
                total += r["add_elems"] / r["period"]
    return total


def address_bits(words):
    """Bits clocked per weight word read by the ways to address a store of `words` words in a fixed order: a
    loaded address register and a binary counter clock log2(words) flip-flops (a counter that clocks only the
    flip-flops that toggle: 2 - 2^(1 - n) on average), a one-hot ring one flip-flop per word unless gated (then
    the one that clears and the one that sets)."""
    n = max(1, math.ceil(math.log2(max(words, 1))))
    return dict(general=n, counter=n, counter_gated=2 - 2 ** (1 - n), one_hot=words, one_hot_gated=2)


def form_rows(an, prices, hop_s, lanes=32, word_bytes=32):
    """One row per form F1 .. F10 for a convolutional network analysed by `analyse`: the count that defines the
    form, what G2 spends on it, what the dedicated structure spends, the saving and its class.  The causal steps
    and the add order of F3 compare two analyses and are made by the caller (`variant_saving`)."""
    t, rows, rings = an["totals"], an["nodes"], an["rings"]
    per_s = 1 / hop_s
    rd, wr = 8 * prices["read_pj_bit"], 8 * prices["write_pj_bit"]
    fo = first_order(t, prices, hop_s)
    out = [form_row("F1", t["g1"]["moved"], "bytes moved per hop in G1", fo["g1"]["state_traffic"],
                fo["g2"]["state_traffic"], "bit-exact",
                "the comparator, not a claim: here the row is G1 against G2, every other row is against G2",
                comparator=True)]
    cold, state = t["cold_bytes"], t["state_bytes"]
    hd, ull = prices["hd_ret_pw_bit"], prices["ull_ret_pw_bit"]
    against = "the same state in the HD cell" + ("" if prices["ret_pw_bit"] == hd else
                                                  " (G2 at this price set already holds it in the low-leakage cell)")
    out.append(form_row("F2", cold, "bytes held and not touched in a hop", None, None, "count",
                    "a count, not a structure: in a ring with a moving pointer no byte is cold for good, every "
                    "frame is written once and read at its taps.  What follows from it: the store is "
                    "retention-dominated, so its cell is chosen by leakage (F2a); moving frames between two stores "
                    "loses (F2b)", touched_share=t["touched_share"], cold_bytes_running=t["cold_bytes_running"],
                    touched_share_running=t["touched_share_running"]))
    out.append(form_row("F2a", state, "bytes of state held in the low-leakage cell", state * 8 * hd * 1e-6,
                    state * 8 * ull * 1e-6, "bit-exact",
                    "a choice of memory cell, not a data-flow form: every bit of the state at the retention of the "
                    "low-leakage cell, accessed at the same price.  It does not depend on dilation",
                    flags=[NOT_A_FORM, IN_BUILT], against=against))
    rows2b = {}
    for tag, cold_b, move in (("", cold, t["migrate_bytes"]), ("_running", t["cold_bytes_running"],
                                                               t["migrate_bytes_running"])):
        gain, cost = cold_b * 8 * (hd - ull) * 1e-6, move * (rd + wr) * per_s * 1e-6
        rows2b.update({"cold_bytes" + tag: cold_b, "moved_bytes_per_hop" + tag: move, "retention_uw" + tag: gain,
                       "extra_traffic_uw" + tag: cost, "against_all_hd_uw" + tag: gain - cost,
                       "against_f2a_uw" + tag: gain - cost - state * 8 * (hd - ull) * 1e-6})
    out.append(form_row("F2b", t["migrate_bytes"], "bytes per hop moved from a hot to a cold store",
                    state * 8 * ull * 1e-6, state * 8 * hd * 1e-6 - rows2b["retention_uw"]
                    + rows2b["extra_traffic_uw"], "bit-exact",
                    "a hot store in the HD cell and a cold one in the low-leakage cell: every frame of a ring that "
                    "has cold frames is read and written once more.  The saving is against F2a, the built design "
                    "(every bit of the state in the low-leakage cell): it loses under every price, less retention "
                    "saved and traffic added.  `against_all_hd_uw` is a second number, against a store all in the "
                    "HD cell, which the built design has left; `_running`: with the running sum of F7 in place",
                    flags=[NOT_A_FORM], against="F2a: every bit of the state in the low-leakage cell (the built "
                    "design)", **rows2b))
    delay = t["state_by_kind"]["delay"]
    dup = t["state_bytes"] - t["state_bytes_producer"]
    dup_w = sum((r["rings"] - 1) * r["bytes"] / r["period"] for r in rows if r["rings"] > 1)
    out.append(form_row("F3b", dup, "bytes held twice (per consumer minus per producer)",
                    dup * 8 * prices["ret_pw_bit"] * 1e-6 + dup_w * wr * per_s * 1e-6, 0.0, "bit-exact",
                    "one ring per producer", removed=dup, delay_bytes=delay,
                    delay_share=delay / t["state_bytes"] if t["state_bytes"] else None, lag=t["lag"]))
    out.append(form_row("F4", t["rates"], "distinct rates", 0.0, 0.0, "bit-exact",
                    "a phase counter per rate, one variant of the frame program per phase; no saving is claimed: "
                    "the busiest hop sizes the cycle budget", busiest_over_mean=t["busiest_over_mean"]))
    fit, wide, names = chain_elements(rows, lanes)
    out.append(form_row("F5", fit + wide, "depthwise-chain elements per hop never held across hops",
                    (fit + wide) * (rd + wr) * per_s * 1e-6, wide * (rd + wr) * per_s * 1e-6, "bit-exact",
                    "outputs taken from the input register of the 1 x 1 step: one write and one read saved per "
                    "element whose tile fits the column; a larger tile needs a tile buffer or wide partial sums "
                    "(no saving counted)", fit_elems=fit, wide_elems=wide, wide_nodes=len(names),
                    scratch_elems=t["g2"]["scratch_write"]))
    adds, fold = t["add_elems"], foldable_add_elements(rows)
    out.append(form_row("F6", adds, "elements added per hop", adds * (2 * rd + wr) * per_s * 1e-6,
                    (adds * (2 * rd + wr) - fold * (rd + wr)) * per_s * 1e-6, "accuracy re-check",
                    "as its own step two reads and a write per element; folded into the start value of the "
                    "accumulator of the convolution before it, the output of that convolution is neither written "
                    "nor read again: one read and one write saved per element (the start value is still read).  "
                    "Exact only when the reference adds before it rounds; only the adds whose last input is a "
                    "convolution of the same shape can be folded", broadcast=t["add_broadcast"], foldable=fold))
    chain = t["add_chain_elems"]
    out.append(form_row("F6c", chain, "elements per hop of the first half of an add of three tensors",
                        chain * (rd + wr) * per_s * 1e-6, 0.0, "bit-exact",
                        "the add of three tensors in one step: each of the three is read once and the sum of the "
                        "first two is never stored (G2 writes it and reads it again).  The same values in the same "
                        "order when the step rounds as the two adds do", flags=[IN_BUILT]))
    out.append(form_row("F6b", t["bcast_reads"], "reads per hop of an operand that is broadcast along frequency",
                        t["bcast_reads"] * rd * per_s * 1e-6, t["bcast_values"] * rd * per_s * 1e-6, "bit-exact",
                        "the operand has one value per channel and frame and is used once per row of frequency: "
                        "read once per element in G2, once per channel when the value is held in the input "
                        "register of the lane while the rows pass (the same values in the same order)",
                        reads_once_per_channel=t["bcast_values"], flags=[IN_BUILT]))
    g2 = ded = 0.0
    win = [g for g in rings if g["kind"] == "window"]
    count = {}
    for g in win:
        c_out = next(r for r in rows if r["name"] == g["reader"])["C"]
        runs = per_s / g["period"]
        g2 += (g["frames"] - 1) * g["frame_bytes"] * rd * runs * 1e-6
        ded += (g["frame_bytes"] * rd + c_out * ACC_BYTES * (rd + wr)) * runs * 1e-6 \
            + c_out * ACC_BYTES * 8 * prices["ret_pw_bit"] * 1e-6
        count = dict(window=g["frames"], elems=g["frame_bytes"], sum_bytes=c_out * ACC_BYTES,
                     additions_g2=g["frames"] * g["frame_bytes"], additions_running=2 * g["frame_bytes"])
    out.append(form_row("F7", count.get("window", 0), "frames in the window of the mean", g2, ded, "bit-exact",
                    "running sum: the newest frame is added and the oldest subtracted; priced are the frames read "
                    "and the sums (4 bytes each, read, written and retained); the additions are counted, not "
                    "priced.  Exact for a plain mean with one rounding after the sum.  The ring keeps W frames "
                    "where the reads of G2 need W - 1: the running sum subtracts the oldest", removed=0,
                    flags=[IN_BUILT], **count))
    words = sum(math.ceil(r["weights"] / word_bytes) for r in rows if r["weights"])
    wph = sum(math.ceil(r["weights"] / word_bytes) / r["period"] for r in rows if r["weights"])
    bits = address_bits(words)
    reg = prices["reg_pj_bit"] * per_s * 1e-6
    out.append(form_row("F8", t["weights_read"], "weight bytes read per hop, each kernel held while its positions are "
                    "served", wph * bits["general"] * reg, wph * bits["counter"] * reg, "bit-exact",
                    "an address counter instead of a general address, both priced by the bits clocked: each clocks "
                    "log2(words) flip-flops per word, so no saving follows from this price (where the general "
                    "address comes from is not priced).  A one-hot ring clocks one flip-flop per word and loses "
                    "unless gated",
                    weights_read_per_position=t["weights_read_per_position"], words=words, words_per_hop=wph,
                    address_bits=bits["counter"], counter_gated_uw=wph * bits["counter_gated"] * reg,
                    one_hot_uw=wph * bits["one_hot"] * reg,
                    one_hot_gated_uw=wph * bits["one_hot_gated"] * reg))
    kinds = ring_traffic(an, prices, hop_s)
    out.append(form_row("F8b", t["state_bytes"], "bytes of the rings that would live in a store with its own "
                        "pointers", sum(k["traffic_uw"] for k in kinds.values()), None, "bit-exact",
                        "every ring is read and written at fixed offsets from a pointer that moves by one frame: no "
                        "general address, the oldest frame read and the newest written in one access.  The bill "
                        "prices an access per bit on the bit lines, so its saving there is zero (F8); with a share "
                        "alpha of the access energy not on the bit lines (assumed, no value preferred) the saving "
                        "is at most alpha x the traffic of the rings: an upper bound, a ring store still drives a "
                        "word line, a pointer and its timing", saving_at_most_per_alpha_uw=sum(
                            k["traffic_uw"] for k in kinds.values()), by_kind=kinds, bound="upper"))
    out.append(form_row("F9", t["param_sets"], "parameter sets per hop", 0.0, 0.0, "bit-exact",
                    "parameters held while one channel is served; no saving is claimed beyond the count",
                    out_elems=t["out_elems"]))
    out.append(form_row("F10", t["filled_share"], "filled share of a column of 32 inputs, weighted by MAC", 0.0, 0.0,
                    "bit-exact", "several short reductions side by side in one beat; only the filled share is "
                    "counted here", k_share=t["k_share"]))
    return out


def ring_traffic(an, prices, hop_s):
    """Per kind of ring in G2: bytes held, uW of the frames read at the taps and of the one frame written per run
    of the producer.  The kinds add up to the state traffic of G2."""
    rd, wr = 8 * prices["read_pj_bit"], 8 * prices["write_pj_bit"]
    out = {}
    for kind in STATE_KINDS:
        mine = [g for g in an["rings"] if g["kind"] == kind]
        read = sum(g["read_frames"] * g["frame_bytes"] / g["reader_period"] for g in mine) * rd / hop_s * 1e-6
        write = sum(g["frame_bytes"] / g["period"] for g in mine) * wr / hop_s * 1e-6
        out[kind] = dict(bytes=sum(g["bytes"] for g in mine), read_uw=read, write_uw=write, traffic_uw=read + write)
    return out


def variant_saving(base, other, prices, hop_s):
    """What the variant `other` of a network saves against `base` (two results of `analyse`): G2 totals, the
    saving by group (`by_group`, uW), state bytes and decision lag."""
    fa, fb = (first_order(x["totals"], prices, hop_s)["g2"] for x in (base, other))
    a, b = fa["total"], fb["total"]
    return dict(g2_uw=a, dedicated_uw=b, saving_uw=a - b, by_group={g: fa[g] - fb[g] for g in GROUPS},
                state_bytes_removed=base["totals"]["state_bytes"] - other["totals"]["state_bytes"],
                lag=other["totals"]["lag"], lag_removed=base["totals"]["lag"] - other["totals"]["lag"])


# ---------------------------------------------------------------- 3a: a quiet input as an exact fixed point

def settle(an, smoothing=1):
    """Hops of constant input after which nothing has to be computed.  Frame 0 is the first of the identical input
    frames.  A node repeats its last output from the run whose taps, and the taps of the run before, all lie in the
    run of identical frames: output index q0 + 1 with q0 the first index computed from identical frames only
    (`skip_hop` of a node).  The decision is smoothed over `smoothing` decisions.  Returns dict(hops, first,
    last_ring_flag, order): `hops` = index of the first hop in which no node runs, `order` = (hop, nodes that
    stop in it)."""
    rows = [r for r in an["nodes"] if r["kind"] != "input"]
    last = rows[-1]
    hops = max(max(r["skip_hop"] for r in rows), last["skip_hop"] + (smoothing - 1) * last["period"])
    order = {}
    for r in rows:
        order.setdefault(r["skip_hop"], []).append(r["name"])
    return dict(hops=hops, first=min(order), last_ring_flag=max((g["flag_hop"] for g in an["rings"]), default=0),
                order=sorted(order.items()))


STRUCTURES = ("compare", "count", "count_flagged", "count_gap")


RING_FORMS = ("none", "mask", "gap")


def ring_form(frames, count, period=1):
    """The form of one ring that does not store repeated frames (the reference model is `kwsnpu.gapring`), when its
    producer repeats from `count` unchanged input hops on and appends a frame every `period` hops.
    `none`: a ring of one frame needs no metadata, a repeat is simply no write.
    `mask`: a write pointer and frames - 1 boundary bits; any pattern of runs, never a copy; taken when the ring
    has at most 4 frames or when a gap ring could have to copy (`gapring.fallback_bound` above 0).
    `gap`: a write pointer and the registers k and f; taken otherwise, so a ring in this form never copies."""
    if frames == 1:
        return "none"
    return "mask" if frames <= 4 or gapring.fallback_bound(frames, count, period) > 0 else "gap"


def gap_rings(an):
    """Per ring the form it takes and its metadata: dict(tensor, kind, frames, frame_bytes, period, count, form,
    pointer_bits, form_bits, register_bits, all_gap_bits, gap_fallback_frames).  `count` = the hops of unchanged
    input after which the producer repeats (its `skip_hop`; 1 for the input).  `register_bits` = pointer + form
    bits of the form taken (`gapring.register_bits`), `all_gap_bits` = the same ring in the gap form,
    `gap_fallback_frames` = the most frames it would copy per run of repeats in the gap form (the reason a ring
    longer than 4 frames takes the mask form)."""
    first = {r["name"]: 1 if r["kind"] == "input" else r["skip_hop"] for r in an["nodes"]}
    rows = []
    for g in an["rings"]:
        count = first[g["tensor"]]
        form = ring_form(g["frames"], count, g["period"])
        bits = gapring.register_bits(g["frames"], "gap" if form == "none" else form)
        rows.append(dict(tensor=g["tensor"], kind=g["kind"], frames=g["frames"], frame_bytes=g["frame_bytes"],
                         period=g["period"], count=count, form=form, pointer_bits=bits["pointer"],
                         form_bits=bits["form"], register_bits=bits["total"],
                         all_gap_bits=gapring.register_bits(g["frames"], "gap")["total"],
                         gap_fallback_frames=gapring.fallback_bound(g["frames"], count, g["period"])))
    return rows


def quiet_levels(an, prices, hop_s, structure="compare", smoothing=1):
    """Power of the quiet structure (uW), for one of four structures.
    `compare`: every written frame is compared with the one before (one frame read per ring and run) and every
    ring has a run counter.
    `count`: only the input frame is compared with the frame before (one read of the input frame per hop), and one
    counter n holds the number of consecutive equal input frames; it saturates at the largest threshold (the
    settle count with `smoothing`), so it has the bits of that number, is clocked once per hop at `reg_pj_bit` per
    bit and leaks as an always-on flip-flop (`flop_pw_bit` per bit).  A node stops when n has reached its
    structural count, a ring's write when n has reached the ring's.
    `count_flagged`: as `count`, and every slot of every ring has a flag "same as the slot before": the flags are
    kept as retention bits and one flag is written with every frame of a ring.  The redirect of a read to the
    representative of a block of flagged slots is address logic and is not priced.
    `count_gap`: as `count`, and every ring is a ring that does not store repeated frames, in the form `ring_form`
    gives it: a write pointer of its own and either the registers k and f (`gap`) or frames - 1 boundary bits
    (`mask`); a ring of one frame has no metadata.  The bits (`gap_rings`) are priced as always-on flip-flops that
    move at most once per append (`register_alternative_uw`: the same bits in the retention store instead,
    `register_alternative_parts` its retention and its writes).  No flags, no copy; the address arithmetic of a
    read is not priced.  A slot no reader reaches holds nothing live: at level ii one frame per ring stays where
    it is, the other slots keep `gated_residual` of their retention, and nothing is rewritten at the resume
    (`restart_pj` 0).
    `active` = G2 + overhead; `settled` at three levels: i compute and traffic off, rings retained; ii one frame
    per ring in an always-on store and the bank switched off (it keeps `gated_residual` of its retention); iii as
    ii, the front end is not priced here.  In the settled state the input frame is still compared; a saturated
    counter is not clocked and still leaks.  `restart_pj` = rewriting every ring that was switched off."""
    if structure not in STRUCTURES:
        raise ValueError(f"unknown structure {structure!r}")
    t, rings = an["totals"], an["rings"]
    per_s = 1 / hop_s
    rd = 8 * prices["read_pj_bit"]
    g2 = first_order(t, prices, hop_s)["g2"]["total"]
    inp = an["nodes"][0]["bytes"]
    watch = inp * rd * per_s * 1e-6
    top = flags = registers = alternative = kept = None
    if structure == "compare":
        width = [math.ceil(math.log2(g["frames"])) + 1 if g["frames"] > 1 else 1 for g in rings]
        parts = dict(compare_read=sum(g["frame_bytes"] * rd / g["period"] for g in rings) * per_s * 1e-6,
                     run_counters=sum(w / g["period"] for w, g in zip(width, rings)) * prices["reg_pj_bit"] * per_s
                     * 1e-6)
        bits, stay = sum(width), watch
    else:
        top = max([settle(an, smoothing)["hops"]] + [r["write_stop_hop"] for r in an["nodes"]])
        bits = top.bit_length()
        leak = bits * prices["flop_pw_bit"] * 1e-6
        parts = dict(input_read=watch, counter_clock=bits * prices["reg_pj_bit"] * per_s * 1e-6, counter_leak=leak)
        stay = watch + leak
        if structure == "count_flagged":
            flags = sum(g["frames"] for g in rings)
            parts.update(flag_retention=flags * prices["ret_pw_bit"] * 1e-6,
                         flag_write=sum(1 / g["period"] for g in rings) * prices["write_pj_bit"] * per_s * 1e-6)
            stay += parts["flag_retention"]
        if structure == "count_gap":
            each = [g["register_bits"] for g in gap_rings(an)]
            registers = sum(each)
            moved = sum(b / g["period"] for b, g in zip(each, rings)) * per_s * 1e-6
            parts.update(register_leak=registers * prices["flop_pw_bit"] * 1e-6,
                         register_clock=moved * prices["reg_pj_bit"])
            kept = dict(retention=registers * prices["ret_pw_bit"] * 1e-6, write=moved * prices["write_pj_bit"])
            alternative = sum(kept.values())
            stay += parts["register_leak"]
    overhead = sum(parts.values())
    ret = t["state_bytes"] * 8 * prices["ret_pw_bit"] * 1e-6
    one = sum(g["frame_bytes"] for g in rings) * 8 * prices["ret_pw_bit"] * 1e-6
    off = one + prices["gated_residual"] * (ret - one if structure == "count_gap" else ret) + stay
    again = 0.0 if structure == "count_gap" else t["state_bytes"] * 8 * prices["write_pj_bit"]
    return dict(structure=structure, g2_uw=g2, active_uw=g2 + overhead, overhead_uw=overhead, overhead_parts=parts,
                counter_bits=bits, largest_threshold=top, flag_bits=flags, register_bits=registers,
                register_alternative_uw=alternative, register_alternative_parts=kept,
                compared_bytes=sum(g["frame_bytes"] / g["period"] for g in rings) if structure == "compare" else inp,
                settled_uw=dict(i=ret + stay, ii=off, iii=off), restart_pj=dict(i=0.0, ii=again, iii=again))


def quiet_profile(an, prices, hop_s, smoothing=1, structure="compare"):
    """How the network stops on a constant input, as steps over n = the index of the hop since the first of the
    identical frames (n is also the number of successful comparisons of the input frame with the frame before).
    A node stops spending its compute, requantisation, parameters, weights and reads at its `skip_hop`.  Its ring
    still has to receive a frame until `write_stop_hop` (the ring's own count: from then on it holds identical
    frames only); what that costs depends on the structure:
    `compare`: the write; the frame written is the one the comparison has read anyway.
    `count`: the write and one read of the frame before, which is copied forward (`copy`: the bytes per hop of that
    read at their largest, and the uW).  A tensor held in scratch only needs neither.
    `count_flagged`: nothing, a flag is set instead (its cost is in `quiet_levels`); the ring's write stops at the
    node's `skip_hop` (the input's at n = 1).  When a run of repeats ends, the frame is copied once into the
    newest flagged slot: `run_copy` = [dict(n, bytes)], a run longer than n copies that many bytes more, each
    read once and written once (`run_copy_bytes`).
    `count_gap`: nothing, the metadata of the ring moves instead; the ring's write stops at the node's `skip_hop`
    (the input's at n = 1) and nothing is copied when a run ends.  No ring copies a repeated frame: a ring that
    could have to in the gap form takes the mask form (`ring_form`), so `run_copy` is empty.
    What stops at a node's `skip_hop` is its arithmetic and its reads; a consumer that still computes still reads
    its inputs, also those whose producer has stopped.
    A running sum stops at its own count, when its window ring holds identical frames, not when its producer stops:
    its `skip_hop` is the producer's plus the length of the window.  Until then every update reads the frame that
    leaves the window and the newest one (`old_read` and `fresh_read` of the node), in every structure.
    `share_i`: the share of the uW of G2 no longer spent with the rings retained (level i); `share_ii`: the same
    and, from the settle count on, the bank switched off (one frame per ring and `gated_residual` of the retention
    stay).  For `count_gap` `share_ii` is the bound per slot: after j repeated appends of a ring min(j, frames - 1)
    of its slots are dead and keep `gated_residual` of their retention; `share_ii_bank` is the same structure with
    the retention falling only at the settle count, a bank being switched off whole (for the other structures
    `share_ii_bank` = `share_ii`).  The overhead of the structure is not in these shares (`quiet_levels`).  Returns
    dict(settle, g2_uw, nodes, steps=[dict(n, share_i, share_ii, share_ii_bank, nodes)], copy, run_copy), a step
    holding from its n to the next."""
    if structure not in STRUCTURES:
        raise ValueError(f"unknown structure {structure!r}")
    rd, wr = 8 * prices["read_pj_bit"], 8 * prices["write_pj_bit"]
    g2 = first_order(an["totals"], prices, hop_s)["g2"]["total"]
    hops = settle(an, smoothing)["hops"]
    events, stops, copies, first = {}, {}, [], {}

    def add(n, uw):
        events[n] = events.get(n, 0.0) + uw

    for r in an["nodes"]:
        work = (r["mac"] * prices["mac_pj"] + r["out_elems"] * prices["requant_pj"] + r["param_sets"]
                * prices["param_pj"] + r["weights"] * prices["weight_pj_byte"] + (r["old_read"] + r["fresh_read"])
                * rd) / r["period"] / hop_s * 1e-6
        write = (r["write_ring"] + r["write_scratch"]) * wr / r["period"] / hop_s * 1e-6
        first[r["name"]] = 1 if r["kind"] == "input" else r["skip_hop"]
        if r["kind"] != "input":
            add(r["skip_hop"], work)
            stops[r["skip_hop"]] = stops.get(r["skip_hop"], 0) + 1
        if structure in ("count_flagged", "count_gap"):
            add(first[r["name"]], write)
            continue
        add(r["write_stop_hop"], write)
        if structure == "count" and r["rings"] and r["kind"] != "input" and r["write_stop_hop"] > r["skip_hop"]:
            copies.append((r["skip_hop"], r["write_stop_hop"], r["bytes"] / r["period"]))
            add(r["skip_hop"], -r["bytes"] * rd / r["period"] / hop_s * 1e-6)
            add(r["write_stop_hop"], r["bytes"] * rd / r["period"] / hop_s * 1e-6)
    ret = an["totals"]["state_bytes"] * 8 * prices["ret_pw_bit"] * 1e-6
    one = sum(g["frame_bytes"] for g in an["rings"]) * 8 * prices["ret_pw_bit"] * 1e-6
    off = ret - one - prices["gated_residual"] * ret
    dead = {}
    if structure == "count_gap":
        off = (ret - one) * (1 - prices["gated_residual"])
        for g in an["rings"]:
            slot = g["frame_bytes"] * 8 * prices["ret_pw_bit"] * 1e-6 * (1 - prices["gated_residual"])
            for j in range(g["frames"] - 1):
                at = first[g["tensor"]] + j * g["period"]
                dead[at] = dead.get(at, 0.0) + slot
    steps, spent, nodes, slots = [], 0.0, 0, 0.0
    for n in sorted(set(events) | set(dead) | {0, hops}):
        spent += events.get(n, 0.0)
        slots += dead.get(n, 0.0)
        nodes += stops.get(n, 0)
        bank = (spent + (off if n >= hops else 0.0)) / g2
        steps.append(dict(n=n, share_i=spent / g2, share_ii=(spent + slots) / g2 if structure == "count_gap" else bank,
                          share_ii_bank=bank, nodes=nodes))
    out = dict(structure=structure, settle=hops, g2_uw=g2, nodes=nodes, steps=steps, copy=None, run_copy=None)
    if structure == "count":
        level = {n: sum(b for s, e, b in copies if s <= n < e) for n in sorted({s for s, _, _ in copies})}
        at = max(level, key=level.get) if level else 0
        most = level.get(at, 0.0)
        out["copy"] = dict(nodes=len(copies), bytes_per_hop_max=most, at_hop=at, uw_max=most * rd / hop_s * 1e-6,
                           first_hop=min((s for s, _, _ in copies), default=None),
                           last_hop=max((e for _, e, _ in copies), default=None))
    if structure == "count_flagged":
        per = {}
        for g in an["rings"]:
            per[first[g["tensor"]]] = per.get(first[g["tensor"]], 0) + g["frame_bytes"]
        out["run_copy"] = [dict(n=n, bytes=b) for n, b in sorted(per.items())]
    if structure == "count_gap":
        out["run_copy"] = []
    return out


def stopped_share(steps, position, key="share_i"):
    """The stopped share at `position` of a run of identical frames (0 = the first of them)."""
    value = 0.0
    for s in steps:
        if s["n"] > position:
            break
        value = s[key]
    return value


def _histogram(runs):
    return runs if isinstance(runs, dict) else {n: list(runs).count(n) for n in set(runs)}


def step_frames(runs, steps):
    """The frames of the runs that fall into each step of a profile: [frames], one per step (a step holds from its
    n to the next; the last one to the end of a run).  The steps' n do not depend on the prices, so one such list
    serves every price list."""
    out = [0] * len(steps)
    for length, count in _histogram(runs).items():
        length = int(length)
        for k, s in enumerate(steps):
            end = steps[k + 1]["n"] if k + 1 < len(steps) else length
            out[k] += count * max(0, min(length, end) - s["n"])
    return out


def mean_stopped_share(runs, steps, total_hops, key="share_i"):
    """Run lengths of identical input frames in, mean stopped share over `total_hops` hops out: the sum over the
    runs, and over the hops of a run, of the stopped share at that position, divided by all hops.  `runs` is a
    list of run lengths or a dict length -> number of runs."""
    return sum(f * s[key] for f, s in zip(step_frames(runs, steps), steps)) / total_hops


def run_copy_bytes(runs, run_copy):
    """Bytes copied once per run by a ring with repeat flags (the frame of every ring at the end of the run): a
    run longer than an entry's n copies its bytes once (read once, written once).  The rings of `count_gap` copy
    nothing (an empty list)."""
    return sum(count * sum(c["bytes"] for c in run_copy if c["n"] < int(length))
               for length, count in _histogram(runs).items())


def block_peaks(samples, hop):
    """The largest |sample| of each block of `hop` samples (a last, shorter block is dropped)."""
    return [max(abs(int(v)) for v in samples[i:i + hop]) for i in range(0, len(samples) - hop + 1, hop)]


def gate_run_lengths(peaks, a, blocks_per_frame, hang=0):
    """A gate on the samples, from the peak of every hop-long block: frame h covers the blocks h .. h +
    blocks_per_frame - 1 and lies within the gate when all its samples lie within +-a (a included).  A gated frame
    is replaced by one constant frame, so consecutive gated frames are equal frames.  Frames overlap: one sample
    above a breaks blocks_per_frame consecutive frames.  With a hangover of `hang` frames a frame is gated only
    when it and the `hang` frames before it lie within the gate: every run of frames within the gate loses its
    first `hang` frames (the frames before the start of the stream count as within).
    Returns (frames, gated frames, {run length: runs})."""
    frames = len(peaks) - blocks_per_frame + 1
    hist, run, gated, within = {}, 0, 0, hang
    for h in range(frames):
        within = within + 1 if max(peaks[h:h + blocks_per_frame]) <= a else 0
        if within > hang:
            run += 1
            gated += 1
        elif run:
            hist[run] = hist.get(run, 0) + 1
            run = 0
    if run:
        hist[run] = hist.get(run, 0) + 1
    return frames, gated, hist


def gate_runs(samples, a, frame, hop, hang=0):
    """`gate_run_lengths` of a stream of samples with frames of `frame` samples every `hop` samples."""
    if frame % hop:
        raise ValueError("the frame is not a whole number of hops")
    return gate_run_lengths(block_peaks(samples, hop), a, frame // hop, hang)


def run_statistics(hist):
    """Of a run-length histogram {length: runs}: dict(runs, frames, mean, median, median_by_frame, longest);
    `median` is over the runs, `median_by_frame` the run length the middle frame lies in."""
    runs, frames = sum(hist.values()), sum(length * n for length, n in hist.items())
    if not runs:
        return dict(runs=0, frames=0, mean=None, median=None, median_by_frame=None, longest=0)

    def middle(weight):
        half, seen, before = sum(weight(length, n) for length, n in hist.items()) / 2, 0, None
        for length in sorted(hist):
            seen += weight(length, hist[length])
            if seen > half:
                return length if before is None else (before + length) / 2
            before = length if seen == half else None
        return max(hist)

    return dict(runs=runs, frames=frames, mean=frames / runs, median=middle(lambda length, n: n),
                median_by_frame=middle(lambda length, n: length * n), longest=max(hist))


def positions_from_runs(hist, total, grid):
    """Share of the `total` frames whose position in their run is at least n, for the n of `grid`; the first frame
    of a run is at position 1 (the convention of the gate in results/quiet_stats), so a run of length L has
    max(0, L - n + 1) such frames."""
    return {n: sum(count * max(0, length - n + 1) for length, count in hist.items()) / total for n in grid}


def paired_change(right_to_wrong, wrong_to_right, clips):
    """Two settings judged on the same clips: the change of the accuracy is (b - a) / n with a the clips that
    turned from right to wrong and b those that turned from wrong to right; its standard error is
    sqrt(a + b - (a - b)^2 / n) / n (the clips that did not change contribute nothing), z = (b - a) / sqrt(a + b).
    Returns dict(difference, se, z); z is None when no clip changed sides."""
    a, b, n = right_to_wrong, wrong_to_right, clips
    return dict(difference=(b - a) / n, se=math.sqrt(a + b - (a - b) ** 2 / n) / n,
                z=(b - a) / math.sqrt(a + b) if a + b else None)


def run_skips(an, length):
    """Which hops of a run of `length` identical input frames each node skips: {name: [position, ...]}.  Position
    0 is the first frame of the run; it is not a repeat (it differs from the frame before), so nothing is skipped
    there.  A node skips from its `skip_hop` on, once per period: the first run whose frames and whose previous
    run's frames all lie in the identical stretch, ke + s frames in.  Behind a stride the positions depend on the
    alignment of the run, which is the `start` given to `analyse`."""
    return {r["name"]: list(range(r["skip_hop"], length, r["period"])) for r in an["nodes"] if r["kind"] != "input"}


def position_share_bounds(steps, positions, shares, key="share_i"):
    """Bounds of the mean stopped share when the run lengths are not known and only `shares[i]`, the share of the
    frames whose position in their run (counted from 1) is at least `positions[i]`, is.  The mean is the sum over
    the steps of (rise of the step) x (share of the frames at position >= step n + 1); that share lies between
    its values at the grid positions around n + 1.  Returns (lower, upper)."""
    grid = sorted(zip(positions, shares))
    lower = upper = previous = 0.0
    for s in steps:
        rise, previous = s[key] - previous, s[key]
        at = s["n"] + 1
        low = next((v for n, v in grid if n >= at), 0.0)
        high = next((v for n, v in reversed(grid) if n <= at), 1.0)
        lower += rise * (low if rise >= 0 else high)
        upper += rise * (high if rise >= 0 else low)
    return lower, upper


def settle_range(nodes, window, smoothing=1):
    """Smallest and largest settle count over the alignments of the first identical frame to the strides in time
    (one alignment per phase of the slowest rate): (min, max, [count per alignment])."""
    cycle = analyse(nodes, window)["totals"]["periods"][-1]
    hops = [settle(analyse(nodes, window, start), smoothing)["hops"] for start in range(cycle)]
    return min(hops), max(hops), hops


def quiet_breakeven(g2_uw, active_uw, settled_uw, restart_pj, episode_s):
    """The share q of settled hops at which the quiet structure costs what G2 costs: P(q) = G2 with P of
    `quiet_power`, so q = (active - G2) / (active - settled - restart_pj / episode_s).  None when the structure
    never pays (the denominator is not positive)."""
    slope = active_uw - settled_uw - restart_pj / episode_s * 1e-6
    return (active_uw - g2_uw) / slope if slope > 0 else None


def quiet_power(active_uw, settled_uw, restart_pj, q, episode_s):
    """P(q) = (1 - q) x P_active + q x P_settled + restarts: q = share of the hops in the settled state, one
    restart per quiet episode of mean length `episode_s` seconds."""
    return (1 - q) * active_uw + q * settled_uw + restart_pj * (q / episode_s) * 1e-6


# ---------------------------------------------------------------- 3b: computing only what changed

def delta_node(mac, out_elems, in_elems, tap_elems, period, prices, hop_s, previous=False):
    """Saving of y_t = y_(t-1) + sum over changed inputs of w (x_t - x_(t-1)) for one node, in pJ per run, as
    slope and offset of p = share of input elements equal to the previous hop's: saving(p) = slope x p - offset.
    Priced: the multiplies of the changed inputs at 9 / 8 of the MAC price (a 9-bit difference), the 32-bit
    accumulator of every output element read, written and retained from run to run, and a change flag per input
    element (written once, read once per tap).  Not priced unless `previous`: the previous value of each tap frame
    (then one more frame read per tap, 8 bits per tap element; holding that frame is still not priced), so the
    saving is an upper bound either way.  Returns dict(slope, offset, breakeven, gain_at_1, overhead)."""
    m = mac * prices["mac_pj"]
    bit = ACC_BYTES * 8
    acc = out_elems * bit * (prices["read_pj_bit"] + prices["write_pj_bit"])
    ret = out_elems * bit * prices["ret_pw_bit"] * hop_s * period
    flags = tap_elems * prices["read_pj_bit"] + in_elems * prices["write_pj_bit"]
    if previous:
        flags += tap_elems * 8 * prices["read_pj_bit"]
    slope, offset = 9 / 8 * m, m / 8 + acc + ret + flags
    return dict(slope=slope, offset=offset, breakeven=offset / slope, gain_at_1=slope - offset,
                overhead=acc + ret + flags)


def delta_rows(an, prices, hop_s, previous=False):
    """`delta_node` for every node with weights of an analysed network."""
    by = {r["name"]: r for r in an["nodes"]}
    out = []
    for r in an["nodes"]:
        if r["mac"]:
            a = by[r["inputs"]]
            taps = (r["old_read"] + r["fresh_read"])
            d = delta_node(r["mac"], r["out_elems"], a["bytes"], taps, r["period"], prices, hop_s, previous)
            out.append(dict(name=r["name"], kind=r["kind"], K=r["K"], fan_out=r["mac"] / taps, period=r["period"],
                            mac=r["mac"], **d))
    return out


# ---------------------------------------------------------------- 3c: the front end on the network's arithmetic

def digit_products(a_bits, b_bits, digit=8):
    """An a x b-bit multiply as digit x digit partial products: (products, distinct shifts, products per shift)."""
    na, nb = math.ceil(a_bits / digit), math.ceil(b_bits / digit)
    per_shift = {}
    for i in range(na):
        for j in range(nb):
            per_shift[(i + j) * digit] = per_shift.get((i + j) * digit, 0) + 1
    return na * nb, len(per_shift), [per_shift[s] for s in sorted(per_shift)]


def front_end_counts(multiplies, a_bits, b_bits, columns, lanes, prices):
    """Counts for serving `multiplies` a x b-bit multiplies per hop on the columns of the network's PE.  Two
    schedules: `packed` = every lane busy (a bound: it needs a shift per lane and sums kept apart inside a column);
    `shifted` = one multiply per column at a time, one shift class per beat, the accumulator shifted by 8 bits
    between beats (5 beats for a 32 x 16 multiply)."""
    products, shifts, per_shift = digit_products(a_bits, b_bits)
    area = prices["mac_area_um2"] * products
    leak = area * prices["logic_leak_pw_um2"] * 1e-6
    return dict(products_per_multiply=products, shifts=shifts, lanes_used_max=max(per_shift),
                products_per_hop=multiplies * products,
                beats_packed=math.ceil(multiplies * products / (columns * lanes)),
                beats_shifted=math.ceil(multiplies * shifts / columns),
                multiplier_area_um2=area, leak_uw=leak, leak_gated_uw=leak * prices["gated_residual"])
