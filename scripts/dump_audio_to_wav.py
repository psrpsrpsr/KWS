#!/usr/bin/env python3
"""
dump_audio_to_wav.py - convert a raw CAP_BUF dump to listenable WAVs.

Input: capture.bin from XSCT
    mrd -bin -file capture.bin 0x10000000 192000
i.e. 192000 x 32-bit LE words, each {sign-ext16, sample16}, stereo
interleaved starting with a LEFT slot (word parity == channel).

Writes capture_L.wav / capture_R.wav (48000 Hz header; the true capture
rate is ~48225 Hz -> 0.47% pitch shift, inaudible) and prints per-channel
peak / RMS / DC so the mic slot can be identified (verification stage b).

Usage: python dump_audio_to_wav.py capture.bin [out_prefix]
"""
import sys
import wave
import numpy as np


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    path = sys.argv[1]
    prefix = sys.argv[2] if len(sys.argv) > 2 else "capture"

    words = np.fromfile(path, dtype="<u4")
    samples = words.astype(np.uint16).astype(np.int16)  # low 16 bits
    print(f"{path}: {len(words)} words")

    for ch, name in ((0, "L"), (1, "R")):
        x = samples[ch::2]
        out = f"{prefix}_{name}.wav"
        with wave.open(out, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(48000)
            w.writeframes(x.tobytes())
        rms = int(np.sqrt(np.mean(x.astype(np.float64) ** 2)))
        print(f"  ch{ch} -> {out}: n={len(x)} peak={int(np.abs(x.astype(np.int32)).max())} "
              f"rms={rms} dc={int(x.astype(np.float64).mean())}")


if __name__ == "__main__":
    main()
