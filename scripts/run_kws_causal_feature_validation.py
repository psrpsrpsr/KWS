#!/usr/bin/env python3
"""Explicit-asset causal feature-domain G3/G4 campaign; excludes FE/PCM/accuracy.

No canonical assets are inferred from legacy default paths. G3 generates the
continuous oracle/column fixtures; G4 runs each XSim sequentially and audits
real comparisons, including two checker-corruption negatives. Dry-run records
commands only and can never produce an acceptance PASS.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import subprocess
import sys
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from scripts.run_kws_stream_rtl import validate_schedule_selection
from scripts.run_kws_stream_validation import audit_rtl_report, record_file
from scripts.kws_subprocess import run_logged, freeze_files, tree_hashes
from tools.kws_stream_common import CAUSAL_PROFILE, read_json, require, sha256
from tools import w8a8_bundle_reader
from tools.lower_kws_w8a8 import canonical_json_bytes as lowering_bytes


def save(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True)+"\n", encoding="utf-8")


def plan(args):
    stream = args.stream_dir
    common = ["--bundle", args.bundle, "--image", args.image, "--manifest", args.manifest]
    steps = []
    def add(stage, name, argv, expected_failure=None):
        if stage in args.stage:
            steps.append(dict(stage=stage, name=name,
                command=[sys.executable, *map(str, argv)], expected_failure=expected_failure))
    add("G3", "schedule", ["-m", "tools.compile_kws_stream_schedule", *common,
        "--lowering", args.lowering, "--out-dir", stream, "--profile", CAUSAL_PROFILE])
    add("G3", "independent_continuous_fixture", ["-m", "tools.kws_stream_fixture",
        *common, "--schedule", stream/"stream_schedule.json",
        "--out-dir", stream/"fixture", "--session-frames", "360,173"])
    add("G3", "model_banks", ["-m", "tools.kws_stream_assets", "model",
        "--source", args.model_fixture, "--image", args.image, "--manifest", args.manifest,
        "--out-dir", stream/"model"])
    add("G3", "column_fixtures", ["-m", "tools.kws_stream_assets", "columns",
        "--fixture", stream/"fixture"])
    def rtl(name, filelist, tops, extra=(), failure=None):
        argv = ["scripts/run_kws_stream_rtl.py", "--filelist", filelist,
            "--fixture", stream, "--schedule-include", stream/"kws_stream_schedule_rom.svh",
            "--seed", args.seed, "--timeout", args.rtl_timeout, "--xsim-bin", args.xsim_bin]
        for top in tops:
            argv += ["--top", top]
        for value in extra:
            argv += ["--plusarg", value]
        add("G4", name, argv, failure)
    rtl("engines", "tb/v1/stream/engine_files.f", ["abi2_stream_nfu_tb", "abi2_stream_cim_tb"])
    rtl("state_store", "tb/v1/stream/state_store_files.f", ["kws_stream_state_store_tb"])
    rtl("control", "tb/v1/stream/ctrl_files.f", ["kws_stream_ctrl_tb"])
    rtl("feature_network", "tb/v1/stream/full_files.f", ["kws_npu_stream_tb"], ["MODE=0"])
    rtl("negative_column", "tb/v1/stream/full_files.f", ["kws_npu_stream_tb"],
        ["MODE=1", "BAD_EXPECT=1"], "COLUMN mismatch")
    rtl("negative_pre_lut", "tb/v1/stream/full_files.f", ["kws_npu_stream_tb"],
        ["MODE=1", "BAD_PRE_LUT=1"], "PRE_LUT mismatch")
    return steps


def authenticate_source_inputs(args, source):
    """Check declared source paths even when G3 generation is intentionally skipped."""
    bundle = w8a8_bundle_reader.load_bundle(args.bundle)
    require(bundle.manifest["bundle_sha256"] == source["canonical_bundle_sha256"] and
            sha256((args.bundle/"manifest.json").read_bytes()) == source["canonical_manifest_sha256"],
            "explicit bundle differs from schedule source")
    require(sha256(lowering_bytes(read_json(args.lowering), pretty=False)) ==
            source["lowering_ir_sha256"],
            "explicit lowering differs from schedule source")
    raw = (args.model_fixture/"fixture_manifest.json").read_bytes()
    recorded = (args.model_fixture/"fixture_manifest.sha256").read_text(encoding="ascii").split()
    digest = sha256(raw)
    require(recorded and recorded[0] == digest, "explicit model fixture manifest hash mismatch")
    fixture = read_json(args.model_fixture/"fixture_manifest.json")
    require(fixture["sources"]["model_image"]["sha256"] == source["image_sha256"] and
            fixture["sources"]["image_manifest"]["sha256"] == source["image_manifest_sha256"],
            "explicit model fixture differs from schedule image")
    return digest


def authenticate_assets(args):
    stream = args.stream_dir
    selected = stream/"kws_stream_schedule_rom.svh"
    selection = validate_schedule_selection(stream, selected)
    require(selection and selection["profile"] == CAUSAL_PROFILE, "causal profile required")
    schedule = read_json(stream/"stream_schedule.json")
    require(schedule["source"]["image_sha256"] == sha256(args.image.read_bytes()) and
            schedule["source"]["image_manifest_sha256"] == sha256(args.manifest.read_bytes()),
            "explicit image/manifest differs from schedule")
    source_fixture_digest = authenticate_source_inputs(args, schedule["source"])
    banks = read_json(stream/"model/model_manifest.json")
    require(banks["source_fixture_manifest_sha256"] == source_fixture_digest,
            "stream model banks were generated from a different explicit model fixture")
    for name, item in banks["files"].items():
        data = (stream/"model"/name).read_bytes()
        require(len(data) == item["bytes"] and sha256(data) == item["sha256"],
                "model bank fixture hash mismatch: "+name)
    fixture = read_json(stream/"fixture/fixture_manifest.json")
    require(fixture["status"] == "PASS" and fixture["schedule_sha256"] == schedule["schedule_sha256"] and
            fixture["source"] == schedule["source"], "continuous fixture identity/status mismatch")
    require(len(fixture["sessions"]) == 2, "feature bench requires two sessions")
    for number, session in enumerate(fixture["sessions"]):
        comparison = session["comparison"]
        frames = session["terminal"]["committed_frames"]
        require(session["session_id"] == number and frames == (360, 173)[number],
                "campaign requires sessions 360,173 for multi-wrap and restart")
        require(comparison["status"] == "PASS" and comparison["differences"] == 0 and
                comparison["pre_lut_values"] > 0 and comparison["descriptor_values"] > 0 and
                session["terminal"]["decisions"] == max(0,frames-100),
                "vacuous/incorrect independent comparison")
        for name, item in session["files"].items():
            data = (stream/"fixture"/name).read_bytes()
            require(len(data) == item["bytes"] and sha256(data) == item["sha256"],
                    "continuous fixture hash mismatch: "+name)
        columns = read_json(stream/f"fixture/session{number}/column_manifest.json")
        require(columns["schedule_sha256"] == schedule["schedule_sha256"],
                "column fixture schedule mismatch")
        for name, item in columns["files"].items():
            data = (stream/f"fixture/session{number}"/name).read_bytes()
            require(len(data) == item["bytes"] and sha256(data) == item["sha256"],
                    "column fixture hash mismatch: "+name)
        require(all((stream/f"fixture/session{number}"/name).is_file()
                    for name in ("pre_lut_counts.mem", "pre_lut_meta.mem", "pre_lut_data.mem")),
                "RTL PRE_LUT fixture required")
    return selection, sum(s["terminal"]["decisions"] for s in fixture["sessions"])


def audit_negative(report_path, report, expected):
    logs = sorted(report_path.parent.glob("*-xsim.log"))
    text = "\n".join(p.read_text(encoding="utf-8", errors="replace") for p in logs)
    fatals = re.findall(r"(?m)^\s*Fatal:\s*(.*)$", text)
    process_audit = "legacy_report_without_process_records"
    if "processes" in report:
        processes = report["processes"]
        require(report.get("status") == "failed" and isinstance(processes, list) and processes,
                "negative test has no completed failed-run process evidence")
        require(all(isinstance(p, dict) and p.get("timed_out") is False and
                    p.get("interrupted") is False and type(p.get("returncode")) is int and
                    p.get("tree_cleanup_confirmed") is not False and not p.get("error")
                    for p in processes),
                "negative test process timed out, was interrupted, or did not exit cleanly")
        simulators = [p for p in processes if p.get("argv") and
                      Path(p["argv"][0].replace("\\", "/")).stem.lower() == "xsim"]
        require(len(simulators) == 1 and len(logs) == 1,
                "negative test must contain exactly one completed simulator run")
        # XSim releases may return either 0 (quit) or 1 for a deliberate $fatal.
        # Compilation/elaboration must still succeed; crash codes never qualify.
        require(simulators[0]["returncode"] in (0, 1) and
                all(p["returncode"] == 0 for p in processes if p is not simulators[0]),
                "negative test process exited abnormally or compilation failed")
        raw = logs[0].read_bytes()
        require(simulators[0].get("log_sha256") == sha256(raw) and
                simulators[0].get("log_bytes") == len(raw),
                "negative test simulator log differs from its process record")
        process_audit = "completed_clean_processes"
    require(report.get("passed") is False and report.get("source_hashes") and fatals and
            all(expected in value for value in fatals) and
            not re.search(r"(?im)^\s*ERROR:", text),
            "negative test did not reach its intended numerical checker")
    return dict(expected_failure=expected, fatal_messages=fatals,
                process_audit=process_audit,
                logs=[record_file(p) for p in logs])


def run(args):
    work = args.run_dir or ROOT/"build"/(
        "kws-causal-feature-validation-"+time.strftime("%Y%m%d-%H%M%S")+"-"+uuid.uuid4().hex[:8])
    work = work.resolve()
    work.relative_to(ROOT)
    require(not work.exists() or not any(work.iterdir()), "campaign output must be new or empty")
    work.mkdir(parents=True, exist_ok=True)
    runner_hashes = freeze_files(ROOT, work/"runner_sources", [
        "scripts/run_kws_causal_feature_validation.py", "scripts/run_kws_stream_sta.py",
        "scripts/run_kws_stream_rtl.py", "scripts/kws_subprocess.py",
        "scripts/run_kws_stream_validation.py"])
    summary = dict(format="kws_causal_feature_campaign", version=1,
        created_utc=datetime.now(timezone.utc).isoformat(), status="dry_run" if args.dry_run else "running",
        scope="feature-domain continuous numerical/protocol evidence; excludes FE/PCM, recognition accuracy, legacy RTL and STA",
        acceptance="not_claimed", stages=args.stage, seed=args.seed,
        assets={k:str(getattr(args,k)) for k in
                ("bundle","image","manifest","lowering","model_fixture","stream_dir")},
        campaign=record_file(Path(__file__)), runner_hashes=runner_hashes, steps=[])
    summary_path = work/"campaign.json"
    save(summary_path, summary)
    print("CAMPAIGN="+str(summary_path), flush=True)
    shared_dut_hashes = {}
    locked_fixture_hashes = None
    try:
        for number, step in enumerate(plan(args), 1):
            item = dict(step, status="dry_run" if args.dry_run else "running")
            summary["steps"].append(item)
            save(summary_path, summary)
            if args.dry_run:
                continue
            require(all(sha256((ROOT/name).read_bytes()) == digest
                        for name,digest in runner_hashes.items()),
                    "runner/auditor sources changed across campaign")
            if step["stage"] == "G4":
                selection, decisions = authenticate_assets(args)
                summary["schedule_selection"] = selection
                current_hashes = tree_hashes(args.stream_dir)
                if locked_fixture_hashes is None:
                    locked_fixture_hashes = current_hashes
                    summary["fixture_hashes"] = locked_fixture_hashes
                require(current_hashes == locked_fixture_hashes,
                        "model/fixture files changed across campaign")
            log_path = work/f"{number:02d}-{step['name']}.log"
            item["log"] = str(log_path)
            item["command_record"] = str(log_path.with_suffix(".command.json"))
            save(summary_path, summary)
            result = run_logged(step["command"], ROOT, args.step_timeout, log_path)
            item["returncode"] = result.returncode
            output = result.stdout
            expected = step["expected_failure"]
            require(result.returncode == (1 if expected else 0), "unexpected step exit: "+step["name"])
            if step["stage"] == "G4":
                paths = re.findall(r"(?m)^REPORT (.+?)\s*$", output)
                require(len(paths) == 1, "missing/ambiguous RTL report")
                path = Path(paths[0])
                report = read_json(path)
                require(report["schedule_selection"] == selection, "RTL selection identity changed")
                require(report.get("fixture_hashes") == locked_fixture_hashes,
                        "RTL frozen model/fixture differs from campaign identity")
                for name, digest in report["source_hashes"].items():
                    name = name.replace("\\", "/")
                    if name.startswith(("rtl/","generated/")):
                        require(name not in shared_dut_hashes or shared_dut_hashes[name] == digest,
                                "DUT sources changed across campaign: "+name)
                        shared_dut_hashes[name] = digest
                item["report"] = record_file(path)
                item["evidence"] = (audit_negative(path,report,expected) if expected else
                    audit_rtl_report(path,report,expected_npu_decisions=decisions,require_pre_lut=True))
            item["status"] = "passed"
            save(summary_path, summary)
        if not args.dry_run:
            selection, _ = authenticate_assets(args)
            summary["schedule_selection"] = selection
            if locked_fixture_hashes is not None:
                require(tree_hashes(args.stream_dir) == locked_fixture_hashes,
                        "model/fixture files changed before campaign completion")
            summary["status"] = "passed"
            summary["acceptance"] = "selected feature-domain stages passed; full migration not claimed"
    except KeyboardInterrupt:
        summary["status"] = "interrupted"
        summary["error"] = "KeyboardInterrupt"
        summary["acceptance"] = "not_claimed"
        if summary["steps"]:
            summary["steps"][-1]["status"] = "interrupted"
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.TimeoutExpired) as error:
        summary["status"] = "failed"
        summary["error"] = str(error)
        summary["acceptance"] = "not_claimed"
        if summary["steps"]:
            summary["steps"][-1]["status"] = "failed"
    finally:
        if tree_hashes(work/"runner_sources") != runner_hashes:
            summary["status"] = "failed"
            summary["acceptance"] = "not_claimed"
            summary["error"] = "frozen runner evidence changed"
        summary["finished_utc"] = datetime.now(timezone.utc).isoformat()
        save(summary_path, summary)
        print(summary["status"].upper()+" "+str(summary_path), flush=True)
    return 130 if summary["status"] == "interrupted" else int(summary["status"] == "failed")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ("bundle","image","manifest","lowering","model-fixture","stream-dir"):
        p.add_argument("--"+name,type=Path,required=True)
    p.add_argument("--stage",nargs="+",choices=("G3","G4"),default=["G3","G4"])
    p.add_argument("--seed",type=int,default=1)
    p.add_argument("--rtl-timeout",type=int,default=14400)
    p.add_argument("--step-timeout",type=int,default=30000)
    p.add_argument("--xsim-bin",default="E:/vivado2021.1/Vivado/2021.1/bin")
    p.add_argument("--run-dir",type=Path)
    p.add_argument("--dry-run",action="store_true")
    args = p.parse_args()
    for name in ("bundle","image","manifest","lowering","model_fixture","stream_dir"):
        setattr(args,name,(ROOT/getattr(args,name)).resolve())
    if args.rtl_timeout <= 0 or args.step_timeout <= args.rtl_timeout+900:
        p.error("step timeout must exceed positive RTL timeout by more than 900s")
    return run(args)


if __name__ == "__main__":
    raise SystemExit(main())
