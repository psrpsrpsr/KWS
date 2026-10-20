#!/usr/bin/env python3
"""Audit authenticated causal fixtures and execute short software lifecycle cases.

This is numerical/atomic-frame software evidence, not RTL or protocol timing
evidence. Existing long-stream columns are audited without reexecuting them.
"""
from __future__ import annotations

import argparse
import copy
from datetime import datetime, timezone
import json
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.kws_causal_graph_reference import CausalGraphReference, rne, sat8
from tools.kws_stream_common import (
    CAUSAL_PROFILE, StreamError, read_json, require, sha256, write_json)
from tools.kws_stream_fixture import compare_continuous
from tools.kws_stream_reference import PackedStream
from tools.lower_kws_w8a8 import canonical_json_bytes
from tools.w8a8_bundle_reader import load_bundle


def equal(actual, expected, label):
    require(np.array_equal(actual, expected), label + ": numerical difference")


def rows(path):
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


def columns(directory, prefix, suffix):
    data = (directory / f"{prefix}_{suffix}.bin").read_bytes()
    result, cursor = {}, 0
    for item in rows(directory / f"{prefix}_{suffix}.jsonl"):
        key = item["input_frame"], item["descriptor_id"]
        c, f = item["shape_cf"]
        require(key not in result and item["offset"] == cursor and item["bytes"] == c*f,
                "duplicate/noncontiguous column index")
        result[key] = np.frombuffer(data[cursor:cursor+c*f], np.int8).reshape(f, c).T
        cursor += c*f
    require(cursor == len(data), "unindexed column bytes")
    return result


def support_audit(schedule):
    """Set expansion from actual descriptors, independent of compiler helpers."""
    require(schedule["profile"] == CAUSAL_PROFILE, "selected profile is not causal")
    dependencies = [{0}]
    for step in schedule["steps"]:
        desc = step["descriptor"]
        if step["opcode"] in ("CONV2D", "PWCONV", "DWCONV", "FC"):
            kernel = (1, 3, 5)[desc["kernel_w_code"]]
            require(bool(desc["causal_w"]) == (kernel > 1), "noncausal time convolution")
            taps = [(i-kernel+1)*(1 << desc["dilation_log2"]) for i in range(kernel)]
        elif step["opcode"] == "GAP_W":
            taps = [0, -101]  # running sum add/subtract read contract
        else:
            taps = [0]
        require(step["lag"] == 0, "future lag in actual schedule")
        for read in step["reads"]:
            require(read["tap_offsets"] == taps and read["ages"] == [-t for t in taps],
                    "descriptor tap/age mismatch")
            tensor = schedule["tensors"][read["tensor_id"]]
            require(max(read["ages"]) < tensor["depth"], "insufficient ring depth")
        # Full classifier support includes every projection in the 101-frame window.
        dependency_taps = range(-100, 1) if step["opcode"] == "GAP_W" else taps
        dependencies.append({old+tap for read in step["reads"]
                             for old in dependencies[read["tensor_id"]]
                             for tap in dependency_taps})
    require(all(max(dep) == 0 for dep in dependencies), "future input dependency")
    require(dependencies[67] == set(range(-116, 1)), "projection receptive support differs")
    require(dependencies[69] == set(range(-216, 1)), "classifier window support differs")
    require(all(t["lag"] == 0 for t in schedule["tensors"]), "tensor future lag")
    for key, expected in dict(decision_lag=0, first_decision_input_frame=100,
                              first_full_context_input_frame=216,
                              past_context_frames=116, future_context_frames=0).items():
        require(schedule["model"][key] == expected, "context metadata differs: "+key)
    require(schedule["tensors"][67]["depth"] == 102, "GAP ring depth differs")
    return dict(projection_support=[-116, 0], classifier_window_support=[-216, 0],
                future_frames=0, gap_ring_depth=102)


