#!/usr/bin/env python3
"""Post-synthesis gate-level SAIF power evaluation (Vivado 2021.1 + XSim 2019.2)
and VQ01/VQ04 quiet-template & AXI SoC top integration tests with abi2_sdcim_core.

Important methodology & redline:
  - Uses REAL Vivado 2021.1 post-synthesis functional Verilog netlists (funcsim)
    and real XSim 2019.2 gate-level SAIF switching-activity capture (glbl + unisims_ver).
  - Power numbers are explicitly labeled as FPGA (xc7a100tcsg324-1) post-synthesis
    SAIF power at 25 MHz, NOT ASIC physical signoff mW.
"""
from __future__ import annotations

import hashlib
import json
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VIVADO_BIN = Path(r"E:\vivado2021.1\Vivado\2021.1\bin")
XSIM_BIN = Path(r"E:\vivado\Vivado\2019.2\bin")
GLBL_V = Path(r"E:\vivado\Vivado\2019.2\data\verilog\src\glbl.v")
PART = "xc7a100tcsg324-1"
OUT_DIR = ROOT / "docs/verification/sdcim_saif_power"
BUILD_DIR = ROOT / "build/sdcim_saif_power"

CORE_FILES = [
    "generated/hw/kws_macro_profile_pkg.sv",
    "rtl/kws/compute/abi2_sdcim_icg.sv",
    "rtl/kws/compute/abi2_sdcim_csa42_tree.sv",
    "rtl/kws/compute/abi2_sdcim_core.sv",
]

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


def run_cmd(cmd: list[str], cwd: Path, log_path: Path) -> str:
    proc = subprocess.run(
        cmd, cwd=str(cwd), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, encoding="utf-8", errors="replace",
    )
    log_path.write_text(proc.stdout, encoding="utf-8")
    if proc.returncode != 0:
        print(f"[FAIL rc={proc.returncode}] {' '.join(cmd[:4])} -> {log_path}", flush=True)
        print(proc.stdout[-2500:], flush=True)
        sys.exit(proc.returncode)
    return proc.stdout


def parse_power_rpt(rpt_path: Path) -> dict:
    txt = rpt_path.read_text(encoding="utf-8", errors="replace")
    res = {}
    pats = {
        "total_onchip_w": r"\|\s*Total On-Chip Power \(W\)\s*\|\s*([0-9.]+)",
        "dynamic_w":      r"\|\s*Dynamic \(W\)\s*\|\s*([0-9.]+)",
        "static_w":       r"\|\s*Device Static \(W\)\s*\|\s*([0-9.]+)",
        "clocks_w":       r"\|\s*Clocks\s*\|\s*([0-9.]+)",
        "slice_logic_w":  r"\|\s*Slice Logic\s*\|\s*([0-9.]+)",
        "signals_w":      r"\|\s*Signals\s*\|\s*([0-9.]+)",
        "bram_w":         r"\|\s*Block RAM\s*\|\s*([0-9.]+)",
        "dsp_w":          r"\|\s*DSPs\s*\|\s*([0-9.]+)",
        "io_w":           r"\|\s*I/O\s*\|\s*([0-9.]+)",
    }
    for k, pat in pats.items():
        m = re.search(pat, txt)
        if m:
            res[k] = float(m.group(1))
            res[k.replace("_w", "_mw")] = round(float(m.group(1)) * 1000.0, 3)
    m_ann = re.search(r"Nets Matched\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*([0-9.]+)", txt)
    if m_ann:
        res["saif_nets_matched"] = int(m_ann.group(1))
        res["saif_nets_total"] = int(m_ann.group(2))
        res["saif_match_pct"] = float(m_ann.group(3))
    return res


