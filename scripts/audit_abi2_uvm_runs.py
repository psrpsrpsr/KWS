#!/usr/bin/env python3
"""Audit current-source passing UVM suites without relabeling failed parent runs.

This merges evidence selection only, never native coverage databases. Every
selected suite is rechecked against its logs and current captured source hashes.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path

from run_abi2_uvm import SIM_ERROR_RE, evaluate_uvm, expected_rejection, sha256_file

REQUIRED = ("probe", "axil", "memory", "csr")
CASE_SCOPE = {
    "probe": ["TP-ENV-01"],
    "axil": ["TP-ENV-02/AXIL"],
    "memory": ["TP-ENV-02/AXI"],
    "csr": ["TP-CSR-01/basic", "TP-CSR-02/unconfigured_only"],
}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def unchanged(entries: list[dict]) -> None:
    require(bool(entries), "empty input inventory")
    for item in entries:
        path = Path(item["path"])
        require(path.is_file(), f"missing input: {path}")
        require(path.stat().st_size == item["bytes"] and sha256_file(path) == item["sha256"],
                f"changed input: {path}")


def check_suite(report: dict, suite: dict) -> dict:
    name = suite["suite"]
    require(bool(report.get("finished_utc")) and isinstance(report.get("changed_inputs"), list),
            f"{name}: parent input-stability audit not completed")
    require(suite.get("passed") is True, f"{name}: recorded suite did not pass")
    selected_paths = {str(Path(item["path"]).resolve()).casefold()
                      for item in suite["sources"] + report["installed_library"]}
    changed_paths = {str(Path(path).resolve()).casefold() for path in report["changed_inputs"]}
    require(not selected_paths.intersection(changed_paths),
            f"{name}: selected input changed during the original run")
    unchanged(suite["sources"])
    unchanged(report["installed_library"])
    require({item["stage"] for item in suite["stages"]} >= {"compile", "elaborate"},
            f"{name}: missing compilation/elaboration")
    for stage in suite["stages"]:
        require(stage["exit_code"] == 0 and not stage["timeout"], f"{name}: failed build stage")
        build_log = Path(stage["log"]).read_text(encoding="utf-8", errors="replace")
        require(not SIM_ERROR_RE.search(build_log), f"{name}: error in build log")
    runs = []
    positives, negatives = 0, 0
    for run in suite["runs"]:
        stage = run["stage"]
        log_path = Path(stage["log"])
        log = log_path.read_text(encoding="utf-8", errors="replace")
        verdict = evaluate_uvm(log, stage["exit_code"], name, stage["timeout"])
        if run["negative"]:
            require(name in ("probe", "axil"), "unknown negative-test policy")
            checker = "CHK_PROBE_DATA" if name == "probe" else "AXIL_READ_DATA"
            accepted = expected_rejection(log, verdict, checker, stage["timeout"])
            negatives += 1
        else:
            accepted = verdict["passed"]
            positives += 1
        require(accepted and run["harness_passed"], f"{name}: log recheck failed")
        runs.append({"seed": run["seed"], "negative": run["negative"],
                     "log": str(log_path), "log_sha256": sha256_file(log_path),
                     "verdict": verdict, "harness_passed": accepted})
    require(positives > 0, f"{name}: no positive simulation")
    if name in ("probe", "axil"):
        require(negatives > 0, f"{name}: missing checker negative selftest")
    return {"suite": name, "case_scope": CASE_SCOPE[name], "passed": True,
            "positive_runs": positives, "expected_rejections": negatives,
            "sources": suite["sources"], "runs": runs}


def audit(paths: list[Path]) -> dict:
    reports = [(path.resolve(), json.loads(path.read_text(encoding="utf-8"))) for path in paths]
    accepted, rejected = {}, []
    for path, report in reports:
        require(report.get("format") == "abi2_uvm_run", f"wrong report format: {path}")
        for suite in report.get("suites", []):
            name = suite["suite"]
            if name not in REQUIRED:
                continue
            try:
                selected = check_suite(report, suite)
            except (OSError, ValueError, KeyError) as exc:
                rejected.append({"report": str(path), "suite": name, "reason": str(exc)})
                continue
            selected.update({"source_report": str(path), "source_report_sha256": sha256_file(path),
                             "parent_report_passed": report.get("passed", False)})
            accepted[name] = selected
    missing = [name for name in REQUIRED if name not in accepted]
    return {"format": "abi2_uvm_current_source_audit", "version": 1,
            "captured_utc": datetime.now(timezone.utc).isoformat(),
            "scope": "W1 foundations and basic actual-DUT CSR only; no accepted NPU job",
            "policy": "select passing unchanged suites; failed parent reports remain failed",
            "passed": not missing, "missing_suites": missing,
            "selected_suites": [accepted[name] for name in REQUIRED if name in accepted],
            "rejected_candidates": rejected,
            "audit_script_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest()}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, action="append", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    result = audit(args.report)
    # Audit output is new evidence; never overwrite an existing failure report.
    with args.output.open("x", encoding="utf-8") as stream:
        json.dump(result, stream, indent=2)
        stream.write("\n")
    print(json.dumps({"passed": result["passed"], "missing_suites": result["missing_suites"],
                      "selected": [{"suite": s["suite"], "positive": s["positive_runs"],
                                    "expected_rejections": s["expected_rejections"]}
                                   for s in result["selected_suites"]]}, indent=2))
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
