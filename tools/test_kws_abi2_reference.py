#!/usr/bin/env python3
"""Packed-image known-answer tests for the ABI-2 integer reference."""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
import unittest

import numpy as np

try:
    import kws_abi2_reference as reference
except ModuleNotFoundError:  # Support ``python -m unittest tools.test_...``.
    from tools import kws_abi2_reference as reference


abi = reference.abi
packer = reference.image_packer

CANONICAL = Path(
    r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\artifacts\bcresnet_w8a8_v1"
)
GOLDEN = CANONICAL / "golden"
BASELINE = Path(__file__).resolve().parents[1] / "model" / "v1" / "specs" / "kws_nfu69.json"


def _byte_values(values: list[int] | tuple[int, ...]) -> bytes:
    return bytes(value & 0xFF for value in values)


def affine(*, bias: int = 0, multiplier: int = 1, shift: int = 0) -> bytes:
    return abi.pack_parameter_record(
        "AFFINE_OC", bias=bias, multiplier=multiplier, shift=shift, flags=0
    )


def scale(
    *, multiplier: int = 1, shift: int = 0, divisor: int = 1, branch_id: int = 0
) -> bytes:
    return abi.pack_parameter_record(
        "SCALE",
        multiplier=multiplier,
        shift=shift,
        divisor=divisor,
        branch_id=branch_id,
        flags=0,
    )


def ssn(*, multiplier: int, offset: int, shift: int = 0) -> bytes:
    return abi.pack_parameter_record(
        "SSN_CG", multiplier=multiplier, offset=offset, shift=shift, flags=0
    )


def lut_meta(lut_id: int = 0) -> bytes:
    return abi.pack_parameter_record(
        "LUT_META",
        lut_base_byte=lut_id * 256,
        lut_id=lut_id,
        lut_bytes=256,
        lut_hash32=0,
    )


@dataclass
class OpFixture:
    descriptor: dict[str, object]
    body: list[bytes] = field(default_factory=list)
    group_count: int = 0
    branch_count: int = 1
    lut_id: int = 0


def descriptor(
    opcode: str,
    *,
    cin: int,
    cout: int,
    hin: int,
    hout: int,
    width: int,
    src: str = "ACT_SRC",
    dst: str = "ACT_DST",
    aux: str = "ACT_SRC",
    src_base: int = 0,
    dst_base: int = 0,
    weight_base: int = 0,
    kernel_h: str = "K1",
    kernel_w: str = "K1",
    pad: str = "VALID",
    dilation_log2: int = 0,
    stride_h_2: bool = False,
    fuse_bias: bool = False,
    fuse_ssn: bool = False,
    fuse_relu: bool = False,
    fuse_silu: bool = False,
    has_shortcut: bool = False,
    swap: bool = False,
    engine: str | None = None,
) -> dict[str, object]:
    if engine is None:
        engine = "CIM" if opcode in ("CONV2D", "PWCONV", "FC") else "NFU"
    return {
        "opcode": opcode,
        "engine": engine,
        "last": False,
        "phase_barrier": swap,
        "swap_on_done": swap,
        "has_shortcut": has_shortcut,
        "fuse_bias": fuse_bias,
        "fuse_bn": False,
        "fuse_ssn": fuse_ssn,
        "fuse_relu": fuse_relu,
        "fuse_silu": fuse_silu,
        "dilation_log2": dilation_log2,
        "pad_mode": pad,
        "stride_h_2": stride_h_2,
        "stride_w_2": False,
        "kernel_h_code": kernel_h,
        "kernel_w_code": kernel_w,
        "cin": cin,
        "cout": cout,
        "hin": hin,
        "hout": hout,
        "width": width,
        "src_base": src_base,
        "dst_base": dst_base,
        "src_sel": src,
        "dst_sel": dst,
        "aux_sel": aux,
        "weight_base": weight_base,
        "param_base": 0,
    }


