"""
gen_real_audio_test.py
Generate kws_top Vivado test vectors from real audio using the pure-integer
inference model (integer_inference.py). All parameters sourced from .pth.
"""

import os, sys, glob
import numpy as np
import torch
import torchaudio
import soundfile as sf

script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, script_dir)

from integer_inference import (
    run_inference, ACT_SCALE, SAT_POS, SAT_NEG, DATA_W,
    LABELS, IDX_TO_LABEL, SR
)

TEST_DIR = os.path.join(script_dir, "..", "..", "test")
INPUT_H = 40
INPUT_W = 101
INPUT_WIDTH = 21
TOTAL_OUTPUT = 12

def to_hex(val, width):
    return format(int(val) & ((1 << width) - 1), '0{}x'.format((width + 3) // 4))

def write_hex(path, data, width):
    with open(path, 'w') as f:
        for v in data:
            f.write(to_hex(v, width) + '\n')
    print(f"  {os.path.basename(path):40s}: {len(data)} x {width}-bit")

def load_logmel(wav_path):
    data, sr = sf.read(wav_path, dtype='float32')
    if data.ndim > 1: data = data[:, 0]
    w = torch.from_numpy(data).unsqueeze(0)
    if w.shape[-1] < SR:
        w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
    elif w.shape[-1] > SR:
        w = w[:, :SR]
    mel_t = torchaudio.transforms.MelSpectrogram(
        sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
    mel = mel_t(w)
    logmel = (mel + 1e-6).log().squeeze(0).numpy()
    return logmel

def quantize_input(logmel_float):
    q = np.round(logmel_float * ACT_SCALE).astype(np.int64)
    q_min = -(1 << (INPUT_WIDTH - 1))
    q_max = (1 << (INPUT_WIDTH - 1)) - 1
    return np.clip(q, q_min, q_max)

def main():
    print("=== gen_real_audio_test.py (pth-based) ===\n")

    test_classes = ["yes", "no", "go", "stop", "up", "down", "left", "right", "on", "off"]

    print(f"{'Label':>8} | {'File':>25} | {'Predicted':>10} | {'OK':>3} | Top 3 logits")
    print("-" * 90)

    correct = 0; total = 0

    for cls in test_classes:
        wavs = sorted(glob.glob(os.path.join(TEST_DIR, cls, "*.wav")))[:3]
        for wp in wavs:
            logmel = load_logmel(wp)
            logits = run_inference(logmel)

            pi = np.argmax(logits)
            pn = IDX_TO_LABEL[pi]
            ok = pi == LABELS[cls]
            correct += int(ok)
            total += 1

            top3 = np.argsort(logits)[::-1][:3]
            top3_str = ", ".join([f"{IDX_TO_LABEL[i]}={logits[i]}" for i in top3])
            fn = os.path.basename(wp)
            print(f"{cls:>8} | {fn:>25} | {pn:>10} | {'Y' if ok else 'N':>3} | {top3_str}")

    if total > 0:
        print(f"\nAccuracy: {correct}/{total} ({correct/total*100:.1f}%)")

    # Generate Vivado test vectors for first "yes" audio
    print("\n--- Generating Vivado test vectors ---")
    wav_path = sorted(glob.glob(os.path.join(TEST_DIR, "yes", "*.wav")))[0]
    logmel = load_logmel(wav_path)
    inp_q = quantize_input(logmel)

    # col-major layout matching hardware: for w in 0..100: for h in 0..39
    inp_flat = [int(inp_q[h, w]) for w in range(INPUT_W) for h in range(INPUT_H)]
    write_hex(os.path.join(script_dir, "kws_real_audio_input.hex"), inp_flat, 32)

    logits = run_inference(logmel)
    write_hex(os.path.join(script_dir, "kws_real_audio_expected.hex"), logits.tolist(), DATA_W)

    pred = IDX_TO_LABEL[np.argmax(logits)]
    print(f"  Logits: {logits.tolist()}")
    print(f"  Predicted: {pred} (expected: yes)")
    print(f"  Input range: [{inp_q.min()}, {inp_q.max()}]")
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
