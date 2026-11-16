"""Symbolic VB31 silence-gating cost ledger; logical traffic is not SRAM power.

Counts here describe full-column tensor data demand, without multiplying common
inputs by output-channel reuse. Hardware engines may fetch a column in smaller
requests or reread it; compiler SRAM words, parameter/preflight access, caches,
FE, DMA/L2 and control switching require separate RTL/physical measurement.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_SCHEDULE = ROOT / "build/kws_v3/stream_r1/stream_schedule.json"


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def frame_ledger(schedule: dict, *, n: int | None = None) -> dict:
    """Count semantic A8 tensor-column data dependencies and result writes.

    n=None means a steady decision-producing frame. n>=0 accounts for missing
    pre-session taps and classifier startup. Each tensor element is one logical
    8-bit word. FC's 32-byte pooled dependency is included even though PackedStream
    forwards that array directly. GAP ACC32 state is listed separately as registers.
    """
    ts, model = schedule["tensors"], schedule["model"]
    rows = []
    input_bytes = ts[model["input_tensor_id"]]["frame_bytes"]
    for step in schedule["steps"]:
        index, op = step["descriptor_id"], step["opcode"]
        q = None if n is None else n - step["lag"]
        decision = n is None or (q is not None and q >= model["window_frames"] - 1
            and (q - model["window_frames"] + 1) % model["decision_period"] == model["decision_phase"])
        if q is not None and (q < 0 or (index == model["fc_descriptor_id"] and not decision)):
            continue
        reads = 0
        if index == model["pool_descriptor_id"]:
            src = ts[model["pool_src_tensor_id"]]
            reads = src["frame_bytes"]
            if n is None or q >= model["window_frames"]:
                reads += src["frame_bytes"]
        else:
            for read in step["reads"]:
                src = ts[read["tensor_id"]]
                for age in read["ages"]:
                    if n is None or n - src["lag"] - age >= 0:
                        reads += src["frame_bytes"]
        rows.append({"descriptor_id": index, "opcode": op, "engine": step["engine"],
                     "column_demand_read_bytes": reads,
                     "tensor_write_bytes": ts[step["output_tensor_id"]]["frame_bytes"]})
    read_bytes = sum(r["column_demand_read_bytes"] for r in rows)
    write_bytes = input_bytes + sum(r["tensor_write_bytes"] for r in rows)
    gap_bytes = model["pool_channels"] * model["gap_sum_bits"] // 8
    return {"input_frame": n, "a8_column_demand_read_bytes": read_bytes,
            "a8_column_demand_read_words8": read_bytes,
            "a8_tensor_write_bytes": write_bytes, "a8_tensor_write_words8": write_bytes,
            "input_write_bytes": input_bytes, "gap_acc32_register_read_bytes": gap_bytes,
            "gap_acc32_register_write_bytes": gap_bytes, "operators": rows,
            "scope": "semantic full-column demand, not physical port transactions; FC forwarding included"}


def macro_ledger(schedule: dict, profile: dict) -> dict:
    """Derive fixed engine programming, no inter-operator weight retention."""
    from tools.kws_abi2_reference import abi
    rows = []
    m, icp = profile["m"], profile["n"] // 2
    for step in schedule["steps"]:
        if step["engine"] != "CIM":
            continue
        d = step["descriptor"]
        k = d["cin"] * abi.KERNEL_SIZE_BY_CODE[d["kernel_h_code"]] * abi.KERNEL_SIZE_BY_CODE[d["kernel_w_code"]]
        if k > profile["n"]:
            raise ValueError("K exceeds profile; this ledger does not model K tiling")
        groups = (d["cout"] + m - 1) // m
        program = groups * icp
        # FRAME mode programs once per OC group then computes each frequency position.
        compute = groups * d["hout"]
        rows.append({"descriptor_id": step["descriptor_id"], "k": k,
                     "oc_groups": groups, "program_count": program, "compute_count": compute,
                     "macro_program_payload_bytes": program * (2 * m),
                     "unique_dense_weight_bytes": k * d["cout"]})
    return {"profile": profile, "cim_operators": len(rows), "operators": rows,
            **{key: sum(row[key] for row in rows) for key in
               ("program_count", "compute_count", "macro_program_payload_bytes", "unique_dense_weight_bytes")},
            "scope": "Macro input programming payload; not source weight SRAM read bytes; no stalls/retries"}


def startup_curve(schedule: dict, macro: dict) -> dict:
    """Cumulative logical demand for n=0..216; no NN execution required."""
    keys = ("activation_column_demand_read_bytes", "activation_tensor_write_bytes",
            "gap_acc32_register_read_bytes", "gap_acc32_register_write_bytes",
            "macro_program_count", "macro_compute_count", "macro_program_payload_bytes")
    by_id = {r["descriptor_id"]: r for r in macro["operators"]}

    def metrics(frame):
        selected = [by_id[r["descriptor_id"]] for r in frame["operators"] if r["descriptor_id"] in by_id]
        return dict(activation_column_demand_read_bytes=frame["a8_column_demand_read_bytes"],
            activation_tensor_write_bytes=frame["a8_tensor_write_bytes"],
            gap_acc32_register_read_bytes=frame["gap_acc32_register_read_bytes"],
            gap_acc32_register_write_bytes=frame["gap_acc32_register_write_bytes"],
            macro_program_count=sum(r["program_count"] for r in selected),
            macro_compute_count=sum(r["compute_count"] for r in selected),
            macro_program_payload_bytes=sum(r["macro_program_payload_bytes"] for r in selected))

    if schedule["model"]["decision_period"] != 1 or schedule["model"]["decision_phase"] != 0:
        raise ValueError("Startup cumulative ledger requires production period-1 decisions")
    length = schedule["model"]["first_full_context_input_frame"] + 1
    frames = [metrics(frame_ledger(schedule, n=n)) for n in range(length)]
    prefix = [{key: 0 for key in keys}]
    for frame in frames:
        prefix.append({key: prefix[-1][key] + frame[key] for key in keys})
    return {"frames": frames, "prefix": prefix, "steady": metrics(frame_ledger(schedule)),
            "prefix_frames": length,
            "scope": "Exact within logical column-demand model; missing startup taps and unexecuted FC excluded."}


def snapshot_ledger(schedule: dict) -> dict:
    ts, model, allocation = schedule["tensors"], schedule["model"], schedule["allocation"]
    state = allocation["banks"] * allocation["entries_per_bank"]
    gap = model["pool_channels"] * model["gap_sum_bits"] // 8
    oracle_tags = sum(t["depth"] for t in ts) * 8
    oracle_latest = len(ts) * 8
    return {
        "state_array_payload_upper_bound_bytes": state,
        "valid_tensor_payload_bytes": sum(t["depth"] * t["frame_bytes"] for t in ts),
        "gap_acc32_payload_bytes": gap,
        "state_and_gap_payload_bytes": state + gap,
        "full_payload_copy_source_read_bytes": state + gap,
        "full_payload_copy_target_write_bytes": state + gap,
        "hardware_next_base_pointer_bits": len(ts) * 13,
        "hardware_frame_generation_bits": 64,
        "hardware_gap_valid_generation_channels_bits": 1 + 32 + 6,
        "hardware_metadata_note": "Pointers, frame/generation and GAP validity/channels must agree; "
            "counter/result protocol restoration also required. No snapshot-load interface exists today; "
            "metadata control energy and physical transfer granularity are unknown.",
        "reset": {"required_state_sram_clear_bytes": 0,
                  "semantic_gap_initial_value_bytes": gap,
                  "hardware_gap_explicit_clear_sram_bytes": 0,
                  "note": "START resets 70 next_base pointers and frame/counters, increments generation. "
                      "NFU generation mismatch starts GAP accumulation at zero and first GAP commit overwrites sum; "
                      "no full-array clearing or special 128-byte SRAM clear is required. Control energy unknown."},
        "oracle_snapshot_serialized_fields_bytes": {"storage_int8": state, "tags_int64": oracle_tags,
            "latest_int64": oracle_latest, "sum_int32": gap, "epoch_n_decisions_int64_active_bool": 25},
        "oracle_snapshot_data_bytes": state + oracle_tags + oracle_latest + gap + 25,
        "oracle_note": "Software tags/latest encode validity; they are NOT additional production SRAM. "
            "NPZ container size and Python/NumPy heap bytes are not hardware storage costs.",
        "template_requirements": ["All retained temporal columns/projection ring, plus consistent GAP sum",
            "Correct tensor ring positions and frame/generation validity; no zero-default assumption",
            "Model/schedule identity; source silence profile and sampling/quantization provenance",
            "State from a frame boundary with no requests in flight"],
        "compact_template": "For proven time-constant state, one column per tensor is sufficient for values "
            f"({sum(t['frame_bytes'] for t in ts)} A8 bytes), but replication/addressing, GAP initialization and "
            "metadata still cost. Not assumed valid for real background audio or included as achieved savings.",
        "prefill_note": "217 software prefill frames construct a template offline; they are not snapshot-copy cost. "
            "If an implementation replays them on each wake, that is a separate 217-frame recompute design."
    }


def ledger(schedule_path: Path = DEFAULT_SCHEDULE) -> dict:
    schedule = json.loads(schedule_path.read_text(encoding="utf-8"))
    if schedule["source"]["model_id"] != 0x56423331 or schedule["source"]["program_id"] != 0x56503331:
        raise ValueError("This experiment must bind VB31/VP31, not legacy CAF1")
    spec = ROOT / "spec/hw/kws_macro_profiles.json"
    profiles = json.loads(spec.read_text(encoding="utf-8"))
    sources = [schedule_path, spec, ROOT / "tools/kws_stream_reference.py",
               ROOT / "rtl/kws/compute/abi2_cim_dense_engine.sv",
               ROOT / "rtl/kws/compute/abi2_nfu_engine.sv",
               ROOT / "rtl/kws/stream/kws_stream_ctrl.sv",
               ROOT / "rtl/kws/stream/kws_stream_state_store.sv"]
    macro = macro_ledger(schedule, profiles["profiles"]["n32_m4"])
    return {"format": "kws_silence_symbolic_cost_v1", "schedule_sha256": schedule["schedule_sha256"],
            "sources": [{"path": str(p.relative_to(ROOT)), "sha256": digest(p)} for p in sources],
            "steady_frame": frame_ledger(schedule),
            "startup_frames": [frame_ledger(schedule, n=n) for n in (0, 99, 100, 101, 216)],
            "macro": macro, "startup_curve": startup_curve(schedule, macro),
            "snapshot": snapshot_ledger(schedule),
            "excluded": ["Physical SRAM port requests/word widths and repeated fetches", "Parameter/preflight reads",
                "DW weights and engine cache traffic", "FE/PCM and control switching", "DMA/L2 records", "Leakage/retention",
                "Power gate, PLL/clock and restore interface costs"],
            "energy_model": {
                "assumptions": "FE remains active; apply same policy and compare same audio. Unknown coefficients must be supplied.",
                "frame_formula": "E_NN = R8*e_activation_read8 + W8*e_activation_write8 + P*e_program64 "
                    "+ C*e_compute + E_gap_registers + E_parameter_weight_cache_control",
                "break_even_sleep_frames": "L > E_transition / (E_baseline_NN_frame - E_sleep_extra_per_frame)",
                "snapshot_formula": "E_transition = Bsrc*e_template_source_read_byte + Bdst*e_state_target_write_byte "
                    "+ E_metadata_restore + E_gate_and_wake; Bsrc=Bdst=9804 is conservative full state+GAP payload, "
                    "not proof of available load interface or final transfer granularity",
                "frame_equivalent": "k_restore = E_transition / E_baseline_NN_frame; require saved_frames > "
                    "wake_count*k_restore + other_overhead/E_baseline_NN_frame",
                "tolerable_cost_per_wake": "max_mean_transition_frame_equivalents = saved_frames/wake_count "
                    "when other overhead is zero; subtract FE gate and sleep overhead in a physical estimate",
                "conclusion": "Access savings only; no physical energy ranking, mW or percent power claim."}}


def annotate_counts(counts: dict, static: dict) -> dict:
    """A steady-frame proxy, explicitly not exact startup/restore port traffic."""
    total, processed = int(counts["total_frames"]), int(counts["processed_frames"])
    if not 0 <= processed <= total:
        raise ValueError("processed_frames must be within audio frames")
    wakes = int(counts.get("wake_count", 0))
    copies = int(counts.get("template_restores", 0))
    saved = total - processed
    frame = static["steady_frame"]
    macro = static["macro"]
    snap = static["snapshot"]
    return {"counts": counts, "saved_nn_update_frames": saved,
            "max_mean_transition_frame_equivalents_zero_other_overhead": saved / wakes if wakes else None,
            "steady_frame_proxy_avoided": {
                "activation_column_demand_read_bytes": saved * frame["a8_column_demand_read_bytes"],
                "activation_tensor_write_bytes": saved * frame["a8_tensor_write_bytes"],
                "macro_program_count": saved * macro["program_count"],
                "macro_compute_count": saved * macro["compute_count"],
                "macro_program_payload_bytes": saved * macro["macro_program_payload_bytes"]},
            "template_copy_payload": {
                "source_read_bytes": copies * snap["full_payload_copy_source_read_bytes"],
                "target_write_bytes": copies * snap["full_payload_copy_target_write_bytes"],
                "metadata_and_interface_cost": "additional, hardware implementation unknown"},
            "scope": "Steady-frame-equivalent opportunity estimate. Reset startup and FC suppression change "
                "per-frame traffic. A8 demand is not measured SRAM access. No physical energy ranking."}


def annotate_policy_counts(counts: dict, strategy: str, static: dict | None = None,
                           schedule: dict | None = None) -> dict:
    """Sum startup-aware logical demand along the actual NN-time path.

    Freeze processes the compressed active sequence without restarting. Reset
    starts n=0 at every active run. Template begins cold only if its first run
    starts at wall frame zero; wakes load an offline n=217 snapshot, so all real
    wake-run updates are steady. Offline prefill is never counted as real work.
    """
    if strategy not in ("baseline", "freeze", "reset", "template"):
        raise ValueError("Unknown state strategy")
    static = ledger() if static is None else static
    curve = static.get("startup_curve")
    if schedule is not None:
        curve = startup_curve(schedule, static["macro"])
    if curve is None:
        raise ValueError("Static ledger predates startup curve; rebuild it or supply schedule")
    total, processed = int(counts["total_frames"]), int(counts["processed_frames"])
    if not 0 <= processed <= total:
        raise ValueError("processed_frames must be within audio frames")
    starts, ends = counts.get("active_run_starts"), counts.get("active_run_ends")
    if starts is None or ends is None:
        if strategy not in ("baseline", "freeze"):
            raise ValueError("Reset/template accounting requires actual active-run starts/ends")
        starts, ends = ([0], [processed]) if processed else ([], [])
    if (len(starts) != len(ends) or any(not 0 <= a < b <= total for a, b in zip(starts, ends))
            or any(b > a for b, a in zip(ends[:-1], starts[1:]))
            or sum(b-a for a, b in zip(starts, ends)) != processed):
        raise ValueError("Inconsistent active-run accounting")
    if strategy == "baseline" and processed != total:
        raise ValueError("Baseline must process every frame")
    steady, prefix, limit = curve["steady"], curve["prefix"], curve["prefix_frames"]

    def sequence(length, cold=True):
        if not cold:
            return {k: length*v for k, v in steady.items()}
        first = min(length, limit)
        return {k: prefix[first][k] + (length-first)*v for k, v in steady.items()}

    baseline = sequence(total)
    if strategy in ("baseline", "freeze"):
        policy = sequence(processed)
        cold_starts = int(processed > 0)
    else:
        segments = [sequence(b-a, cold=(strategy == "reset" or a == 0)) for a, b in zip(starts, ends)]
        policy = {key: sum(s[key] for s in segments) for key in steady}
        cold_starts = len(segments) if strategy == "reset" else int(bool(starts) and starts[0] == 0)
    result = annotate_counts(counts, static)
    result.update(state_strategy=strategy, cold_start_count=cold_starts,
        startup_aware_logical={"baseline": baseline, "policy": policy,
            "avoided": {key: baseline[key]-policy[key] for key in steady}},
        startup_scope="Logical column demand and descriptor-derived Macro calls; counts follow real NN time. "
            "Not measured physical SRAM transactions; copy, metadata, FE and transition costs remain separate.")
    expected_restores = sum(a > 0 for a in starts) if strategy == "template" else 0
    if int(counts.get("template_restores", 0)) != expected_restores:
        raise ValueError("Template restore count disagrees with actual wake runs")
    return result


def save_oracle_snapshot(machine: Any, path: Path) -> dict:
    """Portable quiescent numerical oracle snapshot; host storage is not chip cost."""
    import numpy as np
    if np.any(machine.sum < -(1 << 31)) or np.any(machine.sum >= (1 << 31)):
        raise ValueError("GAP state does not fit production ACC32")
    arrays = {"storage": machine.storage.copy(), "tags": np.concatenate(machine.tags).astype("<i8"),
              "latest": np.asarray(machine.latest, dtype="<i8"), "sum": machine.sum.astype("<i4"),
              "scalars": np.asarray([machine.epoch, machine.n, machine.decisions], dtype="<i8"),
              "active": np.asarray([machine.active], dtype=np.bool_)}
    np.savez(path, **arrays, schedule_sha256=np.asarray(machine.schedule["schedule_sha256"]))
    return {"data_bytes_excluding_identity_container": sum(a.nbytes for a in arrays.values()),
            "container_bytes": path.stat().st_size, "sha256": digest(path)}


def restore_oracle_snapshot(machine: Any, path: Path) -> None:
    import numpy as np
    with np.load(path, allow_pickle=False) as z:
        if str(z["schedule_sha256"]) != machine.schedule["schedule_sha256"]:
            raise ValueError("snapshot model/schedule identity mismatch")
        if z["storage"].shape != machine.storage.shape:
            raise ValueError("snapshot state shape mismatch")
        machine.storage[:] = z["storage"]
        offset = 0
        for tags in machine.tags:
            tags[:] = z["tags"][offset:offset + len(tags)]
            offset += len(tags)
        if offset != len(z["tags"]):
            raise ValueError("snapshot tag count mismatch")
        machine.latest[:] = z["latest"].tolist()
        machine.sum[:] = z["sum"]
        machine.epoch, machine.n, machine.decisions = map(int, z["scalars"])
        machine.active = bool(z["active"][0])


def snapshot_proof(out_dir: Path, frames: int = 100) -> dict:
    """Authenticate once, prefill zero-PCM once, then compare loaded continuation.

    This validates numerical snapshot sufficiency, not an RTL load mechanism.
    Prefix execution here constructs the offline stored state; it is explicitly
    excluded from per-wake copy cost.
    """
    import numpy as np
    from scripts.research.kws_silence_fe import extract
    from tools.kws_stream_reference import PackedStream
    image_path = ROOT / "build/kws_v3/compile_r2/image/model_image.bin"
    manifest_path = image_path.with_name("manifest.json")
    schedule = json.loads(DEFAULT_SCHEDULE.read_text(encoding="utf-8"))
    image, manifest = image_path.read_bytes(), manifest_path.read_bytes()
    make = lambda: PackedStream(image, manifest, schedule)
    features = np.frombuffer((ROOT / "build/kws_v3/stream_r1/fixture/session0_input.bin").read_bytes(),
                             np.int8).reshape(-1, 40).T
    features = np.tile(features, (1, (frames + features.shape[1] - 1) // features.shape[1]))[:, :frames]
    quiet = extract(np.zeros(1600, np.int16))["features"][:, 0]
    baseline = make()
    baseline.start()
    for _ in range(schedule["model"]["first_full_context_input_frame"] + 1):
        baseline.push(quiet)
    out_dir.mkdir(parents=True, exist_ok=True)
    snapshot_path = out_dir / "zero_pcm_prefill217_snapshot.npz"
    serialized = save_oracle_snapshot(baseline, snapshot_path)
    loaded = make()
    restore_oracle_snapshot(loaded, snapshot_path)
    compared_columns = 0
    for n in range(frames):
        expected = baseline.push(features[:, n], capture=True)
        actual = loaded.push(features[:, n], capture=True)
        if expected.metadata() != actual.metadata():
            raise AssertionError(f"snapshot continuation metadata differs at {n}")
        for key in ("logits", "projection", "gap_sum"):
            if not np.array_equal(getattr(expected, key), getattr(actual, key)):
                raise AssertionError(f"snapshot continuation {key} differs at {n}")
        for tid in expected.columns:
            if not np.array_equal(expected.columns[tid], actual.columns[tid]):
                raise AssertionError(f"snapshot continuation column {tid} differs at {n}")
            compared_columns += 1
    for name in ("storage", "sum"):
        if not np.array_equal(getattr(baseline, name), getattr(loaded, name)):
            raise AssertionError(f"snapshot final {name} differs")
    if any(not np.array_equal(a, b) for a, b in zip(baseline.tags, loaded.tags)):
        raise AssertionError("snapshot final tags differ")
    result = {"status": "PASS", "continuation_frames": frames, "compared_operator_columns": compared_columns,
              "offline_template_prefill_frames": 217, "runtime_template_recompute_frames": 0,
              "snapshot": serialized, "image_sha256": digest(image_path),
              "schedule_sha256": schedule["schedule_sha256"], "zero_pcm_a8_vector": quiet.tolist(),
              "comparison": "Per-frame logits, projections, GAP sums, metadata and every operator column; "
                  "final full storage, tags and GAP sum equal to prefill-once baseline.",
              "limitation": "Proves portable PackedStream state continuation, not time-constant-state convergence "
                  "or physical hardware copying. Real input fixture is frozen synthetic regression data; not speech accuracy."}
    (out_dir / "snapshot_proof.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--schedule", type=Path, default=DEFAULT_SCHEDULE)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--cases", type=Path, nargs="*", default=[])
    parser.add_argument("--snapshot-proof", action="store_true")
    args = parser.parse_args()
    result = ledger(args.schedule)
    if args.snapshot_proof:
        result["snapshot_proof"] = snapshot_proof(args.out.parent)
    if args.cases:
        result["cases"] = []
        for path in args.cases:
            for line in path.read_text(encoding="utf-8").splitlines():
                case = json.loads(line)
                result["cases"].append({"source": str(path), "id": case.get("id", case.get("case_id")),
                    "branches": {branch: annotate_policy_counts(metrics["counts"], branch.rsplit("_", 1)[-1], result)
                        for branch, metrics in case["metrics"].items() if "counts" in metrics}})
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps({"out": str(args.out), "steady_read_bytes": result["steady_frame"]["a8_column_demand_read_bytes"],
        "steady_write_bytes": result["steady_frame"]["a8_tensor_write_bytes"],
        "program": result["macro"]["program_count"], "compute": result["macro"]["compute_count"]}))
    return 0


if __name__ == "__main__":
    import sys
    if str(ROOT) not in sys.path:
        sys.path.insert(0, str(ROOT))
    raise SystemExit(main())