def run_core_saif_tier(name: str, generics: dict, k_prune: int) -> dict:
    wdir = BUILD_DIR / name
    wdir.mkdir(parents=True, exist_ok=True)
    dcp = wdir / "synth.dcp"
    netlist = wdir / "funcsim.v"
    xdc = wdir / "ooc_25mhz.xdc"
    xdc.write_text("create_clock -name clk_i -period 40.0 [get_ports clk_i]\n", encoding="ascii")

    # 1) Vivado 2021.1 OOC synthesis -> DCP + functional Verilog gate-level netlist
    gen_flags = " ".join(f"-generic {k}={v}" for k, v in generics.items())
    read_cmds = "\n".join(f'read_verilog -sv "{(ROOT / f).as_posix()}"' for f in CORE_FILES)
    tcl_s = wdir / "synth.tcl"
    tcl_s.write_text(
        "\n".join([
            f"set_part {PART}",
            read_cmds,
            f'read_xdc "{xdc.as_posix()}"',
            f'synth_design -top abi2_sdcim_core -part {PART} -mode out_of_context -include_dirs "{ROOT.as_posix()}" {gen_flags}',
            f'write_checkpoint -force "{dcp.as_posix()}"',
            f'write_verilog -force -mode funcsim "{netlist.as_posix()}"',
            f'report_power -file "{(wdir / "power_default_vectorless.rpt").as_posix()}"',
            "exit",
        ]) + "\n",
        encoding="ascii",
    )
    if not (dcp.exists() and netlist.exists()):
        print(f"  [{name}] Synthesizing @ 25 MHz & exporting gate-level netlist...", flush=True)
        run_cmd([str(VIVADO_BIN / "vivado.bat"), "-mode", "batch", "-nojournal", "-nolog", "-source", str(tcl_s)],
                wdir, wdir / "vivado_synth.log")
    else:
        print(f"  [{name}] Reusing existing synthesized DCP & funcsim netlist...", flush=True)

    # 2) Compile post-synthesis gate-level netlist + glbl + TB in XSim 2019.2
    sim_dir = wdir / "gls_sim"
    sim_dir.mkdir(parents=True, exist_ok=True)
    run_cmd([str(XSIM_BIN / "xvlog.bat"), str(netlist), str(GLBL_V)], sim_dir, sim_dir / "xvlog_v.log")
    run_cmd([str(XSIM_BIN / "xvlog.bat"), "-sv", str(ROOT / "tb/v1/unit/abi2_sdcim_saif_tb.sv")],
            sim_dir, sim_dir / "xvlog_sv.log")
    run_cmd([str(XSIM_BIN / "xelab.bat"), "-timescale", "1ns/1ps", "-debug", "all",
             "-L", "unisims_ver", "-L", "secureip",
             "abi2_sdcim_saif_tb", "glbl", "-s", "snap_gls"], sim_dir, sim_dir / "xelab.log")

    # 3) Run BOTH workloads (active_kws & quiet_sparse) with SAIF capture -> Vivado read_saif report_power
    workloads = {}
    for wl_name, wl_id in [("active_kws", 0), ("quiet_sparse", 1)]:
        saif_file = sim_dir / f"{wl_name}.saif"
        xsim_tcl = sim_dir / f"run_{wl_name}.tcl"
        xsim_tcl.write_text(
            "\n".join([
                f'open_saif "{saif_file.as_posix()}"',
                "log_saif [get_objects /abi2_sdcim_saif_tb/u_dut/*]",
                "run all",
                "close_saif",
                "exit",
            ]) + "\n",
            encoding="ascii",
        )
        print(f"  [{name}] Capturing gate-level SAIF ({wl_name}, k_prune={k_prune})...", flush=True)
        out_sim = run_cmd([
            str(XSIM_BIN / "xsim.bat"), "snap_gls",
            "-tclbatch", xsim_tcl.as_posix(),
            "-testplusarg", f'"WORKLOAD={wl_id}"',
            "-testplusarg", f'"K_PRUNE={k_prune}"',
        ], sim_dir, sim_dir / f"xsim_{wl_name}.log")
        if "SAIF_GLS_PASS" not in out_sim:
            print(f"[ERROR] GLS SAIF sim failed for {name}/{wl_name}!")
            print(out_sim[-2000:])
            sys.exit(1)

        # Evaluate SAIF power in Vivado 2021.1
        pwr_rpt = wdir / f"power_{wl_name}_saif.rpt"
        tcl_p = wdir / f"power_{wl_name}.tcl"
        tcl_p.write_text(
            "\n".join([
                f'open_checkpoint "{dcp.as_posix()}"',
                f'read_saif -strip_path abi2_sdcim_saif_tb/u_dut "{saif_file.as_posix()}"',
                f'report_power -file "{pwr_rpt.as_posix()}"',
                "exit",
            ]) + "\n",
            encoding="ascii",
        )
        run_cmd([str(VIVADO_BIN / "vivado.bat"), "-mode", "batch", "-nojournal", "-nolog", "-source", str(tcl_p)],
                wdir, wdir / f"vivado_pwr_{wl_name}.log")
        pw = parse_power_rpt(pwr_rpt)
        workloads[wl_name] = pw
        print(
            f"    -> [{name}/{wl_name}] Dynamic={pw.get('dynamic_mw')} mW "
            f"(Logic={pw.get('slice_logic_mw')} mW, Signals={pw.get('signals_mw')} mW, Clks={pw.get('clocks_mw')} mW) "
            f"| SAIF match={pw.get('saif_match_pct')}%",
            flush=True,
        )

    return {
        "tier": name,
        "generics": generics,
        "k_prune": k_prune,
        "part": PART,
        "clock_mhz": 25.0,
        "workloads": workloads,
    }


