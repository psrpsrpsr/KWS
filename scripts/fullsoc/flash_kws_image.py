"""Pack the linked STR1 program and model table for the production boot ROM."""
import hashlib
import json
from pathlib import Path

from build_flash_smoke import ENTRY, pack_flash, verify_flash, write_hex


def build(directory):
    directory = Path(directory)
    cells = {}
    entry = None
    for line in (directory / "firmware.srec").read_text().splitlines():
        if line[:2] not in ("S3", "S7"):
            raise ValueError("unexpected SREC record " + line[:2])
        raw = bytes.fromhex(line[2:])
        if raw[0] != len(raw) - 1 or sum(raw) % 256 != 255:
            raise ValueError("bad SREC length or checksum")
        address = int.from_bytes(raw[1:5], "big")
        if line.startswith("S7"):
            if entry is not None or len(raw) != 6:
                raise ValueError("invalid entry record")
            entry = address
            continue
        for offset, value in enumerate(raw[5:-1], address):
            if not (ENTRY <= offset < 0x1c00e000 or 0x1c020000 <= offset < 0x1c090000):
                raise ValueError("unexpected application load address %08x" % offset)
            if offset in cells:
                raise ValueError("overlapping SREC records")
            cells[offset] = value
    if entry != ENTRY or entry not in cells or 0x1c020000 not in cells:
        raise ValueError("missing KWS entry or model table")
    segments = {}
    for address in sorted(cells):
        if address - 1 not in cells:
            start = address
            segments[start] = bytearray()
        segments[start].append(cells[address])
    image = pack_flash(segments)
    verify_flash(image, segments)
    write_hex(directory / "flash.hex", image)
    with (directory / "flash_load.map").open("w") as target:
        for address, value in sorted(cells.items()):
            target.write("%08x %02x\n" % (address, value))
    manifest = {"bytes": len(image), "payload_bytes": len(cells),
                "sha256": hashlib.sha256(image).hexdigest(),
                "segments": [[base, len(data)] for base, data in segments.items()]}
    (directory / "flash.json").write_text(json.dumps(manifest, indent=2))
    return manifest
