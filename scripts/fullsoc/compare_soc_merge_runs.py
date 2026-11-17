"""Validate a real-CPU SYS-I2S PER-gating on/off pair using common golden.

Reads reports, frozen validation inputs, firmware/config, generated TB and logs.
Never executes EDA or changes run inputs. The proof uses identical executed SREC
and fixture identities, audited volatile eight-word CPU checks, and complete
record progress. It is explicitly not an independent actual-payload bus dump.

Usage: python compare_soc_merge_runs.py --gate-on ON --gate-off OFF --out NEW.json
Optional --fixture verifies the original required numeric fixture bytes.
--source-manifest plus --source-patch-manifest authenticates an uploaded base
and only the explicitly listed subsequent file replacements/additions.
Python 3.6+, standard library only.
"""
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import struct
import sys
from questa_integrity import evaluate_run_log

REQUIRED_INPUTS = (
    "sw/fullsoc/acceptance.c", "sw/fullsoc/start.S", "sw/fullsoc/link.ld",
    "sw/include/kws_stream_soc_v1.h", "scripts/fullsoc/build_firmware.py",
    "scripts/fullsoc/build_firmware_c.py", "scripts/fullsoc/build_testbench.py",
    "scripts/fullsoc/run_questa.py", "tb/v1/soc/fullsoc/stream_monitors.svh",
    "tb/v1/soc/fullsoc/per_gate_monitors.svh", "soc/pulp_npu_v2/sim.json",
)
REQUIRED_HW = (
    "rtl/kws/control/abi2_kws_csr.sv", "rtl/kws/soc/abi2_kws_axi_top.sv",
    "rtl/kws/soc/kws_soc_ctrl_master.sv", "rtl/kws/soc/kws_soc_stream_session.sv",
    "rtl/kws/soc/kws_stream_result_writer.sv",
    "soc/pulp_npu_v2/rtl/pulpissimo/hw/pulpissimo.sv",
    "soc/pulp_npu_v2/rtl/pulpissimo/hw/soc_per_root_gate.v",
    "soc/pulp_npu_v2/rtl/udma_i2s/rtl/udma_i2s_top.sv",
)
REQUIRED_FIXTURE = tuple(
    ["model/weight_bank%d.mem" % n for n in range(4)] +
    ["model/param_bank%d.mem" % n for n in range(4)] +
    ["model/model_manifest.json", "model/descriptors.mem", "pcm_fixture/pcm.mem",
     "pcm_fixture/logits.mem", "pcm_fixture/fixture_manifest.json", "source.json"]
)
OPTIONS = ("i2s_uses_sys", "dynamic_clock", "notification_mode", "overflow_first",
           "reject_first", "bus_waits", "sessions", "consumer_delay", "samples",
           "stop_after", "excluded_defines", "clock_model", "scope")


def sha(data):
    return hashlib.sha256(data).hexdigest()


def relative(value):
    value = str(value).replace("\\", "/")
    path = PurePosixPath(value)
    if path.is_absolute() or ".." in path.parts or re.match(r"^[A-Za-z]:", value):
        raise ValueError("Unsafe evidence-relative path: " + value)
    return path.as_posix()


def inside(root, name):
    path = (root / relative(name)).resolve()
    path.relative_to(root.resolve())
    return path


def json_object(path):
    data = json.loads(path.read_text(encoding="utf-8-sig"))
    if not isinstance(data, dict):
        raise ValueError("Expected JSON object: " + str(path))
    return data


