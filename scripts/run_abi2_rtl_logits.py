#!/usr/bin/env python3
"""Compile ABI2 RTL once, then run a compact multi-speech logits fixture."""

from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import queue
import re
import subprocess
import sys
import threading
import time
import uuid

import numpy as np


ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
TOOLS_DIR = ROOT / "tools"
for _module_dir in (SCRIPTS, TOOLS_DIR):
    if str(_module_dir) not in sys.path:
        sys.path.insert(0, str(_module_dir))

import export_kws_w8a8_logits_fixture as fixture_exporter
import run_abi2_rtl_regression as regression


TOP = "abi2_kws_logits_e2e_tb"
TESTBENCH = ROOT / "tb/v1/unit/abi2_kws_logits_e2e_tb.sv"
PASS_MARKER = f"{TOP} PASS"
FIXTURE_FORMAT = "kws_npu_w8a8_rtl_logits_fixture"
FIXTURE_VERSION = 1
IMAGE_SHA256 = "0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f"
IMAGE_MANIFEST_SHA256 = (
    "70bc8105849feec8d37a8095ea33039d92dae5ef0717287762e2c56a5c0a9cab"
)
ABI_SCHEMA_SHA256 = "a64e464e8a0a72b4a89eba0b7e6974821ebcdf8c9d297d6efaefbfa8cd582075"
PRODUCTION_IMAGE = ROOT / "build/w8a8_program/model_image.bin"
PRODUCTION_IMAGE_MANIFEST = ROOT / "build/w8a8_program/manifest.json"
CIM_MACRO_MODEL = ROOT / "tb/v1/models/abi2_cim_macro_model.sv"
QAT_CHECKPOINT_SHA256 = "4fbe339b46c17815acb9961d6fb51ac7ec4264a19a908e2034814907230106dd"
SOURCE_CHECKPOINT_SHA256 = "a11238ba0a6250195b1aa5cbb12169b72f6fd155a7f50b4219fc9b0a7bb28a77"
DATA_PY_SHA256 = "313941e368921ce86b1409184d502655e71da3a2ae6df19be95683c082d302d2"
DATASET_INDEX_SHA256 = "f383116b6b83b1dcbe8f41092117b23389ed329e0c5bdee376f3cf94a675eeb9"
INPUT_SCALE = 0.1087835505604744
GOLDEN_BUNDLE_SHA256 = "0259f5964d693d363f9f8d2192cb676f25a5ff4cf8c52967088fc6545e22653c"
GOLDEN_MANIFEST_SHA256 = "b99f4f9a000dda147c57b23a474610f1239481706ba2d12291794c691e9a83ee"
EXPECTED_ARTIFACTS = frozenset(
    {
        "descriptors.mem",
        "weight_bank0.mem",
        "weight_bank1.mem",
        "weight_bank2.mem",
        "weight_bank3.mem",
        "param_bank0.mem",
        "param_bank1.mem",
        "param_bank2.mem",
        "param_bank3.mem",
        "lut.mem",
        "inputs.bin",
        "golden_logits.bin",
        "labels.bin",
    }
)
SAMPLE_RE = re.compile(
    r"^ABI2_LOGITS_SAMPLE PASS fixture_index=(\d+) label=(\d+) "
    r"prediction=(\d+) cycles=(\d+)\s*$",
    flags=re.MULTILINE,
)


class FixtureVerificationError(ValueError):
    """The compact fixture is incomplete, unpinned, or internally inconsistent."""


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise FixtureVerificationError(message)


