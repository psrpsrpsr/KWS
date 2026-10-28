#!/usr/bin/env python3
"""Immutable FE-only Vivado OOC synthesis/timing estimates, never ASIC signoff.

Freeze the selected tops' RTL dependency closure including recursive .svh files.
No UVM files or historical whole-repository protection lists are consulted.
Negative slack is retained, not interpreted as a failed tool execution.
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
TCL = "scripts/check_kws_fe_sta.tcl"
XDC = "constraints/kws_fe_100mhz_ooc.xdc"
RUNNER = "scripts/run_kws_fe_sta.py"
TOPS = {"mul32": "kws_fe_mul32", "rne": "kws_fe_rne_sat",
        "local": "kws_fe_local_top", "axi": "kws_fe_axi_top",
        "axil": "kws_fe_axil_top", "local_stream": "kws_fe_local_top",
        "axi_stream": "kws_fe_axi_stream_top", "axil_stream": "kws_fe_axil_stream_top",
        "pcm_store": "kws_fe_sample_store",
        "pcm_ring": "kws_fe_pcm_ring"}
GENERICS = {"local_stream": "STREAM_PCM=1"}
# Windows vendor .bat argument forwarding may split an unquoted '=' token.
# Pass a closed selector alphabet, then reconstruct the HDL generic in Tcl.
GENERIC_SELECTORS = {"none": "none", "STREAM_PCM=1": "stream_pcm_on"}


def utc_now():
    return datetime.now(timezone.utc).isoformat()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2, sort_keys=True, allow_nan=False) + "\n",
                    encoding="utf-8")


def safe_source(root, name):
    name = name.replace("\\", "/")
    if (not name or Path(name).is_absolute() or PureWindowsPath(name).drive
            or any(p in ("", ".", "..") for p in name.split("/"))):
        raise ValueError("unsafe source path: " + name)
    path = (root / name).resolve()
    path.relative_to(root.resolve())
    if not path.is_file():
        raise ValueError("missing source: " + name)
    return path


def no_comments(text):
    return re.sub(r"/\*.*?\*/|//[^\n]*", "", text, flags=re.S)


def source_closure(root, selected):
    """Resolve known FE module references, and literal include files recursively.

    Reference matching is deliberately conservative: any other known module
    identifier in comment-free source is retained, not just a fragile instance
    regex. Unknown module instances remain Vivado blackbox failures.
    """
    candidates = sorted((p for directory in ('rtl/v1/frontend','rtl/kws/frontend') for p in (root/directory).glob('*.sv')))
    candidates.append(root / "rtl/kws/control/abi2_axil_adapter.sv")
    modules, bodies = {}, {}
    for path in candidates:
        name = path.relative_to(root).as_posix()
        body = no_comments(path.read_text(encoding="utf-8-sig"))
        bodies[name] = body
        for module in re.findall(r"\bmodule\s+(\w+)", body):
            if module in modules:
                raise ValueError("duplicate module " + module)
            modules[module] = name
    closures = {}
    for alias in selected:
        visited = set()
        def visit(name):
            if name in visited:
                return
            visited.add(name)
            path = safe_source(root, name)
            body = bodies.get(name)
            if body is None:
                body = no_comments(path.read_text(encoding="utf-8-sig"))
            for identifier in set(re.findall(r"\b\w+\b", body)) & modules.keys():
                visit(modules[identifier])
            for include in re.findall(r'`include\s+"([^"]+)"', body):
                options = [include, (Path(name).parent / include).as_posix()]
                matched = None
                for option in options:
                    try:
                        safe_source(root, option)
                        matched = option
                        break
                    except (ValueError, OSError):
                        pass
                if matched is None:
                    raise ValueError(f"missing include {include} from {name}")
                visit(matched)
        visit(modules[TOPS[alias]])
        closures[alias] = sorted(visited)
    return closures


def snapshot(root, run_dir, selected):
    if run_dir.is_symlink() or (run_dir.exists() and any(run_dir.iterdir())):
        raise ValueError("refusing nonempty/symlink run directory: " + str(run_dir))
    closures = source_closure(root, selected)
    names = sorted({TCL, XDC, RUNNER}.union(*(set(x) for x in closures.values())))
    payloads = {name: safe_source(root, name).read_bytes() for name in names}
    # Detect changes while collecting the closure and exact bytes.
    if closures != source_closure(root, selected):
        raise ValueError("dependency closure changed during snapshot")
    if any(safe_source(root, n).read_bytes() != b for n, b in payloads.items()):
        raise ValueError("source changed during snapshot")
    frozen = run_dir / "snapshot"
    frozen.mkdir(parents=True, exist_ok=False)
    files = []
    for name, data in payloads.items():
        destination = frozen / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(data)
        files.append(dict(path=name, bytes=len(data), sha256=digest(data)))
    filelists = {}
    for alias, names in closures.items():
        relative = "fe_sources_" + alias + ".f"
        data = ("\n".join(n for n in names if n.endswith(".sv")) + "\n").encode()
        (frozen / relative).write_bytes(data)
        filelists[alias] = dict(path=relative, sha256=digest(data))
    manifest = dict(format="kws_fe_sta_snapshot", version=1, created_utc=utc_now(),
                    source_root=str(root), snapshot_root=str(frozen.resolve()),
                    files=files, dependencies=closures, filelists=filelists,
                    selected_generics={alias: GENERICS.get(alias, "none") for alias in selected},
                    note="Exact selected-top closure; no UVM/NPU-core snapshot or write.")
    write_json(run_dir / "manifest.json", manifest)
    return manifest


def metrics_read(path):
    result = {}
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        if not line or line.startswith("#"):
            continue
        key, value = line.split("\t", 1)
        if not key or key in result:
            raise ValueError("invalid or duplicate metric: " + key)
        result[key] = value
    return result


def utilization_read(path):
    """Use report_utilization site counts, not raw LUT primitive counts.

    Multiple LUT5/LUT6 primitives can be packed into one Slice LUT. RAMB36 and
    RAMB18 counts are also separate so a mixed total is not called BRAM tiles.
    """
    required = {"Slice LUTs": "slice_luts", "Slice Registers": "slice_registers",
                "LUT as Memory": "lut_as_memory", "RAMB36/FIFO": "ramb36",
                "RAMB18": "ramb18", "DSPs": "dsp_blocks"}
    result = {}
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        columns = [field.strip() for field in line.split("|")]
        if len(columns) < 4:
            continue
        label = columns[1].rstrip("*")
        if label not in required:
            continue
        key = required[label]
        if key in result or not re.fullmatch(r"[0-9]+", columns[2]):
            raise ValueError("duplicate/invalid utilization count: " + label)
        result[key] = int(columns[2])
    if set(result) != set(required.values()):
        raise ValueError("incomplete utilization site counts in " + str(path))
    result["bram_36k_equivalent_tiles"] = result["ramb36"] + result["ramb18"] / 2
    return result


def path_breakdown(path):
    """Read first/worst reported path; pre-place routing is an estimate."""
    text = path.read_text(encoding="utf-8-sig")
    match = re.search(r"Data Path Delay:\s*([0-9.]+)ns\s*\(logic\s+([0-9.]+)ns"
                      r"\s*\(([0-9.]+)%\)\s+route\s+([0-9.]+)ns\s*\(([0-9.]+)%\)\)", text)
    if not match:
        raise ValueError("missing timing path logic/routing breakdown: " + str(path))
    return dict(zip(("datapath_ns", "logic_ns", "logic_percent",
                     "estimated_route_ns", "estimated_route_percent"),
                    map(float, match.groups())))


def resolve_vivado(requested):
    if requested:
        candidate = shutil.which(requested) or requested
    else:
        candidate = "E:/vivado2021.1/Vivado/2021.1/bin/vivado.bat"
    if not Path(candidate).is_file():
        raise ValueError("Vivado executable not found: " + candidate)
    return str(Path(candidate).resolve())


def positive_float(value):
    number = float(value)
    if not math.isfinite(number) or number <= 0:
        raise argparse.ArgumentTypeError("must be positive and finite")
    return number


def run(args):
    root = ROOT.resolve()
    targets = list(dict.fromkeys(args.tops))
    work = args.run_dir or root / "build/kws-fe-sta" / (
        datetime.now().strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:8])
    if not work.is_absolute():
        work = root / work
    manifest = snapshot(root, work, targets)
    work = work.resolve()
    frozen = Path(manifest["snapshot_root"])
    summary = dict(format="kws_fe_sta_run", version=1, started_utc=utc_now(),
                   run_dir=str(work), manifest=str(work / "manifest.json"),
                   part=args.part, period_ns=args.period_ns, threads=args.threads,
                   execution_status="running", dry_run=args.dry_run, targets=[],
                   scope="Vivado FPGA OOC post-synthesis estimate; not ASIC, post-route, or signoff",
                   timing_closure="not_claimed", shared_workspace_changed=[])
    summary_path = work / "summary.json"
    write_json(summary_path, summary)
    print("OUTPUT=" + str(work), flush=True)
    executable = resolve_vivado(args.vivado_bin)
    failed = False
    for alias in targets:
        reports = work / "reports" / alias
        reports.mkdir(parents=True)
        command = [executable, "-mode", "batch", "-notrace", "-source", str(frozen / TCL),
                   "-log", str(reports / "vivado.log"), "-journal", str(reports / "vivado.jou"),
                   "-tclargs", str(frozen), str(reports), TOPS[alias], args.part,
                   str(args.period_ns), str(args.threads), str(frozen / manifest["filelists"][alias]["path"]),
                   GENERIC_SELECTORS[manifest["selected_generics"][alias]]]
        item = dict(alias=alias, top=TOPS[alias], generic=manifest["selected_generics"][alias],
                    generic_selector=GENERIC_SELECTORS[manifest["selected_generics"][alias]],
                    command=command, report_dir=str(reports),
                    execution_status="dry_run" if args.dry_run else "running")
        summary["targets"].append(item)
        write_json(summary_path, summary)
        print(alias + ": " + item["execution_status"], flush=True)
        if args.dry_run:
            continue
        started = time.monotonic()
        try:
            flags = (getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0)
                     | getattr(subprocess, "CREATE_NO_WINDOW", 0)) if os.name == "nt" else 0
            with (reports / "launcher.log").open("w", encoding="utf-8") as log:
                process = subprocess.Popen(command, cwd=frozen, stdout=log,
                                           stderr=subprocess.STDOUT, creationflags=flags)
                item["launcher_pid"] = process.pid
                write_json(summary_path, summary)
                try:
                    item["returncode"] = process.wait(timeout=args.timeout_seconds)
                except subprocess.TimeoutExpired:
                    item["timeout"] = True
                    # Only terminate this runner-owned process tree, never a name/glob.
                    if os.name == "nt":
                        subprocess.run(["taskkill", "/PID", str(process.pid), "/T", "/F"],
                                       stdout=log, stderr=subprocess.STDOUT, check=False,
                                       creationflags=flags)
                    else:
                        process.kill()
                    item["returncode"] = process.wait()
            metric_file = reports / "metrics.tsv"
            item["metrics"] = metrics_read(metric_file) if metric_file.is_file() else {}
            item["execution_status"] = ("completed" if item["returncode"] == 0
                                        and item["metrics"].get("status") == "completed"
                                        and not item.get("timeout") else "failed")
            if item["execution_status"] == "completed":
                item["utilization_sites"] = utilization_read(reports / "utilization.rpt")
                item["resource_count_note"] = (
                    "utilization_sites uses report_utilization Slice LUT/FF sites; "
                    "metrics.*_primitives counts raw mapped primitives, not Slice LUTs. "
                    "RAMB36 and RAMB18 are separate; these are FPGA estimates, not ASIC area.")
                item["setup_path_breakdown"] = path_breakdown(reports / "setup_paths.rpt")
                item["register_setup_path_breakdown"] = path_breakdown(
                    reports / "register_setup_paths.rpt")
            logtext = (reports / "launcher.log").read_text(encoding="utf-8", errors="replace")
            warnings = [line for line in logtext.splitlines()
                        if re.match(r"^(?:CRITICAL WARNING|WARNING|ERROR):", line)]
            (reports / "warnings.txt").write_text("\n".join(warnings) + "\n", encoding="utf-8")
            item["warning_count"] = sum(x.startswith("WARNING:") for x in warnings)
            item["critical_warning_count"] = sum(x.startswith("CRITICAL WARNING:") for x in warnings)
            item["error_count"] = sum(x.startswith("ERROR:") for x in warnings)
        except (ValueError, OSError) as error:
            item["execution_status"] = "failed"
            item["error"] = str(error)
        item["elapsed_seconds"] = round(time.monotonic() - started, 3)
        failed |= item["execution_status"] != "completed"
        write_json(summary_path, summary)
        print(alias + ": " + item["execution_status"] + "; reports=" + str(reports), flush=True)
    # Frozen inputs are authoritative; concurrent later RTL edits are disclosed,
    # not confused with simulator/tool inputs or unrelated UVM changes.
    for item in manifest["files"]:
        current = root / item["path"]
        if not current.is_file() or digest(current.read_bytes()) != item["sha256"]:
            summary["shared_workspace_changed"].append(item["path"])
        if digest((frozen / item["path"]).read_bytes()) != item["sha256"]:
            failed = True
            summary.setdefault("frozen_input_errors", []).append(item["path"])
    for record in manifest["filelists"].values():
        if digest((frozen / record["path"]).read_bytes()) != record["sha256"]:
            failed = True
            summary.setdefault("frozen_input_errors", []).append(record["path"])
    summary["execution_status"] = "failed" if failed else "dry_run" if args.dry_run else "completed"
    summary["finished_utc"] = utc_now()
    write_json(summary_path, summary)
    print("SUMMARY=" + str(summary_path), flush=True)
    return int(failed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tops", nargs="+", choices=TOPS, default=["mul32", "rne", "local", "axil"])
    parser.add_argument("--part", default="xc7a100tcsg324-1")
    parser.add_argument("--period-ns", type=positive_float, default=10.0)
    parser.add_argument("--threads", type=int, choices=[1], default=1)
    parser.add_argument("--timeout-seconds", type=positive_float, default=7200)
    parser.add_argument("--vivado-bin")
    parser.add_argument("--run-dir", type=Path)
    parser.add_argument("--dry-run", action="store_true")
    try:
        return run(parser.parse_args())
    except (ValueError, OSError) as error:
        print("FE STA runner error: " + str(error), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
