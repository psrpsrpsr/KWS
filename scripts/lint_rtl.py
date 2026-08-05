#!/usr/bin/env python3
"""Run zero-dependency RTL hygiene checks and an available HDL frontend."""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import List, Sequence, Tuple


ROOT = Path(__file__).resolve().parents[1]
FILE_LIST = ROOT / "rtl/files.f"


def rtl_files() -> List[Path]:
    entries = [
        line.strip()
        for line in FILE_LIST.read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    ]
    return [ROOT / entry for entry in entries]


def structural_lint(paths: Sequence[Path]) -> List[str]:
    errors: List[str] = []
    declared_modules: List[Tuple[str, Path]] = []
    for path in paths:
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeError) as exc:
            errors.append(f"{path.relative_to(ROOT)}: cannot read UTF-8 text: {exc}")
            continue
        if not text.endswith("\n"):
            errors.append(f"{path.relative_to(ROOT)}: missing final newline")
        for line_number, line in enumerate(text.splitlines(), 1):
            if line.rstrip() != line:
                errors.append(
                    f"{path.relative_to(ROOT)}:{line_number}: trailing whitespace"
                )
            if "\t" in line:
                errors.append(f"{path.relative_to(ROOT)}:{line_number}: tab character")

        modules = re.findall(r"(?m)^\s*module\s+([A-Za-z_][A-Za-z0-9_$]*)", text)
        endmodules = re.findall(r"(?m)^\s*endmodule\b", text)
        packages = re.findall(r"(?m)^\s*package\s+([A-Za-z_][A-Za-z0-9_$]*)", text)
        endpackages = re.findall(r"(?m)^\s*endpackage\b", text)
        if len(modules) != len(endmodules):
            errors.append(
                f"{path.relative_to(ROOT)}: module/endmodule count differs "
                f"({len(modules)}/{len(endmodules)})"
            )
        if len(packages) != len(endpackages):
            errors.append(
                f"{path.relative_to(ROOT)}: package/endpackage count differs "
                f"({len(packages)}/{len(endpackages)})"
            )
        declared_modules.extend((name, path) for name in modules)

    by_name = {}
    for name, path in declared_modules:
        if name in by_name:
            errors.append(
                f"duplicate module {name}: {by_name[name].relative_to(ROOT)} and "
                f"{path.relative_to(ROOT)}"
            )
        else:
            by_name[name] = path
    if "npu_top" not in by_name:
        errors.append("rtl/files.f does not declare npu_top")
    return errors


def choose_tool(requested: str) -> Tuple[str | None, str]:
    if requested == "none":
        return None, "disabled by --tool none"
    candidates = ("verilator", "iverilog") if requested == "auto" else (requested,)
    for candidate in candidates:
        if shutil.which(candidate):
            return candidate, ""
    return None, f"requested HDL frontend not found: {requested}" if requested != "auto" else "no supported HDL frontend found on PATH"


def run_frontend(tool: str) -> int:
    if tool == "verilator":
        command = [
            "verilator",
            "--lint-only",
            "--timing",
            "-Wall",
            "-Wno-fatal",
            "-I.",
            "--top-module",
            "npu_top",
            "-f",
            "rtl/files.f",
        ]
    else:
        command = [
            "iverilog",
            "-g2012",
            "-I.",
            "-tnull",
            "-s",
            "npu_top",
            "-f",
            "rtl/files.f",
        ]
    try:
        result = subprocess.run(
            command,
            cwd=ROOT,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            check=False,
            timeout=120,
        )
    except subprocess.TimeoutExpired:
        print(f"[FAIL] {tool} lint timed out after 120s")
        return 1
    if result.stdout:
        print(result.stdout.rstrip())
    if result.returncode != 0:
        print(f"[FAIL] {tool} RTL lint/elaboration failed")
        return 1
    print(f"[PASS] {tool} RTL lint/elaboration")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--tool",
        choices=("auto", "none", "verilator", "iverilog"),
        default="auto",
    )
    args = parser.parse_args()

    try:
        paths = rtl_files()
    except OSError as exc:
        print(f"[FAIL] cannot read rtl/files.f: {exc}")
        return 1
    errors = structural_lint(paths)
    if errors:
        print(f"[FAIL] RTL structural lint: {len(errors)} issue(s)")
        for error in errors:
            print(f"       {error}")
        return 1
    print(f"[PASS] RTL structural lint ({len(paths)} file(s))")

    tool, reason = choose_tool(args.tool)
    if tool is None:
        if args.tool in ("verilator", "iverilog"):
            print(f"[FAIL] external RTL lint: {reason}")
            return 1
        label = "SKIP" if args.tool == "none" else "INCOMPLETE"
        print(f"[{label}] external RTL lint: {reason}")
        return 0
    return run_frontend(tool)


if __name__ == "__main__":
    raise SystemExit(main())
