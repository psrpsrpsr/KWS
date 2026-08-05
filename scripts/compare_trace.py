#!/usr/bin/env python3
"""Compare NPU memory dumps or CSV traces with useful diagnostics."""

from __future__ import annotations

import argparse
import csv
import re
import sys
from pathlib import Path
from typing import Dict, List, Sequence, Tuple


COMMENT_RE = re.compile(r"(?://|#).*$")


def load_memory(path: Path) -> List[Tuple[int, int]]:
    result: List[Tuple[int, int]] = []
    address = 0
    for line_number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = COMMENT_RE.sub("", raw).strip()
        if not line:
            continue
        for token in line.replace(",", " ").split():
            if token.startswith("@"):
                address = int(token[1:], 16)
                continue
            clean = token.lower().replace("_", "")
            base = 16
            if clean.startswith("0x"):
                clean = clean[2:]
            if not clean or any(ch not in "0123456789abcdef" for ch in clean):
                raise ValueError(f"{path}:{line_number}: invalid hex token {token!r}")
            result.append((address, int(clean, base)))
            address += 1
    return result


def canonical_scalar(value: str) -> str:
    value = value.strip()
    try:
        return str(int(value, 0))
    except ValueError:
        return value.upper()


def load_trace(path: Path, ignore_columns: Sequence[str]) -> Tuple[List[str], List[Dict[str, str]]]:
    lines = [line for line in path.read_text(encoding="utf-8-sig").splitlines() if line.strip() and not line.lstrip().startswith("#")]
    if not lines:
        raise ValueError(f"{path}: empty trace")
    reader = csv.reader(lines)
    raw_fields = next(reader, None)
    if not raw_fields:
        raise ValueError(f"{path}: missing CSV header")
    fields_all = [field.strip() for field in raw_fields]
    if any(not field for field in fields_all):
        raise ValueError(f"{path}: CSV header contains an empty column name")
    if len(fields_all) != len(set(fields_all)):
        raise ValueError(f"{path}: CSV header contains duplicate column names")
    ignored = {column.strip() for column in ignore_columns}
    fields = [field for field in fields_all if field not in ignored]
    rows: List[Dict[str, str]] = []
    for line_number, values in enumerate(reader, 2):
        if len(values) != len(fields_all):
            raise ValueError(
                f"{path}:{line_number}: expected {len(fields_all)} CSV fields, "
                f"found {len(values)}"
            )
        rows.append(
            {
                field: canonical_scalar(value)
                for field, value in zip(fields_all, values)
                if field not in ignored
            }
        )
    return fields, rows


def compare_memory(expected_path: Path, actual_path: Path, limit: int) -> int:
    expected = load_memory(expected_path)
    actual = load_memory(actual_path)
    differences = []
    for index in range(max(len(expected), len(actual))):
        exp = expected[index] if index < len(expected) else None
        act = actual[index] if index < len(actual) else None
        if exp != act:
            differences.append((index, exp, act))
    if differences:
        print(f"[FAIL] memory mismatch: {len(differences)} difference(s)")
        for index, exp, act in differences[:limit]:
            print(f"       item {index}: expected={exp!r}, actual={act!r}")
        if len(differences) > limit:
            print(f"       ... {len(differences) - limit} more")
        return 1
    print(f"[PASS] memory matches ({len(expected)} word(s))")
    return 0


def compare_trace(expected_path: Path, actual_path: Path, ignored: Sequence[str], limit: int) -> int:
    exp_fields, expected = load_trace(expected_path, ignored)
    act_fields, actual = load_trace(actual_path, ignored)
    if exp_fields != act_fields:
        print(f"[FAIL] trace columns differ: expected={exp_fields}, actual={act_fields}")
        return 1
    differences = []
    for index in range(max(len(expected), len(actual))):
        exp = expected[index] if index < len(expected) else None
        act = actual[index] if index < len(actual) else None
        if exp != act:
            differences.append((index + 2, exp, act))
    if differences:
        print(f"[FAIL] trace mismatch: {len(differences)} row(s) differ; ignored={list(ignored)}")
        for line, exp, act in differences[:limit]:
            print(f"       CSV row {line}: expected={exp!r}")
            print(f"                    actual={act!r}")
        if len(differences) > limit:
            print(f"       ... {len(differences) - limit} more")
        return 1
    print(f"[PASS] trace matches ({len(expected)} event(s), ignored={list(ignored)})")
    return 0


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--expected", type=Path, required=True)
    parser.add_argument("--actual", type=Path, required=True)
    parser.add_argument("--kind", choices=("auto", "memory", "trace"), default="auto")
    parser.add_argument("--ignore-column", action="append", default=None, help="trace column to ignore; defaults to cycle")
    parser.add_argument("--strict-cycle", action="store_true", help="compare cycle as well as event contents")
    parser.add_argument("--max-differences", type=int, default=10)
    args = parser.parse_args(argv)
    if not args.expected.is_file() or not args.actual.is_file():
        print("[FAIL] expected and actual must both be files", file=sys.stderr)
        return 2
    kind = args.kind
    if kind == "auto":
        kind = "trace" if args.expected.suffix.lower() == ".csv" else "memory"
    ignored = list(args.ignore_column or [])
    if kind == "trace" and not args.strict_cycle and "cycle" not in ignored:
        ignored.append("cycle")
    try:
        if kind == "trace":
            return compare_trace(args.expected, args.actual, ignored, args.max_differences)
        return compare_memory(args.expected, args.actual, args.max_differences)
    except (OSError, ValueError, csv.Error) as exc:
        print(f"[FAIL] unable to compare files: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
