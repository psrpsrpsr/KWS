#!/usr/bin/env python3
"""Freeze streaming RTL and run serial Vivado OOC synthesis at a common budget.

Default: independent NPU and continuous FE, xc7a100tcsg324-1, 100 MHz.
Use --targets npu or frontend for one; --top NAME --filelist PATH for a future
system wrapper. --dry-run only freezes sources and commands, never starts Vivado.
This is FPGA post-synthesis evidence, not routed timing, ASIC area, or power.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path, PureWindowsPath
import re
import shutil
import subprocess
import sys
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
from scripts.kws_subprocess import run_logged, ProcessTreeCleanupError
from scripts.run_kws_stream_rtl import QUIET_TEMPLATE_ROM
RUNNER = "scripts/run_kws_stream_sta.py"
TCL = "scripts/run_kws_stream_sta.tcl"
DEFAULTS = {
    "npu": ("kws_npu_stream_top", "rtl/kws/stream/files.f"),
    "frontend": ("kws_fe_continuous_top", "rtl/kws/frontend/files.f"),
}


def now():
    return datetime.now(timezone.utc).isoformat()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def save(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True, allow_nan=False) + "\n", encoding="utf-8")


def safe(root, name):
    name = name.replace("\\", "/")
    if (not name or Path(name).is_absolute() or PureWindowsPath(name).drive
            or any(p in ("", ".", "..") for p in name.split("/"))):
        raise ValueError("unsafe repository-relative path: " + name)
    path = (root / name).resolve()
    path.relative_to(root.resolve())
    if not path.is_file():
        raise ValueError("missing source: " + name)
    return path


def clean(text):
    return re.sub(r"/\*.*?\*/|//[^\n]*", "", text, flags=re.S)


def collect(root, filelist, top, selected_include=None):
    """Preserve explicit package/module order; freeze recursive literal includes.

    Testbench/simulation files are excluded by path, never replaced with models.
    Every other source in the declared RTL list is retained; synthesis selects
    the top's reachable hierarchy. Unknown instances are blackbox failures.
    """
    ordered, excluded, visited_lists, payloads, origins = [], [], set(), {}, {}

    def capture(name):
        name = name.replace("\\", "/")
        if name in payloads:
            return
        source = selected_include if name == "generated/stream/kws_stream_selected_schedule.svh" else safe(root, name)
        data = source.read_bytes()
        payloads[name] = data
        origins[name] = source.relative_to(root).as_posix()
        body = clean(data.decode("utf-8-sig"))
        if re.search(r'`include\s+(?!")\S', body):
            raise ValueError("nonliteral include cannot be frozen: " + name)
        for include in re.findall(r'`include\s+"([^"]+)"', body):
            if include == QUIET_TEMPLATE_ROM:
                continue  # The default STA build leaves the quiet-template define unset.
            if include == "generated/stream/kws_stream_selected_schedule.svh":
                if selected_include is not None:
                    capture(include)
                continue
            options = [include, (Path(name).parent / include).as_posix()]
            for option in options:
                try:
                    safe(root, option)
                    break
                except (ValueError, OSError):
                    pass
            else:
                raise ValueError(f"missing include {include} in {name}")
            capture(option)

    def read_list(name):
        if name in visited_lists:
            raise ValueError("recursive/duplicate filelist: " + name)
        visited_lists.add(name)
        data = safe(root, name).read_bytes()
        payloads[name] = data
        origins[name] = name
        for raw in data.decode("utf-8-sig").splitlines():
            line = raw.split("//", 1)[0].split("#", 1)[0].strip().replace("\\", "/")
            if not line:
                continue
            if line.startswith("-f "):
                read_list(line[3:].strip())
                continue
            if line.startswith(("+", "-")):
                raise ValueError("unsupported filelist directive; use root-relative sources: " + line)
            path = safe(root, line)
            if any(p.lower() in {"tb", "sim", "testbench", "tests"} for p in Path(line).parts):
                excluded.append(line)
                continue
            if path.suffix.lower() not in {".sv", ".v"}:
                raise ValueError("non-RTL filelist entry: " + line)
            if line not in ordered:
                ordered.append(line)
                capture(line)

    read_list(filelist)
    if not any(re.search(r"\bmodule\s+" + re.escape(top) + r"\b", clean(payloads[n].decode("utf-8-sig"))) for n in ordered):
        raise ValueError("top not declared in retained RTL: " + top)
    return dict(sources=ordered, excluded=excluded, payloads=payloads, origins=origins)


def snapshot(root, work, targets, selected_include=None):
    if work.is_symlink() or (work.exists() and any(work.iterdir())):
        raise ValueError("run directory must be new or empty: " + str(work))
    sets = {alias: collect(root, f, top, selected_include) for alias, (top, f) in targets.items()}
    payloads = {name: safe(root, name).read_bytes() for name in (
        RUNNER, TCL, "scripts/kws_subprocess.py", "scripts/run_kws_stream_rtl.py")}
    origins = {name:name for name in payloads}
    for group in sets.values():
        for name, data in group["payloads"].items():
            if name in payloads and data != payloads[name]:
                raise ValueError("source changed during snapshot: " + name)
            payloads[name] = data
            origins[name] = group["origins"][name]
    if any(safe(root, origins[n]).read_bytes() != b for n, b in payloads.items()):
        raise ValueError("source changed during snapshot")
    frozen = work / "source"
    frozen.mkdir(parents=True, exist_ok=False)
    files, target_records = [], {}
    for name, data in sorted(payloads.items()):
        dest = frozen / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        files.append(dict(path=name, source_path=origins[name], bytes=len(data), sha256=sha(data)))
    for alias, group in sets.items():
        filelist = "sources_" + alias + ".f"
        data = ("\n".join(group["sources"]) + "\n").encode()
        (frozen / filelist).write_bytes(data)
        target_records[alias] = dict(top=targets[alias][0], input_filelist=targets[alias][1],
                                    filelist=filelist, filelist_sha256=sha(data),
                                    sources=group["sources"], excluded=group["excluded"])
    manifest = dict(format="kws_stream_sta_snapshot", version=1, created_utc=now(),
                    source_root=str(root), snapshot_root=str(frozen.resolve()),
                    files=files, targets=target_records)
    save(work / "manifest.json", manifest)
    return manifest


def metrics(path):
    result = {}
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        key, value = line.split("\t", 1)
        if not key or key in result:
            raise ValueError("duplicate/empty metric: " + key)
        result[key] = value
    return result


def utilization(path):
    names = {"Slice LUTs": "slice_luts", "Slice Registers": "slice_registers",
             "LUT as Memory": "lut_as_memory", "RAMB36/FIFO": "ramb36",
             "RAMB18": "ramb18", "DSPs": "dsp_blocks"}
    result = {}
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        cols = [c.strip() for c in line.split("|")]
        if len(cols) > 3 and cols[1].rstrip("*") in names:
            key = names[cols[1].rstrip("*")]
            if key in result or not re.fullmatch(r"\d+", cols[2]):
                raise ValueError("invalid utilization count: " + line)
            result[key] = int(cols[2])
    if set(result) != set(names.values()):
        raise ValueError("incomplete utilization report: " + str(path))
    result["bram_36k_equivalent_tiles"] = result["ramb36"] + result["ramb18"] / 2
    return result


def positive(value):
    number = float(value)
    if not math.isfinite(number) or number <= 0:
        raise argparse.ArgumentTypeError("must be positive and finite")
    return number


def run(args):
    if bool(args.top) != bool(args.filelist):
        raise ValueError("--top and --filelist must be supplied together")
    if args.top and not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", args.top):
        raise ValueError("invalid top identifier")
    targets = {"custom": (args.top, args.filelist)} if args.top else {a: DEFAULTS[a] for a in dict.fromkeys(args.targets)}
    work = args.run_dir or ROOT / "build" / ("kws-stream-sta-" + time.strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:8])
    if not work.is_absolute():
        work = ROOT / work
    work = work.resolve()
    work.relative_to(ROOT.resolve())
    selected = getattr(args, "schedule_include", None)
    legacy = getattr(args, 'legacy_profile', False)
    if selected and legacy:
        raise ValueError('legacy profile and explicit ROM are mutually exclusive')
    selection = None
    if selected:
        selected = (ROOT/selected).resolve()
        selected.relative_to(ROOT.resolve())
    if selected or any(top != 'kws_fe_continuous_top' for top, _ in targets.values()):
        from scripts.run_kws_stream_rtl import validate_schedule_selection, default_fixture
        fixture = args.fixture or default_fixture(legacy=legacy)
        selection = validate_schedule_selection((ROOT/fixture).resolve(), selected, legacy=legacy)
    manifest = snapshot(ROOT, work, targets, selected)
    manifest["schedule_selection"] = selection
    save(work/"manifest.json", manifest)
    frozen = Path(manifest["snapshot_root"])
    executable = shutil.which(args.vivado_bin) or args.vivado_bin
    if not args.dry_run and not Path(executable).is_file():
        raise ValueError("Vivado executable missing: " + executable)
    summary = dict(format="kws_stream_sta_run", version=1, started_utc=now(),
                   part=args.part, period_ns=args.period_ns, threads=1,
                   scope="FPGA independent-top OOC post-synthesis estimate; not ASIC area, power, post-route timing, or system signoff",
                   boundary_budget="provisional synchronous IO max 2 ns / input min 0.2 ns / output min -0.2 ns; setup uncertainty 0.2 ns, hold 0.1 ns",
                   macro_scope="external Macro behavior/analog arrays are not synthesized; NPU result covers its digital RTL interface only",
                   timing_exceptions="none; reset input is constrained without false path",
                   timing_closure="not_claimed", dry_run=args.dry_run, targets=[], shared_workspace_changed=[])
    summary["schedule_selection"] = selection
    summary_path = work / "summary.json"
    failed = False
    interrupted = False
    print("OUTPUT=" + str(work), flush=True)
    summary["execution_status"] = "dry_run" if args.dry_run else "running"
    save(summary_path, summary)
    try:
        for alias, target in manifest["targets"].items():
            reports = work / "reports" / alias
            reports.mkdir(parents=True)
            command = [str(executable), "-mode", "batch", "-notrace", "-source", str(frozen / TCL),
                       "-log", str(reports / "vivado.log"), "-journal", str(reports / "vivado.jou"),
                       "-tclargs", str(frozen), str(reports), target["top"], args.part,
                       str(args.period_ns), str(frozen / target["filelist"])]
            if selected:
                command.append("1")
            elif legacy:
                command.append("2")
            item = dict(alias=alias, top=target["top"], command=command, reports=str(reports),
                        command_record=str(reports / "launcher.command.json"),
                        execution_status="dry_run" if args.dry_run else "running")
            summary["targets"].append(item)
            save(summary_path, summary)
            if args.dry_run:
                print(alias + ": frozen, no Vivado launched", flush=True)
                continue
            started = time.monotonic()
            flags = getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0) if os.name == "nt" else 0
            try:
                result = run_logged(command, frozen, args.timeout_seconds,
                                    reports / "launcher.log", creationflags=flags)
                item["returncode"] = result.returncode
                item["metrics"] = metrics(reports / "metrics.tsv") if (reports / "metrics.tsv").is_file() else {}
                item["execution_status"] = "completed" if (result.returncode == 0 and item["metrics"].get("status") == "completed") else "failed"
                if item["execution_status"] == "completed":
                    item["utilization_sites"] = utilization(reports / "utilization.rpt")
                warnings = [line for line in result.stdout.splitlines()
                            if re.match(r"^(?:CRITICAL WARNING|WARNING|ERROR):", line)]
                (reports / "warnings.txt").write_text("\n".join(warnings) + "\n", encoding="utf-8")
                item["warning_count"] = sum(s.startswith("WARNING:") for s in warnings)
                item["critical_warning_count"] = sum(s.startswith("CRITICAL WARNING:") for s in warnings)
                item["error_count"] = sum(s.startswith("ERROR:") for s in warnings)
            except (ProcessTreeCleanupError, subprocess.TimeoutExpired):
                # Never launch another target after unconfirmed tree cleanup.
                item["execution_status"] = "failed"
                raise
            except (OSError, ValueError) as error:
                item["execution_status"] = "failed"
                item["error"] = str(error)
            finally:
                item["elapsed_seconds"] = round(time.monotonic() - started, 3)
                record = reports / "launcher.command.json"
                if record.is_file():
                    item["process"] = json.loads(record.read_text(encoding="utf-8"))
                save(summary_path, summary)
            failed |= item["execution_status"] != "completed"
            print(alias + ": " + item["execution_status"], flush=True)
    except KeyboardInterrupt:
        interrupted = True
        summary["error"] = "KeyboardInterrupt"
        if summary["targets"]:
            summary["targets"][-1]["execution_status"] = "interrupted"
    except (OSError, ValueError, ProcessTreeCleanupError, subprocess.TimeoutExpired) as error:
        failed = True
        summary["error"] = f"{type(error).__name__}: {error}"
        if summary["targets"]:
            summary["targets"][-1]["execution_status"] = "failed"
    finally:
        for item in manifest["files"]:
            current = ROOT / item.get("source_path", item["path"])
            if not current.is_file() or sha(current.read_bytes()) != item["sha256"]:
                summary["shared_workspace_changed"].append(item["path"])
            saved = frozen / item["path"]
            if not saved.is_file() or sha(saved.read_bytes()) != item["sha256"]:
                failed = True
                summary.setdefault("frozen_input_errors", []).append(item["path"])
        for target in manifest["targets"].values():
            saved = frozen / target["filelist"]
            if not saved.is_file() or sha(saved.read_bytes()) != target["filelist_sha256"]:
                failed = True
                summary.setdefault("frozen_input_errors", []).append(target["filelist"])
        summary["execution_status"] = "interrupted" if interrupted else "failed" if failed else "dry_run" if args.dry_run else "completed"
        summary["finished_utc"] = now()
        save(summary_path, summary)
        print("SUMMARY=" + str(summary_path), flush=True)
    return 130 if interrupted else int(failed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--targets", nargs="+", choices=DEFAULTS, default=list(DEFAULTS))
    parser.add_argument("--top")
    parser.add_argument("--filelist")
    parser.add_argument("--part", default="xc7a100tcsg324-1")
    parser.add_argument("--period-ns", type=positive, default=10.0)
    parser.add_argument("--timeout-seconds", type=positive, default=7200)
    parser.add_argument("--vivado-bin", default="E:/vivado2021.1/Vivado/2021.1/bin/vivado.bat")
    parser.add_argument("--run-dir", type=Path)
    profile = parser.add_mutually_exclusive_group()
    profile.add_argument("--schedule-include", type=Path,
                         help="Override the default VB31 generated ROM")
    profile.add_argument("--legacy-profile", action="store_true",
                         help="Build the historical noncausal regression profile")
    parser.add_argument("--fixture", type=Path,
                        help="Schedule/model fixture; default V3 stream_r1 (legacy with --legacy-profile)")
    parser.add_argument("--dry-run", action="store_true")
    try:
        return run(parser.parse_args())
    except (OSError, ValueError) as error:
        print("stream STA runner error: " + str(error), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
