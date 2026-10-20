"""Storage / compute-in-memory forms at the always-on KWS operating point (T17).

Four forms (docs/research/plan.md H6/H7, W9) plus reference variants:

- ``nm_compiled`` (form 1): digital near-memory. A weight-stationary Rn x Cn INT8 MAC array
  sits next to a compiled HD SRAM weight bank (no shared cache); each unique weight is read once
  per layer evaluation and held in PE registers while the evaluation's positions stream through.
- ``nm_ull``: form 1 on the foundry's ultra-low-leakage compiled SRAM (the bar form 2 must beat).
- ``nm_custom`` (form 2): form 1 on custom storage (latch / 8T / gain cell): leakage, read energy
  and area are ratios to compiled SRAM; no separate retention mode.
- ``dcim`` (form 3): weights resident in digital CIM planes (Rm x Cm INT8 weights, `depth` planes
  per macro), multiply in the array, adder tree in the macro. No weight movement.
- ``dcim_bypass``: DCIM for conv / pointwise / FC, depthwise on a near-memory path (the
  "both, with bypass" option of the architecture freeze).
- ``dcim_ull`` / ``dcim_bypass_ull``: the same two DCIM forms with every NN-core cell (CIM cells,
  compiled stores) of the ULL class, so they compare with ``nm_ull`` on one storage technology.
- ``acim`` (form 4): analog CIM, bit-sliced weights and bit-serial inputs, one column ADC
  conversion per (bit slice x input bit x column x row tile). Built only to the level needed to
  judge matching: ADC energy, array utilization and read-out precision.

Common fabric abstraction (all forms): a plane of R rows x C columns. A row carries its own input
element (broadcast along the row); a column holds one INT8 weight per row and sums over rows.
Mapping of one layer evaluation onto it:

- dense (conv / pointwise / FC / GRU step): planes = ceil(K/R) * ceil(N/C), one plane activation
  per position per plane; input elements re-read once per column tile.
- depthwise (g channels, K = kh*kw): a column may sum only one channel's inputs and a row carries
  one channel's input per activation. Candidates (``dw_candidates``): block diagonal, column-group
  time multiplexing / column stacking (n channels per activation), Toeplitz (Pw positions side by
  side, weights replicated). ``evaluate`` picks each depthwise layer's candidate by NN-core power.
  Rationale: docs/design/memory_cim_forms.md §3.

Energy of a fabric (per evaluation): E = e_unit * ((1 - a) * U + a * O * R * C), U = useful MACs,
O = plane activations, a = fraction of a plane's energy that does not scale with useful work, plus
(1 - g) * (1 - a) * e_unit * W for W multiplies in unread column groups (g = `nm_colgroup_gating` on the
near-memory path, `cim_colgroup_gating` on the CIM path).
Everything else (SRAM access by bank size, leakage per bit by memory type and mode, area per bit)
is in ``evaluate``. Units: pJ, pW/bit, uW, um2 in, mm2 out. INT8 weights and activations.
All constants come from configs/memcim.json `assumed` (phase A: none is a measured 22 nm number).
"""
import json
import math
from dataclasses import astuple, dataclass
from pathlib import Path

from .aon import time_strides
from .model import Layer, infer_shapes, layer_macs, layer_params, load_model, output_shape

FORMS = ("nm_compiled", "nm_ull", "nm_custom", "dcim", "dcim_bypass", "dcim_ull", "dcim_bypass_ull", "acim")
TECH = {"nm_ull": "ull", "dcim_ull": "ull", "dcim_bypass_ull": "ull", "nm_custom": "custom"}  # others: "hd"
DW_MAPPINGS = ("diagonal", "colgroup", "stack", "grouped", "toeplitz", "best")
BITS = 8  # INT8 weights and activations


# ---------------------------------------------------------------- config

def load_config(path):
    """Read configs/memcim.json and resolve every `assumed` field from its source evidence
    (``resolve_assumed``)."""
    return resolve_assumed(json.loads(Path(path).read_text(encoding="utf-8")))


# ---------------------------------------------------------------- sources -> assumed values
#
# Every published number enters the config as printed (raw value, unit, conditions) in an `evidence`
# item of the field it informs; the conversion to the field's unit is one of the named functions below.
# Argument names carry the unit. A list-valued argument is an interval (usually an assumed one, listed in
# `assumed_args`): the conversion is evaluated at each element. Rule: docs/design/memory_cim_forms.md §6.

KB_BYTES = 1024  # "kB" / "KB" in per-kB sources read as 1024 B (assumed; the sources do not say)

CALCS = {
    # leakage per bit, pW/bit
    "nw_per_kb_to_pw_per_bit": lambda a: a["nw_per_kb"] * 1e3 / (KB_BYTES * BITS),
    "uw_over_kib_to_pw_per_bit": lambda a: a["uw"] * 1e6 / (a["kib"] * 1024 * BITS),
    "uw_times_fracs_over_kib_to_pw_per_bit": lambda a: a["uw"] * math.prod(a["terms_frac"]) * 1e6 / (sum(a["terms_kib"]) * 1024 * BITS),
    "ua_times_v_over_kib_to_pw_per_bit": lambda a: a["ua"] * a["v"] * 1e6 / (a["kib"] * 1024 * BITS),
    "delta_ua_times_v_over_kib_to_pw_per_bit": lambda a: (a["ua_hi"] - a["ua_lo"]) * a["v"] * 1e6 / (a["kib"] * 1024 * BITS),
    "ua_times_v_over_kbit_to_pw_per_bit": lambda a: a["ua"] * a["v"] * 1e6 / (a["kbit"] * 1024),
    "na_times_v_over_kbit_to_pw_per_bit": lambda a: a["na"] * a["v"] * 1e3 / (a["kbit"] * 1024),
    "pa_per_bit_times_v": lambda a: a["pa_per_bit"] * a["v"],
    "pa_per_cell_times_v_over_bits_per_cell": lambda a: a["pa_per_cell"] * a["v"] / a["bits_per_cell"],
    # energy
    "pj_over_bits": lambda a: a["pj"] / a["bits"],
    "tops_per_w_to_pj_per_mac": lambda a: a["ops_per_mac"] / a["tops_per_w"],  # 1 TOPS/W = 1 op/pJ
    "sum_pj": lambda a: sum(a["terms_pj"]),
    "c_v2_diff_to_nj": lambda a: a["c_pf"] * (a["v1"] ** 2 - a["v2"] ** 2) * 1e-3,  # pF * V^2 = pJ
    # area
    "kib_per_mm2_to_um2_per_bit": lambda a: 1e6 / (a["kib_per_mm2"] * 1024 * BITS),
    # dimensionless
    "ratio": lambda a: a["num"] / a["den"],
    "log_slope": lambda a: math.log(a["e2"] / a["e1"]) / math.log(a["s2"] / a["s1"]),
    "identity": lambda a: a["x"],
    # exponential interpolation of a ratio printed at t1 (vs t0) to t (an inference, not a source value)
    "ratio_exp_interp": lambda a: (a["num"] / a["den"]) ** ((a["t_c"] - a["t0_c"]) / (a["t1_c"] - a["t0_c"])),
    # a percentage of another field's resolved value (check role only)
    "pct_of_field": lambda a: a["pct"] / 100 * a["_field_value"],
    # front end from the aon model (scenario R, 45 nm), scaled to this config's MAC and 8 KB SRAM read energies
    "sum_uw": lambda a: sum(a["terms_uw"]),
    "aon_front_end_scaled_uw": lambda a: sum(_aon_front_end(a)),
    "aon_front_end_sram_frac": lambda a: _aon_front_end(a)[1] / sum(_aon_front_end(a)),
    "frame_minus_nn_duty": lambda a: a["frame_duty"] - a["nn_duty"],
}


