"""Native Linux Questa CPU regression with frozen inputs (Python >=3.6).

Production RTL, headers, ROMs, validation code and fixture data are copied before
compilation. Reuse requires the complete source/options/tool/UVM/overlay identity.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True
os.environ["PYTHONDONTWRITEBYTECODE"] = "1"
os.environ["MTI_VCO_MODE"] = "64"
from questa_integrity import (MACRO_MODEL, PRODUCTION_TREES, ROOT_INCLUDE_SUFFIXES, build_compile_identity,
                              evaluate_run_log, file_sha256, tree_hashes, validate_reuse)

ROOT = Path(__file__).resolve().parents[2]
EXCLUDED_DEFINES = ["CV32E40P_TRACE_EXECUTION", "TRACE_EXECUTION"]
VALIDATION_FILES = ["scripts/fullsoc/" + name for name in (
    "run_questa.py", "questa_integrity.py", "build_testbench.py", "build_firmware.py",
    "build_firmware_c.py", "rv32.py", "build_flash_smoke.py", "flash_kws_image.py", "axi_wait_overlay.py", "check_uart_csv.py", "summarize_coverage.py")
] + ["tb/v1/soc/fullsoc/stream_monitors.svh", "tb/v1/soc/fullsoc/vq03_cpu_trace.svh", "tb/v1/soc/fullsoc/per_gate_monitors.svh",
     "tb/v1/soc/fullsoc/uart_csv_monitor.svh", "tb/v1/soc/fullsoc/functional_coverage.svh",
     "tb/v1/soc/fullsoc/uart_wake_mon.svh", "tb/v1/soc/fullsoc/flash_kws_mon.svh", "tb/v1/soc/fullsoc/kws_boot_spi_flash.sv", MACRO_MODEL, "soc/pulp_npu_v2/sim.json"]


def parse_arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("out", "fixture", "uvm-library"):
        parser.add_argument("--" + name, required=True)
    parser.add_argument("--reuse-library")
    for name, default in (("samples", 20000), ("stop-after", 0), ("timeout", 7200),
                          ("sessions", 1), ("consumer-delay", 0), ("irq-batch", 10),
                          ("irq-timeout", 1228800), ("ring-slots", 32), ("boots", 1)):
        parser.add_argument("--" + name, type=int, default=default)
    parser.add_argument("--gcc")
    parser.add_argument("--wake-pattern",type=int,choices=range(1,6))
    parser.add_argument("--vq04-incdir", help="Optional VQ04 soc_include dir containing generated/stream/*.svh for QUIET_ENABLE=1 full-SoC builds")
    parser.add_argument("--prebuilt-vq03", action="store_true", help="Run the archived VQ03/VQ04 IRQ acceptance SREC supplied in the fixture")
    for name in ("quiesce-bypassed-fll", "bus-waits", "reject-first", "overflow-first",
                 "polling", "dynamic-clock", "disable-per-gating", "per-i2s", "uart-csv", "coverage", "flash",
                 "vq04", "jtag-poll", "midboot-por", "corrupt-flash"):
        parser.add_argument("--" + name, action="store_true")
    return parser.parse_args()


def freeze_project(destination):
    for relative in PRODUCTION_TREES + ("sw/fullsoc", "sw/include", "spec/soc"):
        source = ROOT / relative
        if not source.is_dir():
            raise ValueError("Missing production/validation input tree: " + str(source))
        shutil.copytree(str(source), str(destination / relative),
                        ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    for path in ROOT.iterdir():
        if path.is_file() and path.suffix.lower() in ROOT_INCLUDE_SUFFIXES:
            shutil.copy2(str(path), str(destination / path.name))
    for relative in VALIDATION_FILES:
        target = destination / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(str(ROOT / relative), str(target))
    hashes = tree_hashes(destination)
    if not source_files_unchanged(ROOT, hashes):
        raise RuntimeError("Source changed while the snapshot was copied")
    return hashes


def source_files_unchanged(root, hashes):
    return all((root / key).is_file() and file_sha256(root / key) == value
               for key, value in hashes.items())


def terminate_owned_process_group(process):
    """Bound termination to this launcher's own process group, including vsimk."""
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            pass
        try:
            process.wait(timeout=15)
            return
        except subprocess.TimeoutExpired:
            continue
    raise RuntimeError("Owned simulator did not exit after bounded TERM/KILL")


