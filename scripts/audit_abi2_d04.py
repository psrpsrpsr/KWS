#!/usr/bin/env python3
"""Read-only post-run D04 audit; output JSON to stdout, never rewrites evidence."""
import json
from pathlib import Path
import sys

from run_abi2_uvm import ROOT, SIM_ERROR_RE, evaluate_uvm, expected_rejection, sha256_file
from run_abi2_uvm_w3 import job_evidence, metadata_noop_evidence


def main():
    reports = [Path(p).resolve() for p in sys.argv[1:]]
    if not reports:
        raise ValueError("supply W3 D04 and W2 report.json paths")
    summaries = []
    for path in reports:
        report = json.loads(path.read_text())
        if not report["passed"]:
            raise ValueError(f"failed report: {path}")
        entries = report["sources"] + report["installed_inputs"]
        for e in entries:
            if sha256_file(Path(e["path"])) != e["sha256"]:
                raise ValueError(f"input changed: {e['path']}")
        for stage in report["stages"]:
            log = Path(stage["log"]).read_text(errors="replace")
            allowed = (0, 1) if stage["stage"] == "version_xsim" else (0,)
            if stage["timeout"] or stage["exit_code"] not in allowed or SIM_ERROR_RE.search(log):
                raise ValueError(f"bad stage: {stage['stage']}")
            if stage["stage"].startswith("version_") and "v2021.1" not in log:
                raise ValueError("unverified simulator version")
        suite = report.get("suite", "w3")
        for run in report["runs"]:
            stage = run["stage"]
            log = Path(stage["log"]).read_text(errors="replace")
            verdict = evaluate_uvm(log, stage["exit_code"], suite, stage["timeout"])
            good = (expected_rejection(log, verdict, run["expected_checker"], stage["timeout"])
                    if run["negative"] else verdict["passed"])
            if suite == "w3":
                good = (good and report["verify_metadata_noop"]
                        and job_evidence(log, report["jobs"])
                        and metadata_noop_evidence(log, report["jobs"]))
            if not good:
                raise ValueError(f"fresh verdict failed: {path} seed={run['seed']}")
        summaries.append({"report": str(path), "runs": len(report["runs"]),
                          "hashed_inputs": len(entries), "fresh_verdicts_passed": True})
    old = json.loads((ROOT/"docs/verification/abi2_verification_baseline.json").read_text())
    new = json.loads((ROOT/"docs/verification/abi2_verification_baseline_d04.json").read_text())
    a = {e["path"]: e for e in old["files"]}
    b = {e["path"]: e for e in new["files"]}
    changed = [p for p in a if a[p] != b.get(p)]
    if a.keys() != b.keys() or changed != ["rtl/v1/abi2_axi/abi2_kws_csr.sv"]:
        raise ValueError("unexpected baseline scope")
    for p, entry in b.items():
        if sha256_file(ROOT/p) != entry["sha256"]:
            raise ValueError(f"baseline mismatch: {p}")
    print(json.dumps({"passed": True, "reports": summaries,
                      "baseline_changed_files": changed}, indent=2))


if __name__ == "__main__":
    main()
