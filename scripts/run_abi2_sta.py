#!/usr/bin/env python3
"""Freeze ABI2 sources and run isolated, sequential Vivado OOC timing baselines.

These are FPGA synthesis estimates, not ASIC or post-route signoff. A completed
tool invocation never implies timing closure. No MCP exceptions are added here.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path, PureWindowsPath
import shutil
import subprocess
import sys
import time
import uuid


ROOT = Path(__file__).resolve().parents[1]
FILELIST = "rtl/v1/abi2/files.f"
TCL = "scripts/check_abi2_sta.tcl"
XDC = "constraints/abi2_100mhz_ooc.xdc"
TOPS = {
    "nfu": "abi2_nfu_engine",
    "postop": "abi2_shared_postop",
    "fabric": "abi2_execute_fabric",
    "core": "abi2_kws_core",
}


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def write_json(path: Path, data: object) -> None:
    path.write_text(json.dumps(data, indent=2, sort_keys=True, allow_nan=False) + "\n",
                    encoding="utf-8")


def source_path(root: Path, relative: str) -> tuple[str, Path]:
    """Reject absolute paths, traversal, and symlinks escaping the source root."""
    normalized = relative.replace("\\", "/")
    parts = normalized.split("/")
    if (not normalized or Path(normalized).is_absolute()
            or PureWindowsPath(normalized).drive or ".." in parts
            or any(part in ("", ".") for part in parts)):
        raise ValueError(f"unsafe source path: {relative!r}")
    candidate = (root / normalized).resolve()
    try:
        candidate.relative_to(root.resolve())
    except ValueError as exc:
        raise ValueError(f"source escapes repository: {relative!r}") from exc
    if not candidate.is_file():
        raise ValueError(f"source file is missing: {relative}")
    return normalized, candidate


def git_state(root: Path) -> dict[str, object]:
    result: dict[str, object] = {}
    for key, arguments in (
        ("head", ["rev-parse", "HEAD"]),
        ("status_porcelain", ["status", "--porcelain=v1", "--untracked-files=normal"]),
    ):
        try:
            command = subprocess.run(["git", "-C", str(root), *arguments],
                                     capture_output=True, text=True, check=False,
                                     encoding="utf-8", errors="replace")
            result[key] = command.stdout.rstrip() if command.returncode == 0 else None
            if command.returncode:
                result[f"{key}_error"] = command.stderr.strip()
        except OSError as exc:
            result[key] = None
            result[f"{key}_error"] = str(exc)
    result["dirty"] = (bool(result["status_porcelain"])
                       if result.get("status_porcelain") is not None else None)
    return result


def create_snapshot(root: Path, run_dir: Path) -> dict[str, object]:
    """Copy exact bytes once; a new/empty run directory is required, never erased."""
    root = root.resolve()
    if run_dir.is_symlink():
        raise ValueError("run directory must not be a symlink")
    run_dir = run_dir.resolve()
    if run_dir.exists() and (not run_dir.is_dir() or any(run_dir.iterdir())):
        raise ValueError(f"refusing to reuse nonempty run directory: {run_dir}")

    _, filelist_path = source_path(root, FILELIST)
    filelist_bytes = filelist_path.read_bytes()
    names = [FILELIST, TCL, XDC]
    for line in filelist_bytes.decode("utf-8-sig").splitlines():
        line = line.strip()
        if line and not line.startswith(("#", "//")):
            names.append(line)

    # Validate and collect before creating any output. Hash the exact copied
    # bytes rather than re-reading a potentially changing working tree later.
    payloads: dict[str, bytes] = {}
    paths: dict[str, Path] = {}
    for name in names:
        normalized, path = source_path(root, name)
        payloads[normalized] = filelist_bytes if normalized == FILELIST else path.read_bytes()
        paths[normalized] = path
    source_git = git_state(root)
    if any(paths[name].read_bytes() != payload for name, payload in payloads.items()):
        raise ValueError("source files changed while snapshotting; retry with a new run directory")

    run_dir.mkdir(parents=True, exist_ok=True)
    snapshot = run_dir / "snapshot"
    snapshot.mkdir()
    files = []
    for name, payload in payloads.items():
        destination = snapshot / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(payload)
        files.append({"path": name, "bytes": len(payload),
                      "sha256": hashlib.sha256(payload).hexdigest()})
    manifest: dict[str, object] = {
        "format": "abi2_sta_snapshot", "version": 1,
        "created_utc": utc_now(), "source_root": str(root),
        "snapshot_root": str(snapshot), "git": source_git, "files": files,
        "note": "Per-file SHA256 identifies exact working-tree inputs; dirty HEAD alone does not.",
    }
    write_json(run_dir / "manifest.json", manifest)
    return manifest


def finite_positive(value: str) -> float:
    number = float(value)
    if not math.isfinite(number) or number <= 0:
        raise argparse.ArgumentTypeError("must be finite and greater than zero")
    return number


def positive_integer(value: str) -> int:
    number = int(value)
    if not 1 <= number <= 8:
        raise argparse.ArgumentTypeError("must be between 1 and 8")
    return number


def argument_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tops", nargs="+", choices=TOPS, default=["nfu", "postop", "core"])
    parser.add_argument("--part", default="xc7a100tcsg324-1")
    parser.add_argument("--period-ns", type=finite_positive, default=10.0)
    parser.add_argument("--threads", type=positive_integer, default=1)
    parser.add_argument("--vivado-bin", help="Vivado executable; otherwise discover PATH or local 2021.1 install")
    parser.add_argument("--run-dir", type=Path)
    parser.add_argument("--dry-run", action="store_true")
    return parser


def vivado_command(vivado_bin: str, snapshot: Path, report_dir: Path,
                   top: str, part: str, period_ns: float, threads: int) -> list[str]:
    return [vivado_bin, "-mode", "batch", "-notrace",
            "-source", str(snapshot / TCL),
            "-log", str(report_dir / "vivado.log"),
            "-journal", str(report_dir / "vivado.jou"),
            "-tclargs", str(snapshot), str(report_dir), top, part,
            format(period_ns, ".12g"), str(threads)]


def resolve_vivado(requested: str | None) -> str:
    if requested:
        resolved = shutil.which(requested) or requested
    else:
        resolved = shutil.which("vivado")
        if not resolved:
            candidates = []
            if os.environ.get("XILINX_VIVADO"):
                candidates.append(Path(os.environ["XILINX_VIVADO"]) / "bin" / "vivado.bat")
            candidates.append(Path("E:/vivado2021.1/Vivado/2021.1/bin/vivado.bat"))
            resolved = next((str(path) for path in candidates if path.is_file()), "vivado")
    return str(Path(resolved).resolve()) if Path(resolved).is_file() else resolved


def read_metrics(path: Path) -> dict[str, str]:
    """Preserve tool metric values (including negative slack and NA) verbatim."""
    metrics: dict[str, str] = {}
    for number, line in enumerate(path.read_text(encoding="utf-8-sig").splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        fields = line.split("\t", 1)
        if len(fields) != 2 or not fields[0] or fields[0] in metrics:
            raise ValueError(f"invalid/duplicate metric in {path.name}:{number}")
        key, value = fields
        if key == "key" and value == "value":
            continue
        metrics[key] = value
    if not metrics:
        raise ValueError("metrics.tsv contains no metrics")
    return metrics


def run(args: argparse.Namespace, root: Path = ROOT) -> int:
    root = root.resolve()
    run_dir = args.run_dir
    if run_dir is None:
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        run_dir = root / "build" / "abi2-sta" / f"{stamp}-{uuid.uuid4().hex[:12]}"
    elif not run_dir.is_absolute():
        run_dir = root / run_dir
    # create_snapshot checks an explicitly supplied symlink before resolution.
    manifest = create_snapshot(root, run_dir)
    run_dir = run_dir.resolve()
    snapshot = Path(str(manifest["snapshot_root"]))
    summary: dict[str, object] = {
        "format": "abi2_sta_run", "version": 1, "started_utc": utc_now(),
        "run_dir": str(run_dir), "manifest": str(run_dir / "manifest.json"),
        "dry_run": args.dry_run, "part": args.part, "period_ns": args.period_ns,
        "threads": args.threads, "targets": [], "execution_status": "running",
        "timing_assessment": "not_assessed_by_runner",
        "scope": "Vivado out-of-context FPGA synthesis estimate; not ASIC or post-route signoff",
    }
    summary_path = run_dir / "summary.json"
    write_json(summary_path, summary)
    any_failure = False
    resolved_vivado = resolve_vivado(args.vivado_bin)
    targets = list(dict.fromkeys(args.tops))
    for index, alias in enumerate(targets, 1):
        top = TOPS[alias]
        report_dir = run_dir / "reports" / alias
        report_dir.mkdir(parents=True)
        command = vivado_command(resolved_vivado, snapshot, report_dir, top,
                                 args.part, args.period_ns, args.threads)
        result: dict[str, object] = {"alias": alias, "top": top,
                                    "report_dir": str(report_dir), "command": command,
                                    "execution_status": "dry_run" if args.dry_run else "running"}
        summary["targets"].append(result)
        write_json(summary_path, summary)
        print(f"[{index}/{len(targets)}] {top}: "
              f"{'dry run' if args.dry_run else 'starting'}", flush=True)
        print(subprocess.list2cmdline(command), flush=True)
        if args.dry_run:
            continue
        started = time.monotonic()
        try:
            creationflags = (getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0)
                             if os.name == "nt" else 0)
            # No short timeout or broad process cleanup: only this invocation is
            # started, sequentially. Its output never shares existing build logs.
            with (report_dir / "launcher.log").open("w", encoding="utf-8") as logfile:
                completed = subprocess.run(command, cwd=snapshot, stdout=logfile,
                                           stderr=subprocess.STDOUT, check=False,
                                           creationflags=creationflags)
            result["returncode"] = completed.returncode
            result["execution_status"] = ("completed" if completed.returncode == 0 else "failed")
            metrics_path = report_dir / "metrics.tsv"
            if metrics_path.is_file():
                result["metrics"] = read_metrics(metrics_path)
                if result["metrics"].get("status") != "completed":
                    result["execution_status"] = "failed"
                    result["error"] = "metrics.tsv does not explicitly report status=completed"
            elif completed.returncode == 0:
                result["execution_status"] = "incomplete"
                result["error"] = "Vivado exited zero but metrics.tsv is missing"
        except (OSError, ValueError) as exc:
            result["execution_status"] = "failed"
            result["error"] = str(exc)
        result["elapsed_seconds"] = round(time.monotonic() - started, 3)
        any_failure |= result["execution_status"] != "completed"
        write_json(summary_path, summary)
        print(f"[{index}/{len(targets)}] {top}: {result['execution_status']}; "
              f"reports: {report_dir}", flush=True)
    summary["execution_status"] = ("dry_run" if args.dry_run else
                                   "failed" if any_failure else "completed")
    summary["finished_utc"] = utc_now()
    write_json(summary_path, summary)
    print(f"Summary: {summary_path}", flush=True)
    return 1 if any_failure else 0


def main(argv: list[str] | None = None) -> int:
    args = argument_parser().parse_args(argv)
    try:
        return run(args)
    except (OSError, ValueError) as exc:
        print(f"ABI2 STA runner error: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
