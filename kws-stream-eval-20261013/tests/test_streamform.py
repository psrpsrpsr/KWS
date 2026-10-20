"""kwsnpu.streamform: the counter of the streaming form and the formulas of the candidates.

Every expected value is computed by hand in the comment next to it (toy networks, the hand checks of the public
BC-ResNet-1 table) or by the small simulation written in this file; none comes from the code under test."""
import math
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from kwsnpu import gapring as gr  # noqa: E402
from kwsnpu import streamform as sf  # noqa: E402
from kwsnpu.streamform import Node  # noqa: E402

PRICES = dict(mac_pj=0.06, read_pj_bit=0.05, write_pj_bit=0.06, ret_pw_bit=2.0, hd_ret_pw_bit=2.0,
              ull_ret_pw_bit=1.0, reg_pj_bit=0.005,
              requant_pj=0.2, param_pj=0.3, weight_pj_byte=0.02, gated_residual=0.03, mac_area_um2=250.0,
              logic_leak_pw_um2=10.0, flop_pw_bit=30.0)
HOP = 0.01  # 100 hops per second: 1 pJ per hop = 1e-4 uW

# The public table of BC-ResNet-1 (docs/research/survey_bcresnet.md section 2.2), written out here on its own.
BCRESNET1 = dict(bands=40, head=dict(kernel=[5, 5], channels=16, freq_stride=2),
                 stages=[dict(blocks=2, channels=8, freq_stride=1, dilation=1),
                         dict(blocks=2, channels=12, freq_stride=2, dilation=2),
                         dict(blocks=4, channels=16, freq_stride=2, dilation=4),
                         dict(blocks=4, channels=20, freq_stride=1, dilation=8)],
                 tail=dict(kernel=[5, 5], channels=32), classes=12)


def by_name(an):
    return {r["name"]: r for r in an["nodes"]}


# ---------------------------------------------------------------- padding

def test_padding_rules():
    # same, 49 frames, 10 taps, stride 2: 25 outputs, total padding (25 - 1) x 2 + 10 - 49 = 9, 4 before
    assert sf.out_len(49, 10, 2, "same") == 25 and sf.pad_before(49, 10, 2, "same") == 4
    # same, 98 frames, 9 taps, stride 2: total 48 x 2 + 9 - 98 = 7, 3 before; 49 frames: total 8, 4 before
    assert sf.pad_before(98, 9, 2, "same") == 3 and sf.pad_before(49, 9, 2, "same") == 4
    # symmetric 5 taps: 2 before; 40 bands, stride 2: (40 + 4 - 5) // 2 + 1 = 20
    assert sf.pad_before(101, 5, 1, "symmetric") == 2 and sf.out_len(40, 5, 2, "symmetric") == 20
    # causal: everything before; valid: 5 bands and 5 taps leave one
    assert sf.pad_before(101, 17, 1, "causal") == 16 and sf.out_len(5, 5, 1, "valid") == 1
    with pytest.raises(ValueError):
        sf.pad_before(10, 3, 1, "reflect")


# ---------------------------------------------------------------- toy: a chain of two causal convolutions

def chain():
    return [Node("input", "input", cout=2, freq=1),
            Node("a", "conv", ("input",), cout=4, kt=3, pad_t="causal"),
            Node("b", "conv", ("a",), cout=3, kt=2, pad_t="causal")]


def test_chain_of_two_causal_convolutions():
    an = sf.analyse(chain(), 10)
    t = an["totals"]
    # lag 0: causal.  line: a keeps 2 frames of the input (2 B each) = 4 B, b keeps 1 frame of a (4 B) = 4 B
    assert t["lag"] == 0 and t["state_by_kind"] == dict(line=8, delay=0, window=0)
    assert t["state_bytes"] == t["state_bytes_producer"] == 8 and t["rings"] == 2
    # MAC: a = 3 taps x 2 channels x 4 outputs = 24, b = 2 x 4 x 3 = 24; weights the same; 4 + 3 outputs
    assert t["mac"] == 48 and t["weight_bytes"] == 48 and t["out_elems"] == 7 and t["param_sets"] == 7
    # G2: a reads 2 old frames (4 B) and the new one (2 B), b 1 old frame (4 B) and the new one (4 B);
    # the input (2 B) and a (4 B) go to their rings, b (3 B) to scratch
    assert t["g2"] == dict(state_read=8, state_write=6, fresh_read=6, scratch_write=3, read=14, written=9)
    # G1: the 8 held bytes are read and written once more per hop
    assert t["g1"]["moved"] == 8 and t["g1"]["state_read"] == 16 and t["g1"]["state_write"] == 8
    # both rings are read in full every hop (2 of 2 frames, 1 of 1): all held bytes are touched, none is cold;
    # the traffic is 8 B read + 6 B written over 8 B held
    assert t["touched_share"] == 1.0 and t["cold_bytes"] == 0 and t["touched_bytes"] == 8
    assert t["traffic_over_held"] == pytest.approx((8 + 6) / 8)
    # G0, window of 10 frames: 48 x 10 MAC; written 20 + 40 + 30; read 20 (by a) + 40 (by b);
    # live at most a (40) + b (30) = 70, plus the input window 20
    assert t["g0"]["mac"] == 480 and t["g0"]["written"] == 90 and t["g0"]["read"] == 60
    assert t["g0"]["peak_live"] == 70 and t["g0"]["held"] == 90 and t["g0"]["out_elems"] == 70
    # K = 6 (a) and 8 (b), half of the MAC each; filled share (24 x 6 / 32 + 24 x 8 / 32) / 48
    assert t["k_share"] == {"K<8": 0.5, "K 8..31": 0.5, "K=32": 0.0, "K>32": 0.0}
    assert t["filled_share"] == pytest.approx(0.21875)
    assert t["rates"] == 1 and t["busiest_over_mean"] == 1.0


def test_chain_settles_after_four_hops():
    an = sf.analyse(chain(), 10)
    n = by_name(an)
    # a reads frames q-2 .. q: first output from identical frames only q = 2, the first repeat at hop 3;
    # b reads a at q-1, q: first such output 3, the first repeat at hop 4
    assert (n["a"]["skip_hop"], n["b"]["skip_hop"]) == (3, 4)
    s = sf.settle(an)
    assert s["hops"] == 4 and s["first"] == 3 and s["order"] == [(3, ["a"]), (4, ["b"])]
    # smoothing over 3 decisions: two more hops
    assert sf.settle(an, 3)["hops"] == 6
    # the input ring (2 frames) holds identical frames after hop 1, the ring of a (1 frame) after hop 2
    assert [g["flag_hop"] for g in an["rings"]] == [1, 2]


# ---------------------------------------------------------------- toy: dilated convolution with an identity add

def residual(d=3):
    return [Node("input", "input", cout=4, freq=1),
            Node("dw", "dw", ("input",), kt=3, dt=d, pad_t="symmetric"),
            Node("add", "add", ("input", "dw"))]


def test_dilated_convolution_with_identity_add():
    an = sf.analyse(residual(3), 50)
    t = an["totals"]
    # ke = 3 x 2 + 1 = 7, 3 frames before and 3 after: lag d = 3; the identity waits d = 3 frames
    assert t["lag"] == 3 and by_name(an)["dw"]["la"] == 3
    # line 2 d x C = 6 x 4 = 24 B, delay d x C = 12 B; per producer the input is held once, 6 frames deep
    assert t["state_by_kind"] == dict(line=24, delay=12, window=0)
    assert t["state_by_kind_producer"] == dict(line=24, delay=0, window=0) and t["rings_producer"] == 1
    # MAC 3 taps x 4 channels; one add of 4 elements, not broadcast
    assert t["mac"] == 12 and t["add_elems"] == 4 and t["add_broadcast"] == 0
    # read: the convolution 2 old frames (8 B) and the new one (4 B), the add the delayed frame (4 B) and the
    # convolution's output (4 B); written: the input into two rings (8 B), two outputs to scratch (8 B)
    assert t["g2"]["state_read"] == 12 and t["g2"]["fresh_read"] == 8
    assert t["g2"]["state_write"] == 8 and t["g2"]["scratch_write"] == 8
    # not touched in a hop: 6 - 2 frames of the line ring, 3 - 1 of the delay ring, 4 B each
    assert t["cold_bytes"] == 24
    # touched: 2 frames of the line ring and 1 of the delay ring = 12 B of 36 B held; touched + cold = held
    assert t["touched_bytes"] == 12 and t["touched_share"] == pytest.approx(1 / 3)
    assert t["touched_bytes"] + t["cold_bytes"] == t["state_bytes"]
    # traffic: 12 B read + 8 B written per hop over 36 B held: another quantity than the touched share
    assert t["traffic_over_held"] == pytest.approx(20 / 36)
    # causal: lag 0, nothing waits, the line stays
    c = sf.analyse(sf.with_causal(residual(3)), 50)["totals"]
    assert c["lag"] == 0 and c["state_by_kind"] == dict(line=24, delay=0, window=0)


def simulate_residual(x, d, weights=(3, 5, 7)):
    """y[q] = x[q] + w0 x[q - d] + w1 x[q] + w2 x[q + d], output q produced at hop q + d (this file's own code)."""
    return {q + d: x[q] + weights[0] * x[q - d] + weights[1] * x[q] + weights[2] * x[q + d]
            for q in range(min(x) + d, max(x) - d + 1)}


