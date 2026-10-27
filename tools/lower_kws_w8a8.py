#!/usr/bin/env python3
"""Lower the canonical 81-node BC-ResNet W8A8 graph to a 69-op IR.

This stage is deliberately *not* a binary descriptor/image packer.  It freezes
the graph-to-descriptor provenance, derives activation shapes, and attaches the
already reviewed dependency schedule.  Address allocation, engine selection,
parameter packing, and descriptor bit encoding belong to later stages.

The only graph fusion performed here is the twelve temporal-convolution ->
SiLU-LUT pairs listed in :data:`TEMPORAL_SILU_FUSION_PAIRS`.  The temporal
result remains visible as a pre-LUT micro-checkpoint so a packed reference can
compare both sides of the fused architectural boundary.
"""

from __future__ import annotations

import argparse
from collections import Counter
import copy
import hashlib
import json
import math
from pathlib import Path
import sys
from typing import Any, Mapping, Sequence

try:
    import w8a8_bundle_reader as bundle_reader
except ModuleNotFoundError:  # Support ``python -m tools.lower_kws_w8a8``.
    from tools import w8a8_bundle_reader as bundle_reader


IR_FORMAT = "kws_npu_w8a8_lowering_ir"
IR_VERSION = 1
GRAPH_NODE_COUNT = 81
DESCRIPTOR_COUNT = 69
EXPECTED_BARRIER_COUNT = 44
EXPECTED_SWAP_COUNT = 20

TEMPORAL_SILU_FUSION_PAIRS: tuple[tuple[int, int], ...] = (
    (4, 5),
    (10, 11),
    (17, 18),
    (23, 24),
    (30, 31),
    (36, 37),
    (42, 43),
    (48, 49),
    (55, 56),
    (61, 62),
    (67, 68),
    (73, 74),
)

# Stage/local-block order is part of the frozen BC-ResNet-1 production graph.
BLOCK_KEYS: tuple[tuple[int, int], ...] = (
    (0, 0),
    (0, 1),
    (1, 0),
    (1, 1),
    (2, 0),
    (2, 1),
    (2, 2),
    (2, 3),
    (3, 0),
    (3, 1),
    (3, 2),
    (3, 3),
)
TRANSITION_BLOCKS = frozenset((0, 2, 4, 8))

_ROLE_OP = {
    "transition": "conv2d",
    "spatial_ssn": "ssn_conv2d",
    "frequency_pool": "avg_pool2d",
    "temporal": "conv2d",
    "silu": "lut",
    "pointwise": "conv2d",
    "residual": "add",
}

_ROLE_OPCODE = {
    "head": "CONV2D",
    "transition": "PWCONV",
    "spatial_ssn": "DWCONV",
    "frequency_pool": "AVGPOOL_H",
    "temporal_silu": "DWCONV",
    "pointwise": "PWCONV",
    "residual": "RESADD",
    "classifier_depthwise": "DWCONV",
    "classifier_project": "PWCONV",
    "classifier_pool": "GAP_W",
    "logits": "FC",
}

# phase_barrier/swap_on_done comes from the reviewed full69 dependency schedule,
# not from a neural-network graph attribute.
_ROLE_SCHEDULE = {
    "head": (True, True),
    "transition": (True, True),
    "spatial_ssn": (True, False),
    "frequency_pool": (False, False),
    "temporal_silu": (False, False),
    "pointwise": (True, False),
    "residual": (True, True),
    "classifier_depthwise": (True, True),
    "classifier_project": (True, True),
    "classifier_pool": (False, False),
    "logits": (True, True),
}

# The legacy v1 program is used only as migration evidence for this reviewed
# dependency/routing schedule.  Keeping the expected route here prevents an
# arbitrary baseline JSON from becoming an address-allocation authority.  W8A8
# numeric flags, weight_base and param_base are deliberately not imported.
_ROLE_BUFFER_ROUTE = {
    "head": ("ACT_SRC", "ACT_DST", "ACT_SRC"),
    "transition": ("ACT_SRC", "ACT_DST", "ACT_SRC"),
    "spatial_ssn": ("ACT_SRC", "ACT_DST", "ACT_SRC"),
    "frequency_pool": ("ACT_DST", "F1_P0", "ACT_SRC"),
    "temporal_silu": ("F1_P0", "F1_P1", "ACT_SRC"),
    "pointwise": ("F1_P1", "F1_P0", "ACT_SRC"),
    "residual": ("ACT_DST", "ACT_DST", "F1_P0"),
    "classifier_depthwise": ("ACT_SRC", "ACT_DST", "ACT_SRC"),
    "classifier_project": ("ACT_SRC", "ACT_DST", "ACT_SRC"),
    "classifier_pool": ("ACT_SRC", "F1_P0", "ACT_SRC"),
    "logits": ("F1_P0", "ACT_DST", "ACT_SRC"),
}

class LoweringError(ValueError):
    """The canonical graph cannot be represented by the frozen 69-op IR."""


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise LoweringError(message)


def _plain_int(value: Any, where: str, *, minimum: int = 0) -> int:
    if type(value) is not int or value < minimum:
        raise LoweringError(f"{where} must be an integer >= {minimum}, got {value!r}")
    return value


def _mapping(value: Any, where: str) -> Mapping[str, Any]:
    if not isinstance(value, Mapping):
        raise LoweringError(f"{where} must be an object")
    return value


def _sequence(value: Any, where: str) -> list[Any]:
    if not isinstance(value, list):
        raise LoweringError(f"{where} must be an array")
    return value


def _pair(value: Any, where: str, *, minimum: int = 0) -> tuple[int, int]:
    items = _sequence(value, where)
    _require(len(items) == 2, f"{where} must contain exactly two integers")
    return (
        _plain_int(items[0], f"{where}[0]", minimum=minimum),
        _plain_int(items[1], f"{where}[1]", minimum=minimum),
    )


def _tensor_reference(spec: Mapping[str, Any], key: str, where: str) -> str:
    reference = _mapping(spec.get(key), f"{where}.{key}")
    name = reference.get("tensor")
    if not isinstance(name, str) or not name:
        raise LoweringError(f"{where}.{key}.tensor must be a non-empty string")
    return name


def _collect_tensor_references(value: Any) -> tuple[str, ...]:
    """Collect tensor references independent of JSON object insertion order."""

    result: set[str] = set()

    def visit(item: Any) -> None:
        if isinstance(item, Mapping):
            if set(item) == {"tensor"} and isinstance(item.get("tensor"), str):
                result.add(item["tensor"])
            for key in sorted(item):
                visit(item[key])
        elif isinstance(item, list):
            for child in item:
                visit(child)

    visit(value)
    return tuple(sorted(result))


def _record(bundle: bundle_reader.LoadedBundle, name: str, where: str) -> bundle_reader.TensorRecord:
    try:
        return bundle.record(name)
    except KeyError as exc:
        raise LoweringError(f"{where} references missing bundle tensor {name!r}") from exc


def _require_exact_keys(value: Mapping[str, Any], expected: set[str], where: str) -> None:
    actual = set(value)
    missing = sorted(expected - actual)
    extra = sorted(actual - expected)
    _require(
        not missing and not extra,
        f"{where} fields changed: missing={missing}, extra={extra}",
    )


def _expect_tensor(
    bundle: bundle_reader.LoadedBundle,
    tensor_name: str,
    *,
    dtype: str | tuple[str, ...],
    shape: tuple[int, ...],
    where: str,
) -> bundle_reader.TensorRecord:
    record = _record(bundle, tensor_name, where)
    accepted_dtypes = (dtype,) if isinstance(dtype, str) else dtype
    _require(
        record.dtype in accepted_dtypes,
        f"{where} tensor {tensor_name!r} dtype must be {accepted_dtypes}, got {record.dtype!r}",
    )
    _require(
        record.shape == shape,
        f"{where} tensor {tensor_name!r} shape must be {shape}, got {record.shape}",
    )
    return record


def _tensor_values(bundle: bundle_reader.LoadedBundle, tensor_name: str) -> tuple[int | float, ...]:
    try:
        return bundle.read_values(tensor_name)
    except KeyError as exc:
        raise LoweringError(f"validated tensor payload is unavailable: {tensor_name!r}") from exc


def _tensor_binding(
    *,
    semantic_role: str,
    record: bundle_reader.TensorRecord,
    source_axis: int | None,
    target_storage: str,
    target_record_type: str | None,
    target_field: str,
    target_order: str,
    transformation: str = "identity",
    branch_id: int | None = None,
    input_tensor: str | None = None,
) -> dict[str, Any]:
    result: dict[str, Any] = {
        "semantic_role": semantic_role,
        "source_kind": "tensor",
        "tensor": record.name,
        "source_dtype": record.dtype,
        "source_shape": list(record.shape),
        "source_axis": source_axis,
        "target_storage": target_storage,
        "target_record_type": target_record_type,
        "target_field": target_field,
        "target_order": target_order,
        "transformation": transformation,
    }
    if branch_id is not None:
        result["branch_id"] = branch_id
    if input_tensor is not None:
        result["input_tensor"] = input_tensor
    return result


