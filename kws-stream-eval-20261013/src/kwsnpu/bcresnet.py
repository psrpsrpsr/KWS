"""BC-ResNet integer bundle (format ``hw_qat_integer_bundle``): loader, bit-exact integer
reference, and per-node workload, storage, numeric-width and streaming counts.

Layout is NCHW with H = frequency and W = time (input [N, 1, 40, 101]); shapes below drop N
and read (C, F, T). Counts are per one-window inference unless a name says per frame.

Numeric contract ``bcresnet_w8a8_fpga_asic_v1`` (bundle metadata). ``run_integer`` with its
default options reproduces the golden node captures bit for bit with:

- conv2d:     y = sat8(relu?(rne(acc * m[c], s[c]))), acc = sum(x * w) + bias
- ssn_conv2d: y = sat8(rne(acc * m[c, g] + offset[c, g], s[c, g])); g is the frequency
              sub-band (F / frequency_groups rows each)
- avg_pool2d: y = sat8(rne(sum * m, s)); the divisor is folded into m and s
- lut:        y = table[x + 128]
- add:        y = sat8(relu?(rne(sum_i x_i * (m_i << (S - s_i)), S))), S = max_i s_i: one
              rounding after aligning every input to the largest shift; a C x 1 x T input
              broadcasts over frequency

rne(p, s) is p / 2**s rounded to nearest, ties to even; sat8 clamps to [-128, 127].
"""
import hashlib
import json
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

from . import npu
from .model import Layer

CONV_OPS = ("conv2d", "ssn_conv2d")
ELEMENTWISE_OPS = ("add", "lut")
HW_KINDS = ("weight", "bias", "multiplier", "shift", "offset", "table")  # tensors an integer datapath loads
MAC_GROUPS = ("head", "transition", "spatial_ssn", "temporal", "pointwise", "classifier")


@dataclass
class Bundle:
    root: Path | None
    manifest: dict
    tensors: dict                                  # name -> manifest entry
    arrays: dict = field(default_factory=dict)     # in-memory tensors (tests), name -> array

    @property
    def nodes(self):
        return self.manifest["graph"]["nodes"]

    @property
    def input_name(self):
        return self.manifest["graph"]["input_names"][0]

    @property
    def output_names(self):
        return tuple(self.manifest["graph"]["output_names"])

    @property
    def input_shape(self):
        """(C, F, T) of the network input."""
        return tuple(self.manifest["metadata"]["model"]["input"]["shape"][1:])

    def names(self):
        return list(self.tensors) + [k for k in self.arrays if k not in self.tensors]

    def load(self, name):
        if name in self.arrays:
            return np.asarray(self.arrays[name])
        t = self.tensors[name]
        raw = (self.root / t["file"]).read_bytes()
        return np.frombuffer(raw, dtype=t["dtype"]).reshape(t["shape"])

    def ref(self, obj):
        """Tensor named by a spec reference {"tensor": name}."""
        return self.load(obj["tensor"])

    def nbytes(self, name):
        return self.tensors[name]["nbytes"] if name in self.tensors else int(np.asarray(self.arrays[name]).nbytes)


def load_bundle(root, verify=True):
    """Read <root>/manifest.json; with verify, check every tensor file's size and sha256."""
    root = Path(root)
    manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
    tensors = {t["name"]: t for t in manifest["tensors"]}
    if verify:
        bad = []
        for t in manifest["tensors"]:
            raw = (root / t["file"]).read_bytes()
            if len(raw) != t["nbytes"] or hashlib.sha256(raw).hexdigest() != t["sha256"]:
                bad.append(t["name"])
        if bad:
            raise ValueError(f"{len(bad)} tensors fail the size/sha256 check, first: {bad[0]}")
    return Bundle(root, manifest, tensors)


# ---------------------------------------------------------------- integer arithmetic

def rne_int(p, s):
    """p / 2**s rounded to nearest, ties to even (Python ints, s >= 0)."""
    two = 1 << s
    q, r = divmod(p, two)
    if 2 * r > two or (2 * r == two and q % 2 == 1):
        q += 1
    return q


ROUNDINGS = ("rne", "half_up", "half_away")   # tie p / 2**s = q + 1/2 goes to even q / q + 1 / away from zero


def _check_rounding(rounding):
    if rounding not in ROUNDINGS:
        raise ValueError(f"rounding {rounding!r}, expected one of {ROUNDINGS}")


def _tie_up(q, p, rounding):
    """Whether a tie p / 2**s = q + 1/2 (q = floor) rounds up to q + 1; element-wise for arrays."""
    if rounding == "rne":
        return q % 2 == 1
    if rounding == "half_up":
        return np.ones(np.shape(q), dtype=bool)
    return p > 0


def round_int(p, s, rounding="rne"):
    """p / 2**s rounded to nearest (Python ints, s >= 0); a tie goes to even (rne, the contract), up (half_up:
    Ethos-U55 natural rounding, the single-rounding builds of TFLite and CMSIS-NN) or away from zero (half_away)."""
    _check_rounding(rounding)
    two = 1 << s
    q, r = divmod(p, two)
    if 2 * r > two or (2 * r == two and _tie_up(q, p, rounding)):
        q += 1
    return q


def rshift_round(p, s, rounding="rne"):
    """Element-wise round_int for integers or arrays (s broadcasts against p)."""
    _check_rounding(rounding)
    if np.ndim(p) == 0 and np.ndim(s) == 0:
        return round_int(int(p), int(s), rounding)
    p = np.asarray(p, dtype=object)
    shape = np.broadcast_shapes(p.shape, np.shape(s))
    p = np.broadcast_to(p, shape)
    two = np.broadcast_to(np.frompyfunc(lambda k: 1 << int(k), 1, 1)(np.asarray(s, dtype=object)), shape)
    q = p // two
    r = p - q * two
    up = (2 * r > two) | ((2 * r == two) & _tie_up(q, p, rounding))
    return q + up.astype(object)


def rshift_rne(p, s):
    """Element-wise rne_int for integers or arrays (s broadcasts against p)."""
    return rshift_round(p, s)


def div_rne(a, b):
    """a / b rounded to nearest, ties to even (Python ints, b != 0)."""
    if b < 0:
        a, b = -a, -b
    q, r = divmod(a, b)
    if 2 * r > b or (2 * r == b and q % 2 == 1):
        q += 1
    return q


def sat8(x):
    return np.clip(np.asarray(x, dtype=object).astype(np.int64), -128, 127)


def signed_bits(lo, hi):
    """Smallest n with -2**(n-1) <= lo and hi <= 2**(n-1) - 1."""
    lo, hi = int(lo), int(hi)
    n = 1
    while lo < -(1 << (n - 1)) or hi > (1 << (n - 1)) - 1:
        n += 1
    return n


def unsigned_bits(hi):
    return max(1, int(hi).bit_length())


def narrow_multiplier(m, s, bits):
    """Round multiplier m to a signed `bits`-bit integer: returns (m', s', k) with m' = rne(m / 2**k)
    and s' = s - k, so m' / 2**s' approximates m / 2**s."""
    m, s = int(m), int(s)
    k = max(0, abs(m).bit_length() - (bits - 1))
    while True:
        m2 = rne_int(m, k)
        if -(1 << (bits - 1)) <= m2 <= (1 << (bits - 1)) - 1:
            return m2, s - k, k
        k += 1


def conv_out_dim(size, kernel, stride, pad, dilation):
    """Output length along one axis with `pad` zeros on each side."""
    return (size + 2 * pad - dilation * (kernel - 1) - 1) // stride + 1


