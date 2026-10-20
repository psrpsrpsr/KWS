"""Export full seed0 causal weights into the hardware A8 arithmetic contract.

This is an explicitly UNQUALIFIED characterization profile. Source Q/DQ scales
are reused only where an equivalent boundary exists. Newly introduced pre-LUT,
pointwise and logits boundaries use conservative analytical bounds, never the
test examples. Training-data calibration and full accuracy remain separate gates.
"""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import struct
import sys

import numpy as np

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from tools.kws_causal_graph_reference import CausalGraphReference
from tools.w8a8_bundle_reader import load_bundle

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_SOURCE = ROOT / "algorithm/causal_review_1019"
PROFILE = "full_causal_v1"
STATUS = "characterization_not_accuracy_qualified"
NUMERIC_VERSION = "bcresnet_w8a8_fpga_asic_v1"


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def coefficients(ratios):
    """INT32 multiplier/shift approximation with at most 30 magnitude bits."""
    ratios = np.asarray(ratios, dtype=np.float64)
    if not np.all(np.isfinite(ratios)):
        raise ValueError("Nonfinite coefficient")
    shifts = np.minimum(
        30, np.floor(np.log2(((1 << 30) - 1) / np.maximum(np.abs(ratios), 1e-30)))
    ).astype(np.int32)
    if np.any(shifts < 0):
        raise OverflowError("Ratio cannot be encoded as signed INT32 multiplier")
    multipliers = np.rint(ratios * np.exp2(shifts)).astype(np.int64)
    if np.any(np.abs(multipliers) >= (1 << 30)):
        raise OverflowError("Multiplier exceeds chosen signed range")
    return multipliers.astype("<i4"), shifts.astype("<i4")