def fixture_audit(args, schedule, bundle):
    directory = args.stream_dir / "fixture"
    fixture = read_json(directory / "fixture_manifest.json")
    require(fixture["status"] == "PASS" and fixture["source"] == schedule["source"] and
            fixture["schedule_sha256"] == schedule["schedule_sha256"],
            "fixture source identity mismatch")
    require(len(fixture["sessions"]) == 2, "expected two actual sessions")
    golden = load_bundle(args.bundle / "golden")
    record = golden.record("input")
    clips = np.frombuffer(golden.read_bytes("input"), record.dtype).reshape(record.shape)
    joined = np.concatenate([clip[0] for clip in clips], axis=1)
    graph = CausalGraphReference(bundle)
    pool = next(node for node in graph.nodes if node["name"] == "classifier_pool")["spec"]
    multiplier = graph.ref(pool["requant"]["multiplier"])
    shift = graph.ref(pool["requant"]["shift"])
    require(pool["divisor_override"] == 101, "pool is not a fixed 101-frame scale")
    session_reports, loaded = [], []
    for index, session in enumerate(fixture["sessions"]):
        frames, offset = ((360, 0), (173, 197))[index]
        prefix = f"session{index}"
        for name, expected in session["files"].items():
            data = (directory / name).read_bytes()
            require(len(data) == expected["bytes"] and sha256(data) == expected["sha256"],
                    "fixture file hash mismatch: "+name)
        provenance = session["provenance"]
        require(session["session_id"] == index and provenance["frame_offset"] == offset and
                provenance["frames"] == frames and provenance["available_frames"] == joined.shape[1]
                and provenance["golden_bundle_sha256"] == golden.manifest["bundle_sha256"]
                and provenance["input_tensor_sha256"] == record.sha256,
                "input provenance mismatch")
        inputs = np.frombuffer((directory / f"{prefix}_input.bin").read_bytes(),
                               np.int8).reshape(frames, 40).T
        equal(inputs, joined[:, (np.arange(frames)+offset) % joined.shape[1]],
              prefix+" golden frame offset")
        commits = rows(directory / f"{prefix}_commits.jsonl")
        require(len(commits) == frames, "missing commit")
        for n, commit in enumerate(commits):
            expected = dict(epoch=index, input_frame=n, projection_frame=n,
                            committed=True, decision_valid=n >= 100,
                            window_start=n-100 if n >= 100 else None,
                            window_end=n if n >= 100 else None, startup_context=n < 216)
            require(commit == expected, f"{prefix} commit differs at n={n}")
        require(session["terminal"] == dict(status="STOPPED", epoch=index,
                committed_frames=frames, decisions=frames-100, eos_policy="DROP_TAIL"),
                "terminal counts/status differ")
        captured = columns(directory, prefix, "columns")
        pre_lut = columns(directory, prefix, "pre_lut")
        expected_columns = {(n, d) for n in range(frames) for d in range(68)}
        expected_columns.update((n, 68) for n in range(100, frames))
        require(set(captured) == expected_columns, "descriptor capture coverage differs")
        pre_ids = [s["descriptor_id"] for s in schedule["steps"] if s["pre_lut_node"]]
        require(set(pre_lut) == {(n, d) for n in range(frames) for d in pre_ids},
                "PRE_LUT capture coverage differs")
        projection = np.stack([captured[n, 66].reshape(-1) for n in range(frames)])
        sums = np.frombuffer((directory / f"{prefix}_gap_sums.bin").read_bytes(),
                             "<i4").reshape(frames, 32)
        gap_index = rows(directory / f"{prefix}_gap_sums.jsonl")
        require(len(gap_index) == frames, "missing GAP index")
        for n in range(frames):
            require(gap_index[n] == dict(bytes=128, input_frame=n, offset=n*128,
                                        projection_frame=n), "GAP frame offset differs")
            fresh_sum = projection[max(0, n-100):n+1].astype(np.int64).sum(axis=0)
            equal(sums[n], fresh_sum, f"{prefix} GAP sum n={n}")
            expected_pool = sat8(rne(fresh_sum * multiplier, shift))
            equal(captured[n, 67].reshape(-1), expected_pool, f"{prefix} GAP column n={n}")
        logits = np.frombuffer((directory / f"{prefix}_logits.bin").read_bytes(),
                               np.int8).reshape(frames-100, 12)
        equal(logits, np.stack([captured[n, 68].reshape(-1) for n in range(100, frames)]),
              prefix+" classifier capture")
        # Replay physical-slot tags with values from the authenticated captures:
        # the new write must not overwrite the q-101 value needed for subtraction.
        slots = [None] * 102
        wrap_frames = []
        for n in range(frames):
            if n and n % 102 == 0:
                wrap_frames.append(n)
            slots[n % 102] = (n, projection[n])
            if n >= 101:
                old = slots[(n-101) % 102]
                require(old is not None and old[0] == n-101, "GAP eviction alias")
                equal(old[1], projection[n-101], "GAP evicted value")
        report = dict(session=index, frames=frames, frame_offset=offset,
                      decisions=frames-100, first_decision=commits[100],
                      startup_215=commits[215] if frames > 215 else None,
                      startup_216=commits[216] if frames > 216 else None,
                      gap_sums_checked=frames, gap_columns_checked=frames,
                      gap_ring_wrap_frames=wrap_frames, metadata_differences=0,
                      numerical_differences=0)
        session_reports.append(report)
        loaded.append(dict(inputs=inputs, columns=captured, pre_lut=pre_lut))
    return session_reports, loaded