def _literal_binding(
    *,
    semantic_role: str,
    value: int,
    source_dtype: str,
    target_record_type: str,
    target_field: str,
    target_order: str,
    branch_id: int | None = None,
) -> dict[str, Any]:
    result: dict[str, Any] = {
        "semantic_role": semantic_role,
        "source_kind": "literal",
        "tensor": None,
        "source_dtype": source_dtype,
        "source_shape": [],
        "source_axis": None,
        "source_value": value,
        "target_storage": "PARAMETER_RECORD",
        "target_record_type": target_record_type,
        "target_field": target_field,
        "target_order": target_order,
        "transformation": "identity",
    }
    if branch_id is not None:
        result["branch_id"] = branch_id
    return result


def _finalize_bindings(bindings: list[dict[str, Any]]) -> list[dict[str, Any]]:
    for index, binding in enumerate(bindings):
        binding["binding_index"] = index
    return bindings


def _validate_quant_scale_values(
    bundle: bundle_reader.LoadedBundle, record: bundle_reader.TensorRecord, where: str
) -> None:
    values = _tensor_values(bundle, record.name)
    _require(
        all(isinstance(value, float) and math.isfinite(value) and value > 0.0 for value in values),
        f"{where} quantization scale values must be finite and positive",
    )


def _validate_tensor_quant(
    bundle: bundle_reader.LoadedBundle,
    value: Any,
    *,
    where: str,
    expected_axis: int | None,
    expected_qmin: int,
    expected_qmax: int,
    scale_shape: tuple[int, ...],
    semantic_role: str,
    expected_tensor: str | None,
    target_order: str,
) -> tuple[str, dict[str, Any]]:
    quant = _mapping(value, where)
    _require_exact_keys(
        quant,
        {"type", "axis", "qmin", "qmax", "scale", "zero_point"},
        where,
    )
    _require(quant.get("type") == "TensorQuantParams", f"{where}.type must be TensorQuantParams")
    actual_axis = quant.get("axis")
    _require(
        (actual_axis is None if expected_axis is None else type(actual_axis) is int and actual_axis == expected_axis),
        f"{where}.axis must be {expected_axis!r}",
    )
    _require(
        type(quant.get("qmin")) is int and quant["qmin"] == expected_qmin,
        f"{where}.qmin must be {expected_qmin}",
    )
    _require(
        type(quant.get("qmax")) is int and quant["qmax"] == expected_qmax,
        f"{where}.qmax must be {expected_qmax}",
    )
    _require(
        type(quant.get("zero_point")) is int and quant["zero_point"] == 0,
        f"{where}.zero_point must be integer zero",
    )
    scale_name = _tensor_reference(quant, "scale", where)
    if expected_tensor is not None:
        _require(
            scale_name == expected_tensor,
            f"{where}.scale branch/source order mismatch: expected {expected_tensor!r}, got {scale_name!r}",
        )
    record = _expect_tensor(bundle, scale_name, dtype="<f8", shape=scale_shape, where=f"{where}.scale")
    _validate_quant_scale_values(bundle, record, f"{where}.scale")
    binding = _tensor_binding(
        semantic_role=semantic_role,
        record=record,
        source_axis=expected_axis,
        target_storage="VALIDATION_ONLY",
        target_record_type=None,
        target_field=semantic_role,
        target_order=target_order,
    )
    return scale_name, binding


def _validate_requant(
    bundle: bundle_reader.LoadedBundle,
    value: Any,
    *,
    where: str,
    expected_axis: int | None,
    shape: tuple[int, ...],
    expected_prefix: str,
    target_record_type: str,
    target_order: str,
    branch_id: int | None = None,
    input_tensor: str | None = None,
) -> list[dict[str, Any]]:
    requant = _mapping(value, where)
    _require_exact_keys(requant, {"type", "axis", "multiplier", "shift"}, where)
    _require(requant.get("type") == "RequantParams", f"{where}.type must be RequantParams")
    actual_axis = requant.get("axis")
    _require(
        (actual_axis is None if expected_axis is None else type(actual_axis) is int and actual_axis == expected_axis),
        f"{where}.axis must be {expected_axis!r}",
    )
    result: list[dict[str, Any]] = []
    for field in ("multiplier", "shift"):
        tensor_name = _tensor_reference(requant, field, where)
        expected_name = f"{expected_prefix}.{field}"
        _require(
            tensor_name == expected_name,
            f"{where}.{field}.tensor must be {expected_name!r}, got {tensor_name!r}",
        )
        record = _expect_tensor(
            bundle, tensor_name, dtype="<i4", shape=shape, where=f"{where}.{field}"
        )
        values = _tensor_values(bundle, tensor_name)
        if field == "multiplier":
            _require(
                all(type(item) is int and 0 <= item <= (1 << 31) - 1 for item in values),
                f"{where}.multiplier values must be non-negative signed INT32",
            )
        else:
            _require(
                all(type(item) is int and 0 <= item <= 63 for item in values),
                f"{where}.shift values must be in [0,63]",
            )
        result.append(
            _tensor_binding(
                semantic_role=f"requant_{field}",
                record=record,
                source_axis=expected_axis,
                target_storage="PARAMETER_RECORD",
                target_record_type=target_record_type,
                target_field=field,
                target_order=target_order,
                branch_id=branch_id,
                input_tensor=input_tensor,
            )
        )
    return result


def _shape_nchw(shape: tuple[int, int, int]) -> list[int | None]:
    return [None, shape[0], shape[1], shape[2]]


def _expected_graph_layout() -> list[dict[str, Any]]:
    """Return the exact node names, ops and edges for BC-ResNet-1."""

    layout: list[dict[str, Any]] = [
        {"name": "head", "op": "conv2d", "inputs": ["input"], "role": "head"}
    ]
    previous = "head"
    for global_block, (stage, local_block) in enumerate(BLOCK_KEYS):
        prefix = f"stages.{stage}.{local_block}"
        is_transition = global_block in TRANSITION_BLOCKS
        if is_transition:
            roles = (
                "transition",
                "spatial_ssn",
                "frequency_pool",
                "temporal",
                "silu",
                "pointwise",
                "residual",
            )
        else:
            roles = (
                "spatial_ssn",
                "frequency_pool",
                "temporal",
                "silu",
                "pointwise",
                "residual",
            )

        names = {role: f"{prefix}.{role}" for role in roles}
        for role in roles:
            if role == "transition":
                inputs = [previous]
            elif role == "spatial_ssn":
                inputs = [names["transition"] if is_transition else previous]
            elif role == "frequency_pool":
                inputs = [names["spatial_ssn"]]
            elif role == "temporal":
                inputs = [names["frequency_pool"]]
            elif role == "silu":
                inputs = [names["temporal"]]
            elif role == "pointwise":
                inputs = [names["silu"]]
            else:
                inputs = [names["pointwise"], names["spatial_ssn"]]
                if not is_transition:
                    inputs.append(previous)
            layout.append(
                {
                    "name": names[role],
                    "op": _ROLE_OP[role],
                    "inputs": inputs,
                    "role": role,
                    "global_block": global_block,
                    "stage": stage,
                    "local_block": local_block,
                    "transition_block": is_transition,
                }
            )
        previous = names["residual"]

    layout.extend(
        [
            {
                "name": "classifier_depthwise",
                "op": "conv2d",
                "inputs": [previous],
                "role": "classifier_depthwise",
            },
            {
                "name": "classifier_project",
                "op": "conv2d",
                "inputs": ["classifier_depthwise"],
                "role": "classifier_project",
            },
            {
                "name": "classifier_pool",
                "op": "avg_pool2d",
                "inputs": ["classifier_project"],
                "role": "classifier_pool",
            },
            {
                "name": "logits",
                "op": "conv2d",
                "inputs": ["classifier_pool"],
                "role": "logits",
            },
        ]
    )
    _require(len(layout) == GRAPH_NODE_COUNT, "internal expected graph layout is not 81 nodes")
    return layout


EXPECTED_GRAPH_LAYOUT = tuple(_expected_graph_layout())

V3_PROFILE = "causal_bn_relu_881616_v1"


def is_v3_bundle(bundle):
    profile = bundle.manifest.get("metadata", {}).get("deployment_profile")
    _require(profile in (None, V3_PROFILE), "unsupported deployment profile")
    return profile == V3_PROFILE


def graph_layout(bundle):
    if not is_v3_bundle(bundle):
        return EXPECTED_GRAPH_LAYOUT
    result = []
    for entry in EXPECTED_GRAPH_LAYOUT:
        if entry["role"] == "silu":
            continue
        item = copy.deepcopy(entry)
        item["inputs"] = [n[:-5]+".temporal" if n.endswith(".silu") else n for n in item["inputs"]]
        if item["role"] == "spatial_ssn":
            item["op"] = "conv2d"
        if item["role"] == "temporal":
            item["role"] = "temporal_silu"  # Existing control-route name; no LUT fusion.
        result.append(item)
    return tuple(result)


