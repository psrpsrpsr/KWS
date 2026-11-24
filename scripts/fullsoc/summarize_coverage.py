"""Union observed SoC bins and merge only compatible passing Questa UCDBs."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess

NATIVE_BINS = dict(zip("""
boot reboot restart audio_nonzero silence publish wrap batch_one batch_ten
timeout_irq tail pressure irq_ack wfi closed_audio closed_publish closed_irq
uart_stop_bit uart_and_publish ring_full bad_descriptor software_stop per_reawaken
""".split(), """
COLD_BOOT REBOOT SECOND_SESSION AUDIO_NONZERO SILENCE_100MS PUBLISH
PHYSICAL_RING_WRAP BATCH_ONE BATCH_TEN IRQ_TIMEOUT IRQ_TAIL IRQ_PRESSURE IRQ16_ACK
CPU_WFI PER_CLOSED_AUDIO PER_CLOSED_PUBLISH PER_CLOSED_IRQ16_ACK UART_STOP_BIT
UART_DURING_PUBLISH EXPECTED_RING_FULL EXPECTED_DESCRIPTOR_ERROR SOFTWARE_STOP PER_REAWAKEN
""".split()))
EVENTS = frozenset(NATIVE_BINS.values())


def observed_hits(text):
    pairs = re.findall(r"^(?:#\s*)?FULLSOC_COV ([A-Z0-9_]+)\s+(\d+)\s*$", text, re.M)
    hits = {event: int(count) for event, count in pairs}
    if set(hits) != EVENTS or len(pairs) != len(EVENTS) or not hits.get("PUBLISH"):
        raise ValueError("Incomplete, duplicate or empty full-SoC coverage samples")
    return hits


def native_hits(text):
    instance = re.search(r"^[ \t]*Covergroup instance fullsoc_observed[ \t].*$", text, re.M)
    if not instance:
        raise ValueError("Questa did not report the fullsoc_observed instance")
    rows = re.search(r"(?m)(?:^[ \t]+bin [a-z_]+[ \t]+\d+[^\n]*\n)+", text[instance.end():])
    if not rows:
        raise ValueError("Questa did not report native bin counts")
    pairs = re.findall(r"(?m)^[ \t]+bin ([a-z_]+)[ \t]+(\d+)\b", rows.group())
    if len(pairs) != len(NATIVE_BINS) or set(dict(pairs)) != set(NATIVE_BINS):
        raise ValueError("Questa coverage bin names differ from the expected model")
    return {NATIVE_BINS[name]: int(count) for name, count in pairs}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def summarize(reports, out, merge=False):
    bins = {name: [] for name in sorted(EVENTS)}
    excluded, groups, runs = [], {}, []
    seen = set()
    for path in reports:
        path = path.resolve()
        if path in seen:
            raise ValueError("Duplicate run report: " + str(path))
        seen.add(path)
        run = json.loads(path.read_text(encoding="utf-8"))
        recorded = run.get("functional_coverage")
        if not run.get("passed") or not recorded:
            excluded.append({"report": str(path), "sha256": sha(path), "reason": "failed or no coverage"})
            continue
        db, transcript, native = (path.parent / name for name in ("run.ucdb", "run.log", "ucdb_report.log"))
        hits = observed_hits(transcript.read_text(encoding="utf-8"))
        if (hits != recorded["hits"] or hits != native_hits(native.read_text(encoding="utf-8")) or
                sha(db) != recorded["ucdb_sha256"] or
                any(run["artifact_sha256"][file.name] != sha(file) for file in (db, transcript, native))):
            raise ValueError("Coverage evidence changed: " + str(path))
        identity = [recorded["observer_sha256"], run["compile_identity"]["fingerprint"],
                    run["i2s_uses_sys"], run["per_gating_enabled"], run["uart_csv"]]
        key = hashlib.sha256(json.dumps(identity).encode("ascii")).hexdigest()[:16]
        group = groups.setdefault(key, {"identity": identity, "databases": []})
        group["databases"].append(str(db))
        label = str(path.parent)
        runs.append({"report": str(path), "sha256": sha(path), "ucdb_sha256": sha(db), "group": key})
        for name, count in hits.items():
            if count:
                bins[name].append({"run": label, "hits": count})
    missing = [name for name, witnesses in bins.items() if not witnesses]
    for key, group in groups.items():
        if merge:
            target = out / (key + ".ucdb")
            if len(group["databases"]) == 1:
                shutil.copy2(group["databases"][0], str(target))
            else:
                with (out / (key + "_merge.log")).open("w", encoding="utf-8") as log:
                    subprocess.run(["vcover", "merge", str(target)] + group["databases"],
                                   stdout=log, stderr=subprocess.STDOUT, check=True, timeout=120)
            with (out / (key + "_native.log")).open("w", encoding="utf-8") as log:
                subprocess.run(["vcover", "report", "-details", str(target)],
                               stdout=log, stderr=subprocess.STDOUT, check=True, timeout=120)
            group["merged_ucdb_sha256"] = sha(target)
    return {"passed": bool(runs) and not missing, "required_bins": len(EVENTS),
            "hit_bins": len(EVENTS)-len(missing), "missing": missing, "observed": bins,
            "passing_runs": runs, "excluded": excluded, "native_groups": groups}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--merge", action="store_true")
    parser.add_argument("reports", nargs="+", type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=False)
    report = summarize(args.reports, args.out, args.merge)
    (args.out / "coverage.json").write_text(json.dumps(report, indent=2)+"\n", encoding="utf-8")
    print("Functional bins: %d/%d; missing: %s" %
          (report["hit_bins"], report["required_bins"], ", ".join(report["missing"])))
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
