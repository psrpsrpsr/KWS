"""Authenticate the frozen W2b/M2 sample0 and prepare simulator byte assets.

Host-side validation only: no new DUT image integrity capability is implied.
The independent packed-image executor must reproduce the offline logits before
any simulator assets are published. No DUT data enters this path.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
FIXTURE_SHA = "098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22"
IMAGE_SHA = "0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f"
SIDECAR_SHA = "70bc8105849feec8d37a8095ea33039d92dae5ef0717287762e2c56a5c0a9cab"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def decode_mem(data: bytes, bits: int, count: int) -> bytes:
    require(bits in (8, 32, 128), "unsupported memory width")
    lines = data.decode("ascii").splitlines()
    require(len(lines) == count, "memory word count mismatch")
    require(all(re.fullmatch(rf"[0-9a-fA-F]{{{bits//4}}}", s) for s in lines),
            "unknown, malformed or noncanonical memory word")
    return b"".join(int(s, 16).to_bytes(bits//8, "little") for s in lines)


def interleave_banks(banks: list[bytes], word_bytes: int) -> bytes:
    require(len(banks) == 4 and all(len(b) == 512*word_bytes for b in banks),
            "bank shape mismatch")
    # Portal location={row,bank}. Each word occupies word_bytes consecutive bytes.
    return b"".join(bank[row*word_bytes:(row+1)*word_bytes]
                    for row in range(512) for bank in banks)


def authenticate(fixture_dir=ROOT/"build/w8a8_rtl_fixture_s0",
                 program_dir=ROOT/"build/w8a8_program"):
    fixture_dir, program_dir = Path(fixture_dir), Path(program_dir)
    inputs = []

    def read(path, expected=None):
        raw = path.read_bytes()
        require(expected is None or digest(raw) == expected, f"SHA256 mismatch: {path}")
        inputs.append({"path": str(path.resolve()), "bytes": len(raw), "sha256": digest(raw)})
        return raw

    manifest = json.loads(read(fixture_dir/"fixture_manifest.json", FIXTURE_SHA))
    image = read(program_dir/"model_image.bin", IMAGE_SHA)
    sidecar = read(program_dir/"manifest.json", SIDECAR_SHA)
    require(manifest["sample_index"] == 0 and manifest["counts"]["descriptor"] == 69,
            "not the frozen sample0 full69 fixture")
    payloads, raw_files = {}, {}
    for entry in manifest["artifacts"]:
        name = entry["file"]
        require(Path(name).name == name and name not in raw_files, "unsafe/duplicate artifact")
        raw = read(fixture_dir/name, entry["sha256"])
        require(len(raw) == entry["bytes"], f"artifact length: {name}")
        raw_files[name] = raw
        if "word_bits" in entry:
            payload = decode_mem(raw, entry["word_bits"], entry["element_count"])
            require(len(payload) == entry["payload_bytes"] and
                    digest(payload) == entry["payload_sha256"], f"payload identity: {name}")
            payloads[name] = payload
    # Validate image structure/ABI, and additionally match physical fixture sections.
    from tools.kws_abi2_reference import PackedProgram
    import numpy as np
    program = PackedProgram.from_bytes(image, sidecar)
    section_names = {"descriptors.mem": "DESCRIPTOR", "lut.mem": "LUT_BACKING"}
    section_names.update({f"weight_bank{b}.mem": f"WEIGHT_BANK{b}" for b in range(4)})
    section_names.update({f"param_bank{b}.mem": f"PARAMETER_BANK{b}" for b in range(4)})
    sections = {s["name"]: image[s["offset"]:s["offset"]+s["length"]]
                for s in json.loads(sidecar)["sections"]}
    for name, section in section_names.items():
        require(payloads[name] == sections[section], f"fixture/image mismatch: {name}")
    index = json.loads(raw_files["post_descriptor_index.json"])
    last = index["entries"][-1]
    require(last["descriptor_index"] == 68 and last["elements"] == 12 and
            last["source_tensor"] == "node.080.logits", "wrong final logits index")
    offline = payloads["golden_post_descriptor_whc.mem"][last["offset_bytes"]:last["offset_bytes"]+12]
    require(len(offline) == 12 and digest(offline) == last["sha256"], "offline logits identity")
    tensor = np.frombuffer(payloads["input_whc.mem"], dtype=np.int8).reshape(101, 40, 1)
    actual = program.run(tensor, layout="WHC").output_nchw
    require(actual.dtype == np.int8 and actual.shape == (1, 12, 1, 1), "reference output shape")
    predicted = actual.tobytes(order="C")
    require(predicted == offline, "packed reference disagrees with frozen offline logits")
    require(program.model_id == manifest["program"]["model_id"] and
            program.program_id == manifest["program"]["program_id"], "program identity mismatch")
    assets = {
        "weights.mem": interleave_banks([payloads[f"weight_bank{b}.mem"] for b in range(4)], 4),
        "parameters.mem": interleave_banks([payloads[f"param_bank{b}.mem"] for b in range(4)], 16),
        "descriptors.mem": payloads["descriptors.mem"], "lut.mem": payloads["lut.mem"],
        "input.mem": payloads["input_whc.mem"], "expected.mem": predicted + bytes(4),
        "offline.mem": offline + bytes(4),
    }
    metadata = [program.model_id, program.program_id, 2, 69, 1700, 3072]
    return assets, metadata, {"inputs": inputs, "fixture_sha256": FIXTURE_SHA,
        "image_sha256": IMAGE_SHA, "packed_reference_recomputed": True,
        "numpy_version": np.__version__,
        "logits_bytes_compared": 12, "logits_sha256": digest(predicted),
        "scope": "frozen_sample0_full_physical_banks_not_arbitrary_program"}


def publish_assets(directory: Path, assets, metadata):
    directory.mkdir(parents=True, exist_ok=False)
    for name, payload in assets.items():
        (directory/name).write_text("".join(f"{b:02x}\n" for b in payload), encoding="ascii")
    (directory/"metadata.mem").write_text("".join(f"{v:08x}\n" for v in metadata), encoding="ascii")
