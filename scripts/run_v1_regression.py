#!/usr/bin/env python3
"""Compile and run the self-checking KWS-NPU ABI v1.2 RTL tests."""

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

HEADER_W101_E2E_TEST = "kws_npu_top_header_w101_e2e_tb"
HEADER_W101_E2E_SPEC = ROOT / "model/v1/specs/header_w101_e2e.json"
HEADER_W101_E2E_IMAGE = ROOT / "model/v1/generated/header_w101_e2e"
HEADER_W101_CIM_E2E_TEST = "kws_npu_top_header_w101_cim_e2e_tb"
HEADER_W101_CIM_E2E_SPEC = ROOT / "model/v1/specs/header_w101_cim_e2e.json"
HEADER_W101_CIM_E2E_IMAGE = ROOT / "model/v1/generated/header_w101_cim_e2e"
HEADER_TRANSITION_W101_E2E_TEST = "kws_npu_top_header_transition_w101_e2e_tb"
HEADER_TRANSITION_W101_E2E_SPEC = (
    ROOT / "model/v1/specs/header_transition_block0_w101_e2e.json"
)
HEADER_TRANSITION_W101_E2E_IMAGE = (
    ROOT / "model/v1/generated/header_transition_block0_w101_e2e"
)
NORMAL_BLOCK_E2E_TEST = "kws_npu_top_normal_block_e2e_tb"
NORMAL_BLOCK_E2E_SPEC = ROOT / "model/v1/specs/normal_block_e2e.json"
NORMAL_BLOCK_E2E_IMAGE = ROOT / "model/v1/generated/normal_block_e2e"
TRANSITION_BLOCK_E2E_TEST = "kws_npu_top_transition_block_e2e_tb"
TRANSITION_BLOCK_E2E_SPEC = ROOT / "model/v1/specs/transition_block0_t05_e2e.json"
TRANSITION_BLOCK_E2E_IMAGE = ROOT / "model/v1/generated/transition_block0_t05_e2e"
IMAGE_PROGRAM_E2E_TB = ROOT / "tb/v1/integration/kws_npu_top_image_program_e2e_tb.sv"
CLASSIFIER_W101_E2E_TEST = "kws_npu_top_classifier_w101_e2e_tb"
CLASSIFIER_W101_E2E_SPEC = ROOT / "model/v1/specs/classifier_w101_e2e.json"
CLASSIFIER_W101_E2E_IMAGE = ROOT / "model/v1/generated/classifier_w101_e2e"
TRANSITION_BLOCK2_W101_E2E_TEST = "kws_npu_top_transition_block2_w101_e2e_tb"
TRANSITION_BLOCK2_W101_E2E_SPEC = (
    ROOT / "model/v1/specs/transition_block2_w101_e2e.json"
)
TRANSITION_BLOCK2_W101_E2E_IMAGE = (
    ROOT / "model/v1/generated/transition_block2_w101_e2e"
)
TRANSITION_BLOCK4_W101_E2E_TEST = "kws_npu_top_transition_block4_w101_e2e_tb"
TRANSITION_BLOCK4_W101_E2E_SPEC = (
    ROOT / "model/v1/specs/transition_block4_w101_e2e.json"
)
TRANSITION_BLOCK4_W101_E2E_IMAGE = (
    ROOT / "model/v1/generated/transition_block4_w101_e2e"
)
TRANSITION_BLOCK8_W101_E2E_TEST = "kws_npu_top_transition_block8_w101_e2e_tb"
TRANSITION_BLOCK8_W101_E2E_SPEC = (
    ROOT / "model/v1/specs/transition_block8_w101_e2e.json"
)
TRANSITION_BLOCK8_W101_E2E_IMAGE = (
    ROOT / "model/v1/generated/transition_block8_w101_e2e"
)
KWS_NFU69_SPEC = ROOT / "model/v1/specs/kws_nfu69.json"
KWS_NFU69_IMAGE = ROOT / "model/v1/generated/kws_nfu69"
KWS_NFU69_E2E_TEST = "kws_npu_top_kws_nfu69_e2e_tb"
NPU_IMAGE_GENERATOR = ROOT / "tools/gen_npu_image.py"
A24_DESCRIPTOR_TRACE_GENERATOR = ROOT / "tools/gen_a24_descriptor_trace.py"
QAT_SPEC_EXPORTER = ROOT / "tools/export_kws_qat_specs.py"
QAT_CHECKPOINT = Path(
    os.environ.get(
        "NPU_QAT_CHECKPOINT",
        r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth",
    )
)
QAT_SOURCE_ROOT = Path(
    os.environ.get("NPU_QAT_SOURCE_ROOT", r"E:\vivado_pj\KWS\KWS_serial")
)