def build_program(
    operations: list[OpFixture],
    *,
    weights: bytes = b"",
    lut: bytes = b"",
) -> reference.PackedProgram:
    records: list[bytes] = []
    bases: list[int] = []
    for operation in operations:
        while len(records) % 4 != abi.OP_HEADER_INDEX_MOD4:
            records.append(bytes(abi.PARAMETER_RECORD_BYTES))
        bases.append(len(records))
        records.append(
            abi.pack_parameter_record(
                "OP_HEADER",
                body_count=len(operation.body),
                lut_id=operation.lut_id,
                branch_count_m1=operation.branch_count - 1,
                output_channels=int(operation.descriptor["cout"]),
                group_count=operation.group_count,
            )
        )
        records.extend(operation.body)

    encoded_descriptors: list[bytes] = []
    for index, (operation, base) in enumerate(zip(operations, bases)):
        values = dict(operation.descriptor)
        values["param_base"] = base
        values["last"] = index == len(operations) - 1
        encoded_descriptors.append(abi.pack_descriptor(values))
    packed = packer.build_image(
        descriptor_bytes=b"".join(encoded_descriptors),
        logical_weight_bytes=weights,
        global_parameter_record_bytes=b"".join(records),
        lut_used_prefix=lut,
        model_metadata={"fixture": "packed-reference-kat"},
        model_id=0x52454632,
        program_id=len(operations),
    )
    return reference.PackedProgram.from_bytes(
        packed.image_bytes, packed.manifest_bytes
    )


class NumericPrimitiveTests(unittest.TestCase):
    def test_independent_rne_matches_every_generated_abi_known_answer(self) -> None:
        for item in abi.NUMERIC_OUTPUT_KAT["signed_rne"]:
            with self.subTest(name=item["name"]):
                actual = reference.round_shift_rne(
                    np.asarray([item["numerator"]], dtype=np.int64), item["shift"]
                )
                self.assertEqual(int(actual[0]), item["result"])

    def test_rne_positive_and_negative_ties(self) -> None:
        source = np.asarray([1, 3, 5, 7, -1, -3, -5, -7], dtype=np.int64)
        expected = np.asarray([0, 2, 2, 4, 0, -2, -2, -4], dtype=np.int64)
        np.testing.assert_array_equal(reference.round_shift_rne(source, 1), expected)
        edge = np.asarray([1 << 62, (1 << 62) + 1, -(1 << 62), -(1 << 62) - 1])
        np.testing.assert_array_equal(
            reference.round_shift_rne(edge, 63), np.asarray([0, 1, 0, -1])
        )

    def test_first_mismatch_helpers(self) -> None:
        left = np.asarray([[[[1, 2]]]], dtype=np.int8)
        right = np.asarray([[[[1, 3]]]], dtype=np.int8)
        mismatch = reference.first_tensor_mismatch(left, right)
        self.assertEqual(mismatch["coordinate"], [0, 0, 0, 1])
        self.assertEqual(mismatch["actual"], 2)
        self.assertIsNone(reference.first_tensor_mismatch(left, left.copy()))


