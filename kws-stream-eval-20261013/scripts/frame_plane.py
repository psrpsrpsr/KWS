"""Frame machine for the streaming execution of BC-ResNet-1 (results/frame_plane/): the state a frame-by-frame
execution keeps, the steps of one frame on candidate PE geometries, their cycles under assumed builds next to the
measured baseline data path, and a bit-exact comparison with stream execution.

Usage (from the project root):
    ~/miniforge3/envs/py312/bin/python scripts/frame_plane.py [--bundle bundle/bcresnet_w8a8_v1]
        [--exec-plane results/exec_plane] [--out results/frame_plane] [--frames N]

Inputs:
- The BC-ResNet-1 integer bundle and its golden inputs (bundle/ is not in git). The golden inputs, joined in time,
  are the feature stream of the bit-exact comparison; without them a seeded random stream is used. No weight,
  activation or feature value goes into an output: counts, and numbers of differing values, only.
- results/exec_plane/exec_plane.json (scripts/exec_plane.py): the counts of the same geometries from the mapping
  programs, the work outside the PE and the measured baseline rescheduled per frame. Used for checks and for the
  comparison.
- configs/frame_machine.json: candidate geometries and the builds (assumed port widths and unit counts).
- scripts/templates/frame_plane.html: the page (`/*DATA*/null` is replaced by the data).

Exit code 2 without the bundle, the exec_plane results or the template; 1 when a check fails or an output holds a
local path (nothing is written).
"""
import argparse
import csv
import io
import json
import math
import re
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from kwsnpu import bcresnet as bc  # noqa: E402
from kwsnpu import cimsched as cs  # noqa: E402
from kwsnpu import execplane as ep  # noqa: E402
from kwsnpu import framemachine as fm  # noqa: E402
from kwsnpu import mapping as mp  # noqa: E402
from kwsnpu import scenario as sn  # noqa: E402
from kwsnpu import streamexec as se  # noqa: E402

COMMAND = "~/miniforge3/envs/py312/bin/python scripts/frame_plane.py"
SEED = 20261007
STEP_FIELDS = ("node", "op", "row", "beats", "triggers", "lanes", "lanes_used", "cols_used", "cells", "sums",
               "psum_adds", "outputs", "words4", "wordsN", "in_bytes", "requants", "lookups", "again", "write",
               "macs")
OPS = ("pe", "pool", "add", "lut", "wsum")
BASE_CATEGORIES = ("weights", "address", "read", "compute", "emit", "control")


def _csv(rows):
    buf = io.StringIO()
    w = csv.DictWriter(buf, fieldnames=list(rows[0]), lineterminator="\n")
    w.writeheader()
    w.writerows(rows)
    return buf.getvalue()


def _table(cols, rows):
    out = ["| " + " | ".join(c[0] for c in cols) + " |", "|" + "|".join("---:" if c[2] else "---" for c in cols) + "|"]
    for r in rows:
        out.append("| " + " | ".join(c[1](r) for c in cols) + " |")
    return "\n".join(out)


def _n(v):
    return f"{v:,.0f}"


# ---------------------------------------------------------------- static views

def node_table(bundle):
    """One row per node: what it is, the look-ahead it adds, its lag, and its ring under both policies."""
    shapes = bc.infer_shapes(bundle)
    convs = {c.name: c for c in mp.bundle_convs(bundle)}
    sched = {p: fm.schedule(bundle, p) for p in fm.POLICIES}
    lag = sched["hold"]["lag"]
    rows = [dict(index=-1, name=bundle.input_name, op="input", stage="input", kind="input",
                 channels=shapes[bundle.input_name][0], rows=shapes[bundle.input_name][1], lag=0, lookahead=0,
                 per_frame=1, **{f"depth_{p}": sched[p]["depth"][bundle.input_name] for p in fm.POLICIES})]
    for i, node in enumerate(bundle.nodes):
        name = node["name"]
        c, f, _ = shapes[name]
        framed = name in lag
        own = lag[name] - max(lag[k] for k in node["inputs"]) if framed else 0
        rows.append(dict(index=i, name=name, op=node["op"], stage=bc.node_stage(name),
                         kind=ep.kind(convs[name]) if name in convs else node["op"], channels=c, rows=f,
                         lag=lag[name] if framed else lag[sched["hold"]["src"]], lookahead=own, per_frame=int(framed),
                         **{f"depth_{p}": sched[p]["depth"].get(name, 1) for p in fm.POLICIES}))
    return rows, sched


def state_rows(bundle, sched):
    out = []
    for p in fm.POLICIES:
        for r in fm.state_table(bundle, sched[p]):
            out.append(dict(policy=p, **r))
    return out


def redo_macs(bundle, sched):
    """MAC per frame of the nodes the recompute policy runs a second time, and the largest frame among them."""
    convs = {c.name: c for c in mp.bundle_convs(bundle)}
    shapes = bc.infer_shapes(bundle)
    macs, peak = 0, 0
    for group in sched["redo"].values():
        for k, (p, _) in group.items():
            macs += convs[p].macs // convs[p].out_shape[2]
            peak = max(peak, math.prod(shapes[k][:2]))
    return macs, peak


# ---------------------------------------------------------------- programs and cycles

