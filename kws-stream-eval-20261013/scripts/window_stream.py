#!/usr/bin/env python3
"""Whole-window recomputation against per-frame streaming for BC-ResNet-1.

What one decision costs in either form (MAC, memory traffic, storage, cycles), how the comparison moves with the
interval between decisions, what the two forms recognise, and what a cold start costs.  Every number is carried
from an existing result or derived from it by kwsnpu.winstream; nothing is typed in here.

  counted   MAC, bytes and frames from the graph (results/exec_plane, results/kws_patterns)
  RTL       cycles and bytes of the existing whole-window data path in simulation (results/hw/nc_probe)
  measured  decisions on the public test set with the existing weights, no retraining (results/stream)
  model     first-order uW: the counts of the public-table network at the price list of results/kws_patterns
            (placeholder constants of configs/memcim.json) - not a process figure

Outputs: window_stream.json, window_stream.md, README.md, interval.csv, per_decision.csv, window_stream.html (the
result embedded in scripts/templates/window_stream.html with the texts of scripts/templates/window_stream_zh.json).

    ~/miniforge3/envs/py312/bin/python -B scripts/window_stream.py
"""
import argparse
import csv
import io
import json
import math
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
from kwsnpu import streamform as sf  # noqa: E402
from kwsnpu import winstream as ws  # noqa: E402

COMMAND = "~/miniforge3/envs/py312/bin/python -B scripts/window_stream.py"
TEMPLATE = ROOT / "scripts/templates/window_stream.html"
TEXT = ROOT / "scripts/templates/window_stream_zh.json"
LOCAL = re.compile(r"/home/|/Users/|[A-Za-z]:\\\\")
PRICE_KEYS = ("mac_pj", "requant_pj", "param_pj", "weight_pj_byte", "read_pj_bit", "write_pj_bit", "ret_pw_bit")


def _val(entry):
    return entry["value"] if isinstance(entry, dict) else entry


def _round(v):
    if isinstance(v, float):
        return v if v == 0 or not math.isfinite(v) else float(f"{v:.7g}")
    if isinstance(v, dict):
        return {k: _round(x) for k, x in v.items()}
    if isinstance(v, (list, tuple)):
        return [_round(x) for x in v]
    return v


def load_sources(cfg):
    src = {}
    for k, v in cfg["sources"].items():
        p = ROOT / v
        if not p.exists():
            raise FileNotFoundError(v)
        if p.suffix == ".json":
            src[k] = json.loads(p.read_text(encoding="utf-8"))
        else:
            src[k] = list(csv.DictReader(io.StringIO(p.read_text(encoding="utf-8"))))
    return src


def prices_of(src, kind):
    """The price list of results/kws_patterns for the memory price set `kind`."""
    rows = [r for r in src["kws_patterns"]["prices"]["rows"] if r["set"] in ("both", kind)]
    p = {r["key"]: r["value"] for r in rows}
    return {k: p[k] for k in PRICE_KEYS}


def per_decision(cfg, src, an):
    """One row per quantity: one whole-window evaluation, one streamed hop without the decision nodes, the decision
    nodes, and the ratio at one decision per hop."""
    facts, base = src["exec_plane"]["facts"], src["exec_plane"]["baseline"]["total"]
    frames, once = facts["window_frames"], set(cfg["once_kinds"])
    probe = [r for r in src["probe"] if r["run"] == cfg["probe_run"]]
    t = an["totals"]
    dec = ws.node_counts(an["nodes"], ws.decision_nodes(an["nodes"]))
    rtl = f"results/hw/nc_probe descriptors.csv, run {cfg['probe_run']}: the existing whole-window data path"
    rows = [dict(key="mac", unit="MAC", window=facts["window_macs"], frame=facts["frame_macs"],
                 decision=facts["decision_macs"], mark="counted", source="results/exec_plane facts")]
    for key, name in (("rd_bytes", "read"), ("wr_bytes", "written")):
        whole = sum(int(r[key]) for r in probe)
        only = sum(int(r[key]) for r in probe if r["kind"] in once)
        rows.append(dict(key=f"rtl_{name}", unit="activation bytes", window=whole,
                         frame=ws.per_frame(probe, key, frames, once) - only, decision=only, mark="RTL",
                         frame_mark="model (a column of the window run; a start on one column is not simulated)",
                         source=rtl + f"; per frame = a column of every descriptor but {sorted(once)}"))
    only = sum(k["frame_cycles"] for k in src["exec_plane"]["baseline"]["kinds"] if k["kind"] in once)
    rows.append(dict(key="rtl_cycles", unit="cycles", window=base["window_cycles"],
                     frame=base["frame_cycles"] - only, decision=only, mark="RTL",
                     frame_mark="model (a column of the window run; a start on one column is not simulated)",
                     source="results/exec_plane baseline: the cycles of that run, per frame = the per-call part of "
                            "every descriptor plus one column"))
    g0, g2 = t["g0"], t["g2"]
    for name, w, f, d in (("read", g0["read"], g2["read"], dec["state_read"] + dec["fresh_read"]),
                          ("written", g0["written"], g2["written"], dec["state_write"] + dec["scratch_write"])):
        rows.append(dict(key=f"ref_{name}", unit="activation bytes", window=w, frame=f - d, decision=d,
                         mark="counted", source="kwsnpu.streamform reference designs G0 and G2 of the public "
                                                "table; G0 reads a tensor once per reader, G2 once per tap in "
                                                "time, so the read ratio is on the low side"))
    for r in rows:
        r.setdefault("frame_mark", None)
        r["ratio_mark"] = "counted" if r["mark"] == "counted" else "RTL over model"
        r["ratio_every_hop"] = (ws.advantage(r["window"], r["frame"], r["decision"], 1)
                                if r["window"] is not None else None)
        r["even_interval_hops"] = (ws.break_even_interval(r["window"], r["frame"], r["decision"])
                                   if r["window"] is not None else None)
    return rows


