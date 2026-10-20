"""Independent v0.2 archive recovery and software/evidence audit; never runs EDA."""
from __future__ import annotations
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import traceback
import uuid


ARCHIVES = [
    "releases/kws-causal-characterization-v0.1-20261020",
    "releases/kws-causal-fixed-fe-v0.2-20261020/model-assets",
    "releases/kws-causal-fixed-fe-v0.2-20261020/rtl-evidence",
    "releases/kws-causal-fixed-fe-v0.2-20261020/checker-evidence",
]
SELECTED = "generated/stream/kws_stream_selected_schedule.svh"
CAF_ROM = "build/kws_causal_fe_v1/stream_pcm_r2/kws_stream_schedule_rom.svh"
BASE = "build/kws_causal_fe_v1/"


def now():
    return datetime.now(timezone.utc).isoformat()


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def require(ok, message):
    if not ok:
        raise ValueError(message)


def save(path, value):
    Path(path).write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n",
                          encoding="utf-8", newline="\n")


def read(path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def hashes(root):
    return {p.relative_to(root).as_posix(): digest(p)
            for p in sorted(root.rglob("*")) if p.is_file()}


def audit_restored(checkout, origin, evidence, expected_commit):
    """Only use relocated copies; absolute paths in old reports are provenance."""
    from scripts.run_kws_stream_rtl import validate_schedule_selection
    from scripts.run_kws_causal_feature_validation import audit_negative

    def local(saved_path):
        raw = Path(str(saved_path).replace("\\", "/"))
        relative = raw.relative_to(origin) if raw.is_absolute() else raw
        target = (checkout / relative).resolve()
        target.relative_to(checkout)
        return target

    def bound(saved):
        path = local(saved["path"])
        require(path.is_file() and digest(path) == saved["sha256"],
                "restored record hash differs: " + str(path))
        if "bytes" in saved:
            require(path.stat().st_size == saved["bytes"], "record size differs: " + str(path))
        return path

    def frozen_sources(child_path, child):
        for relative, expected in child["source_hashes"].items():
            relative = relative.replace("\\", "/")
            require(digest(child_path.parent / "source" / relative) == expected,
                    "restored frozen source differs: " + relative)

    campaign_path = checkout / (BASE + "pcm_rtl_r1/report.json")
    campaign = read(campaign_path)
    require(campaign["status"] == "passed", "PCM campaign not passed")
    require([x["mode"] for x in campaign["steps"]] == [1, 2, 3], "PCM modes differ")
    for step in campaign["steps"]:
        require(step["status"] == "passed", "PCM mode not passed")
        bound(step["report"])
        for item in step["evidence"]:
            bound(item["log"])
    mode3 = campaign["steps"][2]
    child_path = bound(mode3["report"])
    child = read(child_path)
    require(child["status"] == "passed" and child["passed"] is True, "MODE3 not passed")
    frozen_sources(child_path, child)
    selection = validate_schedule_selection(checkout / (BASE + "stream_pcm_r2"),
                                             checkout / CAF_ROM)
    schedule = read(checkout / (BASE + "stream_pcm_r2/stream_schedule.json"))
    require(schedule["source"]["model_id"] == 0x43414631 and
            schedule["source"]["program_id"] == 0x43465031, "CAF1/CFP1 identity differs")
    require(selection == child["schedule_selection"] == campaign["schedule_selection"],
            "CAF1 schedule identity differs")
    require(selection["image_sha256"] ==
            digest(checkout / (BASE + "program_r1/model_image.bin")), "image differs")
    require(selection["include_sha256"] == digest(checkout / CAF_ROM), "ROM differs")
    dut, verification = {}, {}
    for relative, expected in child["source_hashes"].items():
        relative = relative.replace("\\", "/")
        current = checkout / (CAF_ROM if relative == SELECTED else relative)
        require(digest(current) == expected, "current restored source differs: " + relative)
        (dut if relative.startswith(("rtl/", "generated/")) else verification)[relative] = expected
    require(len(dut) == 48 and SELECTED in dut, "expected 47 Git DUT files plus CAF1 ROM")
    blobs = []
    for relative, expected in sorted(dut.items()):
        if relative == SELECTED:
            continue
        command = ["git", "show", "HEAD:" + relative]
        raw = subprocess.check_output(command, cwd=checkout)
        actual = hashlib.sha256(raw).hexdigest()
        require(actual == expected, "Git HEAD blob differs from MODE3: " + relative)
        blobs.append(dict(path=relative, argv=command, bytes=len(raw),
                          git_blob_sha256=actual, current_sha256=digest(checkout / relative),
                          mode3_sha256=expected))
    require(len(blobs) == 47, "Git DUT count differs")
    save(evidence / "git_dut_blob_audit.json", dict(
        status="PASS", revision=expected_commit, git_blob_count=47, files=blobs,
        selected_ROM=dict(path=CAF_ROM, sha256=dut[SELECTED],
                          frozen_mode3_path=SELECTED, stored_separately_from_Git=True)))
    sta_manifest_path = checkout / (BASE + "sta_pcm_r1/manifest.json")
    sta_manifest = read(sta_manifest_path)
    matching = []
    for item in sta_manifest["files"]:
        if item["path"].startswith(("rtl/", "generated/")):
            require(dut[item["path"]] == item["sha256"], "STA/MODE3 DUT mismatch")
            require(digest(local(sta_manifest["snapshot_root"]) / item["path"]) == item["sha256"],
                    "restored STA source differs: " + item["path"])
            matching.append(item["path"])
    require(len(matching) == 48, "STA/MODE3 common DUT count differs")
    summary_path = checkout / (BASE + "acceptance_summary_r1/summary.json")
    summary = read(summary_path)
    require(summary["functional_status"] == "passed" and
            summary["schedule_selection"] == selection, "acceptance summary mismatch")
    for item in summary["references"]:
        bound(item)
    for item in summary["checked_current_source_hashes"]:
        bound(item)
    require(summary["realtime_pcm"]["input_service"]["sample_deadline_miss"] == 0 and
            summary["realtime_pcm"]["session"]["samples"] == 48000 and
            summary["realtime_pcm"]["session"]["decisions"] == 199, "MODE3 counts differ")

    negative_path = checkout / (BASE + "checker_negatives_r2/report.json")
    negatives = read(negative_path)
    require(negatives["status"] == "passed" and
            negatives["schedule_selection"] == selection, "checker campaign not passed")
    require([s["name"] for s in negatives["steps"]] == ["gap", "logits", "window"],
            "checker list differs")
    negative_audits = []
    for step in negatives["steps"]:
        require(step["status"] == "passed_expected_checker_failure", "checker not accepted")
        path = bound(step["report"])
        saved = read(path)
        frozen_sources(path, saved)
        require(saved["schedule_selection"] == selection, "negative selected model differs")
        for item in step["evidence"]["logs"]:
            bound(item)
        result = audit_negative(path, saved, step["expected_failure"])
        require(result["process_audit"] == "completed_clean_processes",
                "new checker lacks clean process evidence")
        negative_audits.append(dict(name=step["name"], report=str(path), evidence=result))
    result = dict(
        format="restored_CAF1_evidence_audit", status="PASS", timestamp_utc=now(),
        checkout=str(checkout), expected_commit=expected_commit,
        path_policy="Old absolute paths are remapped to this restored checkout; original build files are not read.",
        mode3_report=dict(path=child_path.relative_to(checkout).as_posix(), sha256=digest(child_path)),
        source_snapshot_file_count=len(child["source_hashes"]),
        current_source_match_count=len(dut) + len(verification),
        git_DUT_blob_count=47, selected_ROM=selection, matching_STA_DUT_files=matching,
        acceptance_summary_sha256=digest(summary_path), checker_audits=negative_audits,
        scope="Restored historical RTL logs/source identity audit only; no new RTL execution or physical signoff.")
    save(evidence / "restored_evidence_audit.json", result)
    print(json.dumps({k: result[k] for k in
                      ("status", "source_snapshot_file_count", "current_source_match_count",
                       "git_DUT_blob_count", "selected_ROM")}, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", type=Path, required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--origin-root", type=Path, required=True)
    parser.add_argument("--evidence", type=Path)
    parser.add_argument("--audit-only", action="store_true")
    args = parser.parse_args()
    checkout, origin = args.checkout.resolve(), args.origin_root.resolve()
    require(checkout != origin and checkout.is_dir(), "existing independent checkout required")
    checkout.relative_to(origin / "build")
    require(len(args.commit) == 40 and all(c in "0123456789abcdef" for c in args.commit),
            "explicit complete commit SHA required")
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(checkout))
    evidence = (args.evidence.resolve() if args.evidence else
                origin / "docs/versioning/evidence/causal_v1" /
                ("recovery_v02_20261021_" + uuid.uuid4().hex[:12]))
    evidence.relative_to(origin / "docs/versioning/evidence/causal_v1")
    if args.audit_only:
        require(evidence.is_dir(), "audit evidence directory missing")
        audit_restored(checkout, origin, evidence, args.commit)
        return 0
    from scripts.kws_subprocess import run_logged
    evidence.mkdir(parents=True, exist_ok=False)
    driver_copy = evidence / "run_recovery_v02.py"
    shutil.copyfile(Path(__file__), driver_copy)
    report = dict(
        format="kws_causal_v02_independent_restore_v1", status="RUNNING", started_utc=now(),
        checkout=str(checkout), expected_commit=args.commit, origin_root=str(origin),
        evidence_directory=str(evidence), archives=ARCHIVES,
        driver_sha256=digest(driver_copy), process_helper_sha256=digest(checkout / "scripts/kws_subprocess.py"),
        steps=[], limitations=[
            "No EDA process launched or terminated.",
            "Finite numerical checks do not repeat accuracy/continuous/physical acceptance.",
            "Historical MODE3/checker evidence is audited after restoration, not rerun.",
            "External WAV files and licensed EDA installations are not required by this drill."])
    index = 0

    def step(name, command, timeout=300):
        nonlocal index
        index += 1
        label = f"{index:02d}-{name}"
        item = dict(name=label, argv=list(map(str, command)), status="RUNNING")
        report["steps"].append(item)
        save(evidence / "report.json", report)
        result = run_logged(command, checkout, timeout, evidence / (label + ".log"))
        item.update(returncode=result.returncode, status="PASS" if result.returncode == 0 else "FAIL")
        save(evidence / "report.json", report)
        require(result.returncode == 0, label + " failed")
        print(label + " PASS", flush=True)
        return result.stdout

    tracked_before = None
    release_before = None
    try:
        head = step("git-head-before", ["git", "rev-parse", "HEAD"]).strip()
        require(head == args.commit, "independent checkout HEAD differs")
        report["actual_commit"] = head
        require(not step("git-status-before", ["git", "status", "--short"]).strip(),
                "initial independent checkout is not clean")
        tracked = step("git-tracked-paths", ["git", "ls-files", "-z"]).split("\0")
        tracked = [name for name in tracked if name]
        tracked_before = {name: digest(checkout / name) for name in tracked}
        save(evidence / "tracked_files_before.json", tracked_before)
        release_before = {name: hashes(checkout / name) for name in ARCHIVES}
        require(all(release_before.values()), "release package missing")
        save(evidence / "release_files_before.json", release_before)
        for number, archive in enumerate(ARCHIVES):
            for action in ("verify", "restore", "verify-restored"):
                command = [sys.executable, "-B", "tools/kws_revision_archive.py",
                           "verify" if action == "verify-restored" else action,
                           "--archive-dir", archive]
                if action == "verify-restored":
                    command.append("--check-worktree")
                step(f"archive-{number}-{action}", command, 1800)
        step("abi-generated-check", [sys.executable, "-B", "tools/abi2/gen_abi2.py", "--check"])
        step("CAF1-finite-comparison", [
            sys.executable, "-B", "tools/validate_kws_causal_finite.py",
            "--bundle", BASE + "bundle_r1", "--image", BASE + "program_r1/model_image.bin",
            "--manifest", BASE + "program_r1/manifest.json",
            "--report", str(evidence / "finite_comparison.json")], 1800)
        finite = read(evidence / "finite_comparison.json")
        require(finite["status"] == "PASS" and finite["sample_count"] == 12 and
                finite["differences"] == 0 and
                finite["negative_probe"]["status"] == "EXPECTED_FAILURE", "finite gates failed")
        require(finite["assets"]["canonical_manifest_sha256"] ==
                digest(checkout / (BASE + "bundle_r1/manifest.json")) and
                finite["assets"]["image_sha256"] ==
                digest(checkout / (BASE + "program_r1/model_image.bin")),
                "finite comparison used different restored assets")
        report["finite_summary"] = {k: v for k, v in finite.items()
                                    if k not in ("samples", "argv", "source_hashes")}
        report["finite_report_sha256"] = digest(evidence / "finite_comparison.json")
        step("finite-comparator-negative-tests", [
            sys.executable, "-B", "-m", "unittest", "tools.test_validate_kws_causal_finite", "-v"])
        step("restored-MODE3-and-checker-identity-audit", [
            sys.executable, "-B", str(driver_copy), "--audit-only", "--checkout", str(checkout),
            "--origin-root", str(origin), "--commit", args.commit, "--evidence", str(evidence)], 1800)
        for number, archive in enumerate(ARCHIVES):
            step(f"archive-{number}-final-check-worktree", [
                sys.executable, "-B", "tools/kws_revision_archive.py", "verify",
                "--archive-dir", archive, "--check-worktree"], 1800)
        report["status"] = "PASS"
    except BaseException as error:
        report["status"] = "INTERRUPTED" if isinstance(error, KeyboardInterrupt) else "FAIL"
        report["error"] = repr(error)
        report["traceback"] = traceback.format_exc()
    finally:
        try:
            final_head = step("git-head-after", ["git", "rev-parse", "HEAD"]).strip()
            final_status = step("git-status-after", ["git", "status", "--short"])
            report["head_unchanged"] = final_head == args.commit
            report["worktree_clean_after"] = not final_status.strip()
            report["release_unchanged"] = release_before is not None and (
                {name: hashes(checkout / name) for name in ARCHIVES} == release_before)
            report["tracked_files_unchanged"] = tracked_before is not None and all(
                digest(checkout / name) == expected for name, expected in tracked_before.items())
            require(all(report[k] for k in ("head_unchanged", "worktree_clean_after",
                                            "release_unchanged", "tracked_files_unchanged")),
                    "final identity/cleanliness/immutability check failed")
        except BaseException as error:
            report["status"] = "FAIL"
            report["final_check_error"] = repr(error)
        report["finished_utc"] = now()
        report["evidence_files"] = {
            p.relative_to(evidence).as_posix(): dict(bytes=p.stat().st_size, sha256=digest(p))
            for p in sorted(evidence.rglob("*")) if p.is_file() and p.name != "report.json"}
        save(evidence / "report.json", report)
    print("RECOVERY_REPORT=" + str(evidence / "report.json"), flush=True)
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
