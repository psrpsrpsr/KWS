"""kwsnpu.winstream and results/window_stream: whole-window recomputation against per-frame streaming.

Every expected value is computed by hand in the comment next to it (toy counts, or the published counts of the
network written out here); none comes from the code under test."""
import json
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from kwsnpu import winstream as ws  # noqa: E402

PRICES = dict(mac_pj=0.06, read_pj_bit=0.05, write_pj_bit=0.06, ret_pw_bit=2.0, requant_pj=0.2, param_pj=0.3,
              weight_pj_byte=0.02)
HOP = 0.01  # 100 hops per second: 1 pJ per hop = 1e-4 uW


def _row(name, kind, inputs="", period=1, **counts):
    r = dict(name=name, kind=kind, inputs=inputs, period=period, mac=0, old_read=0, fresh_read=0, write_ring=0,
             write_scratch=0, out_elems=0, param_sets=0, weights=0)
    r.update(counts)
    return r


def _toy():
    rows = [_row("x", "input"),
            _row("b", "conv", "x", mac=100, old_read=20, fresh_read=10, write_ring=8, out_elems=8, param_sets=8,
                 weights=100),
            _row("m", "mean_t", "b", old_read=30, fresh_read=3, write_scratch=3, out_elems=3),
            _row("c", "conv", "m", mac=12, fresh_read=3, write_scratch=4, out_elems=4, param_sets=4, weights=12)]
    totals = dict(mac=112, out_elems=15, param_sets=12, weights_read=112, state_bytes=100,
                  g2=dict(state_read=50, state_write=8, fresh_read=16, scratch_write=7))
    return dict(nodes=rows, totals=totals)


def test_advantage_and_break_even():
    assert ws.advantage(1000, 10, 5, 1) == pytest.approx(1000 / 15)
    assert ws.advantage(1000, 10, 5, 10) == pytest.approx(9.5238, abs=1e-4)  # 1000 / 105
    assert ws.break_even_interval(1000, 10, 5) == pytest.approx(99.5)  # 10 x 99.5 + 5 = 1000
    assert ws.advantage(1000, 10, 5, 99.5) == pytest.approx(1.0)
    with pytest.raises(ValueError):
        ws.advantage(1000, 10, 5, 0)


def test_per_frame_keeps_once_kinds_whole():
    rows = [dict(kind="A", x="200"), dict(kind="B", x="30"), dict(kind="G", x="7")]
    assert ws.per_frame(rows, "x", 10, {"G"}) == pytest.approx(30.0)  # 20 + 3 + 7


def test_clock_and_min_interval():
    assert ws.clock_hz(1000, 5, 0.01) == pytest.approx(20_000)  # 1000 cycles in 50 ms
    # 3.072 MHz x 10 ms = 30,720 cycles per hop; 85 hops = 2,611,200 < 2,634,409 <= 86 hops = 2,641,920
    assert ws.min_interval(2_634_409, 3_072_000, 0.01) == 86
    assert ws.min_interval(61_440, 3_072_000, 0.01) == 2


def test_decision_nodes_follow_the_mean_over_time():
    rows = _toy()["nodes"] + [_row("d", "add", "c+b")]
    assert ws.decision_nodes(rows) == {"m", "c", "d"}
    with pytest.raises(ValueError):
        ws.decision_nodes(rows[:2])


def test_node_counts_divide_by_the_period():
    rows = _toy()["nodes"]
    rows[3]["period"] = 2
    c = ws.node_counts(rows, {"m", "c"})
    assert c == dict(mac=6, state_read=30, state_write=0, fresh_read=4.5, scratch_write=5, out_elems=5,
                     param_sets=2, weights_read=6, held=0)