def _validate_bundle_contract(bundle: bundle_reader.LoadedBundle) -> list[Mapping[str, Any]]:
    manifest = _mapping(bundle.manifest, "manifest")
    digest = manifest.get("bundle_sha256")
    _require(
        isinstance(digest, str) and len(digest) == 64,
        "manifest.bundle_sha256 must be a 64-digit SHA256 string",
    )

    graph = _mapping(manifest.get("graph"), "manifest.graph")
    _require(graph.get("type") == "IntegerGraph", "manifest.graph.type must be 'IntegerGraph'")
    _require(graph.get("input_names") == ["input"], "graph input_names must be ['input']")
    _require(graph.get("output_names") == ["logits"], "graph output_names must be ['logits']")
    nodes = _sequence(graph.get("nodes"), "manifest.graph.nodes")
    layout = graph_layout(bundle)
    v3 = is_v3_bundle(bundle)
    fusion_pairs = () if v3 else TEMPORAL_SILU_FUSION_PAIRS
    _require(len(nodes) == len(layout), "canonical KWS node count differs from supported profile")

    metadata = _mapping(manifest.get("metadata"), "manifest.metadata")
    numeric = _mapping(metadata.get("numeric_contract"), "manifest.metadata.numeric_contract")
    required_numeric = {
        "activation": "signed_int8_per_tensor_symmetric",
        "weight": "signed_int8_per_output_channel_symmetric",
        "rounding": "round_to_nearest_ties_to_even",
        "saturation": "at_int8_operator_boundaries",
        "tensor_layout": "NCHW",
        "zero_point": 0,
    }
    for key, expected in required_numeric.items():
        actual = numeric.get(key)
        _require(
            (type(actual) is int and actual == expected)
            if key == "zero_point"
            else actual == expected,
            f"numeric contract {key!r} must be {expected!r}",
        )
    model = _mapping(metadata.get("model"), "manifest.metadata.model")
    model_input = _mapping(model.get("input"), "manifest.metadata.model.input")
    model_output = _mapping(model.get("output"), "manifest.metadata.model.output")
    _require(model_input.get("name") == "input", "model input name must be 'input'")
    _require(
        model_input.get("shape") == [None, 1, 40, 101],
        "model input shape must be [null,1,40,101]",
    )
    _require(model_input.get("dtype") == "int8", "model input dtype must be int8")
    _require(model_output.get("name") == "logits", "model output name must be 'logits'")
    _require(
        model_output.get("graph_shape") == [None, 12, 1, 1],
        "model graph output shape must be [null,12,1,1]",
    )
    _require(model_output.get("dtype") == "int8", "model output dtype must be int8")
    for label, quant in (("input", model_input), ("output", model_output)):
        _require(type(quant.get("qmin")) is int and quant["qmin"] == -128,
                 f"model {label} qmin must be -128")
        _require(type(quant.get("qmax")) is int and quant["qmax"] == 127,
                 f"model {label} qmax must be 127")
        _require(type(quant.get("zero_point")) is int and quant["zero_point"] == 0,
                 f"model {label} zero_point must be integer zero")
        scale = quant.get("scale")
        _require(
            isinstance(scale, float) and math.isfinite(scale) and scale > 0.0,
            f"model {label} scale must be finite and positive",
        )

    operation_counts: Counter[str] = Counter()
    seen_names = {"input"}
    for index, (node_value, expected) in enumerate(zip(nodes, layout)):
        where = f"manifest.graph.nodes[{index}]"
        node = _mapping(node_value, where)
        _require(node.get("type") == "IntegerNode", f"{where}.type must be 'IntegerNode'")
        _require(node.get("name") == expected["name"], f"{where}.name topology mismatch")
        _require(node.get("op") == expected["op"], f"{where}.op topology mismatch")
        _require(node.get("inputs") == expected["inputs"], f"{where}.inputs topology mismatch")
        _mapping(node.get("spec"), f"{where}.spec")
        for input_name in expected["inputs"]:
            _require(input_name in seen_names, f"{where} consumes a non-prior tensor {input_name!r}")
        name = expected["name"]
        _require(name not in seen_names, f"duplicate graph tensor name {name!r}")
        seen_names.add(name)
        operation_counts[expected["op"]] += 1

    _require(
        operation_counts
        == (Counter({"conv2d": 44, "avg_pool2d": 13, "add": 12}) if v3 else
            Counter({"conv2d": 32, "ssn_conv2d": 12, "avg_pool2d": 13, "lut": 12, "add": 12})),
        f"canonical operation counts changed: {dict(operation_counts)}",
    )
    actual_luts = tuple(index for index, node in enumerate(nodes) if node.get("op") == "lut")
    _require(
        actual_luts == tuple(pair[1] for pair in fusion_pairs),
        "LUT node indices no longer match the twelve frozen temporal->SiLU pairs",
    )
    for temporal_index, silu_index in fusion_pairs:
        temporal = nodes[temporal_index]
        silu = nodes[silu_index]
        _require(silu_index == temporal_index + 1, "fusion pair must be adjacent")
        _require(temporal.get("op") == "conv2d", "fusion producer must be conv2d")
        _require(str(temporal.get("name", "")).endswith(".temporal"), "fusion producer must be temporal")
        _require(silu.get("op") == "lut", "fusion consumer must be lut")
        _require(str(silu.get("name", "")).endswith(".silu"), "fusion consumer must be SiLU")
        _require(silu.get("inputs") == [temporal.get("name")], "SiLU must consume only its temporal node")
    return [_mapping(node, f"manifest.graph.nodes[{index}]") for index, node in enumerate(nodes)]


def _infer_node(
    bundle: bundle_reader.LoadedBundle,
    node: Mapping[str, Any],
    index: int,
    input_shapes: list[tuple[int, int, int]],
) -> tuple[tuple[int, int, int], dict[str, Any]]:
    """Infer one CHW shape and retain only graph-sourced operator attributes."""

    where = f"manifest.graph.nodes[{index}]"
    op = node["op"]
    spec = _mapping(node["spec"], f"{where}.spec")

    if op in ("conv2d", "ssn_conv2d"):
        _require(len(input_shapes) == 1, f"{where} convolution must have one input")
        cin, hin, win = input_shapes[0]
        weight_name = _tensor_reference(spec, "weight", f"{where}.spec")
        weight = _record(bundle, weight_name, f"{where}.spec.weight")
        _require(weight.dtype in ("|i1", "<i1"), f"{where} weight must be signed int8")
        _require(len(weight.shape) == 4, f"{where} weight must have OIHW rank 4")
        cout, cin_per_group, kernel_h, kernel_w = weight.shape
        groups = _plain_int(spec.get("groups"), f"{where}.spec.groups", minimum=1)
        _require(cin_per_group * groups == cin, f"{where} grouped-convolution Cin mismatch")
        _require(cout > 0 and cout % groups == 0, f"{where} grouped-convolution Cout mismatch")
        stride_h, stride_w = _pair(spec.get("stride"), f"{where}.spec.stride", minimum=1)
        pad_h, pad_w = _pair(spec.get("padding"), f"{where}.spec.padding")
        dilation_h, dilation_w = _pair(spec.get("dilation"), f"{where}.spec.dilation", minimum=1)
        causal_w = spec.get("causal_w", False)
        _require(type(causal_w) is bool, f"{where}.spec.causal_w must be boolean")
        if causal_w:
            _require(kernel_w in (3, 5) and stride_w == 1,
                     f"{where} causal_w requires temporal K3/K5 and stride_w=1")
            _require(pad_w == dilation_w * (kernel_w - 1) // 2,
                     f"{where} causal_w requires the SAME temporal base padding")
        pad_left = dilation_w * (kernel_w - 1) if causal_w else pad_w
        pad_right = 0 if causal_w else pad_w
        hout_numerator = hin + 2 * pad_h - dilation_h * (kernel_h - 1) - 1
        wout_numerator = win + pad_left + pad_right - dilation_w * (kernel_w - 1) - 1
        _require(hout_numerator >= 0 and wout_numerator >= 0, f"{where} convolution kernel exceeds padded input")
        hout = hout_numerator // stride_h + 1
        wout = wout_numerator // stride_w + 1
        bias_name = _tensor_reference(spec, "bias", f"{where}.spec")
        bias = _record(bundle, bias_name, f"{where}.spec.bias")
        _require(bias.dtype == "<i4" and bias.shape == (cout,), f"{where} bias must be int32[Cout]")
        relu = spec.get("relu")
        _require(type(relu) is bool, f"{where}.spec.relu must be boolean")
        attributes: dict[str, Any] = {
            "weight_tensor": weight_name,
            "weight_shape_oihw": list(weight.shape),
            "bias_tensor": bias_name,
            "kernel_size": [kernel_h, kernel_w],
            "stride": [stride_h, stride_w],
            "padding": [pad_h, pad_w],
            "dilation": [dilation_h, dilation_w],
            "groups": groups,
            "relu": relu,
        }
        if causal_w:
            attributes.update(causal_w=True, padding_before=[pad_h, pad_left],
                              padding_after=[pad_h, pad_right])
        if op == "ssn_conv2d":
            frequency_groups = _plain_int(
                spec.get("frequency_groups"), f"{where}.spec.frequency_groups", minimum=1
            )
            attributes["frequency_groups"] = frequency_groups
        return (cout, hout, wout), attributes

    if op == "avg_pool2d":
        _require(len(input_shapes) == 1, f"{where} pool must have one input")
        cin, hin, win = input_shapes[0]
        kernel_h, kernel_w = _pair(spec.get("kernel_size"), f"{where}.spec.kernel_size", minimum=1)
        stride_h, stride_w = _pair(spec.get("stride"), f"{where}.spec.stride", minimum=1)
        pad_h, pad_w = _pair(spec.get("padding"), f"{where}.spec.padding")
        hout_numerator = hin + 2 * pad_h - kernel_h
        wout_numerator = win + 2 * pad_w - kernel_w
        _require(hout_numerator >= 0 and wout_numerator >= 0, f"{where} pool kernel exceeds padded input")
        hout = hout_numerator // stride_h + 1
        wout = wout_numerator // stride_w + 1
        divisor = _plain_int(
            spec.get("divisor_override"), f"{where}.spec.divisor_override", minimum=1
        )
        _require(divisor <= 255, f"{where}.spec.divisor_override must fit uint8")
        _require(
            divisor == kernel_h * kernel_w,
            f"{where}.spec.divisor_override must equal the pooling window size",
        )
        return (
            (cin, hout, wout),
            {
                "kernel_size": [kernel_h, kernel_w],
                "stride": [stride_h, stride_w],
                "padding": [pad_h, pad_w],
                "divisor_override": divisor,
            },
        )

    if op == "lut":
        _require(len(input_shapes) == 1, f"{where} LUT must have one input")
        table_name = _tensor_reference(spec, "table", f"{where}.spec")
        table = _record(bundle, table_name, f"{where}.spec.table")
        _require(table.dtype in ("|i1", "<i1") and table.shape == (256,), f"{where} LUT must be int8[256]")
        return input_shapes[0], {"table_tensor": table_name, "table_entries": 256}

    if op == "add":
        _require(len(input_shapes) in (2, 3), f"{where} residual add must have two or three inputs")
        output: list[int] = []
        for dimension, values in enumerate(zip(*input_shapes)):
            maximum = max(values)
            _require(
                all(value in (1, maximum) for value in values),
                f"{where} input shapes are not broadcast-compatible at CHW dimension {dimension}",
            )
            output.append(maximum)
        relu = spec.get("relu")
        _require(type(relu) is bool, f"{where}.spec.relu must be boolean")
        return (output[0], output[1], output[2]), {
            "branch_count": len(input_shapes),
            "broadcast": "NCHW",
            "relu": relu,
        }

    raise LoweringError(f"{where}.op {op!r} is unsupported")


