#!/usr/bin/env python3
"""Run scaffold checks, vector/comparator self-tests, and optional RTL simulation."""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
import uuid
from pathlib import Path
from typing import List, Sequence, Tuple


ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"


def run_process(
    command: Sequence[str], *, quiet: bool = False, timeout_seconds: int = 120
) -> subprocess.CompletedProcess[str]:
    try:
        result = subprocess.run(
            command,
            cwd=ROOT,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            check=False,
            timeout=timeout_seconds,
        )
    except subprocess.TimeoutExpired as exc:
        captured = exc.stdout if isinstance(exc.stdout, str) else ""
        result = subprocess.CompletedProcess(
            command,
            124,
            stdout=(captured + f"\n[FAIL] command timed out after {timeout_seconds}s").lstrip(),
        )
    if not quiet and result.stdout:
        print(result.stdout.rstrip())
    return result


def record_command(results: List[Tuple[str, str]], name: str, command: Sequence[str]) -> bool:
    result = run_process(command)
    passed = result.returncode == 0
    results.append(("PASS" if passed else "FAIL", name))
    return passed


def memory_comparator_negative_test(temp_dir: Path) -> bool:
    expected = ROOT / "vectors/golden/smoke_output.hex"
    actual = temp_dir / "intentionally_bad_output.hex"
    lines = expected.read_text(encoding="utf-8").splitlines()
    lines[0] = "01" if lines[0].lower() != "01" else "02"
    actual.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    result = run_process(
        [sys.executable, str(SCRIPTS / "compare_trace.py"), "--expected", str(expected), "--actual", str(actual)],
        quiet=True,
    )
    if result.returncode == 1:
        print("[PASS] comparator negative self-test rejected a modified output")
        return True
    print("[FAIL] comparator negative self-test did not report a data mismatch")
    if result.stdout:
        print(result.stdout.rstrip())
    return False


def trace_comparator_negative_test(temp_dir: Path) -> bool:
    expected = ROOT / "vectors/golden/smoke_trace.csv"
    actual = temp_dir / "intentionally_bad_trace.csv"
    text = expected.read_text(encoding="utf-8")
    actual.write_text(
        text.replace("DESC_SUBMIT", "DESC_CORRUPT", 1),
        encoding="utf-8",
        newline="\n",
    )
    result = run_process(
        [
            sys.executable,
            str(SCRIPTS / "compare_trace.py"),
            "--expected",
            str(expected),
            "--actual",
            str(actual),
        ],
        quiet=True,
    )
    if result.returncode == 1:
        print("[PASS] trace comparator negative self-test rejected a modified event")
        return True
    print("[FAIL] trace comparator negative self-test did not report an event mismatch")
    if result.stdout:
        print(result.stdout.rstrip())
    return False


def select_simulator(requested: str) -> Tuple[str | None, str]:
    if requested == "none":
        return None, "disabled by --sim none"
    if requested in ("auto", "iverilog"):
        if shutil.which("iverilog") and shutil.which("vvp"):
            return "iverilog", ""
        if requested == "iverilog":
            return None, "requested iverilog/vvp not found on PATH"
    if requested in ("auto", "verilator"):
        if shutil.which("verilator"):
            return "verilator", ""
        if requested == "verilator":
            return None, "requested verilator not found on PATH"
    return None, "no supported RTL simulator found on PATH"


def simulate_iverilog(
    temp_dir: Path,
    testbench: str,
    top: str,
    full_rtl: bool,
    run_binary: bool = True,
) -> subprocess.CompletedProcess[str]:
    output = temp_dir / f"{top}.vvp"
    command = ["iverilog", "-g2012", "-I.", "-s", top, "-o", str(output)]
    if full_rtl:
        command.extend(["-f", "rtl/files.f"])
    else:
        command.append("rtl/postop/int24_to_int8_quant.sv")
    command.append(testbench)
    compiled = run_process(command)
    if compiled.returncode != 0 or not run_binary:
        return compiled
    return run_process(["vvp", str(output)])


def simulate_verilator(
    temp_dir: Path,
    testbench: str,
    top: str,
    full_rtl: bool,
    run_binary: bool = True,
) -> subprocess.CompletedProcess[str]:
    obj_dir = temp_dir / f"obj_{top}"
    command = ["verilator", "--binary", "--timing", "-Wno-fatal", "-I.", "--top-module", top, "--Mdir", str(obj_dir)]
    if full_rtl:
        command.extend(["-f", "rtl/files.f"])
    else:
        command.append("rtl/postop/int24_to_int8_quant.sv")
    command.append(testbench)
    compiled = run_process(command)
    if compiled.returncode != 0 or not run_binary:
        return compiled
    executable = obj_dir / (f"V{top}.exe" if sys.platform.startswith("win") else f"V{top}")
    return run_process([str(executable)])


