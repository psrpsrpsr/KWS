#!/usr/bin/env python3
"""Build and decode offline scan vectors for the v4 SoC diagnostics."""

import argparse
from dataclasses import asdict, dataclass
from enum import IntEnum
import json


MAGIC = 0xD6A1
INIT_KEY = 0x494E4954
DIAG_IR = (0x1F << 5) | 0x0A
CHAIN_IDCODE = (0x50001DB3 << 32) | 0x5FFFEDB3


class Op(IntEnum):
    NOP = 0
    INIT = 1
    READ_LOCAL = 2
    SNAPSHOT = 0x10
    TRACE_ARM = 0x11
    TRACE_FREEZE = 0x12
    TRACE_CLEAR = 0x13
    TRACE_EXPORT = 0x14
    BUS_READ32 = 0x20
    BUS_WRITE32 = 0x21


class Result(IntEnum):
    OK = 0
    BUSY = 1
    UNSUPPORTED = 2
    BAD_FRAME_OR_ARG = 3
    UNAVAILABLE = 4
    TIMEOUT = 5
    RESET = 6
    DENIED = 7
    STALE_SEQ = 8
    BUS_ERROR = 9


def check_width(value, width, name):
    if not 0 <= value < (1 << width):
        raise ValueError(f"{name} must fit in {width} unsigned bits")


@dataclass(frozen=True)
class Frame:
    op: int
    seq: int
    address: int = 0
    data: int = 0
    flags: int = 0

    def request_bits(self):
        check_width(self.op, 8, "operation")
        check_width(self.seq, 32, "sequence")
        check_width(self.address, 32, "address")
        check_width(self.data, 32, "data")
        check_width(self.flags, 8, "attributes")
        if self.op == Op.NOP:
            if any((self.seq, self.address, self.data, self.flags)):
                raise ValueError("NOP must be all zero")
            return 0
        return (MAGIC << 112 | self.op << 104 | self.flags << 96 |
                self.seq << 64 | self.address << 32 | self.data)

    @classmethod
    def from_tdo(cls, bits):
        check_width(bits, 129, "scan")
        if bits == 0:
            return None
        if bits >> 128:
            raise ValueError("captured RISC-V BYPASS bit is nonzero")
        if bits >> 112 != MAGIC:
            raise ValueError("diagnostic response magic mismatch")
        mask = (1 << 32) - 1
        return cls(
            op=(bits >> 104) & 0xFF,
            seq=(bits >> 64) & mask,
            address=(bits >> 32) & mask,
            data=bits & mask,
            flags=(bits >> 96) & 0xFF,
        )


@dataclass(frozen=True)
class Scan:
    register: str
    clocks: int
    tdi: int
    tdo: int | None = None

    def as_svf(self):
        statement = f"S{self.register} {self.clocks} TDI ({self.tdi:0{(self.clocks + 3) // 4}X})"
        if self.tdo is not None:
            statement += f" TDO ({self.tdo:X}) MASK ({(1 << self.clocks) - 1:X})"
        return statement + ";"

    def as_vector(self):
        vector = {
            "register": self.register,
            "clocks": self.clocks,
            "tdi_hex": f"{self.tdi:0{(self.clocks + 3) // 4}X}",
            "tdi_lsb_first": [(self.tdi >> index) & 1 for index in range(self.clocks)],
        }
        if self.tdo is not None:
            vector["tdo_hex"] = f"{self.tdo:X}"
        return vector


def make_scans(request=None, polls=0, probe=False):
    if probe:
        return [Scan("DR", 64, 0, CHAIN_IDCODE)]
    scans = [Scan("IR", 10, DIAG_IR)]
    if request is not None:
        scans.append(Scan("DR", 129, request.request_bits()))
    scans.extend(Scan("DR", 129, 0) for _ in range(polls))
    return scans


