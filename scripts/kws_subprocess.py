"""Bounded EDA process execution with live logs and owned-process cleanup.

Do not use a PIPE with Windows .bat launchers: a surviving grandchild can keep
the pipe open after subprocess.run kills only the launcher on timeout.
"""
from __future__ import annotations

from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import time


class ProcessTreeCleanupError(RuntimeError):
    """The owned process tree was not confirmed terminated; stop the campaign."""


def _terminate_tree(process: subprocess.Popen, log, *, grace_seconds=15):
    if os.name == "nt":
        # The PID comes only from the Popen above, never a name/global search.
        command = ["taskkill", "/PID", str(process.pid), "/T", "/F"]
        result = subprocess.run(
            command, stdout=log, stderr=subprocess.STDOUT, timeout=grace_seconds,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0), check=False)
        if result.returncode != 0:
            raise ProcessTreeCleanupError(
                f"taskkill failed for owned PID {process.pid}: exit {result.returncode}")
    else:
        # start_new_session below assigns this owned process its own group.
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    try:
        process.wait(timeout=grace_seconds)
    except subprocess.TimeoutExpired as exc:
        raise ProcessTreeCleanupError(
            f"owned PID {process.pid} did not exit after tree cleanup") from exc


def tree_hashes(root):
    """Stable relative-name digest map, including added/deleted input files."""
    root = Path(root)
    return {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(root.rglob("*")) if p.is_file()}


def freeze_files(root, destination, names):
    """Retain exact runner/auditor bytes as evidence, not just mutable paths."""
    root, destination = Path(root).resolve(), Path(destination).resolve()
    for name in names:
        if Path(name).is_absolute():
            raise ValueError("snapshot paths must be repository-relative")
        (root / name).resolve().relative_to(root)
        (destination / name).resolve().relative_to(destination)
    payloads = {name: (root / name).read_bytes() for name in names}
    for name, data in payloads.items():
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
    if any((root / name).read_bytes() != data for name, data in payloads.items()):
        raise ValueError("runner sources changed during evidence snapshot")
    return {name: hashlib.sha256(data).hexdigest() for name, data in payloads.items()}


def run_logged(command, cwd, timeout, log_path, *, creationflags=0):
    """Return CompletedProcess; retain log/command JSON even on timeout/error.

    Timeout is always a failure. Cleanup failure raises a different exception
    so callers cannot silently continue launching more simulator processes.
    """
    command = [str(item) for item in command]
    cwd, log_path = Path(cwd).resolve(), Path(log_path).resolve()
    log_path.parent.mkdir(parents=True, exist_ok=True)
    record_path = log_path.with_suffix(".command.json")
    record = {
        "argv": command, "cwd": str(cwd), "timeout_seconds": timeout,
        "started_utc": datetime.now(timezone.utc).isoformat(),
        "timed_out": False, "interrupted": False,
        "returncode": None, "tree_cleanup_confirmed": None,
    }
    started = time.monotonic()
    process = None
    pending_error = None

    def save():
        record_path.write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8")

    save()
    try:
        with log_path.open("wb") as log:
            process = subprocess.Popen(
                command, cwd=cwd, stdout=log, stderr=subprocess.STDOUT,
                creationflags=(creationflags | getattr(subprocess, "CREATE_NO_WINDOW", 0)) if os.name == "nt" else 0,
                start_new_session=os.name != "nt")
            record["launcher_pid"] = process.pid
            save()
            try:
                record["returncode"] = process.wait(timeout=timeout)
            except subprocess.TimeoutExpired as exc:
                record["timed_out"] = True
                pending_error = exc
                try:
                    _terminate_tree(process, log)
                    record["tree_cleanup_confirmed"] = True
                except (OSError, subprocess.TimeoutExpired, ProcessTreeCleanupError) as cleanup:
                    record["tree_cleanup_confirmed"] = False
                    record["cleanup_error"] = str(cleanup)
                    pending_error = ProcessTreeCleanupError(str(cleanup))
                record["returncode"] = process.poll()
            except BaseException as exc:
                # An interrupted parent must not leave an owned simulation.
                record["interrupted"] = isinstance(exc, KeyboardInterrupt)
                try:
                    if process.poll() is None:
                        _terminate_tree(process, log)
                        record["tree_cleanup_confirmed"] = True
                except (OSError, subprocess.TimeoutExpired, ProcessTreeCleanupError) as cleanup:
                    record["tree_cleanup_confirmed"] = False
                    record["cleanup_error"] = str(cleanup)
                    raise ProcessTreeCleanupError(str(cleanup)) from exc
                finally:
                    record["returncode"] = process.poll()
                raise
    except BaseException as exc:
        record["error"] = f"{type(exc).__name__}: {exc}"
        raise
    finally:
        record["elapsed_seconds"] = time.monotonic() - started
        if log_path.exists():
            raw = log_path.read_bytes()
            record["log_bytes"] = len(raw)
            record["log_sha256"] = hashlib.sha256(raw).hexdigest()
        save()
    output = log_path.read_text(encoding="utf-8", errors="replace")
    if pending_error is not None:
        if isinstance(pending_error, subprocess.TimeoutExpired):
            pending_error.output = output
        raise pending_error
    return subprocess.CompletedProcess(command, record["returncode"], output)
