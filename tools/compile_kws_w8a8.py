#!/usr/bin/env python3
"""Compile the canonical BC-ResNet W8A8 graph into one ABI-2 program image.

This is the model-specific compiler stage.  It consumes only a strictly
validated canonical tensor bundle, the exact output of ``lower_bundle()``, and
the control-only buffer schedule audited from ``kws_nfu69.json``.  Legacy A24
weights, parameters, fusion flags, and descriptor addresses are never read.

The resulting production program uses the frozen hybrid engine policy: dense
CONV2D/PWCONV/FC descriptors are dispatched to Macro-CIM, while depthwise,
pool, residual and copy operators are dispatched to the NFU.  Every image is
checked by the generic banked-image packer and by the generated ABI-2 validator
before it can be written.
"""

from __future__ import annotations

import argparse
import copy
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import sys
from typing import Any, Mapping, Sequence
import uuid


ROOT = Path(__file__).resolve().parents[1]
GENERATED_ABI2 = ROOT / "generated" / "abi2"
for _path in (ROOT / "tools", GENERATED_ABI2):
    if str(_path) not in sys.path:
        sys.path.insert(0, str(_path))

try:
    import gen_npu_image_v2 as image_packer
    import kws_npu_abi2 as abi
    import lower_kws_w8a8 as lowering_mod
    import w8a8_bundle_reader as bundle_reader
except ModuleNotFoundError as exc:  # pragma: no cover - installation failure
    raise RuntimeError(
        "W8A8 compiler dependencies are missing; generate ABI-2 bindings first"
    ) from exc


PROGRAM_FORMAT = "kws_npu_w8a8_abi2_program"
PROGRAM_VERSION = 1
REPORT_FORMAT = "kws_npu_w8a8_abi2_program_report"
REPORT_VERSION = 1
PROGRAM_REPORT_FILENAME = "program_report.json"
PRODUCTION_DESCRIPTOR_COUNT = 69
PRODUCTION_RAW_WEIGHT_BYTES = 6804
PRODUCTION_WEIGHT_IMAGE_BYTES = 6864
PRODUCTION_PARAMETER_RECORDS = 1700
PRODUCTION_LUT_BYTES = 3072
PRODUCTION_CIM_DESCRIPTOR_COUNT = 19
PRODUCTION_NFU_DESCRIPTOR_COUNT = 50

_WEIGHTED_OPS = frozenset(("CONV2D", "PWCONV", "DWCONV", "FC"))
_CIM_DENSE_OPS = frozenset(("CONV2D", "PWCONV", "FC"))
_NFU_OPS = frozenset(("DWCONV", "AVGPOOL_H", "GAP_W", "RESADD", "COPY"))
_POOL_OPS = frozenset(("AVGPOOL_H", "GAP_W"))
_INT32_MIN = -(1 << 31)
_INT32_MAX = (1 << 31) - 1
_INT64_MIN = -(1 << 63)
_INT64_MAX = (1 << 63) - 1


class ProgramCompileError(ValueError):
    """The audited inputs cannot form the frozen production W8A8 program."""


@dataclass(frozen=True)
class CompiledProgram:
    descriptor_bytes: bytes
    logical_weight_bytes: bytes
    global_parameter_record_bytes: bytes
    lut_bytes: bytes
    embedded_metadata: Mapping[str, Any]
    production_attestation: Mapping[str, Any]
    production_attestation_bytes: bytes
    program_report: Mapping[str, Any]
    program_report_bytes: bytes
    packed_image: image_packer.PackedImage


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise ProgramCompileError(message)


def _engine_for_opcode(opcode: str) -> str:
    """Return the production engine; dense work may never silently fall back."""
    if opcode in _CIM_DENSE_OPS:
        return "CIM"
    if opcode in _NFU_OPS:
        return "NFU"
    raise ProgramCompileError(f"no production engine policy for opcode {opcode!r}")


def _plain_int(value: Any, where: str, *, minimum: int | None = None) -> int:
    if type(value) is not int or (minimum is not None and value < minimum):
        suffix = "" if minimum is None else f" >= {minimum}"
        raise ProgramCompileError(f"{where} must be an integer{suffix}, got {value!r}")
    return value


def _mapping(value: Any, where: str) -> Mapping[str, Any]:
    if not isinstance(value, Mapping):
        raise ProgramCompileError(f"{where} must be an object")
    return value


def _sequence(value: Any, where: str) -> list[Any]:
    if not isinstance(value, list):
        raise ProgramCompileError(f"{where} must be an array")
    return value


def _align_up(value: int, alignment: int) -> int:
    _require(alignment > 0 and alignment & (alignment - 1) == 0, "invalid alignment")
    return (value + alignment - 1) & ~(alignment - 1)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _canonical_json_bytes(value: Mapping[str, Any]) -> bytes:
    try:
        return abi.canonical_json_bytes(dict(value))
    except (TypeError, ValueError, abi.AbiError) as exc:
        raise ProgramCompileError(f"object is not canonical-JSON encodable: {exc}") from exc


def _strict_object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ProgramCompileError(f"JSON contains duplicate key {key!r}")
        result[key] = value
    return result


def _reject_constant(value: str) -> None:
    raise ProgramCompileError(f"JSON contains non-finite value {value}")


def _load_baseline(path: str | Path) -> tuple[Mapping[str, Any], bytes, Path]:
    resolved = Path(path).expanduser().resolve()
    try:
        raw = resolved.read_bytes()
        decoded = json.loads(
            raw.decode("utf-8"),
            object_pairs_hook=_strict_object,
            parse_constant=_reject_constant,
        )
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ProgramCompileError(f"cannot load control schedule {resolved}: {exc}") from exc
    return _mapping(decoded, "baseline"), raw, resolved


def _bundle_manifest_snapshot(
    bundle: bundle_reader.LoadedBundle, where: str
) -> tuple[bundle_reader.LoadedBundle, bytes, str]:
    """Freeze and authenticate the exact manifest used by this compilation.

    ``LoadedBundle.manifest`` is only shallowly immutable.  Comparing its full
    object tree with the on-disk, digest-authenticated manifest prevents a
    caller from mutating a nested graph object after ``load_bundle()``.  The
    returned bytes/hash are the sole source identity used afterwards; no late
    disk read is allowed to relabel an already compiled in-memory graph.
    """

    try:
        authenticated = bundle_reader.load_bundle(bundle.root)
    except bundle_reader.BundleError as exc:
        raise ProgramCompileError(f"cannot authenticate {where} from its root: {exc}") from exc
    try:
        manifest_path = bundle.root / bundle_reader.MANIFEST_FILENAME
        raw = manifest_path.read_bytes()
        decoded = json.loads(
            raw.decode("utf-8"),
            object_pairs_hook=_strict_object,
            parse_constant=_reject_constant,
        )
        digest_text = (bundle.root / bundle_reader.MANIFEST_HASH_FILENAME).read_text(
            encoding="ascii"
        )
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ProgramCompileError(f"cannot snapshot {where} manifest: {exc}") from exc
    decoded = _mapping(decoded, f"{where}.manifest")
    _require(
        decoded == dict(authenticated.manifest),
        f"{where} disk manifest changed during authenticated reload",
    )
    _require(
        dict(bundle.manifest) == dict(authenticated.manifest),
        f"{where} LoadedBundle manifest tree differs from its authenticated disk snapshot",
    )
    fields = digest_text.strip().split()
    _require(len(fields) in (1, 2), f"{where} manifest.sha256 syntax is invalid")
    expected = fields[0].lower()
    _require(len(expected) == 64, f"{where} manifest.sha256 digest is invalid")
    try:
        int(expected, 16)
    except ValueError as exc:
        raise ProgramCompileError(f"{where} manifest.sha256 digest is invalid") from exc
    if len(fields) == 2:
        _require(
            fields[1].lstrip("*") == bundle_reader.MANIFEST_FILENAME,
            f"{where} manifest.sha256 names the wrong file",
        )
    actual = _sha256(raw)
    _require(actual == expected, f"{where} exact manifest digest changed after load_bundle")
    supplied_records = [
        (record.name, record.file, record.dtype, record.shape, record.nbytes, record.sha256)
        for record in bundle.records
    ]
    authenticated_records = [
        (record.name, record.file, record.dtype, record.shape, record.nbytes, record.sha256)
        for record in authenticated.records
    ]
    _require(
        supplied_records == authenticated_records,
        f"{where} LoadedBundle tensor records differ from authenticated disk snapshot",
    )
    for name in authenticated.names:
        try:
            supplied_payload = bundle.read_bytes(name)
        except (KeyError, bundle_reader.BundleError) as exc:
            raise ProgramCompileError(f"{where} LoadedBundle cannot read tensor {name!r}") from exc
        _require(
            supplied_payload == authenticated.read_bytes(name),
            f"{where} LoadedBundle payload {name!r} differs from authenticated disk snapshot",
        )
    # ``authenticated`` is a new private object whose manifest/payload
    # containers are not shared with the caller.  Use only this snapshot for
    # lowering, allocation, and all subsequent source claims.
    return authenticated, raw, actual