GENERATED_IMAGE_TESTS = {
    HEADER_W101_E2E_TEST: (HEADER_W101_E2E_SPEC, HEADER_W101_E2E_IMAGE),
    HEADER_W101_CIM_E2E_TEST: (
        HEADER_W101_CIM_E2E_SPEC,
        HEADER_W101_CIM_E2E_IMAGE,
    ),
    HEADER_TRANSITION_W101_E2E_TEST: (
        HEADER_TRANSITION_W101_E2E_SPEC,
        HEADER_TRANSITION_W101_E2E_IMAGE,
    ),
    NORMAL_BLOCK_E2E_TEST: (NORMAL_BLOCK_E2E_SPEC, NORMAL_BLOCK_E2E_IMAGE),
    TRANSITION_BLOCK_E2E_TEST: (
        TRANSITION_BLOCK_E2E_SPEC,
        TRANSITION_BLOCK_E2E_IMAGE,
    ),
    CLASSIFIER_W101_E2E_TEST: (
        CLASSIFIER_W101_E2E_SPEC,
        CLASSIFIER_W101_E2E_IMAGE,
    ),
    TRANSITION_BLOCK2_W101_E2E_TEST: (
        TRANSITION_BLOCK2_W101_E2E_SPEC,
        TRANSITION_BLOCK2_W101_E2E_IMAGE,
    ),
    TRANSITION_BLOCK4_W101_E2E_TEST: (
        TRANSITION_BLOCK4_W101_E2E_SPEC,
        TRANSITION_BLOCK4_W101_E2E_IMAGE,
    ),
    TRANSITION_BLOCK8_W101_E2E_TEST: (
        TRANSITION_BLOCK8_W101_E2E_SPEC,
        TRANSITION_BLOCK8_W101_E2E_IMAGE,
    ),
    KWS_NFU69_E2E_TEST: (KWS_NFU69_SPEC, KWS_NFU69_IMAGE),
}

