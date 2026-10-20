"""BC-ResNet integer bundle model (src/kwsnpu/bcresnet.py). Expected values are hand-computed in the comments on
small in-memory graphs, or derived by hand from the BC-ResNet-1 layout and checked against the collaborator's
export; the tests on the export need bundle/ (not in git) and are skipped without it."""
from dataclasses import replace
from pathlib import Path

import numpy as np
import pytest

from kwsnpu import bcresnet as bc
from kwsnpu.npu import load_npu

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = ROOT / "bundle/bcresnet_w8a8_v1"
BASE = load_npu(ROOT / "configs/npu_baseline.json")
CFG4 = replace(BASE, name="4x4", pe_rows=4, pe_cols=4)
# dtypes of the real export
DTYPES = dict(weight=np.int8, bias=np.int32, multiplier=np.int32, shift=np.int32, offset=np.int64, table=np.int8)


def toy(input_shape, nodes):
    """In-memory bundle from [(name, op, inputs, spec)]. Integer arrays in a spec become tensors named like the
    real export's: graph.nodes.<i>.spec.<key>, .requant.<key>, .requants.<j>.<key>."""
    arrays, graph = {}, []

    def put(i, path, kind, value):
        name = f"graph.nodes.{i}.spec.{path}"
        arrays[name] = np.asarray(value, dtype=DTYPES[kind])
        return {"tensor": name}

    for i, (name, op, inputs, spec) in enumerate(nodes):
        s = {}
        for k, v in spec.items():
            if k == "requant":
                s[k] = {kk: put(i, f"requant.{kk}", kk, vv) for kk, vv in v.items()}
            elif k == "requants":
                s[k] = [{kk: put(i, f"requants.{j}.{kk}", kk, vv) for kk, vv in r.items()} for j, r in enumerate(v)]
            elif k in DTYPES:
                s[k] = put(i, k, k, v)
            else:
                s[k] = v
        graph.append(dict(name=name, op=op, inputs=list(inputs), spec=s))
    manifest = dict(graph=dict(nodes=graph, input_names=["input"], output_names=[nodes[-1][0]]),
                    metadata=dict(model=dict(input=dict(shape=[None, *input_shape]))))
    return bc.Bundle(None, manifest, {}, arrays)


def golden_toy(x, captures, predictions, labels):
    """In-memory golden bundle: input, one capture per (node, op, value), predictions, labels."""
    arrays = {"input": np.asarray(x), "predictions": np.asarray(predictions), "labels": np.asarray(labels)}
    caps = []
    for i, (node, op, value) in enumerate(captures):
        arrays[f"capture.{i}"] = np.asarray(value)
        caps.append(dict(index=i, node=node, op=op, tensor=f"capture.{i}"))
    meta = dict(input_tensor="input", labels_tensor="labels", node_captures=caps)
    return bc.Bundle(None, dict(metadata=meta), {}, arrays)


def conv(weight, bias, m, s, stride=(1, 1), padding=(0, 0), dilation=(1, 1), groups=1, relu=False):
    return dict(weight=weight, bias=bias, requant=dict(multiplier=m, shift=s), stride=list(stride),
                padding=list(padding), dilation=list(dilation), groups=groups, relu=relu)


SOBEL = [[1, 0, -1], [2, 0, -2], [1, 0, -1]]


def fold_toy(reader_kernel=1, reader_padding=(0, 0)):
    # input (1, 4, 6); head 3 x 3, stride (2, 1), pad 1, relu -> (2, 2, 6). Channel 0: Sobel, bias 3, m 3, s 2.
    # Channel 1: zero weights, bias 5, m 1, s 0 -> 5 for every input. Reader pw: weights [1, 2] on the two channels.
    w_head = np.zeros((2, 1, 3, 3))
    w_head[0, 0] = SOBEL
    w_pw = np.zeros((1, 2, 1, reader_kernel))
    w_pw[0, :, 0, 0] = [1, 2]
    return toy((1, 4, 6), [
        ("head", "conv2d", ["input"], conv(w_head, [3, 5], [3, 1], [2, 0], stride=(2, 1), padding=(1, 1), relu=True)),
        ("pw", "conv2d", ["head"], conv(w_pw, [0], [1], [0], padding=reader_padding)),
    ])


def stream_toy():
    # input (1, 2, 4) -> t: 1 x 3 time conv of ones, pad 1 -> res = input + t -> gpool over all 2 x 4 (sum / 8)
    # -> fc 1 x 1 to 2 outputs, weights [2, -1], bias [1, 0]
    return toy((1, 2, 4), [
        ("t", "conv2d", ["input"], conv(np.ones((1, 1, 1, 3)), [0], [1], [0], padding=(0, 1))),
        ("res", "add", ["input", "t"], dict(requants=[dict(multiplier=1, shift=0)] * 2, relu=False)),
        ("gpool", "avg_pool2d", ["res"], dict(kernel_size=[2, 4], stride=[2, 4], padding=[0, 0],
                                             requant=dict(multiplier=1, shift=3))),
        ("fc", "conv2d", ["gpool"], conv([[[[2]]], [[[-1]]]], [1, 0], [1, 1], [0, 0])),
    ])


def ssn_toy():
    # 1 x 1 SSN over F = 4 in 2 bands: rows 0-1 y = x * 1 + 10 (s 0), rows 2-3 y = rne(3x + 1, 1)
    return toy((1, 4, 1), [("ssn", "ssn_conv2d", ["input"],
                           dict(weight=[[[[1]]]], bias=[0], multiplier=[[1, 3]], shift=[[0, 1]], offset=[[10, 1]],
                                frequency_groups=2, stride=[1, 1], padding=[0, 0], dilation=[1, 1], groups=1,
                                relu=False))])


def reuse_toy():
    # input (1, 1, 8) -> c1: 1 x 3 time conv, pad 1 -> p: 1 x 1 conv -> c2: 1 x 3 time conv, pad 1 -> gpool over all
    # 8 frames. 1 B per frame; c1 and c2 have 3 MAC per frame, p 1
    return toy((1, 1, 8), [
        ("c1", "conv2d", ["input"], conv([[[[1, 2, -1]]]], [0], [1], [2], padding=(0, 1))),
        ("p", "conv2d", ["c1"], conv([[[[3]]]], [1], [1], [1])),
        ("c2", "conv2d", ["p"], conv([[[[2, -1, 1]]]], [0], [1], [2], padding=(0, 1))),
        ("gpool", "avg_pool2d", ["c2"], dict(kernel_size=[1, 8], stride=[1, 8], padding=[0, 0],
                                             requant=dict(multiplier=1, shift=3))),
    ])


def reuse_add_toy():
    # input (1, 1, 10) -> c1: 1 x 3, pad 1 -> c2: 1 x 3, pad 1 on c1 -> add(c1, c2) -> gpool over all 10 frames
    return toy((1, 1, 10), [
        ("c1", "conv2d", ["input"], conv([[[[1, 2, -1]]]], [0], [1], [1], padding=(0, 1))),
        ("c2", "conv2d", ["c1"], conv([[[[-1, 1, 2]]]], [3], [1], [2], padding=(0, 1))),
        ("add", "add", ["c1", "c2"], dict(requants=[dict(multiplier=1, shift=0)] * 2, relu=True)),
        ("gpool", "avg_pool2d", ["add"], dict(kernel_size=[1, 10], stride=[1, 10], padding=[0, 0],
                                             requant=dict(multiplier=13, shift=7))),
    ])


def _replay(b, stream, hop, sched):
    """Window 2 (stream frames hop .. hop + T - 1) run node by node as the schedule says, from window 1 (frames
    0 .. T - 1): a computed frame is recomputed from the replayed inputs, a held frame is window 1's frame q + hop,
    any other frame is garbage (every value of the clean run moved). Asserts that every computed and every held
    frame equals the clean run of window 2; returns (replayed, clean) network outputs."""
    t = b.input_shape[2]
    prev, _ = bc.run_integer(b, stream[..., :t])
    clean, _ = bc.run_integer(b, stream[..., hop:hop + t])
    vals = {b.input_name: np.asarray(stream[..., hop:hop + t], dtype=np.int64)}
    graph = b.manifest["graph"]
    for node in b.nodes:
        k = node["name"]
        one = bc.Bundle(b.root, dict(b.manifest, graph=dict(graph, nodes=[node])), b.tensors, b.arrays)
        y, _ = bc.run_integer(one, vals[b.input_name], feed={i: vals[i] for i in node["inputs"]})
        y = np.asarray(y[k], dtype=np.int64)
        if k in sched["tensors"]:
            s = sched["tensors"][k]
            out = np.where(clean[k] >= 0, clean[k] - 128, clean[k] + 127)
            for q in s["computed"]:
                assert (y[..., q] == clean[k][..., q]).all(), (k, "computed", q)
                out[..., q] = y[..., q]
            for q in s["held"]:
                assert (prev[k][..., q + hop] == clean[k][..., q]).all(), (k, "held", q)
                out[..., q] = prev[k][..., q + hop]
            y = out
        vals[k] = y
    return {k: vals[k] for k in b.output_names}, {k: clean[k] for k in b.output_names}


