"""Freeze and run local SoC merge directed tests with one XSim compilation.

No installed simulator, historical fixture or report directory is inferred from
an earlier PASS. Every invocation requires a new output directory. The report
records exact production/TB/header bytes, tool identity, commands, logs and PASS
markers; failures and timed-out processes are retained.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time

ROOT = Path(__file__).resolve().parents[2]
SOC = ROOT / "soc/pulp_npu_v2"
BENCH = Path("tb/v1/soc/merge_r1")
ALL = ("protocol", "resource", "cu", "irq", "writer", "guard", "udma", "padframe", "i2s")
AUTO = "soc/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/autonomy/"
PROTOCOL = [
    "soc/pulp_npu_v2/rtl/tech_cells_generic/src/rtl/tc_clk.sv",
    "soc/pulp_npu_v2/rtl/pulpissimo/hw/soc_per_root_gate.v",
    AUTO + "soc_per_apb_gate.v", AUTO + "soc_per_sleep_guard.v",
    "rtl/kws/soc/kws_soc_ctrl_master.sv",
]
SUPPORT = set("""
apb_intf.sv apb_pkg.sv axi_intf.sv axi_pkg.sv cf_math_pkg.sv
reg_intf.sv gpio_reg_pkg.sv dm_pkg.sv pulp_interfaces.sv
pkg_soc_interconnect.sv soc_ctrl_reg_pkg.sv pulp_tap_pkg.sv jtag_pkg.sv
kws_soc_pkg.sv kws_macro_profile_pkg.sv abi2_runtime_pkg.sv kws_npu_abi2_pkg.sv
binary_to_gray.sv gray_to_binary.sv cdc_fifo_gray.sv sync.sv
spill_register.sv spill_register_flushable.sv edge_propagator.sv
edge_propagator_ack.sv edge_propagator_tx.sv edge_propagator_rx.sv
pulp_sync.sv pulp_sync_wedge.sv tc_clk.sv tc_sync.sv
pulp_clock_gating_async.sv pulp_clk_cells.sv pad_functional.sv
apb_to_reg.sv addr_decode.sv addr_decode_dync.sv lzc.sv
reg_demux.sv prim_subreg.sv prim_subreg_arb.sv
""".split())
UDMA_DIRS = ("rtl/udma_core/", "rtl/udma_uart/", "rtl/udma_qspi/",
             "rtl/udma_i2c/", "rtl/udma_i2s/", "rtl/pulp_io/")


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def tool_bin(explicit: str | None) -> Path:
    candidates = [Path(explicit)] if explicit else []
    if os.environ.get("XILINX_VIVADO"):
        candidates.append(Path(os.environ["XILINX_VIVADO"]) / "bin")
    found = shutil.which("xvlog")
    if found:
        candidates.append(Path(found).parent)
    # This machine's 2021.1 engine stalled after successful elaboration in the
    # preserved initial run; 2019.2 ran the same directed production inputs.
    candidates += [Path("E:/vivado/Vivado/2019.2/bin"),
                   Path("E:/vivado2021.1/Vivado/2021.1/bin")]
    for directory in candidates:
        if all(any((directory / (name + ext)).is_file() for ext in (".bat", ""))
               for name in ("xvlog", "xelab", "xsim")):
            return directory.resolve()
    raise RuntimeError("No complete XSim installation found; use --xsim-bin")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--profiles", nargs="+", choices=ALL, default=list(ALL))
    parser.add_argument("--xsim-bin")
    parser.add_argument("--xelab-no-opt", action="store_true",
                        help="Use --O0 --debug all; preserves the 2019.2 RX-byte optimizer differential")
    parser.add_argument("--timeout", type=int, default=240)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    frozen = out / "sources"
    report = {"passed": False, "started_utc": datetime.now(timezone.utc).isoformat(),
              "root": str(ROOT), "profiles": args.profiles, "commands": [],
              "source_sha256": {}, "runs": [],
              "xelab_optimization": "O0 with full debug" if args.xelab_no_opt else "tool default",
              "scope": "Directed module/subsystem simulation; no CPU/FE/compute/physical signoff"}

    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    def freeze(path: Path):
        path = path.resolve()
        relative = path.relative_to(ROOT)
        dest = frozen / relative
        data = path.read_bytes()
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        report["source_sha256"][relative.as_posix()] = hashlib.sha256(data).hexdigest()
        return dest

    def run(command, name):
        command = [str(x) for x in command]
        log_path = out / (name + ".log")
        entry = {"command": command, "cwd": str(out), "log": log_path.name,
                 "timeout_seconds": args.timeout}
        report["commands"].append(entry)
        save()
        start = time.monotonic()
        with log_path.open("w", encoding="utf-8") as log:
            process = subprocess.Popen(command, cwd=out, stdout=log, stderr=subprocess.STDOUT)
            try:
                entry["returncode"] = process.wait(timeout=args.timeout)
            except subprocess.TimeoutExpired:
                entry["timed_out"] = True
                if os.name == "nt":
                    # Native PowerShell can terminate our exact test process
                    # tree where this sandbox's taskkill reports Access denied.
                    cleanup = (
                        f"$taskRootPid={process.pid};"
                        "$taskNodes=@(Get-CimInstance Win32_Process);"
                        "$taskIds=[System.Collections.Generic.HashSet[uint32]]::new();"
                        "[void]$taskIds.Add([uint32]$taskRootPid);"
                        "do{$taskAdded=$false;foreach($taskNode in $taskNodes){"
                        "if($taskIds.Contains([uint32]$taskNode.ParentProcessId)){"
                        "if($taskIds.Add([uint32]$taskNode.ProcessId)){$taskAdded=$true}}}}while($taskAdded);"
                        "foreach($taskChildId in $taskIds){"
                        "Get-Process -Id $taskChildId -ErrorAction SilentlyContinue|"
                        "Stop-Process -Force -ErrorAction Continue}"
                    )
                    cleanup_cmd = ["powershell", "-NoProfile", "-Command", cleanup]
                    entry["timeout_cleanup_command"] = cleanup_cmd
                    subprocess.run(cleanup_cmd, stdout=log, stderr=subprocess.STDOUT,
                                   timeout=30, check=False)
                else:
                    process.kill()
                process.wait(timeout=30)
                entry["returncode"] = process.returncode
                raise RuntimeError(f"{name} timed out")
            finally:
                entry["seconds"] = round(time.monotonic() - start, 3)
                save()
        text = log_path.read_text(encoding="utf-8", errors="replace")
        if entry["returncode"] or re.search(r"(?mi)^(?:ERROR:|FATAL:|Fatal:)|CHECK_FAIL|WATCHDOG|\*\* Fatal:", text):
            raise RuntimeError(f"{name} failed; see {log_path}")
        return text

    try:
        bin_dir = tool_bin(args.xsim_bin)
        ext = ".bat" if os.name == "nt" else ""
        tools = {n: bin_dir / (n + ext) for n in ("xvlog", "xelab", "xsim")}
        report["tools"] = {n: {"path": str(p), "sha256": digest(p)} for n, p in tools.items()}
        run([tools["xvlog"], "--version"], "tool-version")
        sources, include_dirs, tests = [], [], []

        def add(names):
            sources.extend(ROOT / n for n in names)

        def bench(name):
            sources.append(ROOT / BENCH / (name + ".sv"))

        def test(name, top, marker):
            tests.append((name, top, marker))

        if any(p in args.profiles for p in ("protocol", "resource", "i2s")):
            add(PROTOCOL)
        if "protocol" in args.profiles:
            bench("tb_per_gate_protocol")
            for name, s, p, gating in (("slow_per", 5, 41, 1), ("slow_sys", 41, 5, 1),
                                       ("near_equal", 7, 11, 1), ("disabled", 5, 41, 0)):
                top = "tb_merge_protocol_" + name
                wrapper = frozen / "generated" / (top + ".sv")
                wrapper.parent.mkdir(parents=True, exist_ok=True)
                wrapper.write_text(f"`timescale 1ns/1ps\nmodule {top};\n"
                                   f"tb_per_gate_protocol #(.SYS_HALF({s}),.PER_HALF({p}),.GATING({gating})) u_test();\n"
                                   "endmodule\n", encoding="utf-8")
                test("protocol_" + name, top, "PER_GATE_PROTOCOL_PASS")
        if "resource" in args.profiles:
            add([AUTO + "soc_resource_apb.v"])
            bench("tb_per_resource_apb")
            test("resource", "tb_per_resource_apb", "PER_GATE_RESOURCE_PASS")
        if "cu" in args.profiles:
            add(["rtl/kws/soc/kws_soc_ctrl_master.sv"])
            bench("tb_cu_per_classify")
            for suffix in ("", "_i2c", "_fallback", "_disabled"):
                test("cu" + suffix, "tb_cu_per_classify" + suffix, "CU_PER_CLASSIFY_PASS")
        if "irq" in args.profiles:
            add(["generated/abi2/kws_npu_abi2_pkg.sv", "rtl/kws/compute/abi2_runtime_pkg.sv",
                 "rtl/kws/control/abi2_kws_csr.sv", "tb/v1/abi2_axi/abi2_csr_abort_join_tb.sv"])
            wrapper = frozen / "generated/tb_merge_irq.sv"
            wrapper.parent.mkdir(parents=True, exist_ok=True)
            wrapper.write_text("module tb_merge_irq; abi2_csr_abort_join_tb #(.STREAM_IRQ(1)) u_test(); endmodule\n", encoding="utf-8")
            test("csr_legacy", "abi2_csr_abort_join_tb", "D07_JOIN_PASS")
            test("csr_batch", "tb_merge_irq", "STREAM_BATCH_IRQ_PASS")
        if "writer" in args.profiles:
            add([n for n in (ROOT / "tb/v1/soc/writer_files.f").read_text().splitlines() if n.strip()])
            freeze(ROOT / "tb/v1/soc/writer_files.f")
            test("writer", "kws_soc_writer_tb", "kws_soc_writer_tb PASS")
        if "guard" in args.profiles:
            add([AUTO + "soc_access_guard.v", "tb/v1/soc/fullsoc/soc_debug_guard_tb.sv"])
            test("guard", "soc_debug_guard_tb", "SOC_DEBUG_GUARD_PASS")
        if any(p in args.profiles for p in ("udma", "padframe", "i2s")):
            manifest = SOC / "rtl.json"
            freeze(manifest)
            groups = json.loads(manifest.read_text(encoding="utf-8"))
            for group in groups:
                for name in group["files"]:
                    path = (SOC / name).resolve()
                    if (name.startswith(UDMA_DIRS) and path.name != "pulp_io.sv") or path.name in SUPPORT or (
                        "padframe" in args.profiles and ("pulpissimo_padframe_rtl_sim_autogen/src/" in name or path.name == "padframe_adapter.sv")
                    ):
                        sources.append(path)
                        include_dirs.extend((SOC / n).resolve() for n in group["incdirs"])
            if "udma" in args.profiles:
                bench("tb_udma_prune")
                bench("udma_rx_probe")
                test("udma", "tb_udma_prune", "KWS_UDMA_PRUNE_PASS")
            if "padframe" in args.profiles:
                bench("tb_padframe_prune")
                test("padframe", "tb_padframe_prune", "PADFRAME_PRUNE_PASS")
            if "i2s" in args.profiles:
                add(["rtl/kws/soc/kws_i2s_async_fifo.sv"])
                for name in ("i2s_core_clock_fixture", "tb_i2s_per_root_device", "tb_i2s_per_root_path"):
                    bench(name)
                test("i2s", "tb_i2s_per_root_path", "PER_GATE_I2S_PASS")

        sources = list(dict.fromkeys(p.resolve() for p in sources))
        # The manifest supplies package order. Explicit package sources must
        # precede dependents when profiles are combined.
        packages = [p for p in sources if p.name.endswith("_pkg.sv") or p.name == "cf_math_pkg.sv"]
        sources = packages + [p for p in sources if p not in packages]
        frozen_sources = [freeze(p) for p in sources]
        freeze(Path(__file__))
        include_dirs.extend([ROOT, SOC / "rtl/common_cells/include", SOC / "rtl/udma_core/rtl/common"])
        include_args = []
        for directory in dict.fromkeys(p.resolve() for p in include_dirs):
            if not directory.is_relative_to(ROOT) or not directory.is_dir():
                raise RuntimeError(f"Invalid include root: {directory}")
            # Freeze headers only; never silently compile original live files.
            for header in directory.rglob("*") if directory != ROOT else []:
                if header.is_file() and (header.suffix in (".svh", ".vh") or header.name.endswith("_defines.sv")):
                    freeze(header)
            include_args += ["-i", str(frozen / directory.relative_to(ROOT))]
        generated = list((frozen / "generated").glob("tb_merge*.sv"))
        project = out / "sources.prj"
        project.write_text("".join(f'sv work "{p.as_posix()}"\n' for p in frozen_sources + generated), encoding="utf-8")
        report["frozen_sha256"] = {p.relative_to(frozen).as_posix(): digest(p) for p in frozen.rglob("*") if p.is_file()}
        report["compiled_sources"] = [p.relative_to(ROOT).as_posix() for p in sources]
        save()
        run([tools["xvlog"], "--sv", "-d", "XSIM", *include_args, "-prj", project], "compile")
        for name, top, marker in tests:
            optimization = ["--O0", "--debug", "all"] if args.xelab_no_opt else []
            run([tools["xelab"], top, "-s", name, "--timescale", "1ns/1ps", "--mt", "2", *optimization], name + "-elaborate")
            text = run([tools["xsim"], name, "-runall", "--onerror", "quit", "--onfinish", "quit"], name + "-simulate") if marker else ""
            if marker and marker not in text:
                raise RuntimeError(f"{name}: expected PASS marker absent")
            found = next((line.strip() for line in text.splitlines() if marker and marker in line), None)
            report["runs"].append({"name": name, "top": top, "passed": True,
                                   "mode": "simulation" if marker else "elaboration only", "marker": found})
            save()
            print(f"PASS {name}: {found or 'hierarchy elaborated'}", flush=True)
        report["passed"] = True
    except Exception as exc:
        report["error"] = str(exc)
        print("FAIL", exc, flush=True)
    finally:
        report["validation_inputs_unchanged"] = all((ROOT / n).is_file() and digest(ROOT / n) == sha
            for n, sha in report["source_sha256"].items())
        if "frozen_sha256" in report:
            after = {p.relative_to(frozen).as_posix(): digest(p) for p in frozen.rglob("*") if p.is_file()}
            report["frozen_inputs_unchanged"] = after == report["frozen_sha256"]
        if not report["validation_inputs_unchanged"] or report.get("frozen_inputs_unchanged") is False:
            report.update(passed=False, error="Source or frozen verification inputs changed during this run")
        report["finished_utc"] = datetime.now(timezone.utc).isoformat()
        save()
    print("SOC_MERGE_UNITS_PASS" if report["passed"] else "SOC_MERGE_UNITS_FAIL", out / "report.json", flush=True)
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