TESTS = (
    ("npu_axil_regs_tb", ROOT / "tb/v1/unit/npu_axil_regs_tb.sv", "npu_axil_regs_tb PASS"),
    ("npu_axil_adapter_tb", ROOT / "tb/v1/unit/npu_axil_adapter_tb.sv", "npu_axil_adapter_tb PASS"),
    ("npu_cfg_core_tb", ROOT / "tb/v1/unit/npu_cfg_core_tb.sv", "npu_cfg_core_tb PASS"),
    ("descriptor_store_tb", ROOT / "tb/v1/unit/descriptor_store_tb.sv", "descriptor_store_tb PASS"),
    ("v1_memory_unit_tb", ROOT / "tb/v1/unit/v1_memory_unit_tb.sv", "PASS: KWS-NPU v1 descriptor, SPAD, weight, parameter and LUT memories"),
    ("activation_spad_router_tb", ROOT / "tb/v1/unit/activation_spad_router_tb.sv", "activation_spad_router_tb PASS"),
    ("model_read_router_tb", ROOT / "tb/v1/unit/model_read_router_tb.sv", "model_read_router_tb PASS"),
    ("desc_decode_dispatch_tb", ROOT / "tb/v1/unit/desc_decode_dispatch_tb.sv", "PASS: desc_fetch_decode/op_dispatcher unit tests"),
    ("job_sequencer_tb", ROOT / "tb/v1/unit/job_sequencer_tb.sv", "job_sequencer_tb PASS"),
    ("foundation_misc_tb", ROOT / "tb/v1/unit/foundation_misc_tb.sv", "foundation_misc_tb PASS"),
    ("op_issue_fanout_tb", ROOT / "tb/v1/unit/op_issue_fanout_tb.sv", "op_issue_fanout_tb PASS"),
    ("engine_fabric_tb", ROOT / "tb/v1/unit/engine_fabric_tb.sv", "engine_fabric_tb PASS"),
    ("npu_dma_tb", ROOT / "tb/v1/unit/npu_dma_tb.sv", "npu_dma_tb PASS"),
    ("dma_abort_drain_tb", ROOT / "tb/v1/unit/dma_abort_drain_tb.sv", "dma_abort_drain_tb PASS"),
    ("dma_spad_frontends_tb", ROOT / "tb/v1/unit/dma_spad_frontends_tb.sv", "dma_spad_frontends_tb PASS"),
    ("dma_job_control_tb", ROOT / "tb/v1/unit/dma_job_control_tb.sv", "dma_job_control_tb PASS"),
    ("nfu_primitives_tb", ROOT / "tb/v1/unit/nfu_primitives_tb.sv", "PASS: NFU AGU and vector/reduction ALU primitive tests"),
    ("nfu_tap_window_tb", ROOT / "tb/v1/unit/nfu_tap_window_tb.sv", "nfu_tap_window_tb PASS"),
    ("nfu_spatial_engine_tb", ROOT / "tb/v1/unit/nfu_spatial_engine_tb.sv", "nfu_spatial_engine_tb PASS"),
    ("nfu_core_spatial_tb", ROOT / "tb/v1/unit/nfu_core_spatial_tb.sv", "PASS: NFU Header5x5 -> role swap -> DW3x1+SSN spatial chain"),
    ("nfu_bcresblock_tb", ROOT / "tb/v1/unit/nfu_bcresblock_tb.sv", "PASS: NFU Normal BCResBlock five-op core chain and quiescent role-swap emulation"),
    ("nfu_core_tb", ROOT / "tb/v1/unit/nfu_core_tb.sv", "PASS: NFU core baseline and spatial command routing"),
    ("cim_interface_tb", ROOT / "tb/v1/unit/cim_interface_tb.sv", "PASS: CIM FAST_A8 bridge, real-port adapter and N64/M8/R18 model"),
    ("cim_line_fetch_tb", ROOT / "tb/v1/unit/cim_line_fetch_tb.sv", "cim_line_fetch_tb PASS"),
    ("cim_spatial_line_fetch_tb", ROOT / "tb/v1/unit/cim_spatial_line_fetch_tb.sv", "cim_spatial_line_fetch_tb PASS"),
    (
        "cim_header_fast_a8_line_buffer_tb",
        ROOT / "tb/v1/unit/cim_header_fast_a8_line_buffer_tb.sv",
        "cim_header_fast_a8_line_buffer_tb PASS",
    ),
    ("cim_cmd_param_fetch_tb", ROOT / "tb/v1/unit/cim_cmd_param_fetch_tb.sv", "cim_cmd_param_fetch_tb PASS"),
    ("cim_linear_engine_tb", ROOT / "tb/v1/unit/cim_linear_engine_tb.sv", "cim_linear_engine_tb: PASS"),
    ("postop_param_fetch_tb", ROOT / "tb/v1/unit/postop_param_fetch_tb.sv", "postop_param_fetch_tb PASS"),
    ("shared_postop_tb", ROOT / "tb/v1/unit/shared_postop_tb.sv", "PASS: shared post-op arithmetic, elastic stalls and atomic SPAD commit"),
    ("kws_npu_top_smoke_tb", ROOT / "tb/v1/integration/kws_npu_top_smoke_tb.sv", "PASS: kws_npu_top default-image smoke test"),
    ("kws_npu_top_copy_e2e_tb", ROOT / "tb/v1/integration/kws_npu_top_copy_e2e_tb.sv", "PASS: kws_npu_top one-descriptor COPY end-to-end test"),
    ("kws_npu_top_dual_bank_swap_e2e_tb", ROOT / "tb/v1/integration/kws_npu_top_dual_bank_swap_e2e_tb.sv", "PASS: kws_npu_top dual-bank COPY program swap end-to-end test"),
    ("kws_npu_top_header_w101_e2e_tb", ROOT / "tb/v1/integration/kws_npu_top_header_w101_e2e_tb.sv", "PASS: kws_npu_top production W101 Header end-to-end test"),
    ("kws_npu_top_header_w101_cim_e2e_tb", ROOT / "tb/v1/integration/kws_npu_top_header_w101_cim_e2e_tb.sv", "PASS: kws_npu_top production W101 Header CIM spatial end-to-end test"),
    ("kws_npu_top_header_transition_w101_e2e_tb", ROOT / "tb/v1/integration/kws_npu_top_header_transition_w101_e2e_tb.sv", "PASS: kws_npu_top Header plus Transition block0 W101 end-to-end test"),
    ("kws_npu_top_normal_block_e2e_tb", ROOT / "tb/v1/integration/kws_npu_top_normal_block_e2e_tb.sv", "PASS: kws_npu_top five-descriptor Normal BCResBlock end-to-end test"),
    ("kws_npu_top_transition_block_e2e_tb", ROOT / "tb/v1/integration/kws_npu_top_transition_block_e2e_tb.sv", "PASS: kws_npu_top six-descriptor Transition BCResBlock end-to-end test"),
    (
        CLASSIFIER_W101_E2E_TEST,
        IMAGE_PROGRAM_E2E_TB,
        "PASS: image-driven public-top NFU program E2E",
    ),
    (
        TRANSITION_BLOCK2_W101_E2E_TEST,
        IMAGE_PROGRAM_E2E_TB,
        "PASS: image-driven public-top NFU program E2E",
    ),
    (
        TRANSITION_BLOCK4_W101_E2E_TEST,
        IMAGE_PROGRAM_E2E_TB,
        "PASS: image-driven public-top NFU program E2E",
    ),
    (
        TRANSITION_BLOCK8_W101_E2E_TEST,
        IMAGE_PROGRAM_E2E_TB,
        "PASS: image-driven public-top NFU program E2E",
    ),
    (
        KWS_NFU69_E2E_TEST,
        IMAGE_PROGRAM_E2E_TB,
        "PASS: image-driven public-top NFU program E2E",
    ),
    ("kws_npu_top_abort_recovery_tb", ROOT / "tb/v1/integration/kws_npu_top_abort_recovery_tb.sv", "PASS: kws_npu_top INPUT/OUTPUT-DMA-abort, SPAD-fault DRAIN and COPY recovery test"),
)

