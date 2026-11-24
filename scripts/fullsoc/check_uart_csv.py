"""Verify bytes decoded at the TX pad against the integer PCM oracle.

The firmware separately checks the entire ring and the terminal protocol.
Progress writes witness the count consumed in each boot/session, including
STOP, which can drain a prefix longer than the requested STOP index.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re

HEADER = b"frame,startup,silence,unknown,down,go,left,no,off,on,right,stop,up,yes"
DECIMAL = re.compile(rb"(?:0|-?[1-9][0-9]*)\Z")


def accepted_sessions(text, sessions, boots, reject_first):
    expected = []
    boot = 0
    seq = 0
    consumed = 0
    for line in text.splitlines():
        if re.match(r"^(?:#\s*)?FULLSOC_BOOT ", line):
            if seq != (sessions if boot else 0) or consumed:
                raise ValueError("previous CPU boot did not finish every session")
            boot += 1
            seq = 0
        # Older UART VIPs streamed characters into the same transcript between
        # complete progress messages. The markers themselves remain atomic.
        result = re.search(r"CPU_RECORD (\d+)\b", line)
        done = re.search(r"CPU_SESSION_DONE (\d+)\b", line)
        if result:
            if int(result.group(1)) != consumed + 1:
                raise ValueError("CPU consumer progress skipped or repeated a record")
            consumed += 1
        if done:
            seq += 1
            if int(done.group(1)) != seq or not boot:
                raise ValueError("CPU session sequence mismatch")
            if not consumed and not (reject_first and seq == 1):
                raise ValueError("valid UART test session emitted no records")
            if consumed:
                expected.append((boot, seq, consumed))
            consumed = 0
    if boot != boots or seq != sessions or consumed or not expected:
        raise ValueError("incomplete or empty CPU acceptance progress")
    return expected


def verify(csv_hex, golden_hex, simulation, sessions, boots=1, reject_first=False):
    octets = csv_hex.read_text(encoding="ascii").splitlines()
    if not octets or any(not re.fullmatch(r"[a-fA-F0-9]{2}", item) for item in octets):
        raise ValueError("invalid or empty UART pad capture")
    raw = bytes(int(item, 16) for item in octets)
    gold = bytes(int(item, 16) for item in golden_hex.read_text(encoding="ascii").split())
    if not gold or len(gold) % 12 or not raw.endswith(b"\r\n"):
        raise ValueError("truncated golden or UART capture")
    rows = raw[:-2].split(b"\r\n")
    cursor, count, max_bytes = 0, 0, 0
    records_by_session = []
    for boot, seq, consumed in accepted_sessions(simulation, sessions, boots, reject_first):
        if consumed * 12 > len(gold):
            raise ValueError("CPU consumed beyond frozen golden")
        if rows[cursor:cursor+2] != [("BEGIN,%d,1" % seq).encode("ascii"), HEADER]:
            raise ValueError("UART BEGIN identity or class order differs at boot %d session %d" % (boot, seq))
        cursor += 2
        for index in range(consumed):
            if cursor >= len(rows):
                raise ValueError("UART lost records at boot %d session %d" % (boot, seq))
            row = rows[cursor]
            fields = row.split(b",")
            if len(row)+2 > 74 or len(fields) != 14 or not all(DECIMAL.fullmatch(v) for v in fields):
                raise ValueError("UART row %d invalid or exceeds 74 bytes" % (cursor+1))
            expected = [100+index, int(index<116)] + [byte if byte<128 else byte-256
                                                      for byte in gold[index*12:index*12+12]]
            if list(map(int, fields)) != expected:
                raise ValueError("UART data differs at boot %d session %d record %d" % (boot, seq, index))
            max_bytes = max(max_bytes, len(row)+2)
            count += 1
            cursor += 1
        records_by_session.append({"boot": boot, "task_seq": seq, "records": consumed})
    if cursor != len(rows):
        raise ValueError("UART sent unexpected extra lines")
    checks = re.findall(r"^(?:#\s*)?FULLSOC_UART_PAD_PASS bytes=(\d+) lines=(\d+)\s*$", simulation, re.M)
    if len(checks) != boots or tuple(map(int, checks[-1])) != (len(raw), len(rows)):
        raise ValueError("UART pad monitor totals differ from byte capture")
    telemetry = [tuple(map(int, values)) for values in re.findall(
        r"^(?:#\s*)?FULLSOC_UART_DMA_PASS bytes=(\d+) queue_peak=(\d+) effective_baud=(\d+)\s*$",
        simulation, re.M)]
    if (len(telemetry) != boots or sum(item[0] for item in telemetry) != len(raw) or
            any(size <= 0 or not 1 <= peak <= 16 or baud != 114841 for size, peak, baud in telemetry)):
        raise ValueError("UART DMA telemetry does not agree with the TX pad")
    return {"passed": True, "records": count, "bytes": len(raw), "max_row_bytes": max_bytes,
            "sessions": records_by_session, "baud": 115200, "configured_actual_baud": 114841,
            "queue_peak": max(item[1] for item in telemetry), "encoding": "8N1 CSV CRLF"}


def audit_completed_run(path):
    def sha(file):
        return hashlib.sha256(file.read_bytes()).hexdigest()

    report = json.loads(path.read_text(encoding="utf-8"))
    run_dir = path.parent
    integrity = ("frozen_source_unchanged", "production_source_unchanged", "validation_inputs_unchanged",
                 "frozen_fixture_unchanged", "original_fixture_unchanged", "execution_inputs_unchanged",
                 "compile_dependencies_unchanged")
    if (not report.get("uart_csv") or not report.get("acceptance", {}).get("passed") or
            not all(report.get(key) is True for key in integrity)):
        raise ValueError("Expected a completed UART simulation with passing CPU/JTAG/IRQ and integrity checks")
    run = [command for command in report["commands"] if command["log"] == "run.log"]
    if len(run) != 1 or run[0]["returncode"] or run[0]["timed_out"]:
        raise ValueError("UART simulation did not finish cleanly")
    transcript, capture = (run_dir / name for name in ("run.log", "uart_rx.hex"))
    for file in (transcript, capture):
        if report["artifact_sha256"].get(file.name) != sha(file):
            raise ValueError("UART artifact SHA256 differs: " + file.name)
    golden_name = "pcm_fixture/logits.mem"
    golden = run_dir / "fixture" / golden_name
    if report["fixture_sha256"].get(golden_name) != sha(golden):
        raise ValueError("UART fixture SHA256 differs")
    sessions = report["sessions"] + int(report["reject_first"]) + int(report["overflow_first"])
    checked = verify(capture, golden, transcript.read_text(encoding="utf-8"), sessions,
                     report["boots"], report["reject_first"])
    return {"passed": True, "uart": checked, "source_report": str(path), "source_report_sha256": sha(path),
            "source_report_passed": report["passed"], "source_report_error": report.get("error"),
            "checker_sha256": sha(Path(__file__))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    result = audit_completed_run(args.report.resolve())
    with args.out.open("x", encoding="utf-8") as output:
        json.dump(result, output, indent=2)
        output.write("\n")
    print("UART_PAD_AUDIT_PASS", result["uart"])


if __name__ == "__main__":
    main()