def programs(bundle, candidates, sweep_words=()):
    """{(N, M): {policy: (steps, rows)}} with the lane reads counted for both layouts at 4 and N bytes, and
    channel-fastest at the word sizes of the sweep."""
    out = {}
    for n, m in candidates:
        geo = mp.Geometry(n, m)
        words = [(lay, w) for lay in fm.LAYOUTS for w in (4, n)] + [("cf", w) for w in sweep_words]
        words = tuple(dict.fromkeys(words))
        out[n, m] = {p: fm.program(bundle, geo, p, words=words) for p in fm.POLICIES}
    return out


def build_of(cfg, build, residency):
    b = {k: v for k, v in cfg["builds"][build].items() if k not in ("mark", "note")}
    b["row_load"] = cfg["residency"][residency]["row_load"]
    return b


def candidate_rows(progs, cfg, facts, extra_macs):
    """One row per geometry, policy, build and residency: the program's counts and its cycles by category.
    pe_share is the part of the cycles in which the PE computes (beats / cycles); under an overlapped build the
    category `compute` is smaller, it holds only the steps the PE bounds.
    Two kinds of work the cycle rule does not charge are sized next to it:
      param_cycles   every parameter outside the tables (bias, multipliers, shifts, offsets) is used at least once
                     per frame; read through the build's memory word that is ceil(bytes / word) accesses
      psum_cycles    one store and one load for every partial sum added to a waiting one. An upper bound: the
                     count includes sums that wait inside a visit, which need neither."""
    hop_s = cfg["frame_ms"] / 1e3
    param_bytes = facts["aux_bytes"] - facts["aux"]["table"]
    out = []
    for (n, m), by_policy in progs.items():
        geo = mp.Geometry(n, m)
        for policy, (steps, rows) in by_policy.items():
            t = fm.totals(steps)
            for build in cfg["builds"]:
                for res in cfg["residency"]:
                    b = build_of(cfg, build, res)
                    cyc = fm.cost(steps, geo, b)
                    tot = {k: sum(c[k] for c in cyc) for k in fm.CATEGORIES}
                    cycles = sum(tot.values())
                    word = n if b["word"] == "N" else b["word"]
                    out.append(dict(
                        N=n, M=m, policy=policy, build=build, residency=res, rows=rows, steps=len(steps),
                        visits=t["visits"], beats=t["beats"], again_beats=t["again_beats"], lanes=t["lanes"],
                        psum_adds=t["psum_adds"], pe_outputs=t["pe_outputs"], ew_outputs=t["ew_outputs"],
                        ew_in_bytes=t["ew_in_bytes"], ew_requants=t["ew_requants"], lookups=t["lookups"],
                        written=t["written"], macs=facts["hop_macs"] + (extra_macs if policy == "recompute" else 0),
                        words_cf4=t["words_cf4"], words_fc4=t["words_fc4"], words_cfN=t[f"words_cf{n}"],
                        words_fcN=t[f"words_fc{n}"], word=word, lane_words=t[f"words_{b['layout']}{word}"],
                        **tot, cycles=cycles, clock_khz=ep.clock_hz(cycles, hop_s) / 1e3,
                        pe_share=t["beats"] / cycles, param_cycles=-(-param_bytes // word),
                        psum_cycles=2 * t["psum_adds"]))
    return out


def sweep_rows(progs, cfg):
    """One row per geometry, policy, residency and point of the build grid (word, units, pipelined)."""
    grid, ctl = cfg["sweep"], cfg["builds"]["lean"]["ctl"]
    out = []
    for (n, m), by_policy in progs.items():
        geo = mp.Geometry(n, m)
        for policy, (steps, _) in by_policy.items():
            for res, r in cfg["residency"].items():
                for pip in (False, True):
                    for units in grid["units"]:
                        for word in grid["word"]:
                            cyc = fm.cost(steps, geo, dict(word=word, layout="cf", units=units, pipelined=pip,
                                                           row_load=r["row_load"], ctl=ctl))
                            tot = {k: sum(c[k] for c in cyc) for k in fm.CATEGORIES}
                            out.append(dict(N=n, M=m, policy=policy, residency=res, word=word, units=units,
                                            pipelined=int(pip), **tot, cycles=sum(tot.values())))
    return out


# ---------------------------------------------------------------- bit-exact comparison

def feature_stream(bundle_dir, frames):
    """(int8 [F, frames], source): the golden inputs joined in time, or a seeded random stream."""
    golden = bundle_dir / "golden"
    if (golden / "manifest.json").exists():
        g = bc.load_bundle(golden, verify=False)
        x = np.asarray(g.load(g.manifest["metadata"]["input_tensor"]))
        feat = np.concatenate([s[0] for s in x], axis=1)
        if feat.shape[1] >= frames:
            return feat[:, :frames].astype(np.int8), f"the first {frames} frames of the golden inputs joined in time"
    rng = np.random.default_rng(SEED)
    return rng.integers(-128, 128, size=(40, frames), dtype=np.int8), f"a random stream of {frames} frames (seeded)"


def compare(bundle, feat, candidates):
    """Run every candidate and policy on feat and compare with stream execution. One row per run."""
    ref, proj = se.stream_logits(bundle, feat), se.project_stream(bundle, feat)
    out = []
    for n, m in candidates:
        for policy in fm.POLICIES:
            lg, pj, mach = fm.run(bundle, feat, mp.Geometry(n, m), policy)
            before = mach.macs
            mach.push(feat[:, -1])                      # one more frame in steady state, to count its MAC
            out.append(dict(N=n, M=m, policy=policy, frames=feat.shape[1], decisions=len(lg),
                            decisions_differ=int((lg != ref[:len(lg)]).any(axis=1).sum()),
                            values=int(pj.size), values_differ=int((pj != proj[:, :pj.shape[1]]).sum()),
                            distinct_values=int(np.unique(pj).size),
                            distinct_decisions=int(np.unique(lg.argmax(axis=1)).size),
                            state_bytes=mach.state_bytes(), frame_macs=mach.macs - before, lag=mach.lag))
    return out


# ---------------------------------------------------------------- checks

def checks(facts, nodes, sched, states, cands, runs, xp, extra_macs, bundle, sweep, cfg):
    out = []

    def add(name, ok, detail):
        out.append(dict(name=name, ok=bool(ok), detail=detail))

    dec, val = sum(r["decisions"] for r in runs), sum(r["values"] for r in runs)
    add(f"frame machine = stream execution, bit for bit ({len(runs)} runs: every candidate, both policies)",
        dec and not sum(r["decisions_differ"] for r in runs) and not sum(r["values_differ"] for r in runs),
        f"{sum(r['decisions_differ'] for r in runs)} of {dec} decisions and "
        f"{sum(r['values_differ'] for r in runs)} of {val} pool-input values differ")
    add("the comparison is not vacuous: the compared pool-input values take many values",
        min(r["distinct_values"] for r in runs) >= 32,
        f"{min(r['distinct_values'] for r in runs)} distinct values, "
        f"{min(r['distinct_decisions'] for r in runs)} distinct top classes")
    hold = sum(r["bytes"] for r in states if r["policy"] == "hold")
    buf = sum(b["bytes"] for b in bc.streaming_buffers(bundle))
    add("state of the hold policy = bcresnet.streaming_buffers = the state of results/exec_plane",
        hold == buf == facts["state_bytes"] and all(r["state_bytes"] == hold for r in runs if r["policy"] == "hold"),
        f"{hold} = {buf} = {facts['state_bytes']}")
    rec = sum(r["bytes"] for r in states if r["policy"] == "recompute")
    shapes, lag = bc.infer_shapes(bundle), sched["hold"]["lag"]
    saved = sum(math.prod(shapes[k][:2]) * (lag[a] - lag[k]) for a, g in sched["recompute"]["redo"].items() for k in g)
    add("state of the recompute policy = hold - the rings of the recomputed inputs",
        rec == hold - saved and all(r["state_bytes"] == rec for r in runs if r["policy"] == "recompute"),
        f"{rec} = {hold} - {saved}")
    bad = [r for r in runs if r["frame_macs"] != facts["hop_macs"] + (extra_macs if r["policy"] == "recompute" else 0)]
    add("MAC of one steady frame counted in the machine = MAC of the hop (+ the recomputed nodes)", not bad,
        f"{facts['hop_macs']} hold, {facts['hop_macs'] + extra_macs} recompute; {len(bad)} runs differ")
    geo = {(r["N"], r["M"]): r for r in xp["geometry"]}
    diff = 0
    for r in cands:
        if r["policy"] == "hold":
            g = geo[r["N"], r["M"]]
            diff += (r["rows"], r["beats"], r["lanes"], r["psum_adds"], r["pe_outputs"]) != (
                g["rows"], g["beats"], g["xin_bytes"], g["psum_adds"], g["outputs"])
    add("programs of the hold policy: rows, beats, lane bytes, partial sums, outputs = results/exec_plane", not diff,
        f"{len({(r['N'], r['M']) for r in cands})} geometries, {diff} rows differ")
    off = {o["op"]: o for o in xp["offpe"]}
    r0 = next(r for r in cands if r["policy"] == "hold")
    pool = int(off["avg_pool2d"]["requant_ops"] + off["add"]["requant_ops"])
    add("work outside the PE: re-quantisations of pooling and adds, lookups = results/exec_plane",
        (r0["ew_requants"], r0["lookups"]) == (pool, int(off["lut"]["lut_ops"])),
        f"{r0['ew_requants']} = {pool}, {r0['lookups']} = {int(off['lut']['lut_ops'])}")
    look = sum(n["lookahead"] for n in nodes if n["per_frame"])
    src = sched["hold"]["src"]
    add("decision lag = the look-ahead added along the deepest path = context of the pool input",
        lag[src] == se.margins(bundle)[1] == runs[0]["lag"] and look >= lag[src],
        f"{lag[src]} frames = {se.margins(bundle)[1]}; look-ahead added by all nodes {look}")
    worse = sum(1 for a in cands for b in cands
                if (a["N"], a["M"], a["policy"], a["residency"]) == (b["N"], b["M"], b["policy"], b["residency"])
                and a["build"] == "matched" and b["build"] == "lean" and a["cycles"] > b["cycles"])
    add("cycles: the categories add up; the matched build never takes more cycles than the lean one",
        not worse and all(sum(r[k] for k in fm.CATEGORIES) == r["cycles"] for r in cands), f"{worse} pairs")
    at = {(r["N"], r["M"], r["policy"], r["residency"], r["word"], r["units"], r["pipelined"]): r["cycles"]
          for r in sweep}
    same = miss = 0
    for c in cands:
        b = cfg["builds"][c["build"]]
        key = (c["N"], c["M"], c["policy"], c["residency"], c["N"] if b["word"] == "N" else b["word"],
               c["M"] if b["units"] == "M" else b["units"], int(b["pipelined"]))
        if key in at:
            same, miss = same + 1, miss + (at[key] != c["cycles"])
    ws, us = cfg["sweep"]["word"], cfg["sweep"]["units"]
    rises = 0
    for (n, m, p, r, w, u, pip), cyc in at.items():
        nxt = [(n, m, p, r, ws[ws.index(w) + 1], u, pip)] if w != ws[-1] else []
        nxt += [(n, m, p, r, w, us[us.index(u) + 1], pip)] if u != us[-1] else []
        nxt += [(n, m, p, r, w, u, 1)] if not pip else []
        rises += sum(at[k] > cyc for k in nxt)
    add("build grid: its points at the builds give the builds' cycles; no knob turned up adds a cycle",
        same and not miss and not rises, f"{same} builds on the grid, {miss} differ; {rises} rises in {len(at)} points")
    taps = [bc.time_taps(bundle, n) for n in bundle.nodes if n["name"] in sched["hold"]["order"]]
    skew = sum(min(t) != -max(t) for t in taps)
    add("every kernel is symmetric in time: what lies before the stream reaches as far as the look-ahead",
        not skew, f"{skew} of {len(taps)} frame-level nodes with unequal reach to the past and the future")
    lean = [c for c in cands if not cfg["builds"][c["build"]]["pipelined"]]
    off = sum(c["compute"] != c["beats"] for c in lean)
    add("builds without overlap: the category compute is the PE beats", lean and not off,
        f"{off} of {len(lean)} rows differ")
    return out


# ---------------------------------------------------------------- report

def report(res):
    f, cfg = res["facts"], res["config"]
    cands, base = res["candidates"], res["baseline"]["total"]
    dn, dm = cfg["default"]
    L = []
    w = L.append
    w("# Frame machine: BC-ResNet-1 one frame at a time\n")
    w(f"Generated by `{COMMAND}`. Labels: **arch** = counted from the graph and the mapping programs; **checked** =")
    w("executed and compared bit for bit with stream execution; **measured + model** = the baseline of")
    w("results/exec_plane; **assumed** = depends on the builds of `configs/frame_machine.json`.\n")
    w("## 1. Timing of a frame-by-frame execution (arch)\n")
    w("A node's output frame q is computed when input frame q + lag has arrived; the lag of a node is the look-ahead")
    lag_ms = f["lag"] * cfg["frame_ms"]
    w(f"added along its path. The decision of a window comes {f['lag']} frames ({lag_ms} ms) after the window's last")
    w("frame. That lag is the")
    w("look-ahead of the convolutions with a kernel in time, added along the path:\n")
    w(_table([("node kind", lambda r: r["kind"], 0), ("nodes", lambda r: str(r["nodes"]), 1),
              ("look-ahead frames, each", lambda r: r["each"], 1), ("sum", lambda r: str(r["sum"]), 1)],
             res["lookahead"]))
    w("\n`schedule.csv` has every node with its lag and its ring.\n")
    w("## 2. State (arch, checked)\n")
    w("A tensor keeps a ring of its last frames, as deep as its slowest reader needs. `line`: a convolution with a")
    w("kernel in time reads past frames; `delay`: an input of a residual add waits for the branch with the longer")
    w("look-ahead; `window`: the classifier pool subtracts the frame that leaves the window.\n")
    kinds = ("line", "delay", "window")
    w(_table([("policy", lambda r: r["policy"], 0)] + [(k, (lambda r, k=k: _n(r[k])), 1) for k in kinds]
             + [("state bytes", lambda r: _n(r["bytes"]), 1), ("rings", lambda r: str(r["rings"]), 1),
                ("work bytes", lambda r: _n(r["work"]), 1), ("MAC / frame", lambda r: _n(r["macs"]), 1)],
             res["state_summary"]))
    h, r = res["state_summary"]
    w(f"\n- {h['delay'] / h['bytes']:.0%} of the state of `hold` is delay: tensors that wait for the temporal branch.")
    w(f"- `recompute` computes {f['redo_nodes']} depthwise convolutions a second time when their add runs, from an")
    less, more = 1 - r["bytes"] / h["bytes"], r["macs"] / h["macs"] - 1
    w(f"  input that is delayed anyway: {h['bytes'] - r['bytes']:,} bytes less state ({less:.1%})")
    w(f"  for {r['macs'] - h['macs']:,} more MAC per frame ({more:.1%}). Same decisions, bit for bit.")
    w(f"  The recomputed frame needs a work buffer of at most {f['redo_peak']} bytes. Work bytes adds it to the")
    w("  largest work buffer of `hold` whether or not the two are alive together: an upper bound.")
    w("- `state.csv` has every ring.\n")
    w("## 3. One frame on the candidates (arch)\n")
    w("The steps of a frame: one per visit to a weight row, one per node outside the PE, then the decision. `lane")
    w("words` are the activation-memory words read to fill the lanes, counted beat by beat from the mapping")
    w("programs for a memory of 4-byte words and of N-byte words, channel-fastest (`cf`) and frequency-fastest")
    w("(`fc`) byte order inside a frame.\n")
    rows = [c for c in cands if c["build"] == "lean" and c["residency"] == "rows"]
    w(_table([("N", lambda c: str(c["N"]), 1), ("M", lambda c: str(c["M"]), 1), ("policy", lambda c: c["policy"], 0),
              ("rows", lambda c: _n(c["rows"]), 1), ("steps", lambda c: _n(c["steps"]), 1),
              ("beats", lambda c: _n(c["beats"]), 1), ("lane bytes", lambda c: _n(c["lanes"]), 1),
              ("words cf 4", lambda c: _n(c["words_cf4"]), 1), ("words fc 4", lambda c: _n(c["words_fc4"]), 1),
              ("words cf N", lambda c: _n(c["words_cfN"]), 1), ("words fc N", lambda c: _n(c["words_fcN"]), 1),
              ("bytes written", lambda c: _n(c["written"]), 1)], rows))
    d = next(c for c in rows if (c["N"], c["M"], c["policy"]) == (dn, dm, "hold"))
    w(f"\n- Outside the PE every frame also reads {d['ew_in_bytes']:,} bytes for the pooling, adds and lookups, makes")
    w(f"  {d['ew_requants']:,} re-quantisations there and {d['pe_outputs']:,} on the outputs of the PE, and")
    w(f"  {d['lookups']} table lookups.")
    w(f"- The baseline data path reads {base['rd_bytes']:,.0f} activation bytes per frame in {base['rd_req']:,.0f}")
    w(f"  requests and writes {base['wr_bytes']:,.0f} (measured + model).\n")
    w("## 4. Cycles per frame (assumed builds)\n")
    for name, b in cfg["builds"].items():
        w(f"- `{name}`: {b['note']}")
    for name, b in cfg["residency"].items():
        w(f"- weights `{name}`: {b['note']}")
    w("\n**The builds are assumptions for discussion. The cycle numbers say where a frame's time goes under them,")
    w("not what a design will take.**\n")
    cats = fm.CATEGORIES
    sel = [c for c in cands if c["policy"] == "hold" and c["residency"] == "rows"]
    w(_table([("N", lambda c: str(c["N"]), 1), ("M", lambda c: str(c["M"]), 1), ("build", lambda c: c["build"], 0)]
             + [(k, (lambda c, k=k: _n(c[k])), 1) for k in cats]
             + [("cycles / frame", lambda c: _n(c["cycles"]), 1), ("PE busy", lambda c: f"{c['pe_share']:.0%}", 1),
                ("clock kHz", lambda c: f"{c['clock_khz']:.1f}", 1)], sel))
    w("\n`PE busy` = PE beats / cycles. Under `matched` the stages of a step overlap and the step is charged to its")
    w("longest stage only: there the category columns say which stage bounds the steps, not how long a unit works")
    w("(`write` is 0 because writing never is the longest stage).")
    lean = {(c["N"], c["M"]): c for c in sel if c["build"] == "lean"}
    mt = {(c["N"], c["M"]): c for c in sel if c["build"] == "matched"}
    big = max(lean)
    w(f"\n- Baseline data path, one frame (measured + model): {base['frame_cycles']:,.0f} cycles ("
      + ", ".join(f"{k} {base[k]:,.0f}" for k in BASE_CATEGORIES) + ").")
    a = lean[dn, dm]
    w(f"- `lean` at ({dn}, {dm}): {a['cycles']:,} cycles. The PE computes in {a['compute']:,} of them")
    w(f"  ({a['pe_share']:.0%}); re-quantisation takes {a['requant']:,} and reading {a['read']:,}.")
    aw = base["address"] + base["weights"]
    gap = sum(k["frame_cycles"] for k in res["baseline"]["kinds"] if k["kind"] == "GAP_W")
    full = a["cycles"] + a["param_cycles"] + a["psum_cycles"]
    w(f"- That is {base['frame_cycles'] / a['cycles']:.1f} times fewer than the baseline, but the two are not like for")
    w(f"  like. {aw:,.0f} of the baseline's cycles ({aw / base['frame_cycles']:.0%}) compute addresses and program")
    w("  the macro row, which `lean` with resident rows does not have by assumption;")
    w(f"  {gap:,.0f} sum the whole window again where the frame machine keeps a running sum; and the baseline pays")
    w(f"  for {base['p_req']:,.0f} parameter requests per frame, which the model leaves out (table below). Without")
    w(f"  address and weights the baseline is {base['frame_cycles'] - aw:,.0f} cycles,"
      f" {(base['frame_cycles'] - aw) / a['cycles']:.1f} times `lean`;")
    w(f"  `lean` with the two left-out terms of the table below is {full:,}:"
      f" {base['frame_cycles'] / full:.1f} times fewer than the whole baseline.")
    w(f"- `lean` at {big}: {lean[big]['cycles']:,} cycles. {big[0] * big[1] // (dn * dm)} times the multipliers of")
    w(f"  ({dn}, {dm}) remove {1 - lean[big]['cycles'] / a['cycles']:.0%} of the cycles: with one re-quantisation")
    w("  unit and a 32-bit memory the frame is bounded outside the PE.")
    w(f"- `matched` at ({dn}, {dm}): {mt[dn, dm]['cycles']:,} cycles; at {big}: {mt[big]['cycles']:,}.")
    rc = next(c for c in cands if (c["N"], c["M"], c["policy"], c["build"], c["residency"])
              == (dn, dm, "recompute", "lean", "rows"))
    dr = next(c for c in cands if (c["N"], c["M"], c["policy"], c["build"], c["residency"])
              == (dn, dm, "hold", "lean", "direct"))
    w(f"- `recompute` at ({dn}, {dm}), `lean`: {rc['cycles']:,} cycles ({rc['cycles'] / a['cycles'] - 1:+.0%}).")
    w(f"- weights `direct` at ({dn}, {dm}), `lean`: {dr['cycles']:,} cycles, {dr['weights']:,} of them loading rows.")
    w("- `candidates.csv` has every geometry, policy, build and residency.\n")
    pb = f["aux_bytes"] - f["aux"]["table"]
    w(f"Left out of the cycle rule, sized (`hold`, weights `rows`). A frame uses every parameter outside the tables")
    w(f"at least once: {pb:,} bytes of bias, multipliers, shifts and offsets at the exported widths (the weights")
    w(f"are {f['weights']:,} bytes). `parameters` = these bytes through the build's memory word, one access per")
    w("word and no overlap with anything else. `partial sums` = one store and one load for every partial sum that")
    w("is added to a waiting one (an upper bound).\n")
    w(_table([("N", lambda c: str(c["N"]), 1), ("M", lambda c: str(c["M"]), 1), ("build", lambda c: c["build"], 0),
              ("cycles / frame", lambda c: _n(c["cycles"]), 1), ("word B", lambda c: str(c["word"]), 1),
              ("parameters", lambda c: _n(c["param_cycles"]), 1), ("partial sums", lambda c: _n(c["psum_cycles"]), 1),
              ("with both", lambda c: _n(c["cycles"] + c["param_cycles"] + c["psum_cycles"]), 1),
              ("change", lambda c: f"{(c['param_cycles'] + c['psum_cycles']) / c['cycles']:+.0%}", 1)], sel))
    w(f"\n- In `lean` the parameter fetch is as large as the two categories that dominate the frame; how many of")
    w("  these accesses a design needs (parameters shared between bands or channels, narrower fields, a fetch that")
    w("  overlaps the PE) is open, and it is a question for the mapping as much as for the hardware.\n")
    grid = cfg["sweep"]
    at = {(r["word"], r["units"], r["pipelined"]): r for r in res["sweep"]
          if (r["N"], r["M"], r["policy"], r["residency"]) == (dn, dm, "hold", "rows")}
    w(f"Between the builds, at ({dn}, {dm}), `hold`, weights `rows` (assumed). Cycles per frame over the bytes one")
    w("memory access moves and the number of re-quantisation units, the stages one after the other / overlapped:\n")
    w(_table([("units", lambda u: str(u), 1)]
             + [(f"{x} B", (lambda u, x=x: f"{at[x, u, 0]['cycles']:,} / {at[x, u, 1]['cycles']:,}"), 1)
                for x in grid["word"]], grid["units"]))
    w0, u0 = grid["word"][0], grid["units"][0]
    wide = max(x for x in grid["word"] if x <= dn)
    many = max(u for u in grid["units"] if u <= dm)
    c0 = at[w0, u0, 0]["cycles"]
    w(f"\n- One knob at a time from ({w0} B, {u0} unit, one after the other) = {c0:,} cycles: {many} units "
      f"{at[w0, many, 0]['cycles'] / c0 - 1:+.0%}; words of {wide} B {at[wide, u0, 0]['cycles'] / c0 - 1:+.0%};")
    w(f"  overlapped stages {at[w0, u0, 1]['cycles'] / c0 - 1:+.0%}; all three "
      f"{at[wide, many, 1]['cycles'] / c0 - 1:+.0%}.")
    w("- `builds.csv` has the grid for every geometry, policy and residency.\n")
    w("## 5. Bit-exact comparison (checked)\n")
    w(f"Feature stream: {res['stream']}. Every run feeds it frame by frame and compares the logits of every")
    w("decision and every value of the tensor the window pool sums with `streamexec`.\n")
    w(_table([("N", lambda r: str(r["N"]), 1), ("M", lambda r: str(r["M"]), 1), ("policy", lambda r: r["policy"], 0),
              ("frames", lambda r: _n(r["frames"]), 1), ("decisions", lambda r: _n(r["decisions"]), 1),
              ("differ", lambda r: str(r["decisions_differ"]), 1), ("pool-input values", lambda r: _n(r["values"]), 1),
              ("differ", lambda r: str(r["values_differ"]), 1), ("state bytes", lambda r: _n(r["state_bytes"]), 1),
              ("MAC, steady frame", lambda r: _n(r["frame_macs"]), 1)], res["runs"]))
    w("\n## 6. Checks\n")
    w(_table([("check", lambda c: c["name"], 0), ("", lambda c: "ok" if c["ok"] else "FAILED", 0),
              ("detail", lambda c: c["detail"], 0)], res["checks"]))
    w("\n## 7. Limits\n")
    w("- The frame machine is a model in Python. No RTL, no netlist and no timing closure stands behind a cycle.")
    w("- The builds fix a few widths and unit counts. Address generation, the sequencer's own storage, the")
    w("  parameter fetches (bias, multipliers, shifts, offsets) and the partial sums that wait between visits take")
    w("  no cycle in the cycle rule; section 4 sizes the last two.")
    w("- Writes are counted as ceil(outputs of a step / word). A visit that completes only part of a memory word")
    w("  (fewer columns than the word has channels) needs more write accesses than that.")
    w(f"- State is the rings. The running sum of the window pool (one accumulator per channel of the pooled tensor)")
    w("  and the partial sums that wait between visits are registers on top of it.")
    w("- Lane reads are counted beat by beat as programmed; a gather that keeps words between beats, or another")
    w("  order of the beats, would read fewer.")
    w("- A node does not run before its first output frame, and a read before the start of the stream gives zeros,")
    w("  as the padding of stream execution does. This matters only at start-up: the kernels are symmetric in")
    w(f"  time, so what lies before the stream reaches at most the first {f['lag']} frames of the pooled tensor and")
    w(f"  the decisions up to input frame {2 * f['lag'] + f['window'] - 2}. A run without the gate is not part of")
    w("  this script.")
    w("- The feature stream of the comparison is golden clips joined in time: it checks the arithmetic and the")
    w("  timing, not accuracy (results/stream/).")
    w("- Power is not estimated here. The traffic of section 3 is what a power estimate would start from.")
    return "\n".join(L) + "\n"


# ---------------------------------------------------------------- page

def pseudocode():
    """The units and the pseudocode of the PE datapath (the table the scenario pages use, scenario.PE_BLOCKS) with
    their Chinese text, so that this page names a step's work line by line as results/scenario does."""
    zh = json.loads((ROOT / "scripts/templates/scenario_zh.json").read_text(encoding="utf-8"))
    hw = "pe_datapath"
    return dict(units=sn.PE_UNITS, blocks=sn.PE_BLOCKS, zh=dict(
        units=zh["units"][hw], lines=zh["lines"][hw], blocks=zh["blocks"][hw], cats=zh["cats"]))


def page_data(res, progs, sched, bundle):
    tensors = [r["name"] for r in res["nodes"]]
    idx = {k: i for i, k in enumerate(tensors)}
    pd = {}
    for (n, m), by_policy in progs.items():
        pd[f"{n}x{m}"] = {}
        for policy, (steps, rows) in by_policy.items():
            flat, reads = [], []
            for s in steps:
                v = dict(s, node=idx[s["node"]], op=OPS.index(s["op"]), write=idx.get(s["write"], -1),
                         again=int(s.get("again", False)))
                if s["op"] == "pe":
                    v.update(words4=s["words"]["cf4"], wordsN=s["words"][f"cf{n}"])
                flat.append([int(v.get(k, 0)) for k in STEP_FIELDS])
                reads.append([[idx[k], list(a)] for k, a in s["reads"]])
            pd[f"{n}x{m}"][policy] = dict(rows=rows, steps=flat, reads=reads)
    keys = ("N", "M", "policy", "build", "residency", "rows", "steps", "visits", "beats", "again_beats", "lanes",
            "psum_adds", "pe_outputs", "ew_in_bytes", "ew_requants", "lookups", "written", "macs", "words_cf4",
            "words_fc4", "words_cfN", "words_fcN", "lane_words", "cycles", "clock_khz", "pe_share", "word",
            "param_cycles", "psum_cycles") + fm.CATEGORIES
    return dict(command=COMMAND, facts=res["facts"], config=res["config"], nodes=res["nodes"],
                step_fields=list(STEP_FIELDS), ops=list(OPS), categories=list(fm.CATEGORIES),
                base_categories=list(BASE_CATEGORIES), programs=pd, state=res["state"],
                state_summary=res["state_summary"], lookahead=res["lookahead"],
                redo={a: list(g) for a, g in sched["recompute"]["redo"].items()},
                candidates=[{k: (round(r[k], 6) if isinstance(r[k], float) else r[k]) for k in keys}
                            for r in res["candidates"]],
                baseline=dict(total={k: round(v, 3) for k, v in res["baseline"]["total"].items()},
                              kinds=[{k: (round(v, 3) if isinstance(v, float) else v) for k, v in r.items()}
                                     for r in res["baseline"]["kinds"]]),
                runs=res["runs"], stream=res["stream"], checks=res["checks"], sweep=sweep_grid(res),
                pseudo=pseudocode())


def sweep_grid(res):
    """The build grid for the page: {"NxM": {policy: {residency: [pipelined][units][word] -> cycles by category}}}."""
    grid = res["config"]["sweep"]
    out = {}
    for r in res["sweep"]:
        leaf = out.setdefault(f"{r['N']}x{r['M']}", {}).setdefault(r["policy"], {}).setdefault(
            r["residency"], [[[None] * len(grid["word"]) for _ in grid["units"]] for _ in range(2)])
        leaf[r["pipelined"]][grid["units"].index(r["units"])][grid["word"].index(r["word"])] = [
            r[k] for k in fm.CATEGORIES]
    return dict(word=grid["word"], units=grid["units"], grid=out)


def build_page(template, data):
    slot = "/*DATA*/null"
    if template.count(slot) != 1:
        raise ValueError("the template must hold the data slot exactly once")
    return template.replace(slot, json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/"))


# ---------------------------------------------------------------- main

def lookahead_rows(nodes):
    out = {}
    for n in nodes:
        if n["per_frame"] and n["lookahead"]:
            r = out.setdefault(n["kind"], dict(kind=n["kind"], nodes=0, values=[], sum=0))
            r["nodes"] += 1
            r["values"].append(n["lookahead"])
            r["sum"] += n["lookahead"]
    for r in out.values():
        vals = sorted(set(r.pop("values")))
        r["each"] = ", ".join(map(str, vals))
    return list(out.values())


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--bundle", default=str(ROOT / "bundle/bcresnet_w8a8_v1"))
    ap.add_argument("--exec-plane", default=str(ROOT / "results/exec_plane"))
    ap.add_argument("--out", default=str(ROOT / "results/frame_plane"))
    ap.add_argument("--frames", type=int, default=None, help="frames of the compared stream (default: the config's)")
    args = ap.parse_args(argv)
    bundle_dir, xp_file, out = Path(args.bundle), Path(args.exec_plane) / "exec_plane.json", Path(args.out)
    template = ROOT / "scripts/templates/frame_plane.html"
    for need in (bundle_dir / "manifest.json", xp_file, template):
        if not need.exists():
            print(f"missing input: {need.name} (see the module docstring)", file=sys.stderr)
            return 2
    cfg = json.loads((ROOT / "configs/frame_machine.json").read_text(encoding="utf-8"))
    cfg = {k: v for k, v in cfg.items() if not k.startswith("_")}
    xp = json.loads(xp_file.read_text(encoding="utf-8"))
    bundle = bc.load_bundle(bundle_dir)
    candidates = [tuple(c) for c in cfg["candidates"]]
    nodes, sched = node_table(bundle)
    states = state_rows(bundle, sched)
    extra_macs, redo_peak = redo_macs(bundle, sched["recompute"])
    work = cs.mode_memory(bundle, "stream", 1)["work_bytes"]
    facts = dict(xp["facts"], lag=sched["hold"]["lag"][sched["hold"]["src"]], window=sched["hold"]["window"],
                 redo_nodes=sum(len(g) for g in sched["recompute"]["redo"].values()), redo_macs=extra_macs,
                 redo_peak=redo_peak, frame_level_nodes=len(sched["hold"]["order"]))
    summary = []
    for p in fm.POLICIES:
        sel = [r for r in states if r["policy"] == p]
        summary.append(dict(policy=p, **{k: sum(r["bytes"] for r in sel if r["kind"] == k)
                                         for k in ("line", "delay", "window")},
                            bytes=sum(r["bytes"] for r in sel), rings=len(sel),
                            work=work + (redo_peak if p == "recompute" else 0),
                            macs=facts["hop_macs"] + (extra_macs if p == "recompute" else 0)))
    progs = programs(bundle, candidates, cfg["sweep"]["word"])
    cands = candidate_rows(progs, cfg, facts, extra_macs)
    sweep = sweep_rows(progs, cfg)
    feat, source = feature_stream(bundle_dir, args.frames or cfg["stream_frames"])
    runs = compare(bundle, feat, candidates)
    res = dict(command=COMMAND, config=cfg, facts=facts, nodes=nodes, lookahead=lookahead_rows(nodes), state=states,
               state_summary=summary, candidates=cands, sweep=sweep, runs=runs, stream=source,
               baseline=dict(total=xp["baseline"]["total"], kinds=xp["baseline"]["kinds"]),
               checks=checks(facts, nodes, sched, states, cands, runs, xp, extra_macs, bundle, sweep, cfg))
    step_rows = []
    for (n, m), by_policy in progs.items():
        for policy, (steps, _) in by_policy.items():
            for i, s in enumerate(steps):
                step_rows.append(dict(N=n, M=m, policy=policy, step=i, node=s["node"], op=s["op"],
                                      **{k: int(s.get(k, 0)) for k in STEP_FIELDS[2:12]},
                                      words_cf4=s["words"]["cf4"] if s["op"] == "pe" else 0,
                                      words_cfN=s["words"][f"cf{n}"] if s["op"] == "pe" else 0,
                                      **{k: int(s.get(k, 0)) for k in ("in_bytes", "requants", "lookups", "again")}))
    rnd = lambda rows: [{k: (float(f"{v:.6g}") if isinstance(v, float) else v) for k, v in r.items()} for r in rows]
    files = {
        "frame_plane.md": report(res),
        "frame_plane.json": json.dumps(res, indent=1, default=float) + "\n",
        "schedule.csv": _csv(nodes),
        "state.csv": _csv(states),
        "steps.csv": _csv(step_rows),
        "candidates.csv": _csv(rnd(cands)),
        "builds.csv": _csv(sweep),
        "bit_exact.csv": _csv(runs),
        "frame_plane.html": build_page(template.read_text(encoding="utf-8"), page_data(res, progs, sched, bundle)),
    }
    failed = [c for c in res["checks"] if not c["ok"]]
    for c in res["checks"]:
        print(("ok      " if c["ok"] else "FAILED  ") + c["name"] + "  [" + c["detail"] + "]")
    leak = [name for name, text in files.items() if re.search(r"/home/|/Users/|[A-Za-z]:\\\\", text)]
    if failed or leak:
        print(f"{len(failed)} checks failed, {len(leak)} outputs hold a local path: nothing written", file=sys.stderr)
        return 1
    out.mkdir(parents=True, exist_ok=True)
    for name, text in files.items():
        (out / name).write_text(text, encoding="utf-8")
    print(f"wrote {len(files)} files to {out.relative_to(ROOT) if out.is_relative_to(ROOT) else out.name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