def test_window_uw_scales_all_but_retention():
    t = dict(g0=dict(mac=1000, out_elems=100, read=500, written=200, held=300, peak_live=260, param_sets=10,
                     weights_read=50))
    g = ws.window_uw(t, PRICES, HOP, 4)  # 25 evaluations per second
    assert g["compute"] == pytest.approx(1.5e-3)  # 1000 x 0.06 pJ x 25
    assert g["scratch_traffic"] == pytest.approx(7.4e-3)  # (500 x 0.4 + 200 x 0.48) pJ x 25
    assert g["state_traffic"] == 0
    assert g["state_retention"] == pytest.approx(4.8e-3)  # 300 x 8 x 2 pW
    assert g["total"] == pytest.approx(0.0143)  # 1.5 + 7.4 + 4.8 + 0.5 + 0.075 + 0.025 nW x 1000
    assert ws.window_uw(t, PRICES, HOP, 4, held=40)["total"] == pytest.approx(0.01014)  # retention 0.64e-3
    assert ws.dynamic_uw(g) == pytest.approx(0.0095)


def test_stream_uw_runs_decision_nodes_once_per_decision():
    full, dec = ws.stream_uw(_toy(), PRICES, HOP, 1)
    # pJ per hop: compute 6.72, state 20 + 3.84, scratch 6.4 + 3.36, requant 3.0, parameters 3.6, weights 2.24
    # = 49.16; retention 100 x 8 x 2 pW = 1.6e-3 uW
    assert full["total"] == pytest.approx(6.516e-3)
    # m and c: compute 0.72, state 12, scratch 2.4 + 3.36, requant 1.4, parameters 1.2, weights 0.24 = 21.32 pJ
    assert dec["total"] == pytest.approx(2.132e-3)
    assert dec["state_retention"] == 0
    every4, _ = ws.stream_uw(_toy(), PRICES, HOP, 4)
    assert every4["total"] == pytest.approx(4.917e-3)  # 65.16 - 21.32 x 3/4 = 49.17 pJ per hop
    assert every4["state_retention"] == pytest.approx(1.6e-3)


def test_crossover_interval():
    w = dict(total=100.5, state_retention=0.5)
    s, dec = dict(total=2.0, state_retention=0.3), dict(total=0.5)
    # 100 / k + 0.5 = 2 - 0.5 (1 - 1 / k)  ->  k = 99.5 / 1.0
    assert ws.crossover_interval(w, s, dec) == pytest.approx(99.5)
    assert ws.crossover_interval(w, s, dec, same_interval=False) == pytest.approx(100 / 1.5)
    assert ws.crossover_interval(w, dict(total=0.9, state_retention=0.3), dec) is None


def test_clean_from_and_cold_start():
    # lag 2, window 5: the decision at n pools frames n - 6 .. n - 2, the first of them reaches input n - 8
    assert ws.clean_from(2, 5) == 8
    assert ws.clean_from(58, 101) == 216
    c = ws.cold_start(50, 10, 2, 8, 5)
    assert (c["window_frames"], c["stream_frames"]) == (5, 9)
    assert c["stream_pj"] == 92  # 9 hops x 10 + 2
    assert c["stream_over_window"] == pytest.approx(1.84)
    assert c["decisions_even"] == pytest.approx(1 + 42 / 38)  # 50 N = 92 + 12 (N - 1)
    assert ws.cold_start(10, 10, 2, 8, 5)["decisions_even"] is None


def test_store_rows_and_breakeven_rate():
    rings = [dict(kind="line", bytes=160, frame_bytes=40, read_frames=4, reader_period=1, period=1),
             dict(kind="window", bytes=300, frame_bytes=3, read_frames=100, reader_period=1, period=1)]
    rows = {r["kind"]: r for r in ws.store_rows(dict(rings=rings), PRICES, HOP)}
    line = rows["line"]
    assert line["retention_uw"] == pytest.approx(2.56e-3)  # 160 x 8 x 2 pW
    assert line["read_uw"] == pytest.approx(6.4e-3)  # 160 B x 0.4 pJ per hop
    assert line["write_uw"] == pytest.approx(1.92e-3)  # 40 B x 0.48 pJ per hop
    assert line["reads_per_byte_s"] == pytest.approx(100)  # every held byte once per hop
    assert line["leak_ceiling"] == pytest.approx(4.25)  # 1 + 8.32 / 2.56
    # 300 B read per hop (120 pJ), 3 B written (1.44 pJ), 4.8e-3 uW retained
    assert rows["window"]["leak_ceiling"] == pytest.approx(1 + 12.144e-3 / 4.8e-3)
    assert rows["delay"]["bytes"] == 0 and rows["delay"]["leak_ceiling"] is None
    assert ws.breakeven_rate(0.5, 0.02) == pytest.approx(25)  # 0.5 pW / 0.02 pJ