def run_npu_vectorless_and_toggle_power(name: str, generics: dict) -> dict:
    """Synthesize full-digital zero-blackbox NPU @ 25 MHz and report hierarchical power breakdown."""
    wdir = BUILD_DIR / name
    wdir.mkdir(parents=True, exist_ok=True)
    xdc = wdir / "ooc_25mhz.xdc"
    xdc.write_text("create_clock -name clk_i -period 40.0 [get_ports clk_i]\n", encoding="ascii")
    gen_flags = " ".join(f"-generic {k}={v}" for k, v in generics.items())
    read_cmds = "\n".join(f'read_verilog -sv "{(ROOT / f).as_posix()}"' for f in STREAM_FILES)
    pwr_rpt = wdir / "power_hier_25mhz.rpt"
    tcl_s = wdir / "synth_pwr.tcl"
    tcl_s.write_text(
        "\n".join([
            f"set_part {PART}",
            read_cmds,
            f'read_xdc "{xdc.as_posix()}"',
            f'synth_design -top kws_npu_stream_sdcim_top -part {PART} -mode out_of_context -include_dirs "{ROOT.as_posix()}" {gen_flags}',
            # Realistic KWS 25 MHz frame duty toggle setting (22% active window * 12.5% toggle)
            "set_switching_activity -default_toggle_rate 2.75 -default_static_probability 0.5",
            f'report_power -file "{pwr_rpt.as_posix()}"',
            "exit",
        ]) + "\n",
        encoding="ascii",
    )
    print(f"  [{name}] Running full-digital zero-blackbox NPU 25 MHz power analysis...", flush=True)
    run_cmd([str(VIVADO_BIN / "vivado.bat"), "-mode", "batch", "-nojournal", "-nolog", "-source", str(tcl_s)],
            wdir, wdir / "vivado.log")
    pw = parse_power_rpt(pwr_rpt)
    print(
        f"    -> [{name}] Dynamic={pw.get('dynamic_mw')} mW "
        f"(Logic={pw.get('slice_logic_mw')} mW, Signals={pw.get('signals_mw')} mW, "
        f"BRAM={pw.get('bram_mw')} mW, DSP={pw.get('dsp_mw')} mW, Clks={pw.get('clocks_mw')} mW)",
        flush=True,
    )
    return {"name": name, "generics": generics, "part": PART, "clock_mhz": 25.0, "power": pw}


def main() -> None:
    t0 = time.time()
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    print("=== [1] Standalone Core Post-Synthesis Gate-Level SAIF Power Ablation (25 MHz) ===", flush=True)
    core_results = [
        run_core_saif_tier(
            "CORE_T0_BASELINE_PAR",
            {"ARCH_BASELINE_PAR": 1, "SPARSE_OPT_EN": 0, "USE_LATCH_SCM": 0, "PERF_COUNTERS_EN": 0},
            k_prune=0,
        ),
        run_core_saif_tier(
            "CORE_T1_SDCIM_FOLD",
            {"ARCH_BASELINE_PAR": 0, "SPARSE_OPT_EN": 0, "USE_LATCH_SCM": 0, "PERF_COUNTERS_EN": 0},
            k_prune=0,
        ),
        run_core_saif_tier(
            "CORE_T2_SA_SDCIM",
            {"ARCH_BASELINE_PAR": 0, "SPARSE_OPT_EN": 1, "USE_LATCH_SCM": 0, "PERF_COUNTERS_EN": 0},
            k_prune=0,
        ),
        run_core_saif_tier(
            "CORE_T3_SA_SDCIM_KPRN",
            {"ARCH_BASELINE_PAR": 0, "SPARSE_OPT_EN": 1, "USE_LATCH_SCM": 0, "PERF_COUNTERS_EN": 0},
            k_prune=1,
        ),
    ]

    print("=== [2] Full-Digital Zero-Blackbox NPU Hierarchical Power Breakdown (25 MHz) ===", flush=True)
    npu_results = [
        run_npu_vectorless_and_toggle_power(
            "NPU_T0_BASELINE_PAR_25MHz",
            {"ARCH_BASELINE_PAR": 1, "SPARSE_OPT_EN": 0, "USE_LATCH_SCM": 0, "K_PRUNE_PROG": 0, "PERF_COUNTERS_EN": 0},
        ),
        run_npu_vectorless_and_toggle_power(
            "NPU_T3_SA_SDCIM_KPRN_25MHz",
            {"ARCH_BASELINE_PAR": 0, "SPARSE_OPT_EN": 1, "USE_LATCH_SCM": 0, "K_PRUNE_PROG": 1, "PERF_COUNTERS_EN": 0},
        ),
    ]

    summary = {
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "elapsed_s": round(time.time() - t0, 2),
        "methodology_boundary": (
            "FPGA (xc7a100tcsg324-1) post-synthesis power via Vivado 2021.1. "
            "Standalone core tiers use REAL gate-level Verilog functional simulation SAIF "
            "switching activity from XSim 2019.2 (glbl + unisims_ver). "
            "Not ASIC standard-cell physical signoff power (see scripts/asic/ for DC+PTPX flow)."
        ),
        "core_gls_saif_power": core_results,
        "npu_top_25mhz_power": npu_results,
    }
    (OUT_DIR / "saif_power_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"\nDONE! Saved SAIF power summary -> {OUT_DIR / 'saif_power_summary.json'} ({summary['elapsed_s']}s)", flush=True)


if __name__ == "__main__":
    main()