def test_settle_against_a_simulation_and_the_weaker_condition():
    d = 3
    an = sf.analyse(residual(d), 50)
    # by hand: output q reads x[q - 3], x[q], x[q + 3]; it repeats the output before it when q - 4 >= 0, i.e.
    # from q = 4, produced at hop 4 + 3 = 7
    assert sf.settle(an)["hops"] == 7
    x = {t: (11 * t * t + 5 * t + 2) % 17 for t in range(-20, 0)}  # arbitrary frames before the quiet stretch
    x.update({t: 9 for t in range(0, 30)})  # constant from frame 0 on
    y = simulate_residual(x, d)
    assert all(y[h] == y[h - 1] for h in range(7, 20)) and y[6] != y[5]
    # the weaker condition (the ring holds identical frames and the newest frame equals the one before) is
    # already true at hop 6: the 6 frames x[0 .. 5] of the line ring are equal from hop 5 on and x[6] == x[5].
    # The output of hop 6 still differs from that of hop 5, so the run has to be one frame longer.
    line = next(g for g in an["rings"] if g["kind"] == "line")
    assert line["flag_hop"] == 5 and x[6] == x[5] and y[6] != y[5]


# ---------------------------------------------------------------- toy: skipping behind a stride in time

def behind_stride(kt):
    return [Node("input", "input", cout=1, freq=1),
            Node("s", "conv", ("input",), cout=1, kt=kt, st=2, pad_t="causal" if kt > 1 else "same")]


