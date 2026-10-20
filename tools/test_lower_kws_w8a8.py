#!/usr/bin/env python3
"""Unit and local-artifact smoke tests for 81->69 W8A8 lowering."""

from __future__ import annotations

from contextlib import redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import shutil
import struct
from types import MappingProxyType
import unittest
import uuid

try:
    import lower_kws_w8a8 as lowering
    import w8a8_bundle_reader as reader
except ModuleNotFoundError:  # Support ``python -m unittest tools.test_...``.
    from tools import lower_kws_w8a8 as lowering
    from tools import w8a8_bundle_reader as reader


ROOT = Path(__file__).resolve().parents[1]
REAL_BUNDLE_ROOT = Path(
    r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\artifacts\bcresnet_w8a8_v1"
)
BASELINE_SPEC = ROOT / "model" / "v1" / "specs" / "kws_nfu69.json"

BLOCK_CHANNELS = {0: 8, 1: 8, 2: 12, 3: 12, 4: 16, 5: 16, 6: 16, 7: 16,
                  8: 20, 9: 20, 10: 20, 11: 20}
BLOCK_STRIDES = {0: 1, 2: 2, 4: 2, 8: 1}
BLOCK_DILATIONS = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 4,
                   8: 8, 9: 8, 10: 8, 11: 8}


def _conv_output(
    shape: tuple[int, int, int],
    weight_shape: tuple[int, int, int, int],
    stride: tuple[int, int],
    padding: tuple[int, int],
    dilation: tuple[int, int],
) -> tuple[int, int, int]:
    _, hin, win = shape
    cout, _, kh, kw = weight_shape
    hout = (hin + 2 * padding[0] - dilation[0] * (kh - 1) - 1) // stride[0] + 1
    wout = (win + 2 * padding[1] - dilation[1] * (kw - 1) - 1) // stride[1] + 1
    return cout, hout, wout


