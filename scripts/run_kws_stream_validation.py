#!/usr/bin/env python3
"""Reproduce streaming KWS P0-P4 in serial, retaining each command and report.

The default campaign rebuilds derived fixtures, runs Python tests, then executes
the real engine/store, full NPU, control, continuous FE and PCM-system benches.
--smoke shortens RTL data sessions only; it is not a full acceptance campaign.
--stage selects exact stages, so omitted fixture preparation requires existing
assets. --skip-fixtures keeps P0 Python tests but reuses authenticated artifacts.
Negative checker tests are opt-in and require their specific numeric failure.
This runner does not invoke Vivado synthesis or alter the RTL simulation runner.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
RTL_RUNNER = "scripts/run_kws_stream_rtl.py"
STAGES = ("P0", "P1", "P2", "P3", "P4")
FE_TABLES = "kws-stream-eval-20261013/bundle/frontend_alternate/frontend"


def now():
    return datetime.now(timezone.utc).isoformat()


def save(path, data):
    path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def record_file(path):
    path = path.resolve()
    if not path.is_file():
        return dict(path=str(path), exists=False)
    data = path.read_bytes()
    return dict(path=str(path), exists=True, bytes=len(data), sha256=hashlib.sha256(data).hexdigest())


def pcm_fixture_expectations(path, report):
    """Authenticate the frozen PCM inputs and derive complete comparison totals."""
    if str(ROOT) not in sys.path:
        sys.path.insert(0, str(ROOT))
    from tools.compile_kws_stream_schedule import _validate_rtl_schedule

    fixture = Path(path).parent / "fixture"
    hashes = {name.replace("\\", "/"): digest
              for name, digest in report.get("fixture_hashes", {}).items()}

    def read_frozen(relative):
        source = fixture / relative
        if not source.is_file():
            raise ValueError("missing frozen PCM audit input: " + relative)
        data = source.read_bytes()
        if hashlib.sha256(data).hexdigest() != hashes.get(relative):
            raise ValueError("frozen PCM audit input hash mismatch: " + relative)
        return data.decode("utf-8")

    schedule = json.loads(read_frozen("stream_schedule.json"))
    _validate_rtl_schedule(schedule)
    selection = report.get("schedule_selection")
    if selection is not None and any(selection.get(key) != expected for key, expected in (
            ("profile", schedule["profile"]),
            ("schedule_sha256", schedule["schedule_sha256"]),
            ("image_sha256", schedule["source"]["image_sha256"]))):
        raise ValueError("PCM fixture differs from selected RTL schedule")

    def counts(relative):
        words = read_frozen(relative).split()
        if len(words) != 4 or any(re.fullmatch(r"[0-9a-fA-F]{1,8}", word) is None for word in words):
            raise ValueError("invalid frozen PCM counts: " + relative)
        return [int(word, 16) for word in words]

    pcm_counts = counts("pcm_fixture/counts.mem")
    column_counts = counts("pcm_fixture/session0/column_counts.mem")
    model, tensors = schedule["model"], schedule["tensors"]

    def session(samples):
        # The continuous FE commits frame 0 at sample 257; subsequent frames
        # require hop * frame_id + 224 samples. STOP drops an incomplete frame.
        frames = 0 if samples < 257 else (samples - 224) // model["input_hop_samples"] + 1
        decisions = max(0, frames - model["first_decision_input_frame"])
        columns = column_bytes = 0
        for step in schedule["steps"]:
            executions = decisions if step["mode"] == "DECISION" else max(0, frames - step["lag"])
            columns += executions
            column_bytes += executions * tensors[step["output_tensor_id"]]["frame_bytes"]
        return dict(samples=samples, frames=frames, decisions=decisions,
                    feature_bytes=frames * tensors[model["input_tensor_id"]]["frame_bytes"],
                    column_count=columns, column_bytes=column_bytes,
                    gap_values=max(0, frames - model["decision_lag"]) * model["pool_channels"],
                    logit_bytes=decisions * tensors[model["output_tensor_id"]]["frame_bytes"])

    full = session(pcm_counts[0])
    if pcm_counts[0] < 257 or pcm_counts != [
            full["samples"], full["frames"], full["feature_bytes"] // 8, full["decisions"]]:
        raise ValueError("PCM fixture sample/frame/decision counts disagree with schedule and FE")
    if column_counts != [full["column_count"], full["column_bytes"], full["frames"], full["decisions"]]:
        raise ValueError("PCM fixture column counts disagree with schedule")
    return dict(profile=schedule["profile"], schedule_sha256=schedule["schedule_sha256"],
                full=full, restart_sessions=[session(1200), session(257)],
                sample_hz=model["input_sample_rate_hz"],
                first_decision_input_frame=model["first_decision_input_frame"],
                first_full_context_input_frame=model["first_full_context_input_frame"])


def audit_rtl_report(path, report, *, expected_npu_decisions=217, require_pre_lut=False):
    """Require real execution and meaningful observed comparisons for each top.

    These are evidence gates, not a replacement for the benches' detailed
    numerical/protocol scoreboards. A short warmup run may have zero logits;
    its mode and limited coverage remain explicit in the campaign report.
    """
    if report.get("passed") is not True or not report.get("source_hashes"):
        raise ValueError("RTL report lacks a passing frozen-source run: " + str(path))
    logs = {p.name: p.read_text(encoding="utf-8", errors="replace")
            for p in Path(path).parent.glob("*-xsim.log")}
    if not logs or not report.get("runs"):
        raise ValueError("RTL report contains no simulations: " + str(path))
    evidence = []
    for run in report["runs"]:
        top = run["top"]
        if run.get("compiled") is not True or run.get("executed") is not True:
            raise ValueError("compile-only/skipped RTL run cannot pass audit: " + top)
        matching = [(name, text) for name, text in logs.items()
                    if re.search(r"(?m)^" + re.escape(top) + r" PASS(?:\s|$)", text)]
        if len(matching) != 1:
            raise ValueError("missing/ambiguous simulation PASS log: " + top)
        name, text = matching[0]
        if re.search(r"(?im)^\s*(?:Fatal|ERROR):", text):
            raise ValueError("simulator failure present despite PASS: " + top)
        prefix = "CONTINUOUS_FE_PASS" if top == "kws_fe_continuous_tb" else top + " PASS"
        lines = [line for line in text.splitlines() if line.startswith(prefix)]
        if len(lines) != 1:
            raise ValueError("missing/duplicate comparison summary: " + top)
        values = dict(re.findall(r"\b([a-zA-Z_][a-zA-Z_0-9]*)=(-?\d+)\b", lines[0]))

        realtime = None
        pcm_expected = None
        pcm_timing = None

        def require_count(key, minimum=1, exact=None, counts=None):
            observed = values if counts is None else counts
            if key not in observed:
                raise ValueError(f"{top}: missing observed counter {key}")
            value = int(observed[key])
            if value < minimum or (exact is not None and value != exact):
                raise ValueError(f"{top}: vacuous/unexpected {key}={value}")

        if top in {"abi2_stream_nfu_tb", "abi2_stream_cim_tb"}:
            for key in ("cases", "stalls"):
                require_count(key)
        elif top == "kws_stream_state_store_tb":
            for key in ("checks", "reads", "writes", "holds"):
                require_count(key)
        elif top == "kws_stream_ctrl_tb":
            for key in ("abort", "flush", "negative", "stop_drain", "sessions", "terminals", "commands", "addresses", "output_beats", "commits"):
                require_count(key)
        elif top == "kws_npu_stream_tb":
            require_count("checked")
            if require_pre_lut:
                require_count("pre_lut_values")
            require_count("cycles")
            require_count("mode", 0)
            if int(values["mode"]) == 0:
                require_count("gap_int32")
                require_count("decisions", exact=expected_npu_decisions)
                require_count("output_stalls")
        elif top == "kws_fe_continuous_pcm_ring_tb":
            for key in ("checks", "wrap_writes", "held_response_cycles"):
                require_count(key)
            require_count("simultaneous", 3)
            require_count("full_release", exact=1)
            require_count("invalid_release", exact=2)
            require_count("begins", exact=4)
            require_count("flushes", exact=1)
        elif top == "kws_fe_continuous_tb":
            require_count("mode", 0)
            require_count("jobs", exact=17)
            require_count("checked_beats", exact=820 if int(values["mode"]) == 0 else 170)
            require_count("abort_phases", exact=11111)
            require_count("flushes", exact=1)
            require_count("output_stalls")
            require_count("cycles")
            require_count("pending", 0, exact=0)
            if int(values["mode"]) == 0:
                require_count("max_level", exact=1024)
                require_count("pcm_stalls")
        elif top == "kws_pcm_stream_tb":
            require_count("mode", 0)
            require_count("column_bytes")
            require_count("cycles")
            mode = int(values["mode"])
            if mode not in (0, 1, 2, 3):
                raise ValueError("unsupported PCM audit mode")
            if mode in (0, 3):
                pcm_expected = pcm_fixture_expectations(path, report)
                sessions = [pcm_expected["full"]]
                if mode == 0:
                    sessions += pcm_expected["restart_sessions"]
                session_lines = [line for line in text.splitlines() if line.startswith("PCM_SESSION ")]
                if len(session_lines) != len(sessions):
                    raise ValueError("missing/duplicate PCM session comparisons: " + top)
                for line, expected in zip(session_lines, sessions):
                    observed = dict(re.findall(r"\b([a-zA-Z_][a-zA-Z_0-9]*)=(-?\d+)\b", line))
                    for key in ("samples", "frames", "decisions", "column_bytes", "gap_values"):
                        require_count(key, 0, exact=expected[key], counts=observed)
                for key in ("column_bytes", "gap_values", "decisions"):
                    require_count(key, 0, exact=sum(session[key] for session in sessions))
            if mode == 2:
                require_count("logit_abort", exact=1)
                require_count("decisions", exact=1)
                require_count("gap_values")
            elif mode == 3:
                rt_lines = [line for line in text.splitlines() if line.startswith("PCM_REALTIME ")]
                if len(rt_lines) != 1:
                    raise ValueError("missing/duplicate real-time summary: " + top)
                realtime = dict(re.findall(r"\b([a-zA-Z_][a-zA-Z_0-9]*)=(-?\d+)\b", rt_lines[0]))
                clock_hz, sample_hz = 25000000, pcm_expected["sample_hz"]
                interval_low = clock_hz // sample_hz
                interval_high = (clock_hz + sample_hz - 1) // sample_hz
                fixed = dict(clock_hz=clock_hz, sample_hz=sample_hz, interval_low=interval_low,
                             interval_high=interval_high, sample_deadline_miss=0)
                fixed.update({key: pcm_expected["full"][key] for key in
                              ("samples", "frames", "decisions", "feature_bytes",
                               "column_bytes", "gap_values", "logit_bytes")})
                for key, expected in fixed.items():
                    require_count(key, 0, exact=expected, counts=realtime)
                require_count("session_cycles", pcm_expected["full"]["samples"] * clock_hz // sample_hz,
                              counts=realtime)
                require_count("max_sample_wait_cycles", 0, counts=realtime)
                if int(realtime["max_sample_wait_cycles"]) >= interval_high:
                    raise ValueError("real-time sample waited beyond the next release: " + top)
                for key in ("boundaries", "packet_abort", "logit_abort", "discarded_beats"):
                    require_count(key, 0, exact=0)
                if int(values["cycles"]) < int(realtime["session_cycles"]):
                    raise ValueError("real-time elapsed cycles exceed the complete run: " + top)
                timing_lines = [line for line in text.splitlines() if line.startswith("PCM_TIMING ")]
                # Earlier benches did not emit latency measurements. When
                # present, keep and validate the observed measurements.
                if timing_lines:
                    if len(timing_lines) != 1:
                        raise ValueError("duplicate PCM timing summary: " + top)
                    pcm_timing = dict(re.findall(r"\b([a-zA-Z_][a-zA-Z_0-9]*)=(-?\d+)\b", timing_lines[0]))
                    full_context = max(0, pcm_expected["full"]["frames"] -
                                       pcm_expected["first_full_context_input_frame"])
                    require_count("full_context_results", 0, exact=full_context, counts=pcm_timing)
                    require_count("startup_results", 0,
                                  exact=pcm_expected["full"]["decisions"] - full_context, counts=pcm_timing)
                    for key in ("first_pcm_to_valid_cycles", "frontier_to_feature_cycles",
                                "feature_to_valid_cycles", "first_valid_to_handshake_cycles",
                                "first_packet_cycles", "min_logit_interval_cycles",
                                "max_logit_interval_cycles"):
                        require_count(key, 0, counts=pcm_timing)
                    timing = {key: int(value) for key, value in pcm_timing.items()}
                    if (timing["first_pcm_to_valid_cycles"] <
                            timing["frontier_to_feature_cycles"] + timing["feature_to_valid_cycles"] or
                            timing["min_logit_interval_cycles"] > timing["max_logit_interval_cycles"]):
                        raise ValueError("inconsistent PCM latency ordering: " + top)
                    first_packet = (timing["first_pcm_to_valid_cycles"] +
                                    timing["first_valid_to_handshake_cycles"] + timing["first_packet_cycles"])
                    if first_packet > int(realtime["session_cycles"]):
                        raise ValueError("PCM first packet exceeds session duration: " + top)
                    require_count("first_full_context_from_pcm_cycles", first_packet if full_context else -1,
                                  exact=None if full_context else -1, counts=pcm_timing)
                    if full_context and timing["first_full_context_from_pcm_cycles"] > int(realtime["session_cycles"]):
                        raise ValueError("PCM full context exceeds session duration: " + top)
            else:
                require_count("boundaries", exact=7)
                require_count("packet_abort", exact=1)
                require_count("discarded_beats", exact=3)
        else:
            raise ValueError("no comparison evidence gate defined for " + top)
        normalized_sources = {key.replace("\\", "/"): digest for key, digest in report["source_hashes"].items()}
        dut_sources = {key: digest for key, digest in normalized_sources.items()
                       if key.startswith(("rtl/", "generated/"))}
        verification_sources = {key: digest for key, digest in normalized_sources.items() if key not in dut_sources}
        evidence.append(dict(top=top, log=record_file(Path(path).parent / name),
                             summary=lines[0], counters=values, observed_execution=True,
                             realtime_counters=realtime,
                             pcm_fixture_expectations=pcm_expected,
                             pcm_timing_counters=pcm_timing,
                             nonvacuity="passed", source_file_count=len(report["source_hashes"]),
                             source_set_sha256=hashlib.sha256(json.dumps(report["source_hashes"],sort_keys=True).encode()).hexdigest(),
                             dut_source_hashes=dut_sources, verification_source_hashes=verification_sources,
                             fixture_file_count=len(report.get("fixture_hashes", {})),
                             fixture_set_sha256=hashlib.sha256(json.dumps(report.get("fixture_hashes",{}),sort_keys=True).encode()).hexdigest(),
                             session_summaries=[line for line in text.splitlines()
                                                if line.startswith(("STREAM_SESSION ", "PCM_SESSION ", "PCM_BOUNDARY ", "PCM_REALTIME ", "PCM_TIMING "))]))
    return evidence


def plan(args, work):
    stages = set(args.stage or STAGES)
    mode = "MODE=1" if args.smoke else "MODE=0"
    fe_fixture = args.fe_fixture
    if fe_fixture is None:
        fe_fixture = ROOT / "build/kws-continuous-fe-fixture-20261015" if args.skip_fixtures or "P0" not in stages else work / "continuous_fe_fixture"
    if not fe_fixture.is_absolute():
        fe_fixture = ROOT / fe_fixture
    steps = []

    def add(stage, name, argv, *, artifacts=(), failure=None, prerequisites=(), unittest=False):
        if stage in stages:
            steps.append(dict(stage=stage, name=name, command=[sys.executable, *map(str, argv)],
                              artifacts=list(map(str, artifacts)),
                              prerequisites=list(map(str, prerequisites)),
                              expected_failure=failure, unittest=unittest))

    def module(stage, name, module_name, *extra, **kwargs):
        add(stage, name, ["-m", module_name, *extra], **kwargs)

    def rtl(stage, name, filelist, tops, fixture="build/kws_stream_v1", *, negative=None, extra=()):
        argv = [RTL_RUNNER, "--filelist", filelist, "--fixture", fixture,
                "--legacy-profile",
                "--seed", str(args.seed), "--timeout", str(args.rtl_timeout),
                "--xsim-bin", args.xsim_bin]
        for top in tops:
            argv += ["--top", top]
        for value in extra:
            argv += ["--plusarg", value]
        add(stage, name, argv, failure=negative,
            prerequisites=[ROOT / filelist, ROOT / fixture])

    if not args.skip_fixtures:
        module("P0", "compile_schedule", "tools.compile_kws_stream_schedule",
               artifacts=[ROOT / "build/kws_stream_v1/stream_schedule.json", ROOT / "generated/stream/kws_stream_schedule.svh"],
               prerequisites=[ROOT / "build/w8a8_program/model_image.bin", ROOT / "build/w8a8_program/manifest.json",
                              ROOT / "build/w8a8_lowering_ir.json"])
        module("P0", "feature_reference_fixture", "tools.kws_stream_fixture", "--session-frames", "360,173",
               artifacts=[ROOT / "build/kws_stream_v1/fixture/fixture_manifest.json"])
        module("P0", "authenticated_model_banks", "tools.kws_stream_assets", "model",
               artifacts=[ROOT / "build/kws_stream_v1/model/model_manifest.json"],
               prerequisites=[ROOT / "build/w8a8_rtl_fixture_s0/fixture_manifest.json"])
        module("P0", "column_fixtures", "tools.kws_stream_assets", "columns",
               artifacts=[ROOT / "build/kws_stream_v1/fixture/session0/column_manifest.json",
                          ROOT / "build/kws_stream_v1/fixture/session1/column_manifest.json"])
        module("P0", "pcm_system_reference", "tools.kws_stream_assets", "pcm", "--samples", "32000", "--tables", args.fe_tables,
               artifacts=[ROOT / "build/kws_stream_v1/pcm_fixture/fixture_manifest.json"])
        module("P0", "continuous_fe_reference", "tools.kws_continuous_fe_reference",
               "--tables", args.fe_tables, "--output", fe_fixture, "--samples", "22000",
               artifacts=[fe_fixture / "report.json"], prerequisites=[ROOT / args.fe_tables / "manifest.json"])
    module("P0", "python_contract_tests", "unittest", "-v", "tools.test_kws_stream_schedule",
           "tools.test_kws_stream_reference", "tools.test_kws_stream_assets", "tools.test_kws_continuous_fe_reference",
           unittest=True, prerequisites=[ROOT / "build/kws_stream_v1/stream_schedule.json",
                                        ROOT / "build/kws_stream_v1/fixture/fixture_manifest.json",
                                        ROOT / "build/kws_stream_v1/pcm_fixture/fixture_manifest.json"])
    rtl("P1", "stream_engines", "tb/v1/stream/engine_files.f", ["abi2_stream_nfu_tb", "abi2_stream_cim_tb"])
    rtl("P1", "state_store", "tb/v1/stream/state_store_files.f", ["kws_stream_state_store_tb"])
    rtl("P2", "feature_stream_network", "tb/v1/stream/full_files.f", ["kws_npu_stream_tb"], extra=[mode])
    rtl("P3", "stream_control", "tb/v1/stream/ctrl_files.f", ["kws_stream_ctrl_tb"])
    rtl("P4", "continuous_pcm_ring", "rtl/v1/frontend/kws_fe_continuous_files.f", ["kws_fe_continuous_pcm_ring_tb"],
        fixture=str(fe_fixture))
    rtl("P4", "continuous_frontend", "rtl/v1/frontend/kws_fe_continuous_files.f", ["kws_fe_continuous_tb"],
        fixture=str(fe_fixture), extra=[mode])
    rtl("P4", "pcm_system", "tb/v1/stream/pcm_files.f", ["kws_pcm_stream_tb"], extra=[mode])
    if not args.smoke:
        rtl("P4", "pcm_published_logit_abort", "tb/v1/stream/pcm_files.f", ["kws_pcm_stream_tb"], extra=["MODE=2"])
        rtl("P4", "pcm_realtime_25mhz", "tb/v1/stream/pcm_files.f", ["kws_pcm_stream_tb"], extra=["MODE=3"])
    if args.negative:
        rtl("P2", "negative_network_checker", "tb/v1/stream/full_files.f", ["kws_npu_stream_tb"],
            negative="COLUMN mismatch", extra=["MODE=1", "BAD_EXPECT=1"])
        rtl("P4", "negative_frontend_checker", "rtl/v1/frontend/kws_fe_continuous_files.f", ["kws_fe_continuous_tb"],
            fixture=str(fe_fixture), negative="CONTINUOUS_FE_CHECKER_FAIL", extra=["MODE=1", "BAD_EXPECT=1"])
    return steps, fe_fixture


def run(args):
    work = args.run_dir or ROOT / "build" / ("kws-stream-validation-" + time.strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:8])
    if not work.is_absolute():
        work = ROOT / work
    work = work.resolve()
    work.relative_to(ROOT.resolve())
    if work.exists() and any(work.iterdir()):
        raise ValueError("campaign directory must be new or empty")
    work.mkdir(parents=True, exist_ok=True)
    steps, fe_fixture = plan(args, work)
    summary = dict(format="kws_stream_validation_campaign", version=1, started_utc=now(),
                   source_root=str(ROOT), run_dir=str(work), stages=args.stage or list(STAGES),
                   smoke=args.smoke, negative_requested=args.negative, skip_fixtures=args.skip_fixtures,
                   dry_run=args.dry_run, seed=args.seed, continuous_fe_fixture=str(fe_fixture),
                   excluded_stages=[stage for stage in STAGES if stage not in (args.stage or STAGES)],
                   runner=record_file(ROOT / RTL_RUNNER), campaign=record_file(Path(__file__)),
                   status="running", scope="ordered P0-P4 numerical/protocol verification; excludes legacy regressions and P5 timing",
                   acceptance="not_claimed", steps=[])
    path = work / "campaign.json"
    save(path, summary)
    print("CAMPAIGN=" + str(path), flush=True)
    failed = False
    for number, planned in enumerate(steps, 1):
        item = dict(planned, status="planned", started_utc=now())
        log_path = work / f"{number:02d}-{item['stage']}-{item['name']}.log"
        item["log"] = str(log_path)
        summary["steps"].append(item)
        save(path, summary)
        if args.dry_run:
            item["status"] = "dry_run"
            continue
        missing = [p for p in item["prerequisites"] if not Path(p).exists()]
        if missing:
            item.update(status="failed", error="required assets absent", missing=missing)
            failed = True
            break
        print(f"[{item['stage']}] {item['name']}", flush=True)
        began = time.monotonic()
        flags = (getattr(subprocess, "CREATE_NO_WINDOW", 0) | getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0)) if os.name == "nt" else 0
        try:
            with log_path.open("w", encoding="utf-8") as log:
                child = subprocess.Popen(item["command"], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, creationflags=flags)
                item["pid"] = child.pid
                save(path, summary)
                try:
                    item["returncode"] = child.wait(timeout=args.step_timeout)
                except subprocess.TimeoutExpired:
                    item["timeout"] = True
                    if os.name == "nt":
                        subprocess.run(["taskkill", "/PID", str(child.pid), "/T", "/F"], stdout=log,
                                       stderr=subprocess.STDOUT, creationflags=flags, check=False)
                    else:
                        child.kill()
                    item["returncode"] = child.wait()
            output = log_path.read_text(encoding="utf-8", errors="replace")
            report_names = re.findall(r"(?m)^REPORT (.+?)\s*$", output)
            item["reports"] = [record_file(Path(n)) for n in report_names]
            reports = [json.loads(Path(n).read_text(encoding="utf-8")) for n in report_names]
            item["artifacts"] = [record_file(Path(n)) for n in planned["artifacts"]]
            expected = item["expected_failure"]
            if expected:
                # A compiler error, missing fixture, watchdog or unrelated fatal
                # cannot satisfy the negative test, even with nonzero exit.
                simulator_logs = []
                for name in report_names:
                    simulator_logs += sorted(Path(name).parent.glob("*-xsim.log"))
                simtext = "\n".join(p.read_text(encoding="utf-8", errors="replace") for p in simulator_logs)
                fatal_messages = re.findall(r"(?m)^\s*Fatal:\s*(.*)$", simtext)
                item["observed_fatal_messages"] = fatal_messages
                item["negative_checker_confirmed"] = bool(item["returncode"] == 1 and len(reports) == 1
                    and reports[0].get("passed") is False and fatal_messages
                    and all(expected in message for message in fatal_messages)
                    and not re.search(r"(?im)^\s*ERROR:", simtext))
                item["status"] = "passed_expected_checker_failure" if item["negative_checker_confirmed"] else "failed"
            else:
                good = item["returncode"] == 0 and all(r.get("passed") is True for r in reports)
                if RTL_RUNNER in item["command"] and not reports:
                    good = False
                if good and RTL_RUNNER in item["command"]:
                    item["verification_evidence"] = [entry for name, report in zip(report_names, reports)
                                                    for entry in audit_rtl_report(Path(name), report)]
                if planned["artifacts"] and not all(f["exists"] for f in item["artifacts"]):
                    good = False
                if item["unittest"]:
                    item["tests_run"] = [int(n) for n in re.findall(r"Ran (\d+) tests?", output)]
                    item["skipped_tests"] = [line for line in output.splitlines() if " ... skipped " in line]
                    # Skips are incomplete evidence, not a silently green suite.
                    good &= bool(item["tests_run"]) and not item["skipped_tests"] and "\nOK" in output
                item["status"] = "passed" if good and not item.get("timeout") else "failed"
        except (OSError, ValueError) as error:
            item.update(status="failed", error=str(error))
        item["elapsed_seconds"] = round(time.monotonic() - began, 3)
        item["finished_utc"] = now()
        save(path, summary)
        print(item["name"] + ": " + item["status"], flush=True)
        if item["status"] not in {"passed", "passed_expected_checker_failure"}:
            failed = True
            break
    summary["status"] = "failed" if failed else "dry_run" if args.dry_run else "passed"
    summary["finished_utc"] = now()
    summary["executed_steps"] = sum(s["status"] not in {"planned", "dry_run"} for s in summary["steps"])
    summary["planned_steps"] = len(steps)
    summary["not_run"] = [dict(stage=s["stage"],name=s["name"],reason="earlier_step_failed")
                          for s in steps[len(summary["steps"]):]]
    if not failed and not args.dry_run:
        summary["acceptance"] = "smoke_only" if args.smoke else "selected_P0_P4_checks_passed; legacy and P5 remain separate"
    save(path, summary)
    print("CAMPAIGN=" + str(path), flush=True)
    return int(failed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stage", nargs="+", choices=STAGES)
    parser.add_argument("--skip-fixtures", action="store_true")
    parser.add_argument("--smoke", action="store_true")
    parser.add_argument("--negative", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--rtl-timeout", type=int, default=3600)
    parser.add_argument("--step-timeout", type=int, default=10800)
    parser.add_argument("--xsim-bin", default="E:/vivado2021.1/Vivado/2021.1/bin")
    parser.add_argument("--fe-tables", default=FE_TABLES)
    parser.add_argument("--fe-fixture", type=Path)
    parser.add_argument("--run-dir", type=Path)
    try:
        args = parser.parse_args()
        if args.rtl_timeout <= 0 or args.step_timeout <= 0:
            parser.error("timeouts must be positive")
        return run(args)
    except (OSError, ValueError) as error:
        print("stream validation error: " + str(error), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