def run_host_software_smoke(temp_dir: Path) -> Tuple[str, str]:
    compiler = next(
        (path for name in ("gcc", "clang", "cc") if (path := shutil.which(name))),
        None,
    )
    if compiler is None:
        print("[SKIP] host software smoke: no GCC-compatible C compiler found")
        return "SKIP", "host software smoke"

    executable = temp_dir / (
        "single_macro_smoke.exe" if sys.platform.startswith("win")
        else "single_macro_smoke"
    )
    compile_result = run_process(
        [
            compiler,
            "-std=c11",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-pedantic",
            "-Isw/include",
            "sw/src/npu_driver.c",
            "sw/tests/single_macro_smoke.c",
            "-o",
            str(executable),
        ]
    )
    if compile_result.returncode != 0:
        return "FAIL", "host software compile"
    run_result = run_process([str(executable)])
    return (
        "PASS" if run_result.returncode == 0 else "FAIL",
        "host software smoke",
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sim", choices=("auto", "none", "iverilog", "verilator"), default="auto")
    parser.add_argument(
        "--suite",
        choices=("all", "compile", "unit", "smoke", "host"),
        default="all",
        help="select the subset to run; common structure/vector checks always run",
    )
    args = parser.parse_args()

    results: List[Tuple[str, str]] = []
    build_dir = ROOT / "build"
    build_dir.mkdir(parents=True, exist_ok=True)
    # Python 3.13 on Windows creates tempfile directories with a restrictive
    # ACL that is unusable under some managed workspaces. Creating a unique
    # directory directly inherits the workspace ACL and remains portable.
    temp_dir = build_dir / f"regression-{uuid.uuid4().hex}"
    temp_dir.mkdir()
    try:
        commands = [
            ("repository structure", [sys.executable, str(SCRIPTS / "check_structure.py")]),
            ("RTL structural lint", [sys.executable, str(SCRIPTS / "lint_rtl.py"), "--tool", "none"]),
            ("generated vectors", [sys.executable, str(SCRIPTS / "gen_smoke_vectors.py"), "--check"]),
        ]
        if args.suite in ("all", "smoke"):
            commands.extend([
              (
                "golden memory comparator",
                [sys.executable, str(SCRIPTS / "compare_trace.py"), "--expected", "vectors/golden/smoke_output.hex", "--actual", "vectors/golden/smoke_output.hex"],
              ),
              (
                "golden trace comparator",
                [sys.executable, str(SCRIPTS / "compare_trace.py"), "--expected", "vectors/golden/smoke_trace.csv", "--actual", "vectors/golden/smoke_trace.csv"],
              ),
            ])
        for name, command in commands:
            record_command(results, name, command)
        if args.suite in ("all", "smoke"):
            results.append(("PASS" if memory_comparator_negative_test(temp_dir) else "FAIL", "memory comparator negative self-test"))
            results.append(("PASS" if trace_comparator_negative_test(temp_dir) else "FAIL", "trace comparator negative self-test"))
        if args.suite in ("all", "smoke", "host"):
            results.append(run_host_software_smoke(temp_dir))

        if args.suite != "host":
            simulator, reason = select_simulator(args.sim)
            if simulator is None:
                status = "FAIL" if args.sim in ("iverilog", "verilator") else "SKIP"
                print(f"[{status}] RTL simulation: {reason}")
                results.append((status, "RTL simulation"))
            else:
                all_tests = {
                    "unit": ("quantize boundary RTL", "tb/unit/quantize_unit_tb.sv", "quantize_unit_tb", False),
                    "smoke": ("single-Macro smoke RTL", "tb/npu_smoke_tb.sv", "npu_smoke_tb", True),
                }
                selected = (
                    ("unit", "smoke")
                    if args.suite in ("all", "compile")
                    else (args.suite,)
                )
                for test_name in selected:
                    name, testbench, top, full_rtl = all_tests[test_name]
                    if args.suite == "compile":
                        name = name.replace(" RTL", " RTL compile")
                    actual_output = ROOT / "build/rtl_smoke_output.hex"
                    if test_name == "smoke" and actual_output.exists():
                        actual_output.unlink()
                    result = (
                        simulate_iverilog(
                            temp_dir,
                            testbench,
                            top,
                            full_rtl,
                            run_binary=args.suite != "compile",
                        )
                        if simulator == "iverilog"
                        else simulate_verilator(
                            temp_dir,
                            testbench,
                            top,
                            full_rtl,
                            run_binary=args.suite != "compile",
                        )
                    )
                    results.append(("PASS" if result.returncode == 0 else "FAIL", name))
                    if (
                        test_name == "smoke"
                        and args.suite != "compile"
                        and result.returncode == 0
                    ):
                        compare_result = run_process(
                            [
                                sys.executable,
                                str(SCRIPTS / "compare_trace.py"),
                                "--expected",
                                "vectors/golden/smoke_output.hex",
                                "--actual",
                                str(actual_output),
                            ]
                        )
                        results.append(
                            (
                                "PASS" if compare_result.returncode == 0 else "FAIL",
                                "RTL writeback versus golden output",
                            )
                        )
    finally:
        shutil.rmtree(temp_dir)

    print("\nRegression summary")
    for status, name in results:
        print(f"  [{status}] {name}")
    failures = [name for status, name in results if status == "FAIL"]
    if failures:
        print(f"[FAIL] regression failed: {len(failures)} test(s)")
        return 1
    skipped = sum(status == "SKIP" for status, _ in results)
    if skipped:
        print(
            f"[INCOMPLETE] available checks passed "
            f"({len(results) - skipped} passed, {skipped} skipped)"
        )
    else:
        print(f"[PASS] regression passed ({len(results)} passed)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
