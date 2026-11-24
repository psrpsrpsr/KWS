"""Submit the compact-result and UART functional coverage matrix to LSF."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
UART = ["--uart-csv", "--disable-per-gating", "--irq-timeout", "0"]
CASES = {
    "gate_on": ("real", 48000, []),
    "gate_off": ("real", 48000, ["--disable-per-gating"]),
    "uart_batch10_gap": ("gap", 48000, UART),
    "uart_batch1_gap": ("gap", 48000, UART + ["--irq-batch", "1"]),
    "uart_reset": ("real", 20000, UART + ["--boots", "2"]),
    "uart_restarts": ("edge", 48000, UART + ["--sessions", "2"]),
    "uart_stop_recovery": ("gap", 48000, UART + ["--ring-slots", "16", "--irq-batch", "12",
          "--overflow-first", "--sessions", "2", "--stop-after", "12", "--consumer-delay", "30000"]),
    "timeout": ("real", 20000, ["--irq-timeout", "100"]),
    "reject_wait": ("real", 20000, ["--reject-first", "--bus-waits"]),
    "batch_boundary_9": ("gap", 17504, UART),
    "batch_boundary_10": ("gap", 17664, UART),
    "batch_boundary_11": ("gap", 17824, UART),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("prefix", "gcc", "real", "gap", "edge", "uart-smoke-report"):
        parser.add_argument("--" + name, required=True)
    parser.add_argument("--case", choices=sorted(CASES), action="append")
    args = parser.parse_args()
    smoke = json.loads(Path(args.uart_smoke_report).read_text(encoding="utf-8"))
    if not smoke.get("passed") or not smoke.get("uart", {}).get("passed"):
        raise ValueError("Pass the independent UART pad acceptance before starting this campaign")
    if not re.fullmatch(r"[a-zA-Z0-9_-]+", args.prefix):
        raise ValueError("Unsafe LSF prefix")
    submission_file = ROOT / "build" / (args.prefix + "_campaign.json")
    if submission_file.exists():
        raise FileExistsError(str(submission_file))
    submissions = {}
    for name in args.case or CASES:
        if name in submissions:
            raise ValueError("Duplicate requested case: " + name)
        fixture, samples, flags = CASES[name]
        run = args.prefix + "_" + name
        command = [sys.executable, str(ROOT / "scripts/fullsoc/submit_lsf.py"),
                   "--name", run, "--samples", str(samples), "--fixture", getattr(args, fixture),
                   "--gcc", args.gcc, "--coverage", "--timeout", "6900", "--wall-minutes", "120"] + flags
        result = subprocess.run(command, cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                universal_newlines=True, timeout=90)
        match = re.search(r"Job <(\d+)> is submitted", result.stdout)
        submissions[name] = {"run": run, "command": command, "returncode": result.returncode,
                             "job": int(match.group(1)) if match else None, "response": result.stdout}
        submission_file.write_text(json.dumps(submissions, indent=2)+"\n", encoding="utf-8")
        print(name, result.stdout.strip(), flush=True)
        if result.returncode or not match:
            raise RuntimeError("LSF submission failed: " + name)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