# ---------------------------------------------------------------- integer arithmetic

def test_rne_int_ties_to_even():
    # 2.5 -> 2, 3.5 -> 4, -2.5 -> -2, -3.5 -> -4, 1.5 -> 2, 2.5 -> 2
    assert [bc.rne_int(p, s) for p, s in [(5, 1), (7, 1), (-5, 1), (-7, 1), (6, 2), (10, 2)]] == [2, 4, -2, -4, 2, 2]
    assert bc.rne_int(-21, 2) == -5 and bc.rne_int(39, 2) == 10 and bc.rne_int(9, 0) == 9


def test_rne_array_and_rshift_hand():
    p = np.array([5, 7, -5, -7, 6, 10, -6, -10])
    assert bc.rne_array(p, 0).tolist() == p.tolist()
    assert bc.rne_array(p, 1).tolist() == [2, 4, -2, -4, 3, 5, -3, -5]
    # /4: 1.25, 1.75, -1.25, -1.75, 1.5, 2.5, -1.5, -2.5
    assert bc.rne_array(p, 2).tolist() == [1, 2, -1, -2, 2, 2, -2, -2]
    assert bc.rshift_rne(np.array([5, 6, -6]), np.array([1, 2, 2])).tolist() == [2, 2, -2]
    assert bc.rshift_rne(7, 1) == 4


def test_div_rne():
    # 3.5 -> 4, 2.5 -> 2, -2.5 -> -2, 5 / -2 = -2.5 -> -2, 2.67 -> 3, -3.5 -> -4
    assert [bc.div_rne(a, b) for a, b in [(7, 2), (5, 2), (-5, 2), (5, -2), (8, 3), (-7, 2)]] == [4, 2, -2, -2, 3, -4]


def test_tie_rules_hand():
    # p / 2**s: 5/2 = 2.5, -5/2 = -2.5, 7/2 = 3.5, -7/2 = -3.5, 5/4 = 1.25, -7/4 = -1.75, 6/4 = 1.5, -6/4 = -1.5
    cases = [(5, 1), (-5, 1), (7, 1), (-7, 1), (5, 2), (-7, 2), (6, 2), (-6, 2)]
    want = {"rne": [2, -2, 4, -4, 1, -2, 2, -2],           # a tie goes to the even neighbour
            "half_up": [3, -2, 4, -3, 1, -2, 2, -1],       # towards +infinity
            "half_away": [3, -3, 4, -4, 1, -2, 2, -2]}     # away from zero
    p, s = np.array([c[0] for c in cases]), np.array([c[1] for c in cases])
    for rnd, w in want.items():
        assert [bc.round_int(a, k, rnd) for a, k in cases] == w
        assert bc.rshift_round(p, s, rnd).tolist() == w
        assert bc.round_array(p[:4], 1, rnd).tolist() + bc.round_array(p[4:], 2, rnd).tolist() == w
        assert bc.round_array(p, 0, rnd).tolist() == p.tolist()
    assert bc.rshift_rne(p, s).tolist() == want["rne"]
    for bad in (lambda: bc.round_int(5, 1, "floor"), lambda: bc.round_array(p, 1, "floor"),
                lambda: bc.rshift_round(p, s, "floor")):
        with pytest.raises(ValueError):
            bad()


def test_ties_in_range_brute_force():
    # the definition: a * m + off = 2**(s - 1) (mod 2**s) for a in [lo, hi]; no tie without a shift
    for m in range(-9, 10):
        for off in (-5, 0, 3, 6):
            for s in range(4):
                want = [a for a in range(-20, 18) if s and (a * m + off) % (1 << s) == 1 << (s - 1)]
                assert bc._ties_in_range(-20, 17, m, off, s) == (len(want), want[0] if want else None)
    # 3a = 2 (mod 4) -> a = 2 (mod 4): 2 and 6 in [0, 9]; the same with m and 2**s both scaled by 2**38
    assert bc._ties_in_range(0, 9, 3, 0, 2) == bc._ties_in_range(0, 9, 3 << 38, 0, 40) == (2, 2)
    assert bc._ties_in_range(5, 4, 1, 0, 1) == (0, None)


def test_bits():
    assert [bc.signed_bits(lo, hi) for lo, hi in [(-128, 127), (-129, 0), (0, 128), (0, 0), (-1, 0), (-1024, 1023)]] \
        == [8, 9, 9, 1, 1, 11]
    assert [bc.unsigned_bits(v) for v in (0, 1, 60, 63, 64)] == [1, 1, 6, 6, 7]


def test_narrow_multiplier():
    # 1000 has 10 bits -> k = 10 - 7 = 3: rne(1000 / 8) = 125 fits int8
    assert bc.narrow_multiplier(1000, 10, 8) == (125, 7, 3)
    assert bc.narrow_multiplier(-1000, 10, 8) == (-125, 7, 3)
    # 1020 / 8 = 127.5 -> 128 does not fit -> k = 4: 63.75 -> 64
    assert bc.narrow_multiplier(1020, 10, 8) == (64, 6, 4)
    assert bc.narrow_multiplier(100, 5, 8) == (100, 5, 0)


def test_conv_out_dim():
    assert bc.conv_out_dim(40, 5, 2, 2, 1) == 20     # head: 40 mel bins, 5 taps, stride 2, pad 2
    assert bc.conv_out_dim(20, 3, 2, 1, 1) == 10     # stride-2 frequency transition
    assert bc.conv_out_dim(101, 3, 1, 8, 8) == 101   # 3 time taps, dilation 8, pad 8
    assert bc.conv_out_dim(5, 5, 1, 0, 1) == 1


def test_conv_acc_hand():
    x = np.array([1, 2, 3, 4]).reshape(1, 1, 1, 4)
    w = np.array([1, 0, -1]).reshape(1, 1, 1, 3)
    # pad 1: [0 1 2 3 4 0] -> x[t] - x[t + 2] + 10 = [8, 8, 8, 13]
    assert bc.conv_acc(x, w, [10], (1, 1), (0, 1), (1, 1), 1).ravel().tolist() == [8, 8, 8, 13]
    # dilation 2, pad 2: [0 0 1 2 3 4 0 0] -> x[t] - x[t + 4] + 10 = [7, 6, 11, 12]
    assert bc.conv_acc(x, w, [10], (1, 1), (0, 2), (1, 2), 1).ravel().tolist() == [7, 6, 11, 12]
    # depthwise, 2 channels, 1 x 1 weights [2], [-1], bias [0, 1]
    x2 = np.array([[1, 2, 3], [4, 5, 6]]).reshape(1, 2, 1, 3)
    w2 = np.array([2, -1]).reshape(2, 1, 1, 1)
    assert bc.conv_acc(x2, w2, [0, 1], (1, 1), (0, 0), (1, 1), 2)[0, :, 0].tolist() == [[2, 4, 6], [-3, -4, -5]]
    # stride 2 over F with 3 ones, pad 1: [0 1 2 3 4 0] -> sums of [0 1 2], [2 3 4] = [3, 9]
    x3 = np.array([1, 2, 3, 4]).reshape(1, 1, 4, 1)
    assert bc.conv_acc(x3, np.ones((1, 1, 3, 1), dtype=np.int64), [0], (2, 1), (1, 0), (1, 1), 1).ravel().tolist() \
        == [3, 9]


def test_pool_sum_hand():
    x = np.array([[1, 2, 3], [4, 5, 6]]).reshape(1, 1, 2, 3)
    assert bc.pool_sum(x, (2, 1), (1, 1))[0, 0].tolist() == [[5, 7, 9]]
    assert bc.pool_sum(x, (1, 3), (1, 3))[0, 0].tolist() == [[6], [15]]


def test_names():
    assert bc.owner_index("graph.nodes.7.spec.requants.1.shift") == 7
    assert bc.owner_index("predictions") is None
    assert bc.tensor_kind("graph.nodes.7.spec.requants.1.shift") == "shift"
    assert bc.tensor_kind("graph.nodes.0.spec.weight_quant.scale") == "scale"
    assert bc.tensor_kind("graph.nodes.0.spec.input_quant.zero_point") is None
    assert bc.mac_group("stages.2.3.spatial_ssn") == "spatial_ssn"
    assert bc.mac_group("classifier_pool") == bc.mac_group("logits") == "classifier"
    assert bc.node_stage("stages.3.1.temporal") == "s3" and bc.node_stage("logits") == "classifier"


# ---------------------------------------------------------------- reference run on toy graphs

def test_fold_toy_run_hand():
    # one nonzero input x[f=1, t=2] = 10. Output row f reads input rows 2f - 1 .. 2f + 1, so both rows see it (tap
    # row 2 for f = 0, tap row 0 for f = 1; both Sobel rows are [1, 0, -1]) at t = 1, 2, 3 through tap columns
    # 2, 1, 0: acc = 3 + 10 * [-1, 0, 1] = [-7, 3, 13], elsewhere 3.
    # channel 0 = relu(rne(3 acc, 2)): 3 -> 9/4 -> 2, -7 -> -21/4 -> -5 -> 0, 13 -> 39/4 -> 10; channel 1 = 5;
    # pw = channel 0 + 2 * 5
    b = fold_toy()
    x = np.zeros((1, 1, 4, 6), dtype=np.int64)
    x[0, 0, 1, 2] = 10
    vals, acc = bc.run_integer(b, x)
    row = [2, 0, 2, 10, 2, 2]
    assert vals["head"][0, 0].tolist() == [row, row]
    assert (vals["head"][0, 1] == 5).all()
    assert vals["pw"][0, 0].tolist() == [[v + 10 for v in row]] * 2
    assert acc["head"] == (-7, 13) and acc["pw"] == (10, 20)