def frame_equal(result, expected, n):
    require(result.input_frame == result.projection_frame == n and
            result.decision_valid == (n >= 100), "executed frame identity differs")
    expected_columns = {d: column for (frame, d), column in expected["columns"].items()
                        if frame == n}
    expected_pre = {d: column for (frame, d), column in expected["pre_lut"].items()
                    if frame == n}
    require(set(result.columns) == set(expected_columns) and
            set(result.pre_lut) == set(expected_pre), "executed capture coverage differs")
    for desc, value in result.columns.items():
        equal(value, expected_columns[desc], f"executed n={n} descriptor={desc}")
    for desc, value in result.pre_lut.items():
        equal(value, expected_pre[desc], f"executed n={n} PRE_LUT={desc}")
    if n >= 100:
        equal(result.logits, expected_columns[68].reshape(-1), "executed logits")


def rejects(operation, message):
    try:
        operation()
    except StreamError as error:
        require(message in str(error), "unexpected rejection: "+str(error))
    else:
        raise StreamError("operation unexpectedly accepted: "+message)


def same_state(a, b):
    require((a.active, a.epoch, a.n, a.decisions, a.latest) ==
            (b.active, b.epoch, b.n, b.decisions, b.latest), "lifecycle control state differs")
    equal(a.storage, b.storage, "lifecycle SRAM")
    equal(a.sum, b.sum, "lifecycle GAP")
    for x, y in zip(a.tags, b.tags):
        equal(x, y, "lifecycle ownership tags")