def _build_parameter_bindings(
    bundle: bundle_reader.LoadedBundle,
    node: Mapping[str, Any],
    index: int,
    expected_input_scales: list[str | None],
    attributes: Mapping[str, Any],
) -> tuple[list[dict[str, Any]], str]:
    """Validate the full exported operator schema and bind it to ABI2 records."""

    where = f"manifest.graph.nodes[{index}]"
    spec = _mapping(node["spec"], f"{where}.spec")
    op = node["op"]
    inputs = node["inputs"]
    _require(len(expected_input_scales) == len(inputs), f"{where} input-scale map mismatch")
    bindings: list[dict[str, Any]] = []

    if op in ("conv2d", "ssn_conv2d", "avg_pool2d", "lut"):
        expected_input_scale = expected_input_scales[0]
        if inputs[0] == "input":
            expected_input_scale = f"graph.nodes.{index}.spec.input_quant.scale"
        _, input_quant_binding = _validate_tensor_quant(
            bundle,
            spec.get("input_quant"),
            where=f"{where}.spec.input_quant",
            expected_axis=None,
            expected_qmin=-128,
            expected_qmax=127,
            scale_shape=(),
            semantic_role="input_quant_scale",
            expected_tensor=expected_input_scale,
            target_order="scalar",
        )
        bindings.append(input_quant_binding)
    output_scale, output_quant_binding = _validate_tensor_quant(
        bundle,
        spec.get("output_quant"),
        where=f"{where}.spec.output_quant",
        expected_axis=None,
        expected_qmin=-128,
        expected_qmax=127,
        scale_shape=(),
        semantic_role="output_quant_scale",
        expected_tensor=f"graph.nodes.{index}.spec.output_quant.scale",
        target_order="scalar",
    )
    bindings.append(output_quant_binding)

    if op in ("conv2d", "ssn_conv2d"):
        cout = attributes["weight_shape_oihw"][0]
        temporal_keys = {"causal_w"} if "causal_w" in spec else set()
        if op == "conv2d":
            _require_exact_keys(
                spec,
                {
                    "type", "weight", "bias", "groups", "stride", "padding", "dilation",
                    "relu", "input_quant", "output_quant", "weight_quant", "requant",
                } | temporal_keys,
                f"{where}.spec",
            )
            _require(spec.get("type") == "Conv2dSpec", f"{where}.spec.type must be Conv2dSpec")
        else:
            _require_exact_keys(
                spec,
                {
                    "type", "weight", "bias", "groups", "frequency_groups", "stride",
                    "padding", "dilation", "relu", "input_quant", "output_quant",
                    "weight_quant", "multiplier", "offset", "shift",
                } | temporal_keys,
                f"{where}.spec",
            )
            _require(spec.get("type") == "SSNConv2dSpec", f"{where}.spec.type must be SSNConv2dSpec")

        _, weight_quant_binding = _validate_tensor_quant(
            bundle,
            spec.get("weight_quant"),
            where=f"{where}.spec.weight_quant",
            expected_axis=0,
            expected_qmin=-127,
            expected_qmax=127,
            scale_shape=(cout,),
            semantic_role="weight_quant_scale",
            expected_tensor=f"graph.nodes.{index}.spec.weight_quant.scale",
            target_order="output_channel_ascending",
        )
        bindings.append(weight_quant_binding)

        weight_name = _tensor_reference(spec, "weight", f"{where}.spec")
        _require(
            weight_name == f"graph.nodes.{index}.spec.weight",
            f"{where}.spec.weight tensor name changed",
        )
        weight = _expect_tensor(
            bundle,
            weight_name,
            dtype=("|i1", "<i1"),
            shape=tuple(attributes["weight_shape_oihw"]),
            where=f"{where}.spec.weight",
        )
        _require(
            all(type(item) is int and -127 <= item <= 127 for item in _tensor_values(bundle, weight_name)),
            f"{where}.spec.weight contains a value outside signed W8 [-127,127]",
        )
        groups = attributes["groups"]
        if groups == 1:
            weight_order = "dense_oc_then_tap_h_then_tap_w_then_ic"
            weight_transform = "OIHW_to_OC_TAP_H_TAP_W_IC"
        else:
            _require(
                attributes["weight_shape_oihw"][1] == 1
                and groups == attributes["weight_shape_oihw"][0],
                f"{where} is neither dense nor depthwise",
            )
            weight_order = "depthwise_tap_h_then_tap_w_then_channel"
            weight_transform = "OIHW_to_TAP_H_TAP_W_CHANNEL"
        bindings.append(
            _tensor_binding(
                semantic_role="weight",
                record=weight,
                source_axis=None,
                target_storage="WEIGHT_IMAGE",
                target_record_type=None,
                target_field="weight_bytes",
                target_order=weight_order,
                transformation=weight_transform,
            )
        )

        bias_name = _tensor_reference(spec, "bias", f"{where}.spec")
        _require(
            bias_name == f"graph.nodes.{index}.spec.bias",
            f"{where}.spec.bias tensor name changed",
        )
        bias = _expect_tensor(
            bundle, bias_name, dtype="<i4", shape=(cout,), where=f"{where}.spec.bias"
        )
        if op == "conv2d":
            bindings.append(
                _tensor_binding(
                    semantic_role="bias",
                    record=bias,
                    source_axis=0,
                    target_storage="PARAMETER_RECORD",
                    target_record_type="AFFINE_OC",
                    target_field="bias",
                    target_order="output_channel_ascending",
                )
            )
            bindings.extend(
                _validate_requant(
                    bundle,
                    spec.get("requant"),
                    where=f"{where}.spec.requant",
                    expected_axis=1,
                    shape=(cout,),
                    expected_prefix=f"graph.nodes.{index}.spec.requant",
                    target_record_type="AFFINE_OC",
                    target_order="output_channel_ascending",
                )
            )
        else:
            frequency_groups = attributes["frequency_groups"]
            _require(frequency_groups == 5, f"{where}.spec.frequency_groups must be 5")
            bindings.append(
                _tensor_binding(
                    semantic_role="bias",
                    record=bias,
                    source_axis=0,
                    target_storage="PARAMETER_RECORD",
                    target_record_type="SSN_CG",
                    target_field="offset",
                    target_order="group_major_g_then_channel_c",
                    transformation=(
                        "broadcast_bias[c]_over_g_for_"
                        "target[g][c]=offset[c][g]+bias[c]*multiplier[c][g]"
                    ),
                )
            )
            ssn_records: dict[str, bundle_reader.TensorRecord] = {}
            for field, dtype in (("multiplier", "<i4"), ("offset", "<i8"), ("shift", "<i4")):
                tensor_name = _tensor_reference(spec, field, f"{where}.spec")
                expected_name = f"graph.nodes.{index}.spec.{field}"
                _require(
                    tensor_name == expected_name,
                    f"{where}.spec.{field}.tensor must be {expected_name!r}",
                )
                record = _expect_tensor(
                    bundle,
                    tensor_name,
                    dtype=dtype,
                    shape=(cout, frequency_groups),
                    where=f"{where}.spec.{field}",
                )
                ssn_records[field] = record
                if field == "shift":
                    _require(
                        all(type(item) is int and 0 <= item <= 63 for item in _tensor_values(bundle, tensor_name)),
                        f"{where}.spec.shift values must be in [0,63]",
                    )
                bindings.append(
                    _tensor_binding(
                        semantic_role=f"ssn_{field}",
                        record=record,
                        source_axis=0,
                        target_storage="PARAMETER_RECORD",
                        target_record_type="SSN_CG",
                        target_field=field,
                        target_order="group_major_g_then_channel_c",
                        transformation=(
                            "transpose_and_fold_target[g][c]="
                            "offset[c][g]+bias[c]*multiplier[c][g]"
                            if field == "offset"
                            else "transpose_source[c][g]_to_target[g][c]"
                        ),
                    )
                )
            bias_values = _tensor_values(bundle, bias.name)
            multiplier_values = _tensor_values(bundle, ssn_records["multiplier"].name)
            offset_values = _tensor_values(bundle, ssn_records["offset"].name)
            for channel in range(cout):
                for group in range(frequency_groups):
                    source_index = channel * frequency_groups + group
                    folded = int(offset_values[source_index]) + int(bias_values[channel]) * int(
                        multiplier_values[source_index]
                    )
                    _require(
                        -(1 << 63) <= folded < (1 << 63),
                        f"{where} folded SSN offset overflows signed INT64 at c={channel}, g={group}",
                    )

    elif op == "avg_pool2d":
        _require_exact_keys(
            spec,
            {
                "type", "kernel_size", "stride", "padding", "divisor_override",
                "input_quant", "output_quant", "requant",
            },
            f"{where}.spec",
        )
        _require(spec.get("type") == "PoolSpec", f"{where}.spec.type must be PoolSpec")
        bindings.extend(
            _validate_requant(
                bundle,
                spec.get("requant"),
                where=f"{where}.spec.requant",
                expected_axis=None,
                shape=(),
                expected_prefix=f"graph.nodes.{index}.spec.requant",
                target_record_type="SCALE",
                target_order="singleton",
            )
        )
        divisor = _plain_int(
            spec.get("divisor_override"), f"{where}.spec.divisor_override", minimum=1
        )
        bindings.append(
            _literal_binding(
                semantic_role="divisor",
                value=divisor,
                source_dtype="uint8",
                target_record_type="SCALE",
                target_field="divisor",
                target_order="singleton",
            )
        )

    elif op == "add":
        _require_exact_keys(
            spec,
            {"type", "input_quants", "output_quant", "requants", "relu"},
            f"{where}.spec",
        )
        _require(spec.get("type") == "AddSpec", f"{where}.spec.type must be AddSpec")
        input_quants = _sequence(spec.get("input_quants"), f"{where}.spec.input_quants")
        requants = _sequence(spec.get("requants"), f"{where}.spec.requants")
        _require(
            len(input_quants) == len(inputs) == len(requants),
            f"{where} RESADD input_quant/requant branch counts must match graph inputs",
        )
        # Output scale was appended first above.  Insert branch input scales in
        # graph-input order before it so the binding order mirrors branch IDs.
        output_binding = bindings.pop()
        for branch_id, (input_name, quant, expected_scale) in enumerate(
            zip(inputs, input_quants, expected_input_scales)
        ):
            _, binding = _validate_tensor_quant(
                bundle,
                quant,
                where=f"{where}.spec.input_quants[{branch_id}]",
                expected_axis=None,
                expected_qmin=-128,
                expected_qmax=127,
                scale_shape=(),
                semantic_role="input_quant_scale",
                expected_tensor=expected_scale,
                target_order="source_input_order_branch_ascending",
            )
            binding["branch_id"] = branch_id
            binding["input_tensor"] = input_name
            bindings.append(binding)
        bindings.append(output_binding)
        for branch_id, (input_name, requant) in enumerate(zip(inputs, requants)):
            bindings.extend(
                _validate_requant(
                    bundle,
                    requant,
                    where=f"{where}.spec.requants[{branch_id}]",
                    expected_axis=None,
                    shape=(),
                    expected_prefix=f"graph.nodes.{index}.spec.requants.{branch_id}",
                    target_record_type="SCALE",
                    target_order="source_input_order_branch_ascending",
                    branch_id=branch_id,
                    input_tensor=input_name,
                )
            )
            bindings.append(
                _literal_binding(
                    semantic_role="branch_id",
                    value=branch_id,
                    source_dtype="uint2",
                    target_record_type="SCALE",
                    target_field="branch_id",
                    target_order="source_input_order_branch_ascending",
                    branch_id=branch_id,
                )
            )

    elif op == "lut":
        _require_exact_keys(
            spec, {"type", "input_quant", "output_quant", "table"}, f"{where}.spec"
        )
        _require(spec.get("type") == "LUTSpec", f"{where}.spec.type must be LUTSpec")
        table_name = _tensor_reference(spec, "table", f"{where}.spec")
        expected_name = f"graph.nodes.{index}.spec.table"
        _require(table_name == expected_name, f"{where}.spec.table tensor name changed")
        table = _expect_tensor(
            bundle,
            table_name,
            dtype=("|i1", "<i1"),
            shape=(256,),
            where=f"{where}.spec.table",
        )
        bindings.append(
            _tensor_binding(
                semantic_role="lut_table",
                record=table,
                source_axis=None,
                target_storage="LUT_BACKING",
                target_record_type="LUT_META",
                target_field="lut_payload",
                target_order="lut_index_0_to_255",
            )
        )
    else:  # pragma: no cover - topology validation rejects this first.
        raise LoweringError(f"{where}.op {op!r} has no parameter binding contract")

    return _finalize_bindings(bindings), output_scale