def _aon_front_end(a):
    """(arithmetic, SRAM + ring writes) of the aon front end in µW at this config's energies: arithmetic x
    `mac_pj` / aon MAC energy; SRAM terms x (8 x `sram_pj_per_bit`) / aon front-end pJ per byte."""
    return (a["arith_uw"] * a["mac_pj"] / a["mac_pj_aon"],
            sum(a["terms_sram_uw"]) * BITS * a["sram_pj_per_bit"] / a["pj_per_byte_aon"])
ROLES = ("value", "lo", "hi", "bracket", "check")


def _arg_refs(ev):
    """Arguments given as {"field": name}: they take that field's resolved base value."""
    return {k: v["field"] for k, v in ev.get("args", {}).items() if isinstance(v, dict) and "field" in v}


def evidence_values(ev, values=None):
    """Converted value(s) of one evidence item: one per combination of list-valued arguments,
    [] when the item has no conversion (``calc`` null). ``values``: resolved field values, needed only
    by conversions that refer to another field (``of_field``, or an argument given as {"field": name});
    without them such an item gives []."""
    if ev.get("calc") is None:
        return []
    f, args = CALCS[ev["calc"]], dict(ev["args"])
    refs = _arg_refs(ev)
    if "of_field" in args or refs:
        if values is None:
            return []
        if "of_field" in args:
            args["_field_value"] = values[args["of_field"]]
        args.update({k: values[name] for k, name in refs.items()})
    keys = [k for k, v in args.items() if isinstance(v, list) and not k.startswith("terms")]
    combos = [{}]
    for k in keys:
        combos = [{**c, k: x} for c in combos for x in args[k]]
    return [f({**args, **c}) for c in combos]


def evidence_alt_values(ev, values=None):
    """Converted values with each argument in the item's `alt_args` replaced by its listed alternatives
    (other assumed values, e.g. another assumed conversion voltage); [] without `alt_args`. Reported only:
    alternatives never enter the value, range or bounds."""
    alt = ev.get("alt_args") or {}
    if not alt:
        return []
    return evidence_values({**ev, "args": {**ev["args"], **alt}}, values)


def side_of(x, value):
    """Where a converted number lies relative to the field's base value."""
    return "above" if x > value else "below" if x < value else "equal"


def resolve_assumed(cfg):
    """Fill `value` and `range` of every `assumed` field from its evidence (in place; returns cfg).

    - role "value": the field's value (a direct match); the config must then not also give `value`.
    - role "lo" / "hi": that end of the range; the config gives null there.
    - role "bracket": widens the range to include the converted number(s); never narrows it.
    - role "check": reported only (``evidence_rows``).
    - `bound` "upper" / "lower" on any item: the value must not exceed the smallest upper bound nor fall below
      the largest lower bound (also for an assumed value; a violation raises).
    - `link` {"value" | "lo" | "hi": other field}: that part is the other field's resolved base value (the config
      gives no value / null there). Only the base is linked: a sweep of the other field does not move this one.
    - an argument given as {"field": other field} takes the other field's resolved base value (same rule).
    Fields with a link or a field argument (outside checks) are resolved after all others; the fields they
    refer to must not themselves have one.
    The range the config gives (with the lo / hi ends filled) is kept as `range_assumed`.
    """
    if cfg.get("_resolved"):
        return cfg
    src = cfg.get("sources", {})
    A = cfg["assumed"]

    def dependent(f):
        return bool(f.get("link")) or any(_arg_refs(ev) for ev in f.get("evidence", []) if ev["role"] != "check")

    first = [n for n, f in A.items() if not dependent(f)]
    order = first + [n for n in A if n not in first]
    values = {}
    for name in order:
        f = A[name]
        if dependent(f):
            refs = set((f.get("link") or {}).values()) | {x for ev in f.get("evidence", []) if ev["role"] != "check"
                                                          for x in _arg_refs(ev).values()}
            for x in refs:
                if x not in first:
                    raise ValueError(f"{name}: refers to {x!r}, which is unknown or itself refers to another field")
        for part in f.get("link") or {}:
            if part not in ("value", "lo", "hi"):
                raise ValueError(f"{name}: unknown link part {part!r}")
        link = {k: values[v] for k, v in (f.get("link") or {}).items()}
        evs = f.get("evidence", [])
        by = {r: [] for r in ROLES}
        for ev in evs:
            if ev["role"] not in ROLES:
                raise ValueError(f"{name}: unknown role {ev['role']!r}")
            if ev["source"] not in src:
                raise KeyError(f"{name}: unknown source {ev['source']!r}")
            if ev.get("calc") is not None and ev["calc"] not in CALCS:
                raise KeyError(f"{name}: unknown calc {ev['calc']!r}")
            if "of_field" in ev.get("args", {}) and ev["role"] != "check":
                raise ValueError(f"{name}: a conversion from another field may only be a check")
            by[ev["role"]].extend(evidence_values(ev, values if ev["role"] != "check" else None))
            if set(ev.get("alt_args") or {}) - set(ev.get("assumed_args", [])):
                raise ValueError(f"{name}: alt_args may only replace assumed arguments")
            if ev.get("bound") not in (None, "upper", "lower"):
                raise ValueError(f"{name}: unknown bound {ev['bound']!r}")
        for role in ("value", "lo", "hi"):
            if role in link:
                by[role].append(link[role])
        if by["value"]:
            if "value" in f or len(by["value"]) != 1:
                raise ValueError(f"{name}: value must come from exactly one 'value' evidence number or link, not the config")
            f["value"] = by["value"][0]
        rng = list(f["range"])
        for i, role in ((0, "lo"), (1, "hi")):
            if by[role]:
                if rng[i] is not None or len(by[role]) != 1:
                    raise ValueError(f"{name}: range end {role} must come from exactly one evidence number or link")
                rng[i] = by[role][0]
            elif rng[i] is None:
                raise ValueError(f"{name}: range end {role} is null and has no evidence")
        f["range_assumed"] = list(rng)
        if by["bracket"]:
            rng = [min(rng[0], *by["bracket"]), max(rng[1], *by["bracket"])]
        f["range"] = rng
        if "value" not in f:
            raise ValueError(f"{name}: no value")
        for kind, bad in (("upper", lambda v, b: v > b), ("lower", lambda v, b: v < b)):
            for ev in (e for e in evs if e.get("bound") == kind):
                for b in evidence_values(ev, None if "of_field" in ev.get("args", {}) else values):
                    if bad(f["value"], b):
                        raise ValueError(f"{name}: value {f['value']} violates the {kind} bound {b:g} from {ev['source']}")
        values[name] = f["value"]
    cfg["_resolved"] = True
    return cfg


def evidence_rows(cfg):
    """One row per evidence item and converted number: what it is, how it was converted, and its effect."""
    src, rows = cfg.get("sources", {}), []
    values = {k: f["value"] for k, f in cfg["assumed"].items()}
    for name, f in cfg["assumed"].items():
        for ev in f.get("evidence", []):
            s = src[ev["source"]]
            vals = evidence_values(ev, values) or [None]
            lo, hi = f["range_assumed"]
            for v in vals:
                if ev["role"] == "value":
                    effect = "sets value"
                elif ev["role"] in ("lo", "hi"):
                    effect = f"sets range {ev['role']}"
                elif ev["role"] == "bracket":
                    effect = "widens range" if v is not None and not lo <= v <= hi else "inside assumed range"
                else:
                    effect = "reported only"
                alt = evidence_alt_values(ev, values)
                sides = {side_of(x, f["value"]) for x in alt}
                rows.append({
                    "parameter": name, "unit": f["unit"], "source": ev["source"], "cite": s["cite"],
                    "doi": s.get("doi", ""), "mark": s["mark"], "basis": s.get("basis", ""),
                    "raw": ev["raw"], "calc": ev.get("calc") or "", "args": json.dumps(ev.get("args", {})),
                    "assumed_args": ",".join(ev.get("assumed_args", [])), "converted": v,
                    "role": ev["role"], "bound": ev.get("bound", ""), "effect": effect, "mismatch": ev.get("mismatch", ""),
                    "vs_value": "" if v is None else side_of(v, f["value"]),
                    "alt_args": json.dumps(ev["alt_args"]) if alt else "",
                    "converted_alt_min": min(alt) if alt else None, "converted_alt_max": max(alt) if alt else None,
                    "vs_value_alt": "" if not alt else sides.pop() if len(sides) == 1 else "changes",
                    "value": f["value"], "range": f"{f['range'][0]:g}-{f['range'][1]:g}",
                    "range_assumed": f"{lo:g}-{hi:g}"})
    return rows