def test_compare_golden_and_verify_fold_toy():
    b = fold_toy()
    x = np.zeros((1, 1, 4, 6), dtype=np.int64)
    x[0, 0, 1, 2] = 10
    row = [2, 0, 2, 10, 2, 2]
    head = np.array([[[row, row], [[5] * 6] * 2]])
    pw = np.array([[[[v + 10 for v in row]] * 2]])
    good = golden_toy(x, [("head", "conv2d", head), ("pw", "conv2d", pw)], [3], [3])
    r = bc.compare_golden(b, good)
    # logits = the 12 pw values; the first maximum (20) is at index 3
    assert [n["mismatches"] for n in r["nodes"]] == [0, 0] and r["predictions"] == [3]
    bad_head = head.copy()
    bad_head[0, 0, 1, 3] += 1
    bad = golden_toy(x, [("head", "conv2d", bad_head), ("pw", "conv2d", pw)], [3], [3])
    # end to end: pw is computed from the true head -> only head differs
    r = bc.compare_golden(b, bad)
    assert [(n["mismatches"], n["max_abs_diff"]) for n in r["nodes"]] == [(1, 1), (0, 0)]
    # per node: pw reads the golden head, 11 + 10 = 21 at [1, 3] instead of 20
    r = bc.compare_golden(b, bad, local=True)
    assert [n["mismatches"] for n in r["nodes"]] == [1, 1]
    # the folded copy: channel 1 is left out of the head comparison and checked to be 5 in the capture
    v = bc.verify_pruning(b, good, bc.exact_pruning(b))
    assert [(n["mismatches"], n["constant_channels"], n["constant_mismatches"]) for n in v["nodes"]] \
        == [(0, 1, 0), (0, 0, 0)]
    assert v["predictions"] == [3]


def test_add_rounding_hand():
    # the same input twice, each times 1 / 2: joint rne((x + x) / 2) = x; separate rne(x / 2) + rne(x / 2):
    # 1 -> 0 + 0 (0.5 ties to 0), 3 -> 2 + 2 (1.5 ties to 2)
    b = toy((1, 1, 2), [("sum", "add", ["input", "input"], dict(requants=[dict(multiplier=1, shift=1)] * 2,
                                                               relu=False))])
    x = np.array([1, 3]).reshape(1, 1, 1, 2)
    assert bc.run_integer(b, x)[0]["sum"].ravel().tolist() == [1, 3]
    assert bc.run_integer(b, x, add_rounding="separate")[0]["sum"].ravel().tolist() == [0, 4]


def test_add_broadcast_and_alignment_hand():
    # x = [[1, 2], [5, 6]] (F x T); pool over F: rne([6, 8] / 2) = [3, 4] (1 x 2). add(x * 1 / 2**0, pool * 3 / 2**1):
    # S = 1, aligned multipliers [1 << 1, 3]: y = rne(2x + 3 pool, 1) -> [11, 16], [19, 24] / 2 -> [6, 8], [10, 12]
    # separate: x + rne(3 pool, 1) = x + [rne(9, 1), rne(12, 1)] = x + [4, 6] -> [5, 8], [9, 12]
    b = toy((1, 2, 2), [
        ("pool", "avg_pool2d", ["input"], dict(kernel_size=[2, 1], stride=[1, 1], padding=[0, 0],
                                             requant=dict(multiplier=1, shift=1))),
        ("res", "add", ["input", "pool"], dict(requants=[dict(multiplier=1, shift=0), dict(multiplier=3, shift=1)],
                                              relu=False)),
    ])
    x = np.array([[1, 2], [5, 6]]).reshape(1, 1, 2, 2)
    vals, _ = bc.run_integer(b, x)
    assert vals["pool"][0, 0].tolist() == [[3, 4]]
    assert vals["res"][0, 0].tolist() == [[6, 8], [10, 12]]
    assert bc.run_integer(b, x, add_rounding="separate")[0]["res"][0, 0].tolist() == [[5, 8], [9, 12]]
    pool, res = bc.node_rows(b)
    # pool: one requant per output (2); add: one multiply per stored input element (4 + 2)
    assert (pool["requant_ops"], res["requant_ops"]) == (2, 6)


def test_ssn_bands_hand():
    # x = [1, 2, 3, -4]: band 0 -> 11, 12; band 1 -> rne(10, 1) = 5, rne(-11, 1) = -5.5 -> -6
    # offset in the accumulator: band 1 adds div_rne(1, 3) = 0 before * 3: rne(9, 1) = 4.5 -> 4, rne(-12, 1) = -6
    b = ssn_toy()
    x = np.array([1, 2, 3, -4]).reshape(1, 1, 4, 1)
    assert bc.run_integer(b, x)[0]["ssn"].ravel().tolist() == [11, 12, 5, -6]
    assert bc.run_integer(b, x, ssn_offset="accumulator")[0]["ssn"].ravel().tolist() == [11, 12, 4, -6]


def test_ssn_band_count_must_divide_rows():
    # F = 5 rows in 2 bands would leave a row outside every band
    b = toy((1, 5, 1), [("ssn", "ssn_conv2d", ["input"],
                         dict(weight=[[[[1]]]], bias=[0], multiplier=[[1, 1]], shift=[[0, 0]], offset=[[0, 0]],
                              frequency_groups=2, stride=[1, 1], padding=[0, 0], dilation=[1, 1], groups=1,
                              relu=False))])
    with pytest.raises(ValueError, match="5 frequency rows in 2 bands"):
        bc.run_integer(b, np.zeros((1, 1, 5, 1), dtype=np.int64))


def test_run_integer_tie_rule_hand():
    # 1 x 1 conv, weight 1, m 1, s 1: y = x / 2; x = 1, 3, -1, -3 are all ties (0.5, 1.5, -0.5, -1.5)
    b = toy((1, 1, 4), [("c", "conv2d", ["input"], conv([[[[1]]]], [0], [1], [1]))])
    x = np.array([1, 3, -1, -3]).reshape(1, 1, 1, 4)
    got = {r: bc.run_integer(b, x, rounding=r)[0]["c"].ravel().tolist() for r in bc.ROUNDINGS}
    assert got == {"rne": [0, 2, 0, -2], "half_up": [1, 2, 0, -1], "half_away": [1, 2, -1, -2]}
    with pytest.raises(ValueError):
        bc.run_integer(b, x, rounding="floor")


