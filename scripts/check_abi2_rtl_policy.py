#!/usr/bin/env python3
"""Enforce ASIC-safe source policy for the isolated ABI2 RTL slice."""

from __future__ import annotations

from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[1]
FILELIST = ROOT / "rtl/v1/abi2/files.f"
GENERATED_PACKAGE = "generated/abi2/kws_npu_abi2_pkg.sv"
ABI2_RTL_ROOT = (ROOT / "rtl/v1/abi2").resolve()

FORBIDDEN = (
    (re.compile(r"\binitial\b"), "initial block"),
    (re.compile(r"\$readmem[hb]\b", re.IGNORECASE), "$readmemh/$readmemb"),
    (re.compile(r"\$f(?:open|close|read|scanf|gets|write)\b", re.IGNORECASE),
     "simulation file I/O"),
)


def without_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.DOTALL)
    return re.sub(r"//[^\r\n]*", "", text)


def fail(message: str) -> int:
    print(f"[FAIL] ABI2 RTL policy: {message}")
    return 1


def main() -> int:
    if not FILELIST.is_file():
        return fail(f"missing filelist {FILELIST}")
    entries = [
        line.strip()
        for line in FILELIST.read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    ]
    if not entries or entries[0] != GENERATED_PACKAGE:
        return fail("generated ABI2 package must be the first filelist entry")
    if len(entries) != len(set(entries)):
        return fail("filelist contains duplicate sources")

    errors: list[str] = []
    for index, entry in enumerate(entries):
        source = (ROOT / entry).resolve()
        if not source.is_file():
            errors.append(f"missing source: {entry}")
            continue
        if (index != 0 and ABI2_RTL_ROOT not in source.parents
                and (ROOT / "rtl/kws/compute").resolve() not in source.parents
                and entry != "generated/hw/kws_macro_profile_pkg.sv"):
            errors.append(f"source escapes ABI2/shared compute roots: {entry}")
            continue
        sanitized = without_comments(source.read_text(encoding="utf-8"))
        for pattern, description in FORBIDDEN:
            if pattern.search(sanitized):
                errors.append(f"{entry}: forbidden {description}")

    if errors:
        for error in errors:
            print(f"[FAIL] {error}")
        return fail(f"{len(errors)} violation(s)")
    print(f"[PASS] ABI2 RTL policy: {len(entries)} source(s), ASIC-safe initialization")
    return 0


if __name__ == "__main__":
    sys.exit(main())