def test_first_above_and_retention_limit():
    assert ws.first_above(244.25) == 245
    assert ws.first_above(3.0) == 4  # equal at 3, cheaper from 4
    assert ws.first_above(None) is None
    s, dec = dict(total=2.0, state_retention=0.3), dict(total=0.5)
    # 1.7 - 0.5 = 1.2 uW against (1,000,000 - 250,000) B x 8 bit x p pW = 6 p uW
    assert ws.retention_limit(s, dec, 1_000_000, 250_000) == pytest.approx(0.2)
    assert ws.retention_limit(s, dec, 100, 250) is None


def test_crossover_is_one_when_the_window_form_is_always_cheaper():
    # (0.7 - 0.9) / (2.0 - 0.9 - 0.5) is negative: cheaper at every interval
    assert ws.crossover_interval(dict(total=1.2, state_retention=0.5), dict(total=2.0, state_retention=0.3),
                                 dict(total=0.9)) == 1.0


def test_stream_uw_refuses_decision_nodes_off_the_hop():
    an = _toy()
    an["nodes"][3]["period"] = 2
    with pytest.raises(ValueError):
        ws.stream_uw(an, PRICES, HOP, 4)


def test_full_from_and_first_decision():
    # lag 2, window 5: the decision at n pools frames n - 6 .. n - 2, all of them exist from n = 6
    assert ws.full_from(2, 5) == 6
    assert ws.full_from(58, 101) == 158
    assert ws.cold_start(50, 10, 2, 8, 5)["decisions_first"] == 3  # equal at 2.105
    ahead = ws.cold_start(1000, 10, 2, 8, 5)  # 92 pJ against 1000: ahead at the first decision
    assert (ahead["decisions_even"], ahead["decisions_first"]) == (1.0, 1)
    assert ws.cold_start(10, 10, 2, 8, 5)["decisions_first"] is None


def test_store_rows_with_a_running_sum():
    rings = [dict(kind="line", bytes=160, frame_bytes=40, read_frames=4, reader_period=1, period=1),
             dict(kind="window", bytes=300, frame_bytes=3, read_frames=100, reader_period=1, period=1)]
    rows = {r["kind"]: r for r in ws.store_rows(dict(rings=rings), PRICES, HOP, running=True)}
    assert rows["line"]["read_uw"] == pytest.approx(6.4e-3)  # unchanged
    assert rows["window"]["read_uw"] == pytest.approx(1.2e-4)  # the oldest frame: 3 B x 0.4 pJ per hop
    assert rows["window"]["reads_per_byte_s"] == pytest.approx(1.0)  # 300 B read per second of 300 B held
    assert rows["window"]["leak_ceiling"] == pytest.approx(1 + (1.2e-4 + 1.44e-4) / 4.8e-3)


# ---------------------------------------------------------------- the generated result

@pytest.fixture(scope="module")
def result():
    return json.loads((ROOT / "results/window_stream/window_stream.json").read_text(encoding="utf-8"))


def test_result_checks_pass(result):
    assert result["checks"] and all(c["ok"] for c in result["checks"])


def test_result_per_decision(result):
    by = {r["key"]: r for r in result["per_decision"]}
    # the published counts: 101 frames x 24,572 MAC + 384 of the classifier
    assert (by["mac"]["window"], by["mac"]["frame"], by["mac"]["decision"]) == (2_482_156, 24_572, 384)
    assert by["mac"]["ratio_every_hop"] == pytest.approx(99.4613, abs=1e-3)  # 2,482,156 / 24,956
    assert by["mac"]["even_interval_hops"] == pytest.approx(101.0)
    assert (by["rtl_read"]["window"], by["rtl_written"]["window"]) == (1_192_826, 418_588)
    assert by["rtl_read"]["ratio_every_hop"] == pytest.approx(79.13, abs=0.01)  # / 15,073.5 bytes per frame
    assert by["rtl_written"]["ratio_every_hop"] == pytest.approx(99.95, abs=0.01)  # 418,588 / 4,188
    assert by["rtl_cycles"]["ratio_every_hop"] == pytest.approx(71.49, abs=0.01)  # 2,634,409 / 36,848.6