def _validate_ids(model_id: int, program_id: int) -> None:
    for name, value in (("model_id", model_id), ("program_id", program_id)):
        _plain_int(value, name, minimum=0)
        _require(value <= 0xFFFFFFFF, f"{name} must fit uint32")


def _required_signed_bits(lower: int, upper: int) -> int:
    _require(type(lower) is int and type(upper) is int and lower <= upper, "invalid interval")
    bits = 1
    while lower < -(1 << (bits - 1)) or upper > (1 << (bits - 1)) - 1:
        bits += 1
    return bits


def _interval(lower: int, upper: int) -> dict[str, int]:
    return {
        "lower": lower,
        "upper": upper,
        "required_signed_bits": _required_signed_bits(lower, upper),
    }


def _require_interval_bits(interval: Mapping[str, int], bits: int, where: str) -> None:
    if interval["required_signed_bits"] > bits:
        raise ProgramCompileError(
            f"{where} needs {interval['required_signed_bits']} signed bits, limit is {bits}: "
            f"[{interval['lower']},{interval['upper']}]"
        )


def _multiply_interval(lower: int, upper: int, multiplier: int) -> tuple[int, int]:
    a = lower * multiplier
    b = upper * multiplier
    return (min(a, b), max(a, b))


def _a8_weighted_dot_interval(weights: Sequence[int]) -> tuple[int, int]:
    lower = 0
    upper = 0
    for weight in weights:
        _require(type(weight) is int and -127 <= weight <= 127, "weight is outside W8 [-127,127]")
        if weight >= 0:
            lower += -128 * weight
            upper += 127 * weight
        else:
            lower += 127 * weight
            upper += -128 * weight
    return lower, upper


def _binding_list(component: Mapping[str, Any], where: str) -> list[Mapping[str, Any]]:
    raw = _sequence(component.get("parameter_bindings"), f"{where}.parameter_bindings")
    result: list[Mapping[str, Any]] = []
    for index, value in enumerate(raw):
        binding = _mapping(value, f"{where}.parameter_bindings[{index}]")
        _require(
            binding.get("binding_index") == index,
            f"{where}.parameter_bindings ordering/index was changed at {index}",
        )
        result.append(binding)
    return result


def _require_role_sequence(
    bindings: Sequence[Mapping[str, Any]], expected: Sequence[str], where: str
) -> None:
    actual = [binding.get("semantic_role") for binding in bindings]
    _require(actual == list(expected), f"{where} binding role/order mismatch: {actual!r}")


def _tensor_values(
    bundle: bundle_reader.LoadedBundle,
    binding: Mapping[str, Any],
    *,
    role: str,
    record_type: str | None,
    field: str,
    order: str,
    where: str,
) -> tuple[int | float, ...]:
    _require(binding.get("semantic_role") == role, f"{where} semantic_role mismatch")
    _require(binding.get("source_kind") == "tensor", f"{where} must bind a tensor")
    _require(binding.get("target_record_type") == record_type, f"{where} record type mismatch")
    _require(binding.get("target_field") == field, f"{where} target field mismatch")
    _require(binding.get("target_order") == order, f"{where} target order mismatch")
    tensor_name = binding.get("tensor")
    _require(isinstance(tensor_name, str) and tensor_name, f"{where}.tensor is invalid")
    try:
        record = bundle.record(tensor_name)
        values = bundle.read_values(tensor_name)
    except KeyError as exc:
        raise ProgramCompileError(f"{where} references a missing tensor {tensor_name!r}") from exc
    _require(record.dtype == binding.get("source_dtype"), f"{where} dtype metadata mismatch")
    _require(list(record.shape) == binding.get("source_shape"), f"{where} shape metadata mismatch")
    return values


def _int_tensor_values(*args: Any, **kwargs: Any) -> tuple[int, ...]:
    values = _tensor_values(*args, **kwargs)
    _require(all(type(value) is int for value in values), f"{kwargs.get('where')} is not integer")
    return tuple(int(value) for value in values)


def _literal_value(
    binding: Mapping[str, Any],
    *,
    role: str,
    record_type: str,
    field: str,
    order: str,
    where: str,
) -> int:
    _require(binding.get("semantic_role") == role, f"{where} semantic_role mismatch")
    _require(binding.get("source_kind") == "literal", f"{where} must bind a literal")
    _require(binding.get("tensor") is None, f"{where} literal must not name a tensor")
    _require(binding.get("target_record_type") == record_type, f"{where} record type mismatch")
    _require(binding.get("target_field") == field, f"{where} target field mismatch")
    _require(binding.get("target_order") == order, f"{where} target order mismatch")
    return _plain_int(binding.get("source_value"), f"{where}.source_value", minimum=0)


def _scalar(values: Sequence[int], where: str) -> int:
    _require(len(values) == 1, f"{where} must be scalar")
    return int(values[0])


def _weight_payload(
    bundle: bundle_reader.LoadedBundle,
    descriptor: Mapping[str, Any],
    component: Mapping[str, Any],
    where: str,
) -> tuple[bytes, tuple[int, ...]]:
    bindings = _binding_list(component, where)
    weight_binding = next(
        (binding for binding in bindings if binding.get("semantic_role") == "weight"), None
    )
    _require(weight_binding is not None, f"{where} has no weight binding")
    tensor_name = weight_binding.get("tensor")
    _require(isinstance(tensor_name, str), f"{where} weight tensor is invalid")
    source_values = tuple(int(value) for value in bundle.read_values(tensor_name))
    layout = _mapping(descriptor.get("weight_layout"), f"{where}.weight_layout")
    source_shape = layout.get("source_shape")
    _require(isinstance(source_shape, list) and len(source_shape) == 4, f"{where} OIHW shape invalid")
    cout, cin_per_group, kernel_h, kernel_w = (
        _plain_int(value, f"{where}.weight_shape[{index}]", minimum=1)
        for index, value in enumerate(source_shape)
    )
    if layout.get("kind") == "DENSE_OC_TAP_IC":
        abi_payload = abi.pack_weight_oihw(
            source_values, cout, cin_per_group, kernel_h, kernel_w
        )
        _require(layout.get("target_layout") == "OC_TAP_H_TAP_W_IC", f"{where} dense layout drift")
    elif layout.get("kind") == "DEPTHWISE_TAP_CHANNEL":
        _require(cin_per_group == 1, f"{where} depthwise source I must equal one")
        abi_payload = abi.pack_weight_depthwise_c1hw(
            source_values, cout, kernel_h, kernel_w
        )
        _require(layout.get("target_layout") == "TAP_H_TAP_W_CHANNEL", f"{where} DW layout drift")
    else:
        raise ProgramCompileError(f"{where} unsupported weight layout {layout.get('kind')!r}")
    lowering_payload = lowering_mod.materialize_logical_weight_bytes(bundle, descriptor)
    _require(abi_payload == lowering_payload, f"{where} ABI/lowering weight permutation mismatch")
    _require(len(abi_payload) == descriptor.get("logical_byte_count"), f"{where} weight byte count mismatch")
    return abi_payload, source_values