def test_lut_hand():
    # table[x + 128] = floor(x / 2)
    b = toy((1, 1, 5), [("act", "lut", ["input"], dict(table=(np.arange(256) - 128) // 2))])
    x = np.array([-128, -3, 0, 3, 127]).reshape(1, 1, 1, 5)
    assert bc.run_integer(b, x)[0]["act"].ravel().tolist() == [-64, -2, 0, 1, 63]


def test_mult_bits_hand():
    # m 3 / 2**2 at 2 bits: k = 1 gives rne(3 / 2) = 2, outside [-2, 1]; k = 2 gives rne(3 / 4) = 1 -> 1 / 2**0.
    # 3 bits hold 3 unchanged. x = 1..5: rne(3x / 4) = [1, 2, 2, 3, 4]; narrowed: x
    b = toy((1, 1, 5), [("c", "conv2d", ["input"], conv([[[[1]]]], [0], [3], [2]))])
    x = np.arange(1, 6).reshape(1, 1, 1, 5)
    assert bc.run_integer(b, x)[0]["c"].ravel().tolist() == [1, 2, 2, 3, 4]
    assert bc.run_integer(b, x, mult_bits=3)[0]["c"].ravel().tolist() == [1, 2, 2, 3, 4]
    assert bc.run_integer(b, x, mult_bits=2)[0]["c"].ravel().tolist() == [1, 2, 3, 4, 5]


# ---------------------------------------------------------------- counts, ranges and the exact fold on toy graphs

def test_fold_toy_counts_hand():
    b = fold_toy()
    assert bc.infer_shapes(b) == {"input": (1, 4, 6), "head": (2, 2, 6), "pw": (1, 2, 6)}
    head, pw = bc.node_rows(b)
    # head: 24 outputs x 9 taps = 216 MAC; pw: 12 outputs x 2 inputs = 24 MAC
    assert (head["macs"], pw["macs"]) == (216, 24)
    # 18 weights, of which the Sobel row's 3 zeros and channel 1's 9
    assert (head["weights"], head["zero_weights"], head["zero_channels"]) == (18, 12, 1)
    assert bc.zero_weight_channels(b) == {"head": [1]}      # Sobel keeps six nonzero taps; pw's channel is [1, 2]
    assert (head["bias"], head["nonzero_bias"], pw["nonzero_bias"]) == (2, 2, 0)
    assert (head["weight_bytes"], head["bias_bytes"], head["multiplier_bytes"], head["shift_bytes"]) == (18, 8, 8, 8)
    assert (head["requant_ops"], pw["requant_ops"]) == (24, 12)
    assert (head["act_in_bytes"], head["act_out_bytes"], pw["act_in_bytes"], pw["act_out_bytes"]) == (24, 24, 24, 12)
    # 3 time taps with one padded frame each side -> (1, 1); pw adds nothing
    assert (head["t_left"], head["t_right"], head["lookahead"], pw["lookahead"]) == (1, 1, 1, 1)
    assert bc.per_frame_macs(b) == (216 // 6 + 24 // 6, 0)


def test_fold_toy_bounds_and_widths_hand():
    # head channel 0 on a padded input in [-128, 127]: positive taps sum 4, negative -4:
    # acc in [-128 * 4 + 127 * -4 + 3, 127 * 4 - 128 * -4 + 3] = [-1017, 1023] -> 11 bits;
    # product 3 acc in [-3051, 3069] -> 13 bits; output relu(sat8) -> [0, 127]. Channel 1: acc 5 -> 5.
    # pw: acc = [0, 127] + 2 * 5 = [10, 137] -> 9 bits, output [10, 127]
    b = fold_toy()
    r = bc.value_bounds(b)
    assert (r["head"]["acc_lo"], r["head"]["acc_hi"]) == ([-1017, 5], [1023, 5])
    assert (r["head"]["lo"], r["head"]["hi"]) == ([0, 5], [127, 5])
    assert (r["pw"]["acc_lo"], r["pw"]["acc_hi"], r["pw"]["lo"], r["pw"]["hi"]) == ([10], [137], [10], [127])
    w = bc.node_widths(b, r)
    assert (w["head"]["acc_bits"], w["head"]["prod_bits"], w["pw"]["acc_bits"]) == (11, 13, 9)
    assert bc.node_widths(b, r, skip={"head": [0]})["head"]["acc_bits"] == 4      # channel 1 alone: 5
    assert bc.constant_channels(b, r) == {"head": {1: 5}}


def test_raw_bounds_and_golden_coverage_hand():
    # c: y = 2x (m 1, s 0) for x in [-128, 127]: before the clamp [-256, 254], after [-128, 127]; with relu [0, 254].
    # act: table[x + 128] = x // 2 on c
    b = toy((1, 1, 4), [("c", "conv2d", ["input"], conv([[[[2]]]], [0], [1], [0])),
                        ("act", "lut", ["c"], dict(table=(np.arange(256) - 128) // 2))])
    r = bc.value_bounds(b)["c"]
    assert (r["raw_lo"], r["raw_hi"], r["lo"], r["hi"]) == ([-256], [254], [-128], [127])
    r = bc.value_bounds(toy((1, 1, 4), [("c", "conv2d", ["input"], conv([[[[2]]]], [0], [1], [0], relu=True))]))["c"]
    assert (r["raw_lo"], r["raw_hi"], r["lo"], r["hi"]) == ([0], [254], [0], [127])
    # golden x = [64, 100, -1, -3]: c = [128 -> 127, 200 -> 127, -2, -6]; act = [63, 63, -1, -3]
    x = np.array([64, 100, -1, -3]).reshape(1, 1, 1, 4)
    g = golden_toy(x, [("c", "conv2d", [[[[127, 127, -2, -6]]]]), ("act", "lut", [[[[63, 63, -1, -3]]]])], [0], [0])
    assert bc.compare_golden(b, g)["nodes"][1]["mismatches"] == 0
    cov = bc.golden_coverage(b, g)
    assert cov["c"] == dict(op="conv2d", golden_min=-6, golden_max=127, at_limits=2, raw_min=-256, raw_max=254,
                            saturable_channels=1)
    # act reads 3 distinct entries (127, -2, -6) of the 256 its input can reach
    assert cov["act"] == dict(op="lut", golden_min=-3, golden_max=63, at_limits=0, entries_read=3,
                              entries_reachable=256)


def test_fold_toy_exact_fold_hand():
    b = fold_toy()
    (e,) = bc.exact_pruning(b)
    # own row: 1 x 3 x 3 taps at 2 x 6 positions = 108 MAC; pw column: 1 output x 12 positions = 12 MAC
    assert e == dict(node="head", channel=1, value=5, reader_value=5, via=[], readers=["pw"], pattern="fold",
                     macs=120, weights=10, bias=1, requant=1, act_bytes=12)
    assert bc.pruned_macs(b, [e]) == {"head": 108, "pw": 12}
    assert bc.pruning_masks([e]) == ({"head": [1]}, {"pw": [1]})
    p = bc.apply_pruning(b, [e])
    # pw bias takes 5 * w[0, 1] = 10; head loses the channel's weight row and every per-channel tensor
    assert p.load("graph.nodes.1.spec.bias").tolist() == [10]
    assert p.load("graph.nodes.0.spec.weight").shape == (1, 1, 3, 3)
    assert p.load("graph.nodes.0.spec.requant.shift").tolist() == [2]
    assert p.load("graph.nodes.1.spec.weight").shape == (1, 1, 1, 1)
    assert bc.infer_shapes(p)["head"] == (1, 2, 6)
    x = np.random.default_rng(0).integers(-128, 128, size=(3, 1, 4, 6))
    ref, _ = bc.run_integer(b, x)
    got, _ = bc.run_integer(p, x)
    assert (got["pw"] == ref["pw"]).all() and (got["head"][:, 0] == ref["head"][:, 0]).all()


def test_padded_reader_keeps_channel():
    # a reader that pads in time reads zeros, not 5, at the window edges: no exact fold
    (e,) = bc.exact_pruning(fold_toy(reader_kernel=3, reader_padding=(0, 1)))
    assert (e["pattern"], e["macs"], e["weights"]) == ("kept", 0, 0)


def test_param_image_hand():
    b = fold_toy()
    img = bc.param_image(b)
    # weights 18 + 2 (int8); bias [3, 5, 0] (int32) -> 4 bits (-8..7); multiplier [3, 1, 1] -> 3 bits;
    # shift [2, 0, 0] -> 2 bits unsigned
    assert (img["weight"]["count"], img["weight"]["exported_bytes"], img["weight"]["bits"]) == (20, 20, 8)
    assert {k: img["bias"][k] for k in ("count", "exported_bytes", "min", "max", "bits", "aligned_bytes",
                                        "packed_bytes")} \
        == dict(count=3, exported_bytes=12, min=0, max=5, bits=4, aligned_bytes=3, packed_bytes=2)
    assert (img["multiplier"]["bits"], img["multiplier"]["packed_bytes"]) == (3, 2)     # 9 bits -> 2 bytes
    assert (img["shift"]["bits"], img["shift"]["packed_bytes"]) == (2, 1)               # 6 bits -> 1 byte
    assert img["offset"]["count"] == img["table"]["count"] == 0
    # masks on the export: head row 0 (9) + pw column 0 (1), bias [3] + [0]
    rows, cols = bc.pruning_masks(bc.exact_pruning(b))
    m = bc.param_image(b, rows, cols)
    assert (m["weight"]["count"], m["bias"]["count"], m["bias"]["max"]) == (10, 2, 3)
    # the folded copy: pw bias 10 -> [3, 10] needs 5 bits
    f = bc.param_image(bc.apply_pruning(b, bc.exact_pruning(b)))
    assert (f["weight"]["count"], f["bias"]["count"], f["bias"]["bits"], f["shift"]["count"]) == (10, 2, 5, 2)


def test_fold_toy_liveness_and_reuse_hand():
    b = fold_toy()
    # input 24 B and head 24 B live while head runs; then head 24 + pw 12 = 36
    assert bc.window_liveness(b) == (48, "head")
    # hop 1: a node with context (1, 1) keeps 6 - 1 - 1 - 1 = 3 frames that no edge padding reaches in either
    # window: head recomputes 3 of 6 frames (108 MAC), pw 12 of 24; kept 2 x 2 x 3 + 1 x 2 x 3 = 18 B
    assert bc.exact_reuse(b, 1) == (120, 18)
    assert bc.exact_reuse(b, 4) == (240, 0)


def test_stream_toy_hand():
    b = stream_toy()
    # t (pad 1): row 0 [0+1+2, 1+2+3, 2+3+4, 3+4+0] = [3, 6, 9, 7], row 1 [0, 0, 8, 8]
    # res = x + t: [4, 8, 12, 11], [0, 0, 8, 16]; sum 59 -> rne(59, 3) = 7; fc [2 * 7 + 1, -7] = [15, -7]
    x = np.array([[1, 2, 3, 4], [0, 0, 0, 8]]).reshape(1, 1, 2, 4)
    vals, _ = bc.run_integer(b, x)
    assert vals["res"][0, 0].tolist() == [[4, 8, 12, 11], [0, 0, 8, 16]]
    assert vals["fc"].ravel().tolist() == [15, -7]
    ctx = bc.cumulative_context(b)
    assert (ctx["t"], ctx["res"], ctx["gpool"], ctx["fc"]) == ((1, 1), (1, 1), None, None)
    assert [n["name"] for n in bc.frame_level_nodes(b)] == ["t", "res"]
    # line: t keeps 2 past input frames of 1 x 2 B; delay: the input reaches res 1 frame before t does;
    # window: gpool keeps its 4 input frames of 2 B
    bufs = {(r["node"], r["kind"]): (r["frames"], r["bytes"]) for r in bc.streaming_buffers(b)}
    assert bufs == {("t", "line"): (2, 4), ("res", "delay"): (1, 2), ("gpool", "window"): (4, 8)}
    assert sorted(r["kind"] for r in bc.streaming_buffers(b, causal=True)) == ["line", "window"]
    # t: 2 x 4 outputs x 3 taps = 24 MAC over 4 frames -> 6 per frame; fc 2 MAC per decision
    assert bc.per_frame_macs(b) == (6, 2)
    # hop 1: t and res keep 4 - 1 - 1 - 1 = 1 frame (2 B each); t recomputes 3 of 4 frames (18 MAC), fc 2
    assert bc.exact_reuse(b, 1) == (20, 4)
    # input + t + res = 24 B at res; in place res overwrites an input -> peak 16 at t
    assert bc.window_liveness(b) == (24, "res")
    assert bc.window_liveness(b, in_place=True) == (16, "t")


def test_reuse_schedule_hand():
    b = reuse_toy()
    # contexts c1 and p (1, 1), c2 (2, 2). hop 1: reusable c1, p [1, 5], c2 [2, 4] -> 13 B kept by exact_reuse
    assert bc.exact_reuse(b, 1) == (27, 13)
    h = bc.reuse_schedule(b, 1)
    # hold: gpool reads every c2 frame -> c2 holds 2..4 and recomputes 0, 1, 5, 6, 7, reading p at -1..+1 of those:
    # p's reusable 1, 2, 4, 5; frame 3 is read in the next window (as frame 2) -> p holds 1..5, recomputes 0, 6, 7
    # and reads c1 there, none reusable -> c1 holds nothing
    assert {k: v["held"] for k, v in h["tensors"].items()} == {"c1": [], "p": [1, 2, 3, 4, 5], "c2": [2, 3, 4]}
    # MAC c1 3 frames x 3 + p 3 x 1 + c2 5 x 3 = 27 (= exact_reuse); state 0 + 5 + 3 = 8 B, 1 B per frame
    assert (h["macs"], h["state_bytes"], h["tensors"]["p"]["bytes_per_frame"]) == (27, 8, 1)
    # hop 2: reusable c1, p [1, 4], c2 [2, 3] (10 B kept); c2 recomputes 0, 1, 4..7 and reads p 1..4 -> p holds 1..4.
    # MAC c1 4 x 3 + p 4 + c2 6 x 3 = 34; state 6 B
    h2 = bc.reuse_schedule(b, 2)
    assert {k: v["held"] for k, v in h2["tensors"].items()} == {"c1": [], "p": [1, 2, 3, 4], "c2": [2, 3]}
    assert (h2["macs"], h2["state_bytes"], bc.exact_reuse(b, 2)) == (34, 6, (34, 10))
    # recompute, hop 1: c2 still holds 2..4 (pooled reader). Of p's reads 1, 2, 4, 5 only 5 (> 8 - 1 - 1 - 2) was
    # computed by the previous window: p holds 5, recomputes 1, 2, 4 and reads c1 at 0, 1, 2, 4, 6, 7; c1's reusable
    # reads 1, 2, 4 are none > 4 -> recomputed. MAC 6 x 3 + 6 x 1 + 5 x 3 = 39 of 56; state 3 + 1 + 0 = 4 B
    r = bc.reuse_schedule(b, 1, "recompute")
    assert {k: (v["held"], v["computed"]) for k, v in r["tensors"].items()} == {
        "c1": ([], [0, 1, 2, 4, 6, 7]), "p": ([5], [0, 1, 2, 4, 6, 7]), "c2": ([2, 3, 4], [0, 1, 5, 6, 7])}
    assert (r["macs"], r["state_bytes"]) == (39, 4)
    # a hop of the whole window reuses nothing
    assert (bc.reuse_schedule(b, 8)["macs"], bc.reuse_schedule(b, 8)["state_bytes"]) == (56, 0)
    with pytest.raises(ValueError):
        bc.reuse_schedule(b, 1, "cache")


def test_reuse_schedule_add_hand():
    b = reuse_add_toy()
    # T = 10, hop 3. Contexts c1 (1, 1), c2 and add (2, 2): reusable c1 [1, 5], c2 and add [2, 4] (11 B kept).
    # add holds 2..4 (gpool) and recomputes 0, 1, 5..9, reading c1 and c2 at offset 0: c2 has no reusable frame
    # among them -> holds nothing, recomputes 0, 1, 5..9 and reads c1 at -1..+1: 1, 2, 4, 5 (the add reads 1, 5).
    # Frame 3 is not read now and is frame 0 (recomputed) in the next window -> c1 holds 1, 2, 4, 5
    h = bc.reuse_schedule(b, 3)
    assert {k: v["held"] for k, v in h["tensors"].items()} == {"c1": [1, 2, 4, 5], "c2": [], "add": [2, 3, 4]}
    # MAC c1 5 frames x 3 + c2 7 x 3 = 36 = exact_reuse; state 4 + 0 + 3 = 7 B
    assert (h["macs"], h["state_bytes"], bc.exact_reuse(b, 3)) == (36, 7, (36, 11))
    # recompute: of c1's reads 1, 2, 4, 5 the previous window computed 4 and 5 (> 10 - 1 - 1 - 6) -> c1 recomputes
    # 1 and 2 (7 frames): MAC 7 x 3 + 7 x 3 = 42 of 60; state 2 + 0 + 3 = 5 B
    r = bc.reuse_schedule(b, 3, "recompute")
    assert {k: v["held"] for k, v in r["tensors"].items()} == {"c1": [4, 5], "c2": [], "add": [2, 3, 4]}
    assert (r["macs"], r["state_bytes"]) == (42, 5)


@pytest.mark.parametrize("policy", bc.REUSE_POLICIES)
@pytest.mark.parametrize("make, hop", [(reuse_toy, 1), (reuse_toy, 2), (reuse_toy, 3), (reuse_add_toy, 1),
                                       (reuse_add_toy, 3), (stream_toy, 1)])
def test_reuse_schedule_replay_toys(make, hop, policy):
    # window 2 rebuilt from window 1's held frames and its own computed frames equals a clean run
    b = make()
    c, f, t = b.input_shape
    stream = np.random.default_rng(hop).integers(-128, 128, size=(3, c, f, t + hop))
    got, want = _replay(b, stream, hop, bc.reuse_schedule(b, hop, policy))
    assert all((got[k] == want[k]).all() for k in want)


# ---------------------------------------------------------------- numeric variants over the worst-case domain

def test_requant_changes_hand():
    # acc 0..4: rne(3a / 4) = [0, 1, 2, 2, 3] vs rne(a / 2) = [0, 0, 1, 2, 2] -> 3 of 5 differ, first at a = 1
    assert bc._requant_changes(0, 4, False, (3, 0, 2, 0), (1, 0, 1, 0)) == (3, 5, 1, 1)
    # sat8(a) vs sat8(a + 1) differ for a in [-128, 126] (255 values). Only a in [-257, 257] is enumerated
    # (+-256 output steps, one step wider); both edges are saturated in both
    assert bc._requant_changes(-10**6, 10**6, False, (1, 0, 0, 0), (1, 1, 0, 0)) == (255, 515, 1, -128)
    assert bc._requant_changes(0, 9, True, (5, 1, 3, 0), (5, 1, 3, 0)) == (0, 0, 0, None)


def test_variant_changes_ssn_offset_hand():
    # band 1 over every accumulator a in [-128, 127]: rne(3a + 1, 1) vs rne(3a, 1). With a = 2j or 2j + 1 they
    # differ by 1 exactly when j is odd (a mod 4 in {2, 3}) and neither saturates, i.e. a in [-85, 84]:
    # 42 cycles of 4 from -85 (residue 3) give 84, plus 83 (residue 3) -> 85; the first is -85 (-128 vs -127).
    # band 0: (a + 10) * 1 = a * 1 + 10 exactly. 256 values per band.
    ch = bc.variant_changes(ssn_toy(), ssn_offset="accumulator")["ssn"]
    assert ch == dict(changed=85, checked=512, max_diff=1, example=(0, -85))
    assert bc.variant_changes(ssn_toy())["ssn"]["changed"] == 0


def test_requant_ties_and_tie_rules_hand():
    # conv y = x / 2 over every accumulator in [-128, 127]: each odd one is a tie (128 of 256), the first -127
    b = toy((1, 1, 4), [("c", "conv2d", ["input"], conv([[[[1]]]], [0], [1], [1]))])
    assert bc.requant_ties(b)["c"] == dict(ties=128, checked=256, example=(0, -127))
    # half up leaves rne at a tie a = 2k + 1 with k even (a = 1 mod 4): -127, -123, ..., 125 -> 64
    assert bc.variant_changes(b, rounding="half_up")["c"] == dict(changed=64, checked=256, max_diff=1,
                                                                   example=(0, -127))
    # away from zero leaves it for k >= 0 even (a = 1, 5, ..., 125) and k < 0 odd (a = -1, -5, ..., -125):
    # 32 + 32, the first -125 (-62.5: rne -62, away -63)
    assert bc.variant_changes(b, rounding="half_away")["c"] == dict(changed=64, checked=256, max_diff=1,
                                                                     example=(0, -125))
    assert bc.variant_changes(b)["c"]["changed"] == 0
    with pytest.raises(ValueError):
        bc.variant_changes(b, rounding="floor")


def test_requant_ties_add_hand():
    # add x + x' at m 1, s 1 each (aligned multipliers 1, 1, shift 1): a tie is an odd sum, half of the
    # 256 x 256 box, first (-128, -127). Half up moves a sum of 1 mod 4: 64 x' per x -> 16,384
    b = toy((1, 1, 2), [("sum", "add", ["input", "input"], dict(requants=[dict(multiplier=1, shift=1)] * 2,
                                                               relu=False))])
    assert bc.requant_ties(b)["sum"] == dict(ties=32_768, checked=65_536, example=(-128, -127))
    assert bc.variant_changes(b, rounding="half_up")["sum"] == dict(changed=16_384, checked=65_536, max_diff=1,
                                                                     example=(-128, -127))
    # three inputs 2x + 2x' + x'' at shift 1: a tie needs x'' odd whatever x and x' are -> 256 x 256 x 128 of
    # 256**3; the first slice (x'' = -128) has none, the next starts at (-128, -128, -127)
    b3 = toy((1, 1, 2), [("sum", "add", ["input"] * 3,
                          dict(requants=[dict(multiplier=2, shift=1)] * 2 + [dict(multiplier=1, shift=1)],
                               relu=False))])
    assert bc.requant_ties(b3)["sum"] == dict(ties=256 * 256 * 128, checked=256 ** 3, example=(-128, -128, -127))


def test_solve_int8():
    w = np.array([7, 5, 3, 0, 11])
    x = bc.solve_int8(w, 1_000)
    assert int((w * x).sum()) == 1_000 and x.min() >= -128 and x.max() <= 127 and x[3] == 0
    assert bc.solve_int8(np.array([0, 4, 0, 2]), 6) is None      # fewer than 3 nonzero taps
    assert bc.solve_int8(np.array([2, 4, 6]), 1) is None          # every sum is even


# ---------------------------------------------------------------- mapping onto the npu.py array model

def test_fold_toy_npu_hand():
    rows, tot = bc.npu_estimate(fold_toy(), CFG4)
    head, pw = rows
    # 4 x 4, double-buffered weights. head: conv, reduction 1 x 3 x 3 = 9 -> 3 row tiles, 2 outputs -> 1 column
    # tile, 2 x 6 = 12 positions: 3 x max(12, 4) = 36. pw: pwconv, reduction 2 -> 1 tile x 12 = 12
    assert (head["kind"], head["cycles"], pw["kind"], pw["cycles"]) == ("conv", 36, "pwconv", 12)
    # SRAM: head weights 18 + bias 2 + im2col stream 9 x 12 + output 24 = 152; pw 2 + 1 + 2 x 12 + 12 = 39
    assert (head["sram_bytes"], pw["sram_bytes"], tot["sram_bytes"]) == (152, 39, 191)
    assert tot["cycles_by_group"] == {"head": 36, "pw": 12}


def dilated_dw_toy():
    # 4 channels, F = 1, T = 10; depthwise 1 x 3 taps of ones, time dilation 4, pad 4 (same)
    return toy((4, 1, 10), [("dw", "conv2d", ["input"], conv(np.ones((4, 1, 1, 3)), [0] * 4, [1] * 4, [0] * 4,
                                                          padding=(0, 4), dilation=(1, 4), groups=4))])


def test_dilated_depthwise_polyphase_hand():
    (n,) = bc.npu_layers(dilated_dw_toy())
    # part i holds frames i, i + 4, ...: ceil((10 - i) / 4) = 3, 3, 2, 2
    assert [p[1] for p in n["parts"]] == [(1, 3, 4), (1, 3, 4), (1, 2, 4), (1, 2, 4)]
    assert (n["kind"], n["exact_mappings"]) == ("dwconv", None)
    # channel_parallel on 4 x 4: 3 taps on rows, 4 channels on columns -> 1 tile; vectors = frames of the part.
    # hidden: 3 + 3 + 2 + 2 = 10; double_buffered: max(frames, 4) per part -> 16
    rows, tot = bc.npu_estimate(dilated_dw_toy(), CFG4, "channel_parallel", "hidden")
    assert (tot["cycles"], rows[0]["mapping"], rows[0]["macs"]) == (10, "channel_parallel", 120)
    assert tot["utilization"] == pytest.approx(120 / (10 * 16))
    assert bc.npu_estimate(dilated_dw_toy(), CFG4, "channel_parallel", "double_buffered")[1]["cycles"] == 16
    # SRAM per part: weights 4 x 3 + bias 4 + input stream 4 x 3 x frames + output 4 x frames = 16 + 16 frames
    assert tot["sram_bytes"] == 64 + 64 + 48 + 48


def test_mixed_padding_depthwise_uses_packed():
    # time-only padding on a 5 x 5 depthwise (as the classifier depthwise): only the packed mapping is exact
    b = toy((4, 5, 6), [("cdw", "conv2d", ["input"], conv(np.ones((4, 1, 5, 5)), [0] * 4, [1] * 4, [0] * 4,
                                                          padding=(0, 2), groups=4))])
    (n,) = bc.npu_layers(b)
    assert n["exact_mappings"] == ("packed",)
    assert bc.infer_shapes(b)["cdw"] == (4, 1, 6)
    assert bc.npu_estimate(b, CFG4, "channel_parallel")[0][0]["mapping"] == "packed"


def test_vector_node_hand():
    # lut on 4 x 2 x 10 = 80 elements: ceil(80 / 4) = 20 cycles; SRAM 80 read + 80 written
    b = toy((4, 2, 10), [("act", "lut", ["input"], dict(table=(np.arange(256) - 128) // 2))])
    rows, tot = bc.npu_estimate(b, CFG4)
    assert (rows[0]["kind"], rows[0]["cycles"], rows[0]["sram_bytes"]) == ("vector", 20, 160)
    assert tot["cycles_by_group"] == {"elementwise": 20}


def test_vector_rate_hand():
    # input 4 x 2 x 10; pool over F (2 x 1) -> 4 x 1 x 10; add(input, pool) writes 4 x 2 x 10 = 80. On 4 x 4 the
    # pool takes ceil(80 inputs / 4) = 20; the add ceil(80 / 4) = 20 at the output rate and ceil((80 + 40) / 4) = 30
    # at the input rate; SRAM 120 read + 80 written either way
    b = toy((4, 2, 10), [
        ("pool", "avg_pool2d", ["input"], dict(kernel_size=[2, 1], stride=[1, 1], padding=[0, 0],
                                             requant=dict(multiplier=1, shift=1))),
        ("res", "add", ["input", "pool"], dict(requants=[dict(multiplier=1, shift=0)] * 2, relu=False)),
    ])
    for rate, cycles in (("output", 20), ("input", 30)):
        rows, tot = bc.npu_estimate(b, CFG4, vector_rate=rate)
        assert (rows[1]["cycles"], rows[1]["sram_bytes"], tot["vector_rate"]) == (cycles, 200, rate)
        assert tot["cycles_by_group"] == {"pool": 20, "elementwise": cycles}
    with pytest.raises(ValueError):
        bc.npu_estimate(b, CFG4, vector_rate="operands")


# ---------------------------------------------------------------- the collaborator's export (bundle/, not in git)

needs_bundle = pytest.mark.skipif(not (BUNDLE / "manifest.json").exists(),
                                  reason="bundle/ is not in git")
# BC-ResNet-1 stages: channels, frequency bins, blocks, time dilation
STAGES = [(8, 20, 2, 1), (12, 10, 2, 2), (16, 5, 4, 4), (20, 5, 4, 8)]


@pytest.fixture(scope="module")
def real():
    return bc.load_bundle(BUNDLE), bc.load_bundle(BUNDLE / "golden")


@needs_bundle
def test_real_golden_bit_exact(real):
    b, g = real
    for local in (False, True):
        r = bc.compare_golden(b, g, local=local)
        assert len(r["nodes"]) == 81
        assert sum(n["mismatches"] for n in r["nodes"]) == 0
    assert r["predictions"] == r["golden_predictions"] == r["labels"]


@needs_bundle
def test_real_counts_hand(real):
    b, _ = real
    rows = {r["name"]: r for r in bc.node_rows(b)}
    blocks = sum(n for _, _, n, _ in STAGES)
    assert blocks == 12 and len(rows) == 81
    # head: 16 channels x 20 x 101 outputs x 5 x 5 taps, one input channel
    assert rows["head"]["macs"] == 16 * 20 * 101 * 25 == 808_000
    # frequency depthwise 3 x 1 SSN: blocks x C x F x 101 frames x 3 taps
    ssn = sum(r["macs"] for k, r in rows.items() if k.endswith("spatial_ssn"))
    assert ssn == sum(n * c * f * 101 * 3 for c, f, n, _ in STAGES) == 387_840
    # weights: head 16 x 25; 1 x 1 transitions 16->8, 8->12, 12->16, 16->20; SSN and temporal 3 taps per channel;
    # pointwise C x C; classifier depthwise 20 x 25, project 20 -> 32, logits 32 -> 12
    weights = (16 * 25 + (16 * 8 + 8 * 12 + 12 * 16 + 16 * 20) + 2 * sum(n * c * 3 for c, _, n, _ in STAGES)
               + sum(n * c * c for c, _, n, _ in STAGES) + 20 * 25 + 20 * 32 + 32 * 12)
    # one bias per output channel: head 16, per stage transition C + blocks x (SSN, temporal, pointwise) C, classifier
    bias = 16 + sum(c + 3 * n * c for c, _, n, _ in STAGES) + 20 + 32 + 12
    # int32 multiplier + int32 shift: per conv channel (not SSN), per pool, per add input (4 transition adds read 2,
    # 8 normal adds read 3); SSN: 5 bands x (int32 m, int32 s, int64 offset) per channel; 12 LUTs of 256 B
    per_block = sum(n * c for c, _, n, _ in STAGES)
    conv_channels = 16 + (8 + 12 + 16 + 20) + 2 * per_block + 20 + 32 + 12
    total = weights + 4 * bias + 8 * (conv_channels + 13 + 4 * 2 + 8 * 3) + per_block * 5 * 16 + 12 * 256
    assert (weights, bias, total) == (6_804, 688, 31_740)
    # the same from the manifest's own byte counts
    by_kind = {}
    for t in b.manifest["tensors"]:
        kind = bc.tensor_kind(t["name"])
        by_kind[kind] = by_kind.get(kind, 0) + t["nbytes"]
    assert by_kind["weight"] == weights and by_kind["bias"] == 4 * bias
    assert sum(by_kind[k] for k in bc.HW_KINDS) == total
    assert sum(r["weight_bytes"] for r in rows.values()) == weights


@needs_bundle
def test_real_context_and_liveness_hand(real):
    b, _ = real
    temporal = [n for n in b.nodes if n["name"].endswith(".temporal")]
    assert [n["spec"]["dilation"][1] for n in temporal] == [d for _, _, n, d in STAGES for _ in range(n)]
    # right context: head 5 taps pad 2 -> 2; each temporal conv 3 taps, dilation d, pad d -> d; classifier
    # depthwise 5 taps pad 2 -> 2: 2 + (2 x 1 + 2 x 2 + 4 x 4 + 4 x 8) + 2 = 58, the same to the left
    assert bc.cumulative_context(b)["classifier_project"] == (58, 58)
    # peak: stages.0.1.residual reads the pointwise output (8 x 1 x 101), the SSN output and the block input
    # (8 x 20 x 101 each) and writes 8 x 20 x 101: 3 x 16,160 + 808
    assert bc.window_liveness(b) == (3 * 16_160 + 808, "stages.0.1.residual")
    # in place that add writes over an input; the peak is then the head output (16 x 20 x 101) while the
    # stage-0 transition writes 8 x 20 x 101
    assert bc.window_liveness(b, in_place=True) == (32_320 + 16_160, "stages.0.0.transition")


@needs_bundle
def test_real_exact_fold(real):
    b, g = real
    plan = bc.exact_pruning(b)
    fold = [e for e in plan if e["pattern"] == "fold"]
    # head channels with an all-zero weight row, bias <= 0 and a positive multiplier are 0 after relu for every
    # input (read straight from the tensors)
    w = b.load("graph.nodes.0.spec.weight").reshape(16, -1)
    bias = b.load("graph.nodes.0.spec.bias")
    m = b.load("graph.nodes.0.spec.requant.multiplier")
    dead = [c for c in range(16) if not w[c].any() and bias[c] <= 0 < m[c]]
    assert sorted(e["channel"] for e in fold if e["node"] == "head") == dead == [2, 3, 6, 7, 9, 10, 11, 15]
    # every other fold is a temporal channel read through its SiLU LUT by the block's pointwise conv
    rest = [e for e in fold if e["node"] != "head"]
    assert all(e["node"].endswith(".temporal") and len(e["via"]) == 1
               and e["readers"] == [e["node"].replace(".temporal", ".pointwise")] for e in rest)
    per_stage = {}
    for e in rest:
        per_stage[bc.node_stage(e["node"])] = per_stage.get(bc.node_stage(e["node"]), 0) + 1
    # regression pin, not hand-derived: which temporal channels are constant follows from value_bounds. The 24
    # channels (8 head, 16 temporal) and the 557,520 MAC below were reproduced by a separate interval
    # implementation in the review of 1139e7d; soundness is checked on the golden set and on extreme inputs below
    assert per_stage == {"s0": 7, "s1": 3, "s2": 5, "s3": 1}
    # head channel: 20 x 101 x 25 = 50,500 MAC + its column of the 1 x 1 transition to 8 channels (8 x 20 x 101);
    # temporal channel: 3 taps x 101 frames + its pointwise column (C x 101)
    channels = {"s0": 8, "s1": 12, "s2": 16, "s3": 20}
    macs = 8 * (50_500 + 8 * 20 * 101) + sum(n * (303 + channels[s] * 101) for s, n in per_stage.items())
    assert sum(e["macs"] for e in fold) == macs == 557_520
    v = bc.verify_pruning(b, g, plan)
    assert sum(n["mismatches"] + n["constant_mismatches"] for n in v["nodes"]) == 0
    assert sum(n["constant_channels"] for n in v["nodes"]) == len(fold) == 24
    assert v["predictions"] == v["golden_predictions"]
    # every folded channel holds its value on inputs outside the golden set too: all 127, all -128, a
    # checkerboard of the two, and uniform random int8
    f, t = b.input_shape[1:]
    board = np.where((np.arange(f)[:, None] + np.arange(t)[None, :]) % 2, 127, -128)
    x = np.stack([np.full((f, t), 127), np.full((f, t), -128), board,
                  np.random.default_rng(1).integers(-128, 128, size=(f, t))])[:, None]
    vals, _ = bc.run_integer(b, x)
    assert all((vals[e["node"]][:, e["channel"]] == e["value"]).all() for e in fold)


@needs_bundle
def test_real_mult26_witness(real):
    b, _ = real
    img, (f, t) = bc.input_witness(b, "head", 13, 137_958)
    assert (f, t) == (10, 50)
    # the head accumulator at channel 13, (10, 50): stride (2, 1), pad 2 -> input rows 18..22, frames 48..52
    w = b.load("graph.nodes.0.spec.weight")[13, 0].astype(np.int64)
    patch = img[0, 0, 2 * f - 2:2 * f + 3, t - 2:t + 3]
    assert int((w * patch).sum()) + int(b.load("graph.nodes.0.spec.bias")[13]) == 137_958
    m = int(b.load("graph.nodes.0.spec.requant.multiplier")[13])
    s = int(b.load("graph.nodes.0.spec.requant.shift")[13])
    m2, s2, _ = bc.narrow_multiplier(m, s, 26)
    assert bc.rne_int(137_958 * m, s) != bc.rne_int(137_958 * m2, s2)
    ref, _ = bc.run_integer(b, img)
    var, _ = bc.run_integer(b, img, mult_bits=26)
    assert int((ref["head"] != var["head"]).sum()) == 1
    assert (ref["logits"] == var["logits"]).all()


@needs_bundle
def test_real_npu_nodes_hand(real):
    b, _ = real
    rows = {r["name"]: r for r in bc.npu_estimate(b, BASE)[0]}
    # 16 x 16, weights double-buffered. head: reduction 5 x 5 x 1 = 25 -> 2 row tiles, 16 outputs -> 1 column tile,
    # 20 x 101 = 2,020 positions: 4,040; SRAM 400 weights + 16 bias + 25 x 2,020 im2col + 32,320 output
    assert (rows["head"]["cycles"], rows["head"]["sram_bytes"]) == (4_040, 400 + 16 + 25 * 2_020 + 32_320)
    # stage-0 transition 1 x 1, 16 -> 8: 1 tile x 2,020; SRAM 128 + 8 + 16 x 2,020 + 8 x 2,020
    tr = rows["stages.0.0.transition"]
    assert (tr["kind"], tr["cycles"], tr["sram_bytes"]) == ("pwconv", 2_020, 128 + 8 + 16 * 2_020 + 8 * 2_020)
    # SiLU LUT on 8 x 1 x 101 = 808: ceil(808 / 16) = 51; frequency pool over 8 x 20 x 101 = 16,160 inputs: 1,010
    assert rows["stages.0.0.silu"]["cycles"] == 51
    assert rows["stages.0.0.frequency_pool"]["cycles"] == 1_010
    # residual add writes 8 x 20 x 101: 1,010; SRAM 808 + 16,160 read + 16,160 written
    res = rows["stages.0.0.residual"]
    assert (res["cycles"], res["sram_bytes"]) == (1_010, 808 + 2 * 16_160)
    assert rows["classifier_depthwise"]["mapping"] == "packed"


@needs_bundle
def test_real_npu_groups_hand(real):
    b, _ = real
    tot = {rate: bc.npu_estimate(b, BASE, vector_rate=rate)[1] for rate in bc.VECTOR_RATES}
    ceil = lambda a: -(-a // 16)
    # 16 x 16, double-buffered weights: a weight tile costs max(positions, 16). head: 2 row tiles x 2,020 = 4,040.
    # 1 x 1 transitions at the previous stage's F: 16 -> 8 and 8 -> 12 over 20 x 101 (1 tile each), 12 -> 16 over
    # 10 x 101 (1 tile), 16 -> 20 over 5 x 101 (2 column tiles)
    transition = 2_020 + 2_020 + 1_010 + 2 * 505
    # pointwise C -> C on C x 1 x 101: ceil(C / 16)**2 tiles x 101 per block
    pointwise = sum(n * ceil(c) ** 2 * 101 for c, _, n, _ in STAGES)
    # pools (spec: ceil(input elements / 16)): one frequency pool over C x F x 101 per block, classifier pool 32 x 101
    pool = sum(n * ceil(c * f * 101) for c, f, n, _ in STAGES) + ceil(32 * 101)
    # element-wise: a SiLU LUT on C x 1 x 101 per block; the residual add writes C x F x 101 and reads the pointwise
    # output C x 1 x 101 plus one (first block of a stage) or two C x F x 101 tensors
    lut = sum(n * ceil(c * 101) for c, _, n, _ in STAGES)
    add_out = sum(n * ceil(c * f * 101) for c, f, n, _ in STAGES)
    add_in = sum(ceil(c * 101 + c * f * 101) + (n - 1) * ceil(c * 101 + 2 * c * f * 101) for c, f, n, _ in STAGES)
    assert (transition, pointwise, pool, lut, add_out, add_in) == (6_060, 2_424, 8_286, 1_166, 8_084, 14_421)
    for rate, add in (("output", add_out), ("input", add_in)):
        g = tot[rate]["cycles_by_group"]
        assert (g["head"], g["transition"], g["pointwise"], g["pool"], g["elementwise"]) \
            == (4_040, transition, pointwise, pool, lut + add)
    # the depthwise groups (SSN, temporal, classifier) follow the mapping search and are left to tests/test_npu.py;
    # the rate moves only the element-wise group
    assert tot["input"]["cycles"] - tot["output"]["cycles"] == add_in - add_out == 6_337
    assert tot["input"]["macs"] == tot["output"]["macs"] == 2_482_156


@needs_bundle
def test_real_reuse_schedule_hand(real):
    b, _ = real
    rows = bc.node_rows(b)
    ssn = "stages.0.0.spatial_ssn"
    # stages.0.0.spatial_ssn, 8 x 20 = 160 B per frame, context (2, 2) (5-tap head, 1 x 1 transition, 3 x 1 SSN):
    # reusable 2 .. 98 - hop. Its readers are the block's frequency pool (context (2, 2)) and residual add ((3, 3)
    # through the temporal conv), which recompute only their non-reusable frames at offset 0: the pool reads none
    # of the SSN's reusable frames, the add reads 2 and 98 - hop. hop 1: every reusable frame reaches frame 2 in a
    # later window -> 96 held, 15,360 B. hop 10: 2, 12, ..., 82 reach 2 and 88 is read now -> 10 frames, 1,600 B
    for hop, held in ((1, list(range(2, 98))), (10, list(range(2, 83, 10)) + [88])):
        h = bc.reuse_schedule(b, hop, rows=rows)
        assert h["tensors"][ssn]["reusable"] == list(range(2, 99 - hop))
        assert (h["tensors"][ssn]["held"], h["tensors"][ssn]["bytes"]) == (held, 160 * len(held))
        # hold recomputes no reusable frame: exact_reuse's MACs, with at most its kept bytes
        macs, kept = bc.exact_reuse(b, hop, rows)
        assert h["macs"] == macs and h["state_bytes"] <= kept
        # recompute holds only frames the previous window computed: at most hop per tensor, except the input of
        # the classifier pool, which reads every frame
        r = bc.reuse_schedule(b, hop, "recompute", rows)
        assert all(len(v["held"]) <= hop for k, v in r["tensors"].items() if k != "classifier_project")
        assert r["tensors"]["classifier_project"]["held"] == r["tensors"]["classifier_project"]["reusable"]


@needs_bundle
@pytest.mark.parametrize("hop", [1, 10])
def test_real_reuse_replay(real, hop):
    # window 2 of a stream built from two golden samples, rebuilt from window 1's held frames: bit-exact
    b, g = real
    x = g.load(g.manifest["metadata"]["input_tensor"]).astype(np.int64)
    stream = np.concatenate([x[0:1], x[1:2]], axis=-1)[..., :101 + hop]
    for policy in bc.REUSE_POLICIES:
        got, want = _replay(b, stream, hop, bc.reuse_schedule(b, hop, policy))
        assert all((got[k] == want[k]).all() for k in want)


@needs_bundle
def test_real_requant_ties_none(real):
    b, _ = real
    # conv and pool, by hand: a tie needs v2(acc) + v2(m) = s - 1, so |acc| >= 2**(s - 1 - v2(m)); every
    # channel's |acc| <= 128 * sum|w| + |bias| (pool: 128 x kernel) stays below that
    v2 = lambda v: (abs(int(v)) & -abs(int(v))).bit_length() - 1
    for n in b.nodes:
        spec = n["spec"]
        if n["op"] == "conv2d":
            w = b.ref(spec["weight"]).astype(np.int64)
            bias = b.ref(spec["bias"]).astype(np.int64)
            for c, (mm, ss) in enumerate(zip(b.ref(spec["requant"]["multiplier"]), b.ref(spec["requant"]["shift"]))):
                assert 128 * int(np.abs(w[c]).sum()) + abs(int(bias[c])) < 2 ** (int(ss) - 1 - v2(mm))
        elif n["op"] == "avg_pool2d":
            mm, ss = int(b.ref(spec["requant"]["multiplier"])), int(b.ref(spec["requant"]["shift"]))
            assert 128 * spec["kernel_size"][0] * spec["kernel_size"][1] < 2 ** (ss - 1 - v2(mm))
    # every node by the congruence count (SSN offsets, the 8 three-input adds included) and by enumerating the
    # tie rules: no tie, no change
    ties = bc.requant_ties(b)
    assert len(ties) == 32 + 12 + 13 + 12 and sum(t["ties"] for t in ties.values()) == 0
    assert sum(len(n["inputs"]) == 3 for n in b.nodes if n["op"] == "add") == 8
    for rnd in ("half_up", "half_away"):
        assert sum(v["changed"] for v in bc.variant_changes(b, rounding=rnd).values()) == 0


@needs_bundle
def test_real_saturation_witness_and_golden_coverage(real):
    b, g = real
    # head channel c at output (10, 50): 127 where w > 0 and -128 where w <= 0 over its 5 x 5 receptive field (rows
    # 18..22, frames 48..52) gives the largest accumulator; the channel with the largest requantized value
    # saturates, which the interval bound attains exactly (the head reads the network input)
    w = b.load("graph.nodes.0.spec.weight").astype(np.int64)[:, 0]
    bias = b.load("graph.nodes.0.spec.bias").astype(np.int64)
    m = b.load("graph.nodes.0.spec.requant.multiplier")
    sh = b.load("graph.nodes.0.spec.requant.shift")
    raw = [bc.rne_int(int(np.where(w[c] > 0, 127 * w[c], -128 * w[c]).sum() + bias[c]) * int(m[c]), int(sh[c]))
           for c in range(16)]
    c = int(np.argmax(raw))
    assert raw[c] > 127 and bc.value_bounds(b)["head"]["raw_hi"] == [max(r, 0) for r in raw]
    x = np.zeros((1, 1, 40, 101), dtype=np.int64)
    x[0, 0, 18:23, 48:53] = np.where(w[c] > 0, 127, -128)
    assert bc.run_integer(b, x)[0]["head"][0, c, 10, 50] == 127
    # the golden captures never reach an int8 limit (largest magnitude below 127), so a datapath without the clamp
    # passes them; they read only part of the SiLU tables
    meta = g.manifest["metadata"]
    caps = {e["node"]: g.load(e["tensor"]).astype(np.int64) for e in meta["node_captures"]}
    assert max(int(np.abs(v).max()) for v in caps.values()) < 127
    cov = bc.golden_coverage(b, g)
    assert len(cov) == 81 and sum(r["at_limits"] for r in cov.values()) == 0
    assert cov["head"]["raw_max"] == max(raw) and cov["head"]["saturable_channels"] >= 1
    luts = [n for n in b.nodes if n["op"] == "lut"]
    read = sum(int(np.unique(caps[n["inputs"][0]]).size) for n in luts)
    assert sum(cov[n["name"]]["entries_read"] for n in luts) == read == 1_230      # of 12 x 256 (review of 1139e7d: 1,230)
    assert all(cov[n["name"]]["entries_reachable"] <= 256 for n in luts)
