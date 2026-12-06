"""Compile a fixed-scale quiet-gating checkpoint through the real ABI2 toolchain."""
from __future__ import annotations

import argparse
from copy import deepcopy
import hashlib
import io
from pathlib import Path
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from scripts.research.kws_silence_fe import DEFAULT_TABLES, extract
from tools import compile_kws_w8a8, lower_kws_w8a8
from tools import kws_stream_assets, kws_stream_fixture
from tools.compile_kws_stream_schedule import compile_schedule, export_schedule
from tools.export_kws_causal_w8a8_bundle import write_bundle
from tools.export_kws_w8a8_rtl_fixture import build_fixture, publish_fixture
from tools.kws_causal_fast_reference import FastCausalReference
from tools.kws_causal_graph_reference import CausalGraphReference
from tools.kws_silence_cost import restore_oracle_snapshot, save_oracle_snapshot
from tools.kws_silence_stream import BUNDLE, SilenceStreamEvaluator
from tools.kws_stream_common import (CAUSAL_PROFILE, QUIET_E24_IMAGE_IDS, QUIET_220_IMAGE_IDS, QUIET_RTL_IMAGE_IDS, QUIET_SOFTWARE_IMAGE_IDS,
                                     read_json, write_json)
from tools.kws_stream_reference import PackedStream
from tools.w8a8_bundle_reader import load_bundle


SOFTWARE_SCOPE = "quiet-r2-software-only"
DEPLOYED_QUIET_SHA256 = "c81c8decb9983364ef1d70c817dc068f4fe4d989061c252073ec94c8e5407cb7"


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def tensor_arrays(bundle):
    return {record.name: np.frombuffer(bundle.read_bytes(record.name), dtype=record.dtype)
            .reshape(record.shape) for record in bundle.records}


def apply_overrides(base, overrides, *, allow_unchanged=False):
    """Only signed weights and biases can change in this training iteration."""
    arrays = tensor_arrays(base)
    graph = base.manifest["graph"]
    fields = {node["spec"][field]["tensor"]: field for node in graph["nodes"]
              if node["op"] == "conv2d" for field in ("weight", "bias")}
    unknown = sorted(set(overrides) - set(fields))
    if unknown:
        raise ValueError(f"Only convolution weights and biases may change: {unknown}")
    changed = {}
    for name, value in sorted(overrides.items()):
        source = arrays[name]
        if value.dtype != source.dtype or value.shape != source.shape:
            raise ValueError(f"{name} must retain {source.dtype} {source.shape}")
        if fields[name] == "weight" and np.any(value == -128):
            raise ValueError(f"{name} exceeds the deployed symmetric INT8 range")
        delta_count = int(np.count_nonzero(source != value))
        if delta_count:
            arrays[name] = value
            changed[name] = delta_count
    if not changed and not allow_unchanged:
        raise ValueError("Checkpoint has no effective integer parameter changes")
    return arrays, changed


def write_calibration_golden(base_dir, canonical_dir, canonical_manifest):
    """Regenerate the frozen calibration inputs' labels and all 69 checkpoints."""
    stock = load_bundle(base_dir / "golden")
    stock_meta = stock.manifest["metadata"]
    arrays = tensor_arrays(stock)
    inputs = arrays[stock_meta["input_tensor"]]
    logits, captures = CausalGraphReference(canonical_dir).run(inputs)
    arrays[stock_meta["logits_tensor"]] = logits
    arrays[stock_meta["predictions_tensor"]] = logits.argmax(1).astype("<i8")
    for capture in stock_meta["node_captures"]:
        arrays[capture["tensor"]] = captures[capture["node"]]
    metadata = deepcopy(stock_meta)
    metadata.update(canonical_bundle_sha256=canonical_manifest["bundle_sha256"],
                    canonical_manifest_sha256=sha(canonical_dir / "manifest.json"))
    golden_dir = canonical_dir / "golden"
    write_bundle(golden_dir, arrays, metadata)
    return load_bundle(golden_dir)