def storage(cfg, src, an):
    t = an["totals"]
    lean = src["access_trace"]["builds"][cfg["lean_build"]]
    inp = an["nodes"][0]
    window_in = inp["bytes"] * inp["T"]
    return dict(
        mark="counted", unit="bytes of activations",
        window=dict(input=window_in, peak_live=t["g0"]["peak_live"], total=t["g0"]["held"],
                    source="kwsnpu.streamform G0: the input window plus the peak of the tensors alive at once "
                           "when the nodes run in graph order, nothing in place"),
        stream=dict(state=lean["ring"]["state"], newest=lean["ring"]["newest"], scratch=lean["size"]["scratch"],
                    total=lean["size"]["act"],
                    source=f"results/access_trace builds.{cfg['lean_build']}: rings, the newest frame of every "
                           "ring, scratch"),
        state_counted=t["state_bytes"],
        window_over_stream=t["g0"]["held"] / lean["size"]["act"],
        window_over_state=t["g0"]["held"] / t["state_bytes"],
        input_over_stream=window_in / lean["size"]["act"])


def cycles(cfg, src, rows):
    by = {r["key"]: r for r in rows}
    npu, hop_s = src["stream_chain"]["npu"], src["exec_plane"]["facts"]["hop_ms"] / 1000
    clock, w = npu["clock_hz"], by["rtl_cycles"]
    frame = w["frame"] + w["decision"]
    call = src["exec_plane"]["baseline"]["total"]["call"]
    return dict(
        clock_hz=clock, hop_s=hop_s, frame_cycles_budget=npu["frame_cycles"],
        window=dict(cycles=w["window"], seconds=w["window"] / clock, mark="RTL",
                    clock_every_hop_hz=ws.clock_hz(w["window"], 1, hop_s),
                    min_interval_hops=ws.min_interval(w["window"], clock, hop_s)),
        stream_same_path=dict(cycles=frame, call=call, column=frame - call,
                              mark="model (a column of the RTL window run; a start on one column is not simulated)",
                              clock_hz=ws.clock_hz(frame, 1, hop_s), window_over_frame=w["window"] / frame,
                              window_over_column=w["window"] / (frame - call)),
        stream_scheme=dict(cycles=npu["cycles"], mark="model", clock_hz=ws.clock_hz(npu["cycles"], 1, hop_s),
                           busy_share=npu["cycles"] / npu["frame_cycles"],
                           source="results/stream_chain npu.cycles (the scheme's design)"))