def main():
    args = parse_arguments()
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=False)
    original_fixture = Path(args.fixture).resolve()
    fixture, source = out / "fixture", out / "source"
    manifest = Path("soc/pulp_npu_v2/sim.json")
    report = {
        "passed": False, "commands": [], "cache_ready": False,
        "per_gating_enabled": not args.disable_per_gating and not args.per_i2s,
        "i2s_uses_sys": not args.per_i2s, "dynamic_clock": args.dynamic_clock,
        "notification_mode": "polling" if args.polling or not (args.gcc or args.prebuilt_vq03) else "IRQ16 and WFI",
        "scope": "full pulpissimo real CPU, real I2S pads, behavioral Macro",
        "excluded_defines": EXCLUDED_DEFINES, "arguments": vars(args),
        "frozen_source": str(source), "frozen_fixture": str(fixture),
        "jtag_initialization": "idle during ROM boot" if args.flash else "legacy fastboot; no new diagnostic DBG_INIT",
    }
    for key in ("overflow_first", "reject_first", "bus_waits", "sessions", "consumer_delay",
                "samples", "stop_after", "irq_batch", "irq_timeout", "ring_slots", "boots", "uart_csv", "coverage"):
        report[key] = getattr(args, key)
    source_hashes, fixture_hashes, identity, tool_identity = None, None, None, None
    overlays, run_inputs = {"bus_waits": False}, {}

    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    def run(command, name, timeout=240):
        started, log, timed_out = time.time(), out / (name + ".log"), False
        with log.open("w") as stream:
            process = subprocess.Popen(command, cwd=str(out), stdout=stream,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            try:
                returncode = process.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                timed_out = True
                terminate_owned_process_group(process)
                returncode = 124
        report["commands"].append({"command": command, "returncode": returncode,
                                   "seconds": time.time() - started, "timed_out": timed_out,
                                   "log": log.name, "log_sha256": file_sha256(log)})
        save()
        print(name, returncode, flush=True)
        text = log.read_text(encoding="utf-8", errors="replace")
        if returncode:
            raise RuntimeError(name + " rc=" + str(returncode) + " " + text[-1500:])
        return text

    try:
        if (args.reject_first or args.overflow_first or args.polling) and not args.gcc:
            raise ValueError("Reject/recovery/polling test requires C firmware")
        if args.uart_csv and (not args.gcc or (args.dynamic_clock and args.wake_pattern != 5) or args.polling or not (args.disable_per_gating or args.wake_pattern)):
            raise ValueError("UART acceptance requires IRQ C firmware, fixed clock (or wake_pattern=5) and the always-on/gated PER configuration")
        if args.bus_waits and args.reuse_library:
            raise ValueError("Bus wait overlay requires fresh compile")
        source_hashes = freeze_project(source)
        report["frozen_source_sha256"] = source_hashes
        report["validation_input_sha256"] = {key: value for key, value in source_hashes.items()
            if key.startswith(("scripts/", "sw/", "tb/")) or key == manifest.as_posix()}
        fixture_hashes = tree_hashes(original_fixture)
        shutil.copytree(str(original_fixture), str(fixture),
                        ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        if tree_hashes(fixture) != fixture_hashes or tree_hashes(original_fixture) != fixture_hashes:
            raise RuntimeError("Fixture changed while the snapshot was copied")
        report["fixture_sha256"] = fixture_hashes
        save()
        tool_identity = {}
        for name in ("vsim", "vlog", "vcom"):
            executable = shutil.which(name)
            if executable is None:
                raise ValueError("Questa executable not found: " + name)
            version = run([name, "-64", "-c", "-version"] if name == "vsim"
                          else [name, "-64", "-version"], "version_" + name)
            tool_identity[name] = {"path": str(Path(executable).resolve()),
                "version_output": version, "executable_sha256": file_sha256(executable)}
        tool_identity["compile_policy"] = {
            "vlog": ["-64", "-sv", "-mfcu", "-work", "work"],
            "vcom": ["-64", "-2008", "-work", "work"],
            "cv32e40p_wrapper_timescale": "1ns/1ps",
            "driver_sha256": file_sha256(source / "scripts/fullsoc/run_questa.py"),
            "identity_helper_sha256": file_sha256(source / "scripts/fullsoc/questa_integrity.py")}
        report["tool_identity"] = tool_identity
        if args.coverage:
            executable = shutil.which("vcover")
            if executable is None:
                raise ValueError("Questa vcover executable not found")
            tool_identity["vcover"] = {"path": str(Path(executable).resolve()),
                                        "executable_sha256": file_sha256(executable),
                                        "version_output": run(["vcover", "-version"], "version_vcover")}
        overlay_file = None
        if args.bus_waits:
            from axi_wait_overlay import insert_waits
            adapter = Path("soc/pulp_npu_v2/rtl/pulpissimo/working_dir/npu_v1/rtl/v1/abi2_axi/abi2_kws_pulp_adapter.sv")
            overlay_file = out / "overlays/abi2_kws_pulp_adapter_wait.sv"
            overlay_file.parent.mkdir(parents=True)
            overlay_file.write_text(insert_waits((source / adapter).read_text(encoding="utf-8")), encoding="utf-8")
            overlays = {"bus_waits": True, "source": adapter.as_posix(),
                "sha256": file_sha256(overlay_file),
                "generator_sha256": file_sha256(source / "scripts/fullsoc/axi_wait_overlay.py")}
            report["bus_wait_overlay_sha256"] = overlays["sha256"]
        if args.vq04_incdir:
            overlays["vq04_incdir"] = str(Path(args.vq04_incdir).resolve())
        identity = build_compile_identity(source, manifest, tool_identity, args.uvm_library,
                                          EXCLUDED_DEFINES, overlays)
        if build_compile_identity(ROOT, manifest, tool_identity, args.uvm_library,
                                  EXCLUDED_DEFINES, overlays) != identity:
            raise RuntimeError("Production input changed before compilation")
        report["compile_identity"], report["source_sha256"] = identity, identity["sources_sha256"]
        if args.reuse_library:
            previous_out = Path(args.reuse_library).resolve()
            previous = json.loads((previous_out / "report.json").read_text(encoding="utf-8"))
            validate_reuse(previous, identity)
            if not previous.get("cache_ready"):
                raise ValueError("Previous production compilation was incomplete")
            expected = previous.get("compiled_library_sha256")
            if not isinstance(expected, dict) or not expected:
                raise ValueError("Previous report lacks compiled-library artifact identity")
            if tree_hashes(previous_out / "work", ignore_locks=True) != expected:
                raise ValueError("Previous compiled work library changed")
            shutil.copytree(str(previous_out / "work"), str(out / "work"),
                            ignore=shutil.ignore_patterns("_lock*"))
            if tree_hashes(out / "work", ignore_locks=True) != expected:
                raise ValueError("Copied library differs from the authenticated cache")
            report["reuse_provenance"] = {"directory": str(previous_out),
                "report_sha256": file_sha256(previous_out / "report.json"),
                "compile_fingerprint": identity["fingerprint"], "library_sha256": expected}
        else:
            run(["vlib", "work"], "vlib")
        run(["vmap", "work", "work"], "vmap")
        run(["vmap", "mtiUvm", str(Path(args.uvm_library).resolve())], "uvm")
        groups = json.loads((source / manifest).read_text(encoding="utf-8"))
        for index, group in enumerate(groups):
            if args.reuse_library:
                continue
            base = source / manifest.parent
            files = [str((base / filename).resolve()) for filename in group["files"]]
            if overlay_file:
                files = [str(overlay_file) if filename.endswith("/abi2_kws_pulp_adapter.sv") else filename for filename in files]
            if group["file_type"] == "vhdl":
                command = ["vcom", "-64", "-2008", "-work", "work"] + files
            else:
                command = ["vlog", "-64", "-sv", "-mfcu", "-work", "work"]
                if any(filename.endswith("/cv32e40p_wrapper.sv") for filename in files):
                    command += ["-timescale", "1ns/1ps"]
                for key, value in group["defines"]:
                    if key not in EXCLUDED_DEFINES:
                        command += ["+define+" + key + ("=" + str(value) if value is not None else "")]
                if args.vq04:
                    for flag in ("KWS_MACRO_PROFILE_N32_M4", "KWS_STREAM_PROFILE_SELECTED",
                                 "KWS_STREAM_PROFILE_VQ04", "KWS_QUIET_TEMPLATE_SELECTED",
                                 "KWS_PULP_QUIET_ENABLE"):
                        command += ["+define+" + flag]
                if args.vq04_incdir:
                    command += ["+incdir+" + str(Path(args.vq04_incdir).resolve())]
                command += ["+incdir+" + str((base / directory).resolve()) for directory in group["incdirs"]] + files
            run(command, "group_%02d" % (index + 1))
        report["cache_ready"] = True
        firmware_command = [sys.executable, str(source / "scripts/fullsoc" /
            ("build_firmware_c.py" if args.gcc else "build_firmware.py")),
            "--fixture", str(fixture), "--out", str(out), "--samples", str(args.samples),
            "--stop-after", str(args.stop_after), "--sessions", str(args.sessions),
            "--consumer-delay", str(args.consumer_delay)]
        if args.gcc:
            firmware_command += ["--gcc", args.gcc, "--irq-batch", str(args.irq_batch),
                                 "--irq-timeout", str(args.irq_timeout), "--ring-slots", str(args.ring_slots)]
            if args.uart_csv:
                firmware_command += ["--uart-csv"]
        for option in ("reject_first", "overflow_first", "polling"):
            if getattr(args, option):
                firmware_command += ["--" + option.replace("_", "-")]
        if args.wake_pattern:
            firmware_command += ["--wake-pattern",str(args.wake_pattern)]
        if args.flash:
            firmware_command.append("--flash")
        if args.vq04:
            firmware_command.append("--vq04")
        if args.prebuilt_vq03:
            if args.gcc or args.polling or args.samples != 55360 or args.sessions != 1:
                raise ValueError("VQ03/VQ04 acceptance requires its frozen firmware configuration")
            for name in ("firmware.srec", "firmware.json", "fixture_config.h"):
                shutil.copyfile(str(fixture / name), str(out / name))
            fw = json.loads((out / "firmware.json").read_text())
            if fw["mode"] not in ("acceptance","live") or file_sha256(out / "firmware.srec") != fw["srec_sha256"]:
                raise ValueError("VQ03/VQ04 firmware identity")
        else:
            run(firmware_command, "firmware")
        tb_command = [sys.executable, str(source / "scripts/fullsoc/build_testbench.py"),
            "--out", str(out), "--samples", str(args.samples), "--sessions",
            str(args.sessions + int(args.reject_first) + int(args.overflow_first)), "--boots", str(args.boots)]
        if args.prebuilt_vq03:
            tb_command += ["--vq03", fw["mode"]]
        elif args.vq04:
            tb_command += ["--vq03", "acceptance"]
        if (args.gcc or args.prebuilt_vq03) and not args.polling:
            tb_command += ["--require-irq"]
        for option in ("dynamic_clock", "disable_per_gating", "per_i2s", "uart_csv", "coverage",
                       "jtag_poll", "midboot_por", "corrupt_flash"):
            if getattr(args, option):
                tb_command += ["--" + option.replace("_", "-")]
        if args.wake_pattern:
            tb_command += ["--wake-pattern",str(args.wake_pattern)]
        if args.flash:
            from flash_kws_image import build
            report["flash"] = image = build(out)
            if args.corrupt_flash:
                # SCN-SOC-04B: intentionally corrupt Flash descriptor header (segment count=0, bad entry=0xdeadbeef)
                # so Boot ROM safely aborts without jumping to 0x1c008000!
                raw_bytes = [int(x, 16) for x in (out / "flash.hex").read_text().splitlines() if x.strip()]
                corrupt_hdr = [0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00,
                               0xef, 0xbe, 0xad, 0xde, 0xef, 0xbe, 0xad, 0xde]
                raw_bytes[:16] = corrupt_hdr
                (out / "flash.hex").write_text("".join("%02x\n" % b for b in raw_bytes), encoding="ascii")
                report["corrupt_flash_injected"] = True
            tb_command += ["--flash-bytes",str(image["bytes"]),"--flash-payload",str(image["payload_bytes"])]
        run(tb_command, "testbench")
        run(["vlog", "-64", "-sv", "-mfcu", "-work", "work", str(source / "tb/v1/soc/fullsoc/kws_boot_spi_flash.sv"), str(source / MACRO_MODEL),
             str(out / "tb_kws_fullsoc_stream.sv")], "tb_compile")
        for filename in ("flash.hex", "flash_load.map", "flash.json", "tb_kws_fullsoc_stream.sv", "firmware.srec", "firmware.json", "fixture_config.h"):
            if (out / filename).is_file():
                run_inputs[filename] = file_sha256(out / filename)
        if overlay_file:
            run_inputs[overlay_file.relative_to(out).as_posix()] = file_sha256(overlay_file)
        report["execution_input_sha256"] = run_inputs
        do = "onerror {quit -code 1}; onbreak {quit -code 2}; "
        if args.quiesce_bypassed_fll and not args.flash:
            report["clock_model"] = "external pad bypass; unused behavioral FLL RET inputs held in retention"
            for fll in ("soc", "per"):
                do += "force -freeze /tb_kws_fullsoc_stream/i_dut/i_clock_gen/i_fll_" + fll + "/RET 1; "
        sim_options = ["-coverage"] if args.coverage else []
        if args.coverage:
            do += "coverage save -onexit run.ucdb; "
        do += "run -all; quit -code 0"
        text = run(["vsim", "-64", "-c", "-t", "1ps", "-onfinish", "exit"] + sim_options + [
            "work.tb_kws_fullsoc_stream", ("+FLASH="+str(out/"flash.hex") if args.flash else "+BOOTMODE=fastboot"),
            "+BINARY_SREC_PATH=" + str(out / "firmware.srec"), "+FIXTURE=" + str(fixture), "-do", do], "run", args.timeout)
        if args.corrupt_flash:
            ok_corrupt = ("CORRUPT_FLASH_SAFE_PASS" in text) and ("FLASH_KWS_ENTRY" not in text) and ("FAILED" not in text)
            report["acceptance"] = {"passed": ok_corrupt, "mode": "corrupt_flash_header", "axi_wait_cycles": []}
            if not ok_corrupt:
                raise RuntimeError("Corrupt Flash header safety test did not pass")
            report["passed"] = True
        else:
            report["acceptance"] = evaluate_run_log(text, flash_boot=args.flash,
                                                    require_irq=bool((args.gcc or args.prebuilt_vq03) and not args.polling),
                                                    require_bus_waits=args.bus_waits,
                                                    live=args.prebuilt_vq03 and fw["mode"]=="live")
            report["axi_wait_cycles"] = report["acceptance"]["axi_wait_cycles"]
            if not report["acceptance"]["passed"]:
                raise RuntimeError("CPU/IRQ/SoC acceptance did not pass")
            if args.midboot_por and "MIDBOOT_POR_INJECT" not in text:
                raise RuntimeError("Mid-boot POR injection marker missing")
            if args.jtag_poll and "FULLSOC_ASYNC_JTAG_POLL_PASS" not in text:
                raise RuntimeError("Async JTAG polling marker missing")
            if args.uart_csv and args.wake_pattern == 5:
                raw=bytes(int(b,16) for b in (out/"uart_rx.hex").read_text().split())
                expected_cmds = b"CMD,1,3,166\r\nCMD,1,9,311\r\n"
                if raw != expected_cmds:
                    raise ValueError("VQ04 UART command output %r differs from expected %r" % (raw, expected_cmds))
                report["uart_vq04_commands"] = raw.decode("ascii")
                report["uart_wake_bytes"] = len(raw)
            elif args.uart_csv and args.wake_pattern:
                from check_uart_csv import HEADER
                raw=bytes(int(b,16) for b in (out/"uart_rx.hex").read_text().split())
                gold=bytes(int(b,16) for b in (fixture/"pcm_fixture/logits.mem").read_text().split())
                lines=[]
                for start in ([0,20] if args.wake_pattern==3 else [0]):
                    lines.extend([b"BEGIN,1,1",HEADER])
                    for i in range(start,start+10):
                        scores=[v if v<128 else v-256 for v in gold[i*12:i*12+12]]
                        lines.append(",".join(map(str,[100+i,1]+scores)).encode())
                if raw != b"".join(row+b"\r\n" for row in lines):
                    raise ValueError("wake burst differs from independent PCM golden")
                report["uart_wake_bytes"]=len(raw)
            elif args.uart_csv:
                from check_uart_csv import verify
                report["uart"] = verify(out / "uart_rx.hex", fixture / "pcm_fixture/logits.mem", text,
                                        args.sessions + int(args.reject_first) + int(args.overflow_first),
                                        args.boots, args.reject_first)
            if args.coverage:
                from summarize_coverage import native_hits, observed_hits
                hits = observed_hits(text)
                report["functional_coverage"] = {"hits": hits,
                    "observer_sha256": file_sha256(source / "tb/v1/soc/fullsoc/functional_coverage.svh"),
                    "ucdb_sha256": file_sha256(out / "run.ucdb")}
                native = run(["vcover", "report", "-details", "run.ucdb"], "ucdb_report")
                if native_hits(native) != hits:
                    raise RuntimeError("Native UCDB bin counts disagree with the simulation witnesses")
            report["passed"] = True
    except Exception as error:
        report["error"] = str(error)
        print(str(error), flush=True)
    finally:
        try:
            checks = {
                "frozen_source_unchanged": source_hashes is not None and tree_hashes(source) == source_hashes,
                "production_source_unchanged": source_hashes is not None and source_files_unchanged(ROOT, source_hashes),
                "validation_inputs_unchanged": source_hashes is not None and source_files_unchanged(ROOT, report.get("validation_input_sha256", {})),
                "frozen_fixture_unchanged": fixture_hashes is not None and tree_hashes(fixture) == fixture_hashes,
                "original_fixture_unchanged": fixture_hashes is not None and tree_hashes(original_fixture) == fixture_hashes,
                "execution_inputs_unchanged": source_files_unchanged(out, run_inputs),
            }
            if identity is not None:
                checks["compile_dependencies_unchanged"] = (
                    build_compile_identity(ROOT, manifest, tool_identity, args.uvm_library, EXCLUDED_DEFINES, overlays) == identity
                    and build_compile_identity(source, manifest, tool_identity, args.uvm_library, EXCLUDED_DEFINES, overlays) == identity)
            report.update(checks)
            if not all(checks.values()):
                report["passed"] = False
                report["cache_ready"] = False
                report["integrity_error"] = "Source/validation/fixture/execution input changed; preserve artifacts and rerun"
            if report["cache_ready"] and (out / "work").is_dir():
                report["compiled_library_sha256"] = tree_hashes(out / "work", ignore_locks=True)
            report["artifact_sha256"] = {path.name: file_sha256(path) for path in out.iterdir()
                if path.is_file() and path.suffix in (".sv", ".srec", ".elf", ".h", ".log", ".ucdb", ".hex")}
        except Exception as error:
            report["passed"] = False
            report["cache_ready"] = False
            report["integrity_error"] = "Final input verification failed: " + str(error)
        save()
        print("PASS", report["passed"], flush=True)
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
