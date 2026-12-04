"""Shared serialization and authentication for the version-1 stream companion.

The companion changes execution/storage, never the production ABI-2 image.
All dimensions and addresses are generated; paths are not part of its identity.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_BUNDLE = ROOT / "kws-stream-eval-20261013/bundle/bcresnet_w8a8_v1"
DEFAULT_IMAGE = ROOT / "build/w8a8_program/model_image.bin"
DEFAULT_MANIFEST = ROOT / "build/w8a8_program/manifest.json"
DEFAULT_LOWERING = ROOT / "build/w8a8_lowering_ir.json"
DEFAULT_OUT = ROOT / "build/kws_stream_v1"
FORMAT = "kws_npu_stream_schedule"
PROFILE = "hold_whc_c4_depth_includes_newest"
CAUSAL_PROFILE = "causal_hold_whc_c4_depth_includes_newest"
PROFILES = (PROFILE, CAUSAL_PROFILE)
LEGACY_SCHEMA_SHA256 = "a64e464e8a0a72b4a89eba0b7e6974821ebcdf8c9d297d6efaefbfa8cd582075"


class StreamError(ValueError):
    """A stream input, state transition or companion contract is invalid."""


# The fine-tuned profile uses the same V3 BN/ReLU, zero-LUT hardware topology.
# Selecting its ROM and identity is explicit; VB31 remains the default.
QUIET_RTL_IMAGE_IDS = (0x56513031, 0x50513031)  # VQ01/PQ01
QUIET_SOFTWARE_IMAGE_IDS = (0x56513032, 0x50513032)  # VQ02/PQ02
QUIET_220_IMAGE_IDS = (0x56513033, 0x50513033)  # VQ03/PQ03
QUIET_E24_IMAGE_IDS = (0x56513034, 0x50513034)  # VQ04/PQ04
V3_RTL_IMAGE_IDS = frozenset({(0x56423331, 0x56503331), QUIET_RTL_IMAGE_IDS, QUIET_220_IMAGE_IDS, QUIET_E24_IMAGE_IDS})


def require(condition: bool, message: str) -> None:
    if not condition:
        raise StreamError(message)


def canonical_bytes(value: Any) -> bytes:
    return (json.dumps(value, sort_keys=True, separators=(",", ":"),
                       ensure_ascii=True, allow_nan=False) + "\n").encode("utf-8")


def sha256(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def _object(pairs):
    out = {}
    for key, value in pairs:
        require(key not in out, f"duplicate JSON key {key}")
        out[key] = value
    return out


def read_json(path: str | Path) -> dict:
    def reject(value):
        raise StreamError(f"non-finite JSON value {value}")
    value = json.loads(Path(path).read_bytes(), object_pairs_hook=_object,
                       parse_constant=reject)
    require(isinstance(value, dict), "JSON root must be an object")
    return value


def seal_schedule(document: dict) -> dict:
    document = dict(document)
    document.pop("schedule_sha256", None)
    document["schedule_sha256"] = sha256(canonical_bytes(document))
    return document


def authenticate_schedule(document: dict, image: bytes, manifest: bytes) -> None:
    require(document.get("format") == FORMAT and document.get("version") == 1,
            "unsupported stream schedule format/version")
    require(document.get("profile") in PROFILES, "unsupported stream profile")
    require(seal_schedule(document)["schedule_sha256"] == document.get("schedule_sha256"),
            "stream schedule digest mismatch")
    require(document["source"]["image_sha256"] == sha256(image), "image hash mismatch")
    require(document["source"]["image_manifest_sha256"] == sha256(manifest),
            "image manifest hash mismatch")
    require(document["model"]["eos_policy"] == "DROP_TAIL", "only DROP_TAIL is implemented")


def write_json(path: str | Path, value: dict) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(canonical_bytes(value))