def power(cfg, src, an, prices):
    """First-order uW of the two forms at one decision per hop, the decision nodes, the crossovers."""
    t, hop_s = an["totals"], src["exec_plane"]["facts"]["hop_ms"] / 1000
    inp = an["nodes"][0]
    window_in = inp["bytes"] * inp["T"]
    w_all = ws.window_uw(t, prices, hop_s, 1)
    w_in = ws.window_uw(t, prices, hop_s, 1, held=window_in)
    s1, dec = ws.stream_uw(an, prices, hop_s, 1)
    parts = src["stream_chain"]["system"]["parts"]
    names = ws.decision_nodes(an["nodes"])
    after = {r["name"] for r in an["nodes"] if r["name"] in names and r["kind"] != ws.DECISION_KIND}
    alt = [r for r in src["kws_patterns"]["window_alternative"]["rows"] if r["which"] == "config"][0]
    cross = dict(
        all_same=ws.crossover_interval(w_all, s1, dec),
        all_stream_every_hop=ws.crossover_interval(w_all, s1, dec, same_interval=False),
        input_same=ws.crossover_interval(w_in, s1, dec),
        input_stream_every_hop=ws.crossover_interval(w_in, s1, dec, same_interval=False))
    return dict(
        mark="model", unit="uW", hop_s=hop_s, groups=list(sf.GROUPS), prices=prices,
        window_every_hop=w_all, window_every_hop_input_only=w_in, stream_every_hop=s1, decision_nodes=dec,
        decision_node_names=sorted(ws.decision_nodes(an["nodes"])),
        held=dict(window_all=t["g0"]["held"], window_input_only=window_in, stream=t["state_bytes"]),
        crossover_hops=cross, crossover_first_hops={k: ws.first_above(v) for k, v in cross.items()},
        retention_limit_pw_bit=ws.retention_limit(s1, dec, t["g0"]["held"], t["state_bytes"]),
        nodes_after_mean=sf.group_uw(ws.node_counts(an["nodes"], after), prices, 1 / hop_s),
        running_sum_saving_uw=alt["f7_saving_uw"],
        conventions="G0 (window) reads a tensor once per reader, G2 (stream) once per tap in time: on one "
                    "convention the window form would read more, so its uW are on the low side. G2 has no "
                    "running sum: the mean over time reads its whole window at every decision; "
                    "running_sum_saving_uw is what the running sum of the built design saves at one decision "
                    "per hop (form F7 of results/kws_patterns), after which only nodes_after_mean follow the "
                    "decision interval",
        common=dict(frontend_uw=parts["frontend"], controller_uw=parts["controller"], scheme_npu_uw=parts["npu"],
                    note="the front end and the controller run every hop in both forms; scheme_npu_uw is the "
                         "scheme's own bill of the stream form (results/full_bill), a finer model than G2"))


def interval_rows(cfg, src, an, prices, rows, cyc, pw):
    by = {r["key"]: r for r in rows}
    reach = {r["interval_hops"]: r for r in src["stream_eval"]["stream"]["reach"]}
    t, hop_s = an["totals"], cyc["hop_s"]
    inp = an["nodes"][0]
    window_in = inp["bytes"] * inp["T"]
    full_1, saving = pw["stream_every_hop"]["total"], pw["running_sum_saving_uw"]
    after = pw["nodes_after_mean"]["total"]
    out = []
    for k in _val(cfg["intervals_hops"]):
        s, _ = ws.stream_uw(an, prices, hop_s, k)
        r = reach.get(k)
        out.append(dict(
            interval_hops=k, decisions_per_s=1 / (k * hop_s),
            mac_ratio=ws.advantage(by["mac"]["window"], by["mac"]["frame"], by["mac"]["decision"], k),
            rtl_cycles_ratio=ws.advantage(by["rtl_cycles"]["window"], by["rtl_cycles"]["frame"],
                                          by["rtl_cycles"]["decision"], k),
            rtl_cycles_ratio_mark=by["rtl_cycles"]["ratio_mark"],
            reach_clips=r["clips"] if r else None, reach_of=r["of"] if r else None,
            reach_fraction=r["fraction"] if r else None,
            window_clock_hz=ws.clock_hz(cyc["window"]["cycles"], k, hop_s),
            window_fits_clock=k >= cyc["window"]["min_interval_hops"],
            window_uw=ws.window_uw(t, prices, hop_s, k)["total"],
            window_input_only_uw=ws.window_uw(t, prices, hop_s, k, held=window_in)["total"],
            stream_uw=s["total"],
            stream_running_uw=full_1 - saving - after * (1 - 1 / k)))
    return out


def recognition(cfg, src):
    st = src["stream_eval"]["stream"]
    iso = src["stream_eval"]["isolated"]
    rows = []
    for off in _val(cfg["offsets_hops"]):
        a = st["aligned"][str(off)]
        rows.append(dict(offset_hops=off, windows=a["windows"], isolated=a["isolated"], window_rerun=a["window_rerun"],
                         stream=a["stream_execution"], stream_minus_window=a["stream_execution"] - a["window_rerun"],
                         logits_identical=a["logits_identical_rerun_vs_stream"]))
    return dict(mark="measured", source="results/stream stream_eval.json (public test set, existing weights, clips "
                "joined in time)", clips=iso["clips"], isolated_correct=iso["correct"], decisions=st["decisions"],
                rows=rows)


