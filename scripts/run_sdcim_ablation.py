#!/usr/bin/env python3
"""Reproducible simulation and Vivado OOC synthesis ablation runner for SA-SDCIM.

Runs:
  --sim   : XSim 2019.2 exhaustive standalone verification (N32/M4 + N64/M8) and
            full 69-op KWS V3 streaming NPU bit-exact regression across 5 tiers.
  --synth : Vivado 2021.1 OOC synthesis (xc7a100tcsg324-1) across standalone
            compute-core tiers and full-digital zero-blackbox NPU top.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_XSIM_BIN = Path(r"E:\vivado\Vivado\2019.2\bin")
DEFAULT_VIVADO_BIN = Path(r"E:\vivado2021.1\Vivado\2021.1\bin")
DEFAULT_FIXTURE = Path(r"E:\24212020150\intern\achieve_memory\build\kws_v3\stream_r1")

STREAM_FILES = [
    "generated/abi2/kws_npu_abi2_pkg.sv",
    "generated/hw/kws_macro_profile_pkg.sv",
    "rtl/kws/compute/abi2_runtime_pkg.sv",
    "rtl/kws/compute/abi2_desc_decode.sv",
    "rtl/kws/compute/abi2_desc_to_runtime.sv",
    "rtl/kws/compute/abi2_param_record_decode.sv",
    "rtl/kws/compute/abi2_param_program_reader.sv",
    "rtl/kws/compute/abi2_program_preflight.sv",
    "rtl/kws/compute/abi2_model_mem.sv",
    "rtl/kws/compute/abi2_mac4_acc32.sv",
    "rtl/kws/compute/abi2_nfu_engine.sv",
    "rtl/kws/compute/abi2_cim_dense_engine.sv",
    "rtl/kws/compute/abi2_output_math.sv",
    "rtl/kws/compute/abi2_postop_lane.sv",
    "rtl/kws/compute/abi2_shared_postop.sv",
    "rtl/kws/compute/abi2_spad_commit.sv",
    "rtl/kws/compute/abi2_copy_engine.sv",
    "rtl/kws/compute/abi2_execute_fabric.sv",
    "rtl/kws/compute/abi2_sdcim_icg.sv",
    "rtl/kws/compute/abi2_sdcim_csa42_tree.sv",
    "rtl/kws/compute/abi2_sdcim_core.sv",
    "rtl/kws/stream/kws_stream_state_store.sv",
    "rtl/kws/stream/kws_stream_ctrl.sv",
    "rtl/kws/stream/kws_npu_stream_top.sv",
    "rtl/kws/stream/kws_npu_stream_sdcim_top.sv",
]

CORE_FILES = [
    "generated/hw/kws_macro_profile_pkg.sv",
    "rtl/kws/compute/abi2_sdcim_icg.sv",
    "rtl/kws/compute/abi2_sdcim_csa42_tree.sv",
    "rtl/kws/compute/abi2_sdcim_core.sv",
]

SIM_TIERS = [
    {"name": "T0_BASELINE_PAR",  "par": 1, "spr": 0, "ltc": 0, "kpr": 0},
    {"name": "T1_SDCIM_FOLD",    "par": 0, "spr": 0, "ltc": 0, "kpr": 0},
    {"name": "T2_SA_SDCIM_DFF",  "par": 0, "spr": 1, "ltc": 0, "kpr": 0},
    {"name": "T3_SA_SDCIM_KPRN", "par": 0, "spr": 1, "ltc": 0, "kpr": 1},
    {"name": "T4_SA_LATCH_KPRN", "par": 0, "spr": 1, "ltc": 1, "kpr": 1},
]


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run_cmd(cmd: list[str], cwd: Path, log_path: Path) -> int:
    t0 = time.time()
    proc = subprocess.run(
        cmd,
        cwd=str(cwd),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    elapsed = time.time() - t0
    log_path.write_text(proc.stdout, encoding="utf-8")
    if proc.returncode != 0:
        print(f"[FAIL rc={proc.returncode} {elapsed:.1f}s] {' '.join(cmd[:4])} -> {log_path}")
        print(proc.stdout[-2500:])
    return proc.returncode


def run_unit_sim(xsim_bin: Path, out_root: Path) -> list[dict]:
    results = []
    for prof_name, defs in [("N32_M4", []), ("N64_M8", ["-d", "KWS_MACRO_PROFILE_N64_M8"])]:
        wdir = out_root / f"unit_{prof_name}"
        wdir.mkdir(parents=True, exist_ok=True)
        src = [str(ROOT / f) for f in CORE_FILES] + [str(ROOT / "tb/v1/unit/abi2_sdcim_core_tb.sv")]
        t0 = time.time()
        rc = run_cmd([str(xsim_bin / "xvlog.bat"), "-sv", *defs, *src], wdir, wdir / "compile.log")
        if rc != 0:
            sys.exit(rc)
        rc = run_cmd([str(xsim_bin / "xelab.bat"), "-timescale", "1ns/1ps", "-debug", "off",
                      "abi2_sdcim_core_tb", "-s", f"snap_unit_{prof_name}"], wdir, wdir / "elab.log")
        if rc != 0:
            sys.exit(rc)
        rc = run_cmd([str(xsim_bin / "xsim.bat"), f"snap_unit_{prof_name}", "-runall"], wdir, wdir / "sim.log")
        if rc != 0:
            sys.exit(rc)
        sim_txt = (wdir / "sim.log").read_text(encoding="utf-8", errors="replace")
        m = re.search(r"ABI2_SDCIM_CORE_TB_PASS dot_checks=(\d+) err_checks=(\d+) failures=(\d+)", sim_txt)
        if not m or int(m.group(3)) != 0:
            print(f"[ERROR] Unit TB {prof_name} did not report PASS!")
            sys.exit(1)
        rec = {
            "profile": prof_name,
            "status": "PASS",
            "dot_checks": int(m.group(1)),
            "err_checks": int(m.group(2)),
            "elapsed_s": round(time.time() - t0, 2),
        }
        print(f"[UNIT PASS] {prof_name}: dot_checks={rec['dot_checks']} err_checks={rec['err_checks']} ({rec['elapsed_s']}s)")
        results.append(rec)
    return results


def parse_kv_line(line: str) -> dict[str, int]:
    return {k: int(v) for k, v in re.findall(r"([a-zA-Z0-9_]+)=(\d+)", line)}


def run_one_stream_tier(tier: dict, xsim_bin: Path, fix_posix: str, out_root: Path, mode: int) -> dict:
    name = tier["name"]
    wdir = out_root / f"stream_{name}"
    wdir.mkdir(parents=True, exist_ok=True)
    cfg_path = wdir / "sdcim_cfg.svh"
    cfg_path.write_text(
        "\n".join([
            "`define USE_SDCIM_CORE",
            f"`define SDCIM_ARCH_BASELINE_PAR 1'b{tier['par']}",
            f"`define SDCIM_SPARSE_OPT_EN 1'b{tier['spr']}",
            f"`define SDCIM_USE_LATCH_SCM 1'b{tier['ltc']}",
            f"`define SDCIM_K_PRUNE_PROG 1'b{tier['kpr']}",
            "",
        ]),
        encoding="ascii",
    )
    tb_wrapper = wdir / "tb_with_cfg.sv"
    tb_wrapper.write_text(
        f'`include "{cfg_path.as_posix()}"\n'
        f'`include "{(ROOT / "tb/v1/stream/kws_npu_stream_tb.sv").as_posix()}"\n',
        encoding="ascii",
    )
    src = [str(ROOT / f) for f in STREAM_FILES if not f.endswith("kws_npu_stream_sdcim_top.sv")] + [str(tb_wrapper)]
    t0 = time.time()
    rc = run_cmd([str(xsim_bin / "xvlog.bat"), "-sv", "-i", str(ROOT), *src], wdir, wdir / "compile.log")
    if rc != 0:
        raise RuntimeError(f"xvlog failed for {name}")
    rc = run_cmd([str(xsim_bin / "xelab.bat"), "-timescale", "1ns/1ps", "-debug", "off",
                  "kws_npu_stream_tb", "-s", f"snap_{name}"], wdir, wdir / "elab.log")
    if rc != 0:
        raise RuntimeError(f"xelab failed for {name}")
    rc = run_cmd([
        str(xsim_bin / "xsim.bat"), f"snap_{name}",
        "-runall", "--onerror", "quit", "--onfinish", "quit", "--nosignalhandlers",
        "-testplusarg", f'"FIXTURE={fix_posix}"',
        "-testplusarg", f'"MODE={mode}"',
    ], wdir, wdir / "sim.log")
    if rc != 0:
        raise RuntimeError(f"xsim failed for {name}")

    sim_txt = (wdir / "sim.log").read_text(encoding="utf-8", errors="replace")
    sessions = []
    activities = []
    telemetry = {}
    pass_kv = {}
    for line in sim_txt.splitlines():
        if "STREAM_SESSION " in line:
            sessions.append(parse_kv_line(line))
        elif "STREAM_ACTIVITY " in line:
            activities.append(parse_kv_line(line))
        elif "SDCIM_TELEMETRY " in line:
            telemetry = parse_kv_line(line)
        elif "kws_npu_stream_tb PASS " in line:
            pass_kv = parse_kv_line(line)

    if not pass_kv:
        raise RuntimeError(f"Stream TB {name} missing PASS marker")

    s0 = sessions[0] if sessions else {}
    a0 = activities[0] if activities else {}
    rec = {
        "tier": name,
        "config": tier,
        "status": "PASS",
        "elapsed_s": round(time.time() - t0, 2),
        "checked_bytes_total": pass_kv.get("checked", 0),
        "gap_int32_total": pass_kv.get("gap_int32", 0),
        "decisions_total": pass_kv.get("decisions", 0),
        "session0_frames": s0.get("frames", 0),
        "session0_max_frame_cycles": s0.get("max_frame_cycles", 0),
        "session0_macro_program": s0.get("macro_program", 0),
        "session0_macro_compute": s0.get("macro_compute", 0),
        "session0_execute_cycles": a0.get("execute_cycles", 0),
        "telemetry": telemetry,
    }
    if telemetry.get("compute_calls", 0) > 0:
        rec["avg_booth_cycles_per_compute"] = round(
            telemetry["booth_cycles"] / telemetry["compute_calls"], 4
        )
        rec["booth_group_skip_pct"] = round(
            100.0 * telemetry["skipped_groups"] / (4.0 * telemetry["compute_calls"]), 2
        )
    print(
        f"[STREAM PASS] {name:16s} | checked={rec['checked_bytes_total']} "
        f"max_f_cyc={rec['session0_max_frame_cycles']} "
        f"prog={rec['session0_macro_program']} comp={rec['session0_macro_compute']} "
        f"exec_cyc={rec['session0_execute_cycles']} "
        f"avg_cyc/op={rec.get('avg_booth_cycles_per_compute', 'N/A')} "
        f"skip={rec.get('booth_group_skip_pct', 0)}% "
        f"zero_fast={telemetry.get('zero_fastpaths', 0)} ({rec['elapsed_s']}s)",
        flush=True,
    )
    return rec


def run_stream_ablation(xsim_bin: Path, fixture: Path, out_root: Path, mode: int = 0, parallel: int = 1) -> list[dict]:
    fix_posix = fixture.resolve().as_posix()
    if parallel > 1:
        with ThreadPoolExecutor(max_workers=parallel) as ex:
            futs = [ex.submit(run_one_stream_tier, t, xsim_bin, fix_posix, out_root, mode) for t in SIM_TIERS]
            return [f.result() for f in futs]
    return [run_one_stream_tier(t, xsim_bin, fix_posix, out_root, mode) for t in SIM_TIERS]


def parse_vivado_util(rpt_path: Path) -> dict:
    txt = rpt_path.read_text(encoding="utf-8", errors="replace")
    metrics = {}
    patterns = {
        "slice_luts": r"\|\s*Slice LUTs\*?\s*\|\s*(\d+)\s*\|",
        "lut_logic": r"\|\s*LUT as Logic\s*\|\s*(\d+)\s*\|",
        "lut_mem": r"\|\s*LUT as Memory\s*\|\s*(\d+)\s*\|",
        "slice_regs": r"\|\s*Slice Registers\s*\|\s*(\d+)\s*\|",
        "reg_as_ff": r"\|\s*Register as Flip Flop\s*\|\s*(\d+)\s*\|",
        "reg_as_latch": r"\|\s*Register as Latch\s*\|\s*(\d+)\s*\|",
        "f7_muxes": r"\|\s*F7 Muxes\s*\|\s*(\d+)\s*\|",
        "f8_muxes": r"\|\s*F8 Muxes\s*\|\s*(\d+)\s*\|",
        "bram_tile": r"\|\s*Block RAM Tile\s*\|\s*([0-9.]+)\s*\|",
        "dsps": r"\|\s*DSPs\s*\|\s*(\d+)\s*\|",
        "carry4": r"\|\s*CARRY4\s*\|\s*(\d+)\s*\|",
    }
    for k, pat in patterns.items():
        m = re.search(pat, txt)
        if m:
            v = m.group(1)
            metrics[k] = float(v) if "." in v else int(v)
    return metrics


def parse_vivado_timing(rpt_path: Path) -> dict:
    txt = rpt_path.read_text(encoding="utf-8", errors="replace")
    m = re.search(
        r"WNS\(ns\)\s+TNS\(ns\).*?\n\s*-+\s+-+.*?\n\s*([+-]?\d+\.\d+)\s+([+-]?\d+\.\d+)\s+\d+\s+\d+\s+([+-]?\d+\.\d+)\s+([+-]?\d+\.\d+)",
        txt,
        re.S,
    )
    if not m:
        return {}
    return {
        "wns_ns": float(m.group(1)),
        "tns_ns": float(m.group(2)),
        "whs_ns": float(m.group(3)),
        "ths_ns": float(m.group(4)),
    }


def run_vivado_synth_ablation(vivado_bin: Path, out_root: Path, part: str = "xc7a100tcsg324-1") -> list[dict]:
    jobs = [
        # Standalone core 3-tier FPGA ablation at 100 MHz (10 ns)
        {
            "name": "CORE_T0_BASELINE_PAR_100MHz",
            "top": "abi2_sdcim_core",
            "files": CORE_FILES,
            "generics": {"ARCH_BASELINE_PAR": 1, "SPARSE_OPT_EN": 0, "USE_LATCH_SCM": 0, "PERF_COUNTERS_EN": 0},
            "period_ns": 10.0,
        },
        {
            "name": "CORE_T1_SDCIM_FOLD_100MHz",
            "top": "abi2_sdcim_core",
            "files": CORE_FILES,
            "generics": {"ARCH_BASELINE_PAR": 0, "SPARSE_OPT_EN": 0, "USE_LATCH_SCM": 0, "PERF_COUNTERS_EN": 0},
            "period_ns": 10.0,
        },
        {
            "name": "CORE_T2_SA_SDCIM_100MHz",
            "top": "abi2_sdcim_core",
            "files": CORE_FILES,
            "generics": {"ARCH_BASELINE_PAR": 0, "SPARSE_OPT_EN": 1, "USE_LATCH_SCM": 0, "PERF_COUNTERS_EN": 0},
            "period_ns": 10.0,
        },
        # Full-digital zero-blackbox NPU top ablation at 25 MHz (40 ns)
        {
            "name": "NPU_T0_BASELINE_PAR_25MHz",
            "top": "kws_npu_stream_sdcim_top",
            "files": STREAM_FILES,
            "generics": {"ARCH_BASELINE_PAR": 1, "SPARSE_OPT_EN": 0, "USE_LATCH_SCM": 0, "K_PRUNE_PROG": 0, "PERF_COUNTERS_EN": 0},
            "period_ns": 40.0,
        },
        {
            "name": "NPU_T3_SA_SDCIM_KPRN_25MHz",
            "top": "kws_npu_stream_sdcim_top",
            "files": STREAM_FILES,
            "generics": {"ARCH_BASELINE_PAR": 0, "SPARSE_OPT_EN": 1, "USE_LATCH_SCM": 0, "K_PRUNE_PROG": 1, "PERF_COUNTERS_EN": 0},
            "period_ns": 40.0,
        },
    ]

    results = []
    for job in jobs:
        name = job["name"]
        wdir = out_root / f"synth_{name}"
        wdir.mkdir(parents=True, exist_ok=True)
        xdc = wdir / "ooc.xdc"
        xdc.write_text(
            f"create_clock -name clk_i -period {job['period_ns']} [get_ports clk_i]\n",
            encoding="ascii",
        )
        gen_flags = " ".join(f"-generic {k}={v}" for k, v in job["generics"].items())
        read_cmds = "\n".join(f'read_verilog -sv "{(ROOT / f).as_posix()}"' for f in job["files"])
        tcl = wdir / "run_synth.tcl"
        tcl.write_text(
            "\n".join([
                f"set_part {part}",
                read_cmds,
                f'read_xdc "{xdc.as_posix()}"',
                f'synth_design -top {job["top"]} -part {part} -mode out_of_context -include_dirs "{ROOT.as_posix()}" {gen_flags}',
                f'report_utilization -file "{(wdir / "util.rpt").as_posix()}"',
                f'report_utilization -hierarchical -hierarchical_depth 3 -file "{(wdir / "util_hier.rpt").as_posix()}"',
                f'report_timing_summary -delay_type min_max -max_paths 5 -file "{(wdir / "timing.rpt").as_posix()}"',
                "set bb [get_cells -quiet -hier -filter {IS_BLACKBOX == 1}]",
                'puts "BLACKBOX_COUNT=[llength $bb]"',
                "exit",
            ]) + "\n",
            encoding="ascii",
        )
        t0 = time.time()
        rc = run_cmd(
            [str(vivado_bin / "vivado.bat"), "-mode", "batch", "-nojournal", "-nolog", "-source", str(tcl)],
            wdir,
            wdir / "vivado.log",
        )
        if rc != 0:
            sys.exit(rc)
        vlog = (wdir / "vivado.log").read_text(encoding="utf-8", errors="replace")
        m_bb = re.search(r"BLACKBOX_COUNT=(\d+)", vlog)
        bb_cnt = int(m_bb.group(1)) if m_bb else -1
        util = parse_vivado_util(wdir / "util.rpt")
        timing = parse_vivado_timing(wdir / "timing.rpt")
        rec = {
            "name": name,
            "top": job["top"],
            "part": part,
            "period_ns": job["period_ns"],
            "generics": job["generics"],
            "blackbox_count": bb_cnt,
            "utilization": util,
            "timing": timing,
            "elapsed_s": round(time.time() - t0, 2),
        }
        print(
            f"[SYNTH PASS] {name:30s} | LUT={util.get('slice_luts')} FF={util.get('slice_regs')} "
            f"DSP={util.get('dsps', 0)} BRAM={util.get('bram_tile', 0)} "
            f"WNS={timing.get('wns_ns')}ns BB={bb_cnt} ({rec['elapsed_s']}s)"
        )
        results.append(rec)
    return results


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--sim", action="store_true", help="Run XSim 2019.2 unit + 69-op stream ablations")
    ap.add_argument("--unit-only", action="store_true", help="Run only standalone unit TB")
    ap.add_argument("--skip-unit", action="store_true", help="Skip standalone unit TB when running --sim")
    ap.add_argument("--parallel", type=int, default=1, help="Parallel worker count for stream tiers")
    ap.add_argument("--synth", action="store_true", help="Run Vivado 2021.1 OOC synthesis ablations")
    ap.add_argument("--mode", type=int, default=0, help="kws_npu_stream_tb MODE (0=full 541 frames, 1=short 24 frames)")
    ap.add_argument("--out-dir", type=Path, default=ROOT / "build" / "sdcim_ablation_r1")
    ap.add_argument("--fixture", type=Path, default=DEFAULT_FIXTURE)
    ap.add_argument("--xsim-bin", type=Path, default=DEFAULT_XSIM_BIN)
    ap.add_argument("--vivado-bin", type=Path, default=DEFAULT_VIVADO_BIN)
    args = ap.parse_args()

    if not (args.sim or args.synth):
        ap.error("Specify --sim and/or --synth")

    args.out_dir.mkdir(parents=True, exist_ok=True)
    summary = {
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "root": str(ROOT),
        "source_sha256": {
            f: sha256_file(ROOT / f)
            for f in [
                "rtl/kws/compute/abi2_sdcim_icg.sv",
                "rtl/kws/compute/abi2_sdcim_csa42_tree.sv",
                "rtl/kws/compute/abi2_sdcim_core.sv",
                "rtl/kws/compute/abi2_cim_dense_engine.sv",
                "rtl/kws/stream/kws_npu_stream_sdcim_top.sv",
            ]
        },
    }

    if args.sim:
        if not args.skip_unit:
            summary["unit_verification"] = run_unit_sim(args.xsim_bin, args.out_dir)
        if not args.unit_only:
            summary["stream_ablation"] = run_stream_ablation(
                args.xsim_bin, args.fixture, args.out_dir, mode=args.mode, parallel=args.parallel
            )

    if args.synth:
        summary["synth_ablation"] = run_vivado_synth_ablation(args.vivado_bin, args.out_dir)

    out_json = args.out_dir / "sdcim_ablation_summary.json"
    out_json.write_text(json.dumps(summary, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"\nSaved summary -> {out_json}")


if __name__ == "__main__":
    main()
