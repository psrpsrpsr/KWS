#!/usr/bin/env python3
"""Active-output Full-SoC Dynamic Clock Sweep (P6a) (Python >= 3.6)."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time


def sha256_file(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--uvm-library", type=Path, required=True)
    parser.add_argument("--gcc", type=Path, required=True)
    parser.add_argument("--reuse-work", type=Path, help="Optional precompiled Questa work directory from identical source")
    parser.add_argument("--samples", type=int, default=24000)
    parser.add_argument("--ring-slots", type=int, default=16)
    parser.add_argument("--timeout", type=int, default=5400)
    args = parser.parse_args()

    root = args.root.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    fixture = args.fixture.resolve()

    env = os.environ.copy()
    env["MTI_VCO_MODE"] = "64"
    env.pop("MODELSIM", None)

    report = {
        "passed": False,
        "samples": args.samples,
        "commands": [],
        "clock_switches_during_active_output": [],
    }

    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    def run_cmd(name, argv, timeout=600):
        argv_s = [str(x) for x in argv]
        log = out / f"{len(report['commands'])+1:02d}_{name}.log"
        t0 = time.monotonic()
        proc = subprocess.Popen(
            argv_s,
            cwd=str(out),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            start_new_session=(os.name == "posix"),
        )
        timed_out = False
        try:
            raw = proc.communicate(timeout=timeout)[0]
        except subprocess.TimeoutExpired:
            timed_out = True
            if os.name == "posix":
                os.killpg(proc.pid, signal.SIGTERM)
            else:
                proc.terminate()
            raw = proc.communicate()[0]
        log.write_bytes(raw)
        txt = raw.decode("utf-8", errors="replace")
        report["commands"].append(
            {
                "name": name,
                "argv": argv_s,
                "returncode": proc.returncode,
                "timed_out": timed_out,
                "seconds": round(time.monotonic() - t0, 3),
                "log": log.name,
                "log_sha256": sha256_file(log),
            }
        )
        save()
        print(f"[{name}] rc={proc.returncode} ({report['commands'][-1]['seconds']}s)", flush=True)
        if timed_out or proc.returncode != 0:
            raise RuntimeError(f"{name} failed (rc={proc.returncode}, timeout={timed_out})")
        return txt

    try:
        run_cmd("vmap_c", ["vmap", "-c"], 60)
        env["MODELSIM"] = str(out / "modelsim.ini")
        if args.reuse_work and args.reuse_work.is_dir():
            shutil.copytree(str(args.reuse_work), str(out / "work"), ignore=shutil.ignore_patterns("_lock*"))
            report["reused_work"] = str(args.reuse_work)
        else:
            run_cmd("vlib", ["vlib", "work"], 60)
        run_cmd("vmap_work", ["vmap", "work", str(out / "work")], 60)
        run_cmd("vmap_uvm", ["vmap", "mtiUvm", str(args.uvm_library.resolve())], 60)

        if not (args.reuse_work and args.reuse_work.is_dir()):
            groups = json.loads((root / "soc/pulp_npu_v2/sim.json").read_text(encoding="utf-8"))
            base = root / "soc/pulp_npu_v2"
            excluded_defs = {"CV32E40P_TRACE_EXECUTION", "TRACE_EXECUTION"}
            for idx, group in enumerate(groups):
                files = [str((base / f).resolve()) for f in group["files"]]
                if group["file_type"] == "vhdl":
                    cmd = ["vcom", "-64", "-2008", "-work", "work"] + files
                else:
                    cmd = ["vlog", "-64", "-sv", "-mfcu", "-work", "work"]
                    if any(f.endswith("/cv32e40p_wrapper.sv") for f in files):
                        cmd += ["-timescale", "1ns/1ps"]
                    for k, v in group["defines"]:
                        if k not in excluded_defs:
                            cmd += [f"+define+{k}" + (f"={v}" if v is not None else "")]
                    cmd += [f"+incdir+{(base / inc).resolve()}" for inc in group["incdirs"]] + files
                run_cmd(f"compile_group_{idx+1:02d}", cmd, 300)

        # Build C firmware (batch=10, 32-slot ring -> wraps 6x over 199 records!)
        run_cmd(
            "build_firmware_c",
            [
                sys.executable,
                root / "scripts/fullsoc/build_firmware_c.py",
                "--fixture",
                fixture,
                "--out",
                out,
                "--samples",
                str(args.samples),
                "--sessions",
                "1",
                "--gcc",
                args.gcc,
                "--irq-batch",
                "10",
                "--ring-slots",
                str(args.ring_slots),
            ],
            120,
        )

        # Generate base TB, then patch ONLY the generated TB copy for active-output clock switches!
        run_cmd(
            "build_tb",
            [
                sys.executable,
                root / "scripts/fullsoc/build_testbench.py",
                "--out",
                out,
                "--samples",
                str(args.samples),
                "--sessions",
                "1",
                "--require-irq",
                "--dynamic-clock",
            ],
            60,
        )

        tb_path = out / "tb_kws_fullsoc_stream.sv"
        tb_text = tb_path.read_text(encoding="utf-8")
        old_sched = """  initial begin
    wait(cpu_stage>=3);
    repeat(6)begin
      #70ms;@(negedge s_clk_ref);#0.001;
      case(clock_changes%3)
        0:dynamic_half=33.333333333;
        1:dynamic_half=50.0;
        2:dynamic_half=40.690104166;
      endcase
      clock_changes++;
      $display("FULLSOC_CLOCK_CHANGE index=%0d half_ns=%f t=%t",clock_changes,dynamic_half,$realtime);
    end
  end"""
        new_sched = """  initial begin
    // Wait until active result consumption/publication begins (n>=100, cpu_records>=1)!
    wait(cpu_records >= 1);
    repeat(6)begin
      #45ms;@(negedge s_clk_ref);#0.001;
      case(clock_changes%4)
        0:dynamic_half=31.250000000; // ~16.000 MHz (+30.2%)
        1:dynamic_half=47.619047619; // ~10.500 MHz (-14.5%)
        2:dynamic_half=37.037037037; // ~13.500 MHz (+9.9%, non-integer ratio)
        3:dynamic_half=40.690104166; // nominal 12.288 MHz
      endcase
      clock_changes++;
      $display("FULLSOC_ACTIVE_CLOCK_CHANGE index=%0d records=%0d half_ns=%f t=%t",
               clock_changes, cpu_records, dynamic_half, $realtime);
    end
  end"""
        if old_sched not in tb_text:
            raise RuntimeError("Expected dynamic_clock schedule block not found in generated TB")
        tb_text = tb_text.replace(old_sched, new_sched, 1)
        tb_text = tb_text.replace("#2500ms;", "#4500ms;", 1)
        tb_path.write_text(tb_text, encoding="utf-8")
        report["patched_tb_sha256"] = sha256_file(tb_path)

        run_cmd(
            "compile_tb",
            [
                "vlog",
                "-64",
                "-sv",
                "-mfcu",
                "-work",
                "work",
                root / "tb/v1/models/abi2_cim_macro_model.sv",
                tb_path,
            ],
            120,
        )

        do_cmd = (
            "onerror {quit -code 1}; onbreak {quit -code 2}; "
            "force -freeze /tb_kws_fullsoc_stream/i_dut/i_clock_gen/i_fll_soc/RET 1; "
            "force -freeze /tb_kws_fullsoc_stream/i_dut/i_clock_gen/i_fll_per/RET 1; "
            "run -all; quit -code 0"
        )
        sim_txt = run_cmd(
            "simulate_active_cdc",
            [
                "vsim",
                "-64",
                "-c",
                "-t",
                "1ps",
                "-onfinish",
                "exit",
                "work.tb_kws_fullsoc_stream",
                "+BOOTMODE=fastboot",
                f"+BINARY_SREC_PATH={out / 'firmware.srec'}",
                f"+FIXTURE={fixture}",
                "-do",
                do_cmd,
            ],
            args.timeout,
        )

        switches = []
        for m in re.finditer(
            r"FULLSOC_ACTIVE_CLOCK_CHANGE index=(\d+) records=(\d+) half_ns=([0-9.]+) t=\s*([0-9.]+)",
            sim_txt,
        ):
            switches.append(
                {
                    "index": int(m.group(1)),
                    "records_at_switch": int(m.group(2)),
                    "half_ns": float(m.group(3)),
                    "time_raw": float(m.group(4)),
                }
            )
        report["clock_switches_during_active_output"] = switches
        m_pass = re.search(r"FULLSOC_STREAM_CPU_PASS stage=5 records=(\d+) samples=(\d+) serial_slots=(\d+)", sim_txt)
        m_irq = re.search(
            r"FULLSOC_IRQ_PASS ack=(\d+) handlers=(\d+) wfi=(\d+) sleeping_cycles=(\d+) result_irqs=(\d+) terminal_irqs=(\d+)",
            sim_txt,
        )
        if not m_pass or not m_irq or len(switches) != 6 or any(s["records_at_switch"] < 1 for s in switches):
            raise RuntimeError("Active-output dynamic clock verification missing pass markers or active switches")

        report["records_verified"] = int(m_pass.group(1))
        report["samples_verified"] = int(m_pass.group(2))
        report["irq_summary"] = {
            "ack": int(m_irq.group(1)),
            "handlers": int(m_irq.group(2)),
            "wfi": int(m_irq.group(3)),
            "sleeping_cycles": int(m_irq.group(4)),
            "result_irqs": int(m_irq.group(5)),
            "terminal_irqs": int(m_irq.group(6)),
        }
        report["passed"] = True
    except Exception as exc:
        report["error"] = f"{type(exc).__name__}: {exc}"
        print(report["error"], flush=True)
        save()
        return 1

    save()
    print("ACTIVE_OUTPUT_CDC_FULLSOC_PASS", json.dumps(report["irq_summary"]), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
