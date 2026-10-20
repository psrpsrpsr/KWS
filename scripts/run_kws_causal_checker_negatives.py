#!/usr/bin/env python3
"""Serial GAP/logit/window checker probes, after the active PCM campaign passes.

Only separate fixture copies and a dedicated observation-fault wrapper change.
Successful probes must reach the original numerical/metadata Fatal checker;
compile failures, timeouts and unrelated errors never count as success.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from scripts.kws_subprocess import freeze_files, run_logged, tree_hashes
from scripts.run_kws_causal_feature_validation import audit_negative
from scripts.run_kws_stream_rtl import validate_schedule_selection
from scripts.run_kws_stream_validation import record_file

FILELIST = "tb/v1/stream/checker_negative_files.f"
WRAPPER = "tb/v1/stream/kws_npu_stream_bad_window_tb.sv"
OLD_FE_CAMPAIGN = "build/kws-stream-validation-20261015-022622-c4565644/campaign.json"
OLD_FE_REPORT = "build/kws-stream-rtl-20261015-023956-b2822c65/report.json"


def now():
    return datetime.now(timezone.utc).isoformat()


def save(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n",
                    encoding="utf-8", newline="\n")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def flip_first_word(path, bits):
    """Change one expected-value bit, preserving every other file byte."""
    original = path.read_bytes()
    match = re.search(rb"[0-9a-fA-F]+", original)
    require(match is not None and len(match.group()) == bits // 4, "unexpected MEM word width")
    value = int(match.group(), 16)
    changed = f"{value ^ 1:0{bits // 4}x}".encode("ascii")
    mutated = original[:match.start()] + changed + original[match.end():]
    path.write_bytes(mutated)
    return dict(word_index=0, bit=0, bits=bits, original_value=value, mutated_value=value ^ 1,
                original_sha256=hashlib.sha256(original).hexdigest(),
                mutated_sha256=hashlib.sha256(mutated).hexdigest())


def retain_legacy_fe(work):
    """Retain the historical actual failure and prove all 19 sources unchanged."""
    parent_path, child_path = ROOT / OLD_FE_CAMPAIGN, ROOT / OLD_FE_REPORT
    parent = json.loads(parent_path.read_text(encoding="utf-8"))
    child = json.loads(child_path.read_text(encoding="utf-8"))
    steps = [step for step in parent["steps"] if step["name"] == "negative_frontend_checker"]
    require(len(steps) == 1 and steps[0]["status"] == "passed_expected_checker_failure" and
            steps[0]["negative_checker_confirmed"] is True, "historical FE probe was not accepted")
    records = steps[0]["reports"]
    require(len(records) == 1 and records[0]["sha256"] == sha(child_path),
            "historical FE child report differs from campaign binding")
    evidence = audit_negative(child_path, child, "CONTINUOUS_FE_CHECKER_FAIL")
    same = {}
    for name, digest in child["source_hashes"].items():
        relative = name.replace("\\", "/")
        require(sha(ROOT / relative) == digest and sha(child_path.parent / "source" / relative) == digest,
                "historical FE source differs: " + relative)
        same[relative] = digest
    require(len(same) == 19, "unexpected historical FE source inventory")
    retained = work / "legacy_fe"
    retained.mkdir()
    shutil.copy2(parent_path, retained / "parent_campaign.json")
    shutil.copy2(Path(steps[0]["log"]), retained / "parent_step.log")
    target = retained / "child"
    target.mkdir()
    for entry in child_path.parent.iterdir():
        if entry.is_file() and entry.suffix in (".json", ".log"):
            shutil.copy2(entry, target / entry.name)
    for name in ("source", "fixture"):
        shutil.copytree(child_path.parent / name, target / name)
    result = dict(status="PASS_HISTORICAL_SAME_SOURCE", scope="Historical FE checker evidence, not a new CAF1 simulation",
                  original_parent=record_file(parent_path), original_child=record_file(child_path),
                  source_hashes=same, identical_current_sources=19, changed_current_sources=[],
                  evidence=evidence, retained_file_hashes=tree_hashes(retained))
    save(work / "legacy_fe_audit.json", result)
    return result


def protected_paths():
    names = {path.relative_to(ROOT).as_posix() for base in ("rtl", "generated")
             for path in (ROOT / base).rglob("*") if path.is_file()}
    names.update(line.strip() for line in (ROOT / FILELIST).read_text().splitlines() if line.strip())
    names.update((FILELIST, "tb/v1/stream/full_files.f", "tb/v1/models/abi2_cim_macro_model.sv",
                  "scripts/run_kws_causal_checker_negatives.py", "scripts/run_kws_stream_rtl.py",
                  "scripts/run_kws_stream_validation.py", "scripts/run_kws_causal_feature_validation.py",
                  "scripts/kws_subprocess.py"))
    return sorted(names)


def prepare(args, work):
    require(not work.exists(), "output must be a new directory: " + str(work))
    original = args.fixture.resolve()
    original.relative_to(ROOT)
    selection = validate_schedule_selection(original, original / "kws_stream_schedule_rom.svh")
    require(selection is not None and selection["profile"].startswith("causal_"), "causal fixture required")
    positive_path = args.positive_campaign.resolve()
    positive = json.loads(positive_path.read_text(encoding="utf-8"))
    original_hashes = tree_hashes(original)
    require(positive["status"] == "passed" and
            Path(positive["assets"]["stream_dir"]).resolve() == original and
            positive["fixture_hashes"] == original_hashes,
            "original fixture is not identical to the completed positive campaign")
    work.mkdir(parents=True)
    frozen = freeze_files(ROOT, work / "source_snapshot", protected_paths())
    steps = []
    for name, relative, bits, mode, top, expected in (
        ("gap", "fixture/session0/gap_sums.mem", 32, 1, "kws_npu_stream_tb", "GAP INT32 mismatch"),
        ("logits", "fixture/session0_logits.mem", 8, 0, "kws_npu_stream_tb", "LOGIT mismatch"),
        ("window", None, None, 0, "kws_npu_stream_bad_window_tb", "output metadata mismatch"),
    ):
        fixture = work / "fixtures" / name
        shutil.copytree(original, fixture)
        mutation = flip_first_word(fixture / relative, bits) if relative else dict(
            method="dedicated wrapper force on first output_valid", signal="u_test.output_window_end_o",
            original_expected=100, forced_value=0xffffffff, fixture_modified=False)
        modified = tree_hashes(fixture)
        differences = [path for path in original_hashes if original_hashes[path] != modified.get(path)]
        require(set(modified) == set(original_hashes) and differences == ([relative] if relative else []),
                "unexpected fixture copy changes")
        if relative:
            mutation["relative_path"] = relative
        steps.append(dict(name=name, mode=mode, top=top, expected_failure=expected,
                          fixture=str(fixture), fixture_hashes=modified, mutation=mutation, status="prepared"))
    report = dict(format="kws_causal_checker_negatives", version=1, status="prepared",
                  created_utc=now(), source_root=str(ROOT), source_hashes=frozen,
                  positive_campaign=record_file(positive_path),
                  prerequisite_path=str(args.wait_report.resolve()), original_fixture=str(original),
                  original_fixture_hashes=original_hashes, schedule_selection=selection,
                  scope="Actual numerical/metadata checker self-tests; DUT and original TB remain unchanged",
                  legacy_fe_audit=retain_legacy_fe(work), steps=steps)
    save(work / "report.json", report)
    print("PREPARED", work / "report.json", flush=True)
    return report


def assert_unchanged(work, report):
    require(tree_hashes(work / "source_snapshot") == report["source_hashes"], "frozen source snapshot changed")
    for path, digest in report["source_hashes"].items():
        require(sha(ROOT / path) == digest, "source changed: " + path)
    require(tree_hashes(Path(report["original_fixture"])) == report["original_fixture_hashes"],
            "positive fixture changed")


def execute(args, work, report):
    require(report["status"] == "prepared", "only a prepared campaign can execute")
    report_path = work / "report.json"
    report["status"] = "waiting_for_pcm"
    save(report_path, report)
    deadline = time.monotonic() + args.wait_timeout
    try:
        while True:
            try:
                prerequisite = json.loads(Path(report["prerequisite_path"]).read_text(encoding="utf-8"))
                status = prerequisite["status"]
            except json.JSONDecodeError:
                status = "running"
            if status != "running":
                require(status == "passed", "PCM prerequisite did not pass: " + status)
                report["prerequisite"] = record_file(Path(report["prerequisite_path"]))
                break
            require(time.monotonic() < deadline, "PCM prerequisite wait timeout")
            time.sleep(5)
        report["status"] = "running"
        report["started_utc"] = now()
        save(report_path, report)
        print("PCM prerequisite passed; launching serial checker probes.", flush=True)
        for step in report["steps"]:
            assert_unchanged(work, report)
            fixture = Path(step["fixture"])
            require(tree_hashes(fixture) == step["fixture_hashes"], "fault fixture changed before run")
            rom = fixture / "kws_stream_schedule_rom.svh"
            command = [sys.executable, "-u", "scripts/run_kws_stream_rtl.py", "--filelist", FILELIST,
                       "--top", step["top"], "--fixture", str(fixture), "--schedule-include", str(rom),
                       "--plusarg", f"MODE={step['mode']}", "--seed", str(args.seed),
                       "--timeout", str(args.rtl_timeout), "--xsim-bin", str(args.xsim_bin)]
            step.update(command=command, status="running", started_utc=now())
            save(report_path, report)
            result = run_logged(command, ROOT, args.rtl_timeout + 1000, work / (step["name"] + ".log"))
            step["returncode"] = result.returncode
            matches = re.findall(r"(?m)^REPORT (.+)$", result.stdout)
            require(result.returncode == 1 and len(matches) == 1,
                    "probe did not produce one completed negative RTL report: " + step["name"])
            child_path = Path(matches[0].strip())
            child = json.loads(child_path.read_text(encoding="utf-8"))
            step["report"] = record_file(child_path)
            require(child["fixture_hashes"] == step["fixture_hashes"], "child fixture identity differs")
            require(tree_hashes(child_path.parent / "fixture") == child["fixture_hashes"] and
                    tree_hashes(child_path.parent / "source") == child["source_hashes"],
                    "child frozen source/fixture changed")
            require(child["schedule_selection"] == report["schedule_selection"], "child schedule differs")
            for name, digest in child["source_hashes"].items():
                if name != "generated/stream/kws_stream_selected_schedule.svh":
                    require(report["source_hashes"].get(name) == digest, "child source differs: " + name)
            require("processes" in child, "new probe requires completed process records")
            step["evidence"] = audit_negative(child_path, child, step["expected_failure"])
            if step["name"] == "window":
                logs = "\n".join(p.read_text(encoding="utf-8", errors="replace")
                                 for p in child_path.parent.glob("*-xsim.log"))
                require("CHECKER_INJECTION window_end first_valid forced=4294967295" in logs,
                        "window injection was not observed")
            assert_unchanged(work, report)
            step.update(status="passed_expected_checker_failure", finished_utc=now())
            save(report_path, report)
            print(step["name"].upper(), "EXPECTED FAILURE CONFIRMED", child_path, flush=True)
        report["status"] = "passed"
    except BaseException as error:
        report["status"] = "interrupted" if isinstance(error, KeyboardInterrupt) else "failed"
        report["error"] = repr(error)
        raise
    finally:
        report["finished_utc"] = now()
        save(report_path, report)
        print("CHECKER_NEGATIVES", report_path, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, default=ROOT / "build/kws_causal_fe_v1/stream_r1")
    parser.add_argument("--run-dir", type=Path, default=ROOT / "build/kws_causal_fe_v1/checker_negatives_r1")
    parser.add_argument("--wait-report", type=Path, default=ROOT / "build/kws_causal_fe_v1/pcm_rtl_r1/report.json")
    parser.add_argument("--positive-campaign", type=Path, default=ROOT / "build/kws_causal_fe_v1/rtl_feature_r2/campaign.json")
    parser.add_argument("--wait-timeout", type=int, default=21600)
    parser.add_argument("--rtl-timeout", type=int, default=1800)
    parser.add_argument("--xsim-bin", type=Path, default=Path("E:/vivado2021.1/Vivado/2021.1/bin"))
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--prepare-only", action="store_true")
    parser.add_argument("--execute-prepared", action="store_true")
    args = parser.parse_args()
    require(not (args.prepare_only and args.execute_prepared), "choose one preparation mode")
    work = args.run_dir.resolve()
    work.relative_to(ROOT)
    report = (json.loads((work / "report.json").read_text(encoding="utf-8"))
              if args.execute_prepared else prepare(args, work))
    if not args.prepare_only:
        execute(args, work, report)


if __name__ == "__main__":
    main()