def write_bundle(directory, arrays, metadata, graph=None):
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    if any(directory.iterdir()):
        raise FileExistsError(f"Refusing to overwrite bundle {directory}")
    entries, digest = [], hashlib.sha256()
    for index, name in enumerate(sorted(arrays)):
        array = np.asarray(arrays[name])
        dtype = array.dtype.str
        if dtype not in ("|i1", "<i4", "<i8", "<f8"):
            raise ValueError(f"Unsupported payload dtype {dtype}: {name}")
        payload = array.tobytes(order="C")
        filename = f"{index:04d}_{name}.bin"
        (directory / filename).write_bytes(payload)
        entries.append(dict(name=name, file=filename, dtype=dtype, shape=list(array.shape),
                            nbytes=len(payload), sha256=hashlib.sha256(payload).hexdigest()))
        encoded = name.encode("utf-8")
        digest.update(struct.pack("<I", len(encoded)) + encoded + struct.pack("<Q", len(payload)) + payload)
    manifest = dict(format="hw_qat_integer_bundle", version=1, endianness="little",
                    bundle_sha256=digest.hexdigest(), metadata=metadata, tensors=entries)
    if graph is not None:
        manifest["graph"] = graph
    raw = (json.dumps(manifest, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n").encode("utf-8")
    (directory / "manifest.json").write_bytes(raw)
    (directory / "manifest.sha256").write_text(hashlib.sha256(raw).hexdigest() + "  manifest.json\n", encoding="ascii")
    load_bundle(directory)
    return manifest


class GraphBuilder:
    def __init__(self, state, quant, source_network, calibration=None):
        self.state = {k: v.detach().cpu().double().numpy() for k, v in state.items()}
        self.quant = quant
        self.ops = source_network["ops"]
        self.scales = quant["activation_scales"]
        self.arrays, self.nodes, self.outputs, self.ledger = {}, [], {}, []
        self.calibration = calibration
        self.input_scale = float(calibration["input_scale"] if calibration else self.scales["cnn_head.0:in"])
        self.outputs["input"] = (self.input_scale, "graph.nodes.0.spec.input_quant.scale")
        self.arrays[self.outputs["input"][1]] = np.asarray(self.input_scale, dtype="<f8")

    def output_scale(self, name, fallback, provenance):
        if self.calibration is None:
            return fallback, provenance
        scale = self.calibration["activation_scales"][name]
        return float(scale), "GSC_v1_train_fixed_FE:histogram_MSE:" + name

    def tensor(self, prefix, field, value, dtype):
        name = f"{prefix}.{field}"
        self.arrays[name] = np.asarray(value, dtype=dtype)
        return {"tensor": name}

    def quant_spec(self, scale_name, *, weight=False):
        return dict(type="TensorQuantParams", axis=0 if weight else None,
                    qmin=-127 if weight else -128, qmax=127, zero_point=0,
                    scale={"tensor": scale_name})

    def requant(self, prefix, ratios, axis):
        m, s = coefficients(ratios)
        return dict(type="RequantParams", axis=axis,
                    multiplier=self.tensor(prefix, "multiplier", m, "<i4"),
                    shift=self.tensor(prefix, "shift", s, "<i4"))

    def begin(self, name, inputs, scale, provenance):
        prefix = f"graph.nodes.{len(self.nodes)}.spec"
        scale = float(scale)
        if not math.isfinite(scale) or scale <= 0:
            raise ValueError(f"Invalid scale {name}")
        output_name = f"{prefix}.output_quant.scale"
        self.arrays[output_name] = np.asarray(scale, dtype="<f8")
        self.outputs[name] = (scale, output_name)
        self.ledger.append(dict(node=name, scale=scale, provenance=provenance))
        return prefix, self.quant_spec(output_name)

    def finish(self, name, op, inputs, spec):
        self.nodes.append(dict(type="IntegerNode", name=name, op=op, inputs=list(inputs), spec=spec))

    def bn(self, name, *, ssn=False):
        stem = name + (".ssnorm" if ssn else "")
        # The checked-in source uses torch.nn.BatchNorm2d default eps=1e-5.
        a = self.state[stem + ".weight"] / np.sqrt(self.state[stem + ".running_var"] + 1e-5)
        b = self.state[stem + ".bias"] - a * self.state[stem + ".running_mean"]
        return a, b

    def kernel(self, source, bn_name=None, input_scale=None):
        original = self.state[source + ".weight"]
        original_bias = self.state.get(source + ".bias", np.zeros(original.shape[0], np.float64))
        if bn_name:
            a, b = self.bn(bn_name)
            folded = original * a[:, None, None, None]
            scales = np.maximum(np.abs(folded).max((1, 2, 3)), 1e-12) / 127
            folded_bias = original_bias * a + b
            # A zero/near-zero BN gamma can leave a nonzero constant offset.
            # Keep it representable as INT32 bias instead of silently wrapping.
            scales = np.maximum(scales, np.abs(folded_bias) / (input_scale * ((1 << 30) - 1)))
            weights = np.clip(np.rint(folded / scales[:, None, None, None]), -127, 127).astype(np.int8)
            return weights, scales, folded_bias
        item = self.quant["weights"][source]
        weights = item["q"].detach().cpu().numpy().astype(np.int8)
        scales = item["scale"].detach().cpu().double().numpy()
        expected = np.maximum(np.abs(original).max((1, 2, 3)), 1e-12) / 127
        if not np.allclose(scales, expected, rtol=1e-6, atol=1e-12):
            raise ValueError(f"Q/DQ scale does not belong to checkpoint: {source}")
        if np.any(np.abs(weights * scales[:, None, None, None] - original) >
                  scales[:, None, None, None] * 0.501):
            raise ValueError(f"Q/DQ weights do not belong to checkpoint: {source}")
        return weights, scales, original_bias

    def conv(self, name, source, input_name, output_scale=None, *, bn_name=None,
             ssn_name=None, relu=False, provenance=None):
        input_scale, input_ref = self.outputs[input_name]
        weights, weight_scale, bias = self.kernel(source, bn_name, input_scale)
        if output_scale is None:
            bounds = 128 * input_scale * np.abs(weights.astype(np.int64)).sum((1, 2, 3)) * weight_scale + np.abs(bias)
            output_scale = max(float(np.max(bounds)) / 127, 1e-12)
            provenance = "analytical_bound_of_A8_input_and_quantized_kernel_not_data_calibrated"
        output_scale, provenance = self.output_scale(name, output_scale, provenance)
        prefix, output_quant = self.begin(name, [input_name], output_scale, provenance)
        geometry = self.ops[source]
        kh, kw = weights.shape[2:]
        padding = list(geometry["padding"])
        if geometry["causal"]:
            padding[1] = geometry["dilation"][1] * (kw - 1) // 2
        bias_q = np.rint(bias / (input_scale * weight_scale)).astype(np.int64)
        if np.any(bias_q < -(1 << 31)) or np.any(bias_q >= 1 << 31):
            raise OverflowError(f"Bias INT32 range: {source}")
        spec = dict(
            type="SSNConv2dSpec" if ssn_name else "Conv2dSpec",
            weight=self.tensor(prefix, "weight", weights, "|i1"),
            bias=self.tensor(prefix, "bias", bias_q, "<i4"),
            groups=geometry["groups"], stride=list(geometry["stride"]), padding=padding,
            dilation=list(geometry["dilation"]), relu=relu,
            input_quant=self.quant_spec(input_ref), output_quant=output_quant,
            weight_quant=self.quant_spec(f"{prefix}.weight_quant.scale", weight=True),
        )
        self.tensor(prefix, "weight_quant.scale", weight_scale, "<f8")
        if geometry["causal"]:
            spec["causal_w"] = True
        if ssn_name:
            a, b = self.bn(ssn_name, ssn=True)
            a, b = a.reshape(-1, 5), b.reshape(-1, 5)
            multipliers, shifts = coefficients(input_scale * weight_scale[:, None] * a / output_scale)
            offsets_float = np.rint(b / output_scale * np.exp2(shifts))
            if np.any(np.abs(offsets_float) >= (1 << 62)):
                raise OverflowError("SSN offset exceeds signed INT64 safety bound")
            spec.update(
                frequency_groups=5,
                multiplier=self.tensor(prefix, "multiplier", multipliers, "<i4"),
                shift=self.tensor(prefix, "shift", shifts, "<i4"),
                offset=self.tensor(prefix, "offset", offsets_float, "<i8"),
            )
        else:
            spec["requant"] = self.requant(f"{prefix}.requant", input_scale * weight_scale / output_scale, 1)
        self.finish(name, "ssn_conv2d" if ssn_name else "conv2d", [input_name], spec)
        return name

    def pool(self, name, source, kernel, stride, output_scale, provenance):
        output_scale, provenance = self.output_scale(name, output_scale, provenance)
        prefix, output = self.begin(name, [source], output_scale, provenance)
        input_scale, input_ref = self.outputs[source]
        divisor = math.prod(kernel)
        spec = dict(type="PoolSpec", input_quant=self.quant_spec(input_ref), output_quant=output,
                    kernel_size=list(kernel), stride=list(stride), padding=[0, 0], divisor_override=divisor,
                    requant=self.requant(f"{prefix}.requant", input_scale / output_scale / divisor, None))
        self.finish(name, "avg_pool2d", [source], spec)
        return name

    def silu(self, name, source, output_scale, provenance):
        output_scale, provenance = self.output_scale(name, output_scale, provenance)
        prefix, output = self.begin(name, [source], output_scale, provenance)
        input_scale, input_ref = self.outputs[source]
        x = np.arange(-128, 128, dtype=np.float64) * input_scale
        # A numerically stable sigmoid also supports wide analytical ranges.
        sigmoid = np.exp(-np.logaddexp(0.0, -x))
        table = np.clip(np.rint(x * sigmoid / output_scale), -128, 127).astype(np.int8)
        self.finish(name, "lut", [source], dict(type="LUTSpec", input_quant=self.quant_spec(input_ref),
                    output_quant=output, table=self.tensor(prefix, "table", table, "|i1")))
        return name

    def add(self, name, inputs, output_scale, provenance):
        output_scale, provenance = self.output_scale(name, output_scale, provenance)
        prefix, output = self.begin(name, inputs, output_scale, provenance)
        self.finish(name, "add", inputs, dict(
            type="AddSpec", relu=True, output_quant=output,
            input_quants=[self.quant_spec(self.outputs[i][1]) for i in inputs],
            requants=[self.requant(f"{prefix}.requants.{i}", self.outputs[x][0] / output_scale, None)
                      for i, x in enumerate(inputs)],
        ))
        return name

    def build(self):
        s = self.scales
        x = self.conv("head", "cnn_head.0", "input", s["BCBlocks.0.0:in"],
                      bn_name="cnn_head.1", relu=True, provenance="source_QDQ:BCBlocks.0.0:in")
        height = 20
        for stage, count in enumerate((2, 2, 4, 4)):
            for block in range(count):
                source, name = f"BCBlocks.{stage}.{block}", f"stages.{stage}.{block}"
                identity = x
                transition = block == 0
                spatial_index = 1 if transition else 0
                spatial_source = f"{source}.f2.{spatial_index}.block"
                if transition:
                    key = spatial_source + ".0:in"
                    x = self.conv(name + ".transition", source + ".f2.0.block.0", x, s[key],
                                  bn_name=source + ".f2.0.block.1", relu=True, provenance="source_QDQ:" + key)
                if stage in (1, 2) and block == 0:
                    height //= 2
                key = source + ".f2:out"
                aux = self.conv(name + ".spatial_ssn", spatial_source + ".0", x, s[key],
                                ssn_name=spatial_source + ".1", provenance="source_QDQ:" + key)
                temporal_source = source + ".f1.0.block"
                key = temporal_source + ".0:in"
                temporal = self.pool(name + ".frequency_pool", aux, (height, 1), (1, 1), s[key], "source_QDQ:" + key)
                temporal = self.conv(name + ".temporal", temporal_source + ".0", temporal, bn_name=temporal_source + ".1")
                key = source + ".f1.1:in"
                temporal = self.silu(name + ".silu", temporal, s[key], "source_QDQ:" + key)
                temporal = self.conv(name + ".pointwise", source + ".f1.1", temporal)
                key = source + ":out"
                x = self.add(name + ".residual", [temporal, aux] + ([] if transition else [identity]),
                             s[key], "source_QDQ:" + key)
        x = self.conv("classifier_depthwise", "classifier.0", x, s["classifier.1:in"],
                      provenance="source_QDQ:classifier.1:in")
        x = self.conv("classifier_project", "classifier.1", x, s["classifier.3:out"],
                      bn_name="classifier.2", relu=True, provenance="source_QDQ:classifier.3:out")
        x = self.pool("classifier_pool", x, (1, 101), (1, 101), s["classifier.5:in"], "source_QDQ:classifier.5:in")
        self.conv("logits", "classifier.5", x)
        if len(self.nodes) != 81 or sum(n["spec"].get("causal_w", False) for n in self.nodes) != 14:
            raise ValueError("Full causal graph topology is not 81 nodes / 14 temporal convolutions")
        if self.calibration is not None and set(self.calibration["activation_scales"]) != set(self.outputs) - {"input"}:
            raise ValueError("Calibration must specify exactly all 81 ABI output boundaries")
        return dict(type="IntegerGraph", input_names=["input"], output_names=["logits"], nodes=self.nodes)


def export_bundle(source_root, out_dir, adaptation_path=None):
    import torch

    source_root, out_dir = Path(source_root), Path(out_dir)
    setup = source_root / "project/t/a/rtl/v1/research/bcresnet_setup"
    checkpoint = source_root / "runtime/runs/gscv2_causal_full_seed0/best.pth"
    quant_path = setup / "v2_full_mse_diagnosis/int8_weights_scales.pth"
    calibration_path = setup / "v2_full_mse_diagnosis/calibration.json"
    package = setup / "exports/v2_full_integer_seed0"
    source_network = json.loads((package / "network.json").read_text(encoding="utf-8"))
    if sha256(checkpoint) != source_network["source_checkpoint_sha256"]:
        raise ValueError("Source checkpoint SHA mismatch")
    if sha256(quant_path) != source_network["source_quantized_artifact_sha256"]:
        raise ValueError("Source Q/DQ payload SHA mismatch")
    if sha256(package / "tensors.npz") != source_network["tensor_sha256"]:
        raise ValueError("Source Q20 tensors SHA mismatch")
    cp = torch.load(checkpoint, map_location="cpu", weights_only=False)
    quant = torch.load(quant_path, map_location="cpu", weights_only=False)
    calibration = json.loads(calibration_path.read_text(encoding="utf-8"))
    if cp["config"]["causal_level"] != 5 or len(calibration["indices"]) != 960:
        raise ValueError("Expected frozen full causal seed0 / training960 provenance")
    if calibration["scales"] != quant["activation_scales"]:
        raise ValueError("Calibration scales disagree with frozen Q/DQ payload")
    if out_dir.exists() and any(out_dir.iterdir()):
        raise FileExistsError(f"Refusing to overwrite {out_dir}")
    adaptation = None
    if adaptation_path is not None:
        adaptation_path = Path(adaptation_path)
        adaptation = json.loads(adaptation_path.read_text(encoding="utf-8"))
        if (adaptation.get("format") != "kws_fixed_fe_v1_train_calibration" or
                adaptation.get("source_checkpoint_sha256") != sha256(checkpoint) or
                adaptation.get("split") != "calibration" or adaptation.get("uses_validation_for_scales") is not False):
            raise ValueError("Invalid or mismatched train-only FE-domain calibration")
        frontend_path = ROOT / adaptation["frontend"]["repo_relative_path"]
        if sha256(frontend_path / "manifest.json") != adaptation["frontend"]["manifest_sha256"]:
            raise ValueError("Calibrated frontend identity mismatch")
        frontend_manifest = json.loads((frontend_path / "manifest.json").read_text(encoding="utf-8"))
        scale_record = next(t for t in frontend_manifest["tensors"] if t["name"] == "metadata.network_input_scale")
        scale_raw = (frontend_path / scale_record["file"]).read_bytes()
        if hashlib.sha256(scale_raw).hexdigest() != scale_record["sha256"]:
            raise ValueError("Frontend scale payload hash mismatch")
        fixed_scale = float(np.frombuffer(scale_raw, dtype=scale_record["dtype"]).reshape(-1)[0])
        if adaptation["input_scale"] != fixed_scale:
            raise ValueError("Network input scale must exactly match unchanged fixed FE")
        cache_path = adaptation_path.parent / adaptation["feature_cache"]["path"]
        if sha256(cache_path) != adaptation["feature_cache"]["sha256"]:
            raise ValueError("Calibration feature cache hash mismatch")
        calibration_index = adaptation_path.parent / adaptation["index"]["path"]
        if sha256(calibration_index) != adaptation["index"]["sha256"]:
            raise ValueError("Calibration sample index hash mismatch")
    builder = GraphBuilder(cp["model"], quant, source_network, adaptation)
    graph = builder.build()
    paths = [checkpoint, quant_path, calibration_path, package / "network.json", package / "tensors.npz",
             package / "golden_io.npz", setup / "causal_bcresnet.py",
             source_root / "project/t/a/rtl/v1/research/qualcomm_bcresnet/bcresnet.py"]
    provenance = {p.relative_to(source_root).as_posix(): sha256(p) for p in paths}
    for split in ("train", "valid", "official_test"):
        path = source_root / f"runtime/data/indexes_v2_seed0/{split}.json"
        if sha256(path) != cp["config"]["data_index_sha256"][split]:
            raise ValueError(f"Frozen {split} index SHA mismatch")
        provenance[path.relative_to(source_root).as_posix()] = sha256(path)
    numeric = dict(version=NUMERIC_VERSION, activation="signed_int8_per_tensor_symmetric",
                   weight="signed_int8_per_output_channel_symmetric", bias_and_mac="signed_int32",
                   fixed_point_product="signed_int64", rounding="round_to_nearest_ties_to_even",
                   saturation="at_int8_operator_boundaries", tensor_layout="NCHW", zero_point=0, endianness="little")
    logits_scale = builder.outputs["logits"][0]
    status = STATUS if adaptation is None else "fixed_fe_v1_train_calibrated_not_accuracy_qualified"
    metadata = dict(
        temporal_profile=PROFILE, quantization_status=status, numeric_contract=numeric,
        bn_fold_bias_scale_floor="abs(folded_bias)/(input_scale*(2^30-1)); handles zero-gamma constants",
        source_provenance=provenance, calibration_indices=calibration["indices"],
        source_data_index_sha256=cp["config"]["data_index_sha256"], scale_ledger=builder.ledger,
        checkpoint=dict(path=checkpoint.relative_to(source_root).as_posix(), sha256=sha256(checkpoint), nbytes=checkpoint.stat().st_size),
        model=dict(
            num_classes=12,
            input=dict(name="input", dtype="int8", shape=[None, 1, 40, 101], qmin=-128, qmax=127,
                       zero_point=0, scale=builder.input_scale),
            output=dict(name="logits", dtype="int8", graph_shape=[None, 12, 1, 1], logical_shape=[None, 12],
                        qmin=-128, qmax=127, zero_point=0, scale=logits_scale, classification="argmax_int8_shared_scale"),
        ),
        graph_statistics=dict(input_count=1, output_count=1, node_count=81,
                              operation_counts=dict(Counter(n["op"] for n in graph["nodes"]))),
        limitations=["Not calibrated at the newly introduced ABI A8 boundaries",
                     "No full GSC v2 accuracy measurement; source Q20 accuracy does not apply",
                     "8 official-test inputs used only for deterministic oracle captures, never scale selection",
                     "FE/PCM equivalence remains unqualified"],
    )
    if adaptation is not None:
        metadata.update(
            domain_adaptation=dict(
                dataset="GSC v1", method="frozen_checkpoint_fixed_FE_train_histogram_MSE",
                calibration_sha256=sha256(adaptation_path), calibration=adaptation,
                source_checkpoint_updated=False, fixed_FE_parameters_updated=False),
            calibration_indices=list(range(adaptation["sample_count"])),
            limitations=["New GSC v1 fixed-FE calibration, not reproduced GSC v2/Q20 accuracy",
                         "No checkpoint training or BN-statistics update",
                         "Recognition and continuous detection acceptance require separate evaluation",
                         "Golden inputs come from train calibration only; not accuracy evidence"],
        )
    canonical = write_bundle(out_dir, builder.arrays, metadata, graph)
    source_golden = None
    if adaptation is None:
        source_golden = np.load(package / "golden_io.npz", allow_pickle=False)
        inputs = source_golden["input_int8"].copy()
        test_index = json.loads((source_root / "runtime/data/indexes_v2_seed0/official_test.json").read_text())
        samples = test_index["samples"][:inputs.shape[0]]
        labels = np.array([x["label"] for x in samples], dtype="<i8")
    else:
        with np.load(cache_path, allow_pickle=False) as cache:
            all_labels = cache["labels"]
            selected = [int(np.flatnonzero(all_labels == label)[0]) for label in range(12)]
            inputs = cache["input_int8"][selected].copy()
            labels = all_labels[selected].astype("<i8")
        indexed_samples = json.loads(calibration_index.read_text(encoding="utf-8"))["samples"]
        samples = [dict(calibration_index=i, **indexed_samples[i]) for i in selected]
    logits, captures = CausalGraphReference(out_dir).run(inputs)
    arrays = dict(input=inputs, logits=logits, labels=labels, predictions=logits.argmax(1).astype("<i8"))
    capture_records = []
    for index, node in enumerate(graph["nodes"]):
        name = node["name"]
        tensor_name = f"node.{index:03d}.{name}"
        arrays[tensor_name] = captures[name]
        capture_records.append(dict(index=index, node=name, op=node["op"],
                                    tensor=tensor_name, shape=list(captures[name].shape)))
    golden_metadata = dict(
        format="bcresnet_integer_golden_v1", numeric_contract_version=NUMERIC_VERSION,
        temporal_profile=PROFILE, quantization_status=status, canonical_bundle_sha256=canonical["bundle_sha256"],
        canonical_manifest_sha256=sha256(out_dir / "manifest.json"), source_provenance=provenance,
        num_samples=len(inputs), node_capture_count=81, node_captures=capture_records,
        input_tensor="input", logits_tensor="logits", predictions_tensor="predictions", labels_tensor="labels",
        samples=[dict(index=i, **row) for i, row in enumerate(samples)],
        purpose="Deterministic numerical characterization; not a statistical accuracy evaluation",
    )
    write_bundle(out_dir / "golden", arrays, golden_metadata)
    report = dict(
        status="CHARACTERIZATION_EXPORTED" if adaptation is None else "FIXED_FE_V1_CALIBRATED_EXPORTED",
        temporal_profile=PROFILE, quantization_status=status,
        accuracy_gate=("NOT_PASSED_MISSING_GSC_V2_DATA_AND_ABI_BOUNDARY_CALIBRATION" if adaptation is None
                       else "NOT_PASSED_PENDING_INDEPENDENT_GSC_V1_EVALUATION"),
        source_provenance=provenance, graph_nodes=81, causal_convolutions=14,
        capture_count=81, sample_count=len(inputs), captured_A8_values=sum(x.size for x in captures.values()),
        pre_lut_capture_count=12, scale_selection_uses_golden_inputs=adaptation is not None,
        source_q20_argmax=source_golden["output_logits_q20"].argmax(1).tolist() if adaptation is None else None,
        abi_argmax=logits.argmax(1).tolist(), labels=labels.tolist(),
        canonical_manifest_sha256=sha256(out_dir / "manifest.json"),
        golden_manifest_sha256=sha256(out_dir / "golden/manifest.json"),
        environment=dict(python=sys.version, numpy=np.__version__, torch=torch.__version__),
    )
    (out_dir / "characterization_report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", type=Path, default=DEFAULT_SOURCE)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--calibration", type=Path, help="Explicit GSC v1 fixed-FE train-only calibration JSON")
    args = parser.parse_args()
    report = export_bundle(args.source_root, args.out_dir, args.calibration)
    print(json.dumps({k: v for k, v in report.items() if k != "source_provenance"}, indent=2))


if __name__ == "__main__":
    main()
