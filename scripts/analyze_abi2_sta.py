#!/usr/bin/env python3
"""Conservatively inspect frozen ABI2 post-synthesis FPGA timing evidence.

This does not run EDA, alter a snapshot, or certify timing closure. Incomplete
reports remain unknown; a nonnegative timing estimate still requires review.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import math
from pathlib import Path, PureWindowsPath
import re
import sys


COVERAGE_CHECKS = (
    "no_clock", "no_input_delay", "no_output_delay", "partial_input_delay",
    "partial_output_delay", "unconstrained_internal_endpoints",
)
SLACK_KEYS = ("wns_ns", "tns_ns", "whs_ns", "ths_ns", "register_wns_ns")
RESOURCE_KEYS = ("lut_primitives", "ff_primitives", "dsp_primitives",
                 "bram_primitives", "latch_primitives", "blackbox_cells")
UTILIZATION_ROWS = {"Slice LUTs": "slice_luts", "Slice Registers": "slice_registers",
                    "DSPs": "dsps", "Block RAM Tile": "block_ram_tiles"}
ALIASES = {"nfu": "abi2_nfu_engine", "postop": "abi2_shared_postop",
           "fabric": "abi2_execute_fabric", "core": "abi2_kws_core"}
CHECK_RE = re.compile(r"\bchecking\s+([a-z_]\w*)\s*\(\s*(\d+)\s*\)", re.I)
CRITICAL_RE = re.compile(r"^\s*CRITICAL WARNING:\s*(?:\[([^\]]+)\]\s*)?(.*)$", re.M)


def safe_child(root: Path, relative: str) -> Path:
    relative = relative.replace("\\", "/")
    parts = relative.split("/")
    if (Path(relative).is_absolute() or PureWindowsPath(relative).drive
            or any(part in ("", ".", "..") for part in parts)):
        raise ValueError(f"unsafe relative path: {relative!r}")
    candidate = (root / relative).resolve()
    candidate.relative_to(root.resolve())
    return candidate


def optional_text(path: Path) -> tuple[str | None, str | None]:
    try:
        return path.read_text(encoding="utf-8-sig", errors="replace"), None
    except OSError as exc:
        return None, f"{path.name}: {exc}"


def optional_json(path: Path) -> tuple[dict | None, str | None]:
    text, error = optional_text(path)
    if error:
        return None, error
    try:
        result = json.loads(text)
        if not isinstance(result, dict):
            raise ValueError("JSON root is not an object")
        return result, None
    except (ValueError, TypeError) as exc:
        return None, f"{path.name}: {exc}"


def number(value: object) -> float | None:
    try:
        numeric = float(value)
        return numeric if math.isfinite(numeric) else None
    except (TypeError, ValueError):
        return None


def count(value: object) -> int | None:
    numeric = number(value)
    return int(numeric) if numeric is not None and numeric >= 0 and numeric.is_integer() else None


def verify_snapshot(run_dir: Path, manifest: dict | None) -> dict:
    result = {"valid": None, "checked_files": 0, "problems": []}
    if manifest is None:
        result["problems"].append("manifest missing or unreadable")
        return result
    entries = manifest.get("files")
    if not isinstance(entries, list) or not entries:
        result["problems"].append("manifest files missing or empty")
        return result
    snapshot = run_dir / "snapshot"
    names = set()
    missing = False
    invalid = False
    for entry in entries:
        if not isinstance(entry, dict):
            invalid = True
            result["problems"].append("malformed manifest entry")
            continue
        name = entry.get("path")
        digest = entry.get("sha256")
        if (not isinstance(name, str) or not isinstance(digest, str)
                or not re.fullmatch(r"[0-9a-fA-F]{64}", digest)):
            invalid = True
            result["problems"].append("manifest entry lacks a valid path/SHA256")
            continue
        if name in names:
            invalid = True
            result["problems"].append(f"duplicate manifest entry: {name}")
            continue
        names.add(name)
        try:
            path = safe_child(snapshot, name)
            payload = path.read_bytes()
        except ValueError as exc:
            invalid = True
            result["problems"].append(str(exc))
            continue
        except OSError:
            missing = True
            result["problems"].append(f"snapshot file unavailable: {name}")
            continue
        result["checked_files"] += 1
        if hashlib.sha256(payload).hexdigest() != digest.lower():
            invalid = True
            result["problems"].append(f"snapshot SHA256 mismatch: {name}")
        if count(entry.get("bytes")) != len(payload):
            invalid = True
            result["problems"].append(f"snapshot size mismatch: {name}")
    # Merely validating a subset would let omitted source/constraint files evade
    # provenance checks. Include the complete frozen filelist and harness.
    required = {"rtl/v1/abi2/files.f", "scripts/check_abi2_sta.tcl",
                "constraints/abi2_100mhz_ooc.xdc"}
    text, _ = optional_text(snapshot / "rtl/v1/abi2/files.f")
    if text is not None:
        required.update(line.strip().replace("\\", "/") for line in text.splitlines()
                        if line.strip() and not line.strip().startswith(("#", "//")))
    for name in sorted(required - names):
        invalid = True
        result["problems"].append(f"required input absent from manifest: {name}")
    result["valid"] = False if invalid else None if missing else True
    return result


def parse_metrics(text: str | None) -> tuple[dict[str, str], list[str]]:
    if text is None:
        return {}, ["metrics.tsv unavailable"]
    metrics = {}
    errors = []
    for index, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#") or line == "key\tvalue":
            continue
        fields = line.split("\t", 1)
        if len(fields) != 2 or not fields[0] or fields[0] in metrics:
            errors.append(f"metrics.tsv malformed/duplicate entry at line {index}")
            continue
        metrics[fields[0]] = fields[1]
    return metrics, errors


def parse_checks(primary: str | None, fallback: str | None) -> dict:
    values = {key: None for key in COVERAGE_CHECKS}
    sources = {}
    conflicts = []
    for label, text in (("check_timing.rpt", primary), ("timing_summary.rpt", fallback)):
        if text is None:
            continue
        for match in CHECK_RE.finditer(text):
            key, value = match.group(1).lower(), int(match.group(2))
            if values.get(key) is None:
                values[key] = value
                sources[key] = label
            elif values[key] != value:
                conflicts.append(f"{key}: conflicting report values {values[key]} and {value}")
                values[key] = max(values[key], value)
    return {"counts": values, "sources": sources, "conflicts": conflicts}


def critical_warnings(text: str | None) -> list[dict[str, str]]:
    warnings = []
    if text is None:
        return warnings
    for match in CRITICAL_RE.finditer(text):
        code, message = match.group(1) or "unknown", match.group(2).strip()
        classification = "environment" if code == "Common 17-741" else "constraint_or_design"
        warnings.append({"code": code, "message": message, "classification": classification})
    return warnings


def parse_utilization(text: str | None) -> dict:
    """Keep mapped site occupancy separate from the Tcl primitive counts."""
    result = {key: None for key in UTILIZATION_ROWS.values()}
    if text is None:
        return result
    for line in text.splitlines():
        if not line.lstrip().startswith("|"):
            continue
        fields = [field.strip() for field in line.split("|")]
        if len(fields) < 4:
            continue
        label = fields[1].rstrip("*").strip()
        key = UTILIZATION_ROWS.get(label)
        if key is not None and result[key] is None:
            # Block RAM Tile can be fractional when RAMB18 uses half a tile.
            result[key] = number(fields[2].replace(",", ""))
    return result


def analyze_target(run_dir: Path, target: dict, summary: dict,
                   snapshot_valid: bool | None) -> dict:
    alias = target.get("alias")
    if alias not in ALIASES:
        return {"alias": alias, "execution_status": "incomplete", "coverage_valid": False,
                "timing_assessment": "incomplete", "problems": ["unknown/unsafe target alias"]}
    report_dir = safe_child(run_dir, f"reports/{alias}")
    texts = {}
    for name in ("metrics.tsv", "check_timing.rpt", "timing_summary.rpt", "launcher.log", "utilization.rpt"):
        texts[name], _ = optional_text(report_dir / name)
    metrics, problems = parse_metrics(texts["metrics.tsv"])
    checks = parse_checks(texts["check_timing.rpt"], texts["timing_summary.rpt"])
    warnings = critical_warnings(texts["launcher.log"])
    resource_stop, _ = optional_json(report_dir / "resource_stop.json")
    slacks = {key: number(metrics.get(key)) for key in SLACK_KEYS}
    resources = {key: count(metrics.get(key)) for key in RESOURCE_KEYS}
    requested = number(summary.get("period_ns"))
    recorded = number(metrics.get("period_ns"))
    actual = number(metrics.get("actual_clock_period_ns"))
    clock_matches = (None if requested is None or recorded is None or actual is None else
                     requested > 0 and math.isclose(actual, requested, rel_tol=0, abs_tol=1e-6)
                     and math.isclose(recorded, requested, rel_tol=0, abs_tol=1e-6))
    missing = [name for name in ("metrics.tsv", "launcher.log") if texts[name] is None]
    if texts["check_timing.rpt"] is None and texts["timing_summary.rpt"] is None:
        missing.append("check_timing.rpt or timing_summary.rpt")
    target_status = target.get("execution_status")
    if (resource_stop is not None
            and resource_stop.get("disposition") == "stopped_by_operator_to_limit_resource_contention"
            and resource_stop.get("sta_completed") is False
            and metrics.get("status") != "completed"):
        execution = "stopped_for_resources"
    elif metrics.get("status") == "failed" or target_status == "failed":
        execution = "failed"
    elif summary.get("dry_run") or target_status == "dry_run":
        execution = "dry_run"
    elif (metrics.get("status") == "completed" and target_status == "completed"
          and not missing and not problems):
        execution = "completed"
    elif target_status == "running" or summary.get("execution_status") == "running":
        execution = "running"
    else:
        execution = "incomplete"

    invalid = []
    unknown = []
    if snapshot_valid is False:
        invalid.append("snapshot integrity not valid")
    elif snapshot_valid is None:
        unknown.append("snapshot integrity unknown")
    if clock_matches is False:
        invalid.append("requested, recorded and actual clock periods do not agree")
    elif clock_matches is None:
        unknown.append("requested, recorded or actual clock period unavailable")
    for key, value in checks["counts"].items():
        if value is None:
            unknown.append(f"coverage check missing: {key}")
        elif value:
            invalid.append(f"coverage check {key} reports {value}")
    invalid.extend(checks["conflicts"])
    for key in ("blackbox_cells", "latch_primitives"):
        if resources[key] is None:
            unknown.append(f"{key} unknown")
        elif resources[key]:
            invalid.append(f"{key}={resources[key]} requires review")
    for key in ("mcp_count", "false_path_count"):
        value = count(metrics.get(key))
        if value is None:
            unknown.append(f"{key} unknown")
        elif value:
            invalid.append(f"{key}={value}: exceptions are outside this baseline's coverage")
    if any(item["classification"] == "constraint_or_design" for item in warnings):
        invalid.append("constraint/design critical warnings require review")
    if texts["launcher.log"] is None:
        unknown.append("critical-warning log unavailable")
    if metrics.get("top") != target.get("top") or target.get("top") != ALIASES[alias]:
        (unknown if metrics.get("top") is None else invalid).append("top identity missing or mismatched")
    if metrics.get("part") != summary.get("part"):
        (unknown if metrics.get("part") is None else invalid).append("target part missing or mismatched")
    unknown.extend(problems)
    unknown.extend(f"report missing: {name}" for name in missing)
    if execution != "completed":
        unknown.append(f"tool/report execution is {execution}")
    for key in SLACK_KEYS[:4]:
        if slacks[key] is None:
            unknown.append(f"required timing metric unavailable: {key}")
    coverage_valid = False if invalid else None if unknown else True
    observed_violation = any(value is not None and value < 0 for value in slacks.values())
    if execution != "completed":
        assessment = execution
    elif observed_violation:
        assessment = "post_synth_timing_violated"
    elif any(slacks[key] is None for key in SLACK_KEYS[:4]):
        assessment = "unknown_missing_timing_metrics"
    else:
        assessment = "nonnegative_requires_coverage_review"
    return {
        "alias": alias, "top": target.get("top"), "execution_status": execution,
        "timing_assessment": assessment, "coverage_valid": coverage_valid,
        "coverage_invalid_reasons": invalid, "coverage_unknown_reasons": unknown,
        "coverage_checks": checks, "critical_warnings": warnings,
        "critical_warning_log_available": texts["launcher.log"] is not None,
        "requested_period_ns": requested, "recorded_period_ns": recorded,
        "actual_clock_period_ns": actual, "clock_matches_requested": clock_matches,
        "slacks": slacks, "observed_negative_slack": observed_violation,
        "primitive_counts": resources,
        "mapped_site_utilization": parse_utilization(texts["utilization.rpt"]),
        "resource_note": "Primitive counts and utilization.rpt mapped site usage are different measures, especially LUT packing; neither is ASIC area.",
        "metrics": metrics, "missing_reports": missing,
        "resource_stop": resource_stop,
    }


def analyze(run_dir: Path) -> dict:
    run_dir = run_dir.resolve()
    manifest, manifest_error = optional_json(run_dir / "manifest.json")
    summary, summary_error = optional_json(run_dir / "summary.json")
    snapshot = verify_snapshot(run_dir, manifest)
    problems = [error for error in (manifest_error, summary_error) if error]
    summary = summary or {}
    targets = summary.get("targets", [])
    if not isinstance(targets, list):
        problems.append("summary targets is not a list")
        targets = []
    results = [analyze_target(run_dir, target, summary, snapshot["valid"])
               for target in targets if isinstance(target, dict)]
    status = summary.get("execution_status", "incomplete")
    if problems or not results:
        status = "running" if status == "running" else "incomplete"
    elif status not in ("running", "dry_run", "failed"):
        status = "completed" if all(item["execution_status"] == "completed" for item in results) else "incomplete"
    if (not problems and any(item["execution_status"] == "stopped_for_resources" for item in results)
            and all(item["execution_status"] in ("completed", "stopped_for_resources") for item in results)):
        status = "partial_stopped_for_resources"
    return {
        "format": "abi2_sta_analysis", "version": 1,
        "created_utc": datetime.now(timezone.utc).isoformat(),
        "run_dir": str(run_dir), "execution_status": status,
        "scope": "Vivado OOC post-synthesis FPGA estimate only; not ASIC or post-route signoff",
        "signoff_claimed": False, "snapshot_integrity": snapshot,
        "git": manifest.get("git") if manifest else None,
        "targets": results, "problems": problems,
        "note": "Coverage true only means these automated checks found no issue; provisional I/O budgets, warnings and physical timing still need review.",
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-dir", required=True, type=Path)
    args = parser.parse_args(argv)
    if not args.run_dir.is_dir():
        parser.error("run directory does not exist")
    try:
        result = analyze(args.run_dir)
        destination = args.run_dir.resolve() / "analysis.json"
        if destination.is_symlink():
            raise ValueError("refusing to overwrite a symlink analysis.json")
        destination.write_text(json.dumps(result, indent=2, sort_keys=True, allow_nan=False) + "\n",
                               encoding="utf-8")
        compact = {"analysis": str(destination), "execution_status": result["execution_status"],
                   "snapshot_valid": result["snapshot_integrity"]["valid"],
                   "targets": [{key: target[key] for key in
                                ("alias", "execution_status", "timing_assessment", "coverage_valid")}
                               for target in result["targets"]]}
        print(json.dumps(compact, separators=(",", ":")))
        return 0
    except (OSError, ValueError) as exc:
        print(f"ABI2 STA analysis error: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