def compile_candidate(canonical_dir, golden, output_dir, *, image_ids=QUIET_RTL_IMAGE_IDS):
    bundle = load_bundle(canonical_dir)
    ir = lower_kws_w8a8.lower_bundle(bundle)
    control = read_json(ROOT / "model/v1/specs/kws_nfu69.json")
    geometry = ("cin", "cout", "hin", "hout", "width", "expected_output_count",
                "kernel_h", "kernel_w", "stride_h", "stride_w", "dilation_log2")
    for descriptor, item in zip(control["descriptors"], ir["descriptors"], strict=True):
        shape = item["abi_shape_projection"]
        descriptor.update({key: shape[key] for key in geometry if key in shape})
        if "pad_mode" in shape:
            descriptor["pad"] = shape["pad_mode"]
    control_path = output_dir / "control_schedule.json"
    lowering_path = output_dir / "lowering.json"
    write_json(control_path, control)
    lowering_path.write_bytes(lower_kws_w8a8.canonical_json_bytes(ir))
    program = compile_kws_w8a8.compile_program(
        canonical_bundle=bundle, lowering_ir=ir, baseline_spec=control_path,
        golden_bundle=golden, model_id=image_ids[0], program_id=image_ids[1],
    )
    image, sidecar, _ = compile_kws_w8a8.write_outputs(program, output_dir / "image")
    schedule = compile_schedule(canonical_dir, image, sidecar, lowering_path, profile=CAUSAL_PROFILE)
    return image, sidecar, schedule