def make_synthetic_bundle() -> reader.LoadedBundle:
    """Build a payload-free but structurally complete canonical graph object."""

    records: dict[str, reader.TensorRecord] = {}
    payloads: dict[str, bytes] = {}

    def add_record(name: str, dtype: str, shape: tuple[int, ...]) -> None:
        count = 1
        for dimension in shape:
            count *= dimension
        if dtype in ("|i1", "<i1"):
            data = bytes(count)
        elif dtype == "<i4":
            data = struct.pack(f"<{count}i", *([0] * count))
        elif dtype == "<i8":
            data = struct.pack(f"<{count}q", *([0] * count))
        elif dtype == "<f8":
            data = struct.pack(f"<{count}d", *([1.0] * count))
        else:  # pragma: no cover
            raise AssertionError(dtype)
        payloads[name] = data
        records[name] = reader.TensorRecord(
            name=name,
            file=f"{name.replace('.', '_')}.bin",
            dtype=dtype,
            shape=shape,
            nbytes=len(data),
            sha256=hashlib.sha256(data).hexdigest(),
            path=Path(name),
        )

    def tensor_quant(
        scale_name: str, *, axis: int | None, qmin: int, qmax: int
    ) -> dict[str, object]:
        return {
            "type": "TensorQuantParams",
            "axis": axis,
            "qmin": qmin,
            "qmax": qmax,
            "zero_point": 0,
            "scale": {"tensor": scale_name},
        }

    def requant(prefix: str, *, axis: int | None, shape: tuple[int, ...]) -> dict[str, object]:
        multiplier_name = f"{prefix}.multiplier"
        shift_name = f"{prefix}.shift"
        add_record(multiplier_name, "<i4", shape)
        add_record(shift_name, "<i4", shape)
        return {
            "type": "RequantParams",
            "axis": axis,
            "multiplier": {"tensor": multiplier_name},
            "shift": {"tensor": shift_name},
        }

    shapes: dict[str, tuple[int, int, int]] = {"input": (1, 40, 101)}
    output_scales: dict[str, str | None] = {"input": None}
    nodes: list[dict[str, object]] = []
    for index, expected in enumerate(lowering.EXPECTED_GRAPH_LAYOUT):
        name = expected["name"]
        op = expected["op"]
        role = expected["role"]
        inputs = list(expected["inputs"])
        input_shapes = [shapes[item] for item in inputs]
        input_scale_names = [output_scales[item] for item in inputs]
        output_scale_name = f"graph.nodes.{index}.spec.output_quant.scale"
        add_record(output_scale_name, "<f8", ())
        output_quant = tensor_quant(output_scale_name, axis=None, qmin=-128, qmax=127)
        spec: dict[str, object]
        if op in ("conv2d", "ssn_conv2d"):
            cin = input_shapes[0][0]
            if role == "head":
                cout, kernel, stride, padding, dilation, groups, relu = (
                    16, (5, 5), (2, 1), (2, 2), (1, 1), 1, True
                )
            elif role == "transition":
                cout = BLOCK_CHANNELS[expected["global_block"]]
                kernel, stride, padding, dilation, groups, relu = (
                    (1, 1), (1, 1), (0, 0), (1, 1), 1, True
                )
            elif role == "spatial_ssn":
                cout = cin
                stride_h = BLOCK_STRIDES.get(expected["global_block"], 1)
                kernel, stride, padding, dilation, groups, relu = (
                    (3, 1), (stride_h, 1), (1, 0), (1, 1), cin, False
                )
            elif role == "temporal":
                cout = cin
                temporal_dilation = BLOCK_DILATIONS[expected["global_block"]]
                kernel, stride, padding, dilation, groups, relu = (
                    (1, 3), (1, 1), (0, temporal_dilation),
                    (1, temporal_dilation), cin, False
                )
            elif role == "pointwise":
                cout = cin
                kernel, stride, padding, dilation, groups, relu = (
                    (1, 1), (1, 1), (0, 0), (1, 1), 1, False
                )
            elif role == "classifier_depthwise":
                cout = cin
                kernel, stride, padding, dilation, groups, relu = (
                    (5, 5), (1, 1), (0, 2), (1, 1), cin, False
                )
            elif role == "classifier_project":
                cout = 32
                kernel, stride, padding, dilation, groups, relu = (
                    (1, 1), (1, 1), (0, 0), (1, 1), 1, True
                )
            elif role == "logits":
                cout = 12
                kernel, stride, padding, dilation, groups, relu = (
                    (1, 1), (1, 1), (0, 0), (1, 1), 1, False
                )
            else:  # pragma: no cover - the frozen graph exhausts these roles.
                raise AssertionError(role)
            weight_shape = (cout, cin // groups, kernel[0], kernel[1])
            weight_name = f"graph.nodes.{index}.spec.weight"
            bias_name = f"graph.nodes.{index}.spec.bias"
            add_record(weight_name, "|i1", weight_shape)
            add_record(bias_name, "<i4", (cout,))
            if inputs[0] == "input":
                input_scale_name = f"graph.nodes.{index}.spec.input_quant.scale"
                add_record(input_scale_name, "<f8", ())
            else:
                input_scale_name = input_scale_names[0]
            assert input_scale_name is not None
            weight_scale_name = f"graph.nodes.{index}.spec.weight_quant.scale"
            add_record(weight_scale_name, "<f8", (cout,))
            spec = {
                "type": "SSNConv2dSpec" if op == "ssn_conv2d" else "Conv2dSpec",
                "weight": {"tensor": weight_name},
                "bias": {"tensor": bias_name},
                "groups": groups,
                "stride": list(stride),
                "padding": list(padding),
                "dilation": list(dilation),
                "relu": relu,
                "input_quant": tensor_quant(input_scale_name, axis=None, qmin=-128, qmax=127),
                "output_quant": output_quant,
                "weight_quant": tensor_quant(
                    weight_scale_name, axis=0, qmin=-127, qmax=127
                ),
            }
            if op == "ssn_conv2d":
                spec["frequency_groups"] = 5
                for field, dtype in (("multiplier", "<i4"), ("offset", "<i8"), ("shift", "<i4")):
                    tensor_name = f"graph.nodes.{index}.spec.{field}"
                    add_record(tensor_name, dtype, (cout, 5))
                    spec[field] = {"tensor": tensor_name}
            else:
                spec["requant"] = requant(
                    f"graph.nodes.{index}.spec.requant", axis=1, shape=(cout,)
                )
            shapes[name] = _conv_output(input_shapes[0], weight_shape, stride, padding, dilation)
        elif op == "avg_pool2d":
            cin, hin, win = input_shapes[0]
            if role == "classifier_pool":
                kernel = (1, win)
                stride = (1, win)
            else:
                kernel = (hin, 1)
                stride = (1, 1)
            spec = {
                "type": "PoolSpec",
                "kernel_size": list(kernel),
                "stride": list(stride),
                "padding": [0, 0],
                "divisor_override": kernel[0] * kernel[1],
                "input_quant": tensor_quant(
                    input_scale_names[0], axis=None, qmin=-128, qmax=127
                ),
                "output_quant": output_quant,
                "requant": requant(
                    f"graph.nodes.{index}.spec.requant", axis=None, shape=()
                ),
            }
            shapes[name] = (
                cin,
                (hin - kernel[0]) // stride[0] + 1,
                (win - kernel[1]) // stride[1] + 1,
            )
        elif op == "lut":
            table_name = f"graph.nodes.{index}.spec.table"
            add_record(table_name, "|i1", (256,))
            spec = {
                "type": "LUTSpec",
                "table": {"tensor": table_name},
                "input_quant": tensor_quant(
                    input_scale_names[0], axis=None, qmin=-128, qmax=127
                ),
                "output_quant": output_quant,
            }
            shapes[name] = input_shapes[0]
        elif op == "add":
            input_quants = [
                tensor_quant(scale_name, axis=None, qmin=-128, qmax=127)
                for scale_name in input_scale_names
            ]
            requants = [
                requant(
                    f"graph.nodes.{index}.spec.requants.{branch_id}", axis=None, shape=()
                )
                for branch_id in range(len(inputs))
            ]
            spec = {
                "type": "AddSpec",
                "relu": True,
                "input_quants": input_quants,
                "output_quant": output_quant,
                "requants": requants,
            }
            shapes[name] = tuple(max(values) for values in zip(*input_shapes))  # type: ignore[assignment]
        else:  # pragma: no cover
            raise AssertionError(op)
        nodes.append(
            {"type": "IntegerNode", "name": name, "op": op, "inputs": inputs, "spec": spec}
        )
        output_scales[name] = output_scale_name

    manifest: dict[str, object] = {
        "format": reader.FORMAT_NAME,
        "version": reader.FORMAT_VERSION,
        "endianness": "little",
        "bundle_sha256": "a" * 64,
        "graph": {
            "type": "IntegerGraph",
            "input_names": ["input"],
            "output_names": ["logits"],
            "nodes": nodes,
        },
        "metadata": {
            "numeric_contract": {
                "activation": "signed_int8_per_tensor_symmetric",
                "weight": "signed_int8_per_output_channel_symmetric",
                "rounding": "round_to_nearest_ties_to_even",
                "saturation": "at_int8_operator_boundaries",
                "tensor_layout": "NCHW",
                "zero_point": 0,
            },
            "model": {
                "input": {
                    "name": "input", "shape": [None, 1, 40, 101], "dtype": "int8",
                    "qmin": -128, "qmax": 127, "zero_point": 0, "scale": 1.0,
                },
                "output": {
                    "name": "logits",
                    "graph_shape": [None, 12, 1, 1],
                    "dtype": "int8",
                    "qmin": -128,
                    "qmax": 127,
                    "zero_point": 0,
                    "scale": 1.0,
                },
            },
        },
        "tensors": [],
    }
    ordered_records = tuple(records[name] for name in sorted(records))
    return reader.LoadedBundle(
        root=Path("synthetic"),
        manifest=MappingProxyType(manifest),
        records=ordered_records,
        _payloads=MappingProxyType(payloads),
        _records_by_name=MappingProxyType({item.name: item for item in ordered_records}),
    )


class LoweringTests(unittest.TestCase):
    def setUp(self) -> None:
        self.bundle = make_synthetic_bundle()

    def test_full_causal_geometry_keeps_frequency_and_control_route(self) -> None:
        nodes = self.bundle.manifest["graph"]["nodes"]
        for node in nodes:
            if node["op"] in ("conv2d", "ssn_conv2d"):
                shape = self.bundle.record(node["spec"]["weight"]["tensor"]).shape
                if shape[3] > 1:
                    node["spec"]["causal_w"] = True
        ir = lowering.lower_bundle(self.bundle)
        causal = [d for d in ir["descriptors"]
                  if d["abi_shape_projection"].get("causal_w", False)]
        self.assertEqual([d["descriptor_index"] for d in causal],
                         [0, 4, 9, 15, 20, 26, 31, 36, 41, 47, 52, 57, 62, 65])
        for d in causal:
            a = d["operator_components"][0]["attributes"]
            self.assertEqual(a["padding_before"][1],
                             a["dilation"][1] * (a["kernel_size"][1] - 1))
            self.assertEqual(a["padding_after"][1], 0)
            self.assertEqual(d["abi_shape_projection"]["width"], 101)
        self.assertEqual(causal[0]["abi_shape_projection"]["pad_mode"], "SAME_ZERO")
        self.assertEqual(causal[-1]["abi_shape_projection"]["pad_mode"], "VALID_H_SAME_W")
        self.assertEqual(lowering.audit_v1_baseline(ir, BASELINE_SPEC)["status"], "PASS")

    def test_rejects_causal_flag_on_frequency_only_kernel(self) -> None:
        self.bundle.manifest["graph"]["nodes"][2]["spec"]["causal_w"] = True
        with self.assertRaisesRegex(lowering.LoweringError, "temporal K3/K5"):
            lowering.lower_bundle(self.bundle)

    def test_rejects_non_boolean_causal_flag(self) -> None:
        self.bundle.manifest["graph"]["nodes"][0]["spec"]["causal_w"] = 1
        with self.assertRaisesRegex(lowering.LoweringError, "causal_w must be boolean"):
            lowering.lower_bundle(self.bundle)

    def test_exact_fusion_schedule_and_provenance(self) -> None:
        ir = lowering.lower_bundle(self.bundle)
        self.assertEqual(len(ir["descriptors"]), 69)
        self.assertEqual(len(ir["node_to_descriptor"]), 81)
        self.assertEqual(len(ir["micro_checkpoints"]), 12)
        self.assertEqual(
            ir["lowering_contract"]["temporal_silu_fusion_pairs"],
            [list(pair) for pair in lowering.TEMPORAL_SILU_FUSION_PAIRS],
        )
        self.assertEqual(ir["lowering_contract"]["phase_barrier_count"], 44)
        self.assertEqual(ir["lowering_contract"]["swap_on_done_count"], 20)
        self.assertEqual(
            [item["descriptor_index"] for item in ir["descriptors"] if item["schedule"]["last"]],
            [68],
        )
        self.assertEqual(ir["descriptors"][4]["graph_node_indices"], [4, 5])
        self.assertEqual(ir["descriptors"][4]["output_tensor"]["name"], "stages.0.0.silu")
        self.assertEqual(ir["micro_checkpoints"][0]["tensor_name"], "stages.0.0.temporal")
        self.assertEqual(ir["node_to_descriptor"][4]["descriptor_index"], 4)
        self.assertEqual(ir["node_to_descriptor"][5]["descriptor_index"], 4)

    def test_shapes_include_residual_broadcast_and_classifier(self) -> None:
        descriptors = lowering.lower_bundle(self.bundle)["descriptors"]
        self.assertEqual(descriptors[0]["output_tensor"]["shape_nchw"], [None, 16, 20, 101])
        self.assertEqual(descriptors[4]["output_tensor"]["shape_nchw"], [None, 8, 1, 101])
        self.assertEqual(descriptors[6]["output_tensor"]["shape_nchw"], [None, 8, 20, 101])
        self.assertEqual(descriptors[11]["abi_shape_projection"]["hin"], 20)
        self.assertEqual(descriptors[65]["output_tensor"]["shape_nchw"], [None, 20, 1, 101])
        self.assertEqual(descriptors[67]["output_tensor"]["shape_nchw"], [None, 32, 1, 1])
        self.assertEqual(descriptors[68]["output_tensor"]["shape_nchw"], [None, 12, 1, 1])

    def test_ordered_parameter_bindings_cover_each_operator_contract(self) -> None:
        descriptors = lowering.lower_bundle(self.bundle)["descriptors"]
        head_bindings = descriptors[0]["operator_components"][0]["parameter_bindings"]
        self.assertEqual([item["binding_index"] for item in head_bindings], list(range(7)))
        self.assertEqual(
            [item["semantic_role"] for item in head_bindings],
            [
                "input_quant_scale", "output_quant_scale", "weight_quant_scale", "weight",
                "bias", "requant_multiplier", "requant_shift",
            ],
        )
        ssn_bindings = descriptors[2]["operator_components"][0]["parameter_bindings"]
        self.assertEqual(
            [item["semantic_role"] for item in ssn_bindings[-4:]],
            ["bias", "ssn_multiplier", "ssn_offset", "ssn_shift"],
        )
        self.assertTrue(
            all(item["target_order"] == "group_major_g_then_channel_c" for item in ssn_bindings[-4:])
        )
        pool_bindings = descriptors[3]["operator_components"][0]["parameter_bindings"]
        self.assertEqual(pool_bindings[-1]["semantic_role"], "divisor")
        self.assertEqual(pool_bindings[-1]["source_value"], 20)
        residual_bindings = descriptors[6]["operator_components"][0]["parameter_bindings"]
        branch_ids = [item["branch_id"] for item in residual_bindings if "branch_id" in item]
        self.assertEqual(branch_ids, [0, 1, 0, 0, 0, 1, 1, 1])
        lut_bindings = descriptors[4]["operator_components"][1]["parameter_bindings"]
        self.assertEqual(lut_bindings[-1]["semantic_role"], "lut_table")
        self.assertEqual(lut_bindings[-1]["source_shape"], [256])

    def test_weight_layout_and_reorder_known_answers(self) -> None:
        dense_layout = {
            "kind": "DENSE_OC_TAP_IC",
            "source_shape": [2, 2, 2, 2],
        }
        self.assertEqual(
            lowering.reorder_weight_values(tuple(range(16)), dense_layout),
            (0, 4, 1, 5, 2, 6, 3, 7, 8, 12, 9, 13, 10, 14, 11, 15),
        )
        depthwise_layout = {
            "kind": "DEPTHWISE_TAP_CHANNEL",
            "source_shape": [2, 1, 2, 2],
        }
        self.assertEqual(
            lowering.reorder_weight_values(tuple(range(8)), depthwise_layout),
            (0, 4, 1, 5, 2, 6, 3, 7),
        )
        descriptors = lowering.lower_bundle(self.bundle)["descriptors"]
        self.assertEqual(descriptors[0]["weight_layout"]["kind"], "DENSE_OC_TAP_IC")
        self.assertEqual(descriptors[2]["weight_layout"]["kind"], "DEPTHWISE_TAP_CHANNEL")
        self.assertEqual(descriptors[3]["weight_layout"]["kind"], "NONE")
        self.assertEqual(sum(item["logical_byte_count"] for item in descriptors), 6804)
        self.assertTrue(all("weight_layout" in item for item in descriptors))

    def test_deterministic_json(self) -> None:
        first = lowering.canonical_json_bytes(lowering.lower_bundle(self.bundle))
        second = lowering.canonical_json_bytes(lowering.lower_bundle(self.bundle))
        self.assertEqual(first, second)
        self.assertTrue(first.endswith(b"\n"))
        self.assertFalse(first.endswith(b"\n\n"))
        parsed = json.loads(first)
        self.assertEqual(parsed["format"], lowering.IR_FORMAT)
        self.assertNotIn("synthetic", first.decode("utf-8"))

    def test_rejects_changed_fusion_edge(self) -> None:
        nodes = self.bundle.manifest["graph"]["nodes"]
        nodes[5]["inputs"] = ["stages.0.0.frequency_pool"]
        with self.assertRaisesRegex(lowering.LoweringError, "inputs topology mismatch"):
            lowering.lower_bundle(self.bundle)

    def test_rejects_grouped_weight_shape_mismatch(self) -> None:
        record = self.bundle._records_by_name["graph.nodes.2.spec.weight"]
        replacement = reader.TensorRecord(
            name=record.name,
            file=record.file,
            dtype=record.dtype,
            shape=(8, 2, 3, 1),
            nbytes=48,
            sha256=record.sha256,
            path=record.path,
        )
        altered_records = dict(self.bundle._records_by_name)
        altered_records[record.name] = replacement
        altered = reader.LoadedBundle(
            root=self.bundle.root,
            manifest=self.bundle.manifest,
            records=tuple(altered_records[name] for name in sorted(altered_records)),
            _payloads=self.bundle._payloads,
            _records_by_name=MappingProxyType(altered_records),
        )
        with self.assertRaisesRegex(lowering.LoweringError, "Cin mismatch"):
            lowering.lower_bundle(altered)

    def test_rejects_missing_requant_multiplier_or_shift(self) -> None:
        for field in ("multiplier", "shift"):
            with self.subTest(field=field):
                bundle = make_synthetic_bundle()
                node = bundle.manifest["graph"]["nodes"][0]
                del node["spec"]["requant"][field]
                with self.assertRaisesRegex(lowering.LoweringError, f"missing=.*{field}"):
                    lowering.lower_bundle(bundle)

    def test_rejects_negative_regular_requant_multiplier(self) -> None:
        name = "graph.nodes.0.spec.requant.multiplier"
        values = list(self.bundle.read_values(name))
        values[0] = -1
        payloads = dict(self.bundle._payloads)
        payloads[name] = struct.pack(f"<{len(values)}i", *values)
        altered = reader.LoadedBundle(
            root=self.bundle.root,
            manifest=self.bundle.manifest,
            records=self.bundle.records,
            _payloads=MappingProxyType(payloads),
            _records_by_name=self.bundle._records_by_name,
        )
        with self.assertRaisesRegex(lowering.LoweringError, "non-negative signed INT32"):
            lowering.lower_bundle(altered)

    def test_rejects_wrong_ssn_parameter_shape(self) -> None:
        tensor_name = "graph.nodes.2.spec.multiplier"
        record = self.bundle._records_by_name[tensor_name]
        replacement = reader.TensorRecord(
            name=record.name,
            file=record.file,
            dtype=record.dtype,
            shape=(8, 4),
            nbytes=record.nbytes,
            sha256=record.sha256,
            path=record.path,
        )
        altered_records = dict(self.bundle._records_by_name)
        altered_records[tensor_name] = replacement
        altered = reader.LoadedBundle(
            root=self.bundle.root,
            manifest=self.bundle.manifest,
            records=tuple(altered_records[name] for name in sorted(altered_records)),
            _payloads=self.bundle._payloads,
            _records_by_name=MappingProxyType(altered_records),
        )
        with self.assertRaisesRegex(lowering.LoweringError, r"shape must be \(8, 5\)"):
            lowering.lower_bundle(altered)

    def test_rejects_resadd_requant_branch_reordering(self) -> None:
        requants = self.bundle.manifest["graph"]["nodes"][7]["spec"]["requants"]
        requants[0], requants[1] = requants[1], requants[0]
        with self.assertRaisesRegex(lowering.LoweringError, "requants.0.multiplier"):
            lowering.lower_bundle(self.bundle)

    def test_rejects_pool_divisor_outside_uint8(self) -> None:
        self.bundle.manifest["graph"]["nodes"][3]["spec"]["divisor_override"] = 256
        with self.assertRaisesRegex(lowering.LoweringError, "must fit uint8"):
            lowering.lower_bundle(self.bundle)

    def test_audits_existing_full69_schedule(self) -> None:
        result = lowering.audit_v1_baseline(lowering.lower_bundle(self.bundle), BASELINE_SPEC)
        self.assertEqual(result["status"], "PASS")
        self.assertEqual(result["descriptor_count"], 69)
        self.assertFalse(result["numeric_flags_imported"])
        self.assertIn(
            "frozen src/dst/aux routing and zero bases", result["fields_checked"]
        )

    def test_baseline_audit_rejects_forged_buffer_route(self) -> None:
        baseline = json.loads(BASELINE_SPEC.read_text(encoding="utf-8"))
        baseline["descriptors"][3]["src"] = "ACT_SRC"
        base = ROOT / "tmp"
        base.mkdir(exist_ok=True)
        audit_root = base / f"w8a8_route_audit_{uuid.uuid4().hex}"
        audit_root.mkdir()
        path = audit_root / "forged_baseline.json"
        try:
            path.write_text(json.dumps(baseline), encoding="utf-8")
            with self.assertRaisesRegex(lowering.LoweringError, "not the frozen route"):
                lowering.audit_v1_baseline(lowering.lower_bundle(self.bundle), path)
        finally:
            shutil.rmtree(audit_root)

    @unittest.skipUnless(
        (REAL_BUNDLE_ROOT / reader.MANIFEST_FILENAME).is_file(),
        "local W8A8 canonical bundle is not installed",
    )
    def test_real_bundle_and_golden_shape_smoke(self) -> None:
        canonical = reader.load_bundle(REAL_BUNDLE_ROOT)
        ir = lowering.lower_bundle(canonical)
        self.assertEqual(len(ir["descriptors"]), 69)
        self.assertEqual(
            ir["source"]["bundle_sha256"],
            "196c0577b0aecaf5943b672b24e0b450bc4fe9ad78aaa70001b0bb7fe51b9f07",
        )
        lowering.audit_v1_baseline(ir, BASELINE_SPEC)
        golden_root = REAL_BUNDLE_ROOT / "golden"
        if (golden_root / reader.MANIFEST_FILENAME).is_file():
            result = lowering.audit_golden_shapes(ir, reader.load_bundle(golden_root))
            self.assertEqual(result["status"], "PASS")
            self.assertEqual(result["capture_count"], 81)
            self.assertEqual(result["sample_count"], 8)
            self.assertEqual(len(result["golden_manifest_sha256"]), 64)
        depthwise = ir["descriptors"][2]
        raw = canonical.read_bytes(depthwise["weight_layout"]["source_tensor"])
        self.assertNotEqual(lowering.materialize_logical_weight_bytes(canonical, depthwise), raw)
        logical_weights = b"".join(
            lowering.materialize_logical_weight_bytes(canonical, descriptor)
            for descriptor in ir["descriptors"]
        )
        self.assertEqual(len(logical_weights), 6804)

    @unittest.skipUnless(
        (REAL_BUNDLE_ROOT / reader.MANIFEST_FILENAME).is_file(),
        "local W8A8 canonical bundle is not installed",
    )
    def test_cli_emits_json_and_runs_optional_audits(self) -> None:
        output = io.StringIO()
        argv = [str(REAL_BUNDLE_ROOT), "--compact", "--baseline-spec", str(BASELINE_SPEC)]
        golden_root = REAL_BUNDLE_ROOT / "golden"
        base = ROOT / "tmp"
        base.mkdir(exist_ok=True)
        audit_root = base / f"w8a8_lowering_audit_{uuid.uuid4().hex}"
        audit_root.mkdir()
        audit_path = audit_root / "audit.json"
        try:
            if (golden_root / reader.MANIFEST_FILENAME).is_file():
                argv.extend(
                    ("--golden-bundle", str(golden_root), "--audit-report", str(audit_path))
                )
            with redirect_stdout(output):
                result = lowering.main(argv)
            self.assertEqual(result, 0)
            parsed = json.loads(output.getvalue())
            self.assertEqual(len(parsed["descriptors"]), 69)
            self.assertEqual(parsed["descriptors"][68]["schedule"]["last"], True)
            if (golden_root / reader.MANIFEST_FILENAME).is_file():
                attestation = json.loads(audit_path.read_text(encoding="utf-8"))
                self.assertEqual(attestation["status"], "PASS")
                self.assertEqual(
                    attestation["baseline_audit"]["baseline_file_sha256"],
                    hashlib.sha256(BASELINE_SPEC.read_bytes()).hexdigest(),
                )
                self.assertEqual(
                    attestation["golden_shape_audit"]["golden_manifest_sha256"],
                    hashlib.sha256((golden_root / reader.MANIFEST_FILENAME).read_bytes()).hexdigest(),
                )
                self.assertEqual(
                    attestation["lowering_ir"]["emitted_sha256"],
                    hashlib.sha256(output.getvalue().encode("utf-8")).hexdigest(),
                )
        finally:
            shutil.rmtree(audit_root)


if __name__ == "__main__":
    unittest.main(verbosity=2)