def _pad_mode(attributes: Mapping[str, Any]) -> str:
    kernel_h, kernel_w = attributes["kernel_size"]
    dilation_h, dilation_w = attributes["dilation"]
    pad_h, pad_w = attributes["padding"]
    same_h = dilation_h * (kernel_h - 1) // 2
    same_w = dilation_w * (kernel_w - 1) // 2
    if (pad_h, pad_w) == (0, 0):
        return "VALID"
    if (pad_h, pad_w) == (same_h, same_w):
        return "SAME_ZERO"
    if pad_h == 0 and pad_w == same_w:
        return "VALID_H_SAME_W"
    raise LoweringError(
        f"convolution padding {[pad_h, pad_w]} has no ABI2 pad-mode representation"
    )


def _dilation_log2(attributes: Mapping[str, Any]) -> int:
    dilation = max(attributes["dilation"])
    _require(dilation > 0 and dilation & (dilation - 1) == 0, "dilation must be a power of two")
    value = int(math.log2(dilation))
    _require(value <= 3, "dilation_log2 exceeds ABI2 field width")
    return value


def _weight_layout_for_component(component: Mapping[str, Any]) -> tuple[dict[str, Any], int]:
    bindings = component["parameter_bindings"]
    weight_bindings = [item for item in bindings if item["semantic_role"] == "weight"]
    if not weight_bindings:
        return (
            {
                "kind": "NONE",
                "source_tensor": None,
                "source_layout": None,
                "source_shape": [],
                "target_layout": None,
                "target_shape": [],
                "mapping": None,
            },
            0,
        )
    _require(len(weight_bindings) == 1, "operator component has multiple weight bindings")
    binding = weight_bindings[0]
    source_shape = tuple(binding["source_shape"])
    _require(len(source_shape) == 4, "weight source layout must be OIHW")
    oc, ic_per_group, kernel_h, kernel_w = source_shape
    groups = component["attributes"]["groups"]
    logical_byte_count = oc * ic_per_group * kernel_h * kernel_w
    if groups == 1:
        layout = {
            "kind": "DENSE_OC_TAP_IC",
            "source_tensor": binding["tensor"],
            "source_layout": "OIHW",
            "source_shape": list(source_shape),
            "target_layout": "OC_TAP_H_TAP_W_IC",
            "target_shape": [oc, kernel_h, kernel_w, ic_per_group],
            "mapping": "target[oc][tap_h][tap_w][ic]=source[oc][ic][tap_h][tap_w]",
        }
    else:
        _require(
            ic_per_group == 1 and groups == oc,
            "only dense or depthwise weight layouts are supported",
        )
        layout = {
            "kind": "DEPTHWISE_TAP_CHANNEL",
            "source_tensor": binding["tensor"],
            "source_layout": "OIHW",
            "source_shape": list(source_shape),
            "target_layout": "TAP_H_TAP_W_CHANNEL",
            "target_shape": [kernel_h, kernel_w, oc],
            "mapping": "target[tap_h][tap_w][channel]=source[channel][0][tap_h][tap_w]",
        }
    return layout, logical_byte_count


