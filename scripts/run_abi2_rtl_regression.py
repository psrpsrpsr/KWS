#!/usr/bin/env python3
"""Compile and run the isolated KWS-NPU ABI2/A8 RTL migration tests."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import uuid

try:
    from scripts.kws_subprocess import run_logged, ProcessTreeCleanupError
except ModuleNotFoundError:
    from kws_subprocess import run_logged, ProcessTreeCleanupError

ROOT = Path(__file__).resolve().parents[1]
FILELIST = ROOT / "rtl/v1/abi2/files.f"
W8A8_FIXTURE_DIR = ROOT / "build/w8a8_rtl_fixture_s0"
# The exporter names this file fixture_manifest.json.  Pinning its complete
# byte-level digest makes every field below, including the artifact inventory,
# part of the reviewed RTL-signoff contract.
W8A8_FIXTURE_MANIFEST = W8A8_FIXTURE_DIR / "fixture_manifest.json"
W8A8_FIXTURE_MANIFEST_SHA256 = (
    "098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22"
)
W8A8_FIXTURE_TESTS = frozenset(
    {
        "abi2_program_preflight_fixture_tb",
        "abi2_kws_full69_e2e_tb",
    }
)

TESTS = (
    (
        "abi2_runtime_pkg_tb",
        ROOT / "tb/v1/unit/abi2_runtime_pkg_tb.sv",
        "abi2_runtime_pkg_tb PASS",
    ),
    (
        "abi2_desc_decode_tb",
        ROOT / "tb/v1/unit/abi2_desc_decode_tb.sv",
        "abi2_desc_decode_tb PASS",
    ),
    (
        "abi2_desc_to_runtime_tb",
        ROOT / "tb/v1/unit/abi2_desc_to_runtime_tb.sv",
        "abi2_desc_to_runtime_tb PASS",
    ),
    (
        "abi2_descriptor_store_tb",
        ROOT / "tb/v1/unit/abi2_descriptor_store_tb.sv",
        "abi2_descriptor_store_tb PASS",
    ),
    (
        "abi2_job_sequencer_tb",
        ROOT / "tb/v1/unit/abi2_job_sequencer_tb.sv",
        "abi2_job_sequencer_tb PASS",
    ),
    (
        "abi2_param_record_decode_tb",
        ROOT / "tb/v1/unit/abi2_param_record_decode_tb.sv",
        "abi2_param_record_decode_tb PASS",
    ),
    (
        "abi2_param_program_reader_tb",
        ROOT / "tb/v1/unit/abi2_param_program_reader_tb.sv",
        "abi2_param_program_reader_tb PASS",
    ),
    (
        "abi2_program_preflight_tb",
        ROOT / "tb/v1/unit/abi2_program_preflight_tb.sv",
        "abi2_program_preflight_tb PASS",
    ),
    (
        "abi2_program_preflight_fixture_tb",
        ROOT / "tb/v1/unit/abi2_program_preflight_fixture_tb.sv",
        "abi2_program_preflight_fixture_tb PASS",
    ),
    (
        "abi2_model_mem_tb",
        ROOT / "tb/v1/unit/abi2_model_mem_tb.sv",
        "abi2_model_mem_tb PASS",
    ),
    (
        "activation_spad_a8_tb",
        ROOT / "tb/v1/unit/activation_spad_a8_tb.sv",
        "activation_spad_a8_tb PASS",
    ),
    (
        "abi2_input_loader_tb",
        ROOT / "tb/v1/unit/abi2_input_loader_tb.sv",
        "abi2_input_loader_tb PASS",
    ),
    (
        "abi2_output_writer_tb",
        ROOT / "tb/v1/unit/abi2_output_writer_tb.sv",
        "abi2_output_writer_tb PASS",
    ),
    (
        "abi2_mac4_acc32_tb",
        ROOT / "tb/v1/unit/abi2_mac4_acc32_tb.sv",
        "abi2_mac4_acc32_tb PASS",
    ),
    (
        "abi2_nfu_engine_tb",
        ROOT / "tb/v1/unit/abi2_nfu_engine_tb.sv",
        "abi2_nfu_engine_tb PASS",
    ),
    (
        "abi2_nfu_weight_cache_tb",
        ROOT / "tb/v1/unit/abi2_nfu_weight_cache_tb.sv",
        "abi2_nfu_weight_cache_tb PASS",
    ),
    (
        "abi2_nfu_agu_pipeline_tb",
        ROOT / "tb/v1/unit/abi2_nfu_agu_pipeline_tb.sv",
        "abi2_nfu_agu_pipeline_tb PASS",
    ),
    (
        "abi2_nfu_ssn_index_tb",
        ROOT / "tb/v1/unit/abi2_nfu_ssn_index_tb.sv",
        "abi2_nfu_ssn_index_tb PASS",
    ),
    (
        "abi2_nfu_acc_commit_tb",
        ROOT / "tb/v1/unit/abi2_nfu_acc_commit_tb.sv",
        "abi2_nfu_acc_commit_tb PASS",
    ),
    (
        "abi2_cim_dense_engine_tb",
        ROOT / "tb/v1/unit/abi2_cim_dense_engine_tb.sv",
        "abi2_cim_dense_engine_tb PASS",
    ),
    (
        "abi2_output_math_tb",
        ROOT / "tb/v1/unit/abi2_output_math_tb.sv",
        "abi2_output_math_tb PASS",
    ),
    (
        "abi2_postop_lane_tb",
        ROOT / "tb/v1/unit/abi2_postop_lane_tb.sv",
        "abi2_postop_lane_tb PASS",
    ),
    (
        "abi2_shared_postop_tb",
        ROOT / "tb/v1/unit/abi2_shared_postop_tb.sv",
        "abi2_shared_postop_tb PASS",
    ),
    (
        "abi2_postop_pipeline_tb",
        ROOT / "tb/v1/unit/abi2_postop_pipeline_tb.sv",
        "abi2_postop_pipeline_tb PASS",
    ),
    (
        "abi2_postop_rne_tb",
        ROOT / "tb/v1/unit/abi2_postop_rne_tb.sv",
        "abi2_postop_rne_tb PASS",
    ),
    (
        "abi2_postop_resadd_tb",
        ROOT / "tb/v1/unit/abi2_postop_resadd_tb.sv",
        "abi2_postop_resadd_tb PASS",
    ),
    (
        "abi2_postop_packet_check_tb",
        ROOT / "tb/v1/unit/abi2_postop_packet_check_tb.sv",
        "abi2_postop_packet_check_tb PASS",
    ),
    (
        "abi2_copy_engine_tb",
        ROOT / "tb/v1/unit/abi2_copy_engine_tb.sv",
        "abi2_copy_engine_tb PASS",
    ),
    (
        "abi2_descriptor_copy_e2e_tb",
        ROOT / "tb/v1/unit/abi2_descriptor_copy_e2e_tb.sv",
        "abi2_descriptor_copy_e2e_tb PASS",
    ),
    (
        "abi2_execute_fabric_tb",
        ROOT / "tb/v1/unit/abi2_execute_fabric_tb.sv",
        "abi2_execute_fabric_tb PASS",
    ),
    (
        "abi2_kws_job_controller_tb",
        ROOT / "tb/v1/unit/abi2_kws_job_controller_tb.sv",
        "abi2_kws_job_controller_tb PASS",
    ),
    (
        "abi2_kws_full69_e2e_tb",
        ROOT / "tb/v1/unit/abi2_kws_full69_e2e_tb.sv",
        "abi2_kws_full69_e2e_tb PASS",
    ),
)


# Full-network numerical signoff intentionally executes every output element
# through RTL and the Macro-CIM pin model; it needs a larger wall-time budget
# than the directed unit tests without weakening their timeout.
SIM_TIMEOUTS = {
    "abi2_kws_full69_e2e_tb": 1800,
}


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_w8a8_fixture() -> None:
    """Fail closed unless the complete pinned production fixture is present."""

    if not W8A8_FIXTURE_MANIFEST.is_file():
        raise FileNotFoundError(
            f"pinned W8A8 fixture manifest not found: {W8A8_FIXTURE_MANIFEST}"
        )

    manifest_digest = sha256_file(W8A8_FIXTURE_MANIFEST)
    if manifest_digest != W8A8_FIXTURE_MANIFEST_SHA256:
        raise ValueError(
            "pinned W8A8 fixture manifest SHA256 mismatch: "
            f"got {manifest_digest}, expected {W8A8_FIXTURE_MANIFEST_SHA256}"
        )

    with W8A8_FIXTURE_MANIFEST.open("r", encoding="utf-8") as source:
        manifest = json.load(source)
    if not isinstance(manifest, dict):
        raise ValueError("pinned W8A8 fixture manifest root is not an object")

    program = manifest.get("program")
    streams = manifest.get("streams")
    post_descriptor = (
        streams.get("post_descriptor") if isinstance(streams, dict) else None
    )
    expected_fields = (
        ("format", manifest.get("format"), "kws_npu_w8a8_rtl_fixture"),
        (
            "program.descriptor_count",
            program.get("descriptor_count") if isinstance(program, dict) else None,
            69,
        ),
        (
            "program.model_id",
            program.get("model_id") if isinstance(program, dict) else None,
            0x4B575369,
        ),
        (
            "program.program_id",
            program.get("program_id") if isinstance(program, dict) else None,
            0x4B571069,
        ),
        (
            "streams.post_descriptor.total_elements",
            post_descriptor.get("total_elements")
            if isinstance(post_descriptor, dict)
            else None,
            418588,
        ),
    )
    for field_name, actual, expected in expected_fields:
        if actual != expected:
            raise ValueError(
                f"pinned W8A8 fixture {field_name} mismatch: "
                f"got {actual!r}, expected {expected!r}"
            )

    artifacts = manifest.get("artifacts")
    if not isinstance(artifacts, list) or not artifacts:
        raise ValueError("pinned W8A8 fixture artifacts must be a non-empty list")

    fixture_root = W8A8_FIXTURE_DIR.resolve()
    seen_files: set[str] = set()
    for artifact_index, artifact in enumerate(artifacts):
        if not isinstance(artifact, dict):
            raise ValueError(f"fixture artifact {artifact_index} is not an object")
        file_name = artifact.get("file")
        if not isinstance(file_name, str) or not file_name:
            raise ValueError(f"fixture artifact {artifact_index} has no file name")
        if file_name in seen_files:
            raise ValueError(f"fixture artifact is listed more than once: {file_name}")
        seen_files.add(file_name)

        artifact_path = (W8A8_FIXTURE_DIR / file_name).resolve()
        try:
            artifact_path.relative_to(fixture_root)
        except ValueError as exc:
            raise ValueError(
                f"fixture artifact escapes fixture directory: {file_name}"
            ) from exc
        if not artifact_path.is_file():
            raise FileNotFoundError(f"fixture artifact not found: {artifact_path}")

        if "bytes" in artifact:
            expected_bytes = artifact["bytes"]
            if not isinstance(expected_bytes, int) or isinstance(expected_bytes, bool):
                raise ValueError(f"fixture artifact has invalid bytes field: {file_name}")
            actual_bytes = artifact_path.stat().st_size
            if actual_bytes != expected_bytes:
                raise ValueError(
                    f"fixture artifact byte count mismatch for {file_name}: "
                    f"got {actual_bytes}, expected {expected_bytes}"
                )

        expected_digest = artifact.get("sha256")
        if not isinstance(expected_digest, str) or not re.fullmatch(
            r"[0-9a-f]{64}", expected_digest
        ):
            raise ValueError(f"fixture artifact has invalid SHA256: {file_name}")
        actual_digest = sha256_file(artifact_path)
        if actual_digest != expected_digest:
            raise ValueError(
                f"fixture artifact SHA256 mismatch for {file_name}: "
                f"got {actual_digest}, expected {expected_digest}"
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
    ordinal = len(list(cwd.glob("*.command.json"))) + 1
    name = Path(command[0]).stem
    return run_logged(command, cwd, timeout, cwd / f"{ordinal:02d}-{name}.log")


def rtl_sources() -> list[str]:
    if not FILELIST.is_file():
        raise FileNotFoundError(f"ABI2 RTL filelist not found: {FILELIST}")
    sources: list[str] = []
    for line in FILELIST.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith("#"):
            source = (ROOT / stripped).resolve()
            if not source.is_file():
                raise FileNotFoundError(f"ABI2 RTL source not found: {source}")
            sources.append(str(source))
    return sources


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
    parser.add_argument("--compile-only", action="store_true")
    parser.add_argument(
        "--test",
        action="append",
        choices=tuple(item[0] for item in TESTS),
        help="run only the named test; repeat to select multiple tests",
    )
    args = parser.parse_args()

    selected = tuple(item for item in TESTS if args.test is None or item[0] in args.test)
    try:
        sources = rtl_sources()
    except (OSError, UnicodeError) as exc:
        print(f"[FAIL] {exc}")
        return 1

    missing = [str(tb) for _, tb, _ in selected if not tb.is_file()]
    if missing:
        print("[FAIL] missing ABI2 testbench(es): " + ", ".join(missing))
        return 1

    selected_names = {top for top, _, _ in selected}
    if selected_names & W8A8_FIXTURE_TESTS:
        try:
            verify_w8a8_fixture()
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError) as exc:
            print(f"[FAIL] pinned W8A8 fixture provenance: {exc}")
            return 1
        print(
            "[PASS] pinned W8A8 fixture provenance: "
            f"{W8A8_FIXTURE_MANIFEST_SHA256}"
        )

    xsim_bin = find_xsim_bin(args.xsim_bin)
    if xsim_bin is None:
        print("[FAIL] xvlog/xelab/xsim toolchain not found")
        return 1
    tools = {name: executable_in(xsim_bin, name) for name in ("xvlog", "xelab", "xsim")}
    if any(tool is None for tool in tools.values()):
        print(f"[FAIL] incomplete XSim toolchain in {xsim_bin}")
        return 1

    build_root = ROOT / "build" / f"abi2-rtl-regression-{uuid.uuid4().hex}"
    build_root.mkdir(parents=True)
    source_paths = [Path(path) for path in sources]
    source_paths.extend(tb for _, tb, _ in selected)
    source_paths.extend((Path(__file__), ROOT / "scripts/kws_subprocess.py"))
    source_paths.extend((ROOT / "generated/abi2").glob("*"))
    report = {
        "passed": False, "selected_tests": [top for top, _, _ in selected],
        "source_hashes": {str(path.resolve().relative_to(ROOT)): sha256_file(path)
                          for path in source_paths if path.is_file()},
        "runs": [],
    }
    print(f"[INFO] work directory: {build_root}", flush=True)
    failures: list[str] = []
    try:
        for top, testbench, marker in selected:
            work = build_root / top
            work.mkdir()
            compile_result = run(
                [
                    str(tools["xvlog"]),
                    "--sv",
                    "--include",
                    str(ROOT),
                    "--nolog",
                    *sources,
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
                report["runs"].append({"top": top, "compiled": True, "executed": False})
                continue

            try:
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
                    timeout=SIM_TIMEOUTS.get(top, 180),
                )
            except subprocess.TimeoutExpired as exc:
                print(
                    f"[FAIL] {top}: simulation timeout "
                    f"after {exc.timeout} seconds"
                )
                failures.append(top)
                report["runs"].append({"top": top, "compiled": True,
                                       "executed": True, "passed": False,
                                       "timeout": exc.timeout})
                continue
            simulator_error = re.search(
                r"(?:^|\n)(?:Error:|Fatal:|FATAL_ERROR)",
                simulate_result.stdout,
                flags=re.IGNORECASE,
            )
            if (
                simulate_result.returncode == 0
                and simulator_error is None
                and marker in simulate_result.stdout
            ):
                print(f"[PASS] {top}")
                report["runs"].append({"top": top, "compiled": True,
                                       "executed": True, "passed": True})
            else:
                print(f"[FAIL] {top}: simulation/self-check")
                print(simulate_result.stdout)
                failures.append(top)
                report["runs"].append({"top": top, "compiled": True,
                                       "executed": True, "passed": False})
    finally:
        report["passed"] = (not failures and not args.compile_only and
                            len(report["runs"]) == len(selected) and
                            all(run.get("passed") for run in report["runs"]))
        report["commands"] = [
            json.loads(path.read_text(encoding="utf-8"))
            for path in sorted(build_root.glob("*/*.command.json"))
        ]
        (build_root / "report.json").write_text(
            json.dumps(report, indent=2) + "\n", encoding="utf-8")
        if args.keep:
            print(f"[INFO] kept work directory: {build_root}")
        else:
            remove_tree(build_root)

    if failures:
        print(f"[FAIL] ABI2 RTL regression: {len(failures)} test(s) failed")
        return 1
    print(f"[PASS] ABI2 RTL regression: {len(selected)} test(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