def scenario_overrides(cfg, name):
    """Parameter overrides of a named scenario (config `scenarios`): each listed field takes the one
    converted number of its evidence from the named source."""
    sc, out = cfg["scenarios"][name], {}
    for field, source in sc["set"].items():
        vals = [v for e in cfg["assumed"][field].get("evidence", []) if e["source"] == source
                for v in evidence_values(e)]
        if len(vals) != 1:
            raise ValueError(f"scenario {name}: {field} needs exactly one number from {source}, got {len(vals)}")
        out[field] = vals[0]
    return out


def param_values(cfg, overrides=None):
    """name -> value from the config's `assumed` block, with optional overrides."""
    p = {k: v["value"] for k, v in cfg["assumed"].items()}
    for k, v in (overrides or {}).items():
        if k not in p:
            raise KeyError(f"unknown parameter {k!r}")
        p[k] = v
    return p


# ---------------------------------------------------------------- workload

@dataclass
class Op:
    """One layer evaluation as a (grouped) matrix-vector workload.

    groups g, reduction K and output columns N per group; `hrows` output rows x `wout` output
    columns per evaluation; `rate` evaluations per second. Depthwise: g = C, K = kh*kw, N = 1."""
    name: str
    kind: str  # "dense" | "dw"
    groups: int
    red: int
    cols: int
    hrows: int
    wout: int
    rate: float
    weights: int  # unique weights (no bias)
    bias: int
    kh: int = 1
    kw: int = 1
    sw: int = 1

    @property
    def positions(self):
        return self.hrows * self.wout

    @property
    def macs(self):
        return self.groups * self.red * self.cols * self.positions

    @property
    def out_elems(self):
        return self.groups * self.cols * self.positions


def layer_to_op(layer, in_shape, out_shape, hrows, rate):
    """Op for one evaluation that produces `hrows` output rows of `layer`."""
    weights = layer_params(layer, in_shape, out_shape, with_bias=False)
    bias = layer_params(layer, in_shape, out_shape, with_bias=True) - weights
    kh, kw = layer.kernel
    if layer.kind == "dwconv":
        return Op(layer.name, "dw", in_shape[2], kh * kw, 1, hrows, out_shape[1], rate, weights, bias,
                  kh, kw, layer.stride[1])
    if layer.kind == "conv":
        red = kh * kw * in_shape[2]
    elif layer.kind == "pwconv":
        red = in_shape[2]
    elif layer.kind == "fc":
        red, hrows = in_shape[0] * in_shape[1] * in_shape[2], 1
    else:
        raise ValueError(f"no op for layer kind {layer.kind!r}")
    wout = 1 if layer.kind == "fc" else out_shape[1]
    return Op(layer.name, "dense", 1, red, out_shape[2], hrows, wout, rate, weights, bias, kh, kw,
              layer.stride[1])


def _graph(input_shape, entries):
    """Shape inference for a layer list where a layer may take the input of an earlier layer
    (`input_of`) and have its output summed with an earlier layer's output (`add_with`,
    residual). Returns rows (layer, in_shape, out_shape, in_stride, out_stride, src_idx, add_idx):
    time strides are cumulative (input frames per output row)."""
    rows, by_name = [], {}
    cur_shape, cur_stride, cur_src = tuple(input_shape), 1, -1
    for idx, e in enumerate(entries):
        layer = Layer(name=e["name"], kind=e["kind"], kernel=tuple(e.get("kernel", (1, 1))),
                      stride=tuple(e.get("stride", (1, 1))), cout=e.get("cout"),
                      padding=e.get("padding", "same"))
        if "input_of" in e:
            j = by_name[e["input_of"]]
            in_shape, in_stride, src = rows[j][1], rows[j][3], rows[j][5]
        else:
            in_shape, in_stride, src = cur_shape, cur_stride, cur_src
        out = output_shape(layer, in_shape)
        s = in_stride * (layer.stride[0] if layer.kind in ("conv", "dwconv") else 1)
        add = by_name[e["add_with"]] if "add_with" in e else None
        if add is not None and rows[add][2] != out:
            raise ValueError(f"{layer.name}: residual shapes differ {rows[add][2]} vs {out}")
        rows.append((layer, in_shape, out, in_stride, s, src, add))
        by_name[layer.name] = idx
        cur_shape, cur_stride, cur_src = out, s, idx
    return rows


def peak_live_bytes(input_shape, graph_rows):
    """Largest sum of live INT8 tensors over the layer sequence. A tensor lives from its producer
    to its last consumer (as input or residual partner); the input tensor is produced at step -1."""
    size = {-1: math.prod(input_shape)}
    last = {-1: -1}
    for i, (_, _, out, _, _, src, add) in enumerate(graph_rows):
        size[i] = math.prod(out)
        last[i] = i
        last[src] = max(last[src], i)
        if add is not None:
            last[add] = max(last[add], i)
    return max(sum(size[t] for t in size if t <= i <= last[t]) for i in range(len(graph_rows)))


def graph_stream_state_bytes(graph_rows, act_bytes=1, acc_bytes=4):
    """Causal streaming state: kh-1 past input rows per spatial conv (INT8) + the per-row channel
    sums of the pooling window (int32). Same rule as aon.streaming_state_bytes; residual alignment
    buffers are not modelled."""
    total = 0
    for layer, i, _, _, _, _, _ in graph_rows:
        if layer.kind in ("conv", "dwconv"):
            total += (layer.kernel[0] - 1) * i[1] * i[2] * act_bytes
        elif layer.kind == "avgpool":
            total += i[0] * i[2] * acc_bytes
    return total


@dataclass
class Workload:
    name: str
    mode: str
    ops: list
    decisions_per_s: float
    act_bytes: int
    hop_ms: float

    @property
    def weights(self):
        return sum(o.weights for o in self.ops)

    @property
    def params_bytes(self):
        return sum(o.weights + o.bias for o in self.ops)

    @property
    def macs_per_s(self):
        return sum(o.macs * o.rate for o in self.ops)


def _conv_graph_workload(name, mode, input_shape, rows, hop_ms, full_rate=None):
    fps = 1000.0 / hop_ms
    interval = max(r[4] for r in rows)
    dps = fps / interval
    ops = []
    for layer, i, o, _, s, _, _ in rows:
        if layer.kind == "avgpool":
            continue  # running sum / 0 MAC; not charged
        if mode == "full":
            ops.append(layer_to_op(layer, i, o, o[0], full_rate or dps))
        elif layer.kind == "fc":
            ops.append(layer_to_op(layer, i, o, 1, dps))
        else:
            kh = layer.kernel[0] if layer.kind in ("conv", "dwconv") else 1
            ops.append(layer_to_op(layer, (kh, i[1], i[2]), (1, o[1], o[2]), 1, fps / s))
    if mode == "full":
        act = peak_live_bytes(input_shape, rows) + math.prod(input_shape)
        dps = full_rate or dps
    else:
        row_io = max(i[1] * i[2] + o[1] * o[2] for L, i, o, *_ in rows if L.kind in ("conv", "dwconv", "pwconv"))
        act = graph_stream_state_bytes(rows) + row_io
    return Workload(name, mode, ops, dps, act, hop_ms)


