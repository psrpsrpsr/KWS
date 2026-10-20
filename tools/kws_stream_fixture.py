#!/usr/bin/env python3
"""Validate the packed-image stream against the independent full-graph path.

Exports numerical fixtures and per-frame commit metadata after all comparisons
pass. The canonical graph is used here only as the independent checker; the
PackedStream execution path never opens it. No recognition-accuracy claim is
made from concatenating isolated golden clips.
"""
from __future__ import annotations

import argparse
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools import w8a8_bundle_reader as reader
from tools.kws_stream_common import (DEFAULT_BUNDLE, DEFAULT_IMAGE, DEFAULT_MANIFEST,
    DEFAULT_OUT, canonical_bytes, read_json, require, sha256, write_json)
from tools.kws_stream_reference import PackedStream, execute_stream


def golden_features(bundle_dir=DEFAULT_BUNDLE, frames=360, offset=0):
    golden = reader.load_bundle(Path(bundle_dir)/"golden")
    record = golden.record("input")
    x = np.frombuffer(golden.read_bytes("input"), dtype=record.dtype).reshape(record.shape)
    feature = np.concatenate([item[0] for item in x], axis=1)
    require(frames > 0 and offset >= 0, "invalid feature range")
    indices = (np.arange(frames)+offset) % feature.shape[1]
    return feature[:, indices].copy(), dict(kind="authenticated_canonical_golden_clips_joined",
        golden_bundle_sha256=golden.manifest["bundle_sha256"], input_tensor_sha256=record.sha256,
        frames=frames, frame_offset=offset, available_frames=feature.shape[1])


def _reference_modules():
    src = ROOT/"kws-stream-eval-20261013/src"
    if str(src) not in sys.path:
        sys.path.insert(0, str(src))
    from kwsnpu import bcresnet, streamexec, framemachine
    return bcresnet, streamexec, framemachine


