#!/usr/bin/env python3
"""Isolated, fail-closed ABI2 SV UVM 1.2 bring-up on XSim 2021.1.

This runner verifies the environment, not a complete NPU task. Each invocation
retains a unique build directory and manifest; no production sources are edited.
Snapshots are compiled once per suite and reused for seed/negative variants.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
TB = ROOT / "tb/v1/abi2_uvm"
DEFAULT_BIN = Path("E:/vivado2021.1/Vivado/2021.1/bin")
RESULT_RE = re.compile(r"ABI2_UVM_RESULT\s+suite=(\w+)\s+checks=(\d+)\s+observed=(\d+)\s+pending=(\d+)")
SIM_ERROR_RE = re.compile(r"^(?:ERROR:|Error:|Fatal:|FATAL_ERROR|ERROR\s+\[)", re.M)


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def uvm_counts(log: str) -> dict[str, int | None]:
    result: dict[str, int | None] = {}
    for severity in ("ERROR", "FATAL"):
        values = re.findall(rf"^\s*UVM_{severity}\s*:\s*(\d+)\s*$", log, re.M)
        result[severity.lower()] = int(values[-1]) if values else None
    return result


def evaluate_uvm(log: str, returncode: int | None, suite: str, timed_out: bool = False) -> dict:
    """Never treat exit code or an isolated PASS string as sufficient evidence."""
    counts = uvm_counts(log)
    markers = [match for match in RESULT_RE.finditer(log) if match[1] == suite]
    reasons = []
    if timed_out:
        reasons.append("timeout")
    if returncode != 0:
        reasons.append(f"simulator_exit={returncode}")
    if counts != {"error": 0, "fatal": 0}:
        reasons.append("missing_or_nonzero_UVM_summary")
    # Also detect an emitted report even if a damaged/suppressed summary says 0.
    if re.search(r"^\s*UVM_(?:ERROR|FATAL)\s+(?!:)", log, re.M):
        reasons.append("UVM_error_or_fatal_report")
    if SIM_ERROR_RE.search(log):
        reasons.append("simulator_error")
    result = None
    if len(markers) != 1:
        reasons.append("missing_or_duplicate_result")
    else:
        match = markers[0]
        result = {"checks": int(match[2]), "observed": int(match[3]), "pending": int(match[4])}
        if result["checks"] == 0 or result["observed"] == 0 or result["pending"] != 0:
            reasons.append("vacuous_or_pending")
    return {"passed": not reasons, "verdict_exit_code": int(bool(reasons)),
            "reasons": reasons, "uvm": counts, "counts": result}


def expected_rejection(log: str, verdict: dict, checker: str, timed_out: bool = False) -> bool:
    """A checker self-test must fail for exactly its designated UVM checker."""
    reports = re.findall(r"^\s*UVM_(?:ERROR|FATAL)\s+.*?\[([^\]]+)\]", log, re.M)
    allowed_reasons = {"missing_or_nonzero_UVM_summary", "UVM_error_or_fatal_report"}
    return (not timed_out and not verdict["passed"] and reports == [checker]
            and set(verdict["reasons"]) == allowed_reasons
            and verdict["uvm"] == {"error": 1, "fatal": 0}
            and verdict["counts"] is not None
            and verdict["counts"]["checks"] > 0
            and verdict["counts"]["observed"] > 0
            and verdict["counts"]["pending"] == 0
            and not SIM_ERROR_RE.search(log))


def source_inventory(sources: list[Path], include_dirs: list[Path]) -> list[dict]:
    pending = list(sources)
    seen: set[Path] = set()
    while pending:
        path = pending.pop().resolve()
        if path in seen:
            continue
        if not path.is_file():
            raise FileNotFoundError(path)
        seen.add(path)
        if path.suffix.lower() in (".sv", ".svh", ".v", ".vh"):
            for name in re.findall(r'^\s*`include\s+"([^\"]+)"', path.read_text(encoding="utf-8", errors="replace"), re.M):
                candidates = [path.parent / name, *(directory / name for directory in include_dirs)]
                resolved = {candidate.resolve() for candidate in candidates if candidate.is_file()}
                if not resolved:
                    raise FileNotFoundError(f"include {name} from {path}")
                if len(resolved) != 1:
                    raise ValueError(f"ambiguous include search for {name} from {path}: {resolved}")
                pending.append(resolved.pop())
    return [{"path": str(path), "bytes": path.stat().st_size, "sha256": sha256_file(path)}
            for path in sorted(seen)]


def run_stage(command: list[str], work: Path, label: str, timeout: int) -> tuple[dict, str]:
    start = time.monotonic()
    log_path = work / f"{label}.log"
    print(f"[RUN] {label}: {subprocess.list2cmdline(command)}", flush=True)
    with log_path.open("w", encoding="utf-8") as log_file:
        proc = subprocess.Popen(command, cwd=work, stdout=log_file, stderr=subprocess.STDOUT,
                                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        timed_out = False
        try:
            proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            # Terminate only this invocation's exact process tree, never global xsim.
            if os.name == "nt":
                subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30,
                               creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0), check=False)
            else:
                proc.kill()
            proc.wait(timeout=30)
    log = log_path.read_text(encoding="utf-8", errors="replace")
    record = {"stage": label, "command": command, "cwd": str(work), "log": str(log_path),
              "exit_code": proc.returncode, "timeout": timed_out, "timeout_seconds": timeout,
              "elapsed_seconds": round(time.monotonic()-start, 3)}
    print(f"[DONE] {label}: exit={proc.returncode} timeout={timed_out}", flush=True)
    return record, log


def suite_spec(suite: str) -> tuple[str, list[Path]]:
    if suite == "probe":
        return "abi2_uvm_probe_tb", [TB / "probe/abi2_uvm_probe.sv"]
    # Agent-level manifests use repository-relative lines, ordered for packages.
    filelist = TB / f"{suite}/files.f"
    if not filelist.is_file():
        raise FileNotFoundError(f"suite not yet implemented: {filelist}")
    sources = [ROOT / line.strip() for line in filelist.read_text().splitlines()
               if line.strip() and not line.strip().startswith("#")]
    return ("abi2_uvm_csr_top" if suite == "csr" else f"abi2_uvm_{suite}_selftest_top"), sources


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", action="append", choices=("probe", "axil", "memory", "csr"))
    parser.add_argument("--seed", action="append", type=int)
    parser.add_argument("--xsim-bin", type=Path, default=DEFAULT_BIN)
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument("--stage-timeout", type=int, default=240)
    args = parser.parse_args()
    if args.stage_timeout <= 0 or any(seed < 0 for seed in (args.seed or [])):
        parser.error("timeout must be positive and seeds nonnegative")
    suites = list(dict.fromkeys(args.suite or ["probe"]))
    seeds = list(dict.fromkeys(args.seed or [1]))
    root = args.output_dir or (ROOT / "build" / f"abi2-uvm-w1-{datetime.now().strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:8]}")
    root = root.resolve()
    root.mkdir(parents=True, exist_ok=False)
    report = {"format": "abi2_uvm_run", "version": 1, "started_utc": datetime.now(timezone.utc).isoformat(),
              "scope": "environment_selftests_and_optional_DUT_CSR_controlplane_not_full_NPU", "uvm_target": "1.2", "suites": [],
              "tool_stages": [], "passed": False, "build_root": str(root), "seeds": seeds,
              "runner_command": sys.argv, "python": sys.version}
    report_path = root / "report.json"
    def save() -> None:
        report_path.write_text(json.dumps(report, indent=2)+"\n", encoding="utf-8")
    print(f"[INFO] retained isolated build directory: {root}", flush=True)
    try:
        tool_bin = args.xsim_bin.resolve()
        tools = {tool: tool_bin / f"{tool}.bat" for tool in ("xvlog", "xelab", "xsim")}
        for tool, path in tools.items():
            if not path.is_file():
                raise FileNotFoundError(path)
            record, log = run_stage([str(path), "--version"], root, f"version_{tool}", 30)
            report["tool_stages"].append(record)
            # This installed xsim --version prints its version but returns 1;
            # permit that only for this read-only version command, never a run.
            version_codes = (0, 1) if tool == "xsim" else (0,)
            if record["exit_code"] not in version_codes or record["timeout"] or "v2021.1" not in log or SIM_ERROR_RE.search(log):
                raise RuntimeError(f"{tool} is not verified XSim 2021.1")
        uvm_dir = tool_bin.parent / "data/system_verilog/uvm_1.2"
        uvm_lib = tool_bin.parent / "data/xsim/system_verilog/uvm"
        include_dirs = [ROOT, TB, TB / "pkg", TB / "agents/memory", TB / "tests/memory", uvm_dir]
        installed_inputs = [*tools.values(), *uvm_dir.glob("*"), *uvm_lib.glob("*"),
                            tool_bin.parent / "data/xsim/xsim.ini"]
        report["installed_library"] = source_inventory([p for p in installed_inputs if p.is_file()], include_dirs)
        all_ok = True
        for suite in suites:
            top, sources = suite_spec(suite)
            work = root / suite
            work.mkdir()
            manifest = sources + [Path(__file__)]
            filelist = TB / f"{suite}/files.f"
            if filelist.is_file():
                manifest.append(filelist)
            case = {"suite": suite, "top": top, "sources": source_inventory(manifest, include_dirs),
                    "stages": [], "runs": [], "passed": False}
            report["suites"].append(case)
            snapshot = f"abi2_{suite}_snapshot"
            compile_cmd = [str(tools["xvlog"]), "--sv", "--uvm_version", "1.2", "-L", "uvm"]
            for directory in include_dirs:
                compile_cmd.extend(["--include", str(directory)])
            compile_cmd += [str(path.resolve()) for path in sources]
            elaboration_cmd = [str(tools["xelab"]), top, "--snapshot", snapshot, "--timescale", "1ns/1ps",
                               "--uvm_version", "1.2", "-L", "uvm", "--mt", "off"]
            built = True
            for label, cmd in (("compile", compile_cmd), ("elaborate", elaboration_cmd)):
                stage, log = run_stage(cmd, work, label, args.stage_timeout)
                case["stages"].append(stage)
                if stage["exit_code"] != 0 or stage["timeout"]:
                    case["failure"] = label
                    print(log[-4000:], flush=True)
                    built = False
                    break
            if not built:
                all_ok = False
                save()
                continue
            runs_ok = True
            variants = [(seed, False) for seed in seeds]
            if suite in ("probe", "axil"):
                variants.append((seeds[0], True))
            for seed, negative in variants:
                label = f"run_seed_{seed}" + ("_negative" if negative else "")
                cmd = [str(tools["xsim"]), snapshot, "--R", "--onerror", "quit", "--onfinish", "quit",
                       "--nosignalhandlers", "--sv_seed", str(seed)]
                if negative:
                    cmd += ["--testplusarg", "ABI2_AXIL_NEGATIVE" if suite == "axil" else "ABI2_INJECT_BAD"]
                stage, log = run_stage(cmd, work, label, args.stage_timeout)
                verdict = evaluate_uvm(log, stage["exit_code"], suite, stage["timeout"])
                checker = "AXIL_READ_DATA" if suite == "axil" else "CHK_PROBE_DATA"
                accepted = expected_rejection(log, verdict, checker, stage["timeout"]) if negative else verdict["passed"]
                case["runs"].append({"seed": seed, "negative": negative, "stage": stage,
                                     "verdict": verdict, "harness_passed": accepted})
                print(f"[{'PASS' if accepted else 'FAIL'}] {suite} seed={seed} negative={negative}: {verdict}", flush=True)
                if not accepted:
                    print(log[-4000:], flush=True)
                runs_ok &= accepted
                save()
            case["passed"] = runs_ok
            all_ok &= runs_ok
        # Capabilities are independent of UVM compilation and separately evidenced.
        if "probe" in suites:
            report["capabilities"] = []
            for capability, stem in (("sva", "sva"), ("covergroup", "coverage")):
                work = root / f"capability_{capability}"
                work.mkdir()
                source = TB / f"probe/abi2_{stem}_probe.sv"
                top = f"abi2_{stem}_probe_tb"
                cap = {"capability": capability, "sources": source_inventory([source], include_dirs),
                       "stages": [], "runs": [], "passed": False}
                report["capabilities"].append(cap)
                built = True
                for label, cmd in (("compile", [str(tools["xvlog"]), "--sv", str(source)]),
                                   ("elaborate", [str(tools["xelab"]), top, "--snapshot", top, "--mt", "off", "--timescale", "1ns/1ps"])):
                    stage, log = run_stage(cmd, work, label, args.stage_timeout)
                    cap["stages"].append(stage)
                    if stage["exit_code"] or stage["timeout"]:
                        cap["failure"] = label
                        cap["tool_output_tail"] = log[-4000:]
                        built = False
                        break
                if built:
                    cap_ok = True
                    for negative in ([False, True] if capability == "sva" else [False]):
                        cmd = [str(tools["xsim"]), top, "--R", "--onerror", "quit", "--onfinish", "quit", "--nosignalhandlers"]
                        if negative:
                            cmd += ["--testplusarg", "ABI2_INJECT_BAD"]
                        stage, log = run_stage(cmd, work, "run_negative" if negative else "run_positive", args.stage_timeout)
                        if negative:
                            witness = re.search(r"ABI2_SVA_NEGATIVE_WITNESS antecedents=(\d+)", log)
                            errors = [line for line in log.splitlines() if SIM_ERROR_RE.match(line)]
                            accepted = (not stage["timeout"] and bool(witness) and int(witness[1]) > 0
                                        and bool(errors) and all("CHK_PROBE_SVA_STABLE" in line for line in errors))
                        else:
                            marker = re.search(rf"ABI2_CAPABILITY_RESULT capability={capability} checks=(\d+)", log)
                            accepted = (not stage["timeout"] and stage["exit_code"] == 0
                                        and not SIM_ERROR_RE.search(log) and bool(marker) and int(marker[1]) > 0)
                        cap["runs"].append({"negative": negative, "stage": stage, "harness_passed": accepted})
                        cap_ok &= accepted
                    cap["passed"] = cap_ok
                    if not cap_ok:
                        all_ok = False
                    if capability == "covergroup":
                        cap["coverage_database"] = [
                            {"path": str(path), "bytes": path.stat().st_size, "sha256": sha256_file(path)}
                            for path in work.glob("xsim.covdb/**/*") if path.is_file()]
                        cap["database_export_available"] = bool(cap["coverage_database"])
                # Unavailable optional capability is reported, never invented or hidden.
                cap["fallback"] = None if cap["passed"] else "explicit procedural checker/event counters required; no claimed metric"
                cap["status"] = "measured" if cap["passed"] else ("runtime_failed" if built else "compile_or_elaboration_failed")
                print(f"[CAPABILITY] {capability}: {'measured' if cap['passed'] else 'unavailable_or_failed'}", flush=True)
                save()
        report["passed"] = bool(all_ok and report["suites"])
        # Every captured source must remain stable through compilation/run.
        captured = [entry for case in report["suites"] for entry in case["sources"]]
        captured += [entry for cap in report.get("capabilities", []) for entry in cap["sources"]]
        captured += report["installed_library"]
        report["changed_inputs"] = [entry["path"] for entry in captured if sha256_file(Path(entry["path"])) != entry["sha256"]]
        if report["changed_inputs"]:
            report["passed"] = False
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
        report["failure"] = f"{type(exc).__name__}: {exc}"
        print(f"[FAIL] {report['failure']}", flush=True)
    finally:
        report["finished_utc"] = datetime.now(timezone.utc).isoformat()
        save()
    print(f"[{'PASS' if report['passed'] else 'FAIL'}] report: {report_path}", flush=True)
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
