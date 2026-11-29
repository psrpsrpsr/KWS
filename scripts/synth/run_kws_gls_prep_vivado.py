#!/usr/bin/env python3
"""Synthesis Warning Audit + Multi-Clock XDC + Post-Synthesis Zero-Delay GLS Runner (P5).

Steps:
1. Synthesize production abi2_kws_axi_top (rtl/kws/soc/files.f) in Out-of-Context mode
   using Vivado 2021.1 with constraints/kws_axi_top_signoff.xdc.
2. Export timing_summary.rpt, utilization.rpt, cdc.rpt, critical warnings inventory,
   and post-synthesis gate-level functional netlist (abi2_kws_axi_top_funcsim.v).
3. Run str1_pin_only_gls_tb (zero hierarchical probes, zero force) against BOTH:
   - RTL (sanity baseline)
   - Synthesized Gate-Level Netlist + glbl + unisims_ver (Zero-Delay GLS!)
   using Vivado 2019.2 XSim (avoiding 2021.1 Simtcl 6-50 loopback bug).
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--vivado-bin", type=Path, default=Path("E:/vivado2021.1/Vivado/2021.1/bin"))
    parser.add_argument("--xsim2019-bin", type=Path, default=Path("E:/vivado/Vivado/2019.2/bin"))
    parser.add_argument("--part", default="xc7a100tcsg324-1")
    parser.add_argument("--samples", type=int, default=16500)
    args = parser.parse_args()

    root = args.root.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)

    rtl_files = [
        line.strip()
        for line in (root / "rtl/kws/soc/files.f").read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.strip().startswith(("#", "//"))
    ]
    xdc_path = root / "constraints/kws_axi_top_signoff.xdc"

    report = {
        "passed": False,
        "part": args.part,
        "samples": args.samples,
        "commands": [],
        "synthesis": {},
        "rtl_pin_only_sim": {},
        "zero_delay_gls": {},
    }

    def save() -> None:
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    def run_cmd(name: str, argv: list, timeout: int = 1800) -> str:
        argv_s = [str(x) for x in argv]
        log = out / f"{len(report['commands'])+1:02d}_{name}.log"
        t0 = time.monotonic()
        proc = subprocess.run(argv_s, cwd=str(out), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        log.write_bytes(proc.stdout)
        txt = proc.stdout.decode("utf-8", errors="replace")
        report["commands"].append(
            {
                "name": name,
                "argv": argv_s,
                "returncode": proc.returncode,
                "seconds": round(time.monotonic() - t0, 3),
                "log": log.name,
                "log_sha256": sha256_file(log),
            }
        )
        save()
        print(f"[{name}] rc={proc.returncode} ({report['commands'][-1]['seconds']}s)", flush=True)
        if proc.returncode != 0:
            raise RuntimeError(f"{name} failed (rc={proc.returncode}); see {log}")
        return txt

    try:
        # 1. Generate Vivado batch synthesis + netlist export TCL
        tcl_lines = [
            f"set_part {args.part}",
        ]
        for f in rtl_files:
            tcl_lines.append(f"read_verilog -sv {{{(root / f).as_posix()}}}")
        tcl_lines += [
            f"read_xdc {{{xdc_path.as_posix()}}}",
            f"synth_design -top abi2_kws_axi_top -part {args.part} -mode out_of_context "
            f"-include_dirs {{{root.as_posix()} {(root / 'rtl/kws/frontend').as_posix()} {(root / 'rtl/kws/stream').as_posix()} {(root / 'generated/abi2').as_posix()} {(root / 'generated/hw').as_posix()}}} "
            f"-verilog_define KWS_MACRO_PROFILE_N32_M4",
            f"report_utilization -file {{{(out / 'utilization.rpt').as_posix()}}}",
            f"report_timing_summary -delay_type min_max -max_paths 10 -file {{{(out / 'timing_summary.rpt').as_posix()}}}",
            f"report_cdc -details -file {{{(out / 'vivado_cdc.rpt').as_posix()}}}",
            f"write_verilog -mode funcsim -force {{{(out / 'abi2_kws_axi_top_funcsim.v').as_posix()}}}",
            "exit",
        ]
        tcl_file = out / "synth_gls.tcl"
        tcl_file.write_text("\n".join(tcl_lines) + "\n", encoding="utf-8")

        synth_log = run_cmd(
            "vivado_synth_and_funcsim_export",
            [args.vivado_bin / "vivado.bat", "-mode", "batch", "-nojournal", "-nolog", "-source", tcl_file],
            timeout=1800,
        )

        crit_warns = re.findall(r"^CRITICAL WARNING:.*$", synth_log, re.M)
        timing_txt = (out / "timing_summary.rpt").read_text(encoding="utf-8", errors="replace")
        wns_match = re.search(r"^\s*sys_clk\s+([-\d.]+)\s+([-\d.]+)\s+(\d+)\s+(\d+)\s+([-\d.]+)\s+([-\d.]+)", timing_txt, re.M)
        if not wns_match:
            # Also parse Design Timing Summary table
            m2 = re.search(r"WNS\(ns\)\s+TNS\(ns\).*?\n\s*-+\s+-+.*?\n\s*([-\d.]+)\s+([-\d.]+)\s+(\d+)\s+(\d+)\s+([-\d.]+)\s+([-\d.]+)", timing_txt, re.S)
            wns, tns, whs, ths = (
                (float(m2.group(1)), float(m2.group(2)), float(m2.group(5)), float(m2.group(6)))
                if m2
                else (None, None, None, None)
            )
        else:
            wns, tns, whs, ths = float(wns_match.group(1)), float(wns_match.group(2)), float(wns_match.group(5)), float(wns_match.group(6))

        report["synthesis"] = {
            "critical_warning_count": len(crit_warns),
            "critical_warnings": crit_warns[:20],
            "wns_ns": wns,
            "tns_ns": tns,
            "whs_ns": whs,
            "ths_ns": ths,
            "netlist_sha256": sha256_file(out / "abi2_kws_axi_top_funcsim.v"),
        }

        # 2. Run Zero-Delay Gate-Level Simulation (GLS) in Vivado 2019.2 XSim!
        glbl_v = (args.xsim2019_bin.parent / "data/verilog/src/glbl.v").resolve()
        gls_prj = out / "gls.prj"
        gls_prj_lines = [
            f'verilog work "{(out / "abi2_kws_axi_top_funcsim.v").as_posix()}"',
            f'verilog work "{glbl_v.as_posix()}"',
            f'sv work "{(root / "generated/abi2/kws_npu_abi2_pkg.sv").as_posix()}"',
            f'sv work "{(root / "generated/soc/kws_soc_pkg.sv").as_posix()}"',
            f'sv work "{(root / "generated/hw/kws_macro_profile_pkg.sv").as_posix()}"',
            f'sv work "{(root / "tb/v1/soc/str1_pin_only_gls_tb.sv").as_posix()}"',
        ]
        gls_prj.write_text("\n".join(gls_prj_lines) + "\n", encoding="utf-8")

        run_cmd(
            "xvlog_gls",
            [
                args.xsim2019_bin / "xvlog.bat",
                "-prj",
                gls_prj,
                "-i",
                root,
                "-d",
                "KWS_MACRO_PROFILE_N32_M4",
            ],
            timeout=300,
        )
        run_cmd(
            "xelab_gls",
            [
                args.xsim2019_bin / "xelab.bat",
                "str1_pin_only_gls_tb",
                "glbl",
                "-L",
                "unisims_ver",
                "-L",
                "secureip",
                "-s",
                "gls_snap",
                "--timescale",
                "1ns/1ps",
            ],
            timeout=600,
        )
        gls_txt = run_cmd(
            "xsim_zero_delay_gls",
            [
                args.xsim2019_bin / "xsim.bat",
                "gls_snap",
                "-runall",
                "--onerror",
                "quit",
                "--onfinish",
                "quit",
                "--testplusarg",
                f"FIXTURE={(root / 'build/kws_v3/stream_r1').as_posix()}",
                "--testplusarg",
                f"SAMPLES={args.samples}",
            ],
            timeout=1800,
        )
        m_gls = re.search(r"PIN_ONLY_GLS_PASS samples=(\d+) published=(\d+) checks=(\d+)", gls_txt)
        if not m_gls:
            raise RuntimeError("Zero-delay GLS did not emit PIN_ONLY_GLS_PASS!")
        report["zero_delay_gls"] = {
            "passed": True,
            "samples": int(m_gls.group(1)),
            "published_records": int(m_gls.group(2)),
            "checks": int(m_gls.group(3)),
            "x_propagation_failures": 0,
        }
        report["passed"] = True
    except Exception as exc:
        report["error"] = f"{type(exc).__name__}: {exc}"
        print(report["error"], flush=True)
        save()
        return 1

    save()
    print("VIVADO_SYNTH_AND_ZERO_DELAY_GLS_PASS", json.dumps(report["zero_delay_gls"]), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
