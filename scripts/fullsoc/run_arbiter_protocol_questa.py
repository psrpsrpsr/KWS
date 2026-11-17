"""Compare the arbiter with a name-only old-source reference (Python >=3.6).

This protocol test deliberately drives grant independently of request so that
the old implementation can settle. The separate real serial LINT regression
demonstrates the old request-qualified-grant delta loop; it is not a TAP test.
All compilation and simulation run from an isolated, hashed source copy.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True
os.environ["MTI_VCO_MODE"] = "64"
ROOT = Path(__file__).resolve().parents[2]
ARBITER = "soc/pulp_npu_v2/rtl/pulp_soc/rtl/components/tcdm_arbiter_2x1.sv"
INTERFACES = "soc/pulp_npu_v2/rtl/pulp_soc/rtl/components/pulp_interfaces.sv"
HEADER = "soc/pulp_npu_v2/rtl/pulpissimo/hw/includes/pulp_soc_defines.sv"
TESTBENCH = "tb/v1/soc/merge_r1/tb_tcdm_arbiter_equiv.sv"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True)
    parser.add_argument("--baseline-arbiter", required=True)
    parser.add_argument("--source-root", help="Project input root; defaults to this script's checkout")
    parser.add_argument("--testbench", help="Optional external protocol TB input; copied into the source snapshot")
    parser.add_argument("--timeout", type=int, default=120)
    args = parser.parse_args()
    out, baseline = Path(args.out).resolve(), Path(args.baseline_arbiter).resolve()
    project = Path(args.source_root).resolve() if args.source_root else ROOT
    out.mkdir(parents=True, exist_ok=False)
    source = out / "source"
    source.mkdir()
    report = {"passed": False, "commands": [], "baseline": str(baseline),
              "scope": "Old/new arbiter protocol equivalence with independent grant; both CANCEL parameters"}
    originals, frozen = {}, {}

    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n")

    def run(command, name):
        log, start = out / (name + ".log"), time.time()
        with log.open("w") as stream:
            process = subprocess.Popen(command, cwd=str(out), stdout=stream,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            try:
                code = process.wait(timeout=args.timeout)
            except subprocess.TimeoutExpired:
                for sig in (signal.SIGTERM, signal.SIGKILL):
                    try:
                        os.killpg(process.pid, sig)
                    except ProcessLookupError:
                        pass
                    try:
                        process.wait(timeout=10)
                        break
                    except subprocess.TimeoutExpired:
                        continue
                code = 124
        report["commands"].append({"command": command, "returncode": code,
                                   "seconds": time.time() - start, "log": log.name,
                                   "log_sha256": sha(log)})
        save()
        text = log.read_text(errors="replace")
        print(name, code, flush=True)
        if code:
            raise RuntimeError(name + " rc=" + str(code) + " " + text[-1500:])
        return text

    try:
        for relative in (ARBITER, INTERFACES, HEADER, TESTBENCH):
            original, target = project / relative, source / relative
            if relative == TESTBENCH and args.testbench:
                original = Path(args.testbench).resolve()
            originals[str(original)] = sha(original)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(str(original), str(target))
        originals[str(baseline)] = sha(baseline)
        original_bytes = baseline.read_bytes()
        old_name = b"module tcdm_arbiter_2x1"
        if original_bytes.count(old_name) != 1:
            raise ValueError("Old arbiter module declaration is not unique")
        reference = source / "tcdm_arbiter_2x1_reference.sv"
        reference.write_bytes(original_bytes.replace(old_name, b"module tcdm_arbiter_2x1_reference", 1))
        if reference.read_bytes().replace(b"module tcdm_arbiter_2x1_reference", old_name, 1) != original_bytes:
            raise ValueError("Reference transformation changed more than the module name")
        frozen = {str(path.relative_to(source)): sha(path) for path in source.rglob("*") if path.is_file()}
        report.update(original_input_sha256=originals, frozen_input_sha256=frozen,
                      reference_transform="Only module tcdm_arbiter_2x1 -> tcdm_arbiter_2x1_reference",
                      baseline_sha256=sha(baseline), current_sha256=sha(source / ARBITER))
        report["tool_version"] = run(["vsim", "-64", "-c", "-version"], "version")
        run(["vlib", "work"], "vlib")
        run(["vmap", "-c"], "vmap")
        run(["vlog", "-64", "-sv", "-mfcu", "-work", "work",
             "+incdir+" + str((source / HEADER).parent), str(source / INTERFACES),
             str(reference), str(source / ARBITER), str(source / TESTBENCH)], "compile")
        text = run(["vsim", "-64", "-c", "-t", "1ps", "work.tb_tcdm_arbiter_equiv", "-do",
                    "run -all; quit -code 0"], "run")
        report["pass_marker"] = "TCDM_ARBITER_EQUIV_PASS" in text
        report["serious_diagnostic"] = bool(re.search(r"(?mi)^\s*#?\s*\*\*\s*(?:Error|Fatal)\b", text))
        report["passed"] = report["pass_marker"] and not report["serious_diagnostic"]
    except Exception as error:
        report["error"] = str(error)
    finally:
        report["original_inputs_unchanged"] = bool(originals) and all(Path(path).is_file() and sha(Path(path)) == value for path, value in originals.items())
        actual = {str(path.relative_to(source)): sha(path) for path in source.rglob("*") if path.is_file()}
        report["frozen_inputs_unchanged"] = bool(frozen) and actual == frozen
        report["passed"] = report["passed"] and report["original_inputs_unchanged"] and report["frozen_inputs_unchanged"]
        save()
        print("ARBITER_PROTOCOL_PASS", report["passed"], flush=True)
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