def lifecycle_audit(machine, fixture, bundle_path):
    features = fixture["inputs"][:, :102]
    machine.start(20)
    boundaries = (0, 1, 99, 100, 101, 102)
    snapshots = {0: copy.deepcopy(machine)}
    results = []
    for n in range(102):
        result = machine.push(features[:, n], capture=True, frame_id=n)
        frame_equal(result, fixture, n)
        results.append(result)
        if machine.n in boundaries:
            snapshots[machine.n] = copy.deepcopy(machine)
    print("PASS numerical prefix F=102; checking independent graph", flush=True)
    comparison = compare_continuous(machine.schedule, features, results, bundle_path)
    stopped = []
    for count in boundaries:
        branch = copy.deepcopy(snapshots[count])
        before = copy.deepcopy(branch)
        terminal = branch.stop()
        require(terminal["committed_frames"] == count and
                terminal["decisions"] == max(0, count-100), "short STOP count differs")
        before.active = False
        same_state(branch, before)
        rejects(lambda: branch.push(features[:, 0]), "active session")
        rejects(branch.stop, "active session")
        stopped.append(terminal)
    # Restart STOP and ABORT branches with identical deliberately stale SRAM.
    # Both execute their first new frame; after all runtime state is equal,
    # continue one common state through the first two decisions.
    branches, terminals = [], []
    for operation in ("stop", "abort"):
        branch = copy.deepcopy(snapshots[102])
        terminal = getattr(branch, operation)()
        terminals.append(terminal)
        rejects(lambda: branch.push(features[:, 0]), "active session")
        rejects(lambda: branch.start(20), "new epoch")
        branch.storage.fill(93)
        stale = branch.storage.copy()
        branch.start(21)
        equal(branch.storage, stale, "START must preserve SRAM bytes")
        require(branch.n == branch.decisions == 0 and not branch.sum.any() and
                all(np.all(tags == -1) for tags in branch.tags), "START validity reset")
        equal(branch.read_age(0, 1), np.zeros((1, 40), np.int8), "negative history zero")
        first = branch.push(features[:, 0], frame_id=0, capture=True)
        frame_equal(first, fixture, 0)
        branches.append(branch)
    same_state(*branches)
    for n in range(1, 102):
        result = branches[0].push(features[:, n], capture=True, frame_id=n)
        frame_equal(result, fixture, n)
        equal(result.gap_sum, results[n].gap_sum, "restart GAP sum")
    restart_terminal = branches[0].stop()
    require(restart_terminal["decisions"] == 2, "restart did not reach first two logits")
    # Positive missing history must fail, unlike pre-session negative history.
    broken = copy.deepcopy(snapshots[1])
    broken.tags[0][0] = -1
    rejects(lambda: broken.read_age(0, 1), "stale/unwritten")
    rejects(lambda: broken.push(features[:, 1], frame_id=1), "stale/unwritten")
    require(not broken.active and broken.n == 1, "internal fault did not invalidate session")
    broken.start(21)
    frame_equal(broken.push(features[:, 0], frame_id=0, capture=True), fixture, 0)
    return dict(prefix_frames=102, independent_graph=comparison,
                stop_boundaries=stopped, restart_terminals=terminals,
                restart_first_frame_both_branches_equal=True,
                restart_common_suffix_frames=101, restart_result=restart_terminal,
                missing_positive_history_rejected=True, negative_history_zero=True,
                internal_fault_invalidates_session=True, fault_restart_first_frame_equal=True,
                complete_software_pushes=206, numerical_differences=0)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("bundle", "image", "manifest", "lowering", "stream-dir", "out-dir"):
        parser.add_argument("--"+name, type=Path, required=True)
    args = parser.parse_args(argv)
    require(not args.out_dir.exists(), "audit output must be a new directory")
    args.out_dir.mkdir(parents=True)
    report = dict(format="kws_causal_stream_boundary_audit", version=1, status="running",
                  created_utc=datetime.now(timezone.utc).isoformat(),
                  scope="software numerical and atomic-frame lifecycle only; no RTL/PCM/accuracy claim")
    try:
        machine = PackedStream.from_files(args.image, args.manifest,
                                          args.stream_dir/"stream_schedule.json")
        schedule = machine.schedule
        bundle = load_bundle(args.bundle)
        source = schedule["source"]
        require(bundle.manifest["bundle_sha256"] == source["canonical_bundle_sha256"] and
                sha256((args.bundle/"manifest.json").read_bytes()) == source["canonical_manifest_sha256"],
                "explicit bundle does not match selected image")
        require(sha256(canonical_json_bytes(read_json(args.lowering), pretty=False)) ==
                source["lowering_ir_sha256"], "explicit lowering does not match image")
        report["source"] = source
        report["schedule_sha256"] = schedule["schedule_sha256"]
        report["fixture_manifest_sha256"] = sha256(
            (args.stream_dir/"fixture/fixture_manifest.json").read_bytes())
        files = ("tools/validate_kws_causal_stream_boundaries.py", "tools/kws_stream_reference.py",
                 "tools/kws_stream_fixture.py", "tools/kws_causal_graph_reference.py",
                 "tools/kws_stream_common.py", "tools/kws_abi2_reference.py",
                 "tools/w8a8_bundle_reader.py", "tools/compile_kws_stream_schedule.py",
                 "generated/abi2/kws_npu_abi2.py")
        report["source_hashes"] = {p: sha256((ROOT/p).read_bytes()) for p in files}
        report["support"] = support_audit(schedule)
        report["sessions"], fixtures = fixture_audit(args, schedule, bundle)
        print("PASS actual 360/173 fixture metadata, offsets, GAP and multi-wrap audit", flush=True)
        report["lifecycle"] = lifecycle_audit(machine, fixtures[0], args.bundle)
        report["status"] = "PASS"
    except (OSError, ValueError, KeyError, IndexError) as error:
        report.update(status="FAIL", error=str(error))
    write_json(args.out_dir/"report.json", report)
    print(report["status"]+" "+str(args.out_dir/"report.json"), flush=True)
    return int(report["status"] != "PASS")


if __name__ == "__main__":
    raise SystemExit(main())