def _normal_affine_body(
    bundle: bundle_reader.LoadedBundle,
    component: Mapping[str, Any],
    cout: int,
    where: str,
) -> tuple[list[bytes], list[tuple[int, int, int]]]:
    bindings = _binding_list(component, where)
    _require_role_sequence(
        bindings,
        (
            "input_quant_scale", "output_quant_scale", "weight_quant_scale", "weight",
            "bias", "requant_multiplier", "requant_shift",
        ),
        where,
    )
    biases = _int_tensor_values(
        bundle, bindings[4], role="bias", record_type="AFFINE_OC", field="bias",
        order="output_channel_ascending", where=f"{where}.bias",
    )
    multipliers = _int_tensor_values(
        bundle, bindings[5], role="requant_multiplier", record_type="AFFINE_OC",
        field="multiplier", order="output_channel_ascending", where=f"{where}.multiplier",
    )
    shifts = _int_tensor_values(
        bundle, bindings[6], role="requant_shift", record_type="AFFINE_OC", field="shift",
        order="output_channel_ascending", where=f"{where}.shift",
    )
    _require(len(biases) == len(multipliers) == len(shifts) == cout, f"{where} affine Cout mismatch")
    records: list[bytes] = []
    triples: list[tuple[int, int, int]] = []
    for channel, (bias, multiplier, shift) in enumerate(zip(biases, multipliers, shifts)):
        try:
            records.append(
                abi.pack_parameter_record(
                    "AFFINE_OC", bias=bias, multiplier=multiplier, shift=shift, flags=0
                )
            )
        except abi.AbiError as exc:
            raise ProgramCompileError(f"{where} channel {channel}: {exc}") from exc
        triples.append((bias, multiplier, shift))
    return records, triples


def _ssn_body(
    bundle: bundle_reader.LoadedBundle,
    component: Mapping[str, Any],
    cout: int,
    where: str,
) -> tuple[list[bytes], list[dict[str, int]]]:
    bindings = _binding_list(component, where)
    _require_role_sequence(
        bindings,
        (
            "input_quant_scale", "output_quant_scale", "weight_quant_scale", "weight",
            "bias", "ssn_multiplier", "ssn_offset", "ssn_shift",
        ),
        where,
    )
    biases = _int_tensor_values(
        bundle, bindings[4], role="bias", record_type="SSN_CG", field="offset",
        order="group_major_g_then_channel_c", where=f"{where}.bias",
    )
    multipliers = _int_tensor_values(
        bundle, bindings[5], role="ssn_multiplier", record_type="SSN_CG", field="multiplier",
        order="group_major_g_then_channel_c", where=f"{where}.multiplier",
    )
    offsets = _int_tensor_values(
        bundle, bindings[6], role="ssn_offset", record_type="SSN_CG", field="offset",
        order="group_major_g_then_channel_c", where=f"{where}.offset",
    )
    shifts = _int_tensor_values(
        bundle, bindings[7], role="ssn_shift", record_type="SSN_CG", field="shift",
        order="group_major_g_then_channel_c", where=f"{where}.shift",
    )
    expected = cout * abi.SSN_GROUP_COUNT
    _require(len(biases) == cout, f"{where} SSN bias Cout mismatch")
    _require(
        len(multipliers) == len(offsets) == len(shifts) == expected,
        f"{where} SSN tensor shape/count mismatch",
    )
    records: list[bytes] = []
    values: list[dict[str, int]] = []
    # Source is [channel][group]; the ABI body is exactly group-major [g][c].
    for group in range(abi.SSN_GROUP_COUNT):
        for channel in range(cout):
            source_index = channel * abi.SSN_GROUP_COUNT + group
            multiplier = multipliers[source_index]
            shift = shifts[source_index]
            try:
                folded_offset = abi.ssn_fold_offset(
                    offsets[source_index], biases[channel], multiplier
                )
                records.append(
                    abi.pack_parameter_record(
                        "SSN_CG",
                        multiplier=multiplier,
                        offset=folded_offset,
                        shift=shift,
                        flags=0,
                    )
                )
            except abi.AbiError as exc:
                raise ProgramCompileError(f"{where} g={group} c={channel}: {exc}") from exc
            values.append(
                {
                    "group": group,
                    "channel": channel,
                    "multiplier": multiplier,
                    "shift": shift,
                    "offset_prime": folded_offset,
                }
            )
    return records, values


def _pool_body(
    bundle: bundle_reader.LoadedBundle,
    component: Mapping[str, Any],
    where: str,
) -> tuple[list[bytes], dict[str, int]]:
    bindings = _binding_list(component, where)
    _require_role_sequence(
        bindings,
        ("input_quant_scale", "output_quant_scale", "requant_multiplier", "requant_shift", "divisor"),
        where,
    )
    multiplier = _scalar(
        _int_tensor_values(
            bundle, bindings[2], role="requant_multiplier", record_type="SCALE",
            field="multiplier", order="singleton", where=f"{where}.multiplier",
        ),
        f"{where}.multiplier",
    )
    shift = _scalar(
        _int_tensor_values(
            bundle, bindings[3], role="requant_shift", record_type="SCALE", field="shift",
            order="singleton", where=f"{where}.shift",
        ),
        f"{where}.shift",
    )
    divisor = _literal_value(
        bindings[4], role="divisor", record_type="SCALE", field="divisor",
        order="singleton", where=f"{where}.divisor",
    )
    try:
        record = abi.pack_parameter_record(
            "SCALE", multiplier=multiplier, shift=shift, divisor=divisor, branch_id=0, flags=0
        )
    except abi.AbiError as exc:
        raise ProgramCompileError(f"{where}: {exc}") from exc
    return [record], {"multiplier": multiplier, "shift": shift, "divisor": divisor}


def _resadd_body(
    bundle: bundle_reader.LoadedBundle,
    descriptor: Mapping[str, Any],
    component: Mapping[str, Any],
    where: str,
) -> tuple[list[bytes], list[dict[str, int]]]:
    bindings = _binding_list(component, where)
    inputs = _sequence(descriptor.get("input_tensors"), f"{where}.input_tensors")
    branch_count = len(inputs)
    _require(branch_count in (2, 3), f"{where} RESADD requires two or three branches")
    expected_roles = ["input_quant_scale"] * branch_count + ["output_quant_scale"]
    for _ in range(branch_count):
        expected_roles.extend(("requant_multiplier", "requant_shift", "branch_id"))
    _require_role_sequence(bindings, expected_roles, where)
    for branch_id in range(branch_count):
        binding = bindings[branch_id]
        input_name = _mapping(inputs[branch_id], f"{where}.input_tensors[{branch_id}]").get("name")
        _require(binding.get("branch_id") == branch_id, f"{where} input branch order mismatch")
        _require(binding.get("input_tensor") == input_name, f"{where} input tensor/order mismatch")

    records: list[bytes] = []
    values: list[dict[str, int]] = []
    first = branch_count + 1
    for branch_id in range(branch_count):
        multiplier_binding, shift_binding, id_binding = bindings[first + branch_id * 3:first + branch_id * 3 + 3]
        input_name = _mapping(inputs[branch_id], f"{where}.input_tensors[{branch_id}]").get("name")
        for binding in (multiplier_binding, shift_binding, id_binding):
            _require(binding.get("branch_id") == branch_id, f"{where} branch binding order mismatch")
        _require(
            multiplier_binding.get("input_tensor") == shift_binding.get("input_tensor") == input_name,
            f"{where} requant source input/order mismatch",
        )
        multiplier = _scalar(
            _int_tensor_values(
                bundle, multiplier_binding, role="requant_multiplier", record_type="SCALE",
                field="multiplier", order="source_input_order_branch_ascending",
                where=f"{where}.branch[{branch_id}].multiplier",
            ),
            f"{where}.branch[{branch_id}].multiplier",
        )
        shift = _scalar(
            _int_tensor_values(
                bundle, shift_binding, role="requant_shift", record_type="SCALE", field="shift",
                order="source_input_order_branch_ascending",
                where=f"{where}.branch[{branch_id}].shift",
            ),
            f"{where}.branch[{branch_id}].shift",
        )
        encoded_branch = _literal_value(
            id_binding, role="branch_id", record_type="SCALE", field="branch_id",
            order="source_input_order_branch_ascending", where=f"{where}.branch[{branch_id}].id",
        )
        _require(encoded_branch == branch_id, f"{where} branch literal/order mismatch")
        try:
            records.append(
                abi.pack_parameter_record(
                    "SCALE", multiplier=multiplier, shift=shift, divisor=1,
                    branch_id=branch_id, flags=0,
                )
            )
        except abi.AbiError as exc:
            raise ProgramCompileError(f"{where} branch {branch_id}: {exc}") from exc
        values.append({"branch_id": branch_id, "multiplier": multiplier, "shift": shift})
    return records, values