class CandidateSilenceEvaluator(SilenceStreamEvaluator):
    """Reuse integer inference while keeping VB31 baseline authentication intact."""

    def __init__(self, output_dir, *, expected_image_sha256=None):
        output_dir = Path(output_dir)
        receipt = read_json(output_dir / "candidate.json")
        if receipt["status"] != "PASS":
            raise ValueError("Candidate export did not pass")
        scope = receipt.get("asset_scope")
        ids_by_scope = {None: QUIET_RTL_IMAGE_IDS, SOFTWARE_SCOPE: QUIET_SOFTWARE_IMAGE_IDS,
                        "rtl-220": QUIET_220_IMAGE_IDS, "rtl-e24": QUIET_E24_IMAGE_IDS}
        if scope not in ids_by_scope:
            raise ValueError("Unrecognized quiet candidate scope")
        if expected_image_sha256 is not None and receipt["binding"]["image_sha256"] != expected_image_sha256:
            raise ValueError("Candidate receipt differs from requested image")
        software_only = scope == SOFTWARE_SCOPE
        self._open_candidate(output_dir, receipt["binding"],
                             image_ids=ids_by_scope[scope])
        self.template = read_json(output_dir / "stream/quiet_template/manifest.json")
        if self.template != receipt["template"] or self.template["binding"] != self.binding:
            raise ValueError("Template is not bound to the candidate export")
        if self.template["fe_manifest_sha256"] != sha(DEFAULT_TABLES / "manifest.json"):
            raise ValueError("Template uses another frontend")
        template_files = {"snapshot.npz", "state32.mem", "gap32.mem", "next_base13.mem"}
        if software_only:
            feature = np.asarray(self.template["fe_quiet_feature"])
            if (feature.shape != (40,) or feature.dtype.kind != "i" or
                    np.any((feature < -128) | (feature > 127)) or
                    self.template["feature_codes_sha256"] !=
                    hashlib.sha256(feature.astype(np.int8).tobytes()).hexdigest()):
                raise ValueError("Invalid software template feature codes")
            feature_file = receipt.get("quiet_feature_file_sha256")
            if feature_file is not None and sha(output_dir / "quiet_feature.npy") != feature_file:
                raise ValueError("Quiet feature checkpoint differs from its receipt")
        else:
            template_files.add("kws_quiet_template.svh")
        if set(self.template["files_sha256"]) != template_files or any(
                sha(output_dir / "stream/quiet_template" / name) != digest
                for name, digest in self.template["files_sha256"].items()):
            raise ValueError("Template payload differs from its receipt")

    def _open_candidate(self, output_dir, expected, *, image_ids=QUIET_RTL_IMAGE_IDS):
        bundle = output_dir / "canonical"
        FastCausalReference.__init__(self, bundle)
        self.image_bytes = (output_dir / "image/model_image.bin").read_bytes()
        self.manifest_bytes = (output_dir / "image/manifest.json").read_bytes()
        self.schedule = read_json(output_dir / "stream/stream_schedule.json")
        self.software_only = image_ids == QUIET_SOFTWARE_IMAGE_IDS
        packed = self.new_packed()
        source = self.schedule["source"]
        if ((source["model_id"], source["program_id"]) != image_ids or
                (packed.program.model_id, packed.program.program_id) != image_ids):
            raise ValueError("Candidate image IDs differ from the declared scope")
        if self.schedule["profile"] != CAUSAL_PROFILE or any(t["lag"] for t in self.schedule["tensors"]):
            raise ValueError("Candidate must retain the causal zero-lag schedule")
        if (self.bundle.manifest["bundle_sha256"] != source["canonical_bundle_sha256"] or
                sha(bundle / "manifest.json") != source["canonical_manifest_sha256"]):
            raise ValueError("Candidate canonical graph differs from the packed image")
        self.window = packed.model["window_frames"]
        self.context = packed.model["first_full_context_input_frame"]
        self.binding = dict(image_sha256=hashlib.sha256(self.image_bytes).hexdigest(),
                            image_manifest_sha256=hashlib.sha256(self.manifest_bytes).hexdigest(),
                            canonical_bundle_sha256=self.bundle.manifest["bundle_sha256"],
                            canonical_manifest_sha256=source["canonical_manifest_sha256"],
                            schedule_sha256=self.schedule["schedule_sha256"],
                            model_id=source["model_id"], program_id=source["program_id"])
        if expected is not None and self.binding != expected:
            raise ValueError("Candidate asset binding changed")

    def new_packed(self):
        return PackedStream(self.image_bytes, self.manifest_bytes, self.schedule,
                            allow_software_only=self.software_only)


def open_deployed_quiet(output_dir):
    return CandidateSilenceEvaluator(output_dir, expected_image_sha256=DEPLOYED_QUIET_SHA256)


def check_finite_checkpoints(model, golden):
    """Check the packed image's 69 finite operators on every frozen input."""
    program = model.new_packed().program
    arrays = tensor_arrays(golden)
    metadata = golden.manifest["metadata"]
    inputs = arrays[metadata["input_tensor"]]
    captures = metadata["node_captures"]
    values = 0
    for sample, frame in enumerate(inputs):
        result = program.run(frame[None], capture_tensors=True)
        if result.pre_lut_tensors or len(result.descriptor_outputs) != 69:
            raise AssertionError("Unexpected operator captures for the causal quiet model")
        for actual, node in zip(result.descriptor_outputs, captures, strict=True):
            expected = arrays[node["tensor"]][sample:sample + 1]
            np.testing.assert_array_equal(actual, expected, err_msg=f"sample={sample} node={node['node']}")
            values += actual.size
    return dict(status="PASS", samples=len(inputs), nodes=len(captures),
                comparisons=len(inputs)*len(captures), compared_values=values, differences=0)