def reorder_weight_values(
    source_values: Sequence[int], weight_layout: Mapping[str, Any]
) -> tuple[int, ...]:
    """Apply the frozen source-OIHW to logical weight-image permutation."""

    kind = weight_layout.get("kind")
    if kind == "NONE":
        _require(len(source_values) == 0, "NONE weight layout requires an empty source")
        return ()
    shape_value = weight_layout.get("source_shape")
    _require(
        isinstance(shape_value, list) and len(shape_value) == 4,
        "weight_layout.source_shape must be OIHW rank 4",
    )
    oc, ic_per_group, kernel_h, kernel_w = (
        _plain_int(value, f"weight_layout.source_shape[{index}]", minimum=1)
        for index, value in enumerate(shape_value)
    )
    expected_count = oc * ic_per_group * kernel_h * kernel_w
    _require(len(source_values) == expected_count, "weight source element count does not match OIHW")
    _require(
        all(type(value) is int and -127 <= value <= 127 for value in source_values),
        "weight values must be signed integers in [-127,127]",
    )

    result: list[int] = []
    if kind == "DENSE_OC_TAP_IC":
        for output_channel in range(oc):
            for tap_h in range(kernel_h):
                for tap_w in range(kernel_w):
                    for input_channel in range(ic_per_group):
                        source_index = (
                            ((output_channel * ic_per_group + input_channel) * kernel_h + tap_h)
                            * kernel_w
                            + tap_w
                        )
                        result.append(source_values[source_index])
    elif kind == "DEPTHWISE_TAP_CHANNEL":
        _require(ic_per_group == 1, "depthwise OIHW source must have I=1")
        for tap_h in range(kernel_h):
            for tap_w in range(kernel_w):
                for channel in range(oc):
                    source_index = (channel * kernel_h + tap_h) * kernel_w + tap_w
                    result.append(source_values[source_index])
    else:
        raise LoweringError(f"unknown weight layout kind {kind!r}")
    _require(len(result) == expected_count, "internal logical weight permutation lost elements")
    return tuple(result)


def materialize_logical_weight_bytes(
    bundle: bundle_reader.LoadedBundle, descriptor: Mapping[str, Any]
) -> bytes:
    """Return the exact logical-image bytes; never concatenate raw OIHW."""

    layout = _mapping(descriptor.get("weight_layout"), "descriptor.weight_layout")
    if layout.get("kind") == "NONE":
        _require(descriptor.get("logical_byte_count") == 0, "NONE weight layout must have zero bytes")
        return b""
    source_tensor = layout.get("source_tensor")
    _require(isinstance(source_tensor, str), "weight layout source_tensor must be a string")
    ordered = reorder_weight_values(_tensor_values(bundle, source_tensor), layout)
    _require(
        len(ordered) == descriptor.get("logical_byte_count"),
        "materialized weight bytes disagree with logical_byte_count",
    )
    return bytes(value & 0xFF for value in ordered)


def _baseline_name(role: str, expected: Mapping[str, Any]) -> str:
    if role == "head":
        return "header_conv5x5_bn_relu"
    if role == "classifier_depthwise":
        return "classifier_dw5x5_shift"
    if role == "classifier_project":
        return "classifier_pw_bn_relu"
    if role == "classifier_pool":
        return "classifier_gap_w"
    if role == "logits":
        return "classifier_fc_bias"

    block = expected["global_block"]
    transition = expected["transition_block"]
    if role == "transition":
        suffix = "transition_pw_bn_relu"
    elif role == "spatial_ssn":
        suffix = "transition_dw_h_ssn" if transition else "normal_dw_h_ssn"
    elif role == "frequency_pool":
        suffix = "transition_avgpool_h" if transition else "normal_avgpool_h"
    elif role == "temporal_silu":
        suffix = "transition_dw_w_bn_silu" if transition else "normal_dw_w_bn_silu"
    elif role == "pointwise":
        suffix = "transition_pw_f1" if transition else "normal_pw_f1"
    elif role == "residual":
        suffix = "transition_resadd_relu" if transition else "normal_resadd_relu"
    else:
        raise LoweringError(f"internal descriptor role has no baseline name: {role}")
    return f"b{block}_{suffix}"


def _abi_shape_projection(
    input_shapes: list[tuple[int, int, int]], output_shape: tuple[int, int, int]
) -> dict[str, int]:
    # RESADD broadcasts the F1 [C,1,W] branch over a full-H branch, so its ABI
    # Hin is the maximum dependency height rather than simply input[0].H.
    return {
        "cin": max(shape[0] for shape in input_shapes),
        "cout": output_shape[0],
        "hin": max(shape[1] for shape in input_shapes),
        "hout": output_shape[1],
        "width": max(shape[2] for shape in input_shapes),
        "expected_output_count": output_shape[0] * output_shape[1] * output_shape[2],
    }