class PackedOperatorTests(unittest.TestCase):
    def test_dense_nfu_fallback_is_rejected_by_production_reference(self) -> None:
        op = OpFixture(
            descriptor(
                "PWCONV", cin=1, cout=1, hin=1, hout=1, width=1,
                fuse_bias=True, engine="NFU",
            ),
            [affine()],
        )
        with self.assertRaisesRegex(
            reference.ReferenceModelError, "dense-CIM hybrid policy"
        ):
            build_program([op], weights=_byte_values([1]))

    def test_conv2d_dense_ohwi_bias_and_saturation_trace(self) -> None:
        op = OpFixture(
            descriptor(
                "CONV2D",
                cin=1,
                cout=1,
                hin=3,
                hout=3,
                width=3,
                kernel_h="K3",
                kernel_w="K3",
                pad="SAME_ZERO",
                fuse_bias=True,
                swap=True,
            ),
            [affine(bias=2, multiplier=1)],
        )
        program = build_program([op], weights=_byte_values([0, 0, 0, 0, 1, 0, 0, 0, 0]))
        source = np.arange(1, 10, dtype=np.int8).reshape(1, 1, 3, 3)
        result = program.run(source)
        np.testing.assert_array_equal(result.output_nchw, source + np.int8(2))
        self.assertEqual(result.descriptor_traces[0].opcode, "CONV2D")
        self.assertEqual(result.descriptor_traces[0].saturation_count, 0)

    def test_pwconv_silu_uses_packed_lut_and_emits_pre_lut_checkpoint(self) -> None:
        table = (np.arange(-128, 128, dtype=np.int16) // 2).astype(np.int8)
        op = OpFixture(
            descriptor(
                "PWCONV",
                cin=2,
                cout=1,
                hin=1,
                hout=1,
                width=1,
                fuse_bias=True,
                fuse_silu=True,
                swap=True,
            ),
            [affine(bias=1), lut_meta(0)],
            lut_id=0,
        )
        program = build_program([op], weights=_byte_values([2, 3]), lut=table.tobytes())
        source = np.asarray([[[[4]], [[5]]]], dtype=np.int8)
        result = program.run(source)
        self.assertEqual(int(result.output_nchw[0, 0, 0, 0]), 12)
        self.assertEqual(len(result.pre_lut_checkpoints), 1)
        self.assertEqual(result.pre_lut_checkpoints[0].minimum, 24)
        self.assertEqual(result.pre_lut_checkpoints[0].maximum, 24)

    def test_affine_saturation_is_counted_at_architectural_boundary(self) -> None:
        op = OpFixture(
            descriptor(
                "PWCONV",
                cin=1,
                cout=1,
                hin=1,
                hout=1,
                width=1,
                swap=True,
            ),
            [affine()],
        )
        result = build_program([op], weights=b"\x02").run(
            np.asarray([[[[127]]]], dtype=np.int8)
        )
        self.assertEqual(int(result.output_nchw[0, 0, 0, 0]), 127)
        self.assertEqual(result.descriptor_traces[0].saturation_count, 1)

    def test_depthwise_hwc_layout(self) -> None:
        op = OpFixture(
            descriptor(
                "DWCONV",
                cin=2,
                cout=2,
                hin=3,
                hout=1,
                width=1,
                kernel_h="K3",
                kernel_w="K1",
                pad="VALID",
                swap=True,
            ),
            [affine(), affine()],
        )
        # Frozen target order is [tap_h][tap_w][channel].
        weights = _byte_values([1, -1, 2, 1, 3, 2])
        program = build_program([op], weights=weights)
        source = np.asarray([[[[1], [2], [3]], [[4], [5], [6]]]], dtype=np.int8)
        result = program.run(source)
        self.assertEqual(result.output_nchw.reshape(-1).tolist(), [14, 13])

    def test_ssn_five_groups_are_group_major_and_use_frozen_height_formula(self) -> None:
        body = [ssn(multiplier=1, offset=10 * group) for group in range(5)]
        op = OpFixture(
            descriptor(
                "DWCONV",
                cin=1,
                cout=1,
                hin=3,
                hout=3,
                width=1,
                fuse_ssn=True,
                swap=True,
            ),
            body,
            group_count=5,
        )
        program = build_program([op], weights=b"\x01")
        source = np.ones((1, 1, 3, 1), dtype=np.int8)
        result = program.run(source)
        self.assertEqual(
            result.output_nchw.reshape(-1).tolist(),
            [1, 11, 31],
        )

    def test_avgpool_h_then_gap_w_sum_before_requant_without_second_divide(self) -> None:
        avg = OpFixture(
            descriptor(
                "AVGPOOL_H",
                cin=1,
                cout=1,
                hin=2,
                hout=1,
                width=3,
                dst="F1_P0",
            ),
            [scale(divisor=2)],
        )
        gap = OpFixture(
            descriptor(
                "GAP_W",
                cin=1,
                cout=1,
                hin=1,
                hout=1,
                width=3,
                src="F1_P0",
                swap=True,
            ),
            [scale(divisor=3)],
        )
        source = np.asarray([[[[1, 2, 3], [3, 4, 5]]]], dtype=np.int8)
        result = build_program([avg, gap]).run(source)
        self.assertEqual(int(result.output_nchw[0, 0, 0, 0]), 18)
        self.assertEqual([item.opcode for item in result.descriptor_traces], ["AVGPOOL_H", "GAP_W"])

    def _resadd_program(self, has_shortcut: bool) -> reference.PackedProgram:
        avg = OpFixture(
            descriptor(
                "AVGPOOL_H",
                cin=1,
                cout=1,
                hin=2,
                hout=1,
                width=1,
                dst="F1_P0",
            ),
            [scale(divisor=2)],
        )
        copy = OpFixture(
            descriptor(
                "COPY",
                cin=1,
                cout=1,
                hin=2,
                hout=2,
                width=1,
                dst="ACT_DST",
            )
        )
        records = [
            scale(multiplier=1, branch_id=0),
            scale(multiplier=2, branch_id=1),
        ]
        if has_shortcut:
            records.append(scale(multiplier=4, branch_id=2))
        add = OpFixture(
            descriptor(
                "RESADD",
                cin=1,
                cout=1,
                hin=2,
                hout=2,
                width=1,
                src="ACT_DST",
                dst="ACT_DST",
                aux="F1_P0",
                has_shortcut=has_shortcut,
                swap=True,
            ),
            records,
            branch_count=len(records),
        )
        return build_program([avg, copy, add])

    def test_resadd_two_branch_broadcast_and_frozen_branch_order(self) -> None:
        source = np.asarray([[[[1], [3]]]], dtype=np.int8)
        result = self._resadd_program(False).run(source)
        # branch0=F1 pointwise sum=4, branch1=full-H spatial input*2.
        self.assertEqual(result.output_nchw.reshape(-1).tolist(), [6, 10])

    def test_resadd_three_branch_shortcut_and_phase_roles(self) -> None:
        source = np.asarray([[[[1], [3]]]], dtype=np.int8)
        result = self._resadd_program(True).run(source)
        # branch2 reads the still-current logical ACT_SRC and uses M=4.
        self.assertEqual(result.output_nchw.reshape(-1).tolist(), [10, 22])

    def test_fc_dense_and_whc_external_input(self) -> None:
        op = OpFixture(
            descriptor(
                "FC",
                cin=2,
                cout=2,
                hin=1,
                hout=1,
                width=1,
                fuse_bias=True,
                swap=True,
            ),
            [affine(bias=1), affine(bias=-2)],
        )
        program = build_program([op], weights=_byte_values([1, 2, -1, 3]))
        whc = np.asarray([[[2, 3]]], dtype=np.int8)
        result = program.run(whc, layout="WHC")
        self.assertEqual(result.output_nchw.reshape(-1).tolist(), [9, 5])

    def test_copy_observes_logical_role_swap(self) -> None:
        first = OpFixture(
            descriptor(
                "COPY",
                cin=1,
                cout=1,
                hin=1,
                hout=1,
                width=2,
                swap=True,
            )
        )
        second = OpFixture(
            descriptor(
                "COPY",
                cin=1,
                cout=1,
                hin=1,
                hout=1,
                width=2,
                src="ACT_SRC",
                dst="F1_P0",
            )
        )
        source = np.asarray([[[[-7, 12]]]], dtype=np.int8)
        result = build_program([first, second]).run(source)
        np.testing.assert_array_equal(result.output_nchw, source)

    def test_file_loader_uses_only_image_and_sidecar(self) -> None:
        op = OpFixture(
            descriptor(
                "COPY", cin=1, cout=1, hin=1, hout=1, width=1, swap=True
            )
        )
        records = [bytes(abi.PARAMETER_RECORD_BYTES)] * abi.OP_HEADER_INDEX_MOD4
        records.append(
            abi.pack_parameter_record(
                "OP_HEADER",
                body_count=0,
                lut_id=0,
                branch_count_m1=0,
                output_channels=1,
                group_count=0,
            )
        )
        values = dict(op.descriptor)
        values.update(param_base=abi.OP_HEADER_INDEX_MOD4, last=True)
        packed = packer.build_image(
            descriptor_bytes=abi.pack_descriptor(values),
            logical_weight_bytes=b"",
            global_parameter_record_bytes=b"".join(records),
            lut_used_prefix=b"",
            model_metadata=b"opaque-metadata",
            model_id=1,
            program_id=2,
        )
        # TemporaryDirectory ACL hardening conflicts with managed Windows
        # runners, so use two explicit workspace files and always unlink them.
        root = Path(__file__).resolve().parents[1] / "tmp"
        root.mkdir(exist_ok=True)
        image_path = root / "kws_abi2_reference_model_image.bin"
        manifest_path = root / "kws_abi2_reference_manifest.json"
        try:
            image_path.write_bytes(packed.image_bytes)
            manifest_path.write_bytes(packed.manifest_bytes)
            loaded = reference.PackedProgram.from_files(image_path, manifest_path)
        finally:
            image_path.unlink(missing_ok=True)
            manifest_path.unlink(missing_ok=True)
        result = loaded.run(np.asarray([[[[7]]]], dtype=np.int8))
        self.assertEqual(int(result.output_nchw[0, 0, 0, 0]), 7)


@unittest.skipUnless(
    CANONICAL.is_dir() and GOLDEN.is_dir() and BASELINE.is_file(),
    "local canonical/golden BC-ResNet W8A8 artifacts are unavailable",
)
class RealPackedImageIntegrationTests(unittest.TestCase):
    """Compile once, then execute and compare using packed bytes only."""

    @classmethod
    def setUpClass(cls) -> None:
        try:
            from tools import compile_kws_w8a8 as compiler
            from tools import lower_kws_w8a8 as lowering
            from tools import w8a8_bundle_reader as bundle_reader
        except ModuleNotFoundError:  # pragma: no cover - direct tools/ execution
            import compile_kws_w8a8 as compiler
            import lower_kws_w8a8 as lowering
            import w8a8_bundle_reader as bundle_reader

        canonical = bundle_reader.load_bundle(CANONICAL)
        cls.golden = bundle_reader.load_bundle(GOLDEN)
        compiled = compiler.compile_program(
            canonical_bundle=canonical,
            lowering_ir=lowering.lower_bundle(canonical),
            baseline_spec=BASELINE,
            golden_bundle=cls.golden,
            model_id=0x4B575369,
            program_id=0x4B571069,
        )
        # The executor is deliberately reconstructed from final physical image
        # and hash-bound sidecar bytes.  No compiler payload/IR is passed to it.
        cls.program = reference.PackedProgram.from_bytes(
            compiled.packed_image.image_bytes,
            compiled.packed_image.manifest_bytes,
        )
        input_record = cls.golden.record("input")
        cls.inputs = np.frombuffer(
            cls.golden.read_bytes("input"), dtype=np.int8
        ).reshape(input_record.shape)
        cls.capture_metadata = {
            item["index"]: item
            for item in cls.golden.manifest["metadata"]["node_captures"]
        }
        cls.golden_tensors = {}
        for node_index, item in cls.capture_metadata.items():
            record = cls.golden.record(item["tensor"])
            cls.golden_tensors[node_index] = np.frombuffer(
                cls.golden.read_bytes(record.name), dtype=np.int8
            ).reshape(record.shape)

    def test_eight_samples_match_all_81_node_boundaries(self) -> None:
        metadata = self.program.model_metadata
        self.assertIsNotNone(metadata)
        allocations = metadata["allocation"]["descriptors"]
        self.assertEqual(len(allocations), 69)
        comparisons = 0
        for sample in range(8):
            with self.subTest(sample=sample):
                result = self.program.run(
                    self.inputs[sample : sample + 1], capture_tensors=True
                )
                self.assertIsNotNone(result.descriptor_outputs)
                self.assertIsNotNone(result.pre_lut_tensors)
                pre_lut = dict(result.pre_lut_tensors)
                self.assertEqual(len(result.descriptor_outputs), 69)
                self.assertEqual(len(pre_lut), 12)
                for descriptor_index, allocation in enumerate(allocations):
                    graph_nodes = allocation["graph_node_indices"]
                    post_node = graph_nodes[-1]
                    expected = self.golden_tensors[post_node][sample : sample + 1]
                    mismatch = reference.first_tensor_mismatch(
                        result.descriptor_outputs[descriptor_index], expected
                    )
                    self.assertIsNone(
                        mismatch,
                        f"sample={sample} descriptor={descriptor_index} "
                        f"node={post_node} post mismatch: {mismatch}",
                    )
                    comparisons += 1
                    if len(graph_nodes) == 2:
                        pre_node = graph_nodes[0]
                        expected_pre = self.golden_tensors[pre_node][sample : sample + 1]
                        mismatch = reference.first_tensor_mismatch(
                            pre_lut[descriptor_index], expected_pre
                        )
                        self.assertIsNone(
                            mismatch,
                            f"sample={sample} descriptor={descriptor_index} "
                            f"node={pre_node} pre-LUT mismatch: {mismatch}",
                        )
                        comparisons += 1
                self.assertEqual(
                    len(result.descriptor_traces), abi.PRODUCTION_DESC_COUNT
                )
        self.assertEqual(comparisons, 8 * 81)


if __name__ == "__main__":
    unittest.main()
