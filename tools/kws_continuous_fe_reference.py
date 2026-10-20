"""Integer continuous-PCM frontend oracle and fixture generator.

This is a functional reference, not a cycle/performance model. It uses the
authenticated existing coefficient bundle, reflects only the session's left
boundary, and emits only frames whose real right-hand samples have arrived.
STOP therefore never invents a reflected tail. Frame order is [time, band].
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import Iterable

from tools.kws_fe_contract import load_tables, rne
from tools.kws_fe_executor import FrontendExecutor

HOP = 160
LEFT = 256
WINDOW = 480
BANDS = 40
MULTIPLIER = 1233805362
SHIFT = 47


def sample_indices(frame_id: int) -> tuple[int, ...]:
    if type(frame_id) is not int or not 0 <= frame_id < 2**32:
        raise ValueError("frame_id must be an unsigned 32-bit integer")
    return tuple(abs(HOP * frame_id - LEFT + n) for n in range(WINDOW))


def required_samples(frame_id: int) -> int:
    """Exclusive real-input frontier needed before this frame may start."""
    if type(frame_id) is not int or not 0 <= frame_id < 2**32:
        raise ValueError("frame_id must be an unsigned 32-bit integer")
    return 257 if frame_id == 0 else HOP * frame_id + 224


def complete_frame_count(sample_count: int) -> int:
    if type(sample_count) is not int or sample_count < 0:
        raise ValueError("sample_count must be nonnegative")
    if sample_count < 257:
        return 0
    return min(2**32, (sample_count - 224) // HOP + 1)


def release_floor(frame_id: int) -> int:
    """Oldest sample needed by a later frame after FRAME_WIN retires."""
    required_samples(frame_id)  # Validate identity before arithmetic.
    return max(0, HOP * (frame_id + 1) - LEFT)


def _sat(value: int, width: int) -> int:
    return max(-(1 << (width - 1)), min((1 << (width - 1)) - 1, value))


class ContinuousFrontend:
    def __init__(self, tables: dict[str, Iterable[int]]):
        # Existing scalar model validates immutable profile geometry and range.
        validated = FrontendExecutor(tables)
        self.tables = validated.tables
        if self.tables["requant.output_multiplier"] != (MULTIPLIER,) or self.tables["requant.output_shift"] != (SHIFT,):
            raise ValueError("continuous RTL is bound to the existing FE profile")
        self.sparse = validated.sparse

    def frame(self, pcm: Iterable[int], frame_id: int, *, capture: bool = False):
        if not hasattr(pcm, "__len__") or not hasattr(pcm, "__getitem__"):
            pcm = tuple(pcm)
        if len(pcm) < required_samples(frame_id):
            raise ValueError("right-hand PCM has not arrived; no STOP tail padding")
        samples = [int(pcm[i]) for i in sample_indices(frame_id)]
        if any(x < -32768 or x > 32767 for x in samples):
            raise ValueError("PCM sample outside signed 16-bit range")
        t = self.tables
        windowed = [_sat(rne(x * h, 15), 16) for x, h in zip(samples, t["coeff.hamming_q15"])] + [0] * 32
        real = [0] * 512
        imag = [0] * 512
        for n, value in enumerate(windowed):
            real[int(f"{n:09b}"[::-1], 2)] = value
        length = 2
        while length <= 512:
            half = length // 2
            for base in range(0, 512, length):
                for k in range(half):
                    a, b, tw = base + k, base + k + half, k * (512 // length)
                    wr, wi = t["coeff.twiddle_real_q15"][tw], t["coeff.twiddle_imag_q15"][tw]
                    tr = rne(real[b] * wr - imag[b] * wi, 15)
                    ti = rne(real[b] * wi + imag[b] * wr, 15)
                    ar, ai = real[a], imag[a]
                    real[a], imag[a] = _sat(ar + tr, 32), _sat(ai + ti, 32)
                    real[b], imag[b] = _sat(ar - tr, 32), _sat(ai - ti, 32)
            length *= 2
        power = [real[k] * real[k] + imag[k] * imag[k] for k in range(257)]
        mel = [0] * BANDS
        for k, terms in enumerate(self.sparse):
            for band, coefficient in terms:
                mel[band] += power[k] * coefficient
        logs, codes = [], []
        for value in mel:
            positive = value + 35184372
            if not 0 < positive < 2**63:
                raise OverflowError("Mel accumulator range")
            exponent = positive.bit_length() - 1
            normalized = positive >> (exponent - 12) if exponent >= 12 else positive << (12 - exponent)
            log = exponent * 726817 + t["coeff.log_mantissa_lut_q20"][normalized - 4096] - 32706787
            logs.append(log)
            codes.append(_sat(rne(log * MULTIPLIER, SHIFT), 8))
        if capture:
            return dict(samples=samples, windowed=windowed, real=real[:257], imag=imag[:257], power=power, mel=mel, logs=logs, codes=codes)
        return tuple(codes)

    def run(self, pcm: Iterable[int]) -> tuple[tuple[int, ...], ...]:
        pcm = tuple(int(x) for x in pcm)
        if any(x < -32768 or x > 32767 for x in pcm):
            raise ValueError("PCM sample outside signed 16-bit range")
        return tuple(self.frame(pcm, f) for f in range(complete_frame_count(len(pcm))))


def feature_beats(codes: Iterable[int]) -> tuple[int, ...]:
    values = tuple(codes)
    if len(values) != 40 or any(type(x) is not int or not -128 <= x <= 127 for x in values):
        raise ValueError("one frame must contain exactly 40 signed A8 values")
    return tuple(sum((values[8 * beat + lane] & 255) << (8 * lane) for lane in range(8)) for beat in range(5))


def stimulus(sample_count: int, salt: int = 0) -> tuple[int, ...]:
    """Deterministic nonstationary signed PCM, independent of the RTL."""
    return tuple((((n * 73 + (n // 97) * 1901 + salt * 811) ^ ((n * 19) >> 3)) & 65535) - 32768 for n in range(sample_count))


def _write_mem(path: Path, values: Iterable[int], width: int):
    mask = (1 << width) - 1
    path.write_text("".join(f"{int(x) & mask:0{width // 4}x}\n" for x in values), encoding="ascii")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--tables", required=True, type=Path, help="authenticated existing FE bundle directory")
    ap.add_argument("--output", required=True, type=Path)
    ap.add_argument("--samples", type=int, default=22000)
    args = ap.parse_args()
    if args.samples < 257:
        ap.error("fixture must contain at least one full frame")
    tables, hashes = load_tables(args.tables)
    oracle = ContinuousFrontend(tables)
    pcm = stimulus(args.samples)
    codes = oracle.run(pcm)
    args.output.mkdir(parents=True, exist_ok=False)
    _write_mem(args.output / "continuous_pcm.mem", pcm, 16)
    _write_mem(args.output / "continuous_features.mem", (x for frame in codes for x in frame), 8)
    _write_mem(args.output / "continuous_beats.mem", (x for frame in codes for x in feature_beats(frame)), 64)
    _write_mem(args.output / "continuous_counts.mem", (len(pcm), len(codes), len(codes) * 5), 32)
    report = dict(kind="functional-continuous-fe-oracle", samples=len(pcm), frames=len(codes), beats=len(codes) * 5,
                  left_padding="reflect excluding edge", right_padding="none", tables=hashes,
                  files={p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(args.output.glob("*.mem"))})
    (args.output / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(dict(output=str(args.output.resolve()), samples=len(pcm), frames=len(codes))))


if __name__ == "__main__":
    main()
