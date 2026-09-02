#!/usr/bin/env python3
"""Verify the RTL-owned FPGA/ASIC implementation-profile policy."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import uuid


ROOT = Path(__file__).resolve().parents[1]
TB = ROOT / "tb/v1/unit/implementation_profile_tb.sv"
DATA_FILES = (
    ROOT / "tb/v1/data/implementation_profile_weight.mem",
    ROOT / "tb/v1/data/implementation_profile_descriptor.mem",
)
RTL_SOURCES = (
    ROOT / "rtl/v1/pkg/kws_npu_pkg.sv",
    ROOT / "rtl/v1/mem/descriptor_mem.sv",
    ROOT / "rtl/v1/mem/descriptor_store.sv",
    ROOT / "rtl/v1/mem/model_sram_subsys.sv",
)
SCENARIOS = (
    (
        "implementation_profile_fpga_tb",
        True,
        "IMPLEMENTATION_PROFILE_FPGA_PASS",
    ),
    (
        "implementation_profile_asic_empty_tb",
        True,
        "IMPLEMENTATION_PROFILE_ASIC_EMPTY_PASS",
    ),
    (
        "implementation_profile_asic_model_reject_tb",
        False,
        "model_sram_subsys: ASIC implementation forbids INIT_FILE parameters",
    ),
    (
        "implementation_profile_asic_store_reject_tb",
        False,
        "descriptor_store: ASIC implementation forbids BOOT_INIT_FILE",
    ),
    (
        "implementation_profile_asic_legacy_reject_tb",
        False,
        "descriptor_mem: ASIC implementation forbids INIT_FILE",
    ),
    (
        "implementation_profile_illegal_reject_tb",
        False,
        "model_sram_subsys: illegal IMPLEMENTATION_P=99",
    ),
)


def executable_in(directory: Path, stem: str) -> Path | None:
    for suffix in (".bat", ".exe", ""):
        candidate = directory / f"{stem}{suffix}"
        if candidate.is_file():
            return candidate.resolve()
    return None


def find_xsim_bin(requested: Path | None) -> Path | None:
    candidates: list[Path] = []
    if requested is not None:
        candidates.append(requested.expanduser())
    configured = os.environ.get("NPU_XSIM_BIN")
    if configured:
        candidates.append(Path(configured).expanduser())
    candidates.extend(
        (
            Path(r"E:\vivado2021.1\Vivado\2021.1\bin"),
            Path(r"E:\vivado\Vivado\2019.2\bin"),
        )
    )
    path_xvlog = shutil.which("xvlog")
    if path_xvlog:
        candidates.append(Path(path_xvlog).resolve().parent)
    for candidate in candidates:
        if all(executable_in(candidate, name) for name in ("xvlog", "xelab", "xsim")):
            return candidate.resolve()
    return None


def run(command: list[str], cwd: Path, timeout: int = 180) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command,
        cwd=cwd,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        timeout=timeout,
        check=False,
    )


def check_policy_source() -> list[str]:
    errors: list[str] = []
    header = (ROOT / "rtl/v1/include/kws_npu_impl.svh").read_text(encoding="utf-8")
    expected = {
        "KWS_NPU_IMPL_FPGA": "0",
        "KWS_NPU_IMPL_ASIC": "1",
    }
    for name, value in expected.items():
        if not re.search(rf"`define\s+{name}\s+{value}(?:\s|$)", header):
            errors.append(f"missing frozen implementation constant {name}={value}")

    top = (ROOT / "rtl/v1/top/kws_npu_top.sv").read_text(encoding="utf-8")
    init_parameters = (
        "DESC_INIT_FILE_P",
        "WEIGHT_INIT_FILE0_P",
        "WEIGHT_INIT_FILE1_P",
        "WEIGHT_INIT_FILE2_P",
        "WEIGHT_INIT_FILE3_P",
        "PARAM_INIT_FILE0_P",
        "PARAM_INIT_FILE1_P",
        "PARAM_INIT_FILE2_P",
        "PARAM_INIT_FILE3_P",
        "LUT_INIT_FILE_P",
    )
    guard_start = top.find("IMPLEMENTATION_P == `KWS_NPU_IMPL_ASIC")
    guard_end = top.find("kws_npu_top: ASIC implementation forbids INIT_FILE parameters")
    guard = top[guard_start:guard_end] if guard_start >= 0 and guard_end >= 0 else ""
    for parameter in init_parameters:
        if parameter not in guard:
            errors.append(f"top ASIC guard omits {parameter}")

    shape_marker = "kws_npu_top: ASIC v1.2 input profile is fixed at W101/H40/C1"
    shape_guard_end = top.find(shape_marker)
    shape_guard_start = top.rfind(
        "IMPLEMENTATION_P == `KWS_NPU_IMPL_ASIC", 0, shape_guard_end
    )
    shape_guard = (
        top[shape_guard_start:shape_guard_end]
        if shape_guard_start >= 0 and shape_guard_end >= 0
        else ""
    )
    for parameter in ("INPUT_WIDTH_P", "INPUT_HEIGHT_P", "INPUT_CHANNELS_P"):
        if parameter not in shape_guard:
            errors.append(f"top ASIC input-profile guard omits {parameter}")

    for source in RTL_SOURCES[1:]:
        text = source.read_text(encoding="utf-8")
        if "$readmemh" in text and "`KWS_NPU_IMPL_FPGA" not in text:
            errors.append(f"{source.relative_to(ROOT)} has unprofiled $readmemh")
        if "IMPLEMENTATION_P" not in text:
            errors.append(f"{source.relative_to(ROOT)} lacks IMPLEMENTATION_P")
    return errors


def remove_tree(path: Path) -> None:
    for attempt in range(4):
        try:
            shutil.rmtree(path)
            return
        except FileNotFoundError:
            return
        except OSError:
            if attempt == 3:
                raise
            time.sleep(0.25)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xsim-bin", type=Path)
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()

    policy_errors = check_policy_source()
    if policy_errors:
        for error in policy_errors:
            print(f"[FAIL] {error}")
        return 1
    print("[PASS] centralized implementation constants and top INIT_FILE coverage")

    xsim_bin = find_xsim_bin(args.xsim_bin)
    if xsim_bin is None:
        print("[FAIL] xvlog/xelab/xsim toolchain not found")
        return 1
    tools = {name: executable_in(xsim_bin, name) for name in ("xvlog", "xelab", "xsim")}
    if any(tool is None for tool in tools.values()):
        print(f"[FAIL] incomplete XSim toolchain in {xsim_bin}")
        return 1

    work = ROOT / "build" / f"v1-impl-profile-{uuid.uuid4().hex}"
    work.mkdir(parents=True)
    try:
        for source in DATA_FILES:
            shutil.copy2(source, work / source.name)

        compile_result = run(
            [
                str(tools["xvlog"]),
                "--sv",
                "--include",
                str(ROOT),
                "--nolog",
                *(str(source) for source in RTL_SOURCES),
                str(TB),
            ],
            work,
        )
        if compile_result.returncode != 0:
            print("[FAIL] implementation profile xvlog")
            print(compile_result.stdout)
            return 1

        failures: list[str] = []
        for top, expect_success, marker in SCENARIOS:
            snapshot = f"{top}_sim"
            elaborate_result = run(
                [
                    str(tools["xelab"]),
                    top,
                    "--snapshot",
                    snapshot,
                    "--timescale",
                    "1ns/1ps",
                    "--nolog",
                ],
                work,
            )
            if elaborate_result.returncode != 0:
                print(f"[FAIL] {top}: xelab")
                print(elaborate_result.stdout)
                failures.append(top)
                continue

            simulate_result = run(
                [
                    str(tools["xsim"]),
                    snapshot,
                    "--R",
                    "--onerror",
                    "quit",
                    "--onfinish",
                    "quit",
                    "--nolog",
                    "--nosignalhandlers",
                ],
                work,
            )
            marker_seen = marker in simulate_result.stdout
            fatal_seen = bool(re.search(r"(?:Fatal:|FATAL_ERROR)", simulate_result.stdout))
            passed = marker_seen and (
                (expect_success and simulate_result.returncode == 0 and not fatal_seen)
                or (not expect_success and fatal_seen)
            )
            if passed:
                result_kind = "accepted" if expect_success else "rejected"
                print(f"[PASS] {top}: {result_kind} as required")
            else:
                print(f"[FAIL] {top}: profile behavior mismatch")
                print(simulate_result.stdout)
                failures.append(top)

        if failures:
            print(f"[FAIL] implementation profile checks: {', '.join(failures)}")
            return 1
        print("KWS_NPU_V1_IMPLEMENTATION_PROFILE_CHECK_PASS")
        return 0
    except subprocess.TimeoutExpired as exc:
        print(f"[FAIL] implementation profile command timed out: {exc.cmd}")
        return 1
    finally:
        if args.keep:
            print(f"kept simulator work directory: {work}")
        else:
            remove_tree(work)


if __name__ == "__main__":
    sys.exit(main())
