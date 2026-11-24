"""Check all configured STR1 campaign cases against actual reports and logs.

Python 3.6 compatible. This reads existing evidence; it never launches EDA.
--out is a new JSON file. Explicit --report LABEL=PATH overrides retain the
submission manifest provenance while selecting an actual rerun report.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

from check_uart_csv import accepted_sessions, verify as verify_uart
from questa_integrity import evaluate_run_log
from submit_str1_campaign import CASES
from summarize_coverage import EVENTS, observed_hits, summarize


class IncompleteEvidence(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def rows(text, marker, fields):
    pattern = r"^(?:#\s*)?" + re.escape(marker)
    for field in fields:
        pattern += r" " + re.escape(field) + r"=(\d+)"
    return [dict(zip(fields, map(int, values))) for values in
            re.findall(pattern + r"\s*$", text, re.M)]


def configuration(label):
    _, samples, flags = CASES[label]
    result = dict(samples=samples, sessions=1, boots=1, irq_batch=10,
                  irq_timeout=1228800, ring_slots=32, stop_after=0,
                  consumer_delay=0, uart_csv=False, disable_per_gating=False,
                  overflow_first=False, reject_first=False, bus_waits=False)
    index = 0
    while index < len(flags):
        key = flags[index][2:].replace("-", "_")
        require(key in result, "Unsupported campaign option: " + key)
        if isinstance(result[key], bool):
            result[key] = True
        else:
            index += 1
            result[key] = int(flags[index])
        index += 1
    result["total_sessions"] = result["sessions"] + int(result["reject_first"]) + int(result["overflow_first"])
    return result


def expected_records(samples):
    return (samples - 224) // 160 - 99


def check_notification_counts(label, hits):
    expected = {
        "batch_boundary_9": (0, 0, 1), "batch_boundary_10": (0, 1, 0),
        "batch_boundary_11": (0, 1, 1), "uart_batch10_gap": (0, 19, 1),
        "uart_batch1_gap": (199, 0, 0), "gate_on": (0, 19, 1),
        "gate_off": (0, 19, 1), "uart_reset": (0, 4, 2),
        "uart_restarts": (0, 38, 2), "reject_wait": (0, 2, 1),
    }
    if label in expected:
        actual = tuple(hits[key] for key in ("BATCH_ONE", "BATCH_TEN", "IRQ_TAIL"))
        require(actual == expected[label], "Batch/tail counts %r, expected %r" % (actual, expected[label]))
        require(hits["IRQ_TIMEOUT"] == 0 and hits["IRQ_PRESSURE"] == 0,
                "Unexpected timeout/pressure changes the batch/tail proof")
        return sum(expected[label])
    if label == "timeout":
        require(hits["BATCH_ONE"] == hits["BATCH_TEN"] == hits["IRQ_PRESSURE"] == 0,
                "Short timeout unexpectedly reached a full batch or ring pressure")
        require(23 <= hits["IRQ_TIMEOUT"] <= 24 and 0 <= hits["IRQ_TAIL"] <= 1,
                "Expected 24 notifications: first 23 time out; last may time out or join terminal tail")
        return 24
    return None  # Recovery intentionally permits pressure and variable STOP tails.


def verify_case(label, path):
    run = json.loads(path.read_text(encoding="utf-8"))
    if not run.get("passed") and not run.get("error") and not run.get("integrity_error") and "artifact_sha256" not in run:
        raise IncompleteEvidence("Report has no final artifacts or failure result yet")
    require(run.get("passed") is True, "Run did not pass: " + str(run.get("error", run.get("integrity_error", "unspecified"))))
    for key in ("frozen_source_unchanged", "production_source_unchanged", "validation_inputs_unchanged",
                "frozen_fixture_unchanged", "original_fixture_unchanged", "execution_inputs_unchanged",
                "compile_dependencies_unchanged"):
        require(run.get(key) is True, "Missing/failed integrity check: " + key)
    cfg = configuration(label)
    for key in ("samples", "sessions", "boots", "irq_batch", "irq_timeout", "ring_slots", "stop_after",
                "consumer_delay", "uart_csv", "overflow_first", "reject_first", "bus_waits"):
        require(run.get(key) == cfg[key], "Wrong %s: %r, expected %r" % (key, run.get(key), cfg[key]))
    require(run.get("coverage") is True and run.get("i2s_uses_sys") is True and not run.get("dynamic_clock"),
            "Campaign requires native coverage, SYS-I2S and fixed clocks")
    require(run.get("per_gating_enabled") == (not cfg["disable_per_gating"]), "Wrong PER gating configuration")
    require(run.get("notification_mode") == "IRQ16 and WFI", "Campaign requires actual IRQ/WFI C firmware")
    for name in ("run.log", "run.ucdb", "ucdb_report.log", "firmware.srec", "tb_kws_fullsoc_stream.sv"):
        require(run.get("artifact_sha256", {}).get(name) == sha(path.parent / name), "Artifact changed/unbound: " + name)
    firmware = path.parent / "firmware.json"
    require(run.get("execution_input_sha256", {}).get("firmware.json") == sha(firmware), "Firmware metadata changed/unbound")
    metadata = json.loads(firmware.read_text(encoding="utf-8"))
    require(metadata.get("session_abi_version") == 0x00010002 and metadata.get("record_bytes") == 16,
            "Firmware did not declare compact ABI 1.2")
    require(metadata.get("firmware_srec_sha256") == sha(path.parent / "firmware.srec"), "Executed firmware differs from metadata")
    text = (path.parent / "run.log").read_text(encoding="utf-8")
    acceptance = evaluate_run_log(text, require_irq=True, require_bus_waits=cfg["bus_waits"])
    require(acceptance["passed"] and run.get("acceptance", {}).get("passed"), "CPU/IRQ/JTAG acceptance failed: " + repr(acceptance["errors"]))
    boots = list(map(int, re.findall(r"^(?:#\s*)?FULLSOC_BOOT (\d+)\s*$", text, re.M)))
    require(boots == list(range(1, cfg["boots"] + 1)), "Boot identity/count differs")
    require(len(re.findall(r"\bBypass Test Passed\b", text)) == cfg["boots"] and
            len(re.findall(r"\bTap ID Test PASSED\b", text)) == cfg["boots"], "Each boot must rerun both JTAG checks")
    sessions = accepted_sessions(text, cfg["total_sessions"], cfg["boots"], cfg["reject_first"])
    target = expected_records(cfg["samples"])
    wanted = [(boot, seq) for boot in boots for seq in range(1, cfg["total_sessions"] + 1)
              if not (cfg["reject_first"] and seq == 1)]
    require([(boot, seq) for boot, seq, _ in sessions] == wanted, "Missing/repeated session identity")
    for boot, seq, count in sessions:
        if cfg["overflow_first"] and seq == 1:
            require(count == 8 + cfg["ring_slots"], "Overflow must preserve exactly 8 + ring_slots records")
        elif cfg["stop_after"]:
            require(cfg["stop_after"] <= count <= target, "STOP must drain a valid golden prefix at least as long as its trigger")
        else:
            require(count == target, "Wrong record count in boot %d session %d: %d != %d" % (boot, seq, count, target))
    cpu = rows(text, "FULLSOC_STREAM_CPU_PASS", ("stage", "records", "samples", "serial_slots"))
    irq = rows(text, "FULLSOC_IRQ_PASS", ("ack", "handlers", "wfi", "sleeping_cycles", "result_irqs", "terminal_irqs"))
    gate = rows(text, "FULLSOC_PER_GATE_PASS", ("enabled", "closed_cycles", "words", "irq_acks"))
    require(len(cpu) == len(irq) == len(gate) == cfg["boots"], "Missing per-boot CPU/IRQ/PER completion markers")
    for index, boot in enumerate(boots):
        final_count = [count for b, _, count in sessions if b == boot][-1]
        require(cpu[index]["stage"] == 5 and cpu[index]["records"] == final_count, "CPU final stage/record counter differs")
        # STOP/drain can retire extra serial words after the last selected PCM
        # sample. The CPU separately compares its retired count to the pad TB.
        require(cpu[index]["serial_slots"] >= 2 * cpu[index]["samples"] - 1, "Too few stereo slots for selected PCM samples")
        if not cfg["stop_after"]:
            require(cpu[index]["samples"] == cfg["samples"], "Normal session did not consume the exact sample budget")
        require(all(value > 0 for value in irq[index].values()), "IRQ/WFI counters not exercised")
        # Terminal IRQ status is coalescible. Exact completion identity/count is
        # proved by accepted_sessions, never inferred from ISR entry counts.
        require(gate[index]["enabled"] == int(not cfg["disable_per_gating"]), "PER marker configuration differs")
        if cfg["disable_per_gating"]:
            require(gate[index]["closed_cycles"] == gate[index]["words"] == gate[index]["irq_acks"] == 0, "PER closed while disabled")
        else:
            require(all(gate[index][key] > 0 for key in ("closed_cycles", "words", "irq_acks")), "No audio/IRQ work while PER closed")
    hits = observed_hits(text)
    require(hits == run.get("functional_coverage", {}).get("hits"), "Coverage log differs from recorded samples")
    require(run["functional_coverage"].get("ucdb_sha256") == sha(path.parent / "run.ucdb"), "Native coverage DB changed")
    require(hits["PUBLISH"] == sum(count for _, _, count in sessions), "Published and CPU-verified record totals differ")
    require(hits["COLD_BOOT"] == 1 and hits["REBOOT"] == cfg["boots"] - 1, "Coverage boot identity differs")
    result_irqs = check_notification_counts(label, hits)
    if result_irqs is not None:
        require(sum(item["result_irqs"] for item in irq) == result_irqs, "CPU result IRQ count differs from notification boundary proof")
    recovered = list(map(lambda value: int(value, 16), re.findall(
        r"^(?:#\s*)?CPU_EXPECTED_RECOVERY_ERROR ([0-9a-fA-F]+)\s*$", text, re.M)))
    expected_errors = ([0x104] if cfg["overflow_first"] else []) + ([0x100] if cfg["reject_first"] else [])
    require(recovered == expected_errors * cfg["boots"], "Expected recovery error identity/count differs")
    require(hits["EXPECTED_RING_FULL"] == int(cfg["overflow_first"]) * cfg["boots"] and
            hits["EXPECTED_DESCRIPTOR_ERROR"] == int(cfg["reject_first"]) * cfg["boots"], "Recovery coverage differs from CPU verification")
    if cfg["stop_after"]:
        require(hits["SOFTWARE_STOP"] == cfg["sessions"] * cfg["boots"] and hits["IRQ_PRESSURE"] > 0,
                "Recovery did not exercise STOP and pressure")
    if cfg["sessions"] > 1:
        require(hits["SECOND_SESSION"] > 0, "No second accepted session observed")
    if cfg["bus_waits"]:
        require(acceptance["axi_wait_cycles"] and all(value > 0 for value in acceptance["axi_wait_cycles"]), "No measured AXI waits")
    result = {"status": "PASS", "report": str(path), "report_sha256": sha(path), "sessions": sessions,
              "records": hits["PUBLISH"], "cpu": cpu, "irq": irq, "per_gate": gate, "hits": hits,
              "expected_recovery_errors": recovered, "axi_wait_cycles": acceptance["axi_wait_cycles"],
              "firmware_sha256": sha(path.parent / "firmware.srec"),
              "fixture_fingerprint": digest(run["fixture_sha256"]),
              "production_sources_fingerprint": digest(run["source_sha256"])}
    if cfg["uart_csv"]:
        golden = path.parent / "fixture/pcm_fixture/logits.mem"
        require(run["fixture_sha256"].get("pcm_fixture/logits.mem") == sha(golden), "UART golden changed/unbound")
        uart_path = path.parent / "uart_rx.hex"
        require(run["artifact_sha256"].get("uart_rx.hex") == sha(uart_path), "UART pad capture changed/unbound")
        uart = verify_uart(uart_path, golden, text, cfg["total_sessions"], cfg["boots"], cfg["reject_first"])
        require(run.get("uart", {}).get("passed") and run["uart"].get("records") == uart["records"] and
                run["uart"].get("bytes") == uart["bytes"], "UART report differs from fresh byte/golden verification")
        raw = bytes(int(word, 16) for word in uart_path.read_text(encoding="ascii").split())
        result["uart"] = uart
        result["uart_payload_sha256"] = hashlib.sha256(raw).hexdigest()
        result["uart_lines"] = len(raw.split(b"\r\n")) - 1
    return result


def compare_pairs(cases):
    results = {}
    for name, left, right in (("gate_on_off", "gate_on", "gate_off"),
                              ("uart_batch1_batch10", "uart_batch1_gap", "uart_batch10_gap")):
        if any(cases[label]["status"] != "PASS" for label in (left, right)):
            results[name] = {"passed": False, "error": "Both constituent runs must pass"}
            continue
        a, b = cases[left], cases[right]
        try:
            require(a["records"] == b["records"] == 199, "Pair must verify 199 records per run")
            require(a["fixture_fingerprint"] == b["fixture_fingerprint"] and
                    a["production_sources_fingerprint"] == b["production_sources_fingerprint"], "Pair did not use identical fixture/production sources")
            if name == "gate_on_off":
                require(a["firmware_sha256"] == b["firmware_sha256"], "Gate pair did not execute identical SREC")
                require(a["cpu"] == b["cpu"], "Gate pair CPU record/sample/slot counts differ")
                require([row["result_irqs"] for row in a["irq"]] == [row["result_irqs"] for row in b["irq"]], "Gate pair result IRQ counts differ")
                method = "same executed SREC and golden, real CPU verifies every compact record; no independent bus payload dump"
            else:
                require(a["uart_payload_sha256"] == b["uart_payload_sha256"] and
                        a["uart"]["bytes"] == b["uart"]["bytes"] and a["uart_lines"] == b["uart_lines"] == 201,
                        "Batch1/10 changed UART bytes, class scores or line count")
                method = "identical actual TX-pad byte stream, 199 records plus BEGIN/header"
            results[name] = {"passed": True, "proof": method}
        except (ValueError, KeyError) as error:
            results[name] = {"passed": False, "error": str(error)}
    return results


def audit(campaign, runs_root, overrides, coverage_path=None):
    submissions = json.loads(campaign.read_text(encoding="utf-8"))
    cases, paths = {}, []
    for label in CASES:
        entry = submissions.get(label, {})
        path = overrides.get(label)
        if path is None and entry.get("run"):
            path = runs_root / entry["run"] / "report.json"
        if path is None or not path.is_file():
            cases[label] = {"status": "MISSING", "report": str(path) if path else None, "error": "Run report unavailable"}
            continue
        path = path.resolve()
        paths.append(path)
        try:
            cases[label] = verify_case(label, path)
        except IncompleteEvidence as error:
            cases[label] = {"status": "INCOMPLETE", "report": str(path), "report_sha256": sha(path), "error": str(error)}
        except (ValueError, KeyError, OSError, TypeError) as error:
            cases[label] = {"status": "FAIL", "report": str(path), "report_sha256": sha(path), "error": str(error)}
    unknown = sorted(set(submissions) - set(CASES))
    pairs = compare_pairs(cases)
    coverage = {"passed": False, "error": "All configured cases must pass before coverage union acceptance"}
    if all(item["status"] == "PASS" for item in cases.values()):
        try:
            coverage = summarize(paths, runs_root, merge=False)
            require(coverage["passed"] and coverage["hit_bins"] == coverage["required_bins"] == len(EVENTS), "Campaign has uncovered required functional bins")
            if coverage_path:
                supplied = json.loads(coverage_path.read_text(encoding="utf-8"))
                # Absolute artifact paths may change on download; witness
                # counts and complete report hashes must remain identical.
                witnesses = lambda item: {name: sorted(witness["hits"] for witness in values)
                                          for name, values in item["observed"].items()}
                require(supplied.get("passed") and witnesses(supplied) == witnesses(coverage), "Supplied coverage summary differs from actual campaign")
                require({item["sha256"] for item in supplied["passing_runs"]} == {sha(path) for path in paths}, "Coverage summary uses different run reports")
                for key, group in supplied.get("native_groups", {}).items():
                    if "merged_ucdb_sha256" in group:
                        require(sha(coverage_path.parent / (key + ".ucdb")) == group["merged_ucdb_sha256"], "Merged UCDB changed")
                coverage["supplied_summary"] = {"path": str(coverage_path), "sha256": sha(coverage_path)}
        except (ValueError, KeyError, OSError, TypeError) as error:
            coverage = {"passed": False, "error": str(error)}
    return {"schema": "kws_str1_campaign_acceptance", "revision": 1,
            "passed": not unknown and all(item["status"] == "PASS" for item in cases.values()) and
                      all(item["passed"] for item in pairs.values()) and coverage["passed"],
            "campaign": str(campaign), "campaign_sha256": sha(campaign), "checker_sha256": sha(Path(__file__)),
            "helper_sha256": {name: sha(Path(__file__).with_name(name)) for name in
                              ("submit_str1_campaign.py", "check_uart_csv.py", "summarize_coverage.py", "questa_integrity.py")},
            "configured_cases": len(CASES), "unknown_cases": unknown, "cases": cases, "comparisons": pairs,
            "coverage": coverage, "explicit_report_overrides": {label: str(path) for label, path in overrides.items()}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--campaign", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True, help="New JSON file; never overwrites evidence")
    parser.add_argument("--runs-root", type=Path, help="Default: campaign manifest parent (normally build/)")
    parser.add_argument("--coverage-summary", type=Path)
    parser.add_argument("--report", action="append", default=[], metavar="LABEL=PATH")
    args = parser.parse_args()
    if args.out.exists():
        parser.error("Output exists; nothing overwritten: " + str(args.out))
    overrides = {}
    for value in args.report:
        if "=" not in value:
            parser.error("Use --report LABEL=PATH")
        label, path = value.split("=", 1)
        if label not in CASES or label in overrides:
            parser.error("Unknown/duplicate report override: " + label)
        overrides[label] = Path(path).resolve()
    report = audit(args.campaign.resolve(), (args.runs_root or args.campaign.parent).resolve(), overrides,
                   args.coverage_summary.resolve() if args.coverage_summary else None)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open("x", encoding="utf-8") as output:
        json.dump(report, output, indent=2)
        output.write("\n")
    for label, result in report["cases"].items():
        print("%s %s%s" % (label, result["status"], ": " + result["error"] if "error" in result else ""))
    print("STR1_CAMPAIGN_PASS", report["passed"])
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
