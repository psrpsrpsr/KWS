#!/usr/bin/env python3
"""Export a compile-once/run-many ABI2 fixture with 12-byte logits oracles.

The production program is decoded exactly once.  Vector data is kept separate
from the program image: each selected speech sample contributes 4,040 input
bytes and exactly 12 golden-logit bytes.  The compact oracle is accepted only
after the independent packed-image reference reproduces all 12 logits.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
from typing import Any, Mapping, Sequence

import numpy as np


ROOT = Path(__file__).resolve().parents[1]
GENERATED_ABI2 = ROOT / "generated" / "abi2"
for _path in (ROOT / "tools", GENERATED_ABI2):
    if str(_path) not in sys.path:
        sys.path.insert(0, str(_path))

try:
    import export_kws_w8a8_rtl_fixture as full_exporter
    import gen_npu_image_v2 as image_packer
    import kws_npu_abi2 as abi
    import kws_abi2_reference as packed_reference
    import w8a8_bundle_reader as bundle_reader
except ModuleNotFoundError as exc:  # pragma: no cover - installation failure
    raise RuntimeError(
        "W8A8 logits-fixture dependencies are missing; generate ABI2 bindings first"
    ) from exc


FIXTURE_FORMAT = "kws_npu_w8a8_rtl_logits_fixture"
FIXTURE_VERSION = 1
INPUT_BYTES_PER_SAMPLE = 4_040
LOGITS_BYTES_PER_SAMPLE = 12

DESCRIPTOR_MEM = full_exporter.DESCRIPTOR_MEM
WEIGHT_MEMS = full_exporter.WEIGHT_MEMS
PARAMETER_MEMS = full_exporter.PARAMETER_MEMS
LUT_MEM = full_exporter.LUT_MEM
INPUTS_BIN = "inputs.bin"
LOGITS_BIN = "golden_logits.bin"
LABELS_BIN = "labels.bin"
FIXTURE_MANIFEST = full_exporter.FIXTURE_MANIFEST
FIXTURE_MANIFEST_SHA256 = full_exporter.FIXTURE_MANIFEST_SHA256

Fixture = full_exporter.Fixture
FixtureExportError = full_exporter.FixtureExportError
publish_fixture = full_exporter.publish_fixture


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise FixtureExportError(message)


def _sha256(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def _fingerprint(path: str | Path) -> dict[str, Any]:
    resolved = Path(path).expanduser().resolve()
    _require(resolved.is_file(), f"source file does not exist: {resolved}")
    return {
        "bytes": resolved.stat().st_size,
        "path": str(resolved),
        "sha256": _sha256_file(resolved),
    }


def _signed_values(payload: bytes) -> list[int]:
    return np.frombuffer(payload, dtype=np.int8).astype(np.int16).tolist()


def _argmax_signed(payload: bytes) -> int:
    _require(len(payload) == LOGITS_BYTES_PER_SAMPLE, "logits payload is not 12 bytes")
    return int(np.argmax(np.frombuffer(payload, dtype=np.int8)))


def _load_program(
    image_path: str | Path, manifest_path: str | Path
) -> tuple[
    bytes,
    bytes,
    Mapping[str, Any],
    Mapping[str, bytes],
    Mapping[str, Any],
    packed_reference.PackedProgram,
]:
    image_file = Path(image_path).expanduser().resolve()
    manifest_file = Path(manifest_path).expanduser().resolve()
    try:
        image = image_file.read_bytes()
        image_manifest = manifest_file.read_bytes()
    except OSError as exc:
        raise FixtureExportError(f"cannot read packed program input: {exc}") from exc
    try:
        validated = image_packer.validate_image(image, manifest_bytes=image_manifest)
        sections = full_exporter._section_payloads(image, validated)
        model_metadata = abi.validate_manifest_bytes(sections["MODEL_METADATA"])
        program = packed_reference.PackedProgram.from_bytes(image, image_manifest)
    except (
        KeyError,
        image_packer.ImagePackerError,
        abi.AbiError,
        packed_reference.ReferenceModelError,
    ) as exc:
        raise FixtureExportError(f"packed program validation failed: {exc}") from exc
    _require(
        len(validated["descriptors"]) == full_exporter.DESCRIPTOR_COUNT,
        "packed program must contain exactly 69 descriptors",
    )
    return image, image_manifest, validated, sections, model_metadata, program


def _sample_from_tensor(
    payload: bytes, shape: Sequence[int], sample_index: int
) -> bytes:
    dims = tuple(shape)
    _require(dims and dims[0] > sample_index, "tensor sample index is out of range")
    elements = 1
    for dim in dims[1:]:
        _require(type(dim) is int and dim > 0, "tensor has an invalid shape")
        elements *= dim
    _require(len(payload) == dims[0] * elements, "tensor byte count differs from shape")
    return payload[sample_index * elements : (sample_index + 1) * elements]


def _int64_values(payload: bytes, shape: Sequence[int]) -> np.ndarray:
    dims = tuple(shape)
    _require(len(payload) == int(np.prod(dims)) * 8, "int64 tensor byte count differs from shape")
    return np.frombuffer(payload, dtype="<i8").reshape(dims)


def _golden_vectors(
    golden_bundle: str | Path,
    sample_start: int,
    sample_count: int,
) -> tuple[list[bytes], list[bytes], list[int], list[dict[str, Any]], dict[str, Any]]:
    golden = bundle_reader.load_bundle(golden_bundle)
    metadata = full_exporter._golden_metadata(golden)
    total = metadata["num_samples"]
    _require(sample_start + sample_count <= total, "requested range exceeds golden bundle")

    input_name = metadata.get("input_tensor")
    logits_name = metadata.get("logits_tensor")
    labels_name = metadata.get("labels_tensor")
    predictions_name = metadata.get("predictions_tensor")
    _require(all(isinstance(item, str) for item in (
        input_name, logits_name, labels_name, predictions_name
    )), "golden input/logits/labels/predictions metadata is incomplete")

    input_record = golden.record(input_name)
    logits_record = golden.record(logits_name)
    labels_record = golden.record(labels_name)
    predictions_record = golden.record(predictions_name)
    _require(input_record.dtype in ("|i1", "<i1"), "golden input must be int8")
    _require(logits_record.dtype in ("|i1", "<i1"), "golden logits must be int8")
    _require(tuple(input_record.shape) == (total, 1, 40, 101),
             "golden input shape is not exactly [N,1,40,101]")
    _require(tuple(logits_record.shape) == (total, LOGITS_BYTES_PER_SAMPLE),
             "golden logits shape is not exactly [N,12]")
    _require(labels_record.dtype == "<i8" and predictions_record.dtype == "<i8",
             "golden labels/predictions must be little-endian int64")
    _require(tuple(labels_record.shape) == (total,),
             "golden labels shape is not exactly [N]")
    _require(tuple(predictions_record.shape) == (total,),
             "golden predictions shape is not exactly [N]")

    input_payload = golden.read_bytes(input_name)
    logits_payload = golden.read_bytes(logits_name)
    labels_all = _int64_values(golden.read_bytes(labels_name), labels_record.shape).reshape(-1)
    predictions_all = _int64_values(
        golden.read_bytes(predictions_name), predictions_record.shape
    ).reshape(-1)
    source_samples = metadata.get("samples")
    _require(isinstance(source_samples, list) and len(source_samples) == total,
             "golden sample provenance is incomplete")

    inputs: list[bytes] = []
    logits: list[bytes] = []
    labels: list[int] = []
    records: list[dict[str, Any]] = []
    for fixture_index, source_index in enumerate(
        range(sample_start, sample_start + sample_count)
    ):
        source_nchw = _sample_from_tensor(input_payload, input_record.shape, source_index)
        _, input_whc, _, _ = full_exporter._tensor_sample(
            golden, input_name, source_index
        )
        expected_logits = _sample_from_tensor(
            logits_payload, logits_record.shape, source_index
        )
        label = int(labels_all[source_index])
        prediction = _argmax_signed(expected_logits)
        _require(
            prediction == int(predictions_all[source_index]),
            f"golden prediction mismatch at sample {source_index}",
        )
        source_record = source_samples[source_index]
        _require(isinstance(source_record, Mapping), "golden sample record is not an object")
        inputs.append(input_whc)
        logits.append(expected_logits)
        labels.append(label)
        records.append(
            {
                "fixture_index": fixture_index,
                "source_index": source_index,
                "source": dict(source_record),
                "label": label,
                "expected_prediction": prediction,
                "input_nchw_sha256": _sha256(source_nchw),
                "input_whc_sha256": _sha256(input_whc),
                "logits_sha256": _sha256(expected_logits),
            }
        )
    manifest_path = golden.root / bundle_reader.MANIFEST_FILENAME
    provenance = {
        "kind": "authenticated_integer_golden_bundle",
        "bundle_sha256": golden.manifest["bundle_sha256"],
        "manifest_bytes": manifest_path.stat().st_size,
        "manifest_sha256": _sha256_file(manifest_path),
        "numeric_contract_version": metadata.get("numeric_contract_version"),
        "sample_count": total,
    }
    return inputs, logits, labels, records, provenance


def _audio_vectors(
    reference_root: str | Path,
    checkpoint: str | Path,
    source_checkpoint: str | Path,
    data_root: str | Path,
    sample_start: int,
    sample_count: int,
    dataset_version: int,
    dataset_seed: int,
    reference_batch_size: int,
) -> tuple[list[bytes], list[bytes], list[int], list[dict[str, Any]], dict[str, Any]]:
    """Generate compact vectors directly from deterministic real WAV inputs."""

    source_root = Path(reference_root).expanduser().resolve()
    _require(source_root.is_dir(), f"audio reference root does not exist: {source_root}")
    if str(source_root) not in sys.path:
        sys.path.insert(0, str(source_root))
    try:
        import soundfile as sf
        import torch
        import torch.nn.functional as torch_functional
        from hw_qat.compile_integer import compile_integer_model
        from hw_qat.data import DeterministicSpeechCommands, LogMelFrontend
        from hw_qat.evaluate import load_qat_checkpoint
    except (ImportError, OSError) as exc:
        raise FixtureExportError(f"cannot import audio reference stack: {exc}") from exc

    checkpoint_path = Path(checkpoint).expanduser().resolve()
    source_checkpoint_path = Path(source_checkpoint).expanduser().resolve()
    dataset_root = Path(data_root).expanduser().resolve()
    try:
        dataset = DeterministicSpeechCommands(
            dataset_root, version=dataset_version, seed=dataset_seed
        )
        model = load_qat_checkpoint(
            checkpoint_path, source_checkpoint=source_checkpoint_path
        ).eval()
        compiled = compile_integer_model(model)
    except (OSError, RuntimeError, TypeError, ValueError) as exc:
        raise FixtureExportError(f"cannot initialize audio reference: {exc}") from exc
    _require(sample_start + sample_count <= len(dataset),
             "requested range exceeds deterministic speech dataset")
    _require(type(reference_batch_size) is int and reference_batch_size > 0,
             "reference_batch_size must be a positive integer")

    selected_paths = dataset.paths[sample_start : sample_start + sample_count]
    selected_labels = dataset.labels[sample_start : sample_start + sample_count]
    inputs: list[bytes] = []
    logits: list[bytes] = []
    labels: list[int] = []
    records: list[dict[str, Any]] = []
    dataset_manifest = dataset.manifest()
    try:
        frontend = LogMelFrontend().eval()
        for batch_start in range(0, sample_count, reference_batch_size):
            batch_stop = min(sample_count, batch_start + reference_batch_size)
            waveforms = []
            for path in selected_paths[batch_start:batch_stop]:
                samples, sample_rate = sf.read(
                    str(path), dtype="float32", always_2d=True
                )
                _require(sample_rate == 16_000, f"{path}: expected 16-kHz WAV")
                waveform = torch.from_numpy(np.ascontiguousarray(samples.T))
                if waveform.shape[0] != 1:
                    waveform = waveform.mean(dim=0, keepdim=True)
                length = waveform.shape[-1]
                if length < 16_000:
                    waveform = torch_functional.pad(waveform, (0, 16_000 - length))
                elif length > 16_000:
                    waveform = waveform[..., :16_000]
                waveforms.append(waveform)
            with torch.inference_mode():
                logmel = frontend(torch.stack(waveforms, dim=0))
                integer_input = compiled.quantize_input(logmel).cpu().contiguous()
                integer_logits = compiled.run_int8(integer_input, capture=False)
                _require(isinstance(integer_logits, torch.Tensor),
                         "audio integer reference returned captured tensors")
                integer_logits = integer_logits.cpu().contiguous()

            batch_count = batch_stop - batch_start
            _require(tuple(integer_input.shape) == (batch_count, 1, 40, 101),
                     "audio reference input shape is not exactly [N,1,40,101]")
            _require(
                tuple(integer_logits.shape) == (batch_count, LOGITS_BYTES_PER_SAMPLE),
                "audio reference output shape is not exactly [N,12]",
            )
            _require(integer_input.dtype == torch.int8,
                     "audio reference input dtype is not torch.int8")
            _require(integer_logits.dtype == torch.int8,
                     "audio reference output dtype is not torch.int8")

            for local_index in range(batch_count):
                fixture_index = batch_start + local_index
                source_index = sample_start + fixture_index
                source_nchw = integer_input[local_index].numpy().tobytes(order="C")
                input_whc, shape_nchw, shape_whc = full_exporter._nchw_sample_to_whc(
                    source_nchw, (1, 1, 40, 101), 0
                )
                expected_logits = integer_logits[local_index].numpy().tobytes(order="C")
                label = int(selected_labels[fixture_index])
                source_record = dict(dataset_manifest[source_index])
                source_record.update(_fingerprint(selected_paths[fixture_index]))
                inputs.append(input_whc)
                logits.append(expected_logits)
                labels.append(label)
                records.append(
                    {
                        "fixture_index": fixture_index,
                        "source_index": source_index,
                        "source": source_record,
                        "label": label,
                        "expected_prediction": _argmax_signed(expected_logits),
                        "input_nchw_sha256": _sha256(source_nchw),
                        "input_whc_sha256": _sha256(input_whc),
                        "input_shape_nchw": list(shape_nchw),
                        "input_shape_whc": list(shape_whc),
                        "logits_sha256": _sha256(expected_logits),
                    }
                )
    except (OSError, RuntimeError, TypeError, ValueError) as exc:
        raise FixtureExportError(f"audio vector generation failed: {exc}") from exc

    provenance = {
        "kind": "deterministic_real_speech_integer_reference",
        "reference_root": str(source_root),
        "checkpoint": _fingerprint(checkpoint_path),
        "source_checkpoint": _fingerprint(source_checkpoint_path),
        "data_root": str(dataset_root),
        "dataset_version": dataset_version,
        "dataset_seed": dataset_seed,
        "dataset_samples": len(dataset),
        "frontend": {
            "sample_rate_hz": 16_000,
            "network_input_shape_nchw": [1, 1, 40, 101],
            "network_input_scale": float(compiled.input_quant.scale),
            "output_scale": float(compiled.output_quant.scale),
        },
    }
    return inputs, logits, labels, records, provenance


def build_fixture(
    image_path: str | Path,
    manifest_path: str | Path,
    *,
    sample_start: int,
    sample_count: int,
    golden_bundle: str | Path | None = None,
    audio_reference_root: str | Path | None = None,
    checkpoint: str | Path | None = None,
    source_checkpoint: str | Path | None = None,
    data_root: str | Path | None = None,
    dataset_version: int = 1,
    dataset_seed: int = 0,
    reference_batch_size: int = 64,
) -> Fixture:
    """Build and authenticate a compact multi-speech RTL fixture in memory."""

    _require(type(sample_start) is int and sample_start >= 0,
             "sample_start must be a nonnegative integer")
    _require(type(sample_count) is int and sample_count > 0,
             "sample_count must be a positive integer")
    audio_mode = audio_reference_root is not None
    _require((golden_bundle is not None) != audio_mode,
             "select exactly one vector source: golden_bundle or audio_reference_root")

    image, image_manifest, validated, sections, model_metadata, program = _load_program(
        image_path, manifest_path
    )
    if golden_bundle is not None:
        inputs, logits, labels, records, vector_source = _golden_vectors(
            golden_bundle, sample_start, sample_count
        )
    else:
        _require(checkpoint is not None and source_checkpoint is not None and data_root is not None,
                 "audio mode requires checkpoint, source_checkpoint, and data_root")
        inputs, logits, labels, records, vector_source = _audio_vectors(
            audio_reference_root,
            checkpoint,
            source_checkpoint,
            data_root,
            sample_start,
            sample_count,
            dataset_version,
            dataset_seed,
            reference_batch_size,
        )

    # This is the independent cross-chain gate.  The image was compiled once;
    # each new vector oracle must nevertheless equal execution of those exact
    # packed bytes before it may be published for RTL.
    for index, (input_whc, expected_logits) in enumerate(zip(inputs, logits)):
        try:
            actual = program.run(
                np.frombuffer(input_whc, dtype=np.int8).reshape(101, 40, 1),
                layout="WHC",
            ).output_nchw
        except packed_reference.ReferenceModelError as exc:
            raise FixtureExportError(
                f"packed reference failed at fixture sample {index}: {exc}"
            ) from exc
        _require(isinstance(actual, np.ndarray),
                 f"packed reference output {index} is not an ndarray")
        _require(actual.dtype == np.dtype(np.int8),
                 f"packed reference output {index} dtype is not int8")
        _require(tuple(actual.shape) == (1, LOGITS_BYTES_PER_SAMPLE, 1, 1),
                 f"packed reference output {index} shape is not [1,12,1,1]")
        _require(actual.flags.c_contiguous,
                 f"packed reference output {index} is not contiguous")
        actual_logits = actual.tobytes(order="C")
        _require(
            actual_logits == expected_logits,
            "packed-image/canonical logits mismatch at fixture sample "
            f"{index}: got {_signed_values(actual_logits)}, "
            f"expected {_signed_values(expected_logits)}",
        )
        records[index]["packed_reference_logits_sha256"] = _sha256(actual_logits)
        records[index]["packed_reference_bit_exact"] = True

    files: dict[str, bytes] = {}
    artifacts: list[dict[str, Any]] = []

    def add_mem(filename: str, payload: bytes, word_bytes: int, kind: str) -> None:
        file_bytes = full_exporter._mem_bytes(payload, word_bytes)
        files[filename] = file_bytes
        artifacts.append(
            full_exporter._artifact_record(
                filename=filename,
                file_bytes=file_bytes,
                kind=kind,
                payload=payload,
                word_bits=word_bytes * 8,
            )
        )

    descriptor_payload = sections["DESCRIPTOR"]
    add_mem(DESCRIPTOR_MEM, descriptor_payload, abi.DESCRIPTOR_BYTES, "descriptor_bank_128b")
    for bank, filename in enumerate(WEIGHT_MEMS):
        add_mem(filename, sections[f"WEIGHT_BANK{bank}"], 4, "weight_bank_32b")
    for bank, filename in enumerate(PARAMETER_MEMS):
        add_mem(
            filename,
            sections[f"PARAMETER_BANK{bank}"],
            abi.PARAMETER_RECORD_BYTES,
            "parameter_bank_128b",
        )
    add_mem(LUT_MEM, sections["LUT_BACKING"], 1, "lut_backing_8b")

    input_stream = b"".join(inputs)
    logits_stream = b"".join(logits)
    labels_stream = bytes(labels)
    for filename, payload, kind in (
        (INPUTS_BIN, input_stream, "sample_major_input_whc_signed_8b"),
        (LOGITS_BIN, logits_stream, "sample_major_logits_signed_8b"),
        (LABELS_BIN, labels_stream, "sample_major_label_unsigned_8b"),
    ):
        files[filename] = payload
        artifacts.append(
            full_exporter._artifact_record(
                filename=filename,
                file_bytes=payload,
                kind=kind,
                payload=payload,
                word_bits=8,
            )
        )

    embedded_source = model_metadata.get("source")
    _require(isinstance(embedded_source, Mapping), "packed program source provenance is missing")
    try:
        image_sidecar = json.loads(image_manifest.decode("utf-8"))
    except (UnicodeError, json.JSONDecodeError) as exc:
        raise FixtureExportError(f"cannot decode validated image manifest: {exc}") from exc
    _require(isinstance(image_sidecar, Mapping), "image manifest root is not an object")
    abi_schema_sha256 = image_sidecar.get("abi_schema_sha256")
    abi_schema_revision = image_sidecar.get("abi_schema_revision")
    _require(
        isinstance(abi_schema_sha256, str) and len(abi_schema_sha256) == 64,
        "image manifest ABI schema SHA256 is missing",
    )
    _require(
        type(abi_schema_revision) is int and abi_schema_revision > 0,
        "image manifest ABI schema revision is missing",
    )
    correct = sum(
        record["label"] == record["expected_prediction"] for record in records
    )
    manifest: dict[str, Any] = {
        "artifacts": sorted(artifacts, key=lambda item: item["file"]),
        "execution_contract": {
            "compile_elaborate_count": 1,
            "model_load_count": 1,
            "descriptor_commit_count": 1,
            "job_count": sample_count,
            "reset_between_jobs": False,
            "output_physical_bytes_per_job": 16,
            "output_zero_pad_bytes_per_job": 4,
        },
        "format": FIXTURE_FORMAT,
        "program": {
            "abi_schema_revision": abi_schema_revision,
            "abi_schema_sha256": abi_schema_sha256,
            "descriptor_count": validated["header"]["descriptor_count"],
            "image_abi_major": validated["header"]["image_abi_major"],
            "image_abi_minor": validated["header"]["image_abi_minor"],
            "model_id": validated["header"]["model_id"],
            "numeric_profile": validated["header"]["numeric_profile"],
            "program_id": validated["header"]["program_id"],
        },
        "sources": {
            "model_image": {"bytes": len(image), "sha256": _sha256(image)},
            "image_manifest": {
                "bytes": len(image_manifest),
                "sha256": _sha256(image_manifest),
            },
            "embedded_compile_audit": dict(embedded_source),
            "vectors": vector_source,
        },
        "vectors": {
            "count": sample_count,
            "sample_start": sample_start,
            "input_file": INPUTS_BIN,
            "input_bytes_per_sample": INPUT_BYTES_PER_SAMPLE,
            "input_payload_sha256": _sha256(input_stream),
            "logits_file": LOGITS_BIN,
            "logits_bytes_per_sample": LOGITS_BYTES_PER_SAMPLE,
            "logits_payload_sha256": _sha256(logits_stream),
            "labels_file": LABELS_BIN,
            "labels_bytes_per_sample": 1,
            "labels_payload_sha256": _sha256(labels_stream),
            "packed_reference_bit_exact_samples": sample_count,
            "expected_correct": correct,
            "expected_accuracy_percent": 100.0 * correct / sample_count,
            "samples": records,
        },
        "version": FIXTURE_VERSION,
    }
    manifest_bytes = full_exporter._canonical_json_bytes(manifest)
    manifest_sha = _sha256(manifest_bytes)
    files[FIXTURE_MANIFEST] = manifest_bytes
    files[FIXTURE_MANIFEST_SHA256] = (
        f"{manifest_sha}  {FIXTURE_MANIFEST}\n".encode("ascii")
    )
    return Fixture(
        files=dict(sorted(files.items())),
        manifest=manifest,
        manifest_sha256=manifest_sha,
    )


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--golden-bundle", type=Path)
    source.add_argument("--audio-reference-root", type=Path)
    parser.add_argument("--checkpoint", type=Path)
    parser.add_argument("--source-checkpoint", type=Path)
    parser.add_argument("--data-root", type=Path)
    parser.add_argument("--dataset-version", type=int, choices=(1, 2), default=1)
    parser.add_argument("--dataset-seed", type=int, default=0)
    parser.add_argument("--reference-batch-size", type=int, default=64)
    parser.add_argument("--sample-start", type=int, default=0)
    parser.add_argument("--sample-count", type=int, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--force", action="store_true")
    mode.add_argument("--check", action="store_true")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    try:
        fixture = build_fixture(
            args.image,
            args.manifest,
            sample_start=args.sample_start,
            sample_count=args.sample_count,
            golden_bundle=args.golden_bundle,
            audio_reference_root=args.audio_reference_root,
            checkpoint=args.checkpoint,
            source_checkpoint=args.source_checkpoint,
            data_root=args.data_root,
            dataset_version=args.dataset_version,
            dataset_seed=args.dataset_seed,
            reference_batch_size=args.reference_batch_size,
        )
        output = publish_fixture(
            fixture, args.out_dir, force=args.force, check=args.check
        )
    except (
        FixtureExportError,
        bundle_reader.BundleError,
        image_packer.ImagePackerError,
        abi.AbiError,
        packed_reference.ReferenceModelError,
        OSError,
    ) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    action = "checked" if args.check else "exported"
    print(
        f"PASS: {action} samples={args.sample_count} sample_start={args.sample_start} "
        f"logits_bytes={args.sample_count * LOGITS_BYTES_PER_SAMPLE} "
        f"fixture_sha256={fixture.manifest_sha256} output={output}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
