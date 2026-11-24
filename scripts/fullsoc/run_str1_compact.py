"""Frozen, bounded native XSim/Questa tests for STR1 ABI 1.2 compact L2 results."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from kws_subprocess import freeze_files, run_logged

SOURCES = [
    "generated/soc/kws_soc_pkg.sv",
    "rtl/kws/soc/kws_soc_axi_transfer.sv",
    "rtl/kws/soc/kws_stream_result_writer.sv",
    "rtl/kws/soc/kws_soc_descriptor_decode.sv",
    "rtl/kws/soc/kws_i2s_async_fifo.sv",
    "rtl/kws/soc/kws_pcm_format_adapter.sv",
    "soc/pulp_npu_v2/rtl/udma_i2s/rtl/i2s_rx_lifecycle.sv",
    "tb/v1/soc/str1_compact_tb.sv",
    "tb/v1/soc/kws_soc_writer_tb.sv",
    "tb/v1/soc/kws_soc_io_tb.sv",
    "tb/v1/soc/str1_lifecycle_tb.sv",
]
TESTS = [
    ("compact", "str1_compact_tb", "STR1_COMPACT_PASS"),
    ("writer", "kws_soc_writer_tb", "kws_soc_writer_tb PASS"),
    ("descriptor_io", "kws_soc_io_tb", "kws_soc_io_tb PASS"),
    ("lifecycle", "str1_lifecycle_tb", "str1_lifecycle_tb PASS"),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--xsim-bin", type=Path, default=Path("E:/vivado/Vivado/2019.2/bin"))
    parser.add_argument("--simulator", choices=("xsim", "questa"), default="xsim")
    parser.add_argument("--questa-bin", type=Path, help="Questa binaries; default searches PATH")
    parser.add_argument("--timeout", type=int, default=120)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    frozen = out / "source"
    files = SOURCES + ["scripts/fullsoc/run_str1_compact.py", "scripts/kws_subprocess.py",
                       "tools/gen_kws_soc_abi.py", "spec/soc/kws_stream_soc_v1.json",
                       "sw/include/kws_stream_soc_v1.h"]
    hashes = freeze_files(ROOT, frozen, files)
    report = {"passed": False, "source_sha256": hashes, "commands": [], "tests": [],
              "simulator": args.simulator,
              "tool_bin": str(args.xsim_bin.resolve()) if args.simulator == "xsim" else str(args.questa_bin or "PATH"),
              "elaboration": "O0/full-debug" if args.simulator == "xsim" else "native Questa 64-bit",
              "scope": "real result writer/AXI transfer, descriptor/IO and lifecycle directed tests",
              "limitations": ["No full CPU/model workload, UART, native UCDB or physical signoff"]}

    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    def run(name, command):
        result = run_logged(command, out, args.timeout, out / (name + ".log"))
        report["commands"].append({"name": name, "argv": [str(x) for x in command],
                                   "returncode": result.returncode, "log": name + ".log"})
        save()
        print(name, result.returncode, flush=True)
        if result.returncode or re.search(r"(?mi)^(?:ERROR:|Fatal:|FATAL_ERROR:)|\*\*\s+(?:Error|Fatal)\b", result.stdout):
            raise RuntimeError(name + " failed: " + result.stdout[-2200:])
        return result.stdout

    try:
        run("bindings", [sys.executable, "-B", str(frozen / "tools/gen_kws_soc_abi.py"),
                         "--root", str(frozen), "--check"])
        if args.simulator == "questa":
            os.environ["MTI_VCO_MODE"] = "64"
            def tool(name):
                return args.questa_bin / name if args.questa_bin else name
            for name in ("vlog", "vsim"):
                run("version_" + name, [tool(name), "-version"])
            run("library", [tool("vlib"), "work"])
            run("compile", [tool("vlog"), "-64", "-sv", "-mfcu", *[frozen / p for p in SOURCES]])
        else:
            for name in ("xvlog", "xelab", "xsim"):
                run("version_" + name, [args.xsim_bin / (name + ".bat"), "--version"])
            project = out / "compact.prj"
            project.write_text("".join('sv work "' + (frozen / p).as_posix() + '"\n' for p in SOURCES),
                               encoding="utf-8")
            run("compile", [args.xsim_bin / "xvlog.bat", "--sv", "-prj", project])
        for name, top, marker in TESTS:
            if args.simulator == "questa":
                output = run(name + "_simulate", [tool("vsim"), "-64", "-c", "-t", "1ps", "-onfinish", "exit",
                    "work." + top, "-do", "onerror {quit -code 1}; onbreak {quit -code 2}; run -all; quit -code 0"])
            else:
                run(name + "_elaborate", [args.xsim_bin / "xelab.bat", top, "-s", name,
                                         "--O0", "--debug", "all", "--mt", "off", "--timescale", "1ns/1ps"])
                output = run(name + "_simulate", [args.xsim_bin / "xsim.bat", name, "-runall",
                                                  "--onerror", "quit", "--onfinish", "quit"])
            if marker not in output:
                raise RuntimeError(name + " missing pass marker")
            report["tests"].append({"name": name, "passed": True, "marker": marker})
            save()
        report["passed"] = len(report["tests"]) == len(TESTS)
    except Exception as exc:
        report["error"] = f"{type(exc).__name__}: {exc}"
        print(report["error"], flush=True)
    finally:
        report["source_unchanged"] = all((ROOT / p).is_file() and
            hashlib.sha256((ROOT / p).read_bytes()).hexdigest() == value for p, value in hashes.items())
        if not report["source_unchanged"]:
            report["passed"] = False
            report["error"] = "Validation inputs changed during run"
        report["log_sha256"] = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                                 for p in sorted(out.glob("*.log"))}
        save()
    print("STR1_COMPACT_RUN_PASS", report["passed"], flush=True)
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
