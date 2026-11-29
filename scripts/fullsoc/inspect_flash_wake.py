"""Summarize fresh or finished Flash/UART full-system attempts from their run directories."""
import argparse
import json
import re
from pathlib import Path

def snapshot(root):
    for report_file in sorted(root.glob("**/build/*/report.json")):
        run = report_file.parent
        report = json.loads(report_file.read_text())
        log = run / "run.log"
        if log.exists():
            text = log.read_text(errors="replace")
            tail = re.findall(r"^# (?:HEARTBEAT t=\d+ns stage=\d+ records=\d+|FLASH_KWS_ENTRY[^\n]*|CPU_ERROR[^\n]*|UART_ROOT_CLOSED[^\n]*|UART_WAKE_PASS[^\n]*|\*\* Fatal:[^\n]*|FULLSOC_STREAM_CPU_PASS[^\n]*)",text,re.M)
            detail = tail[-1] if tail else "starting simulation"
        else:
            detail = report["commands"][-1]["log"] if report.get("commands") else "preparing"
        if report.get("error"):
            detail = report["error"][:180].replace("\n"," ")
        state = "PASS" if report.get("passed") else "FAIL" if report.get("error") else "active"
        print("%s %s %s" % (run.relative_to(root),state,detail))

if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory",type=Path)
    snapshot(parser.parse_args().directory)