def build_workload(key, spec, mode, root="."):
    """Workload for one entry of configs/memcim.json `workloads` in mode "stream" or "full"."""
    if mode not in spec["modes"]:
        raise ValueError(f"{key}: mode {mode!r} not in {spec['modes']}")
    hop = spec["hop_ms"]
    if "model" in spec:  # sequential model file (src/kwsnpu/model.py format)
        inp, layers = load_model(Path(root) / spec["model"])
        strides = time_strides(inp, layers)
        rows = []
        prev = -1
        for idx, ((L, i, o), s) in enumerate(zip(infer_shapes(inp, layers), strides)):
            in_stride = strides[idx - 1] if idx else 1
            rows.append((L, i, o, in_stride, s, prev, None))
            prev = idx
        # `full_decisions_per_s`: full-window decision rate other than the native row rate (rate control)
        return _conv_graph_workload(key, mode, inp, rows, hop, spec.get("full_decisions_per_s"))
    if "input" in spec:  # branch graph (TC-ResNet)
        rows = _graph(spec["input"], spec["layers"])
        return _conv_graph_workload(key, mode, spec["input"], rows, hop)
    # recurrent: per-step FC layers with explicit input shapes
    fps = 1000.0 / hop
    ops = []
    for e in spec["layers"]:
        L = Layer(name=e["name"], kind=e["kind"], cout=e["cout"])
        i = tuple(e["in_shape"])
        o = output_shape(L, i)
        ops.append(layer_to_op(L, i, o, 1, fps))
    sb = spec["state_bytes"]
    return Workload(key, mode, ops, fps, sb["value"] if isinstance(sb, dict) else sb, hop)


# ---------------------------------------------------------------- mapping onto an R x C plane

def map_dense(red, cols, positions, R, C):
    rt, ct = math.ceil(red / R), math.ceil(cols / C)
    return {"key": "dense", "pw": None, "planes": rt * ct, "ops": rt * ct * positions,
            "useful": red * cols * positions, "cells": red * cols, "act_reads": red * positions * ct,
            "col_reads": rt * cols * positions, "rows_active": min(red, R), "garbage": 0}


def _grouped(op, R, C, n, H, G, key):
    """Pw = 1 depthwise with n channels per plane activation. A plane has B = R // K row blocks of
    K rows; H row groups of n blocks x G column groups of n columns, each (row group, column group)
    holding n channels block-diagonally (channel i of the group: rows of block i, column i of the
    group). One activation drives one row group with its n channels' inputs and reads one column
    group. Diagonal = (n = B, H = G = 1). Channels fill row group, then column group, then block.

    `garbage` counts, per evaluation, the multiplies of real weights by real (driven) inputs in the
    column groups that are not read: they are wasted work unless those column groups are gated."""
    g, K, P = op.groups, op.red, op.positions
    per_plane = n * H * G
    planes = math.ceil(g / per_plane)
    groups_used = garbage = 0
    left = g
    for _ in range(planes):
        c = min(left, per_plane)
        left -= c
        for _h in range(H):
            ch = min(c, n * G)
            c -= ch
            sizes = [min(n, ch - j * n) for j in range(G) if ch - j * n > 0]
            groups_used += len(sizes)
            garbage += K * sum(min(a, b) for i, a in enumerate(sizes) for j, b in enumerate(sizes) if i != j)
    return {"key": key, "pw": 1, "n": n, "H": H, "G": G, "planes": planes, "ops": groups_used * P,
            "useful": op.macs, "cells": g * K, "act_reads": g * K * P, "col_reads": g * P,
            "rows_active": K, "garbage": garbage * P}