def _lut_payload(
    bundle: bundle_reader.LoadedBundle,
    component: Mapping[str, Any],
    where: str,
) -> bytes:
    bindings = _binding_list(component, where)
    _require_role_sequence(bindings, ("input_quant_scale", "output_quant_scale", "lut_table"), where)
    values = _int_tensor_values(
        bundle, bindings[2], role="lut_table", record_type="LUT_META", field="lut_payload",
        order="lut_index_0_to_255", where=f"{where}.table",
    )
    _require(len(values) == 256 and all(-128 <= value <= 127 for value in values), f"{where} LUT is not A8[256]")
    return bytes(value & 0xFF for value in values)


def _weighted_numeric_proof(
    descriptor_index: int,
    descriptor: Mapping[str, Any],
    source_weights: Sequence[int],
    affine_values: Sequence[tuple[int, int, int]] | None,
    ssn_values: Sequence[Mapping[str, int]] | None,
) -> dict[str, Any]:
    projection = _mapping(descriptor.get("abi_shape_projection"), f"descriptor[{descriptor_index}].shape")
    cout = _plain_int(projection.get("cout"), "cout", minimum=1)
    _require(len(source_weights) % cout == 0, f"descriptor[{descriptor_index}] per-OC weight count mismatch")
    per_oc = len(source_weights) // cout
    channels: list[dict[str, Any]] = []
    max_acc_bits = 1
    max_num_bits = 1
    ssn_by_channel: dict[int, list[Mapping[str, int]]] = {}
    if ssn_values is not None:
        for value in ssn_values:
            ssn_by_channel.setdefault(value["channel"], []).append(value)

    for channel in range(cout):
        weights = source_weights[channel * per_oc:(channel + 1) * per_oc]
        dot_lower, dot_upper = _a8_weighted_dot_interval(weights)
        dot = _interval(dot_lower, dot_upper)
        _require_interval_bits(dot, 32, f"descriptor[{descriptor_index}] c={channel} MAC accumulator")
        max_acc_bits = max(max_acc_bits, dot["required_signed_bits"])
        channel_report: dict[str, Any] = {
            "channel": channel,
            "tap_count": per_oc,
            "dot_acc32": dot,
        }
        if affine_values is not None:
            bias, multiplier, shift = affine_values[channel]
            biased = _interval(dot_lower + bias, dot_upper + bias)
            _require_interval_bits(biased, 32, f"descriptor[{descriptor_index}] c={channel} biased ACC32")
            numerator_lower, numerator_upper = _multiply_interval(
                biased["lower"], biased["upper"], multiplier
            )
            numerator = _interval(numerator_lower, numerator_upper)
            _require_interval_bits(numerator, 64, f"descriptor[{descriptor_index}] c={channel} numerator")
            max_acc_bits = max(max_acc_bits, biased["required_signed_bits"])
            max_num_bits = max(max_num_bits, numerator["required_signed_bits"])
            channel_report.update(
                {
                    "bias": bias,
                    "biased_acc32": biased,
                    "multiplier": multiplier,
                    "shift": shift,
                    "numerator_int64": numerator,
                }
            )
        else:
            groups: list[dict[str, Any]] = []
            for record in sorted(ssn_by_channel[channel], key=lambda item: item["group"]):
                lower, upper = _multiply_interval(dot_lower, dot_upper, record["multiplier"])
                lower += record["offset_prime"]
                upper += record["offset_prime"]
                numerator = _interval(lower, upper)
                _require_interval_bits(
                    numerator, 64,
                    f"descriptor[{descriptor_index}] c={channel} g={record['group']} numerator",
                )
                max_num_bits = max(max_num_bits, numerator["required_signed_bits"])
                groups.append(
                    {
                        "group": record["group"],
                        "multiplier": record["multiplier"],
                        "shift": record["shift"],
                        "offset_prime": record["offset_prime"],
                        "numerator_int64": numerator,
                    }
                )
            _require(len(groups) == abi.SSN_GROUP_COUNT, f"descriptor[{descriptor_index}] SSN group proof incomplete")
            channel_report["groups"] = groups
        channels.append(channel_report)
    return {
        "kind": "SSN_WEIGHTED" if ssn_values is not None else "AFFINE_WEIGHTED",
        "input_interval": [-128, 127],
        "bias_stage": "folded_into_offset_prime_not_MAC" if ssn_values is not None else "added_before_multiplier",
        "channels": channels,
        "max_acc32_required_signed_bits": max_acc_bits,
        "max_numerator_required_signed_bits": max_num_bits,
        "architectural_output": "RNE_then_saturate_A8",
        "pre_lut_boundary": (
            "requantize_and_saturate_A8_before_LUT" if descriptor.get("fusion", {}).get("kind") == "TEMPORAL_SILU_LUT" else None
        ),
    }


def _pool_numeric_proof(descriptor_index: int, values: Mapping[str, int]) -> dict[str, Any]:
    divisor = values["divisor"]
    acc = _interval(-128 * divisor, 127 * divisor)
    _require_interval_bits(acc, 32, f"descriptor[{descriptor_index}] pool ACC32")
    lower, upper = _multiply_interval(acc["lower"], acc["upper"], values["multiplier"])
    numerator = _interval(lower, upper)
    _require_interval_bits(numerator, 64, f"descriptor[{descriptor_index}] pool numerator")
    return {
        "kind": "POOL_SCALE",
        "input_interval": [-128, 127],
        "window_elements": divisor,
        "acc32": acc,
        "multiplier": values["multiplier"],
        "shift": values["shift"],
        "divisor_field": divisor,
        "divisor_semantics": "window_metadata_only_multiplier_already_includes_division",
        "runtime_second_division": False,
        "numerator_int64": numerator,
        "max_acc32_required_signed_bits": acc["required_signed_bits"],
        "max_numerator_required_signed_bits": numerator["required_signed_bits"],
        "architectural_output": "RNE_then_saturate_A8",
    }


def _resadd_numeric_proof(descriptor_index: int, values: Sequence[Mapping[str, int]]) -> dict[str, Any]:
    common_shift = max(value["shift"] for value in values)
    raw_acc = _interval(-128 * len(values), 127 * len(values))
    _require_interval_bits(raw_acc, 32, f"descriptor[{descriptor_index}] RESADD raw ACC32")
    lower = 0
    upper = 0
    branches: list[dict[str, Any]] = []
    for value in values:
        term_lower, term_upper = _multiply_interval(-128, 127, value["multiplier"])
        left_shift = common_shift - value["shift"]
        term_lower <<= left_shift
        term_upper <<= left_shift
        term = _interval(term_lower, term_upper)
        _require_interval_bits(term, 64, f"descriptor[{descriptor_index}] RESADD branch numerator")
        lower += term_lower
        upper += term_upper
        branches.append(
            {
                "branch_id": value["branch_id"],
                "multiplier": value["multiplier"],
                "shift": value["shift"],
                "left_align_by": left_shift,
                "aligned_numerator_int64": term,
            }
        )
    numerator = _interval(lower, upper)
    _require_interval_bits(numerator, 64, f"descriptor[{descriptor_index}] RESADD summed numerator")
    return {
        "kind": "RESADD_COMMON_SHIFT",
        "input_interval_each_branch": [-128, 127],
        "raw_branch_sum_acc32": raw_acc,
        "common_shift": common_shift,
        "branches": branches,
        "summed_numerator_int64": numerator,
        "rounding_points": 1,
        "rounding": "RNE_after_aligned_sum",
        "max_acc32_required_signed_bits": raw_acc["required_signed_bits"],
        "max_numerator_required_signed_bits": max(
            [numerator["required_signed_bits"]]
            + [branch["aligned_numerator_int64"]["required_signed_bits"] for branch in branches]
        ),
        "architectural_output": "RNE_then_saturate_A8",
    }