def _sha256(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()


def _canonical_json(payload: dict[str, object]) -> str:
    return json.dumps(
        payload,
        ensure_ascii=False,
        indent=2,
        sort_keys=True,
        allow_nan=False,
    ) + "\n"


def verify_fixture(fixture_dir: str | Path) -> tuple[Path, dict[str, object], str]:
    """Fail closed on manifest, provenance, artifact, and per-sample drift."""

    root = Path(fixture_dir).expanduser().resolve()
    _require(root.is_dir(), f"fixture directory does not exist: {root}")
    manifest_path = root / "fixture_manifest.json"
    digest_path = root / "fixture_manifest.sha256"
    _require(manifest_path.is_file(), f"fixture manifest is missing: {manifest_path}")
    _require(digest_path.is_file(), f"fixture manifest digest is missing: {digest_path}")
    try:
        manifest_bytes = manifest_path.read_bytes()
        manifest = json.loads(manifest_bytes.decode("utf-8"))
        digest_fields = digest_path.read_text(encoding="ascii").strip().split()
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise FixtureVerificationError(f"cannot decode fixture manifest: {exc}") from exc
    _require(isinstance(manifest, dict), "fixture manifest root is not an object")
    manifest_sha = _sha256(manifest_bytes)
    _require(
        len(digest_fields) == 2
        and digest_fields[0] == manifest_sha
        and digest_fields[1].lstrip("*") == "fixture_manifest.json",
        "fixture_manifest.sha256 does not authenticate the exact manifest",
    )
    _require(manifest.get("format") == FIXTURE_FORMAT, "unexpected fixture format")
    _require(manifest.get("version") == FIXTURE_VERSION, "unexpected fixture version")

    program = manifest.get("program")
    _require(isinstance(program, dict), "fixture program metadata is missing")
    for field, expected in (
        ("abi_schema_revision", 7),
        ("abi_schema_sha256", ABI_SCHEMA_SHA256),
        ("descriptor_count", 69),
        ("model_id", 0x4B575369),
        ("program_id", 0x4B571069),
        ("image_abi_major", 2),
        ("image_abi_minor", 0),
        ("numeric_profile", 2),
    ):
        _require(program.get(field) == expected, f"fixture program.{field} is not pinned")
    sources = manifest.get("sources")
    _require(isinstance(sources, dict), "fixture source provenance is missing")
    model_image = sources.get("model_image")
    image_manifest = sources.get("image_manifest")
    _require(
        isinstance(model_image, dict) and model_image.get("sha256") == IMAGE_SHA256,
        "fixture model image SHA256 is not the signed production image",
    )
    _require(
        isinstance(image_manifest, dict)
        and image_manifest.get("sha256") == IMAGE_MANIFEST_SHA256,
        "fixture image manifest SHA256 is not the signed production sidecar",
    )

    artifacts = manifest.get("artifacts")
    _require(isinstance(artifacts, list), "fixture artifact inventory is missing")
    seen: set[str] = set()
    for index, artifact in enumerate(artifacts):
        _require(isinstance(artifact, dict), f"artifact {index} is not an object")
        filename = artifact.get("file")
        _require(isinstance(filename, str) and filename, f"artifact {index} has no file")
        _require(filename not in seen, f"artifact is duplicated: {filename}")
        seen.add(filename)
        path = (root / filename).resolve()
        try:
            path.relative_to(root)
        except ValueError as exc:
            raise FixtureVerificationError(f"artifact escapes fixture root: {filename}") from exc
        _require(path.is_file(), f"fixture artifact is missing: {filename}")
        payload = path.read_bytes()
        _require(artifact.get("bytes") == len(payload), f"artifact byte count drift: {filename}")
        _require(artifact.get("sha256") == _sha256(payload), f"artifact SHA256 drift: {filename}")
    _require(seen == EXPECTED_ARTIFACTS, "fixture artifact inventory is not exact")

    vectors = manifest.get("vectors")
    contract = manifest.get("execution_contract")
    _require(isinstance(vectors, dict), "fixture vector metadata is missing")
    _require(isinstance(contract, dict), "fixture execution contract is missing")
    count = vectors.get("count")
    _require(type(count) is int and count > 0, "fixture vector count is invalid")
    _require(vectors.get("input_bytes_per_sample") == 4_040,
             "fixture input is not 4,040 bytes per sample")
    _require(vectors.get("logits_bytes_per_sample") == 12,
             "fixture oracle is not exactly 12 bytes per sample")
    _require(vectors.get("labels_bytes_per_sample") == 1,
             "fixture label is not exactly one byte per sample")
    _require(
        contract.get("compile_elaborate_count") == 1
        and contract.get("model_load_count") == 1
        and contract.get("descriptor_commit_count") == 1
        and contract.get("job_count") == count
        and contract.get("reset_between_jobs") is False,
        "fixture does not request compile/load-once run-many execution",
    )
    _require(
        contract.get("output_physical_bytes_per_job") == 16
        and contract.get("output_zero_pad_bytes_per_job") == 4,
        "fixture output contract is not 12 logits plus four zero pad bytes",
    )
    _require(vectors.get("input_file") == "inputs.bin",
             "fixture input file name is not canonical")
    _require(vectors.get("logits_file") == "golden_logits.bin",
             "fixture logits file name is not canonical")
    _require(vectors.get("labels_file") == "labels.bin",
             "fixture labels file name is not canonical")
    input_payload = (root / str(vectors.get("input_file"))).read_bytes()
    logits_payload = (root / str(vectors.get("logits_file"))).read_bytes()
    labels_payload = (root / str(vectors.get("labels_file"))).read_bytes()
    _require(len(input_payload) == count * 4_040, "input stream length is inconsistent")
    _require(len(logits_payload) == count * 12, "logits stream length is inconsistent")
    _require(len(labels_payload) == count, "label stream length is inconsistent")
    _require(vectors.get("input_payload_sha256") == _sha256(input_payload),
             "input stream payload SHA256 is inconsistent")
    _require(vectors.get("logits_payload_sha256") == _sha256(logits_payload),
             "logits stream payload SHA256 is inconsistent")
    _require(vectors.get("labels_payload_sha256") == _sha256(labels_payload),
             "label stream payload SHA256 is inconsistent")

    samples = vectors.get("samples")
    _require(isinstance(samples, list) and len(samples) == count,
             "fixture per-sample inventory is incomplete")
    sample_start = vectors.get("sample_start")
    _require(type(sample_start) is int and sample_start >= 0,
             "fixture sample_start is invalid")
    correct = 0
    for index, sample in enumerate(samples):
        _require(isinstance(sample, dict), f"sample {index} is not an object")
        _require(type(sample.get("fixture_index")) is int
                 and sample.get("fixture_index") == index,
                 f"sample {index} index mismatch")
        _require(type(sample.get("source_index")) is int
                 and sample.get("source_index") == sample_start + index,
                 f"sample {index} source index mismatch")
        _require(isinstance(sample.get("source"), dict),
                 f"sample {index} source provenance is missing")
        input_bytes = input_payload[index * 4_040 : (index + 1) * 4_040]
        logits_bytes = logits_payload[index * 12 : (index + 1) * 12]
        _require(sample.get("input_whc_sha256") == _sha256(input_bytes),
                 f"sample {index} input SHA256 mismatch")
        _require(sample.get("logits_sha256") == _sha256(logits_bytes),
                 f"sample {index} logits SHA256 mismatch")
        signed = [value if value < 128 else value - 256 for value in logits_bytes]
        prediction = max(range(12), key=lambda item: signed[item])
        _require(type(sample.get("expected_prediction")) is int
                 and sample.get("expected_prediction") == prediction,
                 f"sample {index} expected prediction mismatch")
        _require(type(sample.get("label")) is int and 0 <= sample["label"] < 12,
                 f"sample {index} label is out of range")
        _require(labels_payload[index] == sample.get("label"),
                 f"sample {index} label mismatch")
        _require(sample.get("packed_reference_bit_exact") is True,
                 f"sample {index} lacks packed-reference cross-check")
        correct += int(prediction == labels_payload[index])
    _require(vectors.get("packed_reference_bit_exact_samples") == count,
             "not every sample passed packed-reference cross-check")
    _require(vectors.get("expected_correct") == correct,
             "fixture expected-correct count is inconsistent")
    return root, manifest, manifest_sha


def verify_production_binding(
    fixture_root: Path,
    manifest: dict[str, object],
    image_path: Path = PRODUCTION_IMAGE,
    image_manifest_path: Path = PRODUCTION_IMAGE_MANIFEST,
) -> int:
    """Bind the program files and compact logits to the actual pinned image."""

    try:
        image_bytes = image_path.read_bytes()
        image_manifest_bytes = image_manifest_path.read_bytes()
    except OSError as exc:
        raise FixtureVerificationError(
            f"cannot read the pinned production image: {exc}"
        ) from exc
    _require(_sha256(image_bytes) == IMAGE_SHA256,
             "local production image SHA256 is not pinned")
    _require(_sha256(image_manifest_bytes) == IMAGE_MANIFEST_SHA256,
             "local production image manifest SHA256 is not pinned")
    try:
        (
            _image,
            _sidecar,
            _validated,
            sections,
            _model_metadata,
            program,
        ) = fixture_exporter._load_program(image_path, image_manifest_path)
    except fixture_exporter.FixtureExportError as exc:
        raise FixtureVerificationError(
            f"cannot decode the pinned production image: {exc}"
        ) from exc

    full = fixture_exporter.full_exporter
    expected_program_files: dict[str, bytes] = {
        fixture_exporter.DESCRIPTOR_MEM: full._mem_bytes(
            sections["DESCRIPTOR"], fixture_exporter.abi.DESCRIPTOR_BYTES
        ),
        fixture_exporter.LUT_MEM: full._mem_bytes(sections["LUT_BACKING"], 1),
    }
    for bank, filename in enumerate(fixture_exporter.WEIGHT_MEMS):
        expected_program_files[filename] = full._mem_bytes(
            sections[f"WEIGHT_BANK{bank}"], 4
        )
    for bank, filename in enumerate(fixture_exporter.PARAMETER_MEMS):
        expected_program_files[filename] = full._mem_bytes(
            sections[f"PARAMETER_BANK{bank}"],
            fixture_exporter.abi.PARAMETER_RECORD_BYTES,
        )
    for filename, expected in expected_program_files.items():
        _require(
            (fixture_root / filename).read_bytes() == expected,
            f"fixture program artifact is not derived from the pinned image: {filename}",
        )

    vectors = manifest["vectors"]
    _require(isinstance(vectors, dict), "fixture vector metadata is missing")
    count = int(vectors["count"])
    input_payload = (fixture_root / str(vectors["input_file"])).read_bytes()
    logits_payload = (fixture_root / str(vectors["logits_file"])).read_bytes()
    for index in range(count):
        input_whc = input_payload[index * 4_040 : (index + 1) * 4_040]
        expected_logits = logits_payload[index * 12 : (index + 1) * 12]
        try:
            actual = program.run(
                np.frombuffer(input_whc, dtype=np.int8).reshape(101, 40, 1),
                layout="WHC",
            ).output_nchw
        except fixture_exporter.packed_reference.ReferenceModelError as exc:
            raise FixtureVerificationError(
                f"packed production image failed at fixture sample {index}: {exc}"
            ) from exc
        _require(isinstance(actual, np.ndarray),
                 f"packed production output {index} is not an ndarray")
        _require(actual.dtype == np.dtype(np.int8),
                 f"packed production output {index} dtype is not int8")
        _require(tuple(actual.shape) == (1, 12, 1, 1),
                 f"packed production output {index} shape is not [1,12,1,1]")
        _require(actual.flags.c_contiguous,
                 f"packed production output {index} is not contiguous")
        actual_logits = actual.tobytes(order="C")
        _require(
            actual_logits == expected_logits,
            f"fixture logits are not bound to the production image at sample {index}",
        )
    return count


def verify_vector_source_binding(
    fixture_root: Path, manifest: dict[str, object]
) -> dict[str, object]:
    """Authenticate either the frozen golden source or real WAV-to-A8 inputs."""

    sources = manifest.get("sources")
    _require(isinstance(sources, dict), "fixture source provenance is missing")
    source = sources.get("vectors")
    _require(isinstance(source, dict), "fixture vector-source provenance is missing")
    kind = source.get("kind")
    if kind == "authenticated_integer_golden_bundle":
        _require(source.get("bundle_sha256") == GOLDEN_BUNDLE_SHA256,
                 "golden vector bundle SHA256 is not pinned")
        _require(source.get("manifest_sha256") == GOLDEN_MANIFEST_SHA256,
                 "golden vector manifest SHA256 is not pinned")
        _require(source.get("sample_count") == 8,
                 "golden vector bundle sample count is not pinned")
        return {
            "kind": kind,
            "bundle_sha256": GOLDEN_BUNDLE_SHA256,
            "manifest_sha256": GOLDEN_MANIFEST_SHA256,
        }

    _require(kind == "deterministic_real_speech_integer_reference",
             "fixture vector source kind is not recognized")
    _require(source.get("dataset_version") == 1 and source.get("dataset_seed") == 0,
             "real-speech dataset version/seed is not pinned")
    _require(source.get("dataset_samples") == 3_081,
             "real-speech deterministic dataset size is not 3,081")
    checkpoint = source.get("checkpoint")
    source_checkpoint = source.get("source_checkpoint")
    _require(isinstance(checkpoint, dict) and isinstance(source_checkpoint, dict),
             "real-speech checkpoint provenance is missing")
    _require(checkpoint.get("sha256") == QAT_CHECKPOINT_SHA256,
             "QAT checkpoint SHA256 is not pinned")
    _require(source_checkpoint.get("sha256") == SOURCE_CHECKPOINT_SHA256,
             "source checkpoint SHA256 is not pinned")
    for record, expected, name in (
        (checkpoint, QAT_CHECKPOINT_SHA256, "QAT checkpoint"),
        (source_checkpoint, SOURCE_CHECKPOINT_SHA256, "source checkpoint"),
    ):
        path = Path(str(record.get("path", ""))).expanduser().resolve()
        _require(path.is_file(), f"{name} file is missing: {path}")
        payload = path.read_bytes()
        _require(len(payload) == record.get("bytes") and _sha256(payload) == expected,
                 f"{name} file bytes do not match provenance")

    reference_root = Path(str(source.get("reference_root", ""))).expanduser().resolve()
    data_root = Path(str(source.get("data_root", ""))).expanduser().resolve()
    _require(reference_root.is_dir(), "real-speech reference root is missing")
    _require(data_root.is_dir(), "real-speech data root is missing")
    data_source = reference_root / "hw_qat/data.py"
    _require(data_source.is_file() and _sha256(data_source.read_bytes()) == DATA_PY_SHA256,
             "real-speech dataset/frontend source is not pinned")

    try:
        import soundfile as sf
        import torch
        import torch.nn.functional as torch_functional

        spec = importlib.util.spec_from_file_location(
            "_abi2_locked_audio_data", data_source
        )
        if spec is None or spec.loader is None:
            raise ImportError(f"cannot load module spec for {data_source}")
        data_module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(data_module)
        dataset = data_module.DeterministicSpeechCommands(data_root, version=1, seed=0)
    except (ImportError, OSError, RuntimeError, TypeError, ValueError) as exc:
        raise FixtureVerificationError(
            f"cannot initialize pinned real-speech source: {exc}"
        ) from exc
    _require(len(dataset) == 3_081, "real-speech dataset does not contain 3,081 samples")

    index_records: list[dict[str, object]] = []
    try:
        for index, (path, label) in enumerate(zip(dataset.paths, dataset.labels)):
            resolved = path.resolve()
            relative = resolved.relative_to(data_root).as_posix()
            wav = resolved.read_bytes()
            index_records.append(
                {
                    "bytes": len(wav),
                    "index": index,
                    "label": int(label),
                    "relative_path": relative,
                    "wav_sha256": _sha256(wav),
                }
            )
    except (OSError, ValueError) as exc:
        raise FixtureVerificationError(
            f"cannot fingerprint deterministic real-speech index: {exc}"
        ) from exc
    encoded_index = json.dumps(
        index_records, ensure_ascii=False, sort_keys=True, separators=(",", ":"),
        allow_nan=False,
    ).encode("utf-8") + b"\n"
    index_sha = _sha256(encoded_index)
    _require(index_sha == DATASET_INDEX_SHA256,
             "deterministic 3,081-sample dataset index SHA256 is not pinned")

    vectors = manifest["vectors"]
    _require(isinstance(vectors, dict), "fixture vector metadata is missing")
    samples = vectors["samples"]
    _require(isinstance(samples, list), "fixture sample inventory is missing")
    input_payload = (fixture_root / "inputs.bin").read_bytes()
    frontend_metadata = source.get("frontend")
    _require(isinstance(frontend_metadata, dict), "frontend provenance is missing")
    _require(frontend_metadata.get("network_input_scale") == INPUT_SCALE,
             "network input quantization scale is not pinned")
    _require(frontend_metadata.get("network_input_shape_nchw") == [1, 1, 40, 101],
             "network input shape is not pinned")

    frontend = data_module.LogMelFrontend().eval()
    batch_size = 64
    for batch_start in range(0, len(samples), batch_size):
        batch_samples = samples[batch_start : batch_start + batch_size]
        waveforms = []
        for local_index, sample in enumerate(batch_samples):
            fixture_index = batch_start + local_index
            _require(isinstance(sample, dict),
                     f"sample {fixture_index} provenance is not an object")
            source_index = sample["source_index"]
            _require(0 <= source_index < len(index_records),
                     f"sample {fixture_index} source index is out of range")
            expected_index = index_records[source_index]
            source_record = sample["source"]
            _require(isinstance(source_record, dict),
                     f"sample {fixture_index} WAV provenance is missing")
            expected_path = data_root / str(expected_index["relative_path"])
            actual_path = Path(str(source_record.get("path", ""))).expanduser().resolve()
            _require(actual_path == expected_path.resolve(),
                     f"sample {fixture_index} path differs from deterministic index")
            _require(
                source_record.get("index") == source_index
                and source_record.get("label") == sample["label"]
                and sample["label"] == expected_index["label"]
                and source_record.get("bytes") == expected_index["bytes"]
                and source_record.get("sha256") == expected_index["wav_sha256"],
                f"sample {fixture_index} WAV identity/label is not pinned",
            )
            try:
                audio, sample_rate = sf.read(
                    str(actual_path), dtype="float32", always_2d=True
                )
            except (OSError, RuntimeError) as exc:
                raise FixtureVerificationError(
                    f"cannot decode sample {fixture_index}: {exc}"
                ) from exc
            _require(sample_rate == 16_000,
                     f"sample {fixture_index} is not 16 kHz")
            waveform = torch.from_numpy(np.ascontiguousarray(audio.T))
            if waveform.shape[0] != 1:
                waveform = waveform.mean(dim=0, keepdim=True)
            length = waveform.shape[-1]
            if length < 16_000:
                waveform = torch_functional.pad(waveform, (0, 16_000 - length))
            elif length > 16_000:
                waveform = waveform[..., :16_000]
            waveforms.append(waveform)
        try:
            with torch.inference_mode():
                logmel = frontend(torch.stack(waveforms, dim=0))
                integer_input = torch.round(logmel / INPUT_SCALE).clamp(
                    -128, 127
                ).to(torch.int8).cpu().contiguous()
        except (RuntimeError, TypeError, ValueError) as exc:
            raise FixtureVerificationError(
                f"pinned WAV frontend failed at batch {batch_start}: {exc}"
            ) from exc
        _require(tuple(integer_input.shape) == (len(batch_samples), 1, 40, 101),
                 "pinned WAV frontend produced an unexpected shape")
        for local_index in range(len(batch_samples)):
            fixture_index = batch_start + local_index
            nchw = integer_input[local_index].numpy().tobytes(order="C")
            whc, _shape_nchw, _shape_whc = (
                fixture_exporter.full_exporter._nchw_sample_to_whc(
                    nchw, (1, 1, 40, 101), 0
                )
            )
            expected = input_payload[
                fixture_index * 4_040 : (fixture_index + 1) * 4_040
            ]
            _require(whc == expected,
                     f"sample {fixture_index} WAV-to-A8 input is not bit-exact")
    return {
        "kind": kind,
        "dataset_index_sha256": index_sha,
        "dataset_samples": len(dataset),
        "frontend_source_sha256": DATA_PY_SHA256,
        "qat_checkpoint_sha256": QAT_CHECKPOINT_SHA256,
        "source_checkpoint_sha256": SOURCE_CHECKPOINT_SHA256,
        "wav_to_a8_bit_exact_samples": len(samples),
    }


def _git_state() -> tuple[str | None, bool | None]:
    revision = regression.run(["git", "rev-parse", "HEAD"], ROOT, timeout=30)
    status = regression.run(["git", "status", "--porcelain"], ROOT, timeout=30)
    return (
        revision.stdout.strip() if revision.returncode == 0 else None,
        bool(status.stdout.strip()) if status.returncode == 0 else None,
    )


def attest_compiled_sources(sources: list[str]) -> dict[str, object]:
    """Hash every source/configuration file that determines the RTL snapshot."""

    paths = [regression.FILELIST, *(Path(item) for item in sources), TESTBENCH,
             CIM_MACRO_MODEL]
    records: list[dict[str, object]] = []
    seen: set[Path] = set()
    for candidate in paths:
        resolved = candidate.resolve()
        if resolved in seen:
            continue
        seen.add(resolved)
        if not resolved.is_file():
            raise FileNotFoundError(f"compiled-source dependency is missing: {resolved}")
        try:
            display_path = resolved.relative_to(ROOT).as_posix()
        except ValueError:
            display_path = str(resolved)
        payload = resolved.read_bytes()
        records.append(
            {
                "bytes": len(payload),
                "path": display_path,
                "sha256": _sha256(payload),
            }
        )
    records.sort(key=lambda item: str(item["path"]))
    encoded = json.dumps(
        records, ensure_ascii=False, sort_keys=True, separators=(",", ":"),
        allow_nan=False,
    ).encode("utf-8") + b"\n"
    return {
        "aggregate_sha256": _sha256(encoded),
        "file_count": len(records),
        "files": records,
    }


def _stream_process(
    command: list[str], cwd: Path, timeout: int
) -> tuple[int, str, float, bool]:
    """Stream sample progress while retaining exact simulator output."""

    started = time.monotonic()
    process = subprocess.Popen(
        command,
        cwd=cwd,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        errors="replace",
    )
    lines: list[str] = []
    timed_out = False
    assert process.stdout is not None
    output_queue: queue.Queue[str | None] = queue.Queue()

    def read_output() -> None:
        try:
            for line in process.stdout:
                output_queue.put(line)
        finally:
            output_queue.put(None)

    reader = threading.Thread(target=read_output, daemon=True)
    reader.start()

    def terminate_tree() -> None:
        if process.poll() is not None:
            return
        if os.name == "nt":
            try:
                subprocess.run(
                    ["taskkill", "/PID", str(process.pid), "/T", "/F"],
                    check=False,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=10,
                )
            except (OSError, subprocess.TimeoutExpired):
                pass
        if process.poll() is None:
            process.kill()

    try:
        while True:
            elapsed = time.monotonic() - started
            if elapsed > timeout:
                timed_out = True
                terminate_tree()
                break
            try:
                line = output_queue.get(timeout=min(0.25, timeout - elapsed))
            except queue.Empty:
                continue
            if line is None:
                break
            lines.append(line)
            if line.startswith("ABI2_LOGITS_SAMPLE"):
                print(line, end="", flush=True)
    finally:
        terminate_tree()
        return_code = process.wait()
        reader.join(timeout=5)
        process.stdout.close()
        while True:
            try:
                line = output_queue.get_nowait()
            except queue.Empty:
                break
            if line is not None:
                lines.append(line)
    return return_code, "".join(lines), time.monotonic() - started, timed_out


def _write_report(path: Path, payload: dict[str, object], simulator_output: str) -> None:
    path = path.expanduser().resolve()
    path.parent.mkdir(parents=True, exist_ok=True)
    log_path = path.with_suffix(path.suffix + ".xsim.log")
    log_path.write_text(simulator_output, encoding="utf-8")
    payload["simulator_log"] = str(log_path)
    path.write_text(_canonical_json(payload), encoding="utf-8")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture-dir", type=Path, required=True)
    parser.add_argument("--xsim-bin", type=Path)
    parser.add_argument("--timeout-seconds", type=int)
    parser.add_argument(
        "--simulation-batch-size",
        type=int,
        help="maximum run-many jobs per XSim process (default: all samples)",
    )
    parser.add_argument("--report", type=Path)
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args(argv)

    try:
        fixture_root, manifest, fixture_sha = verify_fixture(args.fixture_dir)
    except (OSError, UnicodeError, FixtureVerificationError) as exc:
        print(f"[FAIL] compact fixture provenance: {exc}")
        return 1
    vectors = manifest["vectors"]
    samples = vectors["samples"]
    sample_count = int(vectors["count"])
    batch_size = args.simulation_batch_size or sample_count
    print(f"[PASS] compact fixture provenance: {fixture_sha} ({sample_count} samples)")
    binding_started = time.monotonic()
    try:
        bound_samples = verify_production_binding(fixture_root, manifest)
    except (OSError, FixtureVerificationError) as exc:
        print(f"[FAIL] compact fixture production binding: {exc}")
        return 1
    binding_seconds = time.monotonic() - binding_started
    print(
        "[PASS] compact fixture production binding: "
        f"program bytes + {bound_samples * 12} logits bytes "
        f"({binding_seconds:.2f}s)"
    )
    source_binding_started = time.monotonic()
    try:
        vector_source_attestation = verify_vector_source_binding(
            fixture_root, manifest
        )
    except (OSError, FixtureVerificationError) as exc:
        print(f"[FAIL] compact fixture vector-source binding: {exc}")
        return 1
    source_binding_seconds = time.monotonic() - source_binding_started
    print(
        "[PASS] compact fixture vector-source binding: "
        f"{vector_source_attestation['kind']} ({source_binding_seconds:.2f}s)"
    )

    if not TESTBENCH.is_file():
        print(f"[FAIL] logits testbench not found: {TESTBENCH}")
        return 1
    try:
        sources = regression.rtl_sources()
        source_attestation = attest_compiled_sources(sources)
    except (OSError, UnicodeError) as exc:
        print(f"[FAIL] {exc}")
        return 1
    print(
        "[PASS] compiled RTL source attestation: "
        f"{source_attestation['aggregate_sha256']} "
        f"({source_attestation['file_count']} files)"
    )
    xsim_bin = regression.find_xsim_bin(args.xsim_bin)
    if xsim_bin is None:
        print("[FAIL] xvlog/xelab/xsim toolchain not found")
        return 1
    tools = {
        name: regression.executable_in(xsim_bin, name)
        for name in ("xvlog", "xelab", "xsim")
    }
    if any(tool is None for tool in tools.values()):
        print(f"[FAIL] incomplete XSim toolchain in {xsim_bin}")
        return 1

    work = ROOT / "build" / f"abi2-rtl-logits-{uuid.uuid4().hex}"
    work.mkdir(parents=True)
    compile_seconds = 0.0
    elaborate_seconds = 0.0
    simulation_seconds = 0.0
    compile_invocations = 0
    elaborate_invocations = 0
    simulation_invocations = 0
    simulation_batches: list[dict[str, object]] = []
    simulator_output = ""
    result_status = "FAIL"
    failure: str | None = None
    sample_results: list[dict[str, object]] = []
    try:
        started = time.monotonic()
        compile_invocations += 1
        compile_result = regression.run(
            [
                str(tools["xvlog"]),
                "--sv",
                "--include",
                str(ROOT),
                "--nolog",
                *sources,
                str(TESTBENCH.resolve()),
            ],
            work,
        )
        compile_seconds = time.monotonic() - started
        if compile_result.returncode != 0:
            failure = "xvlog failed"
            simulator_output = compile_result.stdout
            print("[FAIL] compile-once: xvlog")
            print(compile_result.stdout)
        else:
            print(f"[PASS] compile-once: xvlog ({compile_seconds:.2f}s)")

        snapshot = f"{TOP}_sim"
        if failure is None:
            started = time.monotonic()
            elaborate_invocations += 1
            elaborate_result = regression.run(
                [
                    str(tools["xelab"]),
                    TOP,
                    "--snapshot",
                    snapshot,
                    "--timescale",
                    "1ns/1ps",
                    "--nolog",
                ],
                work,
            )
            elaborate_seconds = time.monotonic() - started
            if elaborate_result.returncode != 0:
                failure = "xelab failed"
                simulator_output = elaborate_result.stdout
                print("[FAIL] compile-once: xelab")
                print(elaborate_result.stdout)
            else:
                print(f"[PASS] compile-once: xelab ({elaborate_seconds:.2f}s)")

        if failure is None:
            # XSim 2021.1 takes roughly 35 wall-clock seconds per complete
            # 69-descriptor job on the reference Windows host.  Keep enough
            # margin for loaded machines while still bounding a wedged run.
            if batch_size <= 0:
                failure = "simulation batch size must be positive"
            timeout = args.timeout_seconds or max(600, 60 * min(batch_size, sample_count))
            batch_outputs: list[str] = []
            for batch_start in range(0, sample_count, batch_size):
                if failure is not None:
                    break
                batch_count = min(batch_size, sample_count - batch_start)
                simulation_invocations += 1
                return_code, batch_output, batch_seconds, timed_out = _stream_process(
                    [
                        str(tools["xsim"]),
                        snapshot,
                        "--R",
                        "--onerror",
                        "quit",
                        "--onfinish",
                        "quit",
                        "--nolog",
                        "--nosignalhandlers",
                        "--testplusarg",
                        '"FIXTURE_ROOT=' + fixture_root.as_posix() + '"',
                        "--testplusarg",
                        f'"SAMPLE_START={batch_start}"',
                        "--testplusarg",
                        f'"SAMPLE_COUNT={batch_count}"',
                    ],
                    work,
                    timeout,
                )
                batch_outputs.append(batch_output)
                simulation_seconds += batch_seconds
                simulation_batches.append(
                    {
                        "sample_start": batch_start,
                        "sample_count": batch_count,
                        "seconds": batch_seconds,
                        "return_code": return_code,
                        "timed_out": timed_out,
                    }
                )
                if timed_out:
                    failure = (
                        f"simulation batch starting {batch_start} timeout "
                        f"after {timeout} seconds"
                    )
                elif return_code != 0:
                    failure = f"xsim batch starting {batch_start} returned {return_code}"
                elif re.search(
                    r"(?:^|\n)(?:Error:|Fatal:|FATAL_ERROR)",
                    batch_output,
                    flags=re.IGNORECASE,
                ):
                    failure = f"simulator batch starting {batch_start} reported an error/fatal"
                elif PASS_MARKER not in batch_output:
                    failure = f"testbench PASS marker is missing for batch {batch_start}"
            simulator_output = "".join(batch_outputs)

            parsed = SAMPLE_RE.findall(simulator_output)
            if failure is None and len(parsed) != sample_count:
                failure = f"expected {sample_count} sample records, got {len(parsed)}"
            for fixture_index_text, label_text, prediction_text, cycles_text in parsed:
                fixture_index = int(fixture_index_text)
                if not 0 <= fixture_index < sample_count:
                    failure = f"sample result index is out of range: {fixture_index}"
                    continue
                if fixture_index != len(sample_results):
                    failure = (
                        "sample result indices are not exactly ordered and unique: "
                        f"expected {len(sample_results)}, got {fixture_index}"
                    )
                source = samples[fixture_index]
                label = int(label_text)
                prediction = int(prediction_text)
                if label != source["label"] or prediction != source["expected_prediction"]:
                    failure = f"sample result metadata mismatch at index {fixture_index}"
                sample_results.append(
                    {
                        "fixture_index": fixture_index,
                        "source_index": source["source_index"],
                        "source": source["source"],
                        "label": label,
                        "prediction": prediction,
                        "cycles": int(cycles_text),
                        "logits_bit_exact": True,
                    }
                )
            if failure is None:
                result_status = "PASS"
                print(
                    f"[PASS] run-many: {sample_count}/{sample_count} samples, "
                    f"{sample_count * 12}/{sample_count * 12} logits bytes bit-exact "
                    f"({simulation_seconds:.2f}s)"
                )
            else:
                print(f"[FAIL] run-many: {failure}")
                print(simulator_output[-12_000:])
    finally:
        revision, dirty = _git_state()
        actual_correct = sum(
            int(item["label"] == item["prediction"]) for item in sample_results
        )
        completed_count = len(sample_results)
        all_samples_completed = completed_count == sample_count
        class_counts = Counter(int(sample["label"]) for sample in samples)
        report: dict[str, object] = {
            "format": "kws_npu_abi2_rtl_logits_run_report",
            "version": 1,
            "result": result_status,
            "failure": failure,
            "rtl_commit": revision,
            "rtl_dirty": dirty,
            "compiled_rtl_sources": source_attestation,
            "abi_schema_sha256": manifest["program"]["abi_schema_sha256"],
            "fixture_dir": str(fixture_root),
            "fixture_manifest_sha256": fixture_sha,
            "packed_reference_bound_samples": bound_samples,
            "packed_reference_verification_seconds": binding_seconds,
            "vector_source_attestation": vector_source_attestation,
            "vector_source_verification_seconds": source_binding_seconds,
            "model_image_sha256": IMAGE_SHA256,
            "image_manifest_sha256": IMAGE_MANIFEST_SHA256,
            "simulator_bin": str(xsim_bin),
            "compile_invocations": compile_invocations,
            "elaborate_invocations": elaborate_invocations,
            "simulation_invocations": simulation_invocations,
            "simulation_batch_size": batch_size,
            "simulation_batches": simulation_batches,
            "compile_seconds": compile_seconds,
            "elaborate_seconds": elaborate_seconds,
            "simulation_seconds": simulation_seconds,
            "sample_count": sample_count,
            "completed_samples": completed_count,
            "logits_bytes_expected": sample_count * 12,
            "logits_bytes_bit_exact": completed_count * 12,
            "classification_gate": "statistics_only_no_accuracy_threshold",
            "classification_correct": actual_correct if all_samples_completed else None,
            "classification_accuracy_percent": (
                100.0 * actual_correct / sample_count
                if all_samples_completed and sample_count
                else None
            ),
            "completed_sample_correct": actual_correct,
            "completed_sample_accuracy_percent": (
                100.0 * actual_correct / completed_count if completed_count else None
            ),
            "class_counts": {str(key): class_counts[key] for key in sorted(class_counts)},
            "samples": sample_results,
        }
        if args.report is not None:
            _write_report(args.report, report, simulator_output)
            print(f"[INFO] report: {args.report.expanduser().resolve()}")
        if args.keep:
            print(f"[INFO] kept work directory: {work}")
        else:
            regression.remove_tree(work)
    return 0 if result_status == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