def cold(cfg, src, an, pw):
    """From cold to the first decision, under two conditions for the stream form (`full`, `clean`)."""
    t, hop_s = an["totals"], pw["hop_s"]
    full, clean = ws.full_from(t["lag"], t["window_frames"]), ws.clean_from(t["lag"], t["window_frames"])
    e_w = ws.dynamic_uw(pw["window_every_hop"]) * hop_s * 1e6
    e_dec = pw["decision_nodes"]["total"] * hop_s * 1e6
    e_hop = ws.dynamic_uw(pw["stream_every_hop"]) * hop_s * 1e6 - e_dec
    c = ws.cold_start(e_w, e_hop, e_dec, clean, t["window_frames"])
    c.update(mark="model (energy), counted (frames)", unit="pJ, input frames", lag_hops=t["lag"], clean_from=clean,
             full_from=full, hop_pj=e_hop, decision_pj=e_dec, settle_hops=sf.settle(an)["hops"],
             full=ws.cold_start(e_w, e_hop, e_dec, full, t["window_frames"]),
             conditions=dict(
                 full="the first stream decision that pools a whole window of computed frames; its first pooled "
                      "frames read zeros before the start, as the window form reads the zero padding of its left "
                      "edge: the condition under which the two forms are alike",
                 clean="the first stream decision that depends on nothing before the start (the top-level "
                       "fields): stricter than what the window form's first decision meets"),
             note="retention is left out on both sides; how many of the stream decisions before either point are "
                  "wrong is not measured")
    return c


def _with_total(rows, prices):
    total = dict(kind="all", bytes=sum(r["bytes"] for r in rows), retention_uw=sum(r["retention_uw"] for r in rows),
                 read_uw=sum(r["read_uw"] for r in rows), write_uw=sum(r["write_uw"] for r in rows))
    total["reads_per_byte_s"] = total["read_uw"] / (8 * prices["read_pj_bit"] * 1e-6) / total["bytes"]
    total["leak_ceiling"] = 1 + (total["read_uw"] + total["write_uw"]) / total["retention_uw"]
    return rows + [total]


def state(cfg, src, an, prices, hop_s):
    """What the stream form pays for the state it keeps, by kind of ring: as G2 counts it (the mean over time
    reads its whole window at every decision) and with the running sum of the built design."""
    built = [r for r in src["kws_patterns"]["built_has"]["rows"] if r["form"] == "F7"]
    extra = prices["ret_pw_bit"]
    return dict(
        mark="model", unit="bytes, uW, 1 / s", rows=_with_total(ws.store_rows(an, prices, hop_s), prices),
        rows_running=_with_total(ws.store_rows(an, prices, hop_s, running=True), prices),
        built_has_running_sum=bool(built), built_basis=built[0]["basis"] if built else None,
        breakeven=dict(extra_pw_bit=extra, saved_pj_bit=prices["read_pj_bit"],
                       reads_per_s=ws.breakeven_rate(extra, prices["read_pj_bit"]),
                       note="a cell that leaks one more retention of the price list per bit and saves one read of "
                            "the price list at every delivery; both are placeholders"),
        note="`rows`: the window ring is read whole by the mean over time at every decision (G2, one decision per "
             "hop here; the read falls with the decision interval). `rows_running`: the mean is a running sum, "
             "only the oldest frame of the window ring is read per hop; the sum is a register outside the ring "
             "and is not in the rows")