def compare_continuous(schedule, features, results, bundle_dir=DEFAULT_BUNDLE):
    """Compare every executed descriptor and PRE_LUT column, GAP sum and logit."""
    require(len(results) == features.shape[1], "one result per accepted frame required")
    bc, se, fm = _reference_modules()
    authenticated = reader.load_bundle(bundle_dir)
    require(authenticated.manifest["bundle_sha256"] == schedule["source"]["canonical_bundle_sha256"],
            "checker bundle differs from stream companion")
    bundle = bc.load_bundle(bundle_dir)
    causal = authenticated.manifest.get("metadata", {}).get("temporal_profile") == "full_causal_v1"
    if not causal:
        reference_schedule = fm.schedule(bundle, "hold")
        for tensor in schedule["tensors"]:
            if not tensor["decision_level"]:
                require(tensor["lag"] == reference_schedule["lag"][tensor["name"]], "independent lag differs")
                require(tensor["depth"] == reference_schedule["depth"][tensor["name"]], "independent ring depth differs")
    # The existing graph also executes its ordinary classifier pool, so pad a
    # short feature array to its nominal width for shape validity. Those added
    # future values are never reached by any compared real-future output.
    work = features
    width = schedule["model"]["window_frames"]
    if work.shape[1] < width:
        work = np.pad(work, ((0, 0), (0, width-work.shape[1])))
    if causal:
        from tools.kws_causal_graph_reference import CausalGraphReference
        _, values = CausalGraphReference(authenticated).run(
            work[None, None], stop_after="classifier_project")
        require(all(t["lag"] == 0 for t in schedule["tensors"]),
                "causal graph must have no future-frame lag")
    else:
        values, _ = bc.run_integer(bundle, work[None, None])
    src_name = schedule["tensors"][schedule["model"]["pool_src_tensor_id"]]["name"]
    projection = np.asarray(values[src_name][0, :, 0, :], np.int8)
    all_logits = se.logits_from_projection(bundle, projection)
    counters = dict(descriptor_columns=0, descriptor_values=0, pre_lut_columns=0,
        pre_lut_values=0, gap_sums=0, gap_values=0, gap_quant_columns=0,
        gap_quant_values=0, decisions=0, logits_values=0)
    observed_classes = set()
    def equal(actual, expected, label):
        require(actual.shape == expected.shape, f"{label}: shape {actual.shape} != {expected.shape}")
        bad = np.argwhere(actual != expected)
        if len(bad):
            coordinate = tuple(int(x) for x in bad[0])
            require(False, f"{label}: first difference {coordinate}: {actual[coordinate]} != {expected[coordinate]}")
    for result in results:
        n, q = result.input_frame, result.projection_frame
        require(result.epoch == results[0].epoch, "mixed session results")
        for desc_id, column in result.columns.items():
            step = schedule["steps"][desc_id]
            if step["decision_level"]:
                continue
            name = schedule["tensors"][step["output_tensor_id"]]["name"]
            logical_q = n-step["lag"]
            expected = np.asarray(values[name][0, :, :, logical_q], np.int8)
            equal(column, expected, f"input={n} descriptor={desc_id} tensor={name} q={logical_q}")
            counters["descriptor_columns"] += 1
            counters["descriptor_values"] += column.size
        for desc_id, column in result.pre_lut.items():
            step = schedule["steps"][desc_id]
            name = step["pre_lut_node"]
            expected = np.asarray(values[name][0, :, :, n-step["lag"]], np.int8)
            equal(column, expected, f"input={n} pre_lut={name}")
            counters["pre_lut_columns"] += 1
            counters["pre_lut_values"] += column.size
        if result.gap_sum is not None:
            expected_sum = projection[:, max(0, q-width+1):q+1].astype(np.int64).sum(axis=1)
            equal(result.gap_sum, expected_sum, f"input={n} GAP sum q={q}")
            counters["gap_sums"] += 1
            counters["gap_values"] += result.gap_sum.size
            # Startup pool columns use the fixed 101-frame SCALE as hardware
            # does; absent pre-session projections contribute zero. Compute
            # from a fresh slice sum, independently of the running accumulator.
            _, _, _, mult, shift = se.pool_node(bundle)
            expected_pool = se.pool_requant(expected_sum, mult, shift)[:, None]
            equal(result.columns[schedule["model"]["pool_descriptor_id"]], expected_pool,
                  f"input={n} GAP requant (including partial window)")
            counters["gap_quant_columns"] += 1
            counters["gap_quant_values"] += expected_pool.size
        if result.decision_valid:
            equal(result.logits, all_logits[result.window_start], f"input={n} logits")
            counters["decisions"] += 1
            counters["logits_values"] += result.logits.size
            observed_classes.add(int(np.argmax(result.logits)))
    expected_columns = sum(max(0, len(results)-s["lag"]) for s in schedule["steps"] if not s["decision_level"])
    expected_pre_lut = sum(max(0, len(results)-s["lag"]) for s in schedule["steps"] if s["pre_lut_node"])
    require(counters["descriptor_columns"] == expected_columns, "missing descriptor captures")
    require(counters["pre_lut_columns"] == expected_pre_lut, "missing pre-LUT captures")
    return dict(status="PASS", independent_path=(
        "independent causal ABI graph plus prefix-sum pool" if causal else
        "canonical continuous integer graph plus prefix-sum pool"),
        implementation_path="packed image, physical C4 rings, single-column gather and running pool",
        **counters, differences=0, distinct_top_classes=sorted(observed_classes))


def _mem_bytes(raw):
    return "".join(f"{b:02x}\n" for b in raw).encode("ascii")


