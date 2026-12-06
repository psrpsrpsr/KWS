#!/usr/bin/env python3
"""Generate a hash-bound, hold-policy stream companion for a production image.

The frozen 69 descriptors remain untouched. Their numeric parameters are read
from the image. This companion supplies tensor identity, lag, tap ages and a
single ACT_SRC C4 ring allocation; it is not an alternative ABI-2 model image.
"""
from __future__ import annotations

import argparse
import csv
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools import lower_kws_w8a8 as lowering
from tools import w8a8_bundle_reader as reader
from tools.kws_abi2_reference import PackedProgram, abi, _enum_name
from tools.kws_stream_common import (DEFAULT_BUNDLE, DEFAULT_IMAGE, DEFAULT_MANIFEST,
    DEFAULT_LOWERING, DEFAULT_OUT, FORMAT, PROFILE, CAUSAL_PROFILE, PROFILES,
    LEGACY_SCHEMA_SHA256, QUIET_SOFTWARE_IMAGE_IDS, StreamError, V3_RTL_IMAGE_IDS, canonical_bytes,
    read_json, require, seal_schedule, sha256, write_json)


def compile_schedule(bundle_dir=DEFAULT_BUNDLE, image_path=DEFAULT_IMAGE,
                     manifest_path=DEFAULT_MANIFEST, lowering_path=DEFAULT_LOWERING,
                     *, decision_period=1, profile=None) -> dict:
    require(type(decision_period) is int and decision_period > 0, "decision_period must be positive")
    bundle_dir = Path(bundle_dir)
    bundle = reader.load_bundle(bundle_dir)
    ir = lowering.lower_bundle(bundle)
    supplied_ir = read_json(lowering_path)
    require(canonical_bytes(ir) == canonical_bytes(supplied_ir),
            "supplied lowering IR differs from authenticated canonical graph")
    image, manifest = Path(image_path).read_bytes(), Path(manifest_path).read_bytes()
    packed = PackedProgram.from_bytes(image, manifest)
    actual_causal = any(d.get("causal_w", 0) for d in packed.descriptors)
    actual_profile = CAUSAL_PROFILE if actual_causal else PROFILE
    require(profile is None or profile == actual_profile, "requested profile differs from image temporal semantics")
    require(packed.model_metadata is not None, "production source metadata is required")
    source = packed.model_metadata["source"]
    identities = dict(canonical_bundle_sha256=bundle.manifest["bundle_sha256"],
        canonical_manifest_sha256=sha256((bundle_dir / "manifest.json").read_bytes()),
        lowering_ir_sha256=sha256(canonical_bytes(ir)))
    for key, value in identities.items():
        require(source[key] == value, f"production image {key} differs from input")
    require(len(ir["descriptors"]) == len(packed.descriptors) == 69,
            "stream v1 requires the production 69 descriptor graph")

    tensors = [dict(tensor_id=0, name="input", channels=1, frequency=40, lag=0,
                    depth=1, state_kind="scratch", producer_descriptor_id=None,
                    decision_level=False)]
    by_name = {"input": tensors[0]}
    steps = []
    pool_step = None
    for desc_id, (item, descriptor) in enumerate(zip(ir["descriptors"], packed.descriptors)):
        descriptor = dict(descriptor)
        # The omitted zero capability has the same binary encoding. Keep the
        # immutable legacy schedule JSON identity unchanged after schema rev8.
        if not actual_causal:
            descriptor.pop("causal_w", None)
        opcode = _enum_name(abi.OPCODES, descriptor["opcode"], "opcode")
        require(opcode == item["opcode"], f"descriptor {desc_id} opcode mismatch")
        attrs = item["operator_components"][0]["attributes"]
        inputs = [by_name[x["name"]] for x in item["input_tensors"]]
        if opcode in ("CONV2D", "PWCONV", "DWCONV", "FC"):
            require(attrs["stride"][1] == 1, "time stride is unsupported")
            kt, dt, pt = attrs["kernel_size"][1], attrs["dilation"][1], attrs["padding"][1]
            if descriptor.get("causal_w", 0):
                require(bool(attrs.get("causal_w", False)), "causal descriptor differs from graph padding")
                pt = dt*(kt-1)
            taps = [dt * i - pt for i in range(kt)]
            lookahead = max(taps)
        else:
            taps, lookahead = [0], 0
        decision_level = opcode == "GAP_W" or any(x["decision_level"] for x in inputs)
        lag = max(x["lag"] for x in inputs) + lookahead
        _, channels, frequency, _ = item["output_tensor"]["shape_nchw"]
        tensor = dict(tensor_id=len(tensors), name=item["output_tensor"]["name"],
            channels=channels, frequency=frequency, lag=lag, depth=1,
            state_kind="scratch", producer_descriptor_id=desc_id, decision_level=decision_level)
        reads = []
        for branch_id, inp in enumerate(inputs):
            actual_taps = taps
            ages = [lag - inp["lag"] - j for j in taps]
            if opcode == "GAP_W":
                window = attrs["kernel_size"][1]
                actual_taps, ages = [0, -window], [0, window]
            require(all(age >= 0 for age in ages), "negative read age")
            kind = "window" if opcode == "GAP_W" else "delay" if opcode == "RESADD" else "line"
            if max(ages) + 1 > inp["depth"]:
                inp["depth"], inp["state_kind"] = max(ages) + 1, kind
            reads.append(dict(tensor_id=inp["tensor_id"], ages=ages, tap_offsets=actual_taps,
                branch_id=branch_id, broadcast_frequency=inp["frequency"] == 1 and frequency > 1))
        pre_lut = item["fusion"].get("pre_lut_tensor")
        step = dict(descriptor_id=desc_id, name=item["descriptor_name"], opcode=opcode,
            engine=_enum_name(abi.ENGINES, descriptor["engine"], "engine"),
            descriptor=dict(descriptor), output_tensor_id=tensor["tensor_id"], lag=lag,
            reads=reads, graph_node_indices=item["graph_node_indices"],
            graph_node_names=item["graph_node_names"], pre_lut_node=pre_lut,
            decision_level=decision_level,
            mode="GAP_UPDATE" if opcode == "GAP_W" else "DECISION" if decision_level else "FRAME")
        step["raw_descriptor_hex"] = abi.descriptor_text_hex(abi.pack_descriptor(dict(descriptor)))
        steps.append(step)
        tensors.append(tensor)
        by_name[tensor["name"]] = tensor
        if opcode == "GAP_W":
            require(pool_step is None, "multiple GAP nodes")
            pool_step = step
    require(pool_step is not None and pool_step["descriptor_id"] == 67,
            "expected GAP descriptor 67 followed by FC")
    require(steps[68]["opcode"] == "FC", "expected FC descriptor 68")

    entry = 0
    for tensor in tensors:
        c, f, depth = tensor["channels"], tensor["frequency"], tensor["depth"]
        stride = f * ((c + 3) // 4)
        tensor.update(base_entry=entry, frame_entries_per_bank=stride, frame_bytes=c*f,
            history_frames=depth-1, history_bytes=(depth-1)*c*f,
            allocated_bytes=depth*stride*4, layout="WHC_C4", buffer="ACT_SRC")
        entry += depth * stride
    capacity = abi.ACTIVATION_ENTRIES_PER_BANK if hasattr(abi, "ACTIVATION_ENTRIES_PER_BANK") else 8192
    require(entry <= capacity, f"stream rings need {entry} entries per bank; capacity {capacity}")
    for step in steps:
        # These are diagnostic frame overrides, not an ABI image rewrite. Read
        # tensor IDs remain authoritative, particularly for RESADD's three bases.
        frame_desc = dict(step["descriptor"])
        primary = step["reads"][1 if step["opcode"] == "RESADD" else 0]
        frame_desc.update(width=step["descriptor"]["width"] if step["opcode"] == "GAP_W" else 1,
            src_sel=abi.BUFFERS["ACT_SRC"],
            dst_sel=abi.BUFFERS["ACT_SRC"], aux_sel=abi.BUFFERS["ACT_SRC"],
            src_base=tensors[primary["tensor_id"]]["base_entry"],
            dst_base=tensors[step["output_tensor_id"]]["base_entry"], swap_on_done=0,
            phase_barrier=0, last=0)
        step["frame_descriptor"] = frame_desc

    src_id = pool_step["reads"][0]["tensor_id"]
    window = pool_step["reads"][0]["ages"][1]
    lag = tensors[src_id]["lag"]
    history_by_kind = {kind: sum(t["history_bytes"] for t in tensors if t["state_kind"] == kind)
                       for kind in ("line", "delay", "window")}
    schedule = dict(format=FORMAT, version=1, profile=actual_profile,
        source=dict(**identities, image_sha256=sha256(image), image_manifest_sha256=sha256(manifest),
            output_math_version=abi.OUTPUT_MATH_VERSION, model_id=packed.model_id,
            program_id=packed.program_id, abi_schema_sha256=packed.manifest["abi_schema_sha256"]),
        model=dict(input_tensor_id=0, pool_src_tensor_id=src_id, pool_descriptor_id=67,
            fc_descriptor_id=68, output_tensor_id=steps[68]["output_tensor_id"],
            window_frames=window, decision_lag=lag, pool_channels=tensors[src_id]["channels"],
            input_hop_samples=160, input_sample_rate_hz=16000, decision_period=decision_period,
            decision_phase=0, eos_policy="DROP_TAIL", first_decision_input_frame=lag+window-1,
            first_full_context_input_frame=0, gap_sum_bits=32,
            gap_min_signed_bits=1+(128*window-1).bit_length(),
            parameter_records=packed.manifest["logical_used_bytes"]["parameters"]//16,
            lut_bytes=packed.manifest["logical_used_bytes"]["lut"],
            gap_ring_policy="DEPTH_W_PLUS_ONE_WRITE_NEW_BEFORE_READ_OLD"),
        allocation=dict(entries_per_bank=entry, banks=4, capacity_entries_per_bank=capacity,
            total_physical_bytes=4*entry, history_bytes=sum(t["history_bytes"] for t in tensors),
            history_bytes_by_kind=history_by_kind, newest_logical_bytes=sum(t["frame_bytes"] for t in tensors),
            gap_sum_register_bytes=4*tensors[src_id]["channels"],
            address_formula="bank=c%4; entry=base+(q%depth)*frame_entries_per_bank+h*ceil(C/4)+c//4"),
        lifecycle=dict(start="invalidate logical history; zero GAP sum; new epoch",
            frame_commit="after all frame writes and GAP update; publish output at commit only",
            abort="invalidate entire session; RTL must drain accepted requests before rearm",
            stop="publish only decisions with real future context; no zero-input flush"),
        tensors=tensors, steps=steps)
    support = temporal_support(schedule)
    past, future = support[src_id]
    require(future == lag, "propagated future support differs from decision lag")
    schedule["model"]["first_full_context_input_frame"] = past+lag+window-1
    if actual_causal:
        require(all(step["lag"] == 0 for step in steps), "causal profile still waits for future frames")
        schedule["model"].update(past_context_frames=past, future_context_frames=future)
        for tensor, (left, right) in zip(tensors, support):
            tensor.update(past_context_frames=left, future_context_frames=right)
    return seal_schedule(schedule)


def temporal_support(schedule: dict) -> list[tuple[int, int]]:
    """Propagate input dependency intervals, independently of scheduled lag.

    The GAP update reads its old projection to maintain a running sum; that
    implementation read is not a feature-stack receptive-field extension.
    """
    support = [(0, 0)]
    for index, step in enumerate(schedule["steps"]):
        require(step["output_tensor_id"] == index+1, "RTL support requires dense producer order")
        intervals = []
        for read in step["reads"]:
            require(0 <= read["tensor_id"] < len(support), "RTL support has unknown producer")
            left, right = support[read["tensor_id"]]
            taps = [0] if step["opcode"] == "GAP_W" else read["tap_offsets"]
            require(taps, "RTL support requires temporal taps")
            intervals.append((left-min(taps), right+max(taps)))
        require(intervals, "RTL support requires inputs")
        support.append((max(i[0] for i in intervals), max(i[1] for i in intervals)))
    return support


def _validate_rtl_schedule(schedule: dict, *, allow_software_only: bool = False) -> None:
    """Check the fixed hardware contract before creating or replacing files.

    Image/parameter authenticity is established by compile_schedule. This
    second boundary prevents an edited/resealed companion from emitting a ROM
    whose geometry, identities or execution policy the fixed controller cannot
    represent. Descriptor encoding is checked by the existing ABI validator.
    """
    require(schedule.get("format") == FORMAT and schedule.get("profile") in PROFILES,
            "unsupported RTL stream profile")
    require(type(schedule.get("version")) is int and schedule["version"] == 1,
            "unsupported RTL stream version")
    require(seal_schedule(schedule)["schedule_sha256"] == schedule.get("schedule_sha256"),
            "stream schedule digest mismatch")
    model = schedule["model"]
    integer_model = ("decision_period", "decision_phase", "window_frames", "decision_lag",
        "pool_channels", "input_tensor_id", "pool_src_tensor_id", "pool_descriptor_id",
        "fc_descriptor_id", "output_tensor_id", "first_decision_input_frame",
        "first_full_context_input_frame", "gap_sum_bits", "gap_min_signed_bits",
        "input_hop_samples", "input_sample_rate_hz", "parameter_records", "lut_bytes")
    require(all(type(model[k]) is int for k in integer_model), "RTL model fields require integers")
    for key in ("banks", "entries_per_bank"):
        require(type(schedule["allocation"][key]) is int, "RTL allocation fields require integers")
    for tensor in schedule["tensors"]:
        require(all(type(tensor[k]) is int for k in ("tensor_id", "depth", "base_entry",
            "frame_entries_per_bank", "channels", "frequency", "frame_bytes", "lag")),
            "RTL tensor fields require integers")
    for step in schedule["steps"]:
        require(all(type(step[k]) is int for k in ("descriptor_id", "output_tensor_id", "lag")),
                "RTL step fields require integers")
        for read in step["reads"]:
            require(type(read["tensor_id"]) is int and type(read["branch_id"]) is int and
                    all(type(v) is int for v in read["ages"]+read["tap_offsets"]),
                    "RTL read fields require integers")
    require(model["decision_period"] == 1 and model["decision_phase"] == 0,
            "RTL requires decision_period=1 and decision_phase=0")
    require(model["eos_policy"] == "DROP_TAIL" and model["window_frames"] == 101 and
            model["pool_channels"] == 32 and model["input_tensor_id"] == 0 and
            model["pool_src_tensor_id"] == 67 and model["pool_descriptor_id"] == 67 and
            model["fc_descriptor_id"] == 68 and len(schedule["steps"]) == 69 and
            len(schedule["tensors"]) == 70,
            "unsupported fixed production RTL topology")
    causal = schedule["profile"] == CAUSAL_PROFILE
    identity = (schedule["source"]["model_id"], schedule["source"]["program_id"])
    software_only = identity == QUIET_SOFTWARE_IMAGE_IDS
    require(not software_only or allow_software_only, "software-only quiet image cannot emit a stream ROM")
    v3 = identity in V3_RTL_IMAGE_IDS or software_only
    require(not v3 or causal, "V3 BN/ReLU images require full causal semantics")
    fixed_model = dict(decision_lag=0 if causal else 58, output_tensor_id=69,
        first_decision_input_frame=100 if causal else 158,
        first_full_context_input_frame=216, gap_sum_bits=32, gap_min_signed_bits=15,
        input_hop_samples=160, input_sample_rate_hz=16000,
        parameter_records=880 if v3 else 1700, lut_bytes=0 if v3 else 3072,
        gap_ring_policy="DEPTH_W_PLUS_ONE_WRITE_NEW_BEFORE_READ_OLD")
    require(all(model[k] == v for k, v in fixed_model.items()), "unsupported fixed RTL model metadata")
    source = schedule["source"]
    for key in ("image_sha256", "image_manifest_sha256", "canonical_bundle_sha256",
                "canonical_manifest_sha256", "lowering_ir_sha256", "abi_schema_sha256"):
        value = source[key]
        require(isinstance(value, str) and len(value) == 64 and
                all(c in "0123456789abcdef" for c in value), "invalid RTL source digest")
    allowed_schema = (abi.SCHEMA_SHA256,) if causal else (abi.SCHEMA_SHA256, LEGACY_SCHEMA_SHA256)
    require(source["abi_schema_sha256"] in allowed_schema and
            type(source["output_math_version"]) is int and
            source["output_math_version"] == abi.OUTPUT_MATH_VERSION, "unsupported RTL numeric ABI")
    require(all(type(source[k]) is int and 0 <= source[k] < 1 << 32 for k in ("model_id", "program_id")),
            "invalid RTL image identity")
    tensors = schedule["tensors"]
    require((tensors[0]["frequency"], tensors[0]["channels"], tensors[-1]["frame_bytes"])
            == (40, 1, 12), "RTL feature/logit packet shape differs")
    require(schedule["allocation"]["banks"] == 4 and
            0 < schedule["allocation"]["entries_per_bank"] <= 8192,
            "RTL C4 allocation exceeds 13-bit address space")
    for tensor in tensors:
        span = tensor["depth"]*tensor["frame_entries_per_bank"]
        require(0 < span < 8192 and 0 <= tensor["base_entry"] < 8192 and
                tensor["base_entry"]+span <= schedule["allocation"]["entries_per_bank"],
                "RTL ring span/address exceeds bounded arithmetic")
    for step in schedule["steps"]:
        for read in step["reads"]:
            require(0 <= read["tensor_id"] < len(tensors) and
                    all(0 <= age < tensors[read["tensor_id"]]["depth"] for age in read["ages"]),
                    "RTL ring read age exceeds one-wrap span")
    cursor = 0
    for tid, tensor in enumerate(tensors):
        c, f = tensor["channels"], tensor["frequency"]
        require(tensor["tensor_id"] == tid and tensor["base_entry"] == cursor,
                "RTL tensor IDs/allocation must be dense and nonoverlapping")
        require(c > 0 and f > 0 and tensor["depth"] > 0 and tensor["lag"] >= 0 and
                tensor["frame_entries_per_bank"] == f*((c+3)//4) and tensor["frame_bytes"] == c*f and
                tensor["layout"] == "WHC_C4" and tensor["buffer"] == "ACT_SRC",
                "RTL tensor shape/stride/layout mismatch")
        cursor += tensor["depth"]*tensor["frame_entries_per_bank"]
    require(cursor == schedule["allocation"]["entries_per_bank"], "RTL allocation total mismatch")
    require(tensors[0]["lag"] == 0 and tensors[67]["depth"] == 102 and
            tensors[68]["depth"] == tensors[69]["depth"] == 1, "RTL fixed ring depth mismatch")
    required_depth = [1]*len(tensors)
    for index, step in enumerate(schedule["steps"]):
        require(step["descriptor_id"] == index and step["output_tensor_id"] == index+1,
                "RTL descriptor/output tensor IDs must be dense")
        desc = step["descriptor"]
        try:
            raw = abi.descriptor_text_hex(abi.pack_descriptor(desc))
        except (ValueError, TypeError, KeyError) as exc:
            raise StreamError(f"invalid RTL ABI descriptor {index}: {exc}") from exc
        require(raw == step["raw_descriptor_hex"], "RTL raw descriptor differs from decoded fields")
        opcode = _enum_name(abi.OPCODES, desc["opcode"], "opcode")
        require(step["opcode"] == opcode and step["engine"] == _enum_name(abi.ENGINES, desc["engine"], "engine"),
                "RTL descriptor opcode/engine mismatch")
        require(opcode in ("CONV2D", "PWCONV", "DWCONV", "RESADD", "AVGPOOL_H", "GAP_W", "FC") and
                (opcode == "GAP_W") == (index == 67) and (opcode == "FC") == (index == 68),
                "unsupported RTL operator position")
        dst = tensors[index+1]
        require((dst["channels"], dst["frequency"], dst["lag"]) == (desc["cout"], desc["hout"], step["lag"]),
                "RTL descriptor output shape/lag mismatch")
        require(type(step["decision_level"]) is bool and step["decision_level"] == (index >= 67) and
                step["mode"] == ("GAP_UPDATE" if index == 67 else "DECISION" if index == 68 else "FRAME"),
                "RTL node execution mode mismatch")
        reads = step["reads"]
        branches = 2+desc["has_shortcut"] if opcode == "RESADD" else 1
        require(len(reads) == branches <= 3, "RTL branch count exceeds fixed topology")
        if opcode in ("CONV2D", "PWCONV", "DWCONV", "FC"):
            require(desc["stride_w_2"] == 0, "RTL time stride is unsupported")
            kw, dilation = abi.KERNEL_SIZE_BY_CODE[desc["kernel_w_code"]], 1 << desc["dilation_log2"]
            pad = dilation*(kw-1)//2 if desc["pad_mode"] in (abi.PADS["SAME_ZERO"], abi.PADS["VALID_H_SAME_W"]) else 0
            require(bool(desc.get("causal_w", 0)) == (causal and kw > 1),
                    "RTL descriptor temporal capability differs from stream profile")
            if desc.get("causal_w", 0):
                pad = dilation*(kw-1)
            taps = [dilation*t-pad for t in range(kw)]
        else:
            taps = [0, -101] if opcode == "GAP_W" else [0]
        for branch, read in enumerate(reads):
            require(read["branch_id"] == branch and read["tensor_id"] < index+1,
                    "RTL read branch/producer identity mismatch")
            src = tensors[read["tensor_id"]]
            require(0 < len(read["ages"]) <= 5 and read["tap_offsets"] == taps and
                    len(read["ages"]) == len(taps), "RTL temporal tap count/offset mismatch")
            require(read["ages"] == [step["lag"]-src["lag"]-tap for tap in taps],
                    "RTL logical-frame age/lag mismatch")
            require(type(read["broadcast_frequency"]) is bool and read["broadcast_frequency"] ==
                    (src["frequency"] == 1 and dst["frequency"] > 1), "RTL frequency broadcast mismatch")
            if opcode == "RESADD":
                require(src["channels"] == dst["channels"] and src["frequency"] ==
                        (1 if branch == 0 else dst["frequency"]), "RTL residual branch shape/order mismatch")
            else:
                require((src["channels"], src["frequency"]) == (desc["cin"], desc["hin"]),
                        "RTL source shape differs from descriptor")
            required_depth[read["tensor_id"]] = max(required_depth[read["tensor_id"]], max(read["ages"])+1)
        require(step["lag"] == max(tensors[r["tensor_id"]]["lag"] for r in reads)+max(taps),
                "RTL node lookahead/lag mismatch")
        if index >= 67:
            require(reads[0]["tensor_id"] == index, "RTL classifier source identity mismatch")
    require([t["depth"] for t in tensors] == required_depth, "RTL hold ring depth differs from reader requirements")
    support = temporal_support(schedule)
    past, future = support[model["pool_src_tensor_id"]]
    require((past, future) == ((116, 0) if causal else (58, 58)),
            "unsupported RTL graph temporal support")
    require(model["first_decision_input_frame"] == future+model["window_frames"]-1 and
            model["first_full_context_input_frame"] == past+future+model["window_frames"]-1,
            "RTL startup thresholds differ from dependency support")
    if causal:
        require(type(model.get("past_context_frames")) is int and
                type(model.get("future_context_frames")) is int and
                (model["past_context_frames"], model["future_context_frames"]) == (past, future),
                "RTL causal model context differs from dependency support")
        for tensor, expected in zip(tensors, support):
            require(type(tensor.get("past_context_frames")) is int and
                    type(tensor.get("future_context_frames")) is int and
                    (tensor["past_context_frames"], tensor["future_context_frames"]) == expected,
                    "RTL tensor context differs from dependency support")


def export_schedule(schedule: dict, out_dir=DEFAULT_OUT, generated_include=None) -> None:
    try:
        _validate_rtl_schedule(schedule)
    except (KeyError, TypeError, IndexError) as exc:
        raise StreamError(f"malformed RTL stream schedule: {exc}") from exc
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    write_json(out / "stream_schedule.json", schedule)
    (out / "stream_schedule.sha256").write_text(
        f"{sha256(canonical_bytes(schedule))}  stream_schedule.json\n", encoding="ascii")
    fields = ("tensor_id", "name", "channels", "frequency", "lag", "depth", "state_kind",
              "base_entry", "frame_entries_per_bank", "history_bytes", "allocated_bytes")
    with (out / "ring_layout.csv").open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(schedule["tensors"])
    write_json(out / "stream_compile_report.json", dict(status="PASS", source=schedule["source"],
        schedule_sha256=schedule["schedule_sha256"], allocation=schedule["allocation"],
        model=schedule["model"], descriptor_count=len(schedule["steps"]),
        note="Companion only; no production image or ABI descriptor was modified."))
    text = schedule_rom_text(schedule)
    (out / "kws_stream_schedule_rom.svh").write_text(text, encoding="ascii")
    if generated_include is not None:
        generated = Path(generated_include)
        generated.parent.mkdir(parents=True, exist_ok=True)
        generated.write_text(text, encoding="ascii")


def schedule_rom_text(schedule: dict) -> str:
    """Pure deterministic ROM rendering; callers validate the schedule first."""
    # Synthesizable constant functions, included inside a module/package. No
    # initialization or external readmem file is needed in production hardware.
    lines = ["// Generated by tools/compile_kws_stream_schedule.py; do not edit.",
             f"// Schedule SHA256: {schedule['schedule_sha256']}",
             f"localparam int KWS_STREAM_STEP_COUNT = {len(schedule['steps'])};",
             f"localparam int KWS_STREAM_TENSOR_COUNT = {len(schedule['tensors'])};"]
    def function(name, values, bits=32):
        lines.extend([f"function automatic logic [{bits-1}:0] {name}(input integer index);",
                      "  case (index)"])
        for index, value in enumerate(values):
            literal = f"{bits}'h{value}" if isinstance(value, str) else f"{bits}'d{value}"
            lines.append(f"    {index}: {name} = {literal};")
        lines.extend([f"    default: {name} = '0;", "  endcase", "endfunction", ""])
    function("kws_stream_raw_descriptor", [s["raw_descriptor_hex"] for s in schedule["steps"]], 128)
    for field in ("output_tensor_id", "lag"):
        function("kws_stream_step_"+field, [s[field] for s in schedule["steps"]])
    for field in ("base_entry", "depth", "lag", "channels", "frequency", "frame_entries_per_bank"):
        function("kws_stream_tensor_"+field, [t[field] for t in schedule["tensors"]])
    for field in ("tensor_id", "count"):
        vals = []
        for step in schedule["steps"]:
            for branch in range(3):
                read = step["reads"][branch] if branch < len(step["reads"]) else None
                vals.append((read["tensor_id"] if field == "tensor_id" else len(read["ages"])) if read else 0)
        function("kws_stream_read_"+field, vals)
    vals = []
    for step in schedule["steps"]:
        for branch in range(3):
            ages = step["reads"][branch]["ages"] if branch < len(step["reads"]) else []
            vals.extend(ages[i] if i < len(ages) else 0 for i in range(5))
    function("kws_stream_read_age", vals)
    # Physical byte offsets are compile-time constants. The RTL keeps a write
    # pointer per tensor, avoiding a dynamic slot*stride multiplier per tap.
    function("stream_tensor_span", [t["depth"]*t["frame_entries_per_bank"]
                                    for t in schedule["tensors"]], 13)
    deltas = []
    for step in schedule["steps"]:
        for branch in range(3):
            read = step["reads"][branch] if branch < len(step["reads"]) else None
            tid = read["tensor_id"] if read else 0
            ages = read["ages"] if read else []
            stride = schedule["tensors"][tid]["frame_entries_per_bank"]
            deltas.extend(((ages[t] if t < len(ages) else 0)+1)*stride for t in range(5))
    function("kws_stream_read_delta", deltas, 13)
    lines.extend(["// read index = descriptor_id*3 + branch_id",
                  "// age index = (descriptor_id*3 + branch_id)*5 + tap_index"])
    model = schedule["model"]
    constants = dict(STREAM_TENSOR_COUNT=len(schedule["tensors"]), STREAM_STEP_COUNT=len(schedule["steps"]),
        STREAM_POOL_STEP=model["pool_descriptor_id"], STREAM_FC_STEP=model["fc_descriptor_id"],
        STREAM_LAG=model["decision_lag"], STREAM_WINDOW=model["window_frames"],
        STREAM_INPUT_TENSOR=model["input_tensor_id"], STREAM_POOL_TENSOR=model["pool_src_tensor_id"],
        STREAM_TOTAL_ENTRIES=schedule["allocation"]["entries_per_bank"],
        STREAM_PARAMETER_RECORDS=model["parameter_records"], STREAM_LUT_BYTES=model["lut_bytes"])
    constants.update(STREAM_PAST_CONTEXT_FRAMES=temporal_support(schedule)[model["pool_src_tensor_id"]][0],
        STREAM_FIRST_DECISION_INPUT_FRAME=model["first_decision_input_frame"],
        STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME=model["first_full_context_input_frame"])
    lines.extend(f"localparam integer {name} = {value};" for name, value in constants.items())
    lines.extend([f"localparam logic [255:0] STREAM_IMAGE_SHA256 = 256'h{schedule['source']['image_sha256']};",
        f"localparam logic [31:0] STREAM_MODEL_ID = 32'h{schedule['source']['model_id']:08x};",
        f"localparam logic [31:0] STREAM_PROGRAM_ID = 32'h{schedule['source']['program_id']:08x};"])
    for short, field in (("depth", "depth"), ("base", "base_entry"),
                         ("stride", "frame_entries_per_bank"), ("lag", "lag")):
        lines.extend([f"function automatic integer stream_tensor_{short}(input integer tid);",
            f"  stream_tensor_{short} = kws_stream_tensor_{field}(tid);", "endfunction"])
    for short, field in (("output_tensor", "output_tensor_id"), ("node_lag", "lag")):
        lines.extend([f"function automatic integer stream_{short}(input integer step);",
            f"  stream_{short} = kws_stream_step_{field}(step);", "endfunction"])
    function("stream_output_count", [schedule["tensors"][s["output_tensor_id"]]["frame_bytes"]
                                     for s in schedule["steps"]])
    lines.extend(["function automatic logic [127:0] stream_descriptor(input integer step);",
        "  stream_descriptor = kws_stream_raw_descriptor(step);", "endfunction",
        "function automatic integer stream_read_tensor(input integer step, input integer branch_id);",
        "  stream_read_tensor = kws_stream_read_tensor_id(step*3+branch_id);", "endfunction",
        "function automatic integer stream_read_age(input integer step, input integer branch_id, input integer tap);",
        "  stream_read_age = kws_stream_read_age((step*3+branch_id)*5+tap);", "endfunction",
        "function automatic logic [12:0] stream_read_delta(input integer step, input integer branch_id, input integer tap);",
        "  stream_read_delta = kws_stream_read_delta((step*3+branch_id)*5+tap);", "endfunction"])
    return "\n".join(lines)+"\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path, default=DEFAULT_BUNDLE)
    parser.add_argument("--image", type=Path, default=DEFAULT_IMAGE)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--lowering", type=Path, default=DEFAULT_LOWERING)
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--decision-period", type=int, default=1)
    parser.add_argument("--profile", choices=PROFILES)
    parser.add_argument("--generated-include", type=Path,
                        help="Explicit optional RTL include output; omitted preserves checked-in legacy ROM")
    args = parser.parse_args(argv)
    schedule = compile_schedule(args.bundle, args.image, args.manifest, args.lowering,
                                decision_period=args.decision_period, profile=args.profile)
    export_schedule(schedule, args.out_dir, generated_include=args.generated_include)
    print(f"PASS schedule={schedule['schedule_sha256']} rings={schedule['allocation']['total_physical_bytes']}B "
          f"history={schedule['allocation']['history_bytes']}B output={args.out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