def _kernel_code(size: int, where: str) -> str:
    codes = {1: "K1", 3: "K3", 5: "K5"}
    _require(size in codes, f"{where} kernel size {size} has no ABI code")
    return codes[size]


def _buffer_schedule(
    lowering: Mapping[str, Any], baseline: Mapping[str, Any]
) -> list[dict[str, Any]]:
    baseline_descriptors = _sequence(baseline.get("descriptors"), "baseline.descriptors")
    descriptors = _sequence(lowering.get("descriptors"), "lowering.descriptors")
    _require(len(baseline_descriptors) == len(descriptors) == PRODUCTION_DESCRIPTOR_COUNT, "schedule is not 69 descriptors")
    allowed_buffers = set(abi.BUFFERS)
    result: list[dict[str, Any]] = []
    for index, (descriptor, legacy) in enumerate(zip(descriptors, baseline_descriptors)):
        legacy = _mapping(legacy, f"baseline.descriptors[{index}]")
        _require(legacy.get("name") == descriptor.get("descriptor_name"), f"baseline descriptor[{index}] name mismatch")
        _require(legacy.get("opcode") == descriptor.get("opcode"), f"baseline descriptor[{index}] opcode mismatch")
        _require(legacy.get("engine") == "NFU", f"baseline descriptor[{index}] is not NFU")
        _require(legacy.get("src_base") == 0 and legacy.get("dst_base") == 0, f"baseline descriptor[{index}] bases must remain zero")
        schedule = _mapping(descriptor.get("schedule"), f"lowering.descriptors[{index}].schedule")
        for field in ("phase_barrier", "swap_on_done", "last"):
            _require(type(legacy.get(field, False)) is bool, f"baseline descriptor[{index}].{field} must be boolean")
            _require(legacy.get(field, False) == schedule.get(field), f"baseline descriptor[{index}].{field} mismatch")
        selectors: dict[str, Any] = {"src_base": 0, "dst_base": 0}
        for source_name, target_name in (("src", "src_sel"), ("dst", "dst_sel"), ("aux", "aux_sel")):
            value = legacy.get(source_name)
            _require(value in allowed_buffers, f"baseline descriptor[{index}].{source_name} is invalid")
            selectors[target_name] = value
        # The audited selector topology has one immutable role pattern.  This
        # prevents a re-signed baseline from silently redirecting SPAD traffic.
        role = descriptor.get("role")
        expected = {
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
        }.get(role)
        _require(expected is not None, f"descriptor[{index}] unknown role {role!r}")
        actual = (selectors["src_sel"], selectors["dst_sel"], selectors["aux_sel"])
        _require(actual == expected, f"baseline descriptor[{index}] buffer topology mismatch: {actual!r}")
        result.append(selectors)
    return result


def _validate_ir_exact(
    bundle: bundle_reader.LoadedBundle, lowering: Mapping[str, Any]
) -> tuple[Mapping[str, Any], bytes]:
    expected = lowering_mod.lower_bundle(bundle)
    expected_bytes = lowering_mod.canonical_json_bytes(expected, pretty=False)
    supplied_bytes = lowering_mod.canonical_json_bytes(lowering, pretty=False)
    _require(supplied_bytes == expected_bytes, "supplied lowering IR is not the exact lower_bundle(bundle) result")
    return expected, expected_bytes


def _program_audits(
    bundle: bundle_reader.LoadedBundle,
    lowering: Mapping[str, Any],
    baseline_path: Path,
    golden: bundle_reader.LoadedBundle,
    canonical_manifest_sha256: str,
    golden_manifest_sha256: str,
) -> tuple[Mapping[str, Any], Mapping[str, Any], Mapping[str, Any], bytes]:
    try:
        baseline_audit = lowering_mod.audit_v1_baseline(lowering, baseline_path)
        golden_audit = lowering_mod.audit_golden_shapes(lowering, golden)
        attestation = lowering_mod.build_production_attestation(
            lowering, bundle, baseline_audit, golden_audit
        )
        _require(
            attestation["canonical_source"]["manifest_sha256"]
            == canonical_manifest_sha256,
            "canonical manifest changed during lowering attestation",
        )
        _require(
            golden_audit["golden_manifest_sha256"] == golden_manifest_sha256,
            "golden manifest changed during lowering audit",
        )
        # Absolute host paths are not source identity.  Bind the exact bytes
        # and a stable role name so identical inputs compile identically in a
        # different checkout/output location.
        attestation["baseline_audit"].pop("baseline_path", None)
        attestation["baseline_audit"]["baseline_role"] = (
            "reviewed_v1_full69_control_schedule"
        )
        emitted_ir = lowering_mod.canonical_json_bytes(lowering, pretty=True)
        attestation["lowering_ir"]["emitted_sha256"] = _sha256(emitted_ir)
        attestation["lowering_ir"]["emitted_encoding"] = (
            "pretty sorted UTF-8 JSON plus one LF"
        )
        # The attestation is embedded as a JSON object in program_report.json.
        # Hash its public compact canonical representation so an independent
        # consumer can reproduce the digest from that final output alone.
        attestation_bytes = _canonical_json_bytes(attestation)
    except lowering_mod.LoweringError as exc:
        raise ProgramCompileError(f"production lowering audit failed: {exc}") from exc
    _require(attestation.get("status") == "PASS", "production attestation is not PASS")
    _require(
        attestation["baseline_audit"]["baseline_file_sha256"] == baseline_audit["baseline_file_sha256"],
        "attestation/baseline SHA mismatch",
    )
    return baseline_audit, golden_audit, attestation, attestation_bytes