def evaluate_finite(candidate_dir, cache_path, index_path, output_dir, *, split="validation", baseline_dir=None):
    """Compare frozen and candidate ABI2 top-1 with the authenticated FE cache."""
    from tools.evaluate_kws_fixed_fe import metrics
    from tools.kws_v3_model import cache

    inputs, labels, metadata = cache(cache_path, index_path)
    if metadata["split"] != split or inputs.dtype != np.int8:
        raise ValueError("Fixed FE cache dtype or requested evaluation split mismatch")
    if len(inputs) != len(metadata["samples"]):
        raise ValueError("Fixed FE sample inventory mismatch")
    for index, (frame, row) in enumerate(zip(inputs, metadata["samples"], strict=True)):
        if row["index"] != index or row["input_A8_sha256"] != hashlib.sha256(frame.tobytes()).hexdigest():
            raise ValueError(f"Fixed FE sample {index} differs from its receipt")
    baseline = open_deployed_quiet(baseline_dir) if baseline_dir is not None else SilenceStreamEvaluator()
    models = dict(baseline=baseline, candidate=CandidateSilenceEvaluator(candidate_dir))
    output_dir.mkdir(parents=True, exist_ok=False)
    report = dict(status="STARTED", comparison="finite 101-frame classification",
                  split=split, samples=len(inputs), cache_sha256=sha(cache_path),
                  index_sha256=sha(index_path), binding={key: model.binding for key, model in models.items()})
    write_json(output_dir / "report.json", report)
    try:
        logits = {}
        for key, model in models.items():
            scale = model.bundle.manifest["metadata"]["model"]["input"]["scale"]
            if scale != metadata["input_scale"]:
                raise ValueError("Fixed FE input scale differs from the calibrated model")
            logits[key] = np.concatenate([model.run(inputs[n:n+16])[0] for n in range(0, len(inputs), 16)])
        correct = {key: output.argmax(1) == labels for key, output in logits.items()}
        np.savez_compressed(output_dir / "logits.npz", labels=labels, **logits)
        report.update(status="PASS",
                      quality={key: metrics(labels, output.argmax(1)) for key, output in logits.items()},
                      original_correct_candidate_wrong=int(np.count_nonzero(correct["baseline"] & ~correct["candidate"])),
                      original_wrong_candidate_correct=int(np.count_nonzero(~correct["baseline"] & correct["candidate"])),
                      logits_sha256=sha(output_dir / "logits.npz"))
    except Exception as error:
        report.update(status="FAIL", error=repr(error))
        raise
    finally:
        write_json(output_dir / "report.json", report)
    return report


def rom_function(name, values, width):
    lines = [f"function automatic logic [{width-1}:0] {name}(input integer index);",
             "  case (index)"]
    lines.extend(f"    {index}: {name} = {width}'h{int(value):x};"
                 for index, value in enumerate(values))
    lines.extend([f"    default: {name} = '0;", "  endcase", "endfunction", ""])
    return "\n".join(lines)