LONG_SIMULATION_TIMEOUTS = {
    CLASSIFIER_W101_E2E_TEST: 900,
    TRANSITION_BLOCK2_W101_E2E_TEST: 900,
    TRANSITION_BLOCK4_W101_E2E_TEST: 900,
    TRANSITION_BLOCK8_W101_E2E_TEST: 900,
    KWS_NFU69_E2E_TEST: 900,
}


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
        if all(executable_in(candidate, tool) for tool in ("xvlog", "xelab", "xsim")):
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


def rtl_sources() -> list[str]:
    entries = []
    for line in (ROOT / "rtl/v1/files.f").read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith("#"):
            entries.append(str((ROOT / stripped).resolve()))
    return entries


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
    parser.add_argument("--keep", action="store_true", help="keep simulator work directories")
    parser.add_argument("--compile-only", action="store_true")
    parser.add_argument(
        "--test",
        action="append",
        choices=tuple(test[0] for test in TESTS),
        help="run only the named test; repeat to select multiple tests",
    )
    args = parser.parse_args()

    selected_tests = tuple(
        test for test in TESTS if args.test is None or test[0] in args.test
    )

    if args.test is None:
        if QAT_CHECKPOINT.is_file() and QAT_SOURCE_ROOT.is_dir():
            provenance_check = run(
                [
                    sys.executable,
                    str(QAT_SPEC_EXPORTER),
                    "--checkpoint",
                    str(QAT_CHECKPOINT),
                    "--source-root",
                    str(QAT_SOURCE_ROOT),
                    "--output-dir",
                    str(ROOT / "model/v1/specs"),
                    "--check",
                ],
                ROOT,
                timeout=300,
            )
            if provenance_check.returncode != 0:
                print("[FAIL] frozen QAT checkpoint/source provenance check")
                if provenance_check.stdout:
                    print(provenance_check.stdout)
                return 1
            print("[PASS] frozen QAT checkpoint/source provenance check")
        else:
            print(
                "[SKIP] QAT provenance check: set NPU_QAT_CHECKPOINT and "
                "NPU_QAT_SOURCE_ROOT to the frozen model assets"
            )

    image_checks = {
        image_test: image_pair
        for image_test, image_pair in GENERATED_IMAGE_TESTS.items()
        if any(test[0] == image_test for test in selected_tests)
    }
    for image_test, (image_spec, image_dir) in image_checks.items():
        image_check = run(
            [
                sys.executable,
                str(NPU_IMAGE_GENERATOR),
                "--spec",
                str(image_spec),
                "--out",
                str(image_dir),
                "--check",
            ],
            ROOT,
            timeout=900,
        )
        if image_check.returncode != 0:
            print(
                f"[FAIL] {image_test}: "
                "generated model-image consistency check"
            )
            if image_check.stdout:
                print(image_check.stdout)
            return 1
        print(f"[PASS] {image_test}: model-image consistency check")

    xsim_bin = find_xsim_bin(args.xsim_bin)
    if xsim_bin is None:
        print("[FAIL] xvlog/xelab/xsim toolchain not found")
        return 1

    tools = {name: executable_in(xsim_bin, name) for name in ("xvlog", "xelab", "xsim")}
    if any(tool is None for tool in tools.values()):
        print(f"[FAIL] incomplete XSim toolchain in {xsim_bin}")
        return 1

    build_root = ROOT / "build" / f"v1-regression-{uuid.uuid4().hex}"
    build_root.mkdir(parents=True)
    failures: list[str] = []
    try:
        for top, testbench, pass_marker in selected_tests:
            work = build_root / top
            work.mkdir()
            if top in GENERATED_IMAGE_TESTS:
                _, image_dir = GENERATED_IMAGE_TESTS[top]
                try:
                    shutil.copytree(
                        image_dir,
                        work / "model_image",
                    )
                except OSError as exc:
                    print(
                        f"[FAIL] {top}: unable to stage generated model image: "
                        f"{exc}"
                    )
                    failures.append(top)
                    continue
                if top == KWS_NFU69_E2E_TEST:
                    trace_result = run(
                        [
                            sys.executable,
                            str(A24_DESCRIPTOR_TRACE_GENERATOR),
                            "--manifest",
                            str((work / "model_image" / "manifest.json").resolve()),
                            "--out",
                            str((work / "model_image").resolve()),
                        ],
                        ROOT,
                        timeout=120,
                    )
                    if trace_result.returncode != 0:
                        print(
                            f"[FAIL] {top}: unable to stage legacy-A24 "
                            "per-descriptor trace"
                        )
                        if trace_result.stdout:
                            print(trace_result.stdout)
                        failures.append(top)
                        continue
            compile_result = run(
                [
                    str(tools["xvlog"]),
                    "--sv",
                    "--include",
                    str(ROOT),
                    "--nolog",
                    *rtl_sources(),
                    str(testbench.resolve()),
                ],
                work,
            )
            if compile_result.returncode != 0:
                print(f"[FAIL] {top}: xvlog")
                print(compile_result.stdout)
                failures.append(top)
                continue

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

            if args.compile_only:
                print(f"[PASS] {top}: compile/elaborate")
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
                timeout=LONG_SIMULATION_TIMEOUTS.get(top, 180),
            )
            simulator_error = re.search(
                r"(?:^|\n)(?:Error:|Fatal:|FATAL_ERROR)",
                simulate_result.stdout,
                flags=re.IGNORECASE,
            )
            passed = (
                simulate_result.returncode == 0
                and simulator_error is None
                and pass_marker in simulate_result.stdout
            )
            if passed:
                detail = next(
                    (
                        line.strip()
                        for line in simulate_result.stdout.splitlines()
                        if pass_marker in line
                    ),
                    "",
                )
                if top in LONG_SIMULATION_TIMEOUTS and detail:
                    print(f"[PASS] {top}: {detail}")
                else:
                    print(f"[PASS] {top}")
            else:
                print(f"[FAIL] {top}: simulation/self-check")
                print(simulate_result.stdout)
                failures.append(top)
    finally:
        if args.keep:
            print(f"[INFO] kept work directory: {build_root}")
        else:
            remove_tree(build_root)

    if failures:
        print(f"[FAIL] KWS-NPU ABI v1.2 regression: {len(failures)} test(s) failed")
        return 1
    print(
        f"[PASS] KWS-NPU ABI v1.2 regression: "
        f"{len(selected_tests)} test(s)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