def compile_program(
    *,
    canonical_bundle: bundle_reader.LoadedBundle,
    lowering_ir: Mapping[str, Any],
    baseline_spec: str | Path,
    golden_bundle: bundle_reader.LoadedBundle,
    model_id: int,
    program_id: int,
) -> CompiledProgram:
    """Compile and self-validate the frozen 69-op dense-CIM hybrid program.

    ``lowering_ir`` is not trusted: it must be byte-for-byte equal after
    canonical serialization to a fresh ``lower_bundle(canonical_bundle)``.
    Both the legacy control-schedule audit and the 81-capture golden-shape
    audit are mandatory.
    """

    _validate_ids(model_id, program_id)
    canonical_bundle, _, canonical_manifest_sha = _bundle_manifest_snapshot(
        canonical_bundle, "canonical bundle"
    )
    golden_bundle, _, golden_manifest_sha = _bundle_manifest_snapshot(
        golden_bundle, "golden bundle"
    )
    lowering, lowering_bytes = _validate_ir_exact(canonical_bundle, lowering_ir)
    baseline, baseline_bytes, baseline_path = _load_baseline(baseline_spec)
    baseline_audit, golden_audit, attestation, attestation_bytes = _program_audits(
        canonical_bundle,
        lowering,
        baseline_path,
        golden_bundle,
        canonical_manifest_sha,
        golden_manifest_sha,
    )
    baseline_sha = _sha256(baseline_bytes)
    _require(
        baseline_sha == baseline_audit.get("baseline_file_sha256"),
        "control schedule changed between strict load and lowering audit",
    )
    routes = _buffer_schedule(lowering, baseline)

    descriptors_ir = _sequence(lowering.get("descriptors"), "lowering.descriptors")
    _require(len(descriptors_ir) == PRODUCTION_DESCRIPTOR_COUNT, "compiler requires exactly 69 descriptors")

    descriptor_payloads: list[bytes] = []
    logical_weights = bytearray()
    parameter_records: list[bytes] = []
    lut_backing = bytearray()
    descriptor_allocations: list[dict[str, Any]] = []
    lut_allocations: list[dict[str, Any]] = []
    numeric_proofs: list[dict[str, Any]] = []
    raw_weight_bytes = 0
    total_parameter_padding = 0

    for index, descriptor_value in enumerate(descriptors_ir):
        descriptor = _mapping(descriptor_value, f"lowering.descriptors[{index}]")
        _require(descriptor.get("descriptor_index") == index, f"descriptor[{index}] index mismatch")
        opcode = descriptor.get("opcode")
        _require(opcode in abi.OPCODES and opcode != "NOP", f"descriptor[{index}] unsupported opcode")
        projection = _mapping(descriptor.get("abi_shape_projection"), f"descriptor[{index}].abi_shape_projection")
        cout = _plain_int(projection.get("cout"), f"descriptor[{index}].cout", minimum=1)
        components_raw = _sequence(descriptor.get("operator_components"), f"descriptor[{index}].operator_components")
        components = [
            _mapping(value, f"descriptor[{index}].operator_components[{component_index}]")
            for component_index, value in enumerate(components_raw)
        ]
        _require(components, f"descriptor[{index}] has no operator component")
        primary = components[0]
        role = descriptor.get("role")
        is_ssn = primary.get("graph_op") == "ssn_conv2d"
        is_silu = descriptor.get("fusion", {}).get("kind") == "TEMPORAL_SILU_LUT"
        is_weighted = opcode in _WEIGHTED_OPS

        weight_base = 0
        weight_payload = b""
        source_weights: tuple[int, ...] = ()
        weight_padding = 0
        if is_weighted:
            alignment = abi.WEIGHT_BASE_ALIGNMENT[opcode]
            aligned_base = _align_up(len(logical_weights), alignment)
            weight_padding = aligned_base - len(logical_weights)
            logical_weights.extend(bytes(weight_padding))
            weight_base = aligned_base
            weight_payload, source_weights = _weight_payload(
                canonical_bundle, descriptor, primary, f"descriptor[{index}]"
            )
            raw_weight_bytes += len(weight_payload)
            logical_weights.extend(weight_payload)
        else:
            _require(descriptor.get("logical_byte_count") == 0, f"descriptor[{index}] nonweighted op has weights")
            layout = _mapping(descriptor.get("weight_layout"), f"descriptor[{index}].weight_layout")
            _require(layout.get("kind") == "NONE", f"descriptor[{index}] nonweighted layout is not NONE")

        body_records: list[bytes]
        affine_values: list[tuple[int, int, int]] | None = None
        ssn_values: list[dict[str, int]] | None = None
        pool_values: dict[str, int] | None = None
        resadd_values: list[dict[str, int]] | None = None
        lut_id = 0
        if is_ssn:
            _require(opcode == "DWCONV" and not is_silu, f"descriptor[{index}] invalid SSN fusion")
            body_records, ssn_values = _ssn_body(
                canonical_bundle, primary, cout, f"descriptor[{index}]"
            )
        elif is_weighted:
            body_records, affine_values = _normal_affine_body(
                canonical_bundle, primary, cout, f"descriptor[{index}]"
            )
            if is_silu:
                _require(len(components) == 2, f"descriptor[{index}] fused SiLU requires two components")
                lut_id = len(lut_allocations)
                _require(lut_id < 12, f"descriptor[{index}] LUT ID exceeds ABI range")
                table = _lut_payload(
                    canonical_bundle, components[1], f"descriptor[{index}].lut"
                )
                lut_base = len(lut_backing)
                _require(lut_base == lut_id * 256, f"descriptor[{index}] LUT ordering/base mismatch")
                lut_backing.extend(table)
                # ABI 2.0 deliberately leaves lut_hash32 open; zero is the only
                # non-invented value until that algorithm is frozen.
                body_records.append(
                    abi.pack_parameter_record(
                        "LUT_META",
                        lut_base_byte=lut_base,
                        lut_id=lut_id,
                        lut_bytes=256,
                        lut_hash32=0,
                    )
                )
                lut_binding = _binding_list(
                    components[1], f"descriptor[{index}].lut"
                )[2]
                lut_allocations.append(
                    {
                        "lut_id": lut_id,
                        "descriptor_index": index,
                        "graph_node_index": components[1].get("graph_node_index"),
                        "source_tensor": lut_binding.get("tensor"),
                        "base_byte": lut_base,
                        "bytes": 256,
                        "sha256": _sha256(table),
                        "lut_hash32": 0,
                        "lut_hash32_policy": "ABI2_OPEN_ITEM_ZERO",
                    }
                )
            else:
                _require(len(components) == 1, f"descriptor[{index}] unexpected unfused component")
        elif opcode in _POOL_OPS:
            _require(len(components) == 1, f"descriptor[{index}] pool component count mismatch")
            body_records, pool_values = _pool_body(
                canonical_bundle, primary, f"descriptor[{index}]"
            )
        elif opcode == "RESADD":
            _require(len(components) == 1, f"descriptor[{index}] RESADD component count mismatch")
            body_records, resadd_values = _resadd_body(
                canonical_bundle, descriptor, primary, f"descriptor[{index}]"
            )
        elif opcode == "COPY":
            body_records = []
        else:  # pragma: no cover - frozen production op set reaches no other path
            raise ProgramCompileError(f"descriptor[{index}] has no parameter compiler for {opcode}")

        padding_before = (abi.OP_HEADER_INDEX_MOD4 - (len(parameter_records) & 3)) & 3
        parameter_records.extend([bytes(abi.PARAMETER_RECORD_BYTES)] * padding_before)
        total_parameter_padding += padding_before
        param_base = len(parameter_records)
        _require((param_base & 3) == abi.OP_HEADER_INDEX_MOD4, f"descriptor[{index}] OP_HEADER alignment failed")
        branch_count = len(_sequence(descriptor.get("input_tensors"), f"descriptor[{index}].input_tensors")) if opcode == "RESADD" else 1
        header = abi.pack_parameter_record(
            "OP_HEADER",
            op_profile=abi.NUMERIC_PROFILE,
            body_count=len(body_records),
            lut_id=lut_id if is_silu else 0,
            branch_count_m1=branch_count - 1,
            output_channels=cout,
            group_count=abi.SSN_GROUP_COUNT if is_ssn else 0,
        )
        parameter_records.append(header)
        parameter_records.extend(body_records)

        attributes = _mapping(primary.get("attributes"), f"descriptor[{index}].attributes")
        fuse_relu = bool(attributes.get("relu", False))
        _require(type(attributes.get("relu", False)) is bool, f"descriptor[{index}] relu flag is not boolean")
        schedule = _mapping(descriptor.get("schedule"), f"descriptor[{index}].schedule")
        if "kernel_h" in projection:
            kernel_h = _plain_int(projection.get("kernel_h"), f"descriptor[{index}].kernel_h", minimum=1)
            kernel_w = _plain_int(projection.get("kernel_w"), f"descriptor[{index}].kernel_w", minimum=1)
            stride_h = _plain_int(projection.get("stride_h"), f"descriptor[{index}].stride_h", minimum=1)
            stride_w = _plain_int(projection.get("stride_w"), f"descriptor[{index}].stride_w", minimum=1)
            _require(stride_h in (1, 2) and stride_w == 1, f"descriptor[{index}] unsupported stride")
            pad_mode = projection.get("pad_mode")
            dilation_log2 = _plain_int(projection.get("dilation_log2"), f"descriptor[{index}].dilation_log2")
        else:
            kernel_h = kernel_w = stride_h = stride_w = 1
            pad_mode = "VALID"
            dilation_log2 = 0
        engine = _engine_for_opcode(opcode)
        values: dict[str, Any] = {
            "opcode": opcode,
            "engine": engine,
            "last": bool(schedule.get("last")),
            "phase_barrier": bool(schedule.get("phase_barrier")),
            "swap_on_done": bool(schedule.get("swap_on_done")),
            "has_shortcut": opcode == "RESADD" and branch_count == 3,
            "fuse_bias": is_weighted and not is_ssn,
            "fuse_bn": False,
            "fuse_ssn": is_ssn,
            "fuse_relu": fuse_relu,
            "fuse_silu": is_silu,
            "dilation_log2": dilation_log2,
            "pad_mode": pad_mode,
            "stride_h_2": stride_h == 2,
            "stride_w_2": False,
            "kernel_h_code": _kernel_code(kernel_h, f"descriptor[{index}].kernel_h"),
            "kernel_w_code": _kernel_code(kernel_w, f"descriptor[{index}].kernel_w"),
            "cin": _plain_int(projection.get("cin"), f"descriptor[{index}].cin", minimum=1),
            "cout": cout,
            "hin": _plain_int(projection.get("hin"), f"descriptor[{index}].hin", minimum=1),
            "hout": _plain_int(projection.get("hout"), f"descriptor[{index}].hout", minimum=1),
            "width": _plain_int(projection.get("width"), f"descriptor[{index}].width", minimum=1),
            "src_base": routes[index]["src_base"],
            "dst_base": routes[index]["dst_base"],
            "src_sel": routes[index]["src_sel"],
            "dst_sel": routes[index]["dst_sel"],
            "aux_sel": routes[index]["aux_sel"],
            "weight_base": weight_base,
            "param_base": param_base,
        }
        if projection.get("causal_w", False):
            values["causal_w"] = True
        try:
            encoded_descriptor = abi.pack_descriptor(values)
        except abi.AbiError as exc:
            raise ProgramCompileError(f"descriptor[{index}] ABI encode: {exc}") from exc
        descriptor_payloads.append(encoded_descriptor)

        if is_weighted:
            proof = _weighted_numeric_proof(
                index, descriptor, source_weights, affine_values, ssn_values
            )
        elif pool_values is not None:
            proof = _pool_numeric_proof(index, pool_values)
        elif resadd_values is not None:
            proof = _resadd_numeric_proof(index, resadd_values)
        else:
            proof = {
                "kind": "COPY_A8",
                "input_interval": [-128, 127],
                "max_acc32_required_signed_bits": 8,
                "max_numerator_required_signed_bits": 8,
                "architectural_output": "A8",
            }
        proof = dict(proof)
        proof.update(
            {
                "descriptor_index": index,
                "descriptor_name": descriptor.get("descriptor_name"),
                "opcode": opcode,
            }
        )
        numeric_proofs.append(proof)
        descriptor_allocations.append(
            {
                "descriptor_index": index,
                "descriptor_name": descriptor.get("descriptor_name"),
                "graph_node_indices": copy.deepcopy(descriptor.get("graph_node_indices")),
                "opcode": opcode,
                "engine": engine,
                "descriptor_hex": abi.descriptor_text_hex(encoded_descriptor),
                "route": copy.deepcopy(routes[index]),
                "weight_base": weight_base,
                "weight_bytes": len(weight_payload),
                "weight_padding_before": weight_padding,
                "param_base": param_base,
                "parameter_padding_before": padding_before,
                "parameter_body_records": len(body_records),
                "parameter_end_exclusive": param_base + 1 + len(body_records),
                "lut_id": lut_id if is_silu else None,
            }
        )

    v3 = lowering_mod.is_v3_bundle(canonical_bundle)
    _require(raw_weight_bytes == (5536 if v3 else PRODUCTION_RAW_WEIGHT_BYTES), "raw W8 size differs from profile")
    _require(len(logical_weights) == (5536 if v3 else PRODUCTION_WEIGHT_IMAGE_BYTES), "aligned W8 size differs from profile")
    _require(len(parameter_records) == (880 if v3 else PRODUCTION_PARAMETER_RECORDS), "parameter count differs from profile")
    _require(len(lut_backing) == (0 if v3 else PRODUCTION_LUT_BYTES) and len(lut_allocations) == (0 if v3 else 12), "LUT allocation differs from profile")
    _require(total_parameter_padding == (162 if v3 else 150), "parameter padding differs from profile")
    decoded_descriptors = [abi.unpack_descriptor(raw) for raw in descriptor_payloads]
    cim_count = sum(item["engine"] == abi.ENGINES["CIM"] for item in decoded_descriptors)
    nfu_count = sum(item["engine"] == abi.ENGINES["NFU"] for item in decoded_descriptors)
    _require(cim_count == PRODUCTION_CIM_DESCRIPTOR_COUNT,
             f"CIM descriptor count {cim_count} != {PRODUCTION_CIM_DESCRIPTOR_COUNT}")
    _require(nfu_count == PRODUCTION_NFU_DESCRIPTOR_COUNT,
             f"NFU descriptor count {nfu_count} != {PRODUCTION_NFU_DESCRIPTOR_COUNT}")
    for index, item in enumerate(decoded_descriptors):
        opcode_name = next(name for name, code in abi.OPCODES.items()
                           if code == item["opcode"])
        expected_engine = abi.ENGINES[_engine_for_opcode(opcode_name)]
        _require(item["engine"] == expected_engine,
                 f"descriptor[{index}] violates dense-CIM engine policy")
    _require(sum(bool(item["phase_barrier"]) for item in (abi.unpack_descriptor(raw) for raw in descriptor_payloads)) == 44, "barrier count is not 44")
    _require(sum(bool(item["swap_on_done"]) for item in (abi.unpack_descriptor(raw) for raw in descriptor_payloads)) == 20, "swap count is not 20")
    _require(
        [index for index, raw in enumerate(descriptor_payloads) if abi.unpack_descriptor(raw)["last"]] == [68],
        "only descriptor 68 may be last",
    )
    _require(
        sum(bool(abi.unpack_descriptor(raw)["fuse_silu"]) for raw in descriptor_payloads)
        == (0 if lowering_mod.is_v3_bundle(canonical_bundle) else 12),
        "SiLU fusion count differs from supported deployment profile",
    )

    for index, raw in enumerate(descriptor_payloads):
        try:
            abi.validate_parameter_program(raw, parameter_records)
        except abi.AbiError as exc:
            raise ProgramCompileError(f"descriptor[{index}] parameter self-check: {exc}") from exc

    descriptor_bytes = b"".join(descriptor_payloads)
    parameter_bytes = b"".join(parameter_records)
    attestation_sha = _sha256(attestation_bytes)
    lowering_sha = _sha256(lowering_bytes)
    max_acc_bits = max(item["max_acc32_required_signed_bits"] for item in numeric_proofs)
    max_numerator_bits = max(item["max_numerator_required_signed_bits"] for item in numeric_proofs)
    _require(max_acc_bits <= 32 and max_numerator_bits <= 64, "program numeric proof exceeds ABI limits")
    try:
        compiler_sha = _sha256(Path(__file__).resolve().read_bytes())
    except OSError as exc:  # pragma: no cover - module exists during normal use
        raise ProgramCompileError(f"cannot hash compiler source: {exc}") from exc

    embedded_metadata: dict[str, Any] = {
        "format": PROGRAM_FORMAT,
        "version": PROGRAM_VERSION,
        "status": "PASS",
        "abi": {
            "schema_revision": abi.SCHEMA_REVISION,
            "schema_sha256": abi.SCHEMA_SHA256,
            "image_abi_major": abi.IMAGE_ABI_MAJOR,
            "image_abi_minor": 1 if any(
                item["abi_shape_projection"].get("causal_w", False)
                for item in descriptors_ir
            ) else 0,
            "numeric_profile": abi.NUMERIC_PROFILE,
            "output_math_version": abi.OUTPUT_MATH_VERSION,
        },
        "compiler": {
            "source": "tools/compile_kws_w8a8.py",
            "sha256": compiler_sha,
        },
        "source": {
            "canonical_bundle_sha256": canonical_bundle.manifest["bundle_sha256"],
            "canonical_manifest_sha256": canonical_manifest_sha,
            "lowering_ir_sha256": lowering_sha,
            "lowering_ir_hash_encoding": "sorted compact UTF-8 JSON plus one LF",
            "production_attestation_sha256": attestation_sha,
            "production_attestation_hash_encoding": (
                "sorted compact UTF-8 JSON plus one LF"
            ),
            "baseline_schedule_sha256": baseline_sha,
            "golden_bundle_sha256": golden_bundle.manifest["bundle_sha256"],
            "golden_manifest_sha256": golden_manifest_sha,
        },
        "legacy_control_schedule": {
            "consumed_fields": [
                "src", "dst", "aux", "src_base", "dst_base",
            ],
            "audited_but_copied_from_lowering_ir": [
                "phase_barrier", "swap_on_done", "last",
            ],
            "role_routing_frozen_and_revalidated": True,
            "numeric_flags_weights_parameters_consumed": False,
        },
        "program": {
            "model_id": model_id,
            "program_id": program_id,
            "descriptor_count": len(descriptor_payloads),
            "engine_policy": "DENSE_CIM_HYBRID",
            "engine_counts": {
                "CIM": PRODUCTION_CIM_DESCRIPTOR_COUNT,
                "NFU": PRODUCTION_NFU_DESCRIPTOR_COUNT,
            },
            "barrier_count": 44,
            "swap_count": 20,
            "silu_lut_count": 12,
            "last_descriptor_index": 68,
        },
        "allocation": {
            "weights": {
                "source_payload_bytes": raw_weight_bytes,
                "logical_image_bytes": len(logical_weights),
                "alignment_padding_bytes": len(logical_weights) - raw_weight_bytes,
                "capacity_bytes": abi.WEIGHT_BYTES,
            },
            "parameters": {
                "global_records": len(parameter_records),
                "padding_records": total_parameter_padding,
                "capacity_records": abi.PARAMETER_RECORD_COUNT,
                "record_bytes": abi.PARAMETER_RECORD_BYTES,
            },
            "lut": {
                "used_bytes": len(lut_backing),
                "capacity_bytes": abi.LUT_BACKING_SECTION_BYTES,
                "hash32_policy": "ABI2_OPEN_ITEM_ZERO",
            },
            "descriptors": descriptor_allocations,
            "luts": lut_allocations,
        },
        "numeric_safety": {
            "method": "conservative_independent_A8_interval_bounds_using_actual_W8_weights",
            "activation_interval": [-128, 127],
            "accumulator_limit_signed_bits": 32,
            "post_numerator_limit_signed_bits": 64,
            "max_acc32_required_signed_bits": max_acc_bits,
            "max_numerator_required_signed_bits": max_numerator_bits,
            "pool_multiplier_includes_division_no_runtime_second_divide": True,
            "resadd_common_shift_single_RNE": True,
            "temporal_requant_saturates_A8_before_LUT": True,
            "descriptors": numeric_proofs,
        },
    }

    try:
        packed = image_packer.build_image(
            descriptor_bytes=descriptor_bytes,
            logical_weight_bytes=bytes(logical_weights),
            global_parameter_record_bytes=parameter_bytes,
            lut_used_prefix=bytes(lut_backing),
            model_metadata=embedded_metadata,
            model_id=model_id,
            program_id=program_id,
            flags=0,
        )
        image_packer.validate_image(packed.image_bytes, manifest_bytes=packed.manifest_bytes)
    except (image_packer.ImagePackerError, abi.AbiError) as exc:
        raise ProgramCompileError(f"final ABI-2 image self-check failed: {exc}") from exc

    program_report: dict[str, Any] = {
        "format": REPORT_FORMAT,
        "version": REPORT_VERSION,
        "status": "PASS",
        "program": embedded_metadata,
        "production_attestation": copy.deepcopy(dict(attestation)),
        "artifacts": {
            "image_filename": image_packer.IMAGE_FILENAME,
            "image_bytes": len(packed.image_bytes),
            "image_sha256": _sha256(packed.image_bytes),
            "manifest_filename": image_packer.MANIFEST_FILENAME,
            "manifest_bytes": len(packed.manifest_bytes),
            "manifest_sha256": _sha256(packed.manifest_bytes),
            "descriptor_sha256": _sha256(descriptor_bytes),
            "logical_weight_sha256": _sha256(bytes(logical_weights)),
            "parameter_record_sha256": _sha256(parameter_bytes),
            "lut_sha256": _sha256(bytes(lut_backing)),
            "embedded_metadata_sha256": _sha256(_canonical_json_bytes(embedded_metadata)),
            "production_attestation_sha256": attestation_sha,
            "production_attestation_hash_encoding": (
                "sorted compact UTF-8 JSON plus one LF"
            ),
            "abi_schema_sha256": abi.SCHEMA_SHA256,
        },
    }
    report_bytes = _canonical_json_bytes(program_report)
    return CompiledProgram(
        descriptor_bytes=descriptor_bytes,
        logical_weight_bytes=bytes(logical_weights),
        global_parameter_record_bytes=parameter_bytes,
        lut_bytes=bytes(lut_backing),
        embedded_metadata=embedded_metadata,
        production_attestation=attestation,
        production_attestation_bytes=attestation_bytes,
        program_report=program_report,
        program_report_bytes=report_bytes,
        packed_image=packed,
    )