def test_result_storage_and_cycles(result):
    s, c = result["storage"], result["cycles"]
    assert (s["window"]["total"], s["stream"]["total"]) == (53_328, 17_888)  # 4,040 + 49,288; 14,752 + 2,456 + 680
    assert s["window_over_stream"] == pytest.approx(2.9812, abs=1e-3)
    assert c["window"]["min_interval_hops"] == 86
    assert c["window"]["clock_every_hop_hz"] == pytest.approx(263_440_900)  # 2,634,409 cycles in 10 ms
    assert c["window"]["seconds"] == pytest.approx(0.8576, abs=1e-4)  # / 3,072,000


def test_result_interval_rows(result):
    by = {r["interval_hops"]: r for r in result["interval"]["rows"]}
    assert by[25]["mac_ratio"] == pytest.approx(4.0381, abs=1e-4)  # 2,482,156 / (24,572 x 25 + 384 = 614,684)
    assert (by[25]["reach_clips"], by[50]["reach_clips"], by[86]["reach_clips"]) == (3953, 3920, None)
    assert [k for k, r in by.items() if r["window_fits_clock"]][0] == 86
    # G0 of results/kws_patterns is 43.4658 uW at one decision per hop; 53,328 B x 8 x 1 pW = 0.426624 uW retained
    assert by[50]["window_uw"] == pytest.approx((43.4658 - 0.426624) / 50 + 0.426624, abs=2e-4)
    # only the 4,040 B of the input window retained: 0.03232 uW
    assert by[50]["window_input_only_uw"] == pytest.approx((43.4658 - 0.426624) / 50 + 0.03232, abs=2e-4)
    assert by[1]["stream_uw"] == pytest.approx(0.6537, abs=1e-4)  # G2 of results/kws_patterns


def test_result_decision_nodes_and_crossover(result):
    p = result["power"]
    assert p["decision_node_names"] == ["cls", "pool"]
    # pJ per decision at the prices of the result (read 0.01767767, write 0.0212132 pJ / bit): the mean reads
    # 3,232 B (457.06) and writes 32 B (5.43), requant 32 (5.42); the classifier 384 MAC (23.04), reads 32 B
    # (4.53), writes 12 B (2.04), requant 12 (2.03), 12 parameter sets (2.90), 384 weight bytes (8.56) = 511.01
    assert p["decision_nodes"]["total"] == pytest.approx(0.051101, abs=2e-5)
    x = p["crossover_hops"]
    # (43.039176 - 0.051101) / (0.6537269 - 0.051101 - 0.426624) and the same with 0.03232 retained
    assert x["all_same"] == pytest.approx(244.25, abs=0.1)
    assert x["input_same"] == pytest.approx(75.38, abs=0.05)
    assert x["all_stream_every_hop"] == pytest.approx(43.039176 / (0.6537269 - 0.426624), abs=0.1)


def test_result_recognition_and_cold_start(result):
    rows = {r["offset_hops"]: r for r in result["recognition"]["rows"]}
    assert rows[0]["stream_minus_window"] == -24  # 4,689 - 4,713
    assert rows[25]["stream_minus_window"] == 296  # 4,429 - 4,133
    c = result["cold_start"]
    assert (c["clean_from"], c["stream_frames"], c["window_frames"]) == (216, 217, 101)
    # one evaluation: 43.039176 uW x 10 ms = 430.39 nJ; a hop without the decision nodes:
    # (0.6537269 - 0.118016 - 0.051101) uW x 10 ms = 4.8461 nJ; 217 hops + one decision = 1,052.1 nJ
    assert c["window_pj"] == pytest.approx(430_392, rel=1e-4)
    assert c["stream_pj"] == pytest.approx(1_052_115, rel=2e-4)