def checks(d, cfg, src, an):
    out = []

    def add(key, ok, detail):
        out.append(dict(key=key, ok=bool(ok), detail=detail))

    by = {r["key"]: r for r in d["per_decision"]}
    facts, base = src["exec_plane"]["facts"], src["exec_plane"]["baseline"]["total"]
    t = an["totals"]
    add("mac_adds_up", by["mac"]["window"] == facts["window_frames"] * by["mac"]["frame"] + by["mac"]["decision"]
        and t["g0"]["mac"] == by["mac"]["window"] and t["mac"] == facts["hop_macs"],
        f"{by['mac']['window']} = {facts['window_frames']} x {by['mac']['frame']} + {by['mac']['decision']}; the "
        "public-table graph counts the same window and hop MAC")
    probe = [r for r in src["probe"] if r["run"] == cfg["probe_run"]]
    add("rtl_cycles_match_probe", by["rtl_cycles"]["window"] == sum(int(r["cycles"]) for r in probe),
        f"window {by['rtl_cycles']['window']} cycles in results/exec_plane and over the {len(probe)} descriptors "
        "of results/hw/nc_probe")
    add("rtl_bytes_match_exec_plane", all(
        abs(by[k]["frame"] + by[k]["decision"] - base[b]) < 1e-6 for k, b in (("rtl_read", "rd_bytes"),
                                                                               ("rtl_written", "wr_bytes"))),
        f"per frame read {base['rd_bytes']:.1f}, written {base['wr_bytes']:.1f}")
    fo = {(r["network"], r["variant"], r["design"]): r for r in src["kws_patterns"]["first_order"]["rows"]}
    g0, g2 = fo[(cfg["network"], cfg["variant"], "G0")], fo[(cfg["network"], cfg["variant"], "G2")]
    p = d["power"]
    add("first_order_matches_kws_patterns", abs(p["window_every_hop"]["total"] - g0["total"]) < 1e-4
        and abs(p["stream_every_hop"]["total"] - g2["total"]) < 1e-4,
        f"G0 {g0['total']} and G2 {g2['total']} uW at one decision per hop")
    add("state_matches", t["state_bytes"] == d["storage"]["stream"]["state"] == facts["state_bytes"],
        f"{t['state_bytes']} B of state in the graph, results/access_trace and results/exec_plane")
    add("clean_matches_settle", d["cold_start"]["clean_from"] + 1 == d["cold_start"]["settle_hops"],
        f"first clean decision at input frame {d['cold_start']['clean_from']}; a constant input stops every node "
        f"at hop {d['cold_start']['settle_hops']}")
    iv = d["interval"]["rows"]
    add("interval_monotone", all(a["window_uw"] > b["window_uw"] and a["stream_uw"] >= b["stream_uw"]
                                 for a, b in zip(iv, iv[1:])), "both forms fall with the interval")
    x = p["crossover_hops"]
    fx = p["crossover_first_hops"]
    add("crossover_brackets", all(
        k is not None and (ws.window_uw(t, p["prices"], p["hop_s"], k - 1, held=h)["total"]
                           >= ws.stream_uw(an, p["prices"], p["hop_s"], k - 1)[0]["total"])
        and (ws.window_uw(t, p["prices"], p["hop_s"], k, held=h)["total"]
             < ws.stream_uw(an, p["prices"], p["hop_s"], k)[0]["total"])
        for k, h in ((fx["all_same"], None), (fx["input_same"], p["held"]["window_input_only"]))),
        f"same interval: the window form is the cheaper one from {fx['all_same']} hops (all retained, equal at "
        f"{x['all_same']:.2f}), from {fx['input_same']} (input only, equal at {x['input_same']:.2f}); the "
        "interval before is not cheaper")
    add("cold_start_order", d["cold_start"]["full_from"] < d["cold_start"]["clean_from"]
        and d["cold_start"]["full"]["stream_pj"] < d["cold_start"]["stream_pj"],
        f"a full window is pooled from input frame {d['cold_start']['full_from']}, nothing before the start is "
        f"read from {d['cold_start']['clean_from']}")
    sr = d["state"]["rows_running"]
    add("running_sum_only_changes_window_reads", all(
        a["read_uw"] == b["read_uw"] for a, b in zip(d["state"]["rows"], sr) if a["kind"] in ("line", "delay"))
        and sr[2]["read_uw"] < d["state"]["rows"][2]["read_uw"] and d["state"]["built_has_running_sum"],
        "line and delay rings are read alike; the built design has the running sum (results/kws_patterns "
        "built_has F7)")
    st = d["state"]["rows"]
    add("state_kinds_add_up", st[-1]["bytes"] == t["state_bytes"]
        and abs(st[-1]["read_uw"] + st[-1]["write_uw"] - p["stream_every_hop"]["state_traffic"]) < 1e-9
        and abs(st[-1]["retention_uw"] - p["stream_every_hop"]["state_retention"]) < 1e-9,
        f"{st[-1]['bytes']} B; traffic {p['stream_every_hop']['state_traffic']:.4f} and retention "
        f"{p['stream_every_hop']['state_retention']:.4f} uW of the stream form")
    reach = [r for r in iv if r["reach_clips"] is not None]
    add("reach_carried", len(reach) == len(src["stream_eval"]["stream"]["reach"])
        and all(a["reach_clips"] >= b["reach_clips"] for a, b in zip(reach, reach[1:])),
        f"{len(reach)} measured intervals, the reach falls with the interval")
    return out


def collect(cfg, src):
    n = src["patterns_config"]["networks"][cfg["network"]]
    an = sf.analyse(sf.bcresnet_nodes(n["table"], _val(n["add_order"])), _val(n["window_frames"]))
    prices = prices_of(src, cfg["price_set"])
    rows = per_decision(cfg, src, an)
    cyc = cycles(cfg, src, rows)
    pw = power(cfg, src, an, prices)
    d = dict(
        command=COMMAND, depends=sorted(cfg["sources"].values()),
        placeholder="every uW is a first-order model on the placeholder constants of configs/memcim.json as "
                    "results/kws_patterns prices them (memory price set `%s`); no process data" % cfg["price_set"],
        network=dict(key=cfg["network"], variant=cfg["variant"], name=n["name"], mark=n["mark"],
                     window_frames=_val(n["window_frames"]), window_mark=n["window_frames"]["mark"]),
        per_decision=rows, storage=storage(cfg, src, an), cycles=cyc, power=pw,
        interval=dict(note=cfg["intervals_hops"]["note"], rows=interval_rows(cfg, src, an, prices, rows, cyc, pw)),
        recognition=recognition(cfg, src), cold_start=cold(cfg, src, an, pw),
        state=state(cfg, src, an, prices, pw["hop_s"]))
    d["checks"] = checks(d, cfg, src, an)
    return d


