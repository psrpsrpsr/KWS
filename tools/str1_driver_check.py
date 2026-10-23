"""Freeze STR1 driver inputs and run host C protocol tests (not CPU RTL)."""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
INPUTS = (
    "sw/kws_soc_driver.c", "sw/kws_stream_host.c", "sw/include/kws_soc_driver.h",
    "sw/include/kws_stream_host.h", "sw/include/kws_stream_soc_v1.h",
    "tests/str1_driver_test.c", "spec/soc/kws_stream_soc_v1.json",
    "generated/soc/kws_soc_pkg.sv", "tools/gen_kws_soc_abi.py",
    "tools/str1_driver_check.py",
)


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--cc", default=shutil.which("gcc") or "E:/wenxian/mingw64/bin/gcc.exe")
    p.add_argument("--output", type=Path)
    args = p.parse_args()
    dest = args.output or ROOT / "build" / ("str1-driver-" + datetime.now().strftime("%Y%m%d-%H%M%S-%f"))
    dest = dest.resolve()
    dest.mkdir(parents=True, exist_ok=False)
    source = dest / "source"
    manifest = []
    for name in INPUTS:
        data = (ROOT / name).read_bytes()
        target = source / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        manifest.append({"path": name, "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)})
    commands = [
        [sys.executable, str(source / "tools/gen_kws_soc_abi.py"), "--check"],
        [args.cc, "-std=c11", "-Wall", "-Wextra", "-Werror", "-pedantic",
         "-I" + str(source / "sw/include"), str(source / "sw/kws_soc_driver.c"),
         str(source / "sw/kws_stream_host.c"), str(source / "tests/str1_driver_test.c"),
         "-o", str(dest / "str1_driver_test.exe")],
        [str(dest / "str1_driver_test.exe")],
    ]
    steps = []
    passed = False
    try:
        for index, command in enumerate(commands):
            process = subprocess.run(command, cwd=source, capture_output=True, text=True,
                                     encoding="utf-8", errors="replace", timeout=60)
            output = process.stdout + process.stderr
            (dest / f"step-{index}.log").write_text(output, encoding="utf-8")
            steps.append({"command": command, "returncode": process.returncode, "log": f"step-{index}.log"})
            print(output, end="")
            if process.returncode:
                return 1
        passed = True
        return 0
    finally:
        report = {"schema": "kws_str1_host_driver_test_v1", "passed": passed,
                  "scope": "C host protocol mock; not RISC-V execution or SoC CPU firmware",
                  "sources": manifest, "steps": steps}
        (dest / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print("Report:", dest / "report.json")


if __name__ == "__main__":
    raise SystemExit(main())