def write_outputs(
    program: CompiledProgram, output_dir: str | Path, *, force: bool = False
) -> tuple[Path, Path, Path]:
    """Atomically replace each of image, manifest, and compiler report.

    The three final names are preflighted before any replacement.  Temporary
    files are fully written and fsync'ed first; interruption never exposes a
    partially written individual artifact.
    """

    directory = Path(output_dir).expanduser().resolve()
    directory.mkdir(parents=True, exist_ok=True)
    destinations = (
        directory / image_packer.IMAGE_FILENAME,
        directory / image_packer.MANIFEST_FILENAME,
        directory / PROGRAM_REPORT_FILENAME,
    )
    payloads = (
        program.packed_image.image_bytes,
        program.packed_image.manifest_bytes,
        program.program_report_bytes,
    )
    existing = [path for path in destinations if path.exists()]
    if existing and not force:
        raise ProgramCompileError(
            "refusing to overwrite existing output: " + ", ".join(str(path) for path in existing)
        )
    temporary_paths: list[Path] = []
    try:
        for destination, payload in zip(destinations, payloads):
            while True:
                temporary = directory / f".{destination.name}.{uuid.uuid4().hex}.tmp"
                flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0)
                try:
                    descriptor = os.open(temporary, flags, 0o600)
                    break
                except FileExistsError:
                    continue
            temporary_paths.append(temporary)
            try:
                with os.fdopen(descriptor, "wb") as stream:
                    stream.write(payload)
                    stream.flush()
                    os.fsync(stream.fileno())
            except BaseException:
                temporary.unlink(missing_ok=True)
                raise
        for temporary, destination in zip(temporary_paths, destinations):
            os.replace(temporary, destination)
    finally:
        for temporary in temporary_paths:
            temporary.unlink(missing_ok=True)
    return destinations