def hashes(value):
    if not isinstance(value, dict) or not value:
        raise ValueError("Missing nonempty SHA256 map")
    result = {}
    for name, digest in value.items():
        name = relative(name)
        if name in result or not isinstance(digest, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", digest):
            raise ValueError("Invalid or duplicate SHA256 entry: " + name)
        result[name] = digest.lower()
    return result


def manifest_hashes(value):
    if not isinstance(value, dict):
        raise ValueError("Manifest files must be an object")
    return hashes({name: entry.get("sha256") if isinstance(entry, dict) else entry
                   for name, entry in value.items()})


def srec_memory(data):
    memory, entries = {}, []
    widths = {"0": 2, "1": 2, "2": 3, "3": 4, "5": 2, "6": 3, "7": 4, "8": 3, "9": 2}
    for number, line in enumerate(data.decode("ascii").splitlines(), 1):
        line = line.strip()
        if not line:
            continue
        if len(line) < 4 or line[0] != "S" or line[1] not in widths:
            raise ValueError("Invalid SREC line %d" % number)
        raw, width = bytes.fromhex(line[2:]), widths[line[1]]
        if not raw or raw[0] != len(raw) - 1 or len(raw) < width + 2 or sum(raw) & 255 != 255:
            raise ValueError("SREC checksum/count failed at line %d" % number)
        address, payload = int.from_bytes(raw[1:1 + width], "big"), raw[1 + width:-1]
        if line[1] in ("1", "2", "3"):
            if line[1] != "3":
                raise ValueError("RV32 fastboot proof requires S3 data")
            for offset, byte in enumerate(payload):
                key = address + offset
                if key in memory and memory[key] != byte:
                    raise ValueError("Conflicting SREC byte at 0x%x" % key)
                memory[key] = byte
        elif line[1] in ("7", "8", "9"):
            if line[1] != "7" or payload:
                raise ValueError("Expected S7 entry")
            entries.append(address)
    if len(entries) != 1 or not memory:
        raise ValueError("SREC needs data and exactly one entry")
    return memory, entries[0]


def normalized_tb(text, enabled):
    patterns = (
        r"(?m)^(\s*\.PER_CLK_GATING_ENABLE\(\s*1'b)([01])(\s*\),?\s*)$",
        r"(?m)^(\s*localparam\s+bit\s+EXPECT_GATE\s*=\s*)([01])(\s*;[^\n]*)$",
    )
    for pattern in patterns:
        found = list(re.finditer(pattern, text))
        if len(found) != 1 or int(found[0].group(2)) != int(enabled):
            raise ValueError("Wrong/missing/ambiguous generated TB gate setting")
        text = re.sub(pattern, lambda m: m.group(1) + "GATE_VARIANT" + m.group(3), text)
    if not re.search(r"\.I2S_USE_SOC_CLK\(\s*1'b1\s*\)", text):
        raise ValueError("Both comparison runs must use SYS-I2S")
    return text


def command_option(command, name):
    positions = [i for i, value in enumerate(command) if value == name]
    if len(positions) != 1 or positions[0] + 1 >= len(command):
        raise ValueError("Missing/ambiguous option " + name)
    return command[positions[0] + 1]


def plusarg(command, name):
    values = [value.split("=", 1)[1] for value in command if value.startswith("+" + name + "=")]
    if len(values) != 1:
        raise ValueError("Missing/ambiguous plusarg " + name)
    return values[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--gate-on", required=True, type=Path)
    parser.add_argument("--gate-off", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--expected-samples", type=int, default=48000)
    parser.add_argument("--expected-batch", type=int, default=10)
    parser.add_argument("--expected-ring-slots", type=int, default=32)
    parser.add_argument("--expected-timeout", type=int, default=1228800)
    parser.add_argument("--expected-result-irqs", type=int)
    parser.add_argument("--fixture", type=Path)
    parser.add_argument("--source-root", type=Path)
    parser.add_argument("--source-manifest", type=Path,
                        help="Optional authenticated upload manifest, including the separately compiled Macro model")
    parser.add_argument("--source-patch-manifest", type=Path, action="append", default=[],
                        help="Explicit file/SHA256 overrides of --source-manifest; repeat for disjoint patches")
    args = parser.parse_args()
    output = args.out.resolve()
    if output.exists():
        parser.error("Output exists; nothing overwritten: " + str(output))
    result = {"schema": "kws_soc_merge_common_golden_comparison", "revision": 1, "passed": False,
              "started_utc": datetime.now(timezone.utc).isoformat(), "checks": [],
              "comparison_tool_sha256": sha(Path(__file__).read_bytes()),
              "diagnostic_classifier_sha256": sha(Path(__file__).with_name("questa_integrity.py").read_bytes()),
              "proof_method": "identical executed SREC + common golden + audited CPU eight-word checks",
              "independent_actual_payload_dump": False, "actual_record_stream_sha256": None,
              "limits": ["No independent actual-payload bus dump is available.",
                         "No physical timing/power/CDC or board signoff is inferred."]}

    def require(okay, name, detail=None):
        record = {"name": name, "passed": bool(okay)}
        if detail is not None:
            record["detail"] = detail
        result["checks"].append(record)
        if not okay:
            raise ValueError(name + (": " + str(detail) if detail is not None else ""))

    def inspect(directory, enabled):
        label, root = ("gate_on" if enabled else "gate_off"), directory.resolve()
        summary = {"directory": str(root)}
        result[label] = summary
        report = json_object(root / "report.json")
        require(report.get("passed") is True and not report.get("error"), label + ": successful report")
        require(report.get("validation_inputs_unchanged") is True, label + ": inputs unchanged")
        modern = "frozen_source_sha256" in report
        validation_root = root / ("source" if modern else "validation_inputs")
        if modern:
            integrity_flags = ("frozen_source_unchanged", "production_source_unchanged",
                               "validation_inputs_unchanged", "frozen_fixture_unchanged",
                               "original_fixture_unchanged", "execution_inputs_unchanged",
                               "compile_dependencies_unchanged")
            require(all(report.get(key) is True for key in integrity_flags) and not report.get("integrity_error"),
                    label + ": complete frozen-run integrity gates")
        require(report.get("per_gating_enabled") is enabled, label + ": expected gate configuration")
        expected_options = {"i2s_uses_sys": True, "dynamic_clock": False, "overflow_first": False,
                            "reject_first": False, "bus_waits": False, "sessions": 1, "consumer_delay": 0,
                            "samples": args.expected_samples, "stop_after": 0, "notification_mode": "IRQ16 and WFI"}
        require(all(report.get(k) == v for k, v in expected_options.items()),
                label + ": steady real-CPU IRQ/WFI pair options", expected_options)
        hardware, validation = hashes(report.get("source_sha256")), hashes(report.get("validation_input_sha256"))
        if modern:
            frozen = hashes(report["frozen_source_sha256"])
            require(all(frozen.get(key) == value for key, value in hardware.items()) and
                    all(frozen.get(key) == value for key, value in validation.items()),
                    label + ": hardware and validation identities belong to the frozen source")
            require(all(key in validation for key in ("scripts/fullsoc/questa_integrity.py",
                                                     "tb/v1/models/abi2_cim_macro_model.sv")),
                    label + ": frozen diagnostic classifier and separately compiled Macro model")
            for name, expected in frozen.items():
                path = inside(validation_root, name)
                require(path.is_file() and sha(path.read_bytes()) == expected, label + ": frozen source " + name)
        require(all(name in hardware for name in REQUIRED_HW), label + ": critical hardware identities")
        require(all(name in validation for name in REQUIRED_INPUTS), label + ": frozen validation coverage")
        for name, expected in validation.items():
            path = inside(validation_root, name)
            require(path.is_file() and sha(path.read_bytes()) == expected, label + ": frozen " + name)
        artifacts = hashes(report.get("artifact_sha256"))
        for name in ("firmware.srec", "tb_kws_fullsoc_stream.sv"):
            require(name in artifacts and sha((root / name).read_bytes()) == artifacts[name],
                    label + ": actual artifact " + name)
        if modern:
            execution_inputs = hashes(report.get("execution_input_sha256"))
            require(all(key in execution_inputs for key in
                        ("firmware.srec", "firmware.json", "fixture_config.h", "tb_kws_fullsoc_stream.sv")),
                    label + ": complete generated execution input identities")
            for name, expected in execution_inputs.items():
                require(sha(inside(root, name).read_bytes()) == expected, label + ": actual execution input " + name)
        firmware = json_object(root / "firmware.json")
        firmware_sources = hashes(firmware.get("firmware_source_sha256"))
        require(all(firmware_sources.get(name) == validation[name] for name in REQUIRED_INPUTS[:4]),
                label + ": compiled source and frozen audited C/entry/link/header binding")
        require(firmware.get("notification_mode") == "IRQ16 and WFI" and
                firmware.get("implementation", "").startswith("C bare metal"), label + ": executed C identity")
        srec = (root / "firmware.srec").read_bytes()
        require(sha(srec) == firmware.get("firmware_srec_sha256"), label + ": SREC metadata binding")
        config = {key: int(value) for key, value in re.findall(
            r"(?m)^#define\s+FIXTURE_(\w+)\s+(\d+)u?\s*$", (root / "fixture_config.h").read_text(encoding="utf-8-sig"))}
        records = (args.expected_samples - 224) // 160 + 1 - 100
        expected_config = {"SAMPLES": args.expected_samples, "RECORDS": records, "SESSIONS": 1, "DELAY": 0,
                           "STOP_AFTER": 0, "REJECT_FIRST": 0, "OVERFLOW_FIRST": 0, "POLLING": 0,
                           "IRQ_BATCH": args.expected_batch, "IRQ_TIMEOUT": args.expected_timeout,
                           "RING_SLOTS": args.expected_ring_slots}
        require(records > 0 and all(config.get(k) == v for k, v in expected_config.items()),
                label + ": exact firmware parameters", expected_config)
        require(all(config.get(k) == firmware.get(v) for k, v in (
            ("LOAD_END", "load_end"), ("WRITES", "writes"), ("GOLD", "gold_address"),
            ("SAMPLES", "samples"), ("SESSIONS", "sessions"), ("DELAY", "consumer_delay"),
            ("STOP_AFTER", "stop_after"))), label + ": config/firmware metadata agreement")
        fixture = hashes(firmware.get("fixture_sha256"))
        require(all(name in fixture for name in REQUIRED_FIXTURE), label + ": model/PCM/golden identity coverage")
        if modern:
            require(hashes(report.get("fixture_sha256")) == fixture,
                    label + ": compiled firmware and actual frozen serial fixture identities agree")
        commands = report.get("commands")
        require(isinstance(commands, list) and bool(commands) and
                all(isinstance(c, dict) and isinstance(c.get("command"), list) and
                    c.get("returncode") == 0 and not c.get("timed_out") for c in commands),
                label + ": every command completed successfully, no timeout")
        execution = [c["command"] for c in commands if c.get("log") == "run.log"]
        builds = [c["command"] for c in commands if c.get("log") == "firmware.log"]
        tb_builds = [c["command"] for c in commands if c.get("log") == "tb_compile.log"]
        require(len(execution) == len(builds) == len(tb_builds) == 1,
                label + ": unique firmware/TB build and execution commands")
        executed = plusarg(execution[0], "BINARY_SREC_PATH").replace("\\", "/")
        built_out = command_option(builds[0], "--out").replace("\\", "/").rstrip("/")
        require(executed == built_out + "/firmware.srec" and
                plusarg(execution[0], "FIXTURE").replace("\\", "/") ==
                command_option(builds[0], "--fixture").replace("\\", "/") and
                "+BOOTMODE=fastboot" in execution[0] and "work.tb_kws_fullsoc_stream" in execution[0],
                label + ": simulator executes this SREC and matching fixture")
        require(built_out + "/tb_kws_fullsoc_stream.sv" in [str(v).replace("\\", "/") for v in tb_builds[0]],
                label + ": simulator TB library was compiled from this actual TB artifact")
        macro_arguments = [str(v).replace("\\", "/") for v in tb_builds[0]
                           if str(v).replace("\\", "/").endswith("/tb/v1/models/abi2_cim_macro_model.sv")]
        require(len(macro_arguments) == 1, label + ": identified actual behavioral Macro compilation")
        if modern:
            require(macro_arguments[0] == built_out + "/source/tb/v1/models/abi2_cim_macro_model.sv",
                    label + ": behavioral Macro is compiled from the frozen source tree")
        summary["macro_model_compile_argument"] = macro_arguments[0]
        text = (root / "run.log").read_text(encoding="utf-8", errors="replace")
        actual_acceptance = evaluate_run_log(text, require_irq=True, require_bus_waits=False)
        require(actual_acceptance["passed"], label + ": actual transcript acceptance",
                actual_acceptance["errors"])
        if modern:
            require(report.get("acceptance") == actual_acceptance,
                    label + ": native acceptance agrees with current exact diagnostic/JTAG policy")
            require(artifacts.get("run.log") == sha((root / "run.log").read_bytes()),
                    label + ": actual simulation transcript digest")
        require(not re.search(r"\*\*\s*(?:Error|Fatal):|FULLSOC_\w*(?:FAIL|WATCHDOG)|CPU_ERROR\s+[1-9]\d*|timed?\s*out",
                              text, re.I), label + ": no simulator/CPU/watchdog failure")

        def marker(pattern, names, description):
            matches = re.findall(pattern, text)
            require(len(matches) == 1, label + ": unique " + description)
            return dict(zip(names, [int(value) for value in matches[0]]))

        final = marker(r"FULLSOC_STREAM_CPU_PASS stage=(\d+) records=(\d+) samples=(\d+) serial_slots=(\d+)",
                       ("stage", "records", "samples", "serial_slots"), "completion")
        irq = marker(r"FULLSOC_IRQ_PASS ack=(\d+) handlers=(\d+) wfi=(\d+) sleeping_cycles=(\d+) result_irqs=(\d+) terminal_irqs=(\d+)",
                     ("ack", "handlers", "wfi", "sleeping_cycles", "result_irqs", "terminal_irqs"), "IRQ/WFI")
        gate = marker(r"FULLSOC_PER_GATE_PASS enabled=(\d+) closed_cycles=(\d+) words=(\d+) irq_acks=(\d+)",
                      ("enabled", "closed_cycles", "words", "irq_acks"), "PER")
        progress = [int(v) for v in re.findall(r"CPU_RECORD\s+(\d+)\s+t=", text)]
        stages = [int(v) for v in re.findall(r"CPU_STAGE\s+(\d+)\s+t=", text)]
        sessions = [int(v) for v in re.findall(r"CPU_SESSION_DONE\s+(\d+)", text)]
        require(progress == list(range(1, records + 1)) and stages == [1, 2, 3, 5] and sessions == [1],
                label + ": complete checked-record progress and acknowledged session")
        require(final["stage"] == 5 and final["records"] == records and final["samples"] == args.expected_samples and
                final["serial_slots"] >= 2 * args.expected_samples - 1, label + ": exact completion counts")
        require(all(value > 0 for value in irq.values()), label + ": real IRQ, ISR, WFI and hardware sleep")
        require(gate["enabled"] == int(enabled) and
                (all(gate[k] > 0 for k in ("closed_cycles", "words", "irq_acks")) if enabled else
                 all(gate[k] == 0 for k in ("closed_cycles", "words", "irq_acks"))), label + ": gate behavior")
        if args.expected_result_irqs is not None:
            require(irq["result_irqs"] == args.expected_result_irqs, label + ": explicitly requested result IRQ count")
        source = inside(validation_root, "sw/fullsoc/acceptance.c").read_text(encoding="utf-8-sig")
        compact = re.sub(r"\s+", "", re.sub(r"/\*.*?\*/|//[^\n]*", "", source, flags=re.S))
        contracts = (
            "return*(volatileuint32_t*)a;", "if(got!=want)fail(code,got,want);",
            "check(rec,seq,10);check(rec+4,1,11);check(rec+8,100+consumed,12);",
            "check(rec+12,consumed<116?1:0,13);check(rec+28,0,14);",
            "for(uint32_tj=0;j<3;j++)check(rec+16+4*j,gold[consumed*3+j],20+j);",
            "consumed++;wr(CTRL+KWS_CTRL_CONSUMER,consumed);wr(PROGRESS+4,consumed);",
            "elseif(consumed!=FIXTURE_RECORDS)fail(26,consumed,FIXTURE_RECORDS);",
        )
        require(all(value in compact for value in contracts), label + ": audited volatile eight-word CPU contract")
        tb = (root / "tb_kws_fullsoc_stream.sv").read_text(encoding="utf-8-sig")
        require("cpu_error != 0" in tb and "FULLSOC_STREAM_NOT_IDLE" in tb,
                label + ": CPU error and final task/DMA/control retirement guarded")
        memory, entry = srec_memory(srec)
        require(entry == firmware.get("entry"), label + ": SREC entry")
        golden = bytes(memory[config["GOLD"] + i] for i in range(records * 12))
        if modern:
            for name in REQUIRED_FIXTURE:
                require(sha(inside(root / "fixture", name).read_bytes()) == fixture[name],
                        label + ": actual frozen required fixture " + name)
            numeric = bytes(int(v, 16) for v in (root / "fixture/pcm_fixture/logits.mem").read_text(encoding="utf-8").split())
            require(numeric[:len(golden)] == golden, label + ": frozen serial fixture golden equals executed SREC")
        expected_stream = b"".join(
            struct.pack("<IIII", 1, 1, 100 + i, int(i < 116)) +
            golden[i * 12:(i + 1) * 12] + struct.pack("<I", 0) for i in range(records))
        version_logs = [c["log"] for c in commands if c.get("log") in ("version.log", "version_vsim.log")]
        require(len(version_logs) == 1, label + ": unique actual vsim version log")
        version_log = version_logs[0]
        if modern:
            require(artifacts.get(version_log) == sha((root / version_log).read_bytes()),
                    label + ": actual simulator version transcript digest")
        version_text = (root / version_log).read_text(encoding="utf-8", errors="replace")
        versions = re.findall(r"(?mi)^.*(?:Questa|ModelSim|vsim).*\d{4}\.\d[^\r\n]*", version_text)
        require(bool(versions), label + ": actual simulator version evidence")
        summary.update(final=final, irq=irq, per_gate=gate, cpu_error=0, config=config,
                       firmware_srec_sha256=sha(srec), embedded_golden_payload_sha256=sha(golden),
                       expected_record_stream_sha256=sha(expected_stream), simulator_version_lines=versions,
                       record_generation_checked_by_firmware=1, cpu_record_progress_count=len(progress),
                       legacy_jtag=actual_acceptance["jtag"],
                       jtag_scope=actual_acceptance["jtag_scope"],
                       allowlisted_unused_dpi_warnings=actual_acceptance["allowlisted_warnings"],
                       cpu_word_comparisons_from_audited_contract=records * 8,
                       startup_records_from_audited_contract=min(116, records),
                       full_history_records_from_audited_contract=max(0, records - 116),
                       execution_srec_argument=executed, fixture_argument=plusarg(execution[0], "FIXTURE"),
                       source_layout="source" if modern else "validation_inputs",
                       frozen_fixture_required_files_verified=len(REQUIRED_FIXTURE) if modern else 0,
                       evidence_sha256={name: sha((root / name).read_bytes()) for name in (
                           "report.json", "firmware.json", "firmware.srec", "fixture_config.h",
                           "tb_kws_fullsoc_stream.sv", version_log, "run.log")})
        return {"report": report, "hardware": hardware, "validation": validation, "fixture": fixture,
                "firmware": firmware, "config": config, "srec": srec, "tb": normalized_tb(tb, enabled),
                "golden": golden, "versions": versions, "validation_root": validation_root, "modern": modern}

    try:
        on, off = inspect(args.gate_on, True), inspect(args.gate_off, False)
        require(on["hardware"] == off["hardware"], "pair: identical hardware source SHA256 map")
        tb_keys = {key for key in set(on["validation"]) | set(off["validation"])
                   if PurePosixPath(key).name == "tb_kws_fullsoc_stream.sv"}
        require({k: v for k, v in on["validation"].items() if k not in tb_keys} ==
                {k: v for k, v in off["validation"].items() if k not in tb_keys},
                "pair: identical frozen validation apart from generated TB configuration")
        for key in tb_keys:
            require(key in on["validation"] and key in off["validation"],
                    "pair: both generated validation TBs present: " + key)
            left = inside(on["validation_root"], key).read_text(encoding="utf-8-sig")
            right = inside(off["validation_root"], key).read_text(encoding="utf-8-sig")
            require(normalized_tb(left, True) == normalized_tb(right, False),
                    "pair: generated validation TB changes only gate settings: " + key)
        require(on["tb"] == off["tb"], "pair: generated TB differs only in gate/expected-gate settings")
        for key in OPTIONS:
            require(on["report"].get(key) == off["report"].get(key), "pair: same option " + key)
        require(on["modern"] == off["modern"], "pair: same frozen-run provenance layout")
        if on["modern"]:
            require(hashes(on["report"]["frozen_source_sha256"]) == hashes(off["report"]["frozen_source_sha256"]),
                    "pair: identical complete frozen source SHA256 map")
            for side in (on, off):
                identity = dict(side["report"].get("compile_identity", {}))
                fingerprint = identity.pop("fingerprint", None)
                encoded = json.dumps(identity, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode("utf-8")
                require(bool(identity) and fingerprint == sha(encoded), "pair: authentic compile identity fingerprint")
                require(identity.get("schema") == "kws-fullsoc-questa-compile-v1" and
                        hashes(identity.get("sources_sha256")) == side["hardware"] and
                        bool(identity.get("groups")) and bool(identity.get("tool_identity")) and
                        bool(identity.get("uvm", {}).get("files_sha256")) and
                        identity.get("overlays", {}).get("bus_waits") is False and
                        identity.get("manifest_sha256") == side["hardware"].get(identity.get("manifest")),
                        "pair: full source/options/tool/UVM/overlay compile identity")
                policy = identity["tool_identity"].get("compile_policy", {})
                require(identity["tool_identity"] == side["report"].get("tool_identity") and
                        policy.get("driver_sha256") == side["validation"]["scripts/fullsoc/run_questa.py"] and
                        policy.get("identity_helper_sha256") == side["validation"]["scripts/fullsoc/questa_integrity.py"],
                        "pair: actual tool and frozen compile-policy identity binding")
            require(on["report"]["compile_identity"] == off["report"]["compile_identity"],
                    "pair: identical ordered compile inputs/options/tool/UVM/overlay identity")
            left_args, right_args = dict(on["report"].get("arguments", {})), dict(off["report"].get("arguments", {}))
            require(bool(left_args) and bool(right_args), "pair: full launcher arguments present")
            for values in (left_args, right_args):
                values.pop("out", None)
                values.pop("disable_per_gating", None)
            require(left_args == right_args, "pair: launcher arguments differ only in output path and PER gating")
        for key, description in (("config", "parsed firmware parameters"), ("srec", "actually executed SREC bytes"),
                                 ("fixture", "full model/PCM/golden SHA256 map"), ("golden", "embedded golden"),
                                 ("versions", "simulator version")):
            require(on[key] == off[key], "pair: identical " + description)
        compiler = on["firmware"].get("compiler_sha256", "")
        require(bool(re.fullmatch(r"[0-9a-fA-F]{64}", compiler)) and
                compiler == off["firmware"].get("compiler_sha256"), "pair: same identified compiler")
        actual_source_count = actual_fixture_count = 0
        require(not args.source_patch_manifest or bool(args.source_manifest),
                "source patch manifests require an authenticated base source manifest")
        if args.source_manifest:
            upload = json_object(args.source_manifest)
            upload_files = manifest_hashes(upload["files"])
            patched_paths, patches = set(), []
            for patch_path in args.source_patch_manifest:
                patch = json_object(patch_path)
                require(patch.get("base_hardware_commit") == upload.get("source_commit") and
                        bool(upload.get("source_commit")),
                        "source patch identifies the exact base source commit")
                patch_files = manifest_hashes(patch["files"])
                require(not patched_paths.intersection(patch_files),
                        "source patch file sets are disjoint and unambiguous")
                patched_paths.update(patch_files)
                upload_files.update(patch_files)
                patches.append({"path": str(patch_path.resolve()), "sha256": sha(patch_path.read_bytes()),
                                "base_hardware_commit": patch["base_hardware_commit"],
                                "files": patch_files, "archive_sha256": patch.get("archive_sha256")})
            authenticated = dict(on["hardware"])
            if on["modern"]:
                authenticated.update(hashes(on["report"]["frozen_source_sha256"]))
            require(all(upload_files.get(key) == value for key, value in authenticated.items()),
                    "authenticated base plus explicit patches binds every reported hardware/frozen source")
            macro_name = "tb/v1/models/abi2_cim_macro_model.sv"
            require(macro_name in upload_files, "upload manifest includes separately compiled behavioral Macro")
            result["upload_manifest"] = {"path": str(args.source_manifest.resolve()),
                                         "sha256": sha(args.source_manifest.read_bytes()),
                                         "source_commit": upload.get("source_commit"),
                                         "macro_model_sha256": upload_files[macro_name]}
            result["source_patch_manifests"] = patches
            result["authenticated_source_files"] = len(authenticated)
            result["patched_source_files_in_run"] = sorted(patched_paths.intersection(authenticated))
            if args.source_root:
                require(sha(inside(args.source_root.resolve(), macro_name).read_bytes()) == upload_files[macro_name],
                        "actual separately compiled behavioral Macro bytes match upload manifest")
        elif "tb/v1/models/abi2_cim_macro_model.sv" not in on["hardware"] and "tb/v1/models/abi2_cim_macro_model.sv" not in on["validation"]:
            result["limits"].append("The run's source_sha256 map omits the separately compiled behavioral Macro; no upload manifest was supplied here.")
        if args.source_root:
            for name, expected in on["hardware"].items():
                require(sha(inside(args.source_root.resolve(), name).read_bytes()) == expected,
                        "actual source bytes: " + name)
                actual_source_count += 1
        if args.fixture:
            for name in REQUIRED_FIXTURE:
                require(sha(inside(args.fixture.resolve(), name).read_bytes()) == on["fixture"][name],
                        "actual required fixture bytes: " + name)
                actual_fixture_count += 1
            numeric = bytes(int(v, 16) for v in (args.fixture / "pcm_fixture/logits.mem").read_text(encoding="utf-8").split())
            require(numeric[:len(on["golden"])] == on["golden"], "actual fixture logits equal embedded golden")
        result.update(passed=True, record_equality_via_common_golden=True,
                      actual_source_files_verified=actual_source_count, actual_fixture_files_verified=actual_fixture_count,
                      generated_tb_validation_keys=sorted(tb_keys),
                      irq_service_counts_equal=result["gate_on"]["irq"]["result_irqs"] == result["gate_off"]["irq"]["result_irqs"],
                      note="IRQ service counts are observed; pending can coalesce. No actual-payload digest is claimed.")
    except (OSError, ValueError, KeyError, TypeError, UnicodeError, AttributeError, IndexError, struct.error) as exc:
        result.update(error=str(exc), record_equality_via_common_golden=False)
    result["finished_utc"] = datetime.now(timezone.utc).isoformat()
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("x", encoding="utf-8") as stream:
        json.dump(result, stream, indent=2)
        stream.write("\n")
    print("SOC_MERGE_COMPARISON_PASS" if result["passed"] else "SOC_MERGE_COMPARISON_FAIL", output)
    if not result["passed"]:
        print(result.get("error", "Comparison failed"), file=sys.stderr)
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