def lower_bundle(bundle: bundle_reader.LoadedBundle) -> dict[str, Any]:
    """Return a deterministic JSON-serializable 69-op lowering manifest."""

    nodes = _validate_bundle_contract(bundle)
    shapes: dict[str, tuple[int, int, int]] = {"input": (1, 40, 101)}
    output_scales: dict[str, str | None] = {"input": None}
    node_attributes: list[dict[str, Any]] = []
    for index, node in enumerate(nodes):
        input_shapes = [shapes[name] for name in node["inputs"]]
        output_shape, attributes = _infer_node(bundle, node, index, input_shapes)
        parameter_bindings, output_scale = _build_parameter_bindings(
            bundle,
            node,
            index,
            [output_scales[name] for name in node["inputs"]],
            attributes,
        )
        shapes[node["name"]] = output_shape
        output_scales[node["name"]] = output_scale
        references = _collect_tensor_references(node["spec"])
        for reference in references:
            _record(bundle, reference, f"manifest.graph.nodes[{index}].spec")
        node_attributes.append(
            {
                "graph_node_index": index,
                "graph_node_name": node["name"],
                "graph_op": node["op"],
                "attributes": attributes,
                "parameter_bindings": parameter_bindings,
                "parameter_tensors": list(references),
            }
        )
    metadata_model = bundle.manifest["metadata"]["model"]
    graph_input_scale = _tensor_reference(
        _mapping(nodes[0]["spec"]["input_quant"], "manifest.graph.nodes[0].spec.input_quant"),
        "scale",
        "manifest.graph.nodes[0].spec.input_quant",
    )
    _require(
        _tensor_values(bundle, graph_input_scale) == (metadata_model["input"]["scale"],),
        "graph input quant scale does not equal metadata.model.input.scale",
    )
    logits_scale = output_scales["logits"]
    assert logits_scale is not None
    _require(
        _tensor_values(bundle, logits_scale) == (metadata_model["output"]["scale"],),
        "logits quant scale does not equal metadata.model.output.scale",
    )
    _require(shapes["logits"] == (12, 1, 1), "inferred graph output is not [N,12,1,1]")

    fusion_pairs = () if is_v3_bundle(bundle) else TEMPORAL_SILU_FUSION_PAIRS
    layout = graph_layout(bundle)
    fusion_by_temporal = dict(fusion_pairs)
    fused_lut_indices = {silu for _, silu in fusion_pairs}
    descriptors: list[dict[str, Any]] = []
    node_to_descriptor: list[dict[str, Any]] = []
    micro_checkpoints: list[dict[str, Any]] = []

    node_index = 0
    while node_index < len(nodes):
        if node_index in fused_lut_indices:
            raise LoweringError(f"internal fusion walk reached standalone LUT node {node_index}")
        expected = layout[node_index]
        role = expected["role"]
        component_indices = [node_index]
        descriptor_role = role
        fusion: dict[str, Any] = {"kind": "NONE", "absorbed_graph_node_indices": []}
        if node_index in fusion_by_temporal:
            silu_index = fusion_by_temporal[node_index]
            component_indices.append(silu_index)
            descriptor_role = "temporal_silu"
            fusion = {
                "kind": "TEMPORAL_SILU_LUT",
                "absorbed_graph_node_indices": [silu_index],
                "pre_lut_graph_node_index": node_index,
                "pre_lut_tensor": nodes[node_index]["name"],
                "lut_graph_node_index": silu_index,
                "output_tensor": nodes[silu_index]["name"],
            }

        descriptor_index = len(descriptors)
        first = nodes[component_indices[0]]
        last = nodes[component_indices[-1]]
        input_tensors = list(first["inputs"])
        input_shapes = [shapes[name] for name in input_tensors]
        output_shape = shapes[last["name"]]
        parameters = sorted(
            {
                tensor
                for component_index in component_indices
                for tensor in node_attributes[component_index]["parameter_tensors"]
            }
        )
        phase_barrier, swap_on_done = _ROLE_SCHEDULE[descriptor_role]
        abi_projection = _abi_shape_projection(input_shapes, output_shape)
        primary_attributes = node_attributes[component_indices[0]]["attributes"]
        weight_layout, logical_byte_count = _weight_layout_for_component(
            node_attributes[component_indices[0]]
        )
        if first["op"] in ("conv2d", "ssn_conv2d"):
            abi_projection.update(
                {
                    "kernel_h": primary_attributes["kernel_size"][0],
                    "kernel_w": primary_attributes["kernel_size"][1],
                    "stride_h": primary_attributes["stride"][0],
                    "stride_w": primary_attributes["stride"][1],
                    "pad_mode": _pad_mode(primary_attributes),
                    "dilation_log2": _dilation_log2(primary_attributes),
                }
            )
            if primary_attributes.get("causal_w", False):
                abi_projection["causal_w"] = True
        descriptor = {
            "descriptor_index": descriptor_index,
            "descriptor_name": _baseline_name(descriptor_role, expected),
            "opcode": _ROLE_OPCODE[descriptor_role],
            "role": descriptor_role,
            "graph_node_indices": component_indices,
            "graph_node_names": [nodes[index]["name"] for index in component_indices],
            "graph_ops": [nodes[index]["op"] for index in component_indices],
            "input_tensors": [
                {"name": name, "shape_nchw": _shape_nchw(shapes[name])}
                for name in input_tensors
            ],
            "output_tensor": {"name": last["name"], "shape_nchw": _shape_nchw(output_shape)},
            "operator_components": [copy.deepcopy(node_attributes[index]) for index in component_indices],
            "parameter_tensors": parameters,
            "weight_layout": weight_layout,
            "logical_byte_count": logical_byte_count,
            "fusion": fusion,
            "abi_shape_projection": abi_projection,
            "schedule": {
                "phase_barrier": phase_barrier,
                "swap_on_done": swap_on_done,
                "last": descriptor_index == DESCRIPTOR_COUNT - 1,
            },
        }
        descriptors.append(descriptor)

        for component_position, component_index in enumerate(component_indices):
            if len(component_indices) == 1:
                provenance_role = "descriptor_output"
            elif component_position == 0:
                provenance_role = "fused_compute_pre_lut_checkpoint"
            else:
                provenance_role = "fused_descriptor_output"
            node_to_descriptor.append(
                {
                    "graph_node_index": component_index,
                    "graph_node_name": nodes[component_index]["name"],
                    "descriptor_index": descriptor_index,
                    "descriptor_name": descriptor["descriptor_name"],
                    "provenance_role": provenance_role,
                }
            )
        if len(component_indices) == 2:
            micro_checkpoints.append(
                {
                    "kind": "TEMPORAL_PRE_LUT",
                    "descriptor_index": descriptor_index,
                    "descriptor_name": descriptor["descriptor_name"],
                    "graph_node_index": node_index,
                    "tensor_name": nodes[node_index]["name"],
                    "shape_nchw": _shape_nchw(shapes[nodes[node_index]["name"]]),
                    "consumer_graph_node_index": component_indices[1],
                    "consumer_tensor_name": nodes[component_indices[1]]["name"],
                }
            )
        node_index = component_indices[-1] + 1

    _require(len(descriptors) == DESCRIPTOR_COUNT, "lowering did not produce exactly 69 descriptors")
    _require(len(node_to_descriptor) == len(nodes), "not every graph node has descriptor provenance")
    _require(
        [entry["graph_node_index"] for entry in node_to_descriptor] == list(range(len(nodes))),
        "node-to-descriptor provenance is not complete and ordered",
    )
    _require(len(micro_checkpoints) == len(fusion_pairs), "lowering pre-LUT checkpoints mismatch")
    barrier_count = sum(item["schedule"]["phase_barrier"] for item in descriptors)
    swap_count = sum(item["schedule"]["swap_on_done"] for item in descriptors)
    logical_weight_bytes = sum(item["logical_byte_count"] for item in descriptors)
    weighted_descriptor_count = sum(item["logical_byte_count"] > 0 for item in descriptors)
    last_indices = [item["descriptor_index"] for item in descriptors if item["schedule"]["last"]]
    _require(barrier_count == EXPECTED_BARRIER_COUNT, "lowered barrier count is not 44")
    _require(swap_count == EXPECTED_SWAP_COUNT, "lowered swap count is not 20")
    _require(last_indices == [68], "only descriptor d68 may set last")
    _require(logical_weight_bytes == (5536 if is_v3_bundle(bundle) else 6804), "logical W8 weight payload differs from supported profile")
    _require(weighted_descriptor_count == 44, "exactly 44 descriptors must consume weights")
    _require(
        all(
            not item["schedule"]["swap_on_done"] or item["schedule"]["phase_barrier"]
            for item in descriptors
        ),
        "swap_on_done without phase_barrier",
    )

    return {
        "format": IR_FORMAT,
        "version": IR_VERSION,
        "source": {
            "bundle_format": bundle.manifest["format"],
            "bundle_version": bundle.manifest["version"],
            "bundle_sha256": bundle.manifest["bundle_sha256"],
            "graph_type": bundle.manifest["graph"]["type"],
            "graph_node_count": len(nodes),
            "input_names": ["input"],
            "output_names": ["logits"],
            "activation_shape_source": "metadata input plus integer Conv/Pool/NCHW-broadcast formulas",
        },
        "lowering_contract": {
            "descriptor_count": DESCRIPTOR_COUNT,
            "fusion_policy": "only_frozen_temporal_to_silu_lut_pairs",
            "parameter_binding_policy": "explicit_ordered_source_to_target_bindings_per_component",
            "weight_layout_policy": "raw_OIHW_concatenation_forbidden_use_descriptor_weight_layout",
            "temporal_silu_fusion_pairs": [list(pair) for pair in fusion_pairs],
            "phase_barrier_count": barrier_count,
            "swap_on_done_count": swap_count,
            "weighted_descriptor_count": weighted_descriptor_count,
            "logical_weight_bytes": logical_weight_bytes,
            "last_descriptor_index": 68,
            "schedule_source": "reviewed_v1_full69_dependency_schedule",
            "not_assigned_in_this_stage": [
                "binary_descriptor_words",
                "buffer_addresses",
                "engine_selection",
                "parameter_record_addresses",
                "weight_addresses",
            ],
        },
        "descriptors": descriptors,
        "node_to_descriptor": node_to_descriptor,
        "micro_checkpoints": micro_checkpoints,
    }


def canonical_json_bytes(lowering: Mapping[str, Any], *, pretty: bool = True) -> bytes:
    """Serialize lowering output deterministically with exactly one final LF."""

    separators = None if pretty else (",", ":")
    text = json.dumps(
        lowering,
        ensure_ascii=False,
        allow_nan=False,
        indent=2 if pretty else None,
        separators=separators,
        sort_keys=True,
    )
    return (text + "\n").encode("utf-8")


