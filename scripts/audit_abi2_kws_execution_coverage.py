#!/usr/bin/env python3
"""Independently audit a completed fixed69 KWS run without modifying its report.

Usage: python -B scripts/audit_abi2_kws_execution_coverage.py BUILD/report.json
This reads retained evidence and recomputes the packed reference; it never runs
Vivado, XSim, or xcrg. The 138 execution bins remain a separate coverage scope.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "scripts"))
from run_abi2_uvm import DEFAULT_BIN, SIM_ERROR_RE, TB, evaluate_uvm, source_inventory
from run_abi2_uvm_w3 import job_evidence
from tools.abi2_kws_execution_coverage import build_manifest, inventory, parse
from tools.abi2_uvm_fixture import authenticate

SNAPSHOT = "kws_execution_snapshot"
SNAPSHOT_SUFFIXES = frozenset((".exe", ".dll", ".mem", ".rtti", ".reloc", ".svtype", ".type", ".xdbg", ".dbg"))
STAGES = ("version_xvlog", "version_xelab", "version_xsim", "compile", "elaborate", "simulate")
# Repository Python closure of runner format/version 1. Fail closed if changed.
RUNNER_HOST_FILES = (
    "generated/abi2/kws_npu_abi2.py", "scripts/run_abi2_axi_smoke.py",
    "scripts/run_abi2_kws_execution_coverage.py", "scripts/run_abi2_rtl_logits.py",
    "scripts/run_abi2_rtl_regression.py", "scripts/run_abi2_uvm.py",
    "scripts/run_abi2_uvm_w3.py", "tools/abi2_kws_execution_coverage.py",
    "tools/abi2_uvm_fixture.py", "tools/export_kws_w8a8_logits_fixture.py",
    "tools/gen_npu_image_v2.py", "tools/kws_abi2_reference.py",
)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def normalized(value):
    return json.loads(json.dumps(value))


def verify_inventory(entries, label):
    """Reject missing, changed, duplicate, malformed or zero-length artifacts."""
    require(isinstance(entries, list) and bool(entries), f"{label}: empty inventory")
    found = {}
    for row in entries:
        require(isinstance(row, dict) and set(row) == {"path", "bytes", "sha256"},
                f"{label}: malformed inventory record")
        require(isinstance(row["path"], str) and Path(row["path"]).is_absolute(),
                f"{label}: artifact path must be absolute")
        path = Path(row["path"]).resolve()
        require(path not in found, f"{label}: duplicate artifact {path}")
        require(type(row["bytes"]) is int and row["bytes"] > 0 and
                isinstance(row["sha256"], str) and re.fullmatch(r"[0-9a-f]{64}", row["sha256"]),
                f"{label}: malformed size/hash {path}")
        require(path.is_file(), f"{label}: missing artifact {path}")
        current = inventory(path)
        require(current["bytes"] == row["bytes"] and current["sha256"] == row["sha256"],
                f"{label}: size/hash changed {path}")
        found[path] = current
    return found


def verify_exact_inventory(entries, expected, label):
    actual = verify_inventory(entries, label)
    wanted = verify_inventory(expected, label + " expected")
    require(actual == wanted, f"{label}: inventory membership differs from required input closure")
    return actual


def verify_snapshot(entries, work):
    directory = (Path(work) / "xsim.dir" / SNAPSHOT).resolve()
    require(directory.is_dir(), "compiled snapshot directory missing")
    files = {p.resolve() for p in directory.iterdir()
             if p.is_file() and p.suffix.lower() in SNAPSHOT_SUFFIXES}
    captured = verify_inventory(entries, "compiled_snapshot")
    require(all(p.parent == directory and p.suffix.lower() in SNAPSHOT_SUFFIXES for p in captured),
            "compiled_snapshot: artifact outside exact snapshot directory/extension allowlist")
    require(directory / "xsimk.exe" in captured, "compiled_snapshot: missing captured xsimk.exe")
    require(set(captured) == files, "compiled_snapshot: missing or extra binary/type/memory artifacts")
    return captured


def runner_options(command):
    require(isinstance(command, list) and all(isinstance(x, str) for x in command) and bool(command),
            "runner command malformed")
    runner = Path(command[0])
    require((runner if runner.is_absolute() else ROOT / runner).resolve() ==
            (ROOT / "scripts/run_abi2_kws_execution_coverage.py").resolve(), "unexpected runner script")
    values = {"--seed": "1", "--jobs": "1", "--stage-timeout": "1800", "--xsim-bin": str(DEFAULT_BIN)}
    seen = set()
    index = 1
    while index < len(command):
        flag = command[index]
        require(flag in {*values, "--execute"} and flag not in seen,
                f"runner command: unknown or duplicate flag {flag}")
        seen.add(flag)
        if flag == "--execute":
            index += 1
        else:
            require(index + 1 < len(command), f"runner command: value missing for {flag}")
            values[flag] = command[index + 1]
            index += 2
    require("--execute" in seen, "prepared-only runner cannot supply DUT evidence")
    seed, jobs, timeout = (int(values[k]) for k in ("--seed", "--jobs", "--stage-timeout"))
    require(0 < seed < 2**31 and jobs in (1, 2) and timeout > 0, "invalid seed/jobs/timeout")
    return dict(seed=seed, jobs=jobs, timeout=timeout, tool_bin=Path(values["--xsim-bin"]).resolve())


def expected_commands(work, options, source_files):
    tool_bin = options["tool_bin"]
    paths = {name: tool_bin / (name + ".bat") for name in ("xvlog", "xelab", "xsim")}
    includes = [ROOT, TB, TB / "pkg", TB / "agents/memory", TB / "tests/memory",
                tool_bin.parent / "data/system_verilog/uvm_1.2"]
    compile_cmd = [str(paths["xvlog"]), "--sv", "--uvm_version", "1.2", "-L", "uvm"]
    for directory in includes:
        compile_cmd += ["--include", str(directory)]
    compile_cmd += [str(path) for path in source_files]
    elaborate_cmd = [str(paths["xelab"]), "abi2_uvm_exception_top", "abi2_kws_execution_coverage_top",
                     "--snapshot", SNAPSHOT, "--timescale", "1ns/1ps", "--uvm_version", "1.2", "-L", "uvm", "--mt", "off"]
    simulate_cmd = [str(paths["xsim"]), SNAPSHOT, "--R", "--onerror", "quit", "--onfinish", "quit",
                    "--nosignalhandlers", "--sv_seed", str(options["seed"]), "--cov_db_dir",
                    (work / "native_coverage").as_posix(), "--cov_db_name", "observed"]
    for value in (f"ABI2_FIXTURE_DIR={(work / 'assets').as_posix()}", f"ABI2_W3_JOBS={options['jobs']}",
                  "UVM_TESTNAME=abi2_uvm_w3_test",
                  f"ABI2_KWS_EXEC_MAP={(work / 'execution_map/execution_map.mem').as_posix()}"):
        simulate_cmd += ["--testplusarg", f'"{value}"']
    commands = {"compile": compile_cmd, "elaborate": elaborate_cmd, "simulate": simulate_cmd}
    commands.update({"version_" + name: [str(path), "--version"] for name, path in paths.items()})
    return commands, includes, paths


def verify_stages(report, work, options, commands):
    require(report.get("seed") == options["seed"] and type(report.get("seed")) is int and
            report.get("jobs") == options["jobs"] and type(report.get("jobs")) is int,
            "report seed/jobs differ from runner command")
    require(report.get("planned_commands") == {k: commands[k] for k in ("compile", "elaborate", "simulate")},
            "planned commands differ from exact required source/seed/jobs/tool options")
    stages = report.get("stages")
    require(isinstance(stages, list) and [s.get("stage") for s in stages] == list(STAGES),
            "missing, duplicate or reordered execution stages")
    logs = {}
    for stage in stages:
        name = stage["stage"]
        require(stage.get("command") == commands[name], f"{name}: executed command differs from plan")
        require(Path(stage["cwd"]).resolve() == work and Path(stage["log"]).resolve() == work / (name + ".log"),
                f"{name}: wrong cwd/log identity")
        allowed = (0, 1) if name == "version_xsim" else (0,)
        require(type(stage.get("exit_code")) is int and stage["exit_code"] in allowed and
                stage.get("timeout") is False and stage.get("timeout_seconds") == options["timeout"],
                f"{name}: unsuccessful or inconsistent process outcome")
        require(isinstance(stage.get("elapsed_seconds"), (int, float)) and stage["elapsed_seconds"] >= 0,
                f"{name}: invalid duration")
        logpath = work / (name + ".log")
        require(logpath.is_file() and logpath.stat().st_size > 0, f"{name}: missing/empty log")
        text = logpath.read_text(encoding="utf-8", errors="replace")
        require(not SIM_ERROR_RE.search(text), f"{name}: tool error in raw log")
        if name.startswith("version_"):
            require(re.search(r"\bv2021\.1\b", text), f"{name}: unsupported/unverified tool version")
        logs[name] = text
    return logs


def audit(report_path):
    report_path = Path(report_path).resolve()
    original_report = inventory(report_path)
    report = json.loads(report_path.read_text(encoding="utf-8-sig"))
    work = report_path.parent
    require(report.get("format") == "abi2_kws_execution_run" and report.get("version") == 1,
            "unsupported run report schema")
    require(report.get("passed") is True and report.get("prepared") is True and report.get("workers") == 1,
            "run must be completed, prepared and passing with one worker")
    require(not report.get("failure") and report.get("changed_inputs") == [], "run retained a failure/changed input")
    require(datetime.fromisoformat(report["finished_utc"]) > datetime.fromisoformat(report["started_utc"]),
            "invalid execution timestamps")
    sources = verify_inventory(report.get("sources"), "sources")
    installed = verify_inventory(report.get("installed_inputs"), "installed_inputs")
    snapshots = verify_snapshot(report.get("compiled_snapshot"), work)
    options = runner_options(report.get("command"))
    filelist = TB / "w3/exception_files.f"
    source_files = [ROOT / line.strip() for line in filelist.read_text().splitlines()
                    if line.strip() and not line.strip().startswith("#")]
    source_files += [TB / "execution/abi2_kws_execution_observer.sv", TB / "execution/abi2_kws_execution_coverage_top.sv"]
    commands, includes, paths = expected_commands(work, options, source_files)
    logs = verify_stages(report, work, options, commands)
    baseline = ROOT / "docs/verification/abi2_verification_baseline_recovery_final.json"
    baseline_files = json.loads(baseline.read_text(encoding="utf-8-sig"))["files"]
    for row in baseline_files:
        require(inventory(ROOT / row["path"])["sha256"] == row["sha256"], "production baseline changed: " + row["path"])
    manifest_path = work / "execution_map/execution_manifest.json"
    map_path = work / "execution_map/execution_map.mem"
    for key, path in (("execution_manifest", manifest_path), ("execution_check_map", map_path)):
        checked = verify_inventory([report[key]], key)
        require(set(checked) == {path} and checked[path] == sources.get(path), f"{key}: not bound to captured sources")
    manifest = build_manifest()
    require(json.loads(manifest_path.read_text(encoding="utf-8-sig")) == normalized(manifest),
            "manifest differs from independently decoded authenticated ABI/image/fixture")
    require(map_path.read_text(encoding="ascii") == "".join(e["check_word"] + "\n" for e in manifest["entries"]),
            "execution map differs from independently decoded manifest")
    assets, metadata, fixture = authenticate()
    require(normalized(fixture) == report.get("fixture"), "recomputed packed-reference fixture evidence differs")
    asset_dir = work / "assets"
    require({p.name for p in asset_dir.iterdir() if p.is_file()} == {*assets, "metadata.mem"}, "fixture asset file set differs")
    for name, payload in assets.items():
        require((asset_dir / name).read_text(encoding="ascii") == "".join(f"{b:02x}\n" for b in payload),
                "published fixture differs from fresh packed reference: " + name)
    require((asset_dir / "metadata.mem").read_text(encoding="ascii") == "".join(f"{v:08x}\n" for v in metadata),
            "published fixture metadata differs")
    expected_sources = source_inventory(source_files + [filelist, baseline,
        *[ROOT / p for p in RUNNER_HOST_FILES], manifest_path, map_path, *asset_dir.glob("*.mem"),
        *[Path(e["path"]) for e in manifest["sources"] + fixture["inputs"]],
        *[ROOT / e["path"] for e in baseline_files]], includes)
    verify_exact_inventory(report["sources"], expected_sources, "sources closure")
    tool_bin = options["tool_bin"]
    uvm = tool_bin.parent / "data/system_verilog/uvm_1.2"
    lib = tool_bin.parent / "data/xsim/system_verilog/uvm"
    expected_installed = source_inventory([p for p in [*paths.values(), *uvm.glob("*"), *lib.glob("*"),
        tool_bin.parent / "data/xsim/xsim.ini"] if p.is_file()], includes)
    verify_exact_inventory(report["installed_inputs"], expected_installed, "installed closure")
    raw = verify_inventory([report["raw_log"]], "raw_log")
    require(set(raw) == {work / "simulate.log"}, "raw log is not the executed simulation log")
    db = verify_inventory([report["coverage_database"]], "coverage_database")
    db_path = work / "native_coverage/xsim.covdb/observed/xsim.covinfo"
    require(set(db) == {db_path}, "wrong native coverage database")
    native_files = {p.resolve() for p in (work / "native_coverage").rglob("*") if p.is_file()}
    require(native_files == set(db), "native database file set differs from captured database")
    simulation = logs["simulate"]
    verdict = evaluate_uvm(simulation, 0, "w3", False)
    evidence = job_evidence(simulation, options["jobs"])
    coverage = normalized(parse(simulation, manifest, options["jobs"]))
    require(verdict == report.get("uvm_verdict") and verdict["passed"], "recomputed UVM verdict differs or fails")
    require(evidence is True and report.get("independent_scoreboard_evidence") is True,
            "complete numerical/job evidence missing")
    require(coverage == report.get("execution_coverage"), "raw-log coverage replay differs from saved result")
    require(coverage["hit"] == coverage["total"] == 138 and coverage["successful_jobs"] == options["jobs"] and
            coverage["cancelled_jobs"] == 0 and coverage["event_counts"] == [options["jobs"]] * 138,
            "W3 execution must contain exactly the planned complete jobs and no cancelled partial-job hits")
    # Detect changes during audit as well as changes since compilation.
    for label in ("sources", "installed_inputs", "compiled_snapshot"):
        verify_inventory(report[label], label + " final")
    verify_snapshot(report["compiled_snapshot"], work)
    verify_inventory([report["raw_log"], report["coverage_database"]], "run artifacts final")
    require(inventory(report_path) == original_report, "original report changed during independent audit")
    groups = {"sources": list(sources.values()), "installed_inputs": list(installed.values()),
              "compiled_snapshot": list(snapshots.values()), "native_database": list(db.values()),
              "stage_logs": [inventory(work / (name + ".log")) for name in STAGES]}
    collection_hashes = {key: hashlib.sha256(json.dumps(sorted(rows, key=lambda x: x["path"]),
        sort_keys=True, separators=(",", ":")).encode()).hexdigest() for key, rows in groups.items()}
    return dict(format="abi2_kws_execution_independent_audit", version=1, passed=True,
        audited_utc=datetime.now(timezone.utc).isoformat(), report=str(report_path), report_sha256=original_report["sha256"],
        original_report=original_report, auditor=inventory(Path(__file__)), scope=report["scope"],
        seed=options["seed"], jobs=options["jobs"], simulator="Vivado XSim 2021.1 / UVM 1.2",
        coverage=dict(total=138, hit=138, percent=coverage["percent"], native_percent=coverage["native_percent"],
                      successful_jobs=coverage["successful_jobs"], cancelled_jobs=0,
                      completed_jobs=coverage["completed_jobs"], network_boundary_labels=len(coverage["network_boundaries"])),
        uvm_verdict=verdict, independent_scoreboard_evidence=evidence, packed_reference_recomputed=True,
        execution_manifest=report["execution_manifest"], execution_check_map=report["execution_check_map"],
        raw_log=report["raw_log"], coverage_database=report["coverage_database"],
        inventory_counts={key: len(rows) for key, rows in groups.items()}, inventory_collection_sha256=collection_hashes,
        stage_logs=groups["stage_logs"], snapshot_suffix_allowlist=sorted(SNAPSHOT_SUFFIXES),
        checks=["exact source/include/fixture and installed-input inventory closure", "all captured sizes/SHA256 unchanged",
                "exact post-elaboration snapshot membership/SHA256 unchanged including xsimk.exe",
                "exact runner/planned/executed commands, seed/jobs, version and stage outcomes",
                "authenticated ABI/image/fixture manifest/map independently regenerated",
                "packed numerical reference rerun; published assets compared",
                "raw-log parse/evaluate_uvm/job_evidence exactly reproduced", "native database identity/membership/hash"],
        limits=["138 fixed69 accept/retire bins are separate from the 129 control/recovery bins and full NPU plan",
                "17 layer labels are retirement projections, not intermediate-tensor numerical comparisons",
                "Native percentage is simulator sampler evidence; opaque database is retained, not reinterpreted by xcrg",
                "Installed inventory covers runner-captured launchers/UVM library/config; not every Vivado executable",
                "Hashes bind retained artifacts; they are not a signed execution attestation"])


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("report", type=Path)
    ap.add_argument("--output", type=Path)
    args = ap.parse_args(argv)
    report = args.report.resolve()
    output = (args.output or report.parent / "independent_execution_audit.json").resolve()
    require(output != report, "audit output must not overwrite the original report")
    require(output.suffix.lower() == ".json", "audit output must be a JSON file")
    if output.exists():
        previous = json.loads(output.read_text(encoding="utf-8-sig"))
        require(previous.get("format") == "abi2_kws_execution_independent_audit" and
                previous.get("report") == str(report), "refusing to overwrite any file except this report's prior independent audit")
    try:
        result = audit(report)
    except Exception as exc:
        result = dict(format="abi2_kws_execution_independent_audit", version=1, passed=False,
                      audited_utc=datetime.now(timezone.utc).isoformat(), report=str(report),
                      report_sha256=inventory(report)["sha256"] if report.is_file() else None,
                      auditor=inventory(Path(__file__)), error=f"{type(exc).__name__}: {exc}")
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"passed": result["passed"], "report": str(report), "audit": str(output),
                      "error": result.get("error")}), flush=True)
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