def test_result_state_by_ring_kind(result):
    rows = {r["kind"]: r for r in result["state"]["rows"]}
    assert [rows[k]["bytes"] for k in ("line", "delay", "window", "all")] == [2_480, 9_040, 3_232, 14_752]
    w = rows["window"]
    # the mean over time reads 100 frames x 32 B per hop: 3,200 x 8 x 0.01767767 pJ x 100 / s = 0.045255 uW;
    # one frame written: 32 x 8 x 0.0212132 x 100 = 0.000543 uW; 3,232 x 8 x 1 pW = 0.025856 uW retained
    assert w["read_uw"] == pytest.approx(0.045255, abs=2e-6)
    assert w["retention_uw"] == pytest.approx(0.025856, abs=1e-6)
    assert w["leak_ceiling"] == pytest.approx(1 + (0.045255 + 0.000543) / 0.025856, abs=1e-3)
    assert w["reads_per_byte_s"] == pytest.approx(3200 * 100 / 3232, abs=0.01)
    assert rows["all"]["retention_uw"] == pytest.approx(0.118016, abs=1e-6)  # 14,752 x 8 pW
    assert result["state"]["breakeven"]["reads_per_s"] == pytest.approx(1 / 0.01767767, abs=0.01)


def test_result_review_fixes(result):
    p, c, st = result["power"], result["cold_start"], result["state"]
    # equal at 244.25, 189.51, 75.38 and 43.039176 / (0.6537269 - 0.03232) = 69.26
    assert p["crossover_first_hops"] == dict(all_same=245, all_stream_every_hop=190, input_same=76,
                                             input_stream_every_hop=70)
    # (0.6537269 - 0.118016 - 0.051101) uW / ((53,328 - 14,752) B x 8e-6) = 0.4846099 / 0.308608
    assert p["retention_limit_pw_bit"] == pytest.approx(1.5703, abs=1e-3)
    # the classifier alone: 23.04 + 4.53 + 2.04 + 2.03 + 2.90 + 8.56 = 43.10 pJ per decision
    assert p["nodes_after_mean"]["total"] == pytest.approx(0.0043097, abs=2e-6)
    # a whole window is pooled from frame 58 + 100: 159 hops x 4.8461 nJ + 0.511 nJ
    assert (c["full_from"], c["full"]["stream_frames"]) == (158, 159)
    assert c["full"]["stream_pj"] == pytest.approx(771_041, rel=2e-4)
    assert (c["full"]["decisions_first"], c["decisions_first"]) == (2, 3)
    assert st["built_has_running_sum"] is True
    run = {r["kind"]: r for r in st["rows_running"]}
    # the oldest frame of the window ring: 32 B x 8 x 0.01767767 pJ x 100 / s = 0.00045255 uW
    assert run["window"]["read_uw"] == pytest.approx(0.00045255, abs=1e-7)
    assert run["window"]["leak_ceiling"] == pytest.approx(1 + (0.00045255 + 0.00054306) / 0.025856, abs=1e-3)
    # all rings: read 0.088077 - 0.045255 + 0.000453, written 2,456 B x 8 x 0.0212132 x 100 = 0.041680
    assert run["all"]["leak_ceiling"] == pytest.approx(1 + (0.043275 + 0.041680) / 0.118016, abs=2e-3)
    by = {r["key"]: r for r in result["per_decision"]}
    assert by["rtl_cycles"]["frame_mark"].startswith("model") and by["mac"].get("frame_mark") is None


def test_result_stream_with_the_running_sum(result):
    by = {r["interval_hops"]: r for r in result["interval"]["rows"]}
    # G2 0.6537269 uW less what the running sum saves (form F7 of results/kws_patterns, 0.0397959 uW); then only
    # the classifier (0.0043097 uW) follows the interval: x 85 / 86 less at 86 hops
    assert by[1]["stream_running_uw"] == pytest.approx(0.613931, abs=2e-5)
    assert by[86]["stream_running_uw"] == pytest.approx(0.609671, abs=2e-5)
    assert result["cycles"]["stream_same_path"]["mark"].startswith("model")
    rows = {r["key"]: r for r in result["per_decision"]}
    assert rows["mac"]["frame_mark"] is None and rows["rtl_read"]["ratio_mark"] == "RTL over model"
