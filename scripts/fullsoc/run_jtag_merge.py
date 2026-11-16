"""Bounded native XSim regression for the real dual-TAP diagnostic path."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from kws_subprocess import freeze_files, run_logged, tree_hashes

SOURCES = [
    "soc/pulp_npu_v2/rtl/tech_cells_generic/src/rtl/tc_clk.sv",
    "soc/pulp_npu_v2/rtl/tech_cells_generic/src/deprecated/cluster_clk_cells.sv",
    "soc/pulp_npu_v2/rtl/tech_cells_generic/src/deprecated/pulp_clk_cells.sv",
    "soc/pulp_npu_v2/rtl/riscv-dbg/src/dmi_jtag_tap.sv",
    "soc/pulp_npu_v2/rtl/jtag_pulp/src/bscell.sv",
    "soc/pulp_npu_v2/rtl/jtag_pulp/src/jtagreg.sv",
    "soc/pulp_npu_v2/rtl/jtag_pulp/src/tap_top.v",
    "soc/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/jtag_tap_top.sv",
    "soc/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/debug/jtag_diag_transport.v",
    "soc/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/soc_debug_controller.v",
    "soc/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/soc_debug_per_guard.v",
    "tb/v1/soc/merge_r1/tb_jtag_diag.sv",
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--xsim-bin", type=Path,
                        default=Path("E:/vivado2021.1/Vivado/2021.1/bin"))
    parser.add_argument("--timeout", type=int, default=90)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    snapshot = out / "source"
    names = SOURCES + ["scripts/fullsoc/run_jtag_merge.py", "scripts/kws_subprocess.py",
                       "tools/jtag_debug/soc_jtag.py", "tools/jtag_debug/test_soc_jtag.py"]
    hashes = freeze_files(ROOT, snapshot, names)
    report = {
        "passed": False, "source_sha256": hashes, "commands": [],
        "tool_bin": str(args.xsim_bin.resolve()),
        "scope": "real RISC-V/PULP TAPs, diagnostic transport/controller and PER guard; controlled bus/status stimuli",
        "limitations": ["No full SoC/CPU/FE/compute workload or board test",
                        "No physical CDC/RDC, timing or power signoff"],
    }

    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    def run(name, command):
        result = run_logged(command, out, args.timeout, out / (name + ".log"))
        report["commands"].append({"name": name, "argv": [str(x) for x in command],
                                   "returncode": result.returncode, "log": name + ".log"})
        save()
        print(name, result.returncode, flush=True)
        if result.returncode or re.search(r"(?m)^(ERROR:|Fatal:)", result.stdout):
            raise RuntimeError(name + " failed: " + result.stdout[-1600:])
        return result.stdout

    try:
        run("host", [sys.executable, "-B", str(snapshot / "tools/jtag_debug/test_soc_jtag.py")])
        project = out / "jtag.prj"
        project.write_text("".join('sv work "' + (snapshot / p).as_posix() + '"\n' for p in SOURCES),
                           encoding="utf-8")
        run("compile", [args.xsim_bin / "xvlog.bat", "--sv", "-prj", project])
        run("elaborate", [args.xsim_bin / "xelab.bat", "tb_jtag_diag", "-s", "jtag_diag",
                          "--mt", "2", "--debug", "typical", "--timescale", "1ns/1ps"])
        output = run("simulate", [args.xsim_bin / "xsim.bat", "jtag_diag", "-runall",
                                  "--onerror", "quit", "--onfinish", "quit"])
        match = re.search(r"JTAG_DIAG_MERGE_PASS checks=(\d+) commands=(\d+) grants=(\d+) writes=(\d+)", output)
        report["passed"] = bool(match) and not re.search(r"(?m)^(Fatal:|ERROR:)", output)
        if match:
            report["checks"], report["commands_exercised"], report["grants"], report["writes"] = map(int, match.groups())
    except Exception as exc:
        report["error"] = f"{type(exc).__name__}: {exc}"
        print(report["error"], flush=True)
    finally:
        report["source_unchanged"] = all((ROOT / p).is_file() and
            hashlib.sha256((ROOT / p).read_bytes()).hexdigest() == digest for p, digest in hashes.items())
        if not report["source_unchanged"]:
            report["passed"] = False
            report["error"] = "Validation sources changed during the run"
        report["artifact_sha256"] = tree_hashes(out / "source")
        save()
    print("PASS", report["passed"], flush=True)
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