def make_request(args):
    op = Op[args.operation.upper().replace("-", "_")]
    if op == Op.NOP:
        raise ValueError("use poll to issue a NOP")
    if args.seq == 0:
        raise ValueError("request sequence must be nonzero")
    if op == Op.INIT and not (args.reset_held and args.trst_cycled):
        raise ValueError("INIT requires --reset-held and --trst-cycled")
    if op != Op.INIT and (args.reset_held or args.trst_cycled):
        raise ValueError("--reset-held and --trst-cycled are only for INIT")
    if op == Op.BUS_WRITE32 and not args.ownership_confirmed:
        raise ValueError("BUS_WRITE32 requires --ownership-confirmed")
    if args.ownership_confirmed and op != Op.BUS_WRITE32:
        raise ValueError("--ownership-confirmed is only for BUS_WRITE32")

    address = args.address
    data = args.data
    if op == Op.INIT:
        if address or data:
            raise ValueError("INIT uses fixed zero address and the INIT key")
        data = INIT_KEY
    if op in (Op.BUS_READ32, Op.BUS_WRITE32) and address & 3:
        raise ValueError("bus address must be word-aligned")
    if op == Op.TRACE_ARM and (address & ~1 or data & ~0xF):
        raise ValueError("TRACE_ARM accepts overwrite bit 0 and four event filter bits")
    if address and op not in (Op.READ_LOCAL, Op.TRACE_ARM, Op.BUS_READ32, Op.BUS_WRITE32):
        raise ValueError("this operation requires zero address")
    if args.data and op not in (Op.TRACE_ARM, Op.BUS_WRITE32):
        raise ValueError("this operation requires zero data")
    return Frame(op, args.seq, address, data, int(args.ownership_confirmed))


def print_scans(scans, output_format, reset_tap):
    if output_format == "svf":
        print("ENDIR IDLE;\nENDDR IDLE;")
        if reset_tap:
            print("STATE RESET IDLE;")
        for scan in scans:
            print(scan.as_svf())
    else:
        print(json.dumps({
            "initial_state": "RESET_THEN_IDLE" if reset_tap else "IDLE",
            "end_state": "IDLE",
            "scans": [scan.as_vector() for scan in scans],
        }, indent=2))


def decode_response(args):
    frame = Frame.from_tdo(int(args.tdo, 16))
    if frame is None:
        return {"match": False, "result": "EMPTY"}
    result = asdict(frame)
    try:
        result["result"] = Result(frame.flags).name
    except ValueError:
        result["result"] = "UNKNOWN"
    result["match"] = (
        frame.seq == args.seq and
        frame.op == Op[args.operation.upper().replace("-", "_")] and
        frame.address == args.address
    )
    return result


def parse_int(value):
    return int(value, 0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="mode", required=True)
    probe = subparsers.add_parser("probe")
    send = subparsers.add_parser("send")
    poll = subparsers.add_parser("poll")
    decode = subparsers.add_parser("decode")
    operations = [op.name.lower().replace("_", "-") for op in Op if op != Op.NOP]
    for subparser in (send, decode):
        subparser.add_argument("operation", choices=operations)
        subparser.add_argument("--seq", type=parse_int, required=True)
        subparser.add_argument("--address", type=parse_int, default=0)
    decode.add_argument("tdo", help="129-bit scan result in hexadecimal, LSB captured first")
    send.add_argument("--data", type=parse_int, default=0)
    send.add_argument("--reset-held", action="store_true")
    send.add_argument("--trst-cycled", action="store_true")
    send.add_argument("--ownership-confirmed", action="store_true")
    for subparser in (probe, send, poll):
        subparser.add_argument("--format", choices=("json", "svf"), default="json")
    for subparser in (send, poll):
        subparser.add_argument("--polls", type=int, default=1)
    args = parser.parse_args()

    try:
        if args.mode == "decode":
            check_width(args.seq, 32, "sequence")
            check_width(args.address, 32, "address")
            result = decode_response(args)
            print(json.dumps(result))
            return 0 if result["match"] else 1
        if args.mode == "probe":
            print_scans(make_scans(probe=True), args.format, reset_tap=True)
            return 0
        if args.polls < 0 or (args.mode == "poll" and args.polls == 0):
            raise ValueError("send requires a nonnegative poll count and poll requires at least one")
        request = make_request(args) if args.mode == "send" else None
        print_scans(make_scans(request, args.polls), args.format,
                    reset_tap=(request is not None and request.op == Op.INIT))
        return 0
    except ValueError as error:
        parser.error(str(error))


if __name__ == "__main__":
    raise SystemExit(main())