def dw_candidates(op, R, C):
    """Every depthwise mapping considered (docs/design/memory_cim_forms.md §3):

    - ``diag``: block diagonal, n = min(R // K, C) channels per plane and per activation;
    - ``grp<n>``: n channels per activation, H = B // n row groups x G = C // n column groups per plane
      (column-group time multiplexing; ``grp<B>`` is the column-group mapping, ``grp1`` column stacking);
    - ``tp<Pw>``: Toeplitz, Pw >= 2 output positions of one row side by side, rows kh*((Pw-1)*sw + kw),
      n = min(R // rows, C // Pw) channels per plane, weights replicated Pw times.
    K > R: one channel per plane with its rows split over ceil(K/R) planes (``split``)."""
    g, K = op.groups, op.red
    if K > R:
        rt = math.ceil(K / R)
        return [{"key": "split", "pw": 1, "planes": g * rt, "ops": g * rt * op.positions, "useful": op.macs,
                 "cells": g * K, "act_reads": g * K * op.positions, "col_reads": g * rt * op.positions,
                 "rows_active": R, "garbage": 0}]
    B = R // K
    out = [_grouped(op, R, C, min(B, C), 1, 1, "diag")]
    for n in range(min(B, C), 0, -1):
        out.append(_grouped(op, R, C, n, B // n, C // n, f"grp{n}"))
    for pw in range(2, min(op.wout, C) + 1):
        rows = op.kh * ((pw - 1) * op.sw + op.kw)
        if rows > R:
            break
        n = min(R // rows, C // pw)
        planes = math.ceil(g / n)
        passes = op.hrows * math.ceil(op.wout / pw)
        out.append({"key": f"tp{pw}", "pw": pw, "planes": planes, "ops": planes * passes, "useful": op.macs,
                    "cells": g * K * pw, "act_reads": g * rows * passes, "col_reads": g * op.positions,
                    "rows_active": K, "garbage": 0})
    return out


def dw_family(cands, family, R=None, K=None):
    """Candidates of one mapping family (DW_MAPPINGS); `best` = all of them."""
    if family not in DW_MAPPINGS:
        raise ValueError(f"unknown dw mapping {family!r}")
    if cands[0]["key"] == "split" or family == "best":
        return cands
    keys = [c["key"] for c in cands]
    if family == "diagonal":
        return cands[:1]
    if family == "colgroup":
        return [cands[1]]  # grp<min(B, C)>
    if family == "stack":
        return [cands[keys.index("grp1")]]
    if family == "grouped":
        return [c for c in cands if c["key"] == "diag" or c["key"].startswith("grp")]
    return [c for c in cands if c["key"] == "diag" or c["key"].startswith("tp")]  # toeplitz


def map_op(op, R, C, dw_mapping="diagonal"):
    """Mapping of one evaluation: planes (stored), ops (plane activations), useful MACs, nonzero
    cells, input elements read, column read-outs (before bit slicing), active rows per column,
    wasted multiplies in unread column groups. For a family with several members (toeplitz,
    grouped, best) this returns the one with the fewest activations (then cells); `evaluate`
    instead picks each layer's member by power."""
    if op.kind == "dense":
        return map_dense(op.red, op.cols, op.positions, R, C)
    cands = dw_family(dw_candidates(op, R, C), dw_mapping)
    return min(cands, key=lambda m: (m["ops"], m["cells"]))


def utilization(m, R, C):
    return m["useful"] / (m["ops"] * R * C) if m["ops"] else 0.0


def adc_bits_needed(rows_active, bits_per_cell=1, bits_per_input=1):
    """Bits for a lossless column read-out of one slice: max sum = rows x (2^bc - 1) x (2^bi - 1)."""
    return math.ceil(math.log2(rows_active * (2 ** bits_per_cell - 1) * (2 ** bits_per_input - 1) + 1))


# ---------------------------------------------------------------- memory helpers

def sram_read_pj_per_bit(kbytes, p):
    """Read energy of a compiled bank holding `kbytes`; a store larger than `bank_kb` is split
    into banks of that size (only one bank is read per access)."""
    kb = min(max(kbytes, p["sram_min_bank_kb"]), max(p["bank_kb"], p["sram_min_bank_kb"]))
    return p["sram_read_pj_per_bit_8kb"] * (kb / 8.0) ** p["sram_size_exp"]


def fabric_energy_pj(e_unit, idle_frac, useful, ops, R, C):
    return e_unit * ((1 - idle_frac) * useful + idle_frac * ops * R * C)


def _mixed(ret, act, duty, clamp=True):
    """Per-bit leakage of a cell that is active for a share `duty` of the time. `clamp` caps the
    share at 1 (a duty above 1 is not real time; such results carry realtime = False)."""
    return ret + (min(duty, 1.0) if clamp else duty) * (act - ret)


def store_bits(nbytes, p):
    """Bits charged for a non-CIM store: exact, or rounded up to whole `bank_kb` banks when
    `sram_bank_rounding` = 1 (the CIM side is always charged in whole macros)."""
    if nbytes <= 0:
        return 0
    if p["sram_bank_rounding"] >= 0.5:
        bank = p["bank_kb"] * 1024
        return BITS * math.ceil(nbytes / bank) * bank
    return BITS * nbytes


def active_leak_pw(p, tech="hd"):
    """Per-bit leakage of a compiled cell of type `tech` in the active state (periphery on, nominal V):
    `ull_leak_active_pw_per_bit` for the ULL class, `sram_leak_active_pw_per_bit` otherwise. Never below
    the retention value of the same cell (retention only lowers leakage)."""
    if tech == "ull":
        return max(p["ull_leak_active_pw_per_bit"], p["ull_leak_ret_pw_per_bit"])
    return max(p["sram_leak_active_pw_per_bit"], p["sram_leak_ret_pw_per_bit"])


def retention_leak_pw(p, tech="hd"):
    """Per-bit leakage of a compiled cell between evaluations: the retention value of its cell type
    (HD or ULL), or its active leakage when the NN core has no retention mode (`nn_retention` = 0)."""
    if p["nn_retention"] < 0.5:
        return active_leak_pw(p, tech)
    return p["ull_leak_ret_pw_per_bit"] if tech == "ull" else p["sram_leak_ret_pw_per_bit"]


# ---------------------------------------------------------------- evaluation

def _path(form, op):
    if form.startswith("nm_"):
        return "nm"
    if form.startswith("dcim_bypass") and op.kind == "dw":
        return "nm"
    return "cim"


def _plan(wl, form, fabrics, dw_nm, dw_cim):
    """Per op: path, fabric size and the list of mapping candidates allowed for it."""
    Rn, Cn = fabrics["near_mem"]["rows"], fabrics["near_mem"]["cols"]
    Rm, Cm = fabrics["cim"]["rows"], fabrics["cim"]["cols"]
    plan = []
    for o in wl.ops:
        path = _path(form, o)
        R, C = (Rn, Cn) if path == "nm" else (Rm, Cm)
        if o.kind == "dense":
            cands = [map_dense(o.red, o.cols, o.positions, R, C)]
        else:
            cands = pareto(dw_family(dw_candidates(o, R, C), dw_nm if path == "nm" else dw_cim))
        plan.append((o, path, R, C, cands))
    return plan


COST_KEYS = ("planes", "ops", "garbage", "cells", "act_reads", "col_reads")


def pareto(cands):
    """Drop a candidate when another is no worse in every quantity power grows with (COST_KEYS;
    useful MACs are equal). Exact for the power search; the first of equal candidates is kept."""
    keep = []
    for c in cands:
        if not any(all(k[x] <= c[x] for x in COST_KEYS) for k in keep):
            keep = [k for k in keep if not all(c[x] <= k[x] for x in COST_KEYS)] + [c]
    return keep


def cim_macros(planes, f_res, depth):
    """Macros for `planes` CIM planes: the resident share, plus one working macro that
    non-resident planes are streamed through (f < 1), capped at the fully resident count."""
    if planes <= 0:
        return 0
    full = math.ceil(planes / depth)
    return min(math.ceil(f_res * planes / depth) + (1 if f_res < 1 else 0), full)


OBJECTIVES = ("power", "area")


def evaluate(wl, form, p, fabrics, clock_mhz, dw_nm="best", dw_cim="best", objective="power"):
    """Average power (uW), energy per decision (nJ) and area (mm2) of `form` on workload `wl`.

    `dw_nm` / `dw_cim` name the depthwise mapping family on each path (DW_MAPPINGS). Within the
    family every depthwise layer takes the member that minimises, over the whole workload
    (``_best_choice``: exact, not greedy), the NN-core power (`objective` = "power") or the area
    with the power as tie-break ("area"), both under the real-time rule. Returns a flat dict of
    components (docs/design/memory_cim_forms.md §2 for formulas)."""
    if form not in FORMS:
        raise ValueError(f"unknown form {form!r}")
    if objective not in OBJECTIVES:
        raise ValueError(f"unknown objective {objective!r}")
    plan = _plan(wl, form, fabrics, dw_nm, dw_cim)
    choice = _best_choice(wl, form, p, fabrics, clock_mhz, plan, objective)
    return _evaluate(wl, form, p, fabrics, clock_mhz, plan, choice)


def _op_cycles(path, m, p, Rn, Rm, acim):
    """Cycles of one evaluation of a layer mapped as `m`: near-memory one cycle per plane activation
    plus Rn cycles to load each plane's weights into the PE registers; CIM bit-serial over the input
    bits plus Rm cycles (one row per cycle) per rewritten non-resident plane."""
    if path == "nm":
        return m["ops"] + m["planes"] * Rn
    per_op = math.ceil(BITS / p["acim_bits_per_input"]) if acim else BITS
    return m["ops"] * per_op + (1 - p["cim_resident_frac"]) * m["planes"] * Rm


def choice_duty(plan, choice, p, fabrics, clock_mhz, form):
    """Duty (busy share of time) of a mapping choice: sum of per-layer cycles x rate / clock."""
    Rn, Rm = fabrics["near_mem"]["rows"], fabrics["cim"]["rows"]
    cyc = sum(_op_cycles(path, m, p, Rn, Rm, form == "acim") * o.rate for (o, path, *_), m in zip(plan, choice))
    return cyc / (clock_mhz * 1e6)


def _front3(front):
    """Pareto set of (sum u, sum v, sum duty, picks) tuples (smaller is better in all three)."""
    kept = []
    for t in sorted(front, key=lambda t: t[:3]):
        if not any(k[0] <= t[0] and k[1] <= t[1] and k[2] <= t[2] for k in kept):
            kept.append(t)
    return kept


def _best_choice(wl, form, p, fabrics, clock_mhz, plan, objective="power"):
    """Exact per-layer choice of the depthwise candidates under the real-time rule.

    Real-time rule: when some choice has duty <= 1, only such choices are allowed; when none has, duty is
    ignored (the power-optimal, or with `objective` = "area" the least-area, choice over all of them is
    returned) and the result carries realtime = False (not a valid design point).
    Power: with the macro count M held fixed and duty mixing unclamped (`linear`), NN-core power is a
    sum of per-layer terms (dynamic energy, duty-proportional leakage, reload) plus terms linear in M
    (macro leakage, area, retention switching; CIM logic leakage unit x (r M + (1 - r) (M (1 - g) + g) x duty) with
    g = `cim_logic_gating`, r = `gated_logic_residual`: a term linear in M plus a per-layer duty term times an
    affine function of M). So for candidate c of layer i,
    P = P_ref(M) + sum_i (u_i(c) + M * v_i(c)), with u, v read off two evaluations at M = 1 and M = 2.
    For a choice with duty <= 1 the unclamped power equals the true power. Duty is a sum of per-layer
    terms d_i(c) that do not depend on M. A dynamic program over the layers keeps, for every total CIM
    plane count, the Pareto set of (sum u, sum v, sum d), drops partial states whose duty plus the
    least remaining duty exceeds 1, and prices each end state at its own M = cim_macros(planes).
    Area: the mapping choice changes the area only through M (CIM cells and CIM logic / ADCs scale with
    M; near-memory and every other store do not depend on it), so `objective` = "area" takes the end
    state with the least M and, among those, the least power. Exact for the same reason; the
    candidate pruning (``pareto``) keeps it exact because planes is one of COST_KEYS."""
    choice = [c[0] for *_, c in plan]
    free = [i for i, (*_, c) in enumerate(plan) if len(c) > 1]
    if not free:
        return choice
    depth, f_res = fabrics["cim"]["depth"], p["cim_resident_frac"]
    Rn, Rm = fabrics["near_mem"]["rows"], fabrics["cim"]["rows"]
    clk = clock_mhz * 1e6

    def dty(i, cand):
        return _op_cycles(plan[i][1], cand, p, Rn, Rm, form == "acim") * plan[i][0].rate / clk

    def total(ch, M):
        return _evaluate(wl, form, p, fabrics, clock_mhz, plan, ch, macros=M, lean=True, linear=True)

    ref = (total(choice, 1), total(choice, 2))
    uv = {}
    for i in free:
        for j, cand in enumerate(plan[i][4]):
            if not j:
                uv[i, j] = (0.0, 0.0)
                continue
            trial = choice[:i] + [cand] + choice[i + 1:]
            d1 = total(trial, 1) - ref[0]
            d2 = total(trial, 2) - ref[1] if plan[i][1] == "cim" else d1  # near-memory: no M term
            uv[i, j] = (2 * d1 - d2, d2 - d1)
    fixed_planes = sum(c[0]["planes"] for i, (_, path, _, _, c) in enumerate(plan) if path == "cim" and i not in free)
    fixed_duty = sum(dty(i, plan[i][4][0]) for i in range(len(plan)) if i not in free)
    dmin = [min(dty(i, c) for c in plan[i][4]) for i in free]
    rest = [sum(dmin[k:]) for k in range(len(free) + 1)]  # least duty of the layers still to choose
    realtime = fixed_duty + rest[0] <= 1.0 + 1e-12
    states = {fixed_planes: [(0.0, 0.0, fixed_duty if realtime else 0.0, ())]}
    for pos, i in enumerate(free):
        nxt = {}
        for pl, front in states.items():
            for j, cand in enumerate(plan[i][4]):
                u, v = uv[i, j]
                dd = dty(i, cand) if realtime else 0.0
                key = pl + (cand["planes"] if plan[i][1] == "cim" else 0)
                for U, V, D, picks in front:
                    if realtime and D + dd + rest[pos + 1] > 1.0 + 1e-12:
                        continue
                    nxt.setdefault(key, []).append((U + u, V + v, D + dd, picks + (j,)))
        states = {pl: _front3(front) for pl, front in nxt.items()}
    best = None
    for pl, front in states.items():
        M = cim_macros(pl, f_res, depth)
        for U, V, _D, picks in front:
            val = ref[0] + (M - 1) * (ref[1] - ref[0]) + U + M * V
            if (best is None or (objective == "area" and M < best[2])
                    or ((objective != "area" or M == best[2]) and val < best[0] - 1e-12)):
                best = (val, picks, M)
    out = list(choice)
    for i, j in zip(free, best[1]):
        out[i] = plan[i][4][j]
    return canonical_choice(plan, out)


def canonical_choice(plan, choice):
    """Fixed placement among identical layers. Layers whose Op (all fields but the name), path,
    fabric size and candidate list are equal are interchangeable: any permutation of their chosen
    candidates gives the same duty, macro count and power. Within each such group the chosen
    candidates are sorted by their key and handed out in layer order, so which of two identical
    layers gets an odd mapping does not depend on float rounding in the search. Layers that differ
    in anything are never permuted."""
    groups = {}
    for i, (o, path, R, C, cands) in enumerate(plan):
        if len(cands) > 1:
            sig = (astuple(o)[1:], path, R, C, repr(cands))
            groups.setdefault(sig, []).append(i)
    out = list(choice)
    for idx in groups.values():
        for i, c in zip(idx, sorted((choice[i] for i in idx), key=lambda c: c["key"])):
            out[i] = c
    return out


def _evaluate(wl, form, p, fabrics, clock_mhz, plan, choice, macros=None, lean=False, linear=False):
    """One evaluation for a fixed mapping `choice`. Search only: `macros` forces the CIM macro
    count, `lean` returns just the NN-core total (uW), `linear` leaves the duty mixing unclamped."""
    Rn, Cn = fabrics["near_mem"]["rows"], fabrics["near_mem"]["cols"]
    Rm, Cm, depth = fabrics["cim"]["rows"], fabrics["cim"]["cols"], fabrics["cim"]["depth"]
    acim = form == "acim"
    custom = form == "nm_custom"
    tech = TECH.get(form, "hd")
    slices = math.ceil(BITS / p["acim_bits_per_cell"]) * math.ceil(BITS / p["acim_bits_per_input"])
    f_res = p["cim_resident_frac"]
    # share of the unread-column-group multiplies that is paid, per path
    waste_nm, waste_cim = 1.0 - p["nm_colgroup_gating"], 1.0 - p["cim_colgroup_gating"]

    nm_ops = [o for o, path, *_ in plan if path == "nm"]
    cim_ops = [o for o, path, *_ in plan if path == "cim"]
    nm_w_bytes = sum(o.weights + o.bias for o in nm_ops)
    cim_bias_bytes = sum(o.bias for o in cim_ops)
    cim_w = sum(o.weights for o in cim_ops)
    act_bytes = wl.act_bytes

    # bank access energies (pJ/bit)
    r_custom = p["custom_read_over_sram"] if custom else 1.0
    r_act_custom = r_custom if custom and p["custom_scope_act"] >= 0.5 else 1.0
    e_w = sram_read_pj_per_bit(nm_w_bytes / 1024, p) * r_custom
    e_a = sram_read_pj_per_bit(act_bytes / 1024, p) * r_act_custom
    e_a_wr = e_a * p["sram_write_over_read"]
    e_aux = sram_read_pj_per_bit(cim_bias_bytes / 1024, p)
    e_back = sram_read_pj_per_bit((1 - f_res) * cim_w / 1024, p)

    d = dict.fromkeys(("dyn_mac", "dyn_cim", "dyn_adc", "dyn_wread", "dyn_reg", "dyn_act", "dyn_bias",
                       "dyn_reload", "dyn_switch"), 0.0)  # pJ/s
    useful = 0.0
    nm_cycles = cim_cycles = 0.0
    cim_planes = cim_cells = 0
    adc_need = 0
    sram_bits_s = 0.0
    layer_rows = []
    for (o, path, R, C, _), m in zip(plan, choice):
        if path == "nm":
            e_mac, a = p["mac_pj"], p["pe_idle_frac"]
            d["dyn_mac"] += (fabric_energy_pj(e_mac, a, m["useful"], m["ops"], Rn, Cn)
                             + waste_nm * (1 - a) * e_mac * m["garbage"]) * o.rate
            d["dyn_wread"] += BITS * (o.weights + o.bias) * e_w * o.rate
            d["dyn_reg"] += BITS * m["cells"] * p["reg_pj_per_bit"] * o.rate
            sram_bits_s += BITS * (o.weights + o.bias) * o.rate
            nm_cycles += _op_cycles(path, m, p, Rn, Rm, acim) * o.rate
        else:
            if acim:
                e_mac, a = p["acim_array_pj_per_mac"], p["acim_idle_frac"]
                d["dyn_adc"] += m["col_reads"] * slices * p["adc_pj_per_conv"] * o.rate
                adc_need = max(adc_need, adc_bits_needed(m["rows_active"], p["acim_bits_per_cell"],
                                                         p["acim_bits_per_input"]))
            else:
                e_mac, a = p["dcim_mac_pj"], p["dcim_idle_frac"]
            d["dyn_cim"] += (fabric_energy_pj(e_mac, a, m["useful"], m["ops"], Rm, Cm)
                             + waste_cim * (1 - a) * e_mac * m["garbage"]) * o.rate
            d["dyn_bias"] += BITS * o.bias * e_aux * o.rate
            # non-resident planes: unique weights read from the backing SRAM, whole planes rewritten
            wr_bits = (1 - f_res) * BITS * m["planes"] * Rm * Cm
            rd_bits = (1 - f_res) * BITS * o.weights
            d["dyn_reload"] += (wr_bits * p["cim_write_pj_per_bit"] + rd_bits * e_back) * o.rate
            sram_bits_s += (BITS * o.bias + rd_bits) * o.rate
            # compute is bit-serial over the input bits; a rewritten plane is written one row per cycle
            cim_cycles += _op_cycles(path, m, p, Rn, Rm, acim) * o.rate
            cim_planes += m["planes"]
            cim_cells += m["cells"]
        d["dyn_act"] += (BITS * m["act_reads"] * e_a + BITS * o.out_elems * e_a_wr) * o.rate
        if lean:
            continue
        sram_bits_s += BITS * (m["act_reads"] + o.out_elems) * o.rate
        useful += m["useful"] * o.rate
        layer_rows.append({"layer": o.name, "kind": o.kind, "path": path, "rate": o.rate,
                           "rows": R, "cols": C, "map": m["key"], "pw": m["pw"], "planes": m["planes"],
                           "ops": m["ops"], "useful": m["useful"], "util": utilization(m, R, C),
                           "cells": m["cells"], "act_reads": m["act_reads"], "garbage": m["garbage"]})

    clk_hz = clock_mhz * 1e6
    duty_nm, duty_cim = nm_cycles / clk_hz, cim_cycles / clk_hz
    duty = duty_nm + duty_cim  # the two paths are not assumed to overlap
    T = p["temp_leak_factor"]

    # resident planes, plus one working macro that non-resident planes are streamed through (f < 1)
    full_macros = math.ceil(cim_planes / depth)
    if macros is None or not cim_ops:
        macros = cim_macros(cim_planes, f_res, depth) if cim_ops else 0
    bits = {
        "w_nm": store_bits(nm_w_bytes, p),
        "w_cim": BITS * macros * depth * Rm * Cm,
        "w_backing": store_bits((1 - f_res) * cim_w, p),
        "aux": store_bits(cim_bias_bytes, p),
        "act": store_bits(act_bytes, p),
    }

    # leakage per bit (pW): retention between evaluations, active leakage during the duty. With
    # banked retention only the bank being accessed (bank_kb) or the macro computing is active.
    banked = p["banked_retention"] >= 0.5
    bank_bits = BITS * 1024 * p["bank_kb"]
    l_act = active_leak_pw(p, tech)  # "custom" -> compiled HD SRAM
    l_ret = retention_leak_pw(p, tech)
    clamp = not linear

    def compiled(nbits):
        s = min(1.0, bank_bits / nbits) if (banked and nbits) else 1.0
        return _mixed(l_ret, l_act, duty * s, clamp)

    if custom:
        l_nm = p["custom_leak_over_sram_active"] * l_act  # no retention mode
        l_actmem = l_nm if p["custom_scope_act"] >= 0.5 else compiled(bits["act"])
    else:
        l_nm, l_actmem = compiled(bits["w_nm"]), compiled(bits["act"])
    cim_ratio = p["acim_leak_over_sram"] if acim else p["dcim_leak_over_sram"]
    l_cim_ret = l_ret if p["cim_retention"] >= 0.5 else l_act
    l_cim = cim_ratio * _mixed(l_cim_ret, l_act, duty_cim * ((1.0 / macros) if (banked and macros) else 1.0), clamp)
    leak = {  # uW
        "leak_w": (bits["w_nm"] * l_nm + bits["w_cim"] * l_cim) * T * 1e-6,
        "leak_backing": bits["w_backing"] * compiled(bits["w_backing"]) * T * 1e-6,
        "leak_aux": bits["aux"] * compiled(bits["aux"]) * T * 1e-6,
        "leak_act": bits["act"] * l_actmem * T * 1e-6,
    }

    # area (um2)
    r_area_nm = p["custom_area_over_sram"] if custom else 1.0
    r_area_act = r_area_nm if custom and p["custom_scope_act"] >= 0.5 else 1.0
    r_area_cim = p["acim_area_over_sram"] if acim else p["dcim_area_over_sram"]
    a_bit = p["sram_area_um2_per_bit"]
    area = {
        "area_w": (bits["w_nm"] * r_area_nm + bits["w_cim"] * r_area_cim + bits["w_backing"] + bits["aux"]) * a_bit,
        "area_act": bits["act"] * r_area_act * a_bit,
        "area_pe": Rn * Cn * p["mac_area_um2"] if nm_ops else 0.0,
        "area_cim_logic": 0.0 if acim else macros * Rm * Cm * p["dcim_unit_area_um2"],
        "area_adc": (macros * math.ceil(Cm * math.ceil(BITS / p["acim_bits_per_cell"]) / p["adc_share"])
                     * p["adc_area_um2"]) if acim else 0.0,
    }
    logic_um2 = area["area_pe"] + area["area_cim_logic"] + area["area_adc"]
    # Logic (PE, CIM adder trees / ADCs) is power-gated outside its path's duty and then leaks `gated_logic_residual`
    # r x its active leakage. `cim_logic_gating` g: share of the CIM logic of the macros not computing that is also
    # gated during the CIM duty (0 = the whole CIM path's logic is on for the duty; 1 = only the one macro
    # computing, as the cells under banked retention), so the on share of the CIM logic during the duty is
    # 1 - g + g / M. Switching energy, wake time and power-switch area of that gating are not modelled. Duty is
    # not clamped here (a duty above 1 is not real time).
    g, r = p["cim_logic_gating"], p["gated_logic_residual"]
    ll = p["logic_leak_pw_per_um2"] * T * 1e-6  # uW per um2 while on
    on_share = (1.0 - g + g / macros) if macros else 0.0
    leak_logic_cim = (area["area_cim_logic"] + area["area_adc"]) * (r + (1.0 - r) * on_share * duty_cim) * ll
    leak["leak_logic"] = area["area_pe"] * (r + (1.0 - r) * duty_nm) * ll + leak_logic_cim
    a_cim_logic = area["area_cim_logic"] + area["area_adc"]
    logic_split = {  # uW: resident part (gated logic, r x all the logic area, all the time) and duty part
        "leak_logic_pe_res": area["area_pe"] * r * ll,
        "leak_logic_pe_duty": area["area_pe"] * (1.0 - r) * duty_nm * ll,
        "leak_logic_cim_res": a_cim_logic * r * ll,
        "leak_logic_cim_duty": a_cim_logic * (1.0 - r) * on_share * duty_cim * ll,
    }

    # entering + leaving retention once per wake, for every bank / macro that has a retention mode
    bank_bytes = 1024 * p["bank_kb"]

    def nbanks(nbytes):
        return math.ceil(nbytes / bank_bytes) if nbytes > 0 else 0

    banks = sum(nbanks(b) for b in (nm_w_bytes, act_bytes, cim_bias_bytes, (1 - f_res) * cim_w))
    switch_units = 0
    if p["nn_retention"] >= 0.5:
        switch_units = nbanks(cim_bias_bytes) + nbanks((1 - f_res) * cim_w)
        switch_units += 0 if custom else nbanks(nm_w_bytes)
        switch_units += 0 if (custom and p["custom_scope_act"] >= 0.5) else nbanks(act_bytes)
        switch_units += macros if p["cim_retention"] >= 0.5 else 0
    wakes = max(o.rate for o in wl.ops)
    d["dyn_switch"] = switch_units * wakes * p["retention_switch_nj"] * 1e3  # nJ -> pJ per second

    dyn = {k: v * 1e-6 for k, v in d.items()}  # pJ/s -> uW
    total = sum(dyn.values()) + sum(leak.values())
    if lean:
        return total
    storage = (leak["leak_w"] + leak["leak_backing"] + leak["leak_aux"] + leak["leak_act"]
               + dyn["dyn_wread"] + dyn["dyn_act"] + dyn["dyn_bias"] + dyn["dyn_reload"] + dyn["dyn_switch"])
    out = {
        "workload": wl.name, "mode": wl.mode, "form": form, "tech": tech,
        "decisions_per_s": wl.decisions_per_s, "macs_per_s": wl.macs_per_s,
        **dyn, **leak,
        "dyn_uw": sum(dyn.values()), "leak_uw": sum(leak.values()), "total_uw": total,
        "leak_logic_cim": leak_logic_cim, **logic_split,
        "storage_uw": storage, "storage_share": storage / total if total else 0.0,
        "leak_share": sum(leak.values()) / total if total else 0.0,
        "nj_per_decision": total / wl.decisions_per_s * 1e3 if wl.decisions_per_s else 0.0,  # uW/(1/s)=uJ
        "util_nm": useful_share(layer_rows, "nm"),
        "util_cim": useful_share(layer_rows, "cim"),
        "storage_util_cim": (cim_w / (macros * depth * Rm * Cm)) if macros else 0.0,
        "cim_planes": cim_planes, "cim_macros": macros, "cim_cells": cim_cells, "cim_unique_weights": cim_w,
        "plane_fill_overhead": (cim_planes * Rm * Cm / cim_w) if cim_w else 0.0,
        "macro_rounding": (full_macros * depth / cim_planes) if cim_planes else 0.0,
        "dw_maps": " ".join(r["map"] for r in layer_rows if r["kind"] == "dw"),
        "duty": duty, "duty_nm": duty_nm, "duty_cim": duty_cim, "realtime": duty <= 1.0 + 1e-12,
        "wakes_per_s": wakes, "retention_units": banks + macros, "switch_units": switch_units,
        "sram_bytes_per_s": sram_bits_s / BITS,
        "adc_bits_needed": adc_need, "adc_bits": p["adc_bits"] if acim else 0,
        "adc_lossy": acim and adc_need > p["adc_bits"],
        **{k: v / 1e6 for k, v in area.items()},
        "area_mm2": sum(area.values()) / 1e6, "logic_mm2": logic_um2 / 1e6,
        "stored_bits": sum(bits.values()),
        "layers": layer_rows,
    }
    return out


def useful_share(layer_rows, path):
    """MAC-weighted utilization of one path: sum(useful*rate) / sum(ops*R*C*rate)."""
    rows = [r for r in layer_rows if r["path"] == path]
    den = sum(r["ops"] * r["rows"] * r["cols"] * r["rate"] for r in rows)
    return sum(r["useful"] * r["rate"] for r in rows) / den if den else 0.0


def buffer_leak_uw(p, nbytes, retention=True, tech="hd"):
    """Leakage of the front end's pre-roll / MFCC buffers (uW). Same rule in every form and lever:
    compiled SRAM of cell type `tech`, banked retention, active only for the front end's duty
    (`frontend_duty`) and only in the bank being accessed. `retention=False`: no retention mode."""
    bits = BITS * nbytes
    if not bits:
        return 0.0
    act = active_leak_pw(p, tech)
    ret = (p["ull_leak_ret_pw_per_bit"] if tech == "ull" else p["sram_leak_ret_pw_per_bit"]) if retention else act
    s = min(1.0, BITS * 1024 * p["bank_kb"] / bits)
    l_buf = _mixed(ret, act, p["frontend_duty"] * s)
    return bits * l_buf * p["temp_leak_factor"] * 1e-6


def ip_breakdown(res, p, common_buffer_bytes, buffer_retention=True, buffer_tech="hd"):
    """IP boundary = NN core + form-independent front end and ring-buffer writes (`common_dyn_uw`, of which
    `common_storage_frac` is SRAM traffic) + leakage of the pre-roll/MFCC buffers (`buffer_leak_uw`).
    Returns total, storage part (NN-core storage + buffer leakage + front-end SRAM traffic) and share."""
    buf_leak = buffer_leak_uw(p, common_buffer_bytes, buffer_retention, buffer_tech)
    total = res["total_uw"] + p["common_dyn_uw"] + buf_leak
    storage = res["storage_uw"] + buf_leak + p["common_storage_frac"] * p["common_dyn_uw"]
    return {"ip_uw": total, "ip_storage_uw": storage, "ip_storage_share": storage / total,
            "ip_buffer_leak_uw": buf_leak}


def ip_total_uw(res, p, common_buffer_bytes):
    """NN core + front end + ring-buffer writes + buffer leakage (uW); see ip_breakdown."""
    return ip_breakdown(res, p, common_buffer_bytes)["ip_uw"]


# ---------------------------------------------------------------- break-even

def breakeven(delta, lo, hi, tol=1e-9, iters=200):
    """Root of delta(x) = 0 in [lo, hi] by bisection (delta monotone or at least sign-changing).
    Returns None when delta has the same sign at both ends."""
    f_lo, f_hi = delta(lo), delta(hi)
    if f_lo == 0:
        return lo
    if f_hi == 0:
        return hi
    if (f_lo > 0) == (f_hi > 0):
        return None
    a, b = lo, hi
    for _ in range(iters):
        mid = 0.5 * (a + b)
        f_mid = delta(mid)
        if (f_mid > 0) == (f_lo > 0):
            a, f_lo = mid, f_mid
        else:
            b = mid
        if b - a <= tol * max(1.0, abs(mid)):
            break
    return 0.5 * (a + b)


def util_breakeven(e_nm_per_mac, e_cim, idle_frac):
    """Plane utilization u* at which DCIM compute energy per useful MAC, e_cim * (a/u + 1 - a),
    equals the near-memory energy per useful MAC. None if DCIM loses even at u = 1."""
    den = e_nm_per_mac - (1 - idle_frac) * e_cim
    if den <= 0:
        return None
    return idle_frac * e_cim / den


# ---------------------------------------------------------------- search over the assumed ranges

def coord_search(f, space, start, sense=1, tol=1e-9, max_sweeps=50, pairs=()):
    """Coordinate search for the minimum (sense = 1) or maximum (sense = -1) of f over a grid.

    `space`: name -> candidate values (range ends, plus base / midpoints for chosen parameters);
    `start`: a full point (dict). Parameters are swept in the order of `space`; each moves to its
    best candidate value when that improves the objective, until a whole sweep moves nothing. Then
    every pair of names in `pairs` is tried jointly (all value combinations); an improving pair move
    is taken and the single sweeps resume. `f(point)` returns a number, or None for a point that is
    not admissible (e.g. not real time). A local search: the value found bounds the true extreme from
    inside, it is not a proven extreme. Returns (point, value or None, distinct points evaluated)."""
    names = list(space)
    cache = {}

    def val(y):
        k = tuple(y[n] for n in names)
        if k not in cache:
            cache[k] = f(y)
        return cache[k]

    def better(fy, cur):
        return fy is not None and sense * fy < cur - tol * max(1.0, abs(cur) if cur != math.inf else 1.0)

    x = dict(start)
    v0 = val(x)
    cur = math.inf if v0 is None else sense * v0
    for _ in range(max_sweeps):
        moved = False
        for n in names:
            best_v, best = x[n], cur
            for v in space[n]:
                if v != x[n]:
                    fy = val({**x, n: v})
                    if better(fy, best):
                        best_v, best = v, sense * fy
            if best_v != x[n]:
                x[n], cur, moved = best_v, best, True
        if moved:
            continue
        best_move, best = None, cur
        for n1, n2 in pairs:
            for v1 in space[n1]:
                for v2 in space[n2]:
                    if v1 != x[n1] and v2 != x[n2]:
                        fy = val({**x, n1: v1, n2: v2})
                        if better(fy, best):
                            best_move, best = {n1: v1, n2: v2}, sense * fy
        if best_move is None:
            break
        x.update(best_move)
        cur = best
    return x, (None if cur == math.inf else sense * cur), len(cache)


def min_flip_set(f, point, base, order, flipped):
    """Reduce a point where a comparison is flipped to a 1-minimal set of parameters off base.

    Parameters are taken in `order` (e.g. least influential first); each is set back to its base
    value and the revert is kept while `flipped(f(point))` still holds (a point where f is None is
    not flipped). Passes repeat until none can be reverted, so every parameter left is needed on its
    own. Returns (reduced point, names still off base in `order`)."""
    x = dict(point)
    changed = True
    while changed:
        changed = False
        for n in order:
            if x[n] == base[n]:
                continue
            y = {**x, n: base[n]}
            fy = f(y)
            if fy is not None and flipped(fy):
                x, changed = y, True
    return x, [n for n in order if x[n] != base[n]]