def build_page(template, data):
    """The template with the data in its one slot (`/*DATA*/null`)."""
    slot = "/*DATA*/null"
    if template.count(slot) != 1:
        raise ValueError("the template must hold the data slot exactly once")
    return template.replace(slot, json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/"))


def to_csv(rows):
    buf = io.StringIO()
    w = csv.DictWriter(buf, fieldnames=[k for k in rows[0] if k != "source"], lineterminator="\n",
                       extrasaction="ignore")
    w.writeheader()
    for r in rows:
        w.writerow({k: ("" if v is None else f"{v:.7g}" if isinstance(v, float) else v) for k, v in r.items()})
    return buf.getvalue()


def _n(v, digits=0):
    return "-" if v is None else f"{v:,.{digits}f}"


def report(d):
    p, c, s, cs = d["power"], d["cycles"], d["storage"], d["cold_start"]
    fx, cf = p["crossover_first_hops"], cs["full"]
    lines = [
        "# Whole-window recomputation against per-frame streaming", "",
        f"{d['network']['name']}, window {d['network']['window_frames']} frames "
        f"({d['network']['window_mark']}), hop {p['hop_s'] * 1000:g} ms. {d['placeholder']}.", "",
        "## 1. One decision", "",
        "`window`: one evaluation of the whole window. `frame`: one streamed hop without the nodes only a decision "
        "needs. `decision`: those nodes. Ratio = window / (frame + decision); `even` = the interval in hops at "
        "which one window evaluation equals the streamed hops in between.", "",
        "| quantity | unit | window | frame | decision | ratio at 1 hop | even (hops) | mark of the window | mark "
        "of frame and decision |", "|---|---|---|---|---|---|---|---|---|"]
    for r in d["per_decision"]:
        lines.append(f"| {r['key']} | {r['unit']} | {_n(r['window'])} | {_n(r['frame'], 1)} | {_n(r['decision'])} | "
                     f"{_n(r['ratio_every_hop'], 1)} | {_n(r['even_interval_hops'], 1)} | {r['mark']} | "
                     f"{(r['frame_mark'] or r['mark']).split(' (')[0]} |")
    lines += [
        "", "`rtl_*`: the existing whole-window data path in simulation; its streamed frame is a column of the same "
        "run (a model, not simulated), not a streaming design. `ref_*`: the reference designs of the graph (the "
        "window form reads a tensor once per reader, the stream form once per tap in time, so that read ratio is "
        "on the low side).", "",
        "## 2. Storage", "",
        f"- Window form: {_n(s['window']['total'])} B = input window {_n(s['window']['input'])} + peak of live "
        f"tensors {_n(s['window']['peak_live'])} (counted, graph order, nothing in place).",
        f"- Stream form: {_n(s['stream']['total'])} B = state {_n(s['stream']['state'])} + newest frames "
        f"{_n(s['stream']['newest'])} + scratch {_n(s['stream']['scratch'])} (results/access_trace).",
        f"- Ratio {s['window_over_stream']:.2f} ({s['window_over_state']:.2f} against the state alone). The input "
        f"window alone is {s['input_over_stream']:.2f} of the stream form's storage.", "",
        "## 3. Cycles and clock", "",
        f"- Whole window on the existing data path: {_n(c['window']['cycles'])} cycles (RTL) = "
        f"{c['window']['seconds']:.3f} s at {c['clock_hz'] / 1e6:g} MHz, so at that clock a decision at most every "
        f"{c['window']['min_interval_hops']} hops; one decision per hop needs "
        f"{c['window']['clock_every_hop_hz'] / 1e6:.1f} MHz.",
        f"- A streamed frame on the same data path (model: a column of the window run): "
        f"{_n(c['stream_same_path']['cycles'], 1)} cycles, "
        f"{_n(c['stream_same_path']['call'])} of them per call: {c['stream_same_path']['window_over_frame']:.1f} "
        f"times fewer than the window ({c['stream_same_path']['window_over_column']:.1f} without the per-call "
        f"part), clock {c['stream_same_path']['clock_hz'] / 1e6:.2f} MHz.",
        f"- The scheme's design: {_n(c['stream_scheme']['cycles'], 1)} cycles per hop (model), "
        f"{c['stream_scheme']['busy_share']:.1%} of the {_n(c['frame_cycles_budget'])} cycles of a hop at "
        f"{c['clock_hz'] / 1e6:g} MHz.", "",
        "## 4. Against the decision interval", "",
        "| interval (hops) | decisions / s | MAC ratio | reach of the stream form (keyword clips) | window clock "
        f"(MHz) | fits {c['clock_hz'] / 1e6:g} MHz | window uW | window uW, input only | stream uW | stream uW, "
        "running sum |", "|---|---|---|---|---|---|---|---|---|---|"]
    for r in d["interval"]["rows"]:
        reach = (f"{_n(r['reach_clips'])} / {_n(r['reach_of'])} ({r['reach_fraction']:.2%})"
                 if r["reach_clips"] is not None else "not measured")
        lines.append(f"| {r['interval_hops']} | {r['decisions_per_s']:.2f} | {r['mac_ratio']:.2f} | {reach} | "
                     f"{r['window_clock_hz'] / 1e6:.2f} | {'yes' if r['window_fits_clock'] else 'no'} | "
                     f"{r['window_uw']:.3f} | {r['window_input_only_uw']:.3f} | {r['stream_uw']:.3f} | "
                     f"{r['stream_running_uw']:.3f} |")
    lines += [
        "", "`window uW`: the input window and the peak of the live tensors retained all the time "
        f"({_n(p['held']['window_all'])} B); `input only`: only the input window ({_n(p['held']['window_input_only'])} "
        "B) is retained between decisions, switching the rest off and on is not priced. `stream uW`: the nodes "
        f"{', '.join(p['decision_node_names'])} run once per decision, every other node every hop. The front end "
        f"({p['common']['frontend_uw']:.3f} uW) and the controller ({p['common']['controller_uw']:.4f} uW) run every "
        "hop in both forms and are not in these columns.", "",
        f"- At one decision per hop: window {p['window_every_hop']['total']:.2f} uW, stream "
        f"{p['stream_every_hop']['total']:.3f} uW (the decision nodes are "
        f"{p['decision_nodes']['total']:.4f} uW of it).",
        f"- Both deciding every k hops, the window form is the cheaper one from k = {fx['all_same']} hops "
        f"(everything retained) or {fx['input_same']} hops (input only); against a stream form that keeps "
        f"deciding every hop, from {fx['all_stream_every_hop']} or {fx['input_stream_every_hop']} hops. With "
        f"everything retained there is no such interval once retention costs {p['retention_limit_pw_bit']:.2f} "
        f"pW per bit or more (the price list has {p['prices']['ret_pw_bit']:g}).",
        f"- {p['conventions'][0].upper() + p['conventions'][1:]}: {p['running_sum_saving_uw']:.4f} and "
        f"{p['nodes_after_mean']['total']:.4f} uW.",
        "- The reach is that of the stream form (a keyword clip is reached at every phase when its run of correct "
        "stream decisions is at least the interval) and is measured up to 50 hops; what the window form reaches "
        "at an interval is not measured, section 5 has its two window positions.", "",
        "## 5. Recognition", "",
        f"{_n(d['recognition']['clips'])} clips, {_n(d['recognition']['decisions'])} stream decisions; isolated "
        f"clips: {_n(d['recognition']['isolated_correct'])} correct (measured, {d['recognition']['source']}).", "",
        "| window offset (hops) | windows | window re-run correct | stream correct | stream - window | identical "
        "logits |", "|---|---|---|---|---|---|"]
    for r in d["recognition"]["rows"]:
        lines.append(f"| {r['offset_hops']} | {_n(r['windows'])} | {_n(r['window_rerun'])} | {_n(r['stream'])} | "
                     f"{r['stream_minus_window']:+d} | {r['logits_identical']} |")
    lines += [
        "", "## 6. Cold start", "",
        f"- Window form: {cs['window_frames']} input frames and one evaluation, {_n(cs['window_pj'] / 1e3, 1)} nJ. "
        "Its first frames read the zero padding of the left edge.",
        f"- Stream form, like for like: the first decision that pools a whole window of computed frames is at "
        f"input frame {cs['full_from']} (lag {cs['lag_hops']} + window - 1), {cf['stream_frames']} hops, "
        f"{_n(cf['stream_pj'] / 1e3, 1)} nJ: {cf['stream_over_window']:.2f} times the window form; one decision "
        f"per hop from there, the stream form has spent less from decision {cf['decisions_first']} on "
        f"(equal at {cf['decisions_even']:.2f}).",
        f"- Stream form, stricter: the first decision that depends on nothing before the start is at input frame "
        f"{cs['clean_from']} (2 x lag + window - 1), {cs['stream_frames']} hops, {_n(cs['stream_pj'] / 1e3, 1)} nJ: "
        f"{cs['stream_over_window']:.2f} times; less from decision {cs['decisions_first']} on (equal at "
        f"{cs['decisions_even']:.2f}).",
        f"- {cs['note'][0].upper() + cs['note'][1:]}.", "",
        "## 7. What the stream form pays for its state", "",
        "| ring kind | bytes | retention uW | read uW | write uW | reads of a held byte / s | leak ceiling |",
        "|---|---|---|---|---|---|---|"]
    for tag, rows in (("", d["state"]["rows"]), (", running sum", d["state"]["rows_running"][2:])):
        for r in rows:
            lines.append(f"| {r['kind']}{tag} | {_n(r['bytes'])} | {r['retention_uw']:.4f} | {r['read_uw']:.4f} | "
                         f"{r['write_uw']:.4f} | {_n(r['reads_per_byte_s'], 1)} | {r['leak_ceiling']:.2f} |")
    b = d["state"]["breakeven"]
    lines += [
        "", "`leak ceiling` = 1 + (read + write) / retention: how many times more a cell of that store may leak per "
        "bit and still break even if it removed all of the store's access energy and changed nothing else (model, "
        "placeholder prices). The first four rows are G2: the window ring is read whole by the mean over time at "
        "every decision, one decision per hop here. The last two are with the running sum the built design has: "
        "only the oldest frame of the window ring is read per hop (the sum is a register outside the ring).",
        f"- Per bit: a cell that leaks {b['extra_pw_bit']:g} pW more and saves one read ({b['saved_pj_bit']:.4f} pJ) "
        f"at every delivery spends less above {b['reads_per_s']:.1f} deliveries per second.", "",
        "## Limits", "",
        "- The uW are first-order counts times placeholder prices: no clock tree, no control, no leakage of the "
        "logic, no cost of switching storage off and on. They order the two forms; they are not a power figure.",
        "- The window form's cycles are those of one existing data path; another whole-window design would differ. "
        "The per-frame bytes and cycles of that data path are a column of its window run (a model): a start on "
        "one column is not simulated.",
        "- Recognition is measured on isolated one-second clips joined in time, with the existing weights.", ""]
    return "\n".join(lines)


README = """# results/window_stream

Whole-window recomputation against per-frame streaming for BC-ResNet-1: what one decision costs in either form
(MAC, memory traffic, storage, cycles), how the comparison moves with the interval between decisions, what the two
forms recognise, and what a cold start costs. Generated artifacts only (this README excepted):

    {command}

Inputs: configs/window_stream.json, configs/kws_patterns.json (the public table of the network), results/exec_plane,
results/hw/nc_probe, results/access_trace, results/stream, results/kws_patterns (price list), results/stream_chain.

| file | content |
|---|---|
| window_stream.json | every table as data with units and marks |
| window_stream.md | the same as tables, with limits |
| per_decision.csv | one row per quantity: whole window, streamed frame, decision nodes, ratio |
| interval.csv | one row per decision interval: ratios, reach, clock of the window form, first-order uW |
| window_stream.html | the page (opens offline): this result embedded in scripts/templates/window_stream.html |

Marks: `counted` from the graph; `RTL` from the simulation of the existing whole-window data path; `measured` on
the public test set with the existing weights; `model` = first-order uW on the placeholder constants of
configs/memcim.json. No process data enters.
"""


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--config", default=str(ROOT / "configs/window_stream.json"))
    ap.add_argument("--out", default=str(ROOT / "results/window_stream"))
    args = ap.parse_args(argv)
    cfg = json.loads(Path(args.config).read_text(encoding="utf-8"))
    try:
        src = load_sources(cfg)
    except FileNotFoundError as e:
        print(f"missing input: {e} (see the module docstring)", file=sys.stderr)
        return 2
    d = _round(collect(cfg, src))
    try:
        page = build_page(TEMPLATE.read_text(encoding="utf-8"),
                          dict(d, zh=json.loads(TEXT.read_text(encoding="utf-8"))))
    except FileNotFoundError as e:
        print(f"missing input: {e} (see the module docstring)", file=sys.stderr)
        return 2
    for c in d["checks"]:
        print(f"{'ok' if c['ok'] else 'FAILED':7s} {c['key']}  [{c['detail']}]")
    if not all(c["ok"] for c in d["checks"]):
        print("a check failed: nothing written", file=sys.stderr)
        return 1
    outputs = {"window_stream.json": json.dumps(d, indent=1, ensure_ascii=False) + "\n",
               "window_stream.md": report(d), "README.md": README.format(command=COMMAND),
               "per_decision.csv": to_csv(d["per_decision"]), "interval.csv": to_csv(d["interval"]["rows"]),
               "window_stream.html": page}
    if any(LOCAL.search(v) for v in outputs.values()):
        print("an output holds a local path: nothing written", file=sys.stderr)
        return 1
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    for name, body in outputs.items():
        (out / name).write_text(body, encoding="utf-8")
    print(f"window_stream: wrote {len(outputs)} files to "
          f"{out.relative_to(ROOT) if out.is_relative_to(ROOT) else out.name}; {len(d['checks'])} checks ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