def write_template(out_dir, model, continuation, *, quiet_feature=None, rtl_rom=True):
    """Export state words in physical lane order and validate snapshot replay."""
    out_dir.mkdir(parents=True, exist_ok=False)
    original, loaded = model.new_packed(), model.new_packed()
    quiet = (extract(np.zeros(1600, np.int16))["features"][:, 0]
             if quiet_feature is None else quiet_feature)
    original.start()
    for _ in range(model.context + 1):
        original.push(quiet)
    snapshot = out_dir / "snapshot.npz"
    save_oracle_snapshot(original, snapshot)
    restore_oracle_snapshot(loaded, snapshot)
    row_bytes = original.storage.T.copy(order="C").tobytes()
    state_words = np.frombuffer(row_bytes, dtype="<u4")
    gap_words = original.sum.astype("<i4").view("<u4")
    next_frame = original.n
    next_base = np.asarray([t["base_entry"] + (latest+1) % t["depth"] *
                            t["frame_entries_per_bank"]
                            for t, latest in zip(original.tensors, original.latest, strict=True)], dtype="<u2")
    words = (("state32.mem", "quiet_template_state_word", state_words, 32),
             ("gap32.mem", "quiet_template_gap", gap_words, 32),
             ("next_base13.mem", "quiet_template_next_base", next_base, 13))
    svh = ["// Generated by tools/kws_quiet_candidate_export.py. Do not edit.",
           f"localparam logic [255:0] QUIET_TEMPLATE_IMAGE_SHA256 = 256'h{model.binding['image_sha256']};",
           f"localparam logic [255:0] QUIET_TEMPLATE_SCHEDULE_SHA256 = 256'h{model.binding['schedule_sha256']};",
           f"localparam int QUIET_TEMPLATE_NEXT_FRAME = {next_frame};",
           f"localparam int QUIET_TEMPLATE_STATE_WORDS = {len(state_words)};",
           f"localparam int QUIET_TEMPLATE_GAP_WORDS = {len(gap_words)};",
           f"localparam int QUIET_TEMPLATE_POINTERS = {len(next_base)};", ""]
    for filename, name, values, width in words:
        content = "".join(f"{int(value):0{(width+3)//4}x}\n" for value in values)
        path = out_dir / filename
        path.write_bytes(content.encode("ascii"))
        parsed = np.asarray([int(s, 16) for s in path.read_text(encoding="ascii").splitlines()])
        np.testing.assert_array_equal(parsed, values)
        if rtl_rom:
            svh.append(rom_function(name, values, width))
    if rtl_rom:
        (out_dir / "kws_quiet_template.svh").write_bytes("\n".join(svh).encode("ascii"))
    prefix = np.repeat(quiet[:, None], next_frame, axis=1)
    full = np.concatenate((prefix, continuation), axis=1)
    fast_logits, captures = model.sequence(full, capture=True)
    column_count = 0
    for index in range(continuation.shape[1]):
        one = original.push(continuation[:, index], capture=True)
        two = loaded.push(continuation[:, index], capture=True)
        if one.metadata() != two.metadata() or one.columns.keys() != two.columns.keys():
            raise AssertionError("Template continuation diverged at a frame boundary")
        np.testing.assert_array_equal(one.gap_sum, two.gap_sum, err_msg=f"GAP at source {index}")
        np.testing.assert_array_equal(two.logits, fast_logits[:, next_frame+index-(model.window-1)])
        for descriptor, column in one.columns.items():
            np.testing.assert_array_equal(column, two.columns[descriptor], err_msg=f"descriptor {descriptor}")
            name = model.nodes[descriptor]["name"]
            time = next_frame+index - (model.window-1 if descriptor >= 67 else 0)
            np.testing.assert_array_equal(two.columns[descriptor], captures[name][0, :, :, time],
                                          err_msg=f"continuous evaluator descriptor {descriptor}")
            column_count += 1
    for key in ("storage", "sum", "latest"):
        np.testing.assert_array_equal(getattr(original, key), getattr(loaded, key))
    for one_tags, two_tags in zip(original.tags, loaded.tags, strict=True):
        np.testing.assert_array_equal(one_tags, two_tags)
    files = {path.name: sha(path) for path in sorted(out_dir.iterdir())}
    report = dict(status="PASS", binding=model.binding, next_frame=next_frame,
                  fe_manifest_sha256=sha(DEFAULT_TABLES / "manifest.json"),
                  fe_quiet_feature=quiet.tolist(), state_bytes=state_words.nbytes,
                  gap_bytes=gap_words.nbytes, next_pointer_words=len(next_base),
                  state_word_layout="entry major, bank 0 bits 7:0 through bank 3 bits 31:24",
                  channels=len(gap_words), continuation_frames=continuation.shape[1],
                  compared_descriptor_columns=column_count, runtime_prefill_frames=0,
                  checks=["packed snapshot continuation", "independent all-hop integer columns", "MEM round trip"],
                  files_sha256=files)
    if not rtl_rom:
        report.update(feature_origin="zero-pcm FE" if quiet_feature is None else "learned A8 prefix",
                      feature_codes_sha256=hashlib.sha256(quiet.tobytes()).hexdigest())
    write_json(out_dir / "manifest.json", report)
    return report