def conv_acc(x, w, bias, stride, pad, dilation, groups):
    """int64 accumulator of a grouped 2-D convolution, x [N, C, F, T], w [O, C/groups, KF, KT]."""
    n, c, f, t = x.shape
    o, cg, kf, kt = w.shape
    of = conv_out_dim(f, kf, stride[0], pad[0], dilation[0])
    ot = conv_out_dim(t, kt, stride[1], pad[1], dilation[1])
    xp = np.pad(np.asarray(x, dtype=np.int64), ((0, 0), (0, 0), (pad[0], pad[0]), (pad[1], pad[1])))
    acc = np.zeros((n, o, of, ot), dtype=np.int64)
    per_group = o // groups
    for oc in range(o):
        base = (oc // per_group) * cg
        for ic in range(cg):
            for i in range(kf):
                for j in range(kt):
                    wv = int(w[oc, ic, i, j])
                    if wv:
                        fi, tj = i * dilation[0], j * dilation[1]
                        acc[:, oc] += wv * xp[:, base + ic, fi:fi + stride[0] * of:stride[0],
                                              tj:tj + stride[1] * ot:stride[1]]
    return acc + np.asarray(bias, dtype=np.int64).reshape(1, -1, 1, 1)


def pool_sum(x, kernel, stride):
    n, c, f, t = x.shape
    of, ot = (f - kernel[0]) // stride[0] + 1, (t - kernel[1]) // stride[1] + 1
    acc = np.zeros((n, c, of, ot), dtype=np.int64)
    for i in range(kernel[0]):
        for j in range(kernel[1]):
            acc += x[:, :, i:i + stride[0] * of:stride[0], j:j + stride[1] * ot:stride[1]]
    return acc


# ---------------------------------------------------------------- reference run

def _requant_arrays(bundle, spec_m, spec_s, mult_bits):
    """Multiplier and shift arrays (int64 / object), optionally narrowed; also the per-entry k."""
    m = np.asarray(bundle.ref(spec_m), dtype=np.int64)
    s = np.asarray(bundle.ref(spec_s), dtype=np.int64)
    if mult_bits is None:
        return m, s, np.zeros(m.shape, dtype=np.int64)
    out = [narrow_multiplier(a, b, mult_bits) for a, b in zip(m.ravel(), s.ravel())]
    shape = m.shape
    return (np.array([o[0] for o in out], dtype=np.int64).reshape(shape),
            np.array([o[1] for o in out], dtype=np.int64).reshape(shape),
            np.array([o[2] for o in out], dtype=np.int64).reshape(shape))


def run_integer(bundle, x, add_rounding="joint", mult_bits=None, ssn_offset="product", feed=None, rounding="rne",
                acc_fn=None, in_fn=None):
    """Run the graph on int8 input x [N, 1, F, T].

    Defaults follow the numeric contract. Options for sensitivity experiments (not part of the contract):
      add_rounding="separate"   round every add input at its own shift, then sum
      mult_bits=B               every requant multiplier rounded to a signed B-bit integer (shift reduced
                                to match; SSN offsets rounded by the same power of two)
      ssn_offset="accumulator"  SSN offset folded into the accumulator as div_rne(offset, m)
      rounding="half_up"        tie rule of every requant shift (ROUNDINGS; still one rounding per requant)
      feed={name: array}        take these tensors as node inputs instead of computed ones
                                (feed the golden captures to measure each node's local error)
      acc_fn(node, x)           computes the int64 accumulator (bias included) of a conv or SSN node in place
                                of conv_acc, e.g. a mapping program on a macro (mapexec.acc_fn)
      in_fn(node, ins)          returns the input arrays a node computes on in place of ins (after feed), e.g. the
                                frames a ring keeps at fewer bits (stateprec.hooks)
    Returns (outputs by tensor name, observed accumulator (min, max) by conv/SSN/pool node name).
    """
    _check_rounding(rounding)
    vals = {bundle.input_name: np.asarray(x, dtype=np.int64)}
    feed = feed or {}
    acc_range = {}
    for node in bundle.nodes:
        spec, op, name = node["spec"], node["op"], node["name"]
        ins = [np.asarray(feed[k], dtype=np.int64) if k in feed else vals[k] for k in node["inputs"]]
        if in_fn is not None:
            ins = in_fn(node, ins)
        if op in CONV_OPS:
            if acc_fn is not None:
                acc = np.asarray(acc_fn(node, ins[0]), dtype=np.int64)
            else:
                acc = conv_acc(ins[0], bundle.ref(spec["weight"]), bundle.ref(spec["bias"]),
                               spec["stride"], spec["padding"], spec["dilation"], spec["groups"])
            acc_range[name] = (int(acc.min()), int(acc.max()))
            if op == "conv2d":
                m, s, _ = _requant_arrays(bundle, spec["requant"]["multiplier"], spec["requant"]["shift"], mult_bits)
                y = rshift_round(acc.astype(object) * m.reshape(1, -1, 1, 1).astype(object), s.reshape(1, -1, 1, 1),
                                 rounding)
            else:
                m, s, k = _requant_arrays(bundle, spec["multiplier"], spec["shift"], mult_bits)
                off = bundle.ref(spec["offset"])
                if acc.shape[2] % spec["frequency_groups"]:
                    raise ValueError(f"{name}: {acc.shape[2]} frequency rows in {spec['frequency_groups']} bands")
                band = acc.shape[2] // spec["frequency_groups"]
                y = np.zeros(acc.shape, dtype=object)
                for g in range(spec["frequency_groups"]):
                    a = acc[:, :, g * band:(g + 1) * band, :].astype(object)
                    mg = [int(v) for v in m[:, g]]
                    og = [rne_int(int(o), int(kk)) for o, kk in zip(off[:, g], k[:, g])]
                    if ssn_offset == "accumulator":
                        b = np.array([div_rne(o, mm) for o, mm in zip(og, mg)], dtype=object).reshape(1, -1, 1, 1)
                        p = (a + b) * np.array(mg, dtype=object).reshape(1, -1, 1, 1)
                    else:
                        p = a * np.array(mg, dtype=object).reshape(1, -1, 1, 1) + np.array(og, dtype=object).reshape(1, -1, 1, 1)
                    y[:, :, g * band:(g + 1) * band, :] = rshift_round(p, s[:, g].reshape(1, -1, 1, 1), rounding)
            if spec.get("relu"):
                y = np.maximum(y, 0)
            y = sat8(y)
        elif op == "avg_pool2d":
            acc = pool_sum(ins[0], spec["kernel_size"], spec["stride"])
            acc_range[name] = (int(acc.min()), int(acc.max()))
            m, s, _ = _requant_arrays(bundle, spec["requant"]["multiplier"], spec["requant"]["shift"], mult_bits)
            y = sat8(rshift_round(acc.astype(object) * int(m), int(s), rounding))
        elif op == "lut":
            y = bundle.ref(spec["table"]).astype(np.int64)[ins[0] + 128]
        elif op == "add":
            rq = []
            for r in spec["requants"]:
                m, s, _ = _requant_arrays(bundle, r["multiplier"], r["shift"], mult_bits)
                rq.append((int(m), int(s)))
            shape = np.broadcast_shapes(*[a.shape for a in ins])
            if add_rounding == "separate":
                y = sum(rshift_round(np.broadcast_to(a, shape).astype(object) * mm, ss, rounding)
                        for a, (mm, ss) in zip(ins, rq))
            else:
                big = max(ss for _, ss in rq)
                p = sum(np.broadcast_to(a, shape).astype(object) * (mm << (big - ss)) for a, (mm, ss) in zip(ins, rq))
                y = rshift_round(p, big, rounding)
            if spec.get("relu"):
                y = np.maximum(y, 0)
            y = sat8(y)
        else:
            raise NotImplementedError(op)
        vals[name] = y
    return vals, acc_range


def compare_golden(bundle, golden, local=False, **options):
    """Run the reference on the golden input and compare with every golden node capture.

    local=True feeds each node the golden captures of its inputs (per-node error only);
    otherwise errors propagate end to end. Returns dict(nodes=[...], predictions, golden_predictions, labels).
    """
    meta = golden.manifest["metadata"]
    x = golden.load(meta["input_tensor"])
    caps = meta["node_captures"]
    feed = {c["node"]: golden.load(c["tensor"]) for c in caps} if local else None
    if feed is not None:
        feed[bundle.input_name] = x
    vals, _ = run_integer(bundle, x, feed=feed, **options)
    rows = []
    for c in caps:
        ref = golden.load(c["tensor"]).astype(np.int64)
        diff = np.abs(np.asarray(vals[c["node"]]).reshape(ref.shape) - ref)
        rows.append(dict(index=c["index"], node=c["node"], op=c["op"], elements=int(ref.size),
                         mismatches=int((diff > 0).sum()), max_abs_diff=int(diff.max())))
    out = bundle.output_names[0]
    logits = np.asarray(vals[out]).reshape(x.shape[0], -1)
    return dict(nodes=rows, predictions=logits.argmax(1).tolist(),
                golden_predictions=golden.load("predictions").astype(np.int64).tolist(),
                labels=golden.load(meta["labels_tensor"]).astype(np.int64).tolist())


# ---------------------------------------------------------------- graph structure

def node_group(name):
    """transition / spatial_ssn / ... for stage nodes, else the node name (head, classifier_*, logits)."""
    return name.rsplit(".", 1)[1] if name.startswith("stages.") else name


def mac_group(name):
    g = node_group(name)
    return "classifier" if g.startswith("classifier") or g == "logits" else g


def node_stage(name):
    if name.startswith("stages."):
        return "s" + name.split(".")[1]
    return "head" if name == "head" else "classifier"


def infer_shapes(bundle):
    """(C, F, T) of the input and of every node output."""
    shapes = {bundle.input_name: tuple(bundle.input_shape)}
    for node in bundle.nodes:
        spec, op = node["spec"], node["op"]
        ins = [shapes[k] for k in node["inputs"]]
        if op in CONV_OPS:
            c, f, t = ins[0]
            o, cg, kf, kt = bundle.ref(spec["weight"]).shape
            if cg * spec["groups"] != c:
                raise ValueError(f"{node['name']}: {c} input channels, weight expects {cg} x {spec['groups']}")
            out = (o, conv_out_dim(f, kf, spec["stride"][0], spec["padding"][0], spec["dilation"][0]),
                   conv_out_dim(t, kt, spec["stride"][1], spec["padding"][1], spec["dilation"][1]))
        elif op == "avg_pool2d":
            if any(spec["padding"]):
                raise NotImplementedError("padded pooling")
            (kf, kt), (sf, st) = spec["kernel_size"], spec["stride"]
            c, f, t = ins[0]
            out = (c, (f - kf) // sf + 1, (t - kt) // st + 1)
        elif op == "lut":
            out = ins[0]
        elif op == "add":
            out = tuple(np.broadcast_shapes(*ins))
        else:
            raise NotImplementedError(op)
        shapes[node["name"]] = tuple(int(v) for v in out)
    return shapes


def consumers(bundle):
    """tensor name -> list of nodes that read it."""
    out = {}
    for node in bundle.nodes:
        for k in node["inputs"]:
            out.setdefault(k, []).append(node)
    return out


def time_context(bundle, node):
    """(left, right) input frames one output frame of this node depends on; None for a pool over more than
    one frame (in this graph only the global classifier pool, which makes the decision-level feature)."""
    spec, op = node["spec"], node["op"]
    if op in CONV_OPS:
        kt = bundle.ref(spec["weight"]).shape[3]
        if spec["stride"][1] != 1:
            raise NotImplementedError("time stride")
        d, p = spec["dilation"][1], spec["padding"][1]
        return p, d * (kt - 1) - p
    if op == "avg_pool2d":
        return (0, 0) if spec["kernel_size"][1] == 1 else None
    return 0, 0


def cumulative_context(bundle):
    """Cumulative (left, right) context in input frames of every frame-level tensor (max over paths);
    None for tensors at or after a multi-frame pool."""
    ctx = {bundle.input_name: (0, 0)}
    for node in bundle.nodes:
        ins = [ctx[k] for k in node["inputs"]]
        own = time_context(bundle, node)
        if own is None or any(c is None for c in ins):
            ctx[node["name"]] = None
        else:
            ctx[node["name"]] = (max(c[0] for c in ins) + own[0], max(c[1] for c in ins) + own[1])
    return ctx


def is_zero_padded_in_time(bundle, node):
    return node["op"] in CONV_OPS and node["spec"]["padding"][1] > 0


# ---------------------------------------------------------------- per-node counts

def tensor_kind(name):
    """weight / bias / multiplier / shift / offset / table for integer tensors, "scale" for float64 scales."""
    leaf = name.rsplit(".", 1)[-1]
    return leaf if leaf in HW_KINDS or leaf == "scale" else None


def owner_index(name):
    """Node index encoded in a tensor name "graph.nodes.<i>.spec....", else None."""
    parts = name.split(".")
    return int(parts[2]) if len(parts) > 2 and parts[:2] == ["graph", "nodes"] else None


def zero_weight_channels(bundle):
    """{node name: output channels whose weights are all zero} for conv and SSN nodes (only nonempty)."""
    out = {}
    for node in bundle.nodes:
        if node["op"] in CONV_OPS:
            w = bundle.ref(node["spec"]["weight"])
            dead = [int(c) for c in np.flatnonzero(~w.reshape(w.shape[0], -1).any(axis=1))]
            if dead:
                out[node["name"]] = dead
    return out


def node_rows(bundle):
    """One dict per node: shapes, MACs, parameters, exported bytes by kind, element-wise op counts, activation
    bytes read and written (int8, whole tensors), own and cumulative time context."""
    shapes = infer_shapes(bundle)
    ctx = cumulative_context(bundle)
    dead = zero_weight_channels(bundle)
    by_owner = {}
    for tname in bundle.names():
        i, kind = owner_index(tname), tensor_kind(tname)
        if i is not None and kind is not None:
            by_owner.setdefault(i, {}).setdefault(kind, 0)
            by_owner[i][kind] += bundle.nbytes(tname)
    rows = []
    for i, node in enumerate(bundle.nodes):
        spec, op, name = node["spec"], node["op"], node["name"]
        c, f, t = shapes[name]
        out_elems = c * f * t
        row = dict(index=i, name=name, op=op, stage=node_stage(name), group=node_group(name),
                   inputs=len(node["inputs"]), in_shape="x".join(map(str, shapes[node["inputs"][0]])),
                   out_shape=f"{c}x{f}x{t}", kernel="", stride="", dilation="", groups="",
                   macs=0, weights=0, zero_weights=0, bias=0, nonzero_bias=0,
                   zero_channels=len(dead.get(name, [])), out_elems=out_elems, requant_ops=0, lut_ops=0,
                   act_in_bytes=sum(int(np.prod(shapes[k])) for k in node["inputs"]), act_out_bytes=out_elems)
        for kind in HW_KINDS + ("scale",):
            row[f"{kind}_bytes"] = by_owner.get(i, {}).get(kind, 0)
        if op in CONV_OPS:
            w = bundle.ref(spec["weight"])
            b = bundle.ref(spec["bias"])
            o, cg, kf, kt = w.shape
            row.update(kernel=f"{kf}x{kt}", stride="x".join(map(str, spec["stride"])),
                       dilation="x".join(map(str, spec["dilation"])), groups=spec["groups"],
                       macs=out_elems * cg * kf * kt, weights=int(w.size), zero_weights=int((w == 0).sum()),
                       bias=int(b.size), nonzero_bias=int(np.count_nonzero(b)), requant_ops=out_elems)
        elif op == "avg_pool2d":
            row.update(kernel="x".join(map(str, spec["kernel_size"])), stride="x".join(map(str, spec["stride"])),
                       requant_ops=out_elems)
        elif op == "add":
            # one multiply per stored input element (a broadcast input's product is reused across F)
            row["requant_ops"] = row["act_in_bytes"]
        elif op == "lut":
            row["lut_ops"] = out_elems
        own = time_context(bundle, node)
        row["t_left"], row["t_right"] = own if own is not None else ("", "")
        row["lookahead"] = ctx[name][1] if ctx[name] is not None else ""
        rows.append(row)
    return rows


def group_totals(rows, key="macs"):
    out = {g: 0 for g in MAC_GROUPS}
    for r in rows:
        g = mac_group(r["name"])
        if g in out:
            out[g] += r[key]
    return out


# ---------------------------------------------------------------- storage

def param_image(bundle, drop_rows=None, drop_cols=None):
    """Integer tensors an integer datapath loads, by kind: element count, exported bytes, value range, the
    smallest width that holds every value exactly (signed, shift unsigned) and the byte-aligned and bit-packed
    sizes at that width. drop_rows: {node name: output channels} whose weight rows and bias / multiplier /
    shift / offset entries are left out; drop_cols: {node name: input channels} whose weight columns are left
    out (channels removed by exact pruning, see pruning_masks)."""
    index = {n["name"]: i for i, n in enumerate(bundle.nodes)}
    rows = {index[k]: set(v) for k, v in (drop_rows or {}).items()}
    cols = {index[k]: set(v) for k, v in (drop_cols or {}).items()}
    vals = {k: [] for k in HW_KINDS}
    exported = {k: 0 for k in HW_KINDS}
    for tname in bundle.names():
        kind, i = tensor_kind(tname), owner_index(tname)
        if kind not in HW_KINDS:
            continue
        a = np.asarray(bundle.load(tname))
        exported[kind] += bundle.nbytes(tname)
        node = bundle.nodes[i] if i is not None else None
        if node is not None and node["op"] in CONV_OPS:
            o = bundle.ref(node["spec"]["weight"]).shape[0]
            if i in rows and a.ndim >= 1 and a.shape[0] == o:
                a = a[[c for c in range(o) if c not in rows[i]]]
            if i in cols and kind == "weight":
                a = a[:, [c for c in range(a.shape[1]) if c not in cols[i]]]
        vals[kind].extend(int(v) for v in a.ravel())
    out = {}
    for kind in HW_KINDS:
        v = vals[kind]
        lo, hi = (min(v), max(v)) if v else (0, 0)
        bits = unsigned_bits(hi) if kind == "shift" and lo >= 0 else (8 if kind in ("weight", "table") else signed_bits(lo, hi))
        out[kind] = dict(count=len(v), exported_bytes=exported[kind], min=lo, max=hi, bits=bits,
                         aligned_bytes=len(v) * ((bits + 7) // 8), packed_bytes=(len(v) * bits + 7) // 8)
    return out


def window_liveness(bundle, in_place=False, size_override=None):
    """Peak bytes of int8 activation tensors held at once when nodes run in graph order and every tensor is
    kept whole from production to its last consumer (the network input counts until the first layer is done).
    in_place: an element-wise node (add, lut) writes over an input of its own shape whose last use it is.
    size_override: {tensor name: bytes}. Returns (peak bytes, node at the peak)."""
    shapes = infer_shapes(bundle)
    size = {k: int(np.prod(v)) for k, v in shapes.items()}
    size.update(size_override or {})
    last = {}
    for i, node in enumerate(bundle.nodes):
        for k in node["inputs"]:
            last[k] = i
    keep = set(bundle.output_names)
    live, peak, at = {bundle.input_name}, 0, None
    for i, node in enumerate(bundle.nodes):
        name = node["name"]
        reuse = in_place and node["op"] in ELEMENTWISE_OPS and any(
            last[k] == i and shapes[k] == shapes[name] for k in node["inputs"])
        held = sum(size[k] for k in live) + (0 if reuse else size[name])
        if held > peak:
            peak, at = held, name
        live.add(name)
        live = {k for k in live if k in keep or last.get(k, -1) > i}
    return peak, at


# ---------------------------------------------------------------- streaming

def frame_level_nodes(bundle):
    ctx = cumulative_context(bundle)
    return [n for n in bundle.nodes if ctx[n["name"]] is not None]


def streaming_buffers(bundle, causal=False):
    """State a frame-by-frame execution keeps between frames (int8 bytes), one dict per buffer:
    line   - a conv with a time kernel keeps dilation * (KT - 1) past frames of its input
    delay  - an add input whose cumulative look-ahead is shorter than the add output's is delayed by the
             difference (none when causal: every node then has right context 0)
    window - a pool over KT > 1 frames keeps its last KT input frames (running sum updated per frame)"""
    shapes = infer_shapes(bundle)
    ctx = cumulative_context(bundle)
    out = []
    for node in bundle.nodes:
        spec, op, name = node["spec"], node["op"], node["name"]
        src = node["inputs"][0]
        c, f, _ = shapes[src]
        if op in CONV_OPS:
            kt = bundle.ref(spec["weight"]).shape[3]
            frames = spec["dilation"][1] * (kt - 1)
            if frames:
                out.append(dict(node=name, kind="line", tensor=src, frames=frames, bytes_per_frame=c * f,
                                bytes=frames * c * f))
        elif op == "avg_pool2d" and spec["kernel_size"][1] > 1:
            frames = spec["kernel_size"][1]
            out.append(dict(node=name, kind="window", tensor=src, frames=frames, bytes_per_frame=c * f,
                            bytes=frames * c * f))
        elif op == "add" and not causal and ctx[name] is not None:
            for k in node["inputs"]:
                d = ctx[name][1] - ctx[k][1]
                if d:
                    ck, fk, _ = shapes[k]
                    out.append(dict(node=name, kind="delay", tensor=k, frames=d, bytes_per_frame=ck * fk,
                                    bytes=d * ck * fk))
    return out


def per_frame_macs(bundle, rows=None):
    """(MAC per new frame over the frame-level nodes, MAC per decision after the window pool)."""
    rows = rows or node_rows(bundle)
    ctx = cumulative_context(bundle)
    shapes = infer_shapes(bundle)
    frame, decision = 0, 0
    for r in rows:
        if ctx[r["name"]] is not None:
            t = shapes[r["name"]][2]
            if r["macs"] % t:
                raise ValueError(f"{r['name']}: MACs not a multiple of T")
            frame += r["macs"] // t
        else:
            decision += r["macs"]
    return frame, decision


def exact_reuse(bundle, hop, rows=None):
    """Window mode with consecutive windows `hop` frames apart, reusing only output frames that no window-edge
    zero padding can reach in either window (bit-exact with recomputing the whole window).
    A frame-level node output with cumulative context (L, R) over T frames keeps max(0, T - L - R - hop) frames.
    Returns (MAC per decision, bytes of reusable frames kept between windows): every reusable frame of every
    tensor, an upper bound on the state; reuse_schedule gives the state the reuse needs."""
    rows = rows or node_rows(bundle)
    ctx = cumulative_context(bundle)
    shapes = infer_shapes(bundle)
    macs, kept = 0, 0
    for r in rows:
        cx = ctx[r["name"]]
        if cx is None:
            macs += r["macs"]
            continue
        c, f, t = shapes[r["name"]]
        keep = max(0, t - cx[0] - cx[1] - hop)
        macs += r["macs"] // t * (t - keep)
        kept += c * f * keep
    return macs, kept


def time_taps(bundle, node):
    """Frame offsets j at which output frame o of a node reads frame o + j of its inputs (a frame outside the window
    is zero padding): d * i - p for tap i of a conv, [0] for add, lut and a single-frame pool; None for a pool over
    more than one frame, which reads every frame."""
    spec, op = node["spec"], node["op"]
    if op in CONV_OPS:
        kt = bundle.ref(spec["weight"]).shape[3]
        if spec["stride"][1] != 1:
            raise NotImplementedError("time stride")
        d, p = spec["dilation"][1], spec["padding"][1]
        return [d * i - p for i in range(kt)]
    if op == "avg_pool2d":
        return [0] if spec["kernel_size"][1] == 1 else None
    return [0]


REUSE_POLICIES = ("hold", "recompute")


def reuse_schedule(bundle, hop, policy="hold", rows=None):
    """Bit-exact reuse between windows `hop` frames apart and the state it needs between windows. Frame q of a
    frame-level tensor with cumulative context (L, R) over T frames is reusable (equal to frame q + hop of the
    previous window) for L <= q <= T - 1 - R - hop, the frames exact_reuse counts.

    policy "hold":      no reusable frame is recomputed. A tensor holds the reusable frames that a recomputed frame
                        of a reader reads (time_taps), in this window or, hop frames further left per window, in a
                        later one. MACs equal exact_reuse, and no schedule that recomputes no reusable frame holds
                        fewer frames.
    policy "recompute": a tensor holds only reusable frames that the previous window computed (q > T - 1 - R - 2 hop)
                        and a reader reads; a reusable frame that is read and not held is recomputed, with what it
                        reads in turn (closure towards the input).
    In both, a reader that is a pool over more than one frame reads every frame and its input's reusable frames are
    held. The network input is the window buffer every mode keeps and is not counted.
    Returns dict(macs, state_bytes, tensors={name: dict(frames, reusable, computed, held, bytes_per_frame, bytes)})
    over the frame-level node outputs, with frame indices in the window for reusable, computed and held."""
    if policy not in REUSE_POLICIES:
        raise ValueError(f"policy {policy!r}, expected one of {REUSE_POLICIES}")
    rows = rows or node_rows(bundle)
    shapes = infer_shapes(bundle)
    ctx = cumulative_context(bundle)
    readers = consumers(bundle)
    order = [n["name"] for n in bundle.nodes if ctx[n["name"]] is not None]
    info = {}
    for k in reversed(order):                     # readers first: a reader's computed frames decide what k serves
        (left, right), (c, f, t) = ctx[k], shapes[k]
        reuse = set(range(left, t - right - hop))
        computed = set(range(t)) - reuse
        read, every = set(), False
        for r in readers.get(k, []):
            taps = time_taps(bundle, r)
            if taps is None or ctx[r["name"]] is None:
                every = True
                continue
            read |= {o + j for o in info[r["name"]]["computed"] for j in taps} & reuse
        if every:
            held = set(reuse)
        elif policy == "hold":
            held = {q for q in reuse if any(q - j * hop in read for j in range((q - left) // hop + 1))}
        else:
            held = {q for q in read if q > t - 1 - right - 2 * hop}
            computed |= read - held
        info[k] = dict(frames=t, reusable=sorted(reuse), computed=sorted(computed), held=sorted(held),
                       bytes_per_frame=c * f, bytes=c * f * len(held))
    macs = 0
    for r in rows:
        k = r["name"]
        macs += r["macs"] if k not in info else r["macs"] // info[k]["frames"] * len(info[k]["computed"])
    return dict(macs=macs, state_bytes=sum(v["bytes"] for v in info.values()),
                tensors={k: info[k] for k in order})


# ---------------------------------------------------------------- worst-case integer ranges

def _monotone_range(f, lo, hi):
    a, b = f(lo), f(hi)
    return min(a, b), max(a, b)


def value_bounds(bundle):
    """Worst-case integer ranges over every int8 network input, by interval arithmetic on the exported
    integers (zero padding included wherever a conv pads). Per tensor: per-channel lo, hi. Per conv/SSN/pool/add
    node also: per-channel accumulator range (acc_lo, acc_hi; the aligned sum for add) and fixed-point product
    range before the final shift (prod_lo, prod_hi), and the output range after relu before the int8 clamp
    (raw_lo, raw_hi; outside [-128, 127] where saturation is possible)."""
    shapes = infer_shapes(bundle)
    c0 = bundle.input_shape[0]
    rng = {bundle.input_name: dict(lo=[-128] * c0, hi=[127] * c0)}
    for node in bundle.nodes:
        spec, op, name = node["spec"], node["op"], node["name"]
        src = [rng[k] for k in node["inputs"]]
        relu = bool(spec.get("relu"))

        def pre(v):
            return max(v, 0) if relu else v

        def sat(r):
            return tuple(min(max(v, -128), 127) for v in r)

        if op in CONV_OPS:
            w = bundle.ref(spec["weight"]).astype(np.int64)
            b = bundle.ref(spec["bias"]).astype(np.int64)
            o, cg, _, _ = w.shape
            per_group = o // spec["groups"]
            padded = any(spec["padding"])
            acc_lo, acc_hi = [], []
            for oc in range(o):
                base = (oc // per_group) * cg
                xl = np.array(src[0]["lo"][base:base + cg], dtype=np.int64)
                xh = np.array(src[0]["hi"][base:base + cg], dtype=np.int64)
                if padded:
                    xl, xh = np.minimum(xl, 0), np.maximum(xh, 0)
                p1 = w[oc] * xl[:, None, None]
                p2 = w[oc] * xh[:, None, None]
                acc_lo.append(int(np.minimum(p1, p2).sum() + b[oc]))
                acc_hi.append(int(np.maximum(p1, p2).sum() + b[oc]))
            raw, plo, phi = [], [], []
            if op == "conv2d":
                m = bundle.ref(spec["requant"]["multiplier"])
                s = bundle.ref(spec["requant"]["shift"])
                for oc in range(o):
                    mm, ss = int(m[oc]), int(s[oc])
                    pl, ph = _monotone_range(lambda a: a * mm, acc_lo[oc], acc_hi[oc])
                    raw.append(_monotone_range(lambda a: pre(rne_int(a * mm, ss)), acc_lo[oc], acc_hi[oc]))
                    plo.append(pl); phi.append(ph)
            else:
                m, s, off = bundle.ref(spec["multiplier"]), bundle.ref(spec["shift"]), bundle.ref(spec["offset"])
                for oc in range(o):
                    rs, pls, phs = [], [], []
                    for g in range(spec["frequency_groups"]):
                        mm, ss, oo = int(m[oc, g]), int(s[oc, g]), int(off[oc, g])
                        pl, ph = _monotone_range(lambda a: a * mm + oo, acc_lo[oc], acc_hi[oc])
                        rs.append(_monotone_range(lambda a: pre(rne_int(a * mm + oo, ss)), acc_lo[oc], acc_hi[oc]))
                        pls.append(pl); phs.append(ph)
                    raw.append((min(r[0] for r in rs), max(r[1] for r in rs))); plo.append(min(pls)); phi.append(max(phs))
            ys = [sat(r) for r in raw]
            rng[name] = dict(lo=[y[0] for y in ys], hi=[y[1] for y in ys], acc_lo=acc_lo, acc_hi=acc_hi,
                             prod_lo=plo, prod_hi=phi, raw_lo=[r[0] for r in raw], raw_hi=[r[1] for r in raw])
        elif op == "avg_pool2d":
            k = spec["kernel_size"][0] * spec["kernel_size"][1]
            mm = int(bundle.ref(spec["requant"]["multiplier"]))
            ss = int(bundle.ref(spec["requant"]["shift"]))
            acc_lo = [k * v for v in src[0]["lo"]]
            acc_hi = [k * v for v in src[0]["hi"]]
            raw = [_monotone_range(lambda a: pre(rne_int(a * mm, ss)), a, b) for a, b in zip(acc_lo, acc_hi)]
            ys = [sat(r) for r in raw]
            ps = [_monotone_range(lambda a: a * mm, a, b) for a, b in zip(acc_lo, acc_hi)]
            rng[name] = dict(lo=[y[0] for y in ys], hi=[y[1] for y in ys], acc_lo=acc_lo, acc_hi=acc_hi,
                             prod_lo=[p[0] for p in ps], prod_hi=[p[1] for p in ps],
                             raw_lo=[r[0] for r in raw], raw_hi=[r[1] for r in raw])
        elif op == "lut":
            table = bundle.ref(spec["table"]).astype(np.int64)
            seg = [table[a + 128:b + 129] for a, b in zip(src[0]["lo"], src[0]["hi"])]
            rng[name] = dict(lo=[int(v.min()) for v in seg], hi=[int(v.max()) for v in seg])
        elif op == "add":
            rq = [(int(bundle.ref(r["multiplier"])), int(bundle.ref(r["shift"]))) for r in spec["requants"]]
            big = max(ss for _, ss in rq)
            aligned = [mm << (big - ss) for mm, ss in rq]
            c = shapes[name][0]
            plo, phi, raw = [], [], []
            for ch in range(c):
                a = sum(min(r["lo"][ch] * mm, r["hi"][ch] * mm) for r, mm in zip(src, aligned))
                b = sum(max(r["lo"][ch] * mm, r["hi"][ch] * mm) for r, mm in zip(src, aligned))
                plo.append(a); phi.append(b)
                raw.append(_monotone_range(lambda p: pre(rne_int(p, big)), a, b))
            ys = [sat(r) for r in raw]
            rng[name] = dict(lo=[y[0] for y in ys], hi=[y[1] for y in ys], acc_lo=plo, acc_hi=phi, prod_lo=plo,
                             prod_hi=phi, shift_spread=big - min(ss for _, ss in rq),
                             raw_lo=[r[0] for r in raw], raw_hi=[r[1] for r in raw])
        else:
            raise NotImplementedError(op)
    return rng


def constant_channels(bundle, bounds=None):
    """{node name: {output channel: value}} for conv and SSN channels whose worst-case output range over every
    int8 network input (value_bounds) is a single value."""
    bounds = bounds or value_bounds(bundle)
    out = {}
    for node in bundle.nodes:
        if node["op"] in CONV_OPS:
            r = bounds[node["name"]]
            chans = {c: int(lo) for c, (lo, hi) in enumerate(zip(r["lo"], r["hi"])) if lo == hi}
            if chans:
                out[node["name"]] = chans
    return out


def exact_pruning(bundle, bounds=None):
    """Constant conv/SSN output channels (constant_channels) and whether each can be removed without changing
    any output for any input.

    pattern "fold": every path from the channel passes only through LUTs (value v becomes table[v + 128]) and
                    ends at groups == 1 convs without padding. Each such reader adds v' * sum(w[o, ch]) to its
                    int32 bias (v' the value it reads) and drops input column ch; the channel and its LUT lanes
                    are no longer computed.
    pattern "kept": any other reader (add, pool, padded or grouped conv); the channel stays.
    One dict per channel: node, channel, value, reader_value, via (LUT names), readers, pattern, and what a
    fold removes: macs, weights (own row and reader columns), bias and requant entries (own; an SSN channel
    has one per frequency group) and activation bytes (own output and LUT outputs, whole window)."""
    shapes = infer_shapes(bundle)
    readers = consumers(bundle)
    by_name = {n["name"]: n for n in bundle.nodes}
    out = []
    for name, chans in constant_channels(bundle, bounds).items():
        node = by_name[name]
        spec = node["spec"]
        _, cg, kf, kt = bundle.ref(spec["weight"]).shape
        _, f, t = shapes[name]
        rq = spec["frequency_groups"] if node["op"] == "ssn_conv2d" else 1
        for ch, v in chans.items():
            via, frontier, value = [], readers.get(name, []), v
            while len(frontier) == 1 and frontier[0]["op"] == "lut":
                value = int(bundle.ref(frontier[0]["spec"]["table"])[value + 128])
                via.append(frontier[0]["name"])
                frontier = readers.get(frontier[0]["name"], [])
            fold = bool(frontier) and all(r["op"] in CONV_OPS and r["spec"]["groups"] == 1
                                          and not any(r["spec"]["padding"]) for r in frontier)
            row = dict(node=name, channel=ch, value=v, reader_value=value, via=via,
                       readers=[r["name"] for r in frontier], pattern="fold" if fold else "kept",
                       macs=0, weights=0, bias=0, requant=0, act_bytes=0)
            if fold:
                row.update(macs=cg * kf * kt * f * t, weights=cg * kf * kt, bias=1, requant=rq,
                           act_bytes=(1 + len(via)) * f * t)
                for r in frontier:
                    o, _, rkf, rkt = bundle.ref(r["spec"]["weight"]).shape
                    _, rf, rt = shapes[r["name"]]
                    row["macs"] += o * rkf * rkt * rf * rt
                    row["weights"] += o * rkf * rkt
            out.append(row)
    return out


def pruning_masks(plan):
    """(drop_rows, drop_cols) for param_image from the "fold" entries of exact_pruning."""
    rows, cols = {}, {}
    for e in plan:
        if e["pattern"] == "fold":
            rows.setdefault(e["node"], []).append(e["channel"])
            for r in e["readers"]:
                cols.setdefault(r, []).append(e["channel"])
    return rows, cols


def apply_pruning(bundle, plan, structural=True):
    """In-memory copy of the bundle with every "fold" entry of exact_pruning applied: each reader's bias takes
    v' * sum(w[o, ch]) and its weight column ch becomes zero. structural=True also removes, from a groups == 1
    producer read directly by its readers (no LUT between), the folded channels' weight rows and every other
    per-channel tensor of that node, and the matching reader columns; the copy then has the smaller shapes."""
    arrays = {k: np.array(bundle.load(k)) for k in bundle.names()}
    by_name = {n["name"]: (i, n) for i, n in enumerate(bundle.nodes)}
    remove = {}
    for e in plan:
        if e["pattern"] != "fold":
            continue
        for rname in e["readers"]:
            rspec = by_name[rname][1]["spec"]
            wk, bk = rspec["weight"]["tensor"], rspec["bias"]["tensor"]
            w, b = arrays[wk].copy(), arrays[bk]
            nb = b.astype(np.int64) + e["reader_value"] * w[:, e["channel"]].astype(np.int64).sum(axis=(1, 2))
            info = np.iinfo(b.dtype)
            if nb.min() < info.min or nb.max() > info.max:
                raise OverflowError(f"{rname}: folded bias leaves {b.dtype}")
            w[:, e["channel"]] = 0
            arrays[wk], arrays[bk] = w, nb.astype(b.dtype)
        if structural and not e["via"] and by_name[e["node"]][1]["spec"]["groups"] == 1:
            remove.setdefault(e["node"], set()).add(e["channel"])
    readers = consumers(bundle)
    for name, chans in remove.items():
        i, node = by_name[name]
        o = arrays[node["spec"]["weight"]["tensor"]].shape[0]
        keep = [c for c in range(o) if c not in chans]
        for k in list(arrays):
            if owner_index(k) == i and arrays[k].ndim >= 1 and arrays[k].shape[0] == o:
                arrays[k] = arrays[k][keep]
        for r in readers[name]:
            wk = r["spec"]["weight"]["tensor"]
            arrays[wk] = arrays[wk][:, keep]
    return Bundle(None, bundle.manifest, {}, arrays)


def verify_pruning(bundle, golden, plan):
    """Run apply_pruning(bundle, plan) on the golden input and compare every golden capture. A channel removed
    from a node's output is left out of the comparison; for every folded channel the golden capture is checked
    to hold the predicted constant. Returns dict(nodes=[...], predictions, golden_predictions)."""
    pruned = apply_pruning(bundle, plan)
    meta = golden.manifest["metadata"]
    x = golden.load(meta["input_tensor"])
    vals, _ = run_integer(pruned, x)
    consts = {}
    for e in plan:
        if e["pattern"] == "fold":
            consts.setdefault(e["node"], {})[e["channel"]] = e["value"]
    rows = []
    for c in meta["node_captures"]:
        ref = golden.load(c["tensor"]).astype(np.int64)
        got = np.asarray(vals[c["node"]], dtype=np.int64)
        held = consts.get(c["node"], {})
        const_bad = sum(int((ref[:, ch] != v).sum()) for ch, v in held.items())
        if got.size != ref.size:
            ref = ref[:, [ch for ch in range(ref.shape[1]) if ch not in held]]
        rows.append(dict(index=c["index"], node=c["node"], elements=int(ref.size),
                         mismatches=int((got.reshape(ref.shape) != ref).sum()),
                         constant_channels=len(held), constant_mismatches=const_bad))
    logits = np.asarray(vals[bundle.output_names[0]]).reshape(x.shape[0], -1)
    return dict(nodes=rows, predictions=logits.argmax(1).tolist(),
                golden_predictions=golden.load("predictions").astype(np.int64).tolist())


def pruned_macs(bundle, plan):
    """{node name: MACs the "fold" entries of exact_pruning remove there}: the folded channel's own MACs at the
    producer and the dropped input column's MACs at each reader (the split of the entries' macs field)."""
    shapes = infer_shapes(bundle)
    by_name = {n["name"]: n for n in bundle.nodes}
    out = {}
    for e in plan:
        if e["pattern"] != "fold":
            continue
        _, cg, kf, kt = bundle.ref(by_name[e["node"]]["spec"]["weight"]).shape
        _, f, t = shapes[e["node"]]
        out[e["node"]] = out.get(e["node"], 0) + cg * kf * kt * f * t
        for r in e["readers"]:
            o, _, rkf, rkt = bundle.ref(by_name[r]["spec"]["weight"]).shape
            _, rf, rt = shapes[r]
            out[r] = out.get(r, 0) + o * rkf * rkt * rf * rt
    return out


def node_widths(bundle, bounds=None, skip=None):
    """{node name: dict(acc_bits, prod_bits, shift_spread)} for conv / SSN / pool / add nodes: worst-case signed
    bits of the accumulator (the aligned sum for add) and of the fixed-point product before the final shift,
    over every output channel or, with skip {node name: channels}, over the others."""
    bounds = bounds or value_bounds(bundle)
    skip = skip or {}
    out = {}
    for node in bundle.nodes:
        r = bounds[node["name"]]
        if "acc_lo" not in r:
            continue
        chans = [c for c in range(len(r["acc_lo"])) if c not in set(skip.get(node["name"], ()))]
        if chans:
            out[node["name"]] = dict(
                acc_bits=signed_bits(min(r["acc_lo"][c] for c in chans), max(r["acc_hi"][c] for c in chans)),
                prod_bits=signed_bits(min(r["prod_lo"][c] for c in chans), max(r["prod_hi"][c] for c in chans)),
                shift_spread=r.get("shift_spread"))
    return out


# ---------------------------------------------------------------- numeric variants over the worst-case domain

def rne_array(p, s):
    """int64 array p / 2**s rounded to nearest, ties to even (integer s >= 0); p + 2**s must fit in int64."""
    if s == 0:
        return p
    one = np.int64(1)
    return (p + (one << np.int64(s - 1)) - one + ((p >> np.int64(s)) & one)) >> np.int64(s)


def round_array(p, s, rounding="rne"):
    """int64 array p / 2**s rounded to nearest with the tie rule of round_int (integer s >= 0); p + 2**s must fit
    in int64."""
    _check_rounding(rounding)
    if rounding == "rne" or s == 0:
        return rne_array(p, s)
    half = np.int64(1) << np.int64(s - 1)
    if rounding == "half_up":
        return (p + half) >> np.int64(s)
    return (p + half - (p < 0).astype(np.int64)) >> np.int64(s)


def _clamp8(y, relu):
    return np.clip(np.maximum(y, 0) if relu else y, -128, 127)


def _requant_changes(lo, hi, relu, ref, var, rounding="rne"):
    """Accumulator values in [lo, hi] where sat8(relu?(round((acc + c) * m + off, s))) differs between the
    parameter tuple ref = (m, off, s, c) rounded as the contract (rne) and var, rounded with the tie rule
    `rounding` (ROUNDINGS), with m of the same sign in both. Only the window where the ref value stays within
    +-256 output steps is enumerated: both outputs are monotone in acc with the same direction, so once both sit
    at the same saturation value at a window edge they agree beyond it (checked; the whole range is enumerated
    otherwise). Returns (changed, checked, max_diff, first changed acc)."""
    if (ref == var and rounding == "rne") or lo > hi:
        return 0, 0, 0, None

    def out(p, a, rnd="rne"):
        m, off, s, c = p
        return _clamp8(round_array((a + np.int64(c)) * np.int64(m) + np.int64(off), s, rnd), relu)

    m, off, s, c = ref
    i0, i1 = lo, hi
    if m != 0:
        w, n = 256 << s, abs(m)
        c0, c1 = (-w - off - c * m, w - off - c * m) if m > 0 else (off + c * m - w, off + c * m + w)
        i0, i1 = max(lo, -((-c0) // n) - 1), min(hi, c1 // n + 1)          # acc * n in [c0, c1], one step wider
        if i0 > i1:
            i0 = i1 = hi if i0 > hi else lo
        low, high = (0 if relu else -128), 127
        below, above = (low, high) if m > 0 else (high, low)
        edges = [(i0, below)] * (i0 > lo) + [(i1, above)] * (i1 < hi)
        for a, want in edges:
            pa = np.array([a], dtype=np.int64)
            if not (int(out(ref, pa)[0]) == int(out(var, pa, rounding)[0]) == want):
                i0, i1 = lo, hi
                break
    a = np.arange(i0, i1 + 1, dtype=np.int64)
    d = np.abs(out(ref, a) - out(var, a, rounding))
    bad = np.flatnonzero(d)
    return int(bad.size), int(a.size), int(d.max()) if a.size else 0, int(a[bad[0]]) if bad.size else None


def _requant_params(bundle, node):
    """Callable channel -> [(m, s, off)] for a conv / SSN / pool node: one requant per output channel, one per
    frequency band and channel for SSN (off = 0 outside SSN)."""
    spec = node["spec"]
    if node["op"] == "ssn_conv2d":
        m, s, off = bundle.ref(spec["multiplier"]), bundle.ref(spec["shift"]), bundle.ref(spec["offset"])
        return lambda ch: [(int(m[ch, g]), int(s[ch, g]), int(off[ch, g])) for g in range(m.shape[1])]
    m = np.atleast_1d(bundle.ref(spec["requant"]["multiplier"]))
    s = np.atleast_1d(bundle.ref(spec["requant"]["shift"]))
    return lambda ch: [(int(m[ch % m.size]), int(s[ch % s.size]), 0)]


def _add_box(bounds, node):
    """Input value combinations of an add over the worst-case box (each input over the union of its channels'
    ranges), in slices: the first two inputs as a meshgrid, a third one value per slice."""
    grids = [np.arange(min(bounds[k]["lo"]), max(bounds[k]["hi"]) + 1, dtype=np.int64) for k in node["inputs"]]
    if not 2 <= len(grids) <= 3:
        raise NotImplementedError(f"add with {len(grids)} inputs")
    g0, g1 = np.meshgrid(grids[0], grids[1], indexing="ij")
    if len(grids) == 2:
        yield [g0, g1]
    else:
        for x2 in grids[2]:
            yield [g0, g1, x2]


def _first(x, flat):
    """Values of the inputs x (arrays or scalars broadcast together) at flat index `flat` of the slice."""
    shape = np.broadcast_shapes(*[np.shape(v) for v in x])
    i = np.unravel_index(flat, shape)
    return tuple(int(np.broadcast_to(v, shape)[i]) for v in x)


def variant_changes(bundle, bounds=None, add_rounding="joint", mult_bits=None, ssn_offset="product", skip=None,
                    rounding="rne"):
    """Per conv / SSN / pool / add node, the inputs of that node alone whose output changes under the variant
    options of run_integer (same meaning; rounding is the variant's tie rule): for conv, SSN and pool every
    accumulator value in the worst-case range of each output channel, for add every combination of input
    values in the worst-case box (union of the input channels' ranges). Both domains contain every reachable
    value, so 0 changes at every node means the variant equals the contract for every int8 input; a change is
    possible, not shown to occur. skip: {node name: channels} left out. Returns {node: dict(changed, checked,
    max_diff, example)} with example (channel, acc) for conv / SSN / pool and the input values for add."""
    bounds = bounds or value_bounds(bundle)
    skip = skip or {}

    def narrow(m, s):
        return narrow_multiplier(m, s, mult_bits) if mult_bits else (m, s, 0)

    out = {}
    for node in bundle.nodes:
        spec, op, name = node["spec"], node["op"], node["name"]
        r, relu, drop = bounds[name], bool(spec.get("relu")), set(skip.get(name, ()))
        changed = checked = worst = 0
        example = None
        if op in ("conv2d", "avg_pool2d", "ssn_conv2d"):
            params = _requant_params(bundle, node)
            for ch in range(len(r["acc_lo"])):
                if ch in drop:
                    continue
                for mm, ss, oo in params(ch):
                    m2, s2, k = narrow(mm, ss)
                    o2 = rne_int(oo, k)
                    if op == "ssn_conv2d" and ssn_offset == "accumulator":
                        var = (m2, 0, s2, div_rne(o2, m2))
                    else:
                        var = (m2, o2, s2, 0)
                    n_bad, n, d, a = _requant_changes(r["acc_lo"][ch], r["acc_hi"][ch], relu, (mm, oo, ss, 0), var,
                                                      rounding)
                    changed, checked, worst = changed + n_bad, checked + n, max(worst, d)
                    if example is None and a is not None:
                        example = (ch, a)
        elif op == "add":
            rq = [(int(bundle.ref(q["multiplier"])), int(bundle.ref(q["shift"]))) for q in spec["requants"]]
            nq = [narrow(mm, ss)[:2] for mm, ss in rq]
            if nq == rq and add_rounding == "joint" and rounding == "rne":
                continue
            big, big2 = max(ss for _, ss in rq), max(ss for _, ss in nq)
            a_ref = [np.int64(mm << (big - ss)) for mm, ss in rq]
            a_var = [np.int64(mm << (big2 - ss)) for mm, ss in nq]
            for x in _add_box(bounds, node):
                y_ref = _clamp8(rne_array(sum(v * a for v, a in zip(x, a_ref)), big), relu)
                if add_rounding == "separate":
                    y_var = _clamp8(sum(round_array(v * np.int64(mm), ss, rounding) for v, (mm, ss) in zip(x, nq)),
                                    relu)
                else:
                    y_var = _clamp8(round_array(sum(v * a for v, a in zip(x, a_var)), big2, rounding), relu)
                d = np.abs(y_ref - y_var)
                bad = np.flatnonzero(d)
                changed, checked, worst = changed + int(bad.size), checked + int(d.size), max(worst, int(d.max()))
                if example is None and bad.size:
                    example = _first(x, bad[0])
        else:
            continue
        out[name] = dict(changed=changed, checked=checked, max_diff=worst, example=example)
    return out


def _ties_in_range(lo, hi, m, off, s):
    """(count, first) of the integers a in [lo, hi] where a * m + off lies exactly halfway between two multiples
    of 2**s, (a * m + off) mod 2**s == 2**(s - 1): the linear congruence a * m = t (mod 2**s)."""
    if s == 0 or lo > hi:
        return 0, None
    mod, half = 1 << s, 1 << (s - 1)
    t = (half - off) % mod
    if m == 0:
        return (hi - lo + 1, lo) if t == 0 else (0, None)
    g = 1 << min((abs(m) & -abs(m)).bit_length() - 1, s)       # gcd(m, 2**s)
    if t % g:
        return 0, None
    n = mod // g
    a0 = (t // g) * pow((m // g) % n, -1, n) % n if n > 1 else 0
    first = lo + (a0 - lo) % n
    return (0, None) if first > hi else ((hi - first) // n + 1, first)


def requant_ties(bundle, bounds=None):
    """Exact ties of every requant over the worst-case domain of variant_changes: accumulator values a of a conv /
    SSN / pool output channel (every band for SSN) where a * m + off is exactly halfway between two multiples of
    2**s, and input combinations of an add in the worst-case box where the aligned sum is. Only a tie makes the
    single-rounding tie rules (ROUNDINGS) differ, so with no tie at any node they all give the contract's outputs
    for every int8 input. Counted before relu and saturation (an upper bound on ties that reach an output).
    Returns {node: dict(ties, checked, example)}, example (channel, acc) or the add input values of a tie."""
    bounds = bounds or value_bounds(bundle)
    out = {}
    for node in bundle.nodes:
        spec, op, name = node["spec"], node["op"], node["name"]
        r = bounds[name]
        ties = checked = 0
        example = None
        if op in ("conv2d", "avg_pool2d", "ssn_conv2d"):
            params = _requant_params(bundle, node)
            for ch, (lo, hi) in enumerate(zip(r["acc_lo"], r["acc_hi"])):
                for mm, ss, oo in params(ch):
                    n, first = _ties_in_range(lo, hi, mm, oo, ss)
                    ties, checked = ties + n, checked + hi - lo + 1
                    if example is None and first is not None:
                        example = (ch, first)
        elif op == "add":
            rq = [(int(bundle.ref(q["multiplier"])), int(bundle.ref(q["shift"]))) for q in spec["requants"]]
            big = max(ss for _, ss in rq)
            aligned = [np.int64(mm << (big - ss)) for mm, ss in rq]
            one = np.int64(1)
            mask, half = (one << np.int64(big)) - one, one << np.int64(big - 1)
            for x in _add_box(bounds, node):
                hit = (sum(v * a for v, a in zip(x, aligned)) & mask) == half
                n = np.flatnonzero(hit)
                ties, checked = ties + int(n.size), checked + int(hit.size)
                if example is None and n.size:
                    example = _first(x, n[0])
        else:
            continue
        out[name] = dict(ties=ties, checked=checked, example=example)
    return out


def golden_coverage(bundle, golden, bounds=None):
    """What the golden captures exercise, per captured node: capture range (golden_min, golden_max) and outputs
    at the int8 limits (at_limits: -128 or 127). For conv / SSN / pool / add, the worst-case output range after
    relu and before the int8 clamp over every int8 input (raw_min, raw_max; value_bounds) and the channels where
    it leaves [-128, 127] (saturable_channels: the clamp may act there; interval bounds, exact at a node that
    reads the network input and upper bounds past it). For lut, the table entries the golden capture of its
    input reads (entries_read) and the entries any int8 input can reach (entries_reachable, union over
    channels)."""
    bounds = bounds or value_bounds(bundle)
    meta = golden.manifest["metadata"]
    caps = {c["node"]: golden.load(c["tensor"]).astype(np.int64) for c in meta["node_captures"]}
    caps[bundle.input_name] = golden.load(meta["input_tensor"]).astype(np.int64)
    out = {}
    for node in bundle.nodes:
        name = node["name"]
        if name not in caps:
            continue
        g, r = caps[name], bounds[name]
        row = dict(op=node["op"], golden_min=int(g.min()), golden_max=int(g.max()),
                   at_limits=int(((g == -128) | (g == 127)).sum()))
        if "raw_lo" in r:
            row.update(raw_min=min(r["raw_lo"]), raw_max=max(r["raw_hi"]),
                       saturable_channels=sum(lo < -128 or hi > 127 for lo, hi in zip(r["raw_lo"], r["raw_hi"])))
        if node["op"] == "lut":
            src = node["inputs"][0]
            reach = set()
            for lo, hi in zip(bounds[src]["lo"], bounds[src]["hi"]):
                reach.update(range(lo, hi + 1))
            row.update(entries_read=int(np.unique(caps[src]).size), entries_reachable=len(reach))
        out[name] = row
    return out


def solve_int8(w, target):
    """x with entries in [-128, 127] and sum(w * x) == target (w: integer array), or None: greedy on the
    largest |w| first, then an exhaustive search over the three smallest nonzero taps."""
    w = np.asarray(w, dtype=np.int64).ravel()
    nz = np.flatnonzero(w)
    if nz.size < 3:
        return None
    order = nz[np.argsort(-np.abs(w[nz]), kind="stable")]
    x = np.zeros(w.size, dtype=np.int64)
    rem = int(target)
    for i in order[:-3]:
        x[i] = min(max(div_rne(rem, int(w[i])), -128), 127)
        rem -= int(x[i]) * int(w[i])
    t0, t1, t2 = order[-3:]
    g = np.arange(-128, 128, dtype=np.int64)
    a, b = np.meshgrid(g, g, indexing="ij")
    left = rem - a * w[t0] - b * w[t1]
    q = left // w[t2]
    ok = (left % w[t2] == 0) & (q >= -128) & (q <= 127)
    if not ok.any():
        return None
    k = int(np.flatnonzero(ok.ravel())[0])
    x[t0], x[t1], x[t2] = a.ravel()[k], b.ravel()[k], q.ravel()[k]
    return x


def input_witness(bundle, node_name, channel, acc):
    """int8 network input [1, C, F, T], zero outside one receptive field, on which conv node `node_name`
    (groups == 1, reading the network input) has accumulator `acc` at output channel `channel` and the
    central output position. Returns (input, (f, t)) or None if solve_int8 finds no patch."""
    node = next(n for n in bundle.nodes if n["name"] == node_name)
    spec = node["spec"]
    if node["inputs"] != [bundle.input_name] or spec["groups"] != 1:
        raise ValueError("witness needs a groups == 1 conv on the network input")
    w = bundle.ref(spec["weight"])[channel]
    x = solve_int8(w, acc - int(bundle.ref(spec["bias"])[channel]))
    if x is None:
        return None
    c, f, t = bundle.input_shape
    _, of, ot = infer_shapes(bundle)[node_name]
    pf, pt = of // 2, ot // 2
    img = np.zeros((1, c, f, t), dtype=np.int64)
    patch = x.reshape(w.shape)
    for i in range(w.shape[1]):
        for j in range(w.shape[2]):
            fi = pf * spec["stride"][0] - spec["padding"][0] + i * spec["dilation"][0]
            tj = pt * spec["stride"][1] - spec["padding"][1] + j * spec["dilation"][1]
            img[0, :, fi, tj] = patch[:, i, j]
    return img, (pf, pt)


# ---------------------------------------------------------------- mapping onto the weight-stationary NPU model

def _npu_padding(spec, kernel):
    """"same" if a conv pads d * (k - 1) / 2 per side on both axes (stride 1 wherever it pads), "valid" if it
    pads nothing, else None (mixed: the classifier depthwise pads time only)."""
    pad = tuple(spec["padding"])
    if not any(pad):
        return "valid"
    if all(p == d * (k - 1) // 2 and (p == 0 or s == 1)
           for p, k, d, s in zip(pad, kernel, spec["dilation"], spec["stride"])):
        return "same"
    return None


def npu_layers(bundle):
    """Every node as work for the weight-stationary model in npu.py, with H = frequency, W = time and shapes
    (H, W, C). One dict per node: name, op, kind (conv, pwconv, dwconv, avgpool, or vector for add / lut),
    parts [(Layer, in_shape, out_shape)] and exact_mappings (depthwise mappings that describe the node exactly,
    None meaning all of them).
    - groups == 1: pwconv for a 1 x 1 stride-1 kernel (logits is one on 1 x 1), else conv.
    - depthwise (groups == channels): dwconv. A time dilation d > 1 (stride 1, same padding) becomes d parts,
      part i a non-dilated conv over frames i, i + d, ... (ceil((T - i) / d) of them); this is exact because a
      dilated convolution is d independent convolutions on the polyphase components. Padding "same" or
      "valid" per _npu_padding; for mixed padding only "packed" is exact (its cycle count does not depend on
      padding), so exact_mappings is ("packed",).
    - avg_pool2d: avgpool; add and lut: vector (outside the npu model)."""
    shapes = infer_shapes(bundle)
    out = []
    for node in bundle.nodes:
        spec, op, name = node["spec"], node["op"], node["name"]
        c, f, t = shapes[node["inputs"][0]]
        oc, of, ot = shapes[name]
        hin, hout = (f, t, c), (of, ot, oc)
        row = dict(name=name, op=op, kind="vector", parts=[], exact_mappings=None)
        if op in CONV_OPS:
            o, cg, kf, kt = bundle.ref(spec["weight"]).shape
            stride = tuple(spec["stride"])
            if spec["groups"] == 1:
                kind = "pwconv" if (kf, kt) == (1, 1) and stride == (1, 1) else "conv"
                row.update(kind=kind, parts=[(Layer(name, kind, kernel=(kf, kt), stride=stride, cout=o), hin, hout)])
            elif spec["groups"] == c == o and cg == 1:
                pad = _npu_padding(spec, (kf, kt))
                layer = Layer(name, "dwconv", kernel=(kf, kt), stride=stride, padding=pad or "same")
                df, dt = spec["dilation"]
                if df != 1 or (dt > 1 and (stride[1] != 1 or pad != "same")):
                    raise NotImplementedError(f"{name}: dilation {spec['dilation']} with stride {stride}")
                if dt == 1:
                    parts = [(layer, hin, hout)]
                else:
                    parts = [(layer, (f, -(-(t - i) // dt), c), (of, -(-(ot - i) // dt), oc)) for i in range(dt)]
                row.update(kind="dwconv", parts=parts, exact_mappings=None if pad else ("packed",))
            else:
                raise NotImplementedError(f"{name}: groups {spec['groups']}")
        elif op == "avg_pool2d":
            row.update(kind="avgpool", parts=[(Layer(name, "avgpool"), hin, hout)])
        out.append(row)
    return out


VECTOR_RATES = ("output", "input")


def npu_estimate(bundle, cfg, dw_mapping="auto", weight_load="double_buffered", rows=None, vector_rate="output"):
    """Cycles of every node on npu.NPUConfig cfg from npu.estimate_layer, summed over a node's parts; a
    depthwise node with exact_mappings ("packed",) uses packed whatever dw_mapping says. The npu model has no
    element-wise unit, so add and lut take ceil(elements / pe_cols) cycles, an assumption: vector_rate "output"
    counts output elements (every input of an add read in the same cycle), "input" counts the elements of every
    input (as npu.py's pooling rate counts input elements). sram_bytes is npu.tiled_traffic_bytes summed over
    the parts (weights and bias 1 B each, im2col input stream, output), and inputs read + output written for add
    and lut. Returns (rows, totals): per node name, op, kind, parts, mapping, macs, cycles, sram_bytes,
    utilization = macs / (cycles * pe_rows * pe_cols); totals cycles, macs, sram_bytes, utilization, latency_us,
    and cycles by group (MAC_GROUPS, pool, elementwise)."""
    if vector_rate not in VECTOR_RATES:
        raise ValueError(f"vector_rate {vector_rate!r}, expected one of {VECTOR_RATES}")
    rows = rows or node_rows(bundle)
    macs = {r["name"]: r["macs"] for r in rows}
    shapes = infer_shapes(bundle)
    inputs = {node["name"]: node["inputs"] for node in bundle.nodes}
    pes = cfg.pe_rows * cfg.pe_cols
    out = []
    for n in npu_layers(bundle):
        mapping = dw_mapping
        if n["exact_mappings"] is not None and dw_mapping not in n["exact_mappings"]:
            mapping = n["exact_mappings"][0]
        if n["kind"] == "vector":
            elems = int(np.prod(shapes[n["name"]]))
            read = sum(int(np.prod(shapes[k])) for k in inputs[n["name"]])
            cycles, used = -(-(elems if vector_rate == "output" else read) // cfg.pe_cols), None
            traffic = (read + elems) * cfg.dtype_bytes
        else:
            cycles, used, traffic = 0, set(), 0
            for layer, i, o in n["parts"]:
                cycles += npu.estimate_layer(layer, i, o, cfg, mapping, weight_load)["cycles"]
                traffic += npu.tiled_traffic_bytes(layer, i, o, cfg, mapping, weight_load)
                if layer.kind == "dwconv":
                    used.add(npu.dw_tiling(layer, i, o, cfg.pe_rows, cfg.pe_cols, mapping, weight_load)["mapping"])
            used = "+".join(sorted(used)) or None
        m = macs[n["name"]]
        group = ("pool" if n["op"] == "avg_pool2d" else "elementwise" if n["kind"] == "vector"
                 else mac_group(n["name"]))
        out.append(dict(name=n["name"], op=n["op"], kind=n["kind"], group=group, parts=len(n["parts"]),
                        mapping=used, macs=m, cycles=cycles, sram_bytes=traffic,
                        utilization=m / (cycles * pes) if cycles else 0.0))
    total = sum(r["cycles"] for r in out)
    total_macs = sum(r["macs"] for r in out)
    by_group = {}
    for r in out:
        by_group[r["group"]] = by_group.get(r["group"], 0) + r["cycles"]
    return out, dict(cycles=total, macs=total_macs, sram_bytes=sum(r["sram_bytes"] for r in out),
                     utilization=total_macs / (total * pes) if total else 0.0,
                     latency_us=total / cfg.freq_mhz, cycles_by_group=by_group,
                     dw_mapping=dw_mapping, weight_load=weight_load, vector_rate=vector_rate)