def _auto_int(text: str) -> int:
    try:
        return int(text, 0)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(f"invalid integer {text!r}") from exc


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Compile the audited canonical BC-ResNet W8A8 bundle to an ABI-2 69-op image."
    )
    parser.add_argument("--bundle", type=Path, required=True, help="strict canonical W8A8 bundle")
    parser.add_argument("--golden-bundle", type=Path, required=True, help="strict 81-capture golden bundle")
    parser.add_argument("--baseline-spec", type=Path, required=True, help="audited legacy control-only schedule")
    parser.add_argument("--model-id", type=_auto_int, required=True, help="explicit uint32 model ID")
    parser.add_argument("--program-id", type=_auto_int, required=True, help="explicit uint32 program ID")
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--force", action="store_true", help="replace all three named outputs")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _build_arg_parser().parse_args(argv)
    try:
        canonical = bundle_reader.load_bundle(args.bundle)
        golden = bundle_reader.load_bundle(args.golden_bundle)
        lowering = lowering_mod.lower_bundle(canonical)
        program = compile_program(
            canonical_bundle=canonical,
            lowering_ir=lowering,
            baseline_spec=args.baseline_spec,
            golden_bundle=golden,
            model_id=args.model_id,
            program_id=args.program_id,
        )
        image_path, manifest_path, report_path = write_outputs(
            program, args.out_dir, force=args.force
        )
    except (
        ProgramCompileError,
        bundle_reader.BundleError,
        lowering_mod.LoweringError,
        image_packer.ImagePackerError,
        abi.AbiError,
        OSError,
    ) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    print(
        "PASS: "
        f"descriptors={len(program.descriptor_bytes) // abi.DESCRIPTOR_BYTES} "
        f"weights={len(program.logical_weight_bytes)} "
        f"parameter_records={len(program.global_parameter_record_bytes) // abi.PARAMETER_RECORD_BYTES} "
        f"lut_bytes={len(program.lut_bytes)} "
        f"image_sha256={program.program_report['artifacts']['image_sha256']}"
    )
    print(f"image: {image_path}")
    print(f"manifest: {manifest_path}")
    print(f"report: {report_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