def export_ungated_rtl_fixtures(output_dir, image, sidecar, canonical_dir):
    stream = output_dir / "stream"
    finite = build_fixture(image, sidecar, canonical_dir / "golden", 0)
    source = output_dir / "finite_rtl_fixture"
    publish_fixture(finite, source)
    kws_stream_assets.copy_model_banks(source, stream / "model", image, sidecar)
    kws_stream_fixture.main(["--bundle", str(canonical_dir), "--image", str(image), "--manifest",
                             str(sidecar), "--schedule", str(stream / "stream_schedule.json"),
                             "--out-dir", str(stream / "fixture"), "--session-frames", "360,173"])
    kws_stream_assets.export_columns(stream / "fixture")


def export_candidate(overrides_path, output_dir, *, rtl_fixtures=False, provenance=None,
                     baseline_dir=None, quiet_feature_path=None):
    software_only = baseline_dir is not None
    if (software_only and rtl_fixtures) or (quiet_feature_path is not None and not software_only):
        raise ValueError("Learned quiet templates are supported only in a software-only export")
    stock = open_deployed_quiet(baseline_dir) if software_only else SilenceStreamEvaluator()
    base_bundle_dir = Path(baseline_dir) / "canonical" if software_only else BUNDLE
    raw_feature = None
    quiet_feature = None
    if quiet_feature_path is not None:
        raw_feature = quiet_feature_path.read_bytes()
        quiet_feature = np.load(io.BytesIO(raw_feature), allow_pickle=False)
        if (not isinstance(quiet_feature, np.ndarray) or quiet_feature.dtype != np.int8 or
                quiet_feature.shape != (40,)):
            raise ValueError("Expected a single NPY signed A8 vector of shape (40,)")
    raw_overrides = overrides_path.read_bytes()
    with np.load(io.BytesIO(raw_overrides), allow_pickle=False) as saved:
        if len(set(saved.files)) != len(saved.files):
            raise ValueError("Duplicate tensor override")
        arrays, changed = apply_overrides(stock.bundle, {key: saved[key] for key in saved.files},
                                          allow_unchanged=quiet_feature is not None)
    if quiet_feature is not None and not changed and np.array_equal(quiet_feature, stock.template["fe_quiet_feature"]):
        raise ValueError("Neither the integer weights nor the quiet feature vector changed")
    output_dir.mkdir(parents=True, exist_ok=False)
    (output_dir / "tensor_overrides.npz").write_bytes(raw_overrides)
    receipt = dict(status="STARTED", baseline=stock.binding,
                   overrides_sha256=hashlib.sha256(raw_overrides).hexdigest(),
                   changed_elements=changed, provenance=provenance or {},
                   source_sha256={name: sha(ROOT / name) for name in (
                       "tools/kws_quiet_candidate_export.py", "tools/kws_silence_stream.py",
                       "tools/compile_kws_stream_schedule.py", "tools/kws_stream_reference.py",
                       "tools/compile_kws_w8a8.py", "tools/lower_kws_w8a8.py")})
    if software_only:
        receipt["asset_scope"] = SOFTWARE_SCOPE
        if raw_feature is not None:
            (output_dir / "quiet_feature.npy").write_bytes(raw_feature)
            receipt["quiet_feature_file_sha256"] = hashlib.sha256(raw_feature).hexdigest()
    path = output_dir / "candidate.json"
    write_json(path, receipt)
    try:
        canonical_dir = output_dir / "canonical"
        metadata = deepcopy(stock.bundle.manifest["metadata"])
        metadata["quiet_finetune"] = dict(baseline=stock.binding, overrides_sha256=receipt["overrides_sha256"],
                                          changed_elements=changed, fixed_quantization_scales=True,
                                          provenance=receipt["provenance"])
        canonical = write_bundle(canonical_dir, arrays, metadata, stock.bundle.manifest["graph"])
        golden = write_calibration_golden(base_bundle_dir, canonical_dir, canonical)
        image_ids = QUIET_SOFTWARE_IMAGE_IDS if software_only else QUIET_RTL_IMAGE_IDS
        image, sidecar, schedule = compile_candidate(canonical_dir, golden, output_dir, image_ids=image_ids)
        if (schedule["allocation"], schedule["tensors"], schedule["model"]) != (
                stock.schedule["allocation"], stock.schedule["tensors"], stock.schedule["model"]):
            raise ValueError("Fixed-scale tuning must keep the baseline stream layout and timing")
        if software_only:
            write_json(output_dir / "stream/stream_schedule.json", schedule)
        else:
            export_schedule(schedule, output_dir / "stream")
        candidate = CandidateSilenceEvaluator.__new__(CandidateSilenceEvaluator)
        candidate._open_candidate(output_dir, None, image_ids=image_ids)
        finite = check_finite_checkpoints(candidate, golden)
        continuation, source = kws_stream_fixture.golden_features(canonical_dir, 100)
        template = write_template(output_dir / "stream/quiet_template", candidate, continuation,
                                  quiet_feature=quiet_feature, rtl_rom=not software_only)
        if rtl_fixtures:
            export_ungated_rtl_fixtures(output_dir, image, sidecar, canonical_dir)
        receipt.update(status="PASS", binding=candidate.binding, template=template, finite=finite,
                       continuation_source=source, ungated_rtl_fixtures=rtl_fixtures,
                       selected_quality_validated=False)
    except Exception as error:
        receipt.update(status="FAIL", error=repr(error))
        raise
    finally:
        write_json(path, receipt)
    return receipt


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    export = sub.add_parser("export")
    export.add_argument("--overrides", type=Path, required=True)
    export.add_argument("--out-dir", type=Path, required=True)
    export.add_argument("--rtl-fixtures", action="store_true")
    export.add_argument("--provenance", type=Path)
    export.add_argument("--threads", type=int, default=2)
    software = sub.add_parser("export-software")
    software.add_argument("--baseline", type=Path, required=True)
    software.add_argument("--overrides", type=Path, required=True)
    software.add_argument("--quiet-feature", type=Path)
    software.add_argument("--out-dir", type=Path, required=True)
    software.add_argument("--provenance", type=Path)
    software.add_argument("--threads", type=int, default=2)
    finite = sub.add_parser("evaluate-finite")
    finite.add_argument("--candidate", type=Path, required=True)
    finite.add_argument("--cache", type=Path, required=True)
    finite.add_argument("--index", type=Path, required=True)
    finite.add_argument("--out-dir", type=Path, required=True)
    finite.add_argument("--split", choices=("validation", "official_test"), default="validation")
    finite.add_argument("--baseline", type=Path)
    finite.add_argument("--threads", type=int, default=2)
    args = parser.parse_args(argv)
    torch.set_num_threads(args.threads)
    if args.command == "evaluate-finite":
        receipt = evaluate_finite(args.candidate, args.cache, args.index, args.out_dir,
                                  split=args.split, baseline_dir=args.baseline)
        print(f"PASS finite {args.split} out={args.out_dir}", flush=True)
        return 0
    provenance = read_json(args.provenance) if args.provenance else None
    if args.command == "export-software":
        receipt = export_candidate(args.overrides, args.out_dir, provenance=provenance,
                                   baseline_dir=args.baseline, quiet_feature_path=args.quiet_feature)
    else:
        receipt = export_candidate(args.overrides, args.out_dir, rtl_fixtures=args.rtl_fixtures,
                                   provenance=provenance)
    identity = "VQ02/PQ02 software" if args.command == "export-software" else "VQ01/PQ01"
    print(f"PASS {identity} image={receipt['binding']['image_sha256']} out={args.out_dir}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
