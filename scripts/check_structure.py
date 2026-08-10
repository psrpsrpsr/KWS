#!/usr/bin/env python3
"""Check the single-Macro NPU repository scaffold and generated-vector integrity."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import List


DEFAULT_ROOT = Path(__file__).resolve().parents[1]
TIMESCALE_EXEMPT_PREFIXES = ("rtl/vendor/", "rtl/ip/")
REQUIRED_PATHS = (
    "rtl/common/npu_types_pkg.sv",
    "rtl/control/axi_lite_regs.sv",
    "rtl/control/descriptor_queue.sv",
    "rtl/control/npu_single_macro_ctrl.sv",
    "rtl/dma/dma_engine.sv",
    "rtl/buffer/operand_buffer.sv",
    "rtl/macro/macro_behavior_model.sv",
    "rtl/postop/int24_to_int8_quant.sv",
    "rtl/top/npu_top.sv",
    "rtl/files.f",
    "tb/npu_smoke_tb.sv",
    "tb/models/axi_memory_model.sv",
    "tb/unit/macro_dot_unit_tb.sv",
    "tb/unit/quantize_unit_tb.sv",
    "vectors/descriptors/smoke_descriptor.json",
    "vectors/input/smoke_input.hex",
    "vectors/weights/smoke_weights.hex",
    "vectors/golden/smoke_accum24.hex",
    "vectors/golden/smoke_output.hex",
    "vectors/golden/smoke_trace.csv",
    "vectors/generated/smoke_params.svh",
    "vectors/manifest.json",
    "sw/include/npu_driver.h",
    "sw/include/npu_regs.h",
    "sw/src/npu_driver.c",
    "sw/tests/single_macro_smoke.c",
    "docs/architecture.md",
    "docs/interfaces.md",
    "docs/data_path_spec.md",
    "docs/integration.md",
    "docs/known_limitations.md",
    "scripts/check_structure.py",
    "scripts/gen_smoke_vectors.py",
    "scripts/compare_trace.py",
    "scripts/lint_rtl.py",
    "scripts/run_regression.py",
)


def check(root: Path) -> List[str]:
    errors: List[str] = []
    rtl_entries: List[str] = []
    for relative in REQUIRED_PATHS:
        path = root / relative
        if not path.is_file():
            errors.append(f"missing required file: {relative}")
        elif path.stat().st_size == 0:
            errors.append(f"empty required file: {relative}")

    file_list = root / "rtl/files.f"
    if file_list.is_file():
        rtl_entries = [line.strip() for line in file_list.read_text(encoding="utf-8").splitlines() if line.strip() and not line.lstrip().startswith("#")]
        if len(rtl_entries) != len(set(rtl_entries)):
            errors.append("rtl/files.f contains duplicate entries")
        for entry in rtl_entries:
            if not (root / entry).is_file():
                errors.append(f"rtl/files.f references missing file: {entry}")
        required_rtl = {
            relative
            for relative in REQUIRED_PATHS
            if relative.startswith("rtl/") and relative.endswith(".sv")
        }
        discovered_rtl = {
            path.relative_to(root).as_posix()
            for path in (root / "rtl").rglob("*.sv")
        }
        for missing_entry in sorted(discovered_rtl.difference(rtl_entries)):
            errors.append(f"rtl/files.f omits RTL source: {missing_entry}")
        for missing_entry in sorted(required_rtl.difference(rtl_entries)):
            if missing_entry not in discovered_rtl:
                errors.append(f"rtl/files.f omits required source: {missing_entry}")
        if rtl_entries and rtl_entries[0] != "rtl/common/npu_types_pkg.sv":
            errors.append("rtl/files.f must list npu_types_pkg.sv first")
        if rtl_entries and rtl_entries[-1] != "rtl/top/npu_top.sv":
            errors.append("rtl/files.f must list npu_top.sv last")

    expected_timescale = "`timescale 1ns/1ps"
    sv_paths = sorted((root / "rtl").rglob("*.sv")) + sorted(
        (root / "tb").rglob("*.sv")
    )
    for path in sv_paths:
        relative = path.relative_to(root).as_posix()
        if relative.startswith(TIMESCALE_EXEMPT_PREFIXES):
            continue
        try:
            first_line = next(
                (
                    line.strip()
                    for line in path.read_text(encoding="utf-8").splitlines()
                    if line.strip()
                ),
                "",
            )
        except (OSError, UnicodeError) as exc:
            errors.append(f"cannot check timebase for {path.relative_to(root)}: {exc}")
            continue
        if first_line != expected_timescale:
            errors.append(
                f"{relative} must begin with "
                f"{expected_timescale}"
            )

    descriptor = root / "vectors/descriptors/smoke_descriptor.json"
    if descriptor.is_file():
        try:
            parsed = json.loads(descriptor.read_text(encoding="utf-8"))
            if parsed.get("format") != "single-macro-npu-descriptor-v0.1":
                errors.append("smoke descriptor has an unexpected format identifier")
        except (OSError, json.JSONDecodeError) as exc:
            errors.append(f"invalid smoke descriptor JSON: {exc}")

    manifest_path = root / "vectors/manifest.json"
    if manifest_path.is_file():
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            for relative, metadata in manifest.get("files", {}).items():
                target = root / "vectors" / relative
                if not target.is_file():
                    errors.append(f"vector manifest references missing file: vectors/{relative}")
                    continue
                digest = hashlib.sha256(target.read_bytes()).hexdigest()
                if digest != metadata.get("sha256"):
                    errors.append(f"vector checksum mismatch: vectors/{relative}")
        except (OSError, json.JSONDecodeError, AttributeError) as exc:
            errors.append(f"invalid vector manifest: {exc}")

    for script_name in (
        "check_structure.py",
        "gen_smoke_vectors.py",
        "compare_trace.py",
        "lint_rtl.py",
        "run_regression.py",
    ):
        script = root / "scripts" / script_name
        if script.is_file():
            try:
                compile(script.read_text(encoding="utf-8"), str(script), "exec")
            except (OSError, SyntaxError) as exc:
                errors.append(f"Python syntax error in scripts/{script_name}: {exc}")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=DEFAULT_ROOT)
    args = parser.parse_args()
    root = args.root.resolve()
    errors = check(root)
    if errors:
        print(f"[FAIL] repository structure: {len(errors)} issue(s)")
        for error in errors:
            print(f"       {error}")
        return 1
    print(f"[PASS] repository structure ({len(REQUIRED_PATHS)} required files)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