def simulate_stride(x, kt, weights=(3, 5, 7)):
    """Output q of a causal convolution with stride 2, produced at hop 2 q (this file's own code)."""
    return {2 * q: sum(w * x[2 * q - (kt - 1) + i] for i, w in enumerate(weights[:kt]))
            for q in range((min(x) + kt) // 2 + 1, max(x) // 2 + 1)}


def test_skip_behind_a_stride_in_time():
    # 3 taps, stride 2, causal: output q reads frames 2q - 2, 2q - 1, 2q.  It repeats output q - 1 (frames
    # 2q - 4 .. 2q - 2) when 2q - 4 .. 2q are identical: a run of ke + s = 3 + 2 = 5 frames, not ke + 1 = 4
    an = sf.analyse(behind_stride(3), 16)
    s = an["nodes"][1]
    assert (s["ke"], s["st"], s["skip_run"]) == (3, 2, 5)
    # the identical frames start at an even frame (0): output 2 (frames 2, 3, 4) repeats output 1 (0, 1, 2)
    # at hop 4, the fifth identical frame
    assert s["skip_hop"] == 4 and sf.settle(an)["hops"] == 4
    # they start at an odd frame (1): at hop 4 the run is 4 frames long (1 .. 4 = ke + 1), output 2 read
    # (2, 3, 4) = (b, b, b) but output 1 read (0, 1, 2) = (a, b, b): no skip.  Output 3 (4, 5, 6) repeats output 2
    # at hop 6, the sixth identical frame: 5 hops after the first of them
    odd = sf.analyse(behind_stride(3), 16, start=1)
    assert odd["nodes"][1]["skip_hop"] == 5 and odd["nodes"][1]["skip_run"] == 5
    assert sf.settle_range(behind_stride(3), 16) == (4, 5, [4, 5])
    # the counterexample, simulated: frames `a b b b b` at 0 .. 4
    x = {t: (7 * t * t + 3) % 13 + 20 for t in range(-12, 1)}
    x.update({t: 9 for t in range(1, 20)})
    y = simulate_stride(x, 3)
    assert x[0] != x[1] and y[4] != y[2] and y[6] == y[4] and all(y[h] == y[h - 2] for h in range(6, 18, 2))
    # start at frame 0: equal from hop 4 on
    x[0] = 9
    y = simulate_stride(x, 3)
    assert x[-1] != x[0] and y[4] == y[2] and y[2] != y[0]
    # a 1 x 1 shortcut with stride 2 reads frame 2q only: it repeats when frames 2q - 2 and 2q are equal, and
    # the frames between are not seen, so the run has to be ke + s = 1 + 2 = 3 frames (not 2)
    one = sf.analyse(behind_stride(1), 16)
    assert one["nodes"][1]["skip_run"] == 3 and one["nodes"][1]["skip_hop"] == 2
    assert sf.analyse(behind_stride(1), 16, start=1)["nodes"][1]["skip_hop"] == 3
    # without a stride ke + s is the ke + 1 of the dilated toy above (reach 7: hop 7 = the eighth frame)
    assert by_name(sf.analyse(residual(3), 50))["dw"]["skip_run"] == 8


# ---------------------------------------------------------------- toy: an add of three tensors

def three_way():
    return [Node("input", "input", cout=4, freq=1),
            Node("a", "conv", ("input",), cout=4), Node("b", "conv", ("input",), cout=4),
            Node("s1", "add", ("a", "b")), Node("s2", "add", ("s1", "input"))]


def test_add_of_three_tensors_in_one_step():
    an = sf.analyse(three_way(), 10)
    # s1 is held in no ring and read only by the add s2: its 4 elements are written and read again in G2
    assert an["totals"]["add_chain_elems"] == 4 and an["totals"]["add_elems"] == 8
    row = next(r for r in sf.form_rows(an, PRICES, HOP) if r["form"] == "F6c")
    # 4 B x (0.4 + 0.48) pJ per hop = 3.52 pJ = 3.52e-4 uW at 100 hops per second
    assert row["count"] == 4 and row["saving_uw"] == pytest.approx(3.52e-4)
    assert row["cls"] == "bit-exact" and row["flags"] == ["already in the built design"]
    # the public table: the sums of the first two tensors in its 8 blocks with an identity
    t = sf.analyse(sf.bcresnet_nodes(BCRESNET1), 101)["totals"]
    # blocks with an identity: stage 0 one (8 ch x 20 bands), stage 1 one (12 x 10), stage 2 three (16 x 5),
    # stage 3 three (20 x 5): 160 + 120 + 240 + 300 = 820 elements per hop
    assert t["add_chain_elems"] == 820
    # and the cold bytes of the review: 8,492 as G2 reads, + 100 frames x 32 B of the window with the running sum
    assert (t["cold_bytes"], t["cold_bytes_running"]) == (8492, 8492 + 100 * 32)
    assert t["touched_share_running"] == pytest.approx(1 - 11692 / 14752)
    # rings that have cold frames, one frame of each per hop: 1,788 B (the review's count)
    assert t["migrate_bytes"] == 1788 and t["migrate_bytes_running"] == 1788 + 32


# ---------------------------------------------------------------- toy: a strided layer

def strided(pad):
    return [Node("input", "input", cout=1, freq=1),
            Node("p", "conv", ("input",), cout=1),
            Node("a", "conv", ("p",), cout=2, kt=2, st=2, pad_t=pad),
            Node("b", "conv", ("a",), cout=3)]


def test_strided_layer_rates_and_busiest_hop():
    t = sf.analyse(strided("causal"), 8)["totals"]
    # p runs every hop (1 MAC); a (2 taps x 1 x 2 = 4 MAC) and b (2 x 3 = 6 MAC) every second hop
    assert t["periods"] == [1, 2] and t["rates"] == 2 and t["decision_hops"] == 2
    assert t["mac"] == pytest.approx(1 + (4 + 6) / 2)
    # the busy hop has 1 + 4 + 6 = 11 MAC, the other 1: busiest / mean = 11 / 6
    assert t["mac_busiest"] == 11 and t["busiest_over_mean"] == pytest.approx(11 / 6)
    # line: a keeps one frame of p (1 B); G1 moves it every hop
    assert t["state_bytes"] == 1 and t["g1"]["moved"] == 1
    # G0 over 8 frames: p 8 runs, a and b 4 runs: 8 + 16 + 24 MAC
    assert t["g0"]["mac"] == 48
    # same padding, 8 frames, 2 taps, stride 2: total (4 - 1) x 2 + 2 - 8 = 0, so the node looks 1 frame ahead
    s = sf.analyse(strided("same"), 8)
    assert s["totals"]["lag"] == 1 and by_name(s)["a"]["la"] == 1 and s["totals"]["mac_busiest"] == 11


def test_layer_list_with_a_strided_shortcut():
    layers = [dict(name="c1", kind="conv", kernel=[3, 1], cout=2),
              dict(name="a", kind="conv", kernel=[3, 1], stride=[2, 1], cout=4),
              dict(name="b", kind="conv", kernel=[3, 1], cout=4),
              dict(name="sc", kind="conv", kernel=[1, 1], stride=[2, 1], cout=4, input_of="a", add_with="b")]
    nodes, window = sf.layer_nodes([8, 1, 2], layers)
    an = sf.analyse(nodes, window)
    n = by_name(an)
    # same padding: c1 (8 frames, stride 1) 1 before, 1 ahead: lag 1.  a (8 frames, stride 2): total
    # 3 x 2 + 3 - 8 = 1, none before, 2 ahead: lag 1 + 2 = 3.  b (4 frames of 2 hops): 1 ahead: lag 3 + 2 = 5.
    assert (n["c1"]["lag"], n["a"]["lag"], n["b"]["lag"], n["sc"]["lag"]) == (1, 3, 5, 1)
    assert n["sc"]["inputs"] == "c1" and n["sc_add"]["inputs"] == "b+sc" and an["totals"]["lag"] == 5
    # the shortcut waits (5 - 1) hops = 2 of its frames (4 B each): 8 B of delay
    # line: 2 frames of the input (2 B), 2 frames of c1 (2 B), 2 frames of a (4 B): 4 + 4 + 8
    assert an["totals"]["state_by_kind"] == dict(line=16, delay=8, window=0)
    # the add follows a convolution of its shape that arrives last: its 4 elements (every second hop) can fold
    assert sf.foldable_add_elements(an["nodes"]) == pytest.approx(2.0)


# ---------------------------------------------------------------- toy: a mean over a window

def pooled():
    return [Node("input", "input", cout=3, freq=2),
            Node("pool", "mean_t", ("input",)),
            Node("fc", "conv", ("pool",), cout=2)]


def test_window_mean():
    an = sf.analyse(pooled(), 5)
    t = an["totals"]
    # the window keeps 5 frames of 2 x 3 = 6 B
    assert t["state_by_kind"] == dict(line=0, delay=0, window=30) and t["lag"] == 0
    # G2 reads the 4 old frames (24 B) and the new one (6 B); the classifier reads 3 B
    assert t["g2"]["state_read"] == 24 and t["g2"]["fresh_read"] == 9 and t["g2"]["state_write"] == 6
    # 3 x 2 MAC per hop and per decision of G0; 3 + 2 outputs
    assert t["mac"] == 6 and t["g0"]["mac"] == 6 and t["out_elems"] == 5 and t["g0"]["out_elems"] == 5
    # a constant input: the mean is computed from identical frames only at frame 4, repeats at hop 5
    assert sf.settle(an)["hops"] == 5
    f7 = next(r for r in sf.form_rows(an, PRICES, HOP) if r["form"] == "F7")
    # G2: 24 B x 8 x 0.05 pJ = 9.6 pJ per hop = 9.6e-4 uW.  Running sum: the oldest frame 6 B x 0.4 = 2.4 pJ, the
    # 3 sums of 4 B read and written 12 x (0.4 + 0.48) = 10.56 pJ: 1.296e-3 uW, retained 96 bit x 2 pW = 1.92e-4
    assert f7["count"] == 5 and f7["g2_uw"] == pytest.approx(9.6e-4)
    assert f7["dedicated_uw"] == pytest.approx(1.488e-3) and f7["saving_uw"] == pytest.approx(-5.28e-4)
    assert f7["additions_g2"] == 30 and f7["additions_running"] == 12
    # G2 reads or writes every frame of the window: nothing is cold.  With the running sum only the oldest frame
    # is read (and overwritten by the newest): 4 of the 5 frames, 24 B, are cold; touched 6 of 30 B
    assert t["cold_bytes"] == 0 and t["touched_share"] == 1
    assert t["cold_bytes_running"] == 24 and t["touched_share_running"] == pytest.approx(0.2)
    # frames moved to a cold store per hop: none in G2, the 6 B frame of the window with the running sum
    assert t["migrate_bytes"] == 0 and t["migrate_bytes_running"] == 6


# ---------------------------------------------------------------- the public table of BC-ResNet-1

def test_bcresnet1_table_hand_checks():
    an = sf.analyse(sf.bcresnet_nodes(BCRESNET1), 101)
    t, rows = an["totals"], an["nodes"]
    # decision lag 58 = 2 (head) + 2 x 1 + 2 x 2 + 4 x 4 + 4 x 8 = 54 (twelve dilated convolutions) + 2 (5 x 5)
    assert t["lag"] == 58
    assert sum(r["la"] for r in rows if r["name"].endswith("dw_t")) == 54
    assert by_name(an)["head"]["la"] == 2 and by_name(an)["tail.dw"]["la"] == 2
    # line: blocks 2 d C = 2 x (2 x 8) + 2 x (4 x 12) + 4 x (8 x 16) + 4 x (16 x 20) = 1,920; head 4 x 40 = 160;
    # last depthwise 4 x 20 x 5 = 400.  window 101 x 32.
    line = {g["reader"]: g["bytes"] for g in an["rings"] if g["kind"] == "line"}
    assert sum(v for k, v in line.items() if k.endswith("dw_t")) == 1920
    assert line["head"] == 160 and line["tail.dw"] == 400
    assert t["state_by_kind"]["line"] == 2480 and t["state_by_kind"]["window"] == 3232
    # delay, two tensors wait in the 8 blocks with an identity: C F d per block = 2 x 160 + 2 x 240 + 4 x 320 +
    # 4 x 800 = 5,280, and once more for 160 + 240 + 3 x 320 + 3 x 800 = 3,760
    assert t["state_by_kind"]["delay"] == 9040 and t["state_bytes"] == 14752 and t["rings"] == 35
    early = sf.analyse(sf.bcresnet_nodes(BCRESNET1, "early"), 101)["totals"]
    assert early["state_by_kind"]["delay"] == 5280 and early["lag"] == 58 and early["rings"] == 27
    # work per hop (hand sums of the table): 24,956 MAC with the classifier (384), 6,804 weights, 2,692 outputs
    # of convolutions + 2,100 adds + 184 means + 184 look-ups + 32 pooled = 5,192; 1,280 of the adds broadcast
    assert t["mac"] == 24956 and t["weight_bytes"] == 6804 and t["out_elems"] == 5192
    assert sum(r["out_elems"] for r in rows if r["mac"]) == 2692 and rows[-1]["mac"] == 384
    assert t["add_elems"] == 2100 and t["add_broadcast"] == 1280 and t["param_sets"] == 688
    # the window: 101 x (24,956 - 384) + 384
    assert t["g0"]["mac"] == 2482156
    # no stride in time: one rate
    assert t["periods"] == [1] and t["busiest_over_mean"] == 1.0


def test_bcresnet1_table_causal_steps():
    nodes = sf.bcresnet_nodes(BCRESNET1)
    got = []
    for tags in (["d8"], ["d8", "d4"], ["d8", "d4", "d2"], ["d8", "d4", "d2", "d1"], None):
        t = sf.analyse(sf.with_causal(nodes, tags), 101)["totals"]
        got.append((t["lag"], t["state_by_kind"]["delay"], t["state_by_kind"]["line"]))
    # lag 58 - 32 = 26, - 16 = 10, - 4 = 6, - 2 = 4, and 0 with head and last depthwise.  Delay left (reference
    # order): d1 160 + 2 x 160 = 480; d2 240 + 2 x 240 = 720; d4 320 + 3 x 640 = 2,240.  The line stays.
    assert got == [(26, 3440, 2480), (10, 1200, 2480), (6, 480, 2480), (4, 0, 2480), (0, 0, 2480)]


def test_bcresnet1_table_settle_chains_and_folding():
    an = sf.analyse(sf.bcresnet_nodes(BCRESNET1), 101)
    # reach 58 frames to each side; the last convolution output computed from identical frames only is index 58,
    # the mean over 101 of them index 158, produced at hop 158 + 58 = 216: nothing to compute from hop 217
    assert sf.settle(an)["hops"] == 217 and sf.settle(an, 10)["hops"] == 226
    # the head (2 before, lag 2) repeats from hop (2 + 1) + 2 = 5
    assert sf.settle(an)["first"] == 5
    # depthwise -> look-up -> 1 x 1 in the twelve blocks (2 x 184 elements) and the last depthwise (20): all
    # tiles (8 .. 20 channels) fit a column of 32
    assert sf.chain_elements(an["nodes"]) == (388, 0, [])
    # no add of the reference order follows a convolution of its shape that arrives last; in the early order
    # x + f2 does, in the 8 blocks with an identity: 160 + 240 + 3 x 80 + 3 x 100 = 820 elements
    assert sf.foldable_add_elements(an["nodes"]) == 0
    assert sf.foldable_add_elements(sf.analyse(sf.bcresnet_nodes(BCRESNET1, "early"), 101)["nodes"]) == 820
    with pytest.raises(ValueError):
        sf.bcresnet_nodes(BCRESNET1, "late")


def test_wide_tile_does_not_fit():
    nodes = [Node("input", "input", cout=64, freq=5), Node("dw", "dw", ("input",), kt=3, kf=3),
             Node("pw", "conv", ("dw",), cout=64)]
    fit, wide, names = sf.chain_elements(sf.analyse(nodes, 25)["nodes"])
    # 5 x 64 depthwise outputs per hop, tile 64 > 32
    assert (fit, wide, names) == (0, 320, ["dw"])


# ---------------------------------------------------------------- recurrent

def test_recurrent_totals():
    t = sf.recurrent_totals([(164, 308), (164, 154), (154, 12)], 790, 25, once=1)
    # 164 x 308 + 164 x 154 = 75,768 and 154 x 12 = 1,848 MAC per step; the window 25 x 75,768 + 1,848
    assert t["mac"] == 77616 and t["g0"]["mac"] == 1896048 and t["out_elems"] == 474
    assert t["state_bytes"] == 790 and t["state_by_kind"] is None and t["touched_share"] is None
    assert t["g1"]["state_read"] == t["g2"]["state_read"] == 790 and t["k_share"]["K>32"] == 1.0


# ---------------------------------------------------------------- prices

def test_group_uw_by_hand():
    c = dict(mac=1000, state_read=100, state_write=50, fresh_read=10, scratch_write=20, held=200, out_elems=30,
             param_sets=5, weights_read=40)
    g = sf.group_uw(c, PRICES, 100)
    # per hop in pJ: compute 60; state 100 x 0.4 + 50 x 0.48 = 64; scratch 4 + 9.6 = 13.6; requant 6; parameters
    # 1.5; weights 0.8; x 1e-4 uW.  retention 1,600 bit x 2 pW = 3.2e-3 uW
    assert g["compute"] == pytest.approx(6e-3) and g["state_traffic"] == pytest.approx(6.4e-3)
    assert g["scratch_traffic"] == pytest.approx(1.36e-3) and g["state_retention"] == pytest.approx(3.2e-3)
    assert g["requant"] == pytest.approx(6e-4) and g["parameters"] == pytest.approx(1.5e-4)
    assert g["weights"] == pytest.approx(8e-5) and g["total"] == pytest.approx(0.01779)


def test_first_order_of_the_chain():
    fo = sf.first_order(sf.analyse(chain(), 10)["totals"], PRICES, HOP)
    # G2 state traffic 8 x 0.4 + 6 x 0.48 = 6.08 pJ; G1 16 x 0.4 + 8 x 0.48 = 10.24 pJ; the rest is equal
    assert fo["g2"]["state_traffic"] == pytest.approx(6.08e-4) and fo["g1"]["state_traffic"] == pytest.approx(1.024e-3)
    assert fo["g1"]["total"] - fo["g2"]["total"] == pytest.approx(4.16e-4)
    # G0: one decision per hop, 480 MAC x 0.06 pJ = 28.8 pJ; nothing counts as state traffic
    assert fo["g0"]["compute"] == pytest.approx(2.88e-3) and fo["g0"]["state_traffic"] == 0
    for d in fo.values():
        assert d["total"] == pytest.approx(sum(d[k] for k in sf.GROUPS))


def test_form_rows_of_the_residual_toy():
    an = sf.analyse(residual(3), 50)
    rows = {r["form"]: r for r in sf.form_rows(an, PRICES, HOP)}
    # F1: G1 moves 36 B: (36 x 0.4 + (36 - 8) x 0.48) pJ more than G2 = 27.84 pJ
    assert rows["F1"]["count"] == 36 and rows["F1"]["saving_uw"] == pytest.approx(27.84e-4) and rows["F1"]["comparator"]
    # F2 is a count, not a structure: 24 cold bytes, no saving claimed
    assert rows["F2"]["count"] == 24 and rows["F2"]["saving_uw"] is None and rows["F2"]["cls"] == "count"
    # F2a: the whole state, 36 B = 288 bit, at 1 pW instead of 2 pW; not a data-flow form, in the built design
    assert rows["F2a"]["count"] == 36 and rows["F2a"]["saving_uw"] == pytest.approx(288e-6)
    assert rows["F2a"]["flags"] == ["not a data-flow form", "already in the built design"]
    # F2b: both rings have cold frames; one frame of each (4 B + 4 B) is read and written once more per hop:
    # 8 x (0.4 + 0.48) = 7.04 pJ, against the retention of the 24 cold bytes, 192 bit x 1 pW.  The row is ranked
    # against F2a, the whole state in the low-leakage cell: 192 - 704 - 288 = -800 e-6 uW; against a store all in
    # the HD cell it is 192 - 704 = -512 e-6 uW, a second number
    assert rows["F2b"]["count"] == 8 and rows["F2b"]["extra_traffic_uw"] == pytest.approx(7.04e-4)
    assert rows["F2b"]["retention_uw"] == pytest.approx(192e-6)
    assert rows["F2b"]["saving_uw"] == rows["F2b"]["against_f2a_uw"] == pytest.approx(-800e-6)
    assert rows["F2b"]["against_all_hd_uw"] == pytest.approx(-512e-6) and "F2a" in rows["F2b"]["against"]
    assert rows["F2b"]["g2_uw"] == pytest.approx(288e-6)   # the comparator: 288 bit at 1 pW
    assert rows["F2b"]["flags"] == ["not a data-flow form"]
    # F3b: the input is held twice (12 B of delay): 96 bit x 2 pW, and written twice (4 B x 0.48 pJ per hop)
    assert rows["F3b"]["count"] == 12 and rows["F3b"]["saving_uw"] == pytest.approx(192e-6 + 1.92e-4)
    # F6: 4 elements x (2 x 0.4 + 0.48) pJ = 5.12 pJ as its own step; the add follows the convolution: folded,
    # the output of the convolution is neither written nor read again, 4 x (0.4 + 0.48) = 3.52 pJ saved (the
    # start value is still read)
    assert rows["F6"]["count"] == 4 and rows["F6"]["g2_uw"] == pytest.approx(5.12e-4)
    assert rows["F6"]["saving_uw"] == pytest.approx(3.52e-4)
    assert rows["F6"]["cls"] == "accuracy re-check"
    # F8: 12 weight bytes = 1 word; counter and general address clock the same bit: no saving
    assert rows["F8"]["words"] == 1 and rows["F8"]["saving_uw"] == 0
    # the pure function knows no source: the script fills `known as` from the notes
    assert all(r["known_as"] == "" and r["known_as_mark"] == "no source in the notes" for r in rows.values())
    assert set(rows) == {"F1", "F2", "F2a", "F2b", "F3b", "F4", "F5", "F6", "F6b", "F6c", "F7", "F8", "F8b", "F9",
                         "F10"}
    # one add of two tensors: nothing is the first half of an add of three
    assert rows["F6c"]["count"] == 0 and rows["F6c"]["saving_uw"] == 0
    assert {f for f, r in rows.items() if "already in the built design" in r["flags"]} == {"F2a", "F6b", "F6c", "F7"}
    # F8b: the line ring is read at 2 taps (8 B x 0.4 pJ) and written (4 B x 0.48 pJ): 5.12 pJ per hop; the delay
    # ring 4 B read and 4 B written: 3.52 pJ.  Together the state traffic of G2 (12 x 0.4 + 8 x 0.48 = 8.64 pJ)
    k = rows["F8b"]["by_kind"]
    assert k["line"]["traffic_uw"] == pytest.approx(5.12e-4) and k["delay"]["traffic_uw"] == pytest.approx(3.52e-4)
    assert (k["line"]["bytes"], k["delay"]["bytes"], k["window"]["bytes"]) == (24, 12, 0)
    assert rows["F8b"]["saving_at_most_per_alpha_uw"] == pytest.approx(8.64e-4) and rows["F8b"]["saving_uw"] is None
    assert rows["F8b"]["bound"] == "upper"
    assert rows["F8b"]["count"] == 36 and rows["F6b"]["count"] == 0


def test_broadcast_operand():
    # 4 rows of frequency, 3 channels: the mean over frequency (3 values per frame) is added back to every row
    nodes = [Node("input", "input", cout=3, freq=4), Node("m", "mean_f", ("input",)),
             Node("add", "add", ("input", "m"))]
    an = sf.analyse(nodes, 10)
    t = an["totals"]
    # 12 elements added, all broadcast; the operand is read once per element in G2 (12 reads) for 3 values
    assert t["add_elems"] == 12 and t["add_broadcast"] == 12 and (t["bcast_reads"], t["bcast_values"]) == (12, 3)
    # G2 reads: the mean 12 B, the add 12 B of the input and 12 reads of the operand
    assert t["g2"]["fresh_read"] == 36
    f = next(r for r in sf.form_rows(an, PRICES, HOP) if r["form"] == "F6b")
    # 12 reads x 0.4 pJ = 4.8 pJ per hop against 3 x 0.4 = 1.2 pJ: 3.6e-4 uW saved, the same values in the same order
    assert f["g2_uw"] == pytest.approx(4.8e-4) and f["dedicated_uw"] == pytest.approx(1.2e-4)
    assert f["saving_uw"] == pytest.approx(3.6e-4) and f["cls"] == "bit-exact" and f["reads_once_per_channel"] == 3
    # the public table: 1,280 broadcast elements for 2 x 8 + 2 x 12 + 4 x 16 + 4 x 20 = 184 values per hop
    b = sf.analyse(sf.bcresnet_nodes(BCRESNET1), 101)["totals"]
    assert (b["bcast_reads"], b["bcast_values"]) == (1280, 184)
    # touched and cold of the public table: 14,752 B held, 8,492 B cold (hand: rings of 2 d frames keep 2 d - 2
    # cold, delay rings of d frames d - 1), so 6,260 B touched
    assert b["cold_bytes"] == 8492 and b["touched_bytes"] == 6260 and b["touched_share"] == pytest.approx(6260 / 14752)


def test_variant_saving():
    base, causal = sf.analyse(residual(3), 50), sf.analyse(sf.with_causal(residual(3)), 50)
    v = sf.variant_saving(base, causal, PRICES, HOP)
    # 12 B of delay less: 96 bit x 2 pW retention = 1.92e-4 uW, and the input is written into one ring instead
    # of two: 4 B x 0.48 pJ per hop = 1.92e-4 uW.  The read of the waiting frame becomes a read of the new one.
    assert v["state_bytes_removed"] == 12 and v["lag_removed"] == 3 and v["lag"] == 0
    assert v["saving_uw"] == pytest.approx(3.84e-4)


def test_address_bits():
    # 187 words: 8 address bits; a one-hot ring has 187 flip-flops
    b = sf.address_bits(187)
    assert (b["general"], b["counter"], b["one_hot"], b["one_hot_gated"]) == (8, 8, 187, 2)
    assert b["counter_gated"] == pytest.approx(2 - 1 / 128) and b["one_hot"] > b["counter"]


# ---------------------------------------------------------------- 3a

def test_quiet_levels_of_the_chain():
    an = sf.analyse(chain(), 10)
    lv = sf.quiet_levels(an, PRICES, HOP)
    g2 = sf.first_order(an["totals"], PRICES, HOP)["g2"]["total"]
    # comparators: one frame per ring, 2 + 4 B x 0.4 pJ = 2.4 pJ; counters: 2 bit (2 frames) + 1 bit (1 frame)
    # x 0.005 pJ = 0.015 pJ
    assert lv["counter_bits"] == 3 and lv["compared_bytes"] == 6
    assert lv["overhead_uw"] == pytest.approx(2.415e-4) and lv["active_uw"] == pytest.approx(g2 + 2.415e-4)
    # settled i: 64 bit retained (1.28e-4 uW) + the input frame compared (2 B x 0.4 pJ = 8e-5 uW)
    assert lv["settled_uw"]["i"] == pytest.approx(2.08e-4)
    # ii: one frame per ring 48 bit x 2 pW = 9.6e-5, 3 % of 1.28e-4 = 3.84e-6, the input compared 8e-5
    assert lv["settled_uw"]["ii"] == pytest.approx(1.7984e-4) and lv["settled_uw"]["iii"] == lv["settled_uw"]["ii"]
    # restart: 64 bit x 0.06 pJ
    assert lv["restart_pj"] == dict(i=0.0, ii=pytest.approx(3.84), iii=pytest.approx(3.84))


def test_quiet_profile_of_the_chain():
    an = sf.analyse(chain(), 10)
    pr = sf.quiet_profile(an, PRICES, HOP)
    # per hop in pJ.  input: its frame (2 B x 0.48 = 0.96) is no longer written once its ring holds identical
    # frames (after hop 1): from hop 2.  a: 24 MAC x 0.06 + 4 requant x 0.2 + 4 sets x 0.3 + 24 weights x 0.02 +
    # 6 B read x 0.4 = 6.32, stops at hop 3, and its frame (4 B x 0.48 = 1.92) with it.  b: 1.44 + 0.6 + 0.9 + 0.48
    # + 8 B x 0.4 = 6.62 and its frame 1.44, at hop 4.  G2 = 17.26 pJ per hop + 64 bit x 2 pW = 18.54e-4 uW.
    assert pr["settle"] == 4 and pr["g2_uw"] == pytest.approx(18.54e-4) and pr["nodes"] == 2
    assert [s["n"] for s in pr["steps"]] == [0, 2, 3, 4] and [s["nodes"] for s in pr["steps"]] == [0, 0, 1, 2]
    assert [s["share_i"] for s in pr["steps"]] == pytest.approx([0, 0.96 / 18.54, 9.2 / 18.54, 17.26 / 18.54])
    # level ii, from the settle count on: retention 1.28 less one frame per ring (0.96) and 3 % of it (0.0384)
    assert pr["steps"][-1]["share_ii"] == pytest.approx((17.26 + 0.2816) / 18.54)
    assert pr["steps"][-2]["share_ii"] == pr["steps"][-2]["share_i"]
    # what is left at the end is the retention (level i), and the settled power of quiet_levels less the compare
    lv = sf.quiet_levels(an, PRICES, HOP)
    assert pr["g2_uw"] * (1 - pr["steps"][-1]["share_i"]) == pytest.approx(1.28e-4)
    assert pr["g2_uw"] * (1 - pr["steps"][-1]["share_ii"]) + 8e-5 == pytest.approx(lv["settled_uw"]["ii"])
    assert sf.stopped_share(pr["steps"], 1) == 0 and sf.stopped_share(pr["steps"], 3) == pytest.approx(9.2 / 18.54)
    assert sf.stopped_share(pr["steps"], 99) == pytest.approx(17.26 / 18.54)


def test_mean_stopped_share_of_run_lengths():
    steps = [dict(n=0, share_i=0.0), dict(n=2, share_i=0.5), dict(n=4, share_i=1.0)]
    # a run of 3 identical frames: positions 0, 1, 2 -> 0 + 0 + 0.5; a run of 6: 0 + 0 + 0.5 + 0.5 + 1 + 1 = 3;
    # over 20 hops in all: 3.5 / 20
    assert sf.mean_stopped_share([3, 6], steps, 20) == pytest.approx(0.175)
    assert sf.mean_stopped_share({3: 1, 6: 1}, steps, 20) == pytest.approx(0.175)
    # two runs of 2 never reach the first step; a run of 1,000 is 2 x 0.5 + 996 x 1 = 997 of 1,000 hops
    assert sf.mean_stopped_share({2: 2}, steps, 20) == 0
    assert sf.mean_stopped_share([1000], steps, 1000) == pytest.approx(0.997)


def test_which_hops_of_a_run_skip_which_node():
    # chain: a has 3 taps, b has 2 taps on a, both causal, no stride.  Position 0 is the first frame of the run
    # and is not a repeat.  a at position p reads frames p - 2 .. p and repeats when p - 3 .. p are equal: from
    # position 3, the fourth frame (ke + 1).  b reads a(p - 1), a(p); a holds its final value from position 2 on,
    # so b(3) is the first b from final values only and b repeats from position 4
    an = sf.analyse(chain(), 10)
    assert sf.run_skips(an, 6) == dict(a=[3, 4, 5], b=[4, 5])
    assert sf.run_skips(an, 4) == dict(a=[3], b=[]) and sf.run_skips(an, 3) == dict(a=[], b=[])
    assert sf.run_skips(an, 1) == dict(a=[], b=[])
    # 3 taps, stride 2: ke + s = 5 frames.  A run of 7 frames starting at an even frame: the node runs at
    # positions 0, 2, 4, 6 and skips at 4 and 6.  Starting at an odd frame it runs at positions 1, 3, 5: the run
    # at 3 reads (1, 2, 3) but the one before read the frame before the run, so only the run at 5 is skipped
    assert sf.run_skips(sf.analyse(behind_stride(3), 16), 7) == dict(s=[4, 6])
    assert sf.run_skips(sf.analyse(behind_stride(3), 16, start=1), 7) == dict(s=[5])
    # the 1 x 1 shortcut with stride 2 needs 3 frames: positions 2, 4, 6 from an even start; 3, 5 from an odd one
    assert sf.run_skips(sf.analyse(behind_stride(1), 16), 7) == dict(s=[2, 4, 6])
    assert sf.run_skips(sf.analyse(behind_stride(1), 16, start=1), 7) == dict(s=[3, 5])


def test_expected_share_of_a_run_length_histogram_on_the_chain():
    # the profile of the chain (test above), in pJ per hop of the 18.54 of G2: 0 at positions 0 and 1, 0.96 at 2
    # (the input frame no longer written), 9.2 at 3 (a skipped), 17.26 from 4 on (b skipped)
    pr = sf.quiet_profile(sf.analyse(chain(), 10), PRICES, HOP)
    # five runs of 1 frame: 0.  Two runs of 3: positions 0, 1, 2 -> 0.96 each.  One run of 6: 0 + 0 + 0.96 + 9.2
    # + 17.26 + 17.26 = 44.68.  17 frames in all: (2 x 0.96 + 44.68) / 18.54 / 17 = 46.6 / 315.18
    hist = {1: 5, 3: 2, 6: 1}
    assert sf.mean_stopped_share(hist, pr["steps"], 17) == pytest.approx(46.6 / 315.18)
    assert 46.6 / 315.18 == pytest.approx(0.147852, rel=1e-5)
    # frames that never repeat give nothing; one endless run tends to the settled share 17.26 / 18.54
    assert sf.mean_stopped_share({1: 17}, pr["steps"], 17) == 0
    assert sf.mean_stopped_share({100000: 1}, pr["steps"], 100000) == pytest.approx(17.26 / 18.54, rel=1e-4)


def test_bounds_from_the_share_of_frames_at_a_position_or_later():
    steps = [dict(n=0, share_i=0.0), dict(n=2, share_i=0.5), dict(n=4, share_i=1.0)]
    # 20 frames: a run of 3, a run of 6, eleven single frames.  Frames at position >= 1 .. 7 (counted from 1):
    # 20, 7, 5, 3, 2, 1, 0.  The first step counts the frames at position >= 3 (index 2), the second those at
    # position >= 5: 0.5 x 5 / 20 + 0.5 x 2 / 20 = 0.175, the mean of the test above
    full = sf.position_share_bounds(steps, [1, 2, 3, 4, 5, 6, 7], [1, 0.35, 0.25, 0.15, 0.1, 0.05, 0])
    assert full == (pytest.approx(0.175), pytest.approx(0.175))
    # only positions 1, 2, 4, 8 known: >= 3 lies between >= 4 (0.15) and >= 2 (0.35), >= 5 between >= 8 (0) and
    # >= 4 (0.15): lower 0.5 x 0.15 + 0 = 0.075, upper 0.5 x 0.35 + 0.5 x 0.15 = 0.25
    lower, upper = sf.position_share_bounds(steps, [1, 2, 4, 8], [1, 0.35, 0.15, 0])
    assert lower == pytest.approx(0.075) and upper == pytest.approx(0.25)


def waiting():
    """A chain whose first output waits in a ring of three frames: the ring is not settled when its producer stops."""
    return [Node("input", "input", cout=2, freq=1),
            Node("a", "conv", ("input",), cout=4, kt=3, pad_t="causal"),
            Node("c", "conv", ("a",), cout=3, kt=4, pad_t="causal")]


def test_stopping_by_count_on_a_ring_that_settles_after_its_producer():
    an = sf.analyse(waiting(), 10)
    n = by_name(an)
    # a repeats from hop 3 (as in the chain).  c reads a at q-3 .. q and a is the same from frame 2 on: its first
    # output from identical frames only is 5, the first repeat 6.  The ring of a keeps 3 frames: it holds
    # identical frames after hop 2 + 3 - 1 = 4, so its write stops at hop 5, two hops after a was last computed
    assert (n["a"]["skip_hop"], n["a"]["write_stop_hop"], n["c"]["skip_hop"]) == (3, 5, 6)
    assert n["input"]["write_stop_hop"] == 2 and [g["frames"] for g in an["rings"]] == [2, 3]
    # per hop in pJ.  input frame written 0.96.  a: 6.32 of work (the chain's), its frame 4 B x 0.48 = 1.92.
    # c: 48 MAC x 0.06 + 3 x 0.2 + 3 x 0.3 + 48 x 0.02 + 16 B read x 0.4 = 11.74, its frame 3 B x 0.48 = 1.44.
    # G2 = 22.38 pJ per hop + 16 B x 8 x 2 pW = 24.94e-4 uW
    compare = sf.quiet_profile(an, PRICES, HOP)
    assert compare["g2_uw"] == pytest.approx(24.94e-4) and compare["copy"] is None and compare["run_copy"] is None
    assert [s["n"] for s in compare["steps"]] == [0, 2, 3, 5, 6]
    assert [s["share_i"] * 24.94 for s in compare["steps"]] == pytest.approx([0, 0.96, 7.28, 9.2, 22.38])
    # by count, plain ring: in hops 3 and 4 the frame of a is not computed and still written, so the frame before
    # is read and copied: 4 B x 0.4 = 1.6 pJ back in those two hops
    count = sf.quiet_profile(an, PRICES, HOP, structure="count")
    assert [s["n"] for s in count["steps"]] == [0, 2, 3, 5, 6]
    assert [s["share_i"] * 24.94 for s in count["steps"]] == pytest.approx([0, 0.96, 5.68, 9.2, 22.38])
    assert count["copy"] == dict(nodes=1, bytes_per_hop_max=4, at_hop=3, uw_max=pytest.approx(1.6e-4), first_hop=3,
                                 last_hop=5)
    # rings with repeat flags: a repeated frame is not written.  The input's write stops at hop 1, a's with a
    assert sf.quiet_profile(an, PRICES, HOP, structure="compare")["steps"] == compare["steps"]
    flagged = sf.quiet_profile(an, PRICES, HOP, structure="count_flagged")
    assert [s["n"] for s in flagged["steps"]] == [0, 1, 3, 6]
    assert [s["share_i"] * 24.94 for s in flagged["steps"]] == pytest.approx([0, 0.96, 9.2, 22.38])
    # one copy per run and ring: the input ring (2 B) for a run longer than 1, the ring of a (4 B) longer than 3
    assert flagged["run_copy"] == [dict(n=1, bytes=2), dict(n=3, bytes=4)]
    hist = {1: 5, 3: 2, 6: 1}
    assert sf.run_copy_bytes(hist, flagged["run_copy"]) == 2 * 2 + (2 + 4)
    assert sf.run_copy_bytes([1, 1, 2, 4], flagged["run_copy"]) == 2 + 6
    # expected share over five runs of 1, two of 3, one of 6 (17 frames), pJ of the 24.94:
    # plain: 2 x 0.96 + (0.96 + 5.68 + 5.68 + 9.2) = 23.44; flagged: 2 x 1.92 + (0.96 x 2 + 9.2 x 3) = 33.36
    assert sf.mean_stopped_share(hist, count["steps"], 17) == pytest.approx(23.44 / 24.94 / 17)
    assert sf.mean_stopped_share(hist, flagged["steps"], 17) == pytest.approx(33.36 / 24.94 / 17)
    assert sf.step_frames(hist, count["steps"]) == [11, 3, 2, 1, 0]
    with pytest.raises(ValueError):
        sf.quiet_profile(an, PRICES, HOP, structure="flags")


def test_what_the_three_stopping_structures_cost():
    an = sf.analyse(waiting(), 10)
    g2 = 24.94e-4
    # every written frame compared: one frame per ring read, 2 + 4 B x 0.4 pJ = 2.4 pJ per hop; run counters of
    # 2 bit (2 frames) and 3 bit (3 frames) x 0.005 pJ = 0.025 pJ
    lv = sf.quiet_levels(an, PRICES, HOP)
    assert lv["counter_bits"] == 5 and lv["overhead_uw"] == pytest.approx(2.425e-4) and lv["flag_bits"] is None
    assert lv["overhead_parts"] == dict(compare_read=pytest.approx(2.4e-4), run_counters=pytest.approx(2.5e-6))
    # by count: the input frame read, 2 B x 0.4 pJ x 100 per s = 8e-5 uW; one counter up to 6 (the settle count):
    # 3 bit, clocked 3 x 0.005 pJ x 100 = 1.5e-6 uW, leaking 3 x 30 pW = 9e-5 uW
    lv = sf.quiet_levels(an, PRICES, HOP, "count")
    assert (lv["largest_threshold"], lv["counter_bits"], lv["compared_bytes"]) == (6, 3, 2)
    assert lv["overhead_parts"] == dict(input_read=pytest.approx(8e-5), counter_clock=pytest.approx(1.5e-6),
                                        counter_leak=pytest.approx(9e-5))
    assert lv["overhead_uw"] == pytest.approx(1.715e-4) and lv["active_uw"] == pytest.approx(g2 + 1.715e-4)
    # settled i: 128 bit retained (2.56e-4), the input still compared (8e-5), the counter leaks (9e-5)
    assert lv["settled_uw"]["i"] == pytest.approx(4.26e-4)
    # ii: one frame per ring 48 bit x 2 pW = 9.6e-5, 3 % of 2.56e-4 = 7.68e-6, and the same 1.7e-4
    assert lv["settled_uw"]["ii"] == pytest.approx(2.7368e-4)
    # with 3 smoothed decisions the largest threshold is 8: one bit more
    assert sf.quiet_levels(an, PRICES, HOP, "count", 3)["counter_bits"] == 4
    # flags: one per slot, 2 + 3 = 5 bit x 2 pW = 1e-5 uW, and one flag written per frame and ring:
    # 2 x 0.06 pJ x 100 = 1.2e-5 uW
    fl = sf.quiet_levels(an, PRICES, HOP, "count_flagged")
    assert fl["flag_bits"] == 5 and fl["overhead_uw"] == pytest.approx(1.935e-4)
    assert fl["overhead_parts"]["flag_retention"] == pytest.approx(1e-5)
    assert fl["overhead_parts"]["flag_write"] == pytest.approx(1.2e-5)
    assert fl["settled_uw"]["i"] == pytest.approx(4.36e-4)
    assert fl["restart_pj"] == lv["restart_pj"] == dict(i=0.0, ii=pytest.approx(7.68), iii=pytest.approx(7.68))


def test_ring_forms_and_metadata_bits_by_hand():
    # one frame: no metadata.  Up to 4 frames: the mask form.  Longer: the gap form when the producer's count leaves
    # no copy (frames - 2 - count // period <= 0), else the mask form
    assert [sf.ring_form(w, 200) for w in (1, 2, 3, 4, 5, 8, 16, 101)] == ["none", "mask", "mask", "mask"] + ["gap"] * 4
    assert sf.ring_form(8, 6) == "gap" and sf.ring_form(8, 5) == "mask"          # 8 - 2 - 6 = 0; 8 - 2 - 5 = 1
    assert sf.ring_form(16, 8, 2) == "mask" and sf.ring_form(16, 28, 2) == "gap"  # 16 - 2 - 4 = 10; 16 - 2 - 14 = 0
    assert sf.ring_form(101, 117) == "gap" and sf.ring_form(101, 5) == "mask"
    assert sf.ring_form(1, 1) == "none" and sf.ring_form(4, 1) == "mask"          # the ring of an input, 4 frames
    # bits: the pointer has ceil(log2 frames) bits; the gap form adds k and f of the same width, the mask form
    # frames - 1 boundary bits.  2 frames: 1 + 1; 4: 2 + 3; 8: 3 + 6; 16: 4 + 8; 101: 7 + 14; 8 as a mask: 3 + 7
    bits = lambda w, form: gr.register_bits(w, form)["total"]  # noqa: E731
    assert [bits(w, f) for w, f in ((1, "gap"), (2, "mask"), (4, "mask"), (8, "gap"), (16, "gap"), (101, "gap"),
                                    (8, "mask"))] == [0, 2, 5, 9, 12, 21, 10]
    # the rings of the scheme's network as published, by depth: 3 of 1 frame, 5 of 2, 11 of 4, 11 of 8, 4 of 16 and
    # one of 101; with every producer's count long enough: 0 + 5 x 2 + 11 x 5 + 11 x 9 + 4 x 12 + 21 = 233 bit;
    # all in the gap form 3 x (5 x 1 + 11 x 2 + 11 x 3 + 4 x 4 + 7) = 3 x 83 = 249
    depths = {1: 3, 2: 5, 4: 11, 8: 11, 16: 4, 101: 1}
    form = {w: "gap" if sf.ring_form(w, 200) == "none" else sf.ring_form(w, 200) for w in depths}
    assert sum(n * bits(w, form[w]) for w, n in depths.items()) == 10 + 55 + 99 + 48 + 21 == 233
    assert sum(n * bits(w, "gap") for w, n in depths.items()) == 3 * 83 == 249
    # one shared pointer per depth of a plain design: 0 + 1 + 2 + 3 + 4 + 7
    assert sum(gr.pointer_bits(w) for w in depths) == 17


@pytest.mark.parametrize("frames", [2, 3, 4, 5, 6, 9, 16, 33])
def test_the_form_taken_never_copies_and_reads_what_a_plain_ring_reads(frames):
    # the producer repeats when the input has been the same for `count` hops.  The reference model of the form
    # that `ring_form` takes is run next to a plain ring; every age is read after every append
    import random
    for count in range(1, frames + 3):
        form = sf.ring_form(frames, count)
        assert form == ("mask" if frames <= 4 or frames - 2 - count > 0 else "gap")
        ring, plain = (gr.GapRing if form == "gap" else gr.MaskRing)(frames), gr.PlainRing(frames)
        rng, value, n = random.Random(1000 * frames + count), 0, 0
        for _ in range(300):
            if rng.random() < 0.3:
                value, n = value + 1, 0
            else:
                n += 1
            repeat = n >= count
            ring.append(value, repeat)
            plain.append(value)
            assert [ring.read(a) for a in range(frames)] == [plain.read(a) for a in range(frames)]
        assert getattr(ring, "copies", 0) == 0
        # the same producer on a gap ring that `ring_form` did not take may copy, never above the bound
        if form == "mask" and frames > 4:
            assert gr.fallback_bound(frames, count) == frames - 2 - count > 0


def test_what_the_ring_without_repeats_costs_on_the_toy():
    an = sf.analyse(waiting(), 10)
    g2 = 24.94e-4
    # the ring of the input: 2 frames, its producer repeats from n = 1; the ring of a: 3 frames, a repeats from
    # n = 3.  Both have at most 4 frames: the mask form, 1 + 1 and 2 + 2 bit (in the gap form 3 x 1 and 3 x 2)
    rings = sf.gap_rings(an)
    assert [(g["frames"], g["period"], g["count"], g["form"], g["pointer_bits"], g["form_bits"], g["register_bits"],
             g["all_gap_bits"], g["gap_fallback_frames"]) for g in rings] == [(2, 1, 1, "mask", 1, 1, 2, 3, 0),
                                                                              (3, 1, 3, "mask", 2, 2, 4, 6, 0)]
    # 6 bit as always-on flops, 6 x 30 pW = 1.8e-4 uW; moved at most once per append: 6 x 0.005 pJ x 100 per s =
    # 3e-6 uW; on top of stopping by count (1.715e-4)
    lv = sf.quiet_levels(an, PRICES, HOP, "count_gap")
    assert lv["register_bits"] == 6 and lv["flag_bits"] is None and lv["counter_bits"] == 3
    assert lv["overhead_parts"]["register_leak"] == pytest.approx(1.8e-4)
    assert lv["overhead_parts"]["register_clock"] == pytest.approx(3e-6)
    assert lv["overhead_uw"] == pytest.approx(3.545e-4)
    # the same bits in the retention store: 6 x 2 pW = 1.2e-5 uW, written 6 x 0.06 pJ x 100 = 3.6e-5 uW
    assert lv["register_alternative_parts"] == dict(retention=pytest.approx(1.2e-5), write=pytest.approx(3.6e-5))
    assert lv["register_alternative_uw"] == pytest.approx(4.8e-5)
    # settled i: retention 2.56e-4, input read 8e-5, counter 9e-5, metadata 1.8e-4
    assert lv["settled_uw"]["i"] == pytest.approx(6.06e-4)
    # ii: one frame per ring stays where it is (9.6e-5); the dead slots keep 3 % of 1.6e-4; nothing is rewritten
    assert lv["settled_uw"]["ii"] == pytest.approx(9.6e-5 + 4.8e-6 + 3.5e-4)
    assert lv["restart_pj"] == dict(i=0.0, ii=0.0, iii=0.0)
    assert sf.quiet_levels(an, PRICES, HOP, "count")["register_bits"] is None
    pr = sf.quiet_profile(an, PRICES, HOP, structure="count_gap")
    fl = sf.quiet_profile(an, PRICES, HOP, structure="count_flagged")
    assert pr["run_copy"] == [] and pr["copy"] is None and pr["settle"] == 6
    # the work and the writes stop as with flags; the retention falls slot by slot: the one spare slot of the
    # input ring at n = 1 (16 bit x 2 pW x 0.97 = 3.104e-5 uW), the two of a's ring at n = 3 and 4 (6.208e-5 each)
    slots = {0: 0.0, 1: 3.104e-5, 2: 3.104e-5, 3: 9.312e-5, 4: 1.552e-4, 5: 1.552e-4, 6: 1.552e-4, 9: 1.552e-4}
    for n, uw in slots.items():
        level_i = sf.stopped_share(pr["steps"], n)
        assert level_i == pytest.approx(sf.stopped_share(fl["steps"], n))
        assert sf.stopped_share(pr["steps"], n, "share_ii") == pytest.approx(level_i + uw / g2), n
        # a bank switched off whole: nothing before the settle count
        whole = 1.552e-4 if n >= 6 else 0.0
        assert sf.stopped_share(pr["steps"], n, "share_ii_bank") == pytest.approx(level_i + whole / g2), n
    # the other structures have one level ii
    assert all(s["share_ii_bank"] == s["share_ii"] for s in fl["steps"])
    # no ring copies when a run ends
    assert sf.run_copy_bytes({1: 4, 2: 3, 7: 1}, pr["run_copy"]) == 0


def test_a_mean_over_a_window_reads_until_its_own_count():
    # the public table: the producer of the window repeats from hop 117; the window of 101 frames holds equal
    # frames after 100 more appends, so the mean stops at hop 217.  Until then the model charges its reads at the
    # rate of G2: the 100 older frames of 32 B and the newest one (a running sum would read two frames, the one
    # that leaves and the newest; both stop at the same hop)
    an = sf.analyse(sf.bcresnet_nodes(BCRESNET1), 101)
    pool = next(r for r in an["nodes"] if r["kind"] == "mean_t")
    before = next(r for r in an["nodes"] if r["name"] == pool["inputs"])
    assert (before["skip_hop"], pool["skip_hop"], pool["old_read"], pool["fresh_read"]) == (117, 217, 3200, 32)
    # 3,232 B x 8 x 0.05 pJ x 100 per s = 0.12928 uW at the prices of this file, in every count structure: the
    # share not spent rises by exactly the mean's work at hop 217 and not before
    reads = 3232 * 8 * PRICES["read_pj_bit"] * 100e-6
    assert reads == pytest.approx(0.12928)
    for structure in ("count", "count_flagged", "count_gap"):
        pr = sf.quiet_profile(an, PRICES, HOP, structure=structure)
        share = lambda n: sf.stopped_share(pr["steps"], n) * pr["g2_uw"]  # noqa: E731
        assert share(217) - share(216) >= reads and share(216) - share(117) < reads, structure
    # the reference model: a sum over a ring of 4 frames reads two frames on every repeat until the ring is
    # uniform (3 repeats after the last computed frame), then nothing
    ring = gr.GapRing(4)
    for value in (1, 2, 3, 4, 5, 6):
        ring.append(value)
    read = []
    for _ in range(5):
        read.append(gr.sum_update(ring, 6, True)[1])
        ring.append(6, repeat=True)
    assert read == [2, 2, 2, 0, 0] and gr.sum_update(ring, 7, False) == (1, 1)


def test_a_gate_on_overlapping_frames_by_hand():
    # 12 hops of 160 samples, frames of 480 samples every 160: 12 - 3 + 1 = 10 frames.  One sample of 601 in the
    # sixth hop (block 5) lies in the frames 3, 4 and 5: one sample above the gate breaks three frames
    samples = [0] * (12 * 160)
    samples[5 * 160 + 7] = -601
    assert sf.block_peaks(samples, 160) == [0, 0, 0, 0, 0, 601, 0, 0, 0, 0, 0, 0]
    # gated: frames 0 .. 2 and 6 .. 9: runs of 3 and of 4, 7 of the 10 frames
    assert sf.gate_runs(samples, 600, 480, 160) == (10, 7, {3: 1, 4: 1})
    # the gate includes its limit: at a = 601 nothing is broken, one run of 10
    assert sf.gate_runs(samples, 601, 480, 160) == (10, 10, {10: 1})
    # a second sample two hops on (block 7) breaks the frames 5, 6 and 7: frames 3 .. 7 are broken, runs 3 and 2
    samples[7 * 160] = 700
    assert sf.gate_runs(samples, 600, 480, 160) == (10, 5, {3: 1, 2: 1})
    # four hops on (block 9) instead: frames 7, 8, 9 are broken, frame 6 is a run of one
    samples[7 * 160] = 0
    samples[9 * 160 + 159] = 900
    assert sf.gate_runs(samples, 600, 480, 160) == (10, 4, {3: 1, 1: 1})
    with pytest.raises(ValueError):
        sf.gate_runs(samples, 600, 400, 160)
    # runs 3, 4 of 10 frames: position 1 or later 7 frames, 2 or later 2 + 3, 3 or later 1 + 2, 4 or later 1
    assert sf.positions_from_runs({3: 1, 4: 1}, 10, [1, 2, 3, 4, 5]) == {1: 0.7, 2: 0.5, 3: 0.3, 4: 0.1, 5: 0.0}
    # statistics: runs 1, 1, 2, 10: mean 14 / 4, median of the runs (1 + 2) / 2, the middle frame lies in the 10
    assert sf.run_statistics({1: 2, 2: 1, 10: 1}) == dict(runs=4, frames=14, mean=3.5, median=1.5,
                                                         median_by_frame=10, longest=10)
    assert sf.run_statistics({3: 1, 4: 1})["median"] == 3.5 and sf.run_statistics({5: 3})["median"] == 5
    assert sf.run_statistics({})["mean"] is None


def test_paired_change_of_an_accuracy_by_hand():
    # 100 clips, 3 turn wrong, 1 turns right: -2 points; sqrt(4 - 4 / 100) / 100 = sqrt(3.96) / 100; z = -2 / 2
    got = sf.paired_change(3, 1, 100)
    assert got == dict(difference=pytest.approx(-0.02), se=pytest.approx(0.0198997, rel=1e-5), z=pytest.approx(-1.0))
    # 4,890 clips, 24 turn wrong and 12 right: -12 / 4,890 = -0.2454 points; sqrt(36 - 144 / 4,890) = 5.99755,
    # / 4,890 = 0.12265 points; z = -12 / 6
    got = sf.paired_change(24, 12, 4890)
    assert 100 * got["difference"] == pytest.approx(-0.24540, abs=1e-5)
    assert 100 * got["se"] == pytest.approx(0.12265, abs=1e-5) and got["z"] == pytest.approx(-2.0)
    assert sf.paired_change(0, 0, 50) == dict(difference=0.0, se=0.0, z=None)


def test_bounds_follow_the_sign_of_a_step():
    # a step down (a copy read that starts) takes the larger share of frames for the lower bound
    steps = [dict(n=0, share_i=0.0), dict(n=1, share_i=0.6), dict(n=3, share_i=0.4)]
    lower, upper = sf.position_share_bounds(steps, [1, 2, 8], [1, 0.5, 0.1])
    # the rise of 0.6 at position >= 2 is known (0.5); the fall of 0.2 at >= 4 lies between 0.1 and 0.5
    assert lower == pytest.approx(0.6 * 0.5 - 0.2 * 0.5) and upper == pytest.approx(0.6 * 0.5 - 0.2 * 0.1)


def test_bcresnet1_table_stopping_curve():
    an = sf.analyse(sf.bcresnet_nodes(BCRESNET1), 101)
    pr = sf.quiet_profile(an, PRICES, HOP, 10)
    # 226 hops with 10 smoothed decisions; every node has stopped at the end.  The first to stop, at hop 5, are
    # the head and the three nodes behind it that have no kernel in time (the 1 x 1 in front of the first block,
    # its depthwise over frequency and the mean over frequency): they repeat as soon as the head does
    assert pr["settle"] == 226 and pr["steps"][-1]["n"] == 226 and pr["steps"][-1]["nodes"] == pr["nodes"]
    first = next(s for s in pr["steps"] if s["nodes"])
    assert first["n"] == 5 and first["nodes"] == 4
    shares = [s["share_i"] for s in pr["steps"]]
    assert shares == sorted(shares) and shares[0] == 0 and shares[-1] < 1
    # at the end only the retention of the 14,752 B is left: 14,752 x 8 x 2 pW
    assert pr["g2_uw"] * (1 - shares[-1]) == pytest.approx(14752 * 16e-6)


def test_quiet_power():
    # 0.5 x 1 + 0.5 x 0.1 + 6000 pJ x (0.5 / 60) per second = 50 pW
    assert sf.quiet_power(1.0, 0.1, 6000, 0.5, 60) == pytest.approx(0.55005)
    assert sf.quiet_power(1.0, 0.1, 6000, 0.0, 60) == 1.0


def test_quiet_breakeven_by_hand():
    # G2 1.0 uW, active 1.1 uW (0.1 uW of comparison), settled 0.1 uW, restarts 6000 pJ / 60 s = 1e-4 uW per unit
    # of q: (1 - q) 1.1 + q 0.1 + q 1e-4 = 1.0  ->  q = 0.1 / (1.1 - 0.1 - 0.0001) = 0.1 / 0.9999
    q = sf.quiet_breakeven(1.0, 1.1, 0.1, 6000, 60)
    assert q == pytest.approx(0.100010001)
    assert sf.quiet_power(1.1, 0.1, 6000, q, 60) == pytest.approx(1.0)
    # at q = 0 the structure costs its overhead; it never pays when the settled state is no cheaper
    assert 1.0 - sf.quiet_power(1.1, 0.1, 6000, 0.0, 60) == pytest.approx(-0.1)
    assert sf.quiet_breakeven(1.0, 1.1, 1.1, 0, 60) is None


# ---------------------------------------------------------------- 3b

def test_delta_node_break_even_by_hand():
    # one output over 100 inputs: MAC 100 x 0.06 = 6 pJ.  accumulator 32 bit x (0.05 + 0.06) = 3.52 pJ, retained
    # 32 bit x 2 pW x 0.01 s = 0.64 pJ, flags 100 x 0.05 + 100 x 0.06 = 11 pJ.
    # saving(p) = 6.75 p - (0.75 + 15.16): break-even 15.91 / 6.75 = 2.357: it loses for every p
    d = sf.delta_node(100, 1, 100, 100, 1, PRICES, HOP)
    assert d["slope"] == pytest.approx(6.75) and d["offset"] == pytest.approx(15.91)
    assert d["breakeven"] == pytest.approx(15.91 / 6.75) and d["gain_at_1"] < 0
    # fan-out 50 (50 outputs over the same 100 inputs): MAC 300 pJ, accumulators 176 + 32 pJ, flags 11 pJ:
    # saving(p) = 337.5 p - 256.5: break-even 0.76
    d = sf.delta_node(5000, 50, 100, 100, 1, PRICES, HOP)
    assert d["offset"] == pytest.approx(256.5) and d["breakeven"] == pytest.approx(0.76)
    # every second hop: the accumulators are retained twice as long (64 pJ)
    assert sf.delta_node(5000, 50, 100, 100, 2, PRICES, HOP)["offset"] == pytest.approx(288.5)
    # with the previous value of every tap element read as well (100 x 8 bit x 0.05 pJ = 40 pJ more):
    # 55.91 / 6.75 and (256.5 + 40) / 337.5
    assert sf.delta_node(100, 1, 100, 100, 1, PRICES, HOP, True)["breakeven"] == pytest.approx(55.91 / 6.75)
    assert sf.delta_node(5000, 50, 100, 100, 1, PRICES, HOP, True)["breakeven"] == pytest.approx(296.5 / 337.5)


def test_delta_rows_small_reductions_lose():
    rows = sf.delta_rows(sf.analyse(sf.bcresnet_nodes(BCRESNET1), 101), PRICES, HOP)
    # 44 nodes with weights: head, 4 x 1 x 1 in front, 12 x (2 depthwise + 1 x 1), 5 x 5, 1 x 1, classifier
    assert len(rows) == 1 + 4 + 36 + 3 and all(r["breakeven"] > 1 for r in rows)
    # the classifier: 384 MAC = 23.04 pJ; 12 accumulators (42.24 + 7.68 pJ), 32 flags (3.52 pJ)
    assert rows[-1]["offset"] == pytest.approx(23.04 / 8 + 42.24 + 7.68 + 3.52)


# ---------------------------------------------------------------- 3c

def test_front_end_counts():
    # 32 x 16 bit: 4 x 2 digits = 8 products at shifts 0, 8, 16, 24, 32 with 1, 2, 2, 2, 1 products
    assert sf.digit_products(32, 16) == (8, 5, [1, 2, 2, 2, 1])
    assert sf.digit_products(8, 8) == (1, 1, [1])
    c = sf.front_end_counts(9216, 32, 16, 4, 32, PRICES)
    # 73,728 products on 128 lanes: 576 beats; one multiply per column, 5 beats each: 9,216 x 5 / 4 = 11,520
    assert c["products_per_hop"] == 73728 and c["beats_packed"] == 576 and c["beats_shifted"] == 11520
    assert c["lanes_used_max"] == 2
    # 8 x 250 um2 = 2,000 um2 x 10 pW = 0.02 uW, 3 % of it when gated
    assert c["multiplier_area_um2"] == 2000 and c["leak_uw"] == pytest.approx(0.02)
    assert c["leak_gated_uw"] == pytest.approx(6e-4)
    assert math.isclose(c["leak_gated_uw"] / c["leak_uw"], 0.03)


def test_a_hangover_takes_the_first_frames_of_every_run_by_hand():
    # one block per frame; 0 = within the gate of 5, 9 = above: runs of 3 (at the start), 7 and 2 frames within
    peaks = [0, 0, 0, 9] + [0] * 7 + [9, 0, 0, 9]
    assert sf.gate_run_lengths(peaks, 5, 1) == (15, 12, {3: 1, 7: 1, 2: 1})
    # a hangover of 2 frames: the run of 7 keeps 5, the run of 2 keeps none; the run at the start keeps all 3
    # (the frames before the stream count as within the gate)
    assert sf.gate_run_lengths(peaks, 5, 1, hang=2) == (15, 8, {3: 1, 5: 1})
    assert sf.gate_run_lengths(peaks, 5, 1, hang=7) == (15, 3, {3: 1})
    assert sf.gate_run_lengths([9] + peaks, 5, 1, hang=2) == (16, 6, {1: 1, 5: 1})
    # with frames of three blocks: blocks 0..11, one peak above at block 5 breaks frames 3, 4, 5 of 10;
    # frames 0..2 and 6..9 are within; a hangover of 1 leaves 3 (start) and 3
    blocks = [0] * 5 + [9] + [0] * 6
    assert sf.gate_run_lengths(blocks, 5, 3) == (10, 7, {3: 1, 4: 1})
    assert sf.gate_run_lengths(blocks, 5, 3, hang=1) == (10, 6, {3: 2})
    samples = [0] * (12 * 4)
    samples[5 * 4 + 1] = -9
    assert sf.gate_runs(samples, 5, 12, 4, hang=1) == (10, 6, {3: 2}) and sf.gate_runs(samples, 5, 12, 4) == (
        10, 7, {3: 1, 4: 1})
