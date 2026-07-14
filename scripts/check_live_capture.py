#!/usr/bin/env python3
"""
check_live_capture.py - PC-side verification of the live-mic KWS pipeline.

Board dumps (XSCT):
    mrd -bin -file capture.bin 0x10000000 192000   # raw stereo capture
    mrd -bin -file dec.bin     0x10200000 16000    # 32000 x int16 @16k
    mrd -bin -file win.bin     0x10300000 8000     # 16000 x int16 inference input

Sub-commands
  decim  capture.bin dec.bin [--ch 0]
      Verification stage c: rerun the board's integer pipeline
      (channel extract + mean removal + x3 FIR decimation, bit-identical
      golden from gen_decim_fir.decimate_int) -> expect 0 diffs vs dec.bin.
      Also cross-checks against float scipy filtering (<= 1 LSB typical)
      and reports alias suppression from the tap spectrum.

  infer  win.bin [--logits l0 ... l11]
      Verification stage d1: torchaudio log-mel + integer_inference on the
      exact window the board inferred; prints logits + argmax. If the 12
      board logits are given, compares argmax (tolerance-level check —
      the RTL preprocessor is a different implementation, bit-exactness
      is NOT expected here; that's what stage d2/xsim is for).

  hex    win.bin
      Verification stage d2: writes scripts/system_audio_input.hex in the
      gen_system_test.py format, then run the existing xsim system sim
      (run_kws_system_v3.tcl); its 12 logits must equal the board's exactly.
"""
import argparse
import os
import sys

import numpy as np

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPT_DIR)

from gen_decim_fir import design_taps, decimate_int, DECIM, Q  # noqa: E402

MONO_SAMPS = 96000
AUDIO_LEN = 16000


def load_words(path, expect=None):
    w = np.fromfile(path, dtype="<u4")
    if expect and len(w) != expect:
        print(f"WARN: {path} has {len(w)} words, expected {expect}")
    return w


def load_i16(path, expect=None):
    x = np.fromfile(path, dtype="<i2")
    if expect and len(x) != expect:
        print(f"WARN: {path} has {len(x)} samples, expected {expect}")
    return x


def extract_mono(words, ch):
    """Bit-identical to extract_mono() in kws_audio_main.c."""
    x = words.astype(np.uint16).astype(np.int16)[ch::2].astype(np.int32)
    acc = int(x.astype(np.int64).sum())
    n = len(x)
    mean = abs(acc) // n * (1 if acc >= 0 else -1)  # C: trunc toward zero
    return np.clip(x - mean, -32768, 32767).astype(np.int16)


def cmd_decim(args):
    words = load_words(args.capture, 2 * MONO_SAMPS)
    board = load_i16(args.dec, MONO_SAMPS // DECIM)
    mono = extract_mono(words, args.ch)

    golden = decimate_int(mono)
    n = min(len(golden), len(board))
    diffs = int(np.count_nonzero(golden[:n] != board[:n]))
    maxd = int(np.abs(golden[:n].astype(np.int32) - board[:n].astype(np.int32)).max()) if n else 0
    print(f"[1] integer golden vs board: {diffs} diffs (max |diff| = {maxd}) "
          f"-> {'PASS' if diffs == 0 else 'FAIL'}")

    # float reference (validates the Q15 design itself, not the board)
    taps = design_taps().astype(np.float64) / (1 << Q)
    conv = np.convolve(mono.astype(np.float64), taps)
    ref = conv[np.arange(len(golden)) * DECIM]
    fmax = float(np.abs(ref - golden.astype(np.float64)).max())
    print(f"[2] float reference vs integer: max |diff| = {fmax:.2f} LSB "
          f"-> {'PASS' if fmax <= 1.5 else 'CHECK'}")

    hf = np.fft.rfft(taps, 8192)
    f = np.fft.rfftfreq(8192, 1.0 / 48000.0)
    mag = 20 * np.log10(np.maximum(np.abs(hf), 1e-12))
    stop = mag[f >= 8200.0].max()
    print(f"[3] alias suppression >= 8.2 kHz: {-stop:.1f} dB "
          f"-> {'PASS' if stop <= -50.0 else 'FAIL'}")


def cmd_infer(args):
    import torch
    import torchaudio
    from integer_inference import run_inference, IDX_TO_LABEL, SR

    x = load_i16(args.win, AUDIO_LEN)[:AUDIO_LEN]
    w = torch.from_numpy(x.astype(np.float32) / 32768.0).unsqueeze(0)
    mel_t = torchaudio.transforms.MelSpectrogram(
        sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
    logmel = (mel_t(w) + 1e-6).log().squeeze(0).numpy()
    logits = run_inference(logmel)

    pred = int(np.argmax(logits))
    print(f"python logits: {logits.tolist()}")
    print(f"python argmax: {pred} ({IDX_TO_LABEL[pred]})")
    if args.logits:
        b = np.array(args.logits, dtype=np.int64)
        bpred = int(np.argmax(b))
        print(f"board  argmax: {bpred} ({IDX_TO_LABEL[bpred]}) "
              f"-> {'PASS (argmax match)' if bpred == pred else 'MISMATCH'}")
        order_p = np.argsort(logits)[::-1][:3]
        order_b = np.argsort(b)[::-1][:3]
        print(f"top-3 python={[IDX_TO_LABEL[i] for i in order_p]} "
              f"board={[IDX_TO_LABEL[i] for i in order_b]}")


def cmd_hex(args):
    x = load_i16(args.win, AUDIO_LEN)[:AUDIO_LEN]
    out = os.path.join(SCRIPT_DIR, "system_audio_input.hex")
    with open(out, "w") as fh:
        for v in x:
            fh.write(format(int(v) & 0xFFFF, "04x") + "\n")
    print(f"wrote {out} ({len(x)} x 16-bit)")
    print("now run (Vivado 2019.2):  vivado -mode batch -source run_kws_system_v3.tcl")
    print("xsim logits must match the board's printed logits EXACTLY (stage d2)")


def main():
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)

    d = sub.add_parser("decim")
    d.add_argument("capture")
    d.add_argument("dec")
    d.add_argument("--ch", type=int, default=0, choices=(0, 1))
    d.set_defaults(fn=cmd_decim)

    i = sub.add_parser("infer")
    i.add_argument("win")
    i.add_argument("--logits", type=int, nargs=12, default=None)
    i.set_defaults(fn=cmd_infer)

    h = sub.add_parser("hex")
    h.add_argument("win")
    h.set_defaults(fn=cmd_hex)

    args = p.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
