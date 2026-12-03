"""Build a two-segment RV32I smoke application in the ASIC ROM Flash format."""
import argparse
import hashlib
import json
import struct
from pathlib import Path

from rv32 import Asm


ENTRY = 0x1C008000
DATA = 0x1C020000
SIGNATURE_ADDRESS = 0x1C010100
SIGNATURE = 0x4B575342
BLOCK_SIZE = 4096


def smoke_application():
    program = Asm(ENTRY)
    program.li(5, DATA)
    program.lw(6, 5)
    program.li(7, SIGNATURE_ADDRESS)
    program.sw(6, 7)
    program.fence()
    program.label("done")
    program.jump("done")
    return {ENTRY: program.finish(), DATA: struct.pack("<I", SIGNATURE)}


def pack_flash(segments):
    table = bytearray(struct.pack("<4I", 0, len(segments), ENTRY, ENTRY))
    payload = bytearray()
    data_offset = 16 + 16 * len(segments)
    for address, segment in segments.items():
        blocks = (len(segment) + BLOCK_SIZE - 1) // BLOCK_SIZE
        table.extend(struct.pack("<4I", data_offset + len(payload), address,
                                 len(segment), blocks))
        payload.extend(segment)
        payload.extend(bytes(-len(segment) % 4))
    return bytes(table + payload)


def verify_flash(image, expected):
    """Read the wire format independently and compare each load destination."""
    if len(image) < 16:
        raise ValueError("truncated Flash header")
    next_desc, count, entry, bootaddr = struct.unpack_from("<4I", image)
    if (next_desc, count, entry, bootaddr) != (0, len(expected), ENTRY, ENTRY):
        raise ValueError("incorrect Flash header")
    ranges = []
    loaded = {}
    for index in range(count):
        offset, address, size, blocks = struct.unpack_from("<4I", image, 16 + index * 16)
        padded_size = (size + 3) & ~3
        if offset % 4 or offset < 16 + count * 16 or offset + padded_size > len(image):
            raise ValueError("invalid Flash payload bounds")
        if not size or (blocks - 1) * BLOCK_SIZE >= size or blocks * BLOCK_SIZE < size:
            raise ValueError("invalid ROM block count")
        if address in loaded:
            raise ValueError("duplicate load address")
        ranges.append((offset, offset + padded_size))
        loaded[address] = image[offset:offset + size]
    ranges.sort()
    if any(left[1] > right[0] for left, right in zip(ranges, ranges[1:])):
        raise ValueError("overlapping Flash payloads")
    if loaded != expected:
        raise ValueError("decoded Flash payload differs from the smoke application")


def write_hex(path, payload):
    path.write_text("".join(f"{byte:02x}\n" for byte in payload), encoding="ascii")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    segments = smoke_application()
    image = pack_flash(segments)
    flash_path = args.out / "flash.hex"
    write_hex(flash_path, image)
    verify_flash(bytes.fromhex("".join(flash_path.read_text(encoding="ascii").splitlines())), segments)
    write_hex(args.out / "smoke_code.hex", segments[ENTRY])
    write_hex(args.out / "smoke_data.hex", segments[DATA])
    manifest = {
        "entry": ENTRY,
        "signature_address": SIGNATURE_ADDRESS,
        "signature": SIGNATURE,
        "flash_bytes": len(image),
        "flash_payload_sha256": hashlib.sha256(image).hexdigest(),
        "segments": [
            {"flash_offset": struct.unpack_from("<I", image, 16 + index * 16)[0],
             "address": address, "bytes": len(segment),
             "sha256": hashlib.sha256(segment).hexdigest()}
            for index, (address, segment) in enumerate(segments.items())
        ],
    }
    (args.out / "flash.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="ascii")
    print(f"FLASH_SMOKE_IMAGE_OK bytes={len(image)} sha256={manifest['flash_payload_sha256']}")


if __name__ == "__main__":
    main()