def audit_v1_baseline(lowering: Mapping[str, Any], baseline_path: str | Path) -> dict[str, Any]:
    """Cross-check graph-derived IR against the existing A24 full69 schedule.

    This is a migration audit only.  It intentionally does not copy legacy A24
    numeric/fusion flags into the W8A8 IR.
    """

    path = Path(baseline_path).resolve()
    try:
        baseline_bytes = path.read_bytes()
        baseline = json.loads(baseline_bytes.decode("utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise LoweringError(f"cannot read baseline spec {path}: {exc}") from exc
    baseline_descriptors = _sequence(baseline.get("descriptors"), "baseline.descriptors")
    descriptors = _sequence(lowering.get("descriptors"), "lowering.descriptors")
    _require(len(baseline_descriptors) == DESCRIPTOR_COUNT, "baseline spec is not a 69-descriptor program")
    _require(len(descriptors) == DESCRIPTOR_COUNT, "lowering is not a 69-descriptor program")
    compared_fields = (
        "name/opcode/schedule",
        "cin/cout/hin/hout/width",
        "expected_output_count when present",
        "conv kernel/stride/pad/dilation",
        "frozen src/dst/aux routing and zero bases",
    )
    for index, (actual, expected) in enumerate(zip(descriptors, baseline_descriptors)):
        where = f"descriptor {index}"
        schedule = _mapping(actual["schedule"], f"{where}.schedule")
        projection = _mapping(actual["abi_shape_projection"], f"{where}.abi_shape_projection")
        if projection.get("causal_w", False):
            attributes = actual["operator_components"][0]["attributes"]
            kh, kw = attributes["kernel_size"]
            dh, dw = attributes["dilation"]
            ph, pw = attributes["padding"]
            _require(attributes.get("padding_before") == [ph, dw * (kw - 1)] and
                     attributes.get("padding_after") == [ph, 0] and
                     attributes["stride"][1] == 1 and kw in (3, 5),
                     f"{where} invalid graph-derived causal geometry")
        comparisons = {
            "name": (actual["descriptor_name"], expected.get("name")),
            "opcode": (actual["opcode"], expected.get("opcode")),
            "phase_barrier": (schedule["phase_barrier"], expected.get("phase_barrier", False)),
            "swap_on_done": (schedule["swap_on_done"], expected.get("swap_on_done", False)),
            "last": (schedule["last"], expected.get("last", False)),
            "cin": (projection["cin"], expected.get("cin")),
            "cout": (projection["cout"], expected.get("cout")),
            "hin": (projection["hin"], expected.get("hin")),
            "hout": (projection["hout"], expected.get("hout")),
            "width": (projection["width"], expected.get("width")),
        }
        # Source specs historically omit this derived count; generated
        # manifests contain it.  Check it whenever the selected baseline does.
        if "expected_output_count" in expected:
            comparisons["expected_output_count"] = (
                projection["expected_output_count"],
                expected["expected_output_count"],
            )
        if "kernel_h" in projection:
            comparisons.update(
                {
                    "kernel_h": (projection["kernel_h"], expected.get("kernel_h")),
                    "kernel_w": (projection["kernel_w"], expected.get("kernel_w")),
                    "stride_h": (projection["stride_h"], expected.get("stride_h")),
                    "stride_w": (projection["stride_w"], expected.get("stride_w")),
                    "pad": (projection["pad_mode"], expected.get("pad")),
                    "dilation_log2": (
                        projection["dilation_log2"],
                        expected.get("dilation_log2", 0),
                    ),
                }
            )
        for field, (actual_value, expected_value) in comparisons.items():
            _require(
                actual_value == expected_value,
                f"{where} baseline {field} mismatch: IR={actual_value!r}, baseline={expected_value!r}",
            )
        _require(expected.get("engine") == "NFU", f"{where} baseline is not all-NFU")
        role = actual.get("role")
        _require(role in _ROLE_BUFFER_ROUTE, f"{where} has no frozen buffer route")
        expected_src, expected_dst, expected_aux = _ROLE_BUFFER_ROUTE[role]
        route_comparisons = {
            "src": (expected.get("src"), expected_src),
            "dst": (expected.get("dst"), expected_dst),
            "aux": (expected.get("aux"), expected_aux),
            "src_base": (expected.get("src_base"), 0),
            "dst_base": (expected.get("dst_base"), 0),
        }
        for field, (baseline_value, frozen_value) in route_comparisons.items():
            _require(
                baseline_value == frozen_value,
                f"{where} baseline {field} is not the frozen route: "
                f"baseline={baseline_value!r}, frozen={frozen_value!r}",
            )
    return {
        "status": "PASS",
        "baseline_path": str(path),
        "baseline_file_sha256": hashlib.sha256(baseline_bytes).hexdigest(),
        "descriptor_count": DESCRIPTOR_COUNT,
        "fields_checked": list(compared_fields),
        "numeric_flags_imported": False,
    }


def audit_golden_shapes(
    lowering: Mapping[str, Any], golden: bundle_reader.LoadedBundle
) -> dict[str, Any]:
    """Cross-check all 81 inferred shapes against an optional golden bundle."""

    metadata = _mapping(golden.manifest.get("metadata"), "golden.metadata")
    _require(metadata.get("format") == "bcresnet_integer_golden_v1", "golden bundle format mismatch")
    samples = _plain_int(metadata.get("num_samples"), "golden.metadata.num_samples", minimum=1)
    captures = _sequence(metadata.get("node_captures"), "golden.metadata.node_captures")
    node_count = lowering["source"]["graph_node_count"]
    _require(node_count in (69, 81) and len(captures) == node_count, "golden node count differs from lowering")
    provenance = _sequence(lowering.get("node_to_descriptor"), "lowering.node_to_descriptor")
    descriptors = _sequence(lowering.get("descriptors"), "lowering.descriptors")
    shape_by_node: dict[int, list[int | None]] = {}
    for item in descriptors:
        for component in item["operator_components"]:
            node_index = component["graph_node_index"]
            # The component output is either the descriptor output or a fused
            # checkpoint.  Resolve it through the descriptor's graph names.
            if node_index == item["graph_node_indices"][-1]:
                shape_by_node[node_index] = item["output_tensor"]["shape_nchw"]
            else:
                checkpoint = next(
                    entry for entry in lowering["micro_checkpoints"] if entry["graph_node_index"] == node_index
                )
                shape_by_node[node_index] = checkpoint["shape_nchw"]
    # Standalone descriptor components account for their own output shapes.
    for item in descriptors:
        if len(item["graph_node_indices"]) == 1:
            shape_by_node[item["graph_node_indices"][0]] = item["output_tensor"]["shape_nchw"]
    _require(len(provenance) == node_count, "lowering provenance count mismatch")
    _require(len(shape_by_node) == node_count, "lowering inferred shape count mismatch")
    for index, capture_value in enumerate(captures):
        capture = _mapping(capture_value, f"golden.metadata.node_captures[{index}]")
        expected_shape = shape_by_node[index]
        actual_shape = capture.get("shape")
        _require(
            isinstance(actual_shape, list) and len(actual_shape) == 4 and actual_shape[0] == samples,
            f"golden capture {index} has invalid batch shape",
        )
        _require(
            actual_shape[1:] == expected_shape[1:],
            f"golden capture {index} shape mismatch: inferred={expected_shape}, golden={actual_shape}",
        )
        _require(capture.get("index") == index, f"golden capture {index} index mismatch")
        _require(
            capture.get("node") == provenance[index]["graph_node_name"],
            f"golden capture {index} node-name mismatch",
        )
    manifest_path = golden.root / bundle_reader.MANIFEST_FILENAME
    try:
        manifest_bytes = manifest_path.read_bytes()
    except OSError as exc:
        raise LoweringError(f"cannot read exact golden manifest bytes: {exc}") from exc
    return {
        "status": "PASS",
        "capture_count": GRAPH_NODE_COUNT,
        "sample_count": samples,
        "golden_manifest_sha256": hashlib.sha256(manifest_bytes).hexdigest(),
        "golden_bundle_sha256": golden.manifest["bundle_sha256"],
    }


def build_production_attestation(
    lowering: Mapping[str, Any],
    canonical_bundle: bundle_reader.LoadedBundle,
    baseline_audit: Mapping[str, Any],
    golden_audit: Mapping[str, Any],
) -> dict[str, Any]:
    """Build a separate PASS attestation without mutating canonical-only IR."""

    _require(baseline_audit.get("status") == "PASS", "baseline audit did not pass")
    _require(golden_audit.get("status") == "PASS", "golden audit did not pass")
    manifest_path = canonical_bundle.root / bundle_reader.MANIFEST_FILENAME
    try:
        canonical_manifest_bytes = manifest_path.read_bytes()
    except OSError as exc:
        raise LoweringError(f"cannot read exact canonical manifest bytes: {exc}") from exc
    compact_ir = canonical_json_bytes(lowering, pretty=False)
    return {
        "format": "kws_npu_w8a8_lowering_attestation",
        "version": 1,
        "status": "PASS",
        "canonical_source": {
            "bundle_sha256": canonical_bundle.manifest["bundle_sha256"],
            "manifest_sha256": hashlib.sha256(canonical_manifest_bytes).hexdigest(),
        },
        "lowering_ir": {
            "format": lowering["format"],
            "version": lowering["version"],
            "sha256": hashlib.sha256(compact_ir).hexdigest(),
            "hash_encoding": "sorted compact UTF-8 JSON plus one LF",
        },
        "baseline_audit": copy.deepcopy(dict(baseline_audit)),
        "golden_shape_audit": copy.deepcopy(dict(golden_audit)),
    }


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Lower a canonical 81-node BC-ResNet W8A8 bundle to deterministic 69-op JSON IR."
    )
    parser.add_argument("bundle", type=Path, help="canonical bundle directory")
    parser.add_argument("--output", "-o", type=Path, help="write JSON to this file instead of stdout")
    parser.add_argument(
        "--baseline-spec",
        type=Path,
        help="optionally audit names/opcodes/shapes/schedule against the legacy full69 spec",
    )
    parser.add_argument(
        "--golden-bundle",
        type=Path,
        help="optionally audit all inferred activation shapes against its 81 captures",
    )
    parser.add_argument(
        "--audit-report",
        type=Path,
        help="write production PASS attestation; requires both baseline and golden audits",
    )
    parser.add_argument("--compact", action="store_true", help="emit canonical compact JSON")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _build_arg_parser().parse_args(argv)
    try:
        both_audits = args.baseline_spec is not None and args.golden_bundle is not None
        _require(
            (args.audit_report is None and not both_audits)
            or (args.audit_report is not None and both_audits),
            "--baseline-spec and --golden-bundle together require --audit-report; "
            "--audit-report requires both audits",
        )
        bundle = bundle_reader.load_bundle(args.bundle)
        lowering = lower_bundle(bundle)
        baseline_result: dict[str, Any] | None = None
        golden_result: dict[str, Any] | None = None
        if args.baseline_spec is not None:
            baseline_result = audit_v1_baseline(lowering, args.baseline_spec)
        if args.golden_bundle is not None:
            golden_result = audit_golden_shapes(
                lowering, bundle_reader.load_bundle(args.golden_bundle)
            )
        encoded = canonical_json_bytes(lowering, pretty=not args.compact)
        audit_encoded: bytes | None = None
        if args.audit_report is not None:
            assert baseline_result is not None and golden_result is not None
            attestation = build_production_attestation(
                lowering, bundle, baseline_result, golden_result
            )
            attestation["lowering_ir"]["emitted_sha256"] = hashlib.sha256(encoded).hexdigest()
            attestation["lowering_ir"]["emitted_encoding"] = (
                "compact sorted UTF-8 JSON plus one LF"
                if args.compact
                else "pretty sorted UTF-8 JSON plus one LF"
            )
            audit_encoded = canonical_json_bytes(
                attestation,
                pretty=True,
            )
            if args.output is not None:
                _require(
                    args.output.resolve() != args.audit_report.resolve(),
                    "--output and --audit-report must name different files",
                )
        if args.output is None:
            sys.stdout.write(encoded.decode("utf-8"))
        else:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_bytes(encoded)
        if args.audit_report is not None:
            assert audit_encoded is not None
            args.audit_report.parent.mkdir(parents=True, exist_ok=True)
            args.audit_report.write_bytes(audit_encoded)
    except (bundle_reader.BundleError, LoweringError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
