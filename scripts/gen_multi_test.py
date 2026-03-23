"""
gen_multi_test.py
Generate multi-sample test vectors for kws_top Vivado simulation.
Picks 1 wav per class (10 keyword classes), generates concatenated hex.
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
INPUT_H, INPUT_W = 40, 101
INPUT_WIDTH = 21
N_LOGITS = 12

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
    return (mel + 1e-6).log().squeeze(0).numpy()

def quantize_input(logmel_float):
    q = np.round(logmel_float * ACT_SCALE).astype(np.int64)
    q_min = -(1 << (INPUT_WIDTH - 1))
    q_max = (1 << (INPUT_WIDTH - 1)) - 1
    return np.clip(q, q_min, q_max)

def main():
    classes = ["yes", "no", "go", "stop", "up", "down", "left", "right", "on", "off"]
    
    all_input = []
    all_expected = []
    all_labels = []
    all_argmax = []
    
    print("=== Generating multi-sample test vectors ===\n")
    
    for cls in classes:
        wavs = sorted(glob.glob(os.path.join(TEST_DIR, cls, "*.wav")))
        wp = wavs[0]
        logmel = load_logmel(wp)
        inp_q = quantize_input(logmel)
        logits = run_inference(logmel)
        
        inp_flat = [int(inp_q[h, w]) for w in range(INPUT_W) for h in range(INPUT_H)]
        all_input.extend(inp_flat)
        all_expected.extend(logits.tolist())
        all_labels.append(LABELS[cls])
        all_argmax.append(int(np.argmax(logits)))
        
        pred = IDX_TO_LABEL[np.argmax(logits)]
        ok = np.argmax(logits) == LABELS[cls]
        print(f"  {cls:>8}: pred={pred:>10} {'OK' if ok else 'MISS'}  logits_max={logits.max()}")
    
    n_samples = len(classes)
    print(f"\n  Total samples: {n_samples}")
    print(f"  Total input values: {len(all_input)}")
    print(f"  Total expected values: {len(all_expected)}")
    
    write_hex(os.path.join(script_dir, "kws_multi_input.hex"), all_input, 32)
    write_hex(os.path.join(script_dir, "kws_multi_expected.hex"), all_expected, DATA_W)
    
    # Write label file for TB reference
    with open(os.path.join(script_dir, "kws_multi_labels.hex"), 'w') as f:
        for lbl in all_labels:
            f.write(f"{lbl:02x}\n")
    
    # Write argmax file
    with open(os.path.join(script_dir, "kws_multi_argmax.hex"), 'w') as f:
        for am in all_argmax:
            f.write(f"{am:02x}\n")
    
    # Summary
    correct = sum(1 for a, l in zip(all_argmax, all_labels) if a == l)
    print(f"\n  Python reference accuracy: {correct}/{n_samples} ({correct/n_samples*100:.0f}%)")
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