def export_session(out: Path, session_id, features, results, terminal, provenance, comparison):
    prefix = f"session{session_id}"
    files = {}
    def add(name, raw):
        (out/name).write_bytes(raw)
        files[name] = dict(bytes=len(raw), sha256=sha256(raw))
    inputs = features.T.tobytes()
    logits = b"".join(r.logits.tobytes() for r in results if r.logits is not None)
    add(prefix+"_input.bin", inputs)
    add(prefix+"_input.mem", _mem_bytes(inputs))
    add(prefix+"_logits.bin", logits)
    add(prefix+"_logits.mem", _mem_bytes(logits))
    add(prefix+"_commits.jsonl", b"".join(canonical_bytes(r.metadata()) for r in results))
    data, index = bytearray(), []
    pre_data, pre_index = bytearray(), []
    gap_data, gap_index = bytearray(), []
    for r in results:
        for desc_id, column in r.columns.items():
            raw = column.T.tobytes()  # one column, frequency then channel
            index.append(dict(input_frame=r.input_frame, descriptor_id=desc_id,
                              offset=len(data), bytes=len(raw), shape_cf=list(column.shape)))
            data.extend(raw)
        for desc_id, column in r.pre_lut.items():
            raw = column.T.tobytes()
            pre_index.append(dict(input_frame=r.input_frame, descriptor_id=desc_id,
                                  offset=len(pre_data), bytes=len(raw), shape_cf=list(column.shape)))
            pre_data.extend(raw)
        if r.gap_sum is not None:
            raw = r.gap_sum.astype("<i4").tobytes()
            gap_index.append(dict(input_frame=r.input_frame, projection_frame=r.projection_frame,
                                  offset=len(gap_data), bytes=len(raw)))
            gap_data.extend(raw)
    add(prefix+"_columns.bin", bytes(data))
    add(prefix+"_columns.jsonl", b"".join(canonical_bytes(v) for v in index))
    add(prefix+"_pre_lut.bin", bytes(pre_data))
    add(prefix+"_pre_lut.jsonl", b"".join(canonical_bytes(v) for v in pre_index))
    add(prefix+"_gap_sums.bin", bytes(gap_data))
    add(prefix+"_gap_sums.jsonl", b"".join(canonical_bytes(v) for v in gap_index))
    return dict(session_id=session_id, provenance=provenance, comparison=comparison,
        terminal=terminal, files=files, input_order="frame,frequency; signed A8",
        column_order="frequency,channel; signed A8", gap_order="frame,channel; little-endian INT32")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path, default=DEFAULT_BUNDLE)
    parser.add_argument("--image", type=Path, default=DEFAULT_IMAGE)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--schedule", type=Path, default=DEFAULT_OUT/"stream_schedule.json")
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT/"fixture")
    parser.add_argument("--session-frames", default="360,173")
    args = parser.parse_args(argv)
    counts = [int(n) for n in args.session_frames.split(",")]
    require(counts and all(n > 0 for n in counts), "positive session lengths required")
    schedule = read_json(args.schedule)
    machine = PackedStream.from_files(args.image, args.manifest, args.schedule)
    checked = []
    for index, count in enumerate(counts):
        features, provenance = golden_features(args.bundle, count, offset=index*197)
        results, terminal = execute_stream(machine, features, epoch=index, capture=True)
        comparison = compare_continuous(schedule, features, results, args.bundle)
        checked.append((features, results, terminal, provenance, comparison))
        print(f"PASS session={index} frames={count} decisions={comparison['decisions']} "
              f"columns={comparison['descriptor_columns']} pre_lut={comparison['pre_lut_columns']}", flush=True)
    args.out_dir.mkdir(parents=True, exist_ok=True)
    sessions = [export_session(args.out_dir, i, *values) for i, values in enumerate(checked)]
    fixture = dict(format="kws_npu_stream_fixture", version=1, status="PASS",
        schedule_sha256=schedule["schedule_sha256"], source=schedule["source"],
        sessions=sessions, limitations=["Numerical and atomic-frame oracle; not a cycle/RTL proof.",
            "DROP_TAIL only; no end-of-stream zero-padding flush.",
            "Golden clips joined in time; not a continuous-speech accuracy evaluation."])
    write_json(args.out_dir/"fixture_manifest.json", fixture)
    print(f"PASS fixture={args.out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
