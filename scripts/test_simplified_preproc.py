"""
test_simplified_preproc.py
Compare classification accuracy of different preprocessing variants:
  1. Standard: ln(mel_power) * ACT_SCALE  (Python training pipeline)
  2. Simplified A: log2(mel_magnitude) * ln(2) * ACT_SCALE  (bridge conversion)
  3. Simplified B: log2(mel_magnitude) * ACT_SCALE  (no ln(2), direct log2)
  4. Simplified C: log2(mel_power) * ACT_SCALE  (log2 but power spectrum)

This tells us whether the hardware preprocessor's simplifications are viable.
"""

import os, sys, glob
import numpy as np
import torch
import torchaudio
import soundfile as sf

script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, script_dir)

from integer_inference import (
    run_inference, ACT_SCALE, SAT_POS, SAT_NEG,
    LABELS, IDX_TO_LABEL, SR
)

TEST_DIR = os.path.join(script_dir, "..", "..", "test")
INPUT_WIDTH = 21

def quantize_input(logmel_float):
    q = np.round(logmel_float * ACT_SCALE).astype(np.int64)
    q_min = -(1 << (INPUT_WIDTH - 1))
    q_max = (1 << (INPUT_WIDTH - 1)) - 1
    return np.clip(q, q_min, q_max)

def load_mel_variants(wav_path):
    """Load audio and compute all preprocessing variants."""
    data, sr = sf.read(wav_path, dtype='float32')
    if data.ndim > 1: data = data[:, 0]
    w = torch.from_numpy(data).unsqueeze(0)
    if w.shape[-1] < SR:
        w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
    elif w.shape[-1] > SR:
        w = w[:, :SR]

    # Standard: power=2 (default), natural log
    mel_pow = torchaudio.transforms.MelSpectrogram(
        sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40,
        power=2.0)(w)
    standard = (mel_pow + 1e-6).log().squeeze(0).numpy()

    # Variant A: power=1 (magnitude), log2, then * ln(2) to approximate ln
    mel_mag = torchaudio.transforms.MelSpectrogram(
        sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40,
        power=1.0)(w)
    log2_mag = torch.log2(mel_mag + 1e-6).squeeze(0).numpy()
    variant_a = log2_mag * np.log(2)  # log2(x)*ln(2) = ln(x)

    # Variant B: power=1 (magnitude), log2, direct (no ln(2) correction)
    variant_b = log2_mag  # raw log2(magnitude)

    # Variant C: power=2 (power), log2 (instead of ln)
    log2_pow = torch.log2(mel_pow + 1e-6).squeeze(0).numpy()
    variant_c = log2_pow * np.log(2)  # log2(|X|^2)*ln(2) = ln(|X|^2) = 2*ln(|X|)

    # Variant D: power=1 (magnitude), natural log (correct log, wrong spectrum)
    variant_d = (mel_mag + 1e-6).log().squeeze(0).numpy()

    return {
        'standard':  standard,    # ln(mel_power)           — training pipeline
        'variant_a': variant_a,   # log2(mel_mag)*ln(2)     — HW with bridge
        'variant_b': variant_b,   # log2(mel_mag)           — HW no bridge
        'variant_c': variant_c,   # log2(mel_pow)*ln(2)     — HW if we add squaring
        'variant_d': variant_d,   # ln(mel_mag)             — correct log, no power
    }

def test_accuracy(variant_name, logmel_float, true_label_idx):
    """Run integer inference on a variant and return (predicted_idx, correct)."""
    inp_q = quantize_input(logmel_float)
    logits = run_inference(logmel_float)
    pred_idx = int(np.argmax(logits))
    correct = (pred_idx == true_label_idx)
    return pred_idx, correct, logits

def main():
    print("=" * 90)
    print("  Simplified Preprocessing Accuracy Test")
    print("=" * 90)

    test_classes = ["yes", "no", "go", "stop", "up", "down", "left", "right", "on", "off"]
    num_per_class = 3

    variant_names = ['standard', 'variant_b', 'variant_c']
    descriptions = {
        'standard':  'ln(mel_power)        [training]',
        'variant_a': 'log2(mel_mag)*ln(2)  [HW+bridge]',
        'variant_b': 'log2(mel_mag)        [HW direct]',
        'variant_c': 'log2(mel_pow)*ln(2)  [HW+sq+bridge]',
        'variant_d': 'ln(mel_mag)          [ln+mag]',
    }

    results = {v: {'correct': 0, 'total': 0} for v in variant_names}

    print(f"\n{'Class':>8} | {'File':>25} | ", end="")
    for v in variant_names:
        print(f"{v:>12}", end=" | ")
    print()
    print("-" * 120)

    for cls in test_classes:
        wavs = sorted(glob.glob(os.path.join(TEST_DIR, cls, "*.wav")))[:num_per_class]
        true_idx = LABELS[cls]

        for wp in wavs:
            fn = os.path.basename(wp)
            variants = load_mel_variants(wp)

            print(f"{cls:>8} | {fn:>25} | ", end="")
            for vname in variant_names:
                pred_idx, correct, _ = test_accuracy(vname, variants[vname], true_idx)
                results[vname]['total'] += 1
                if correct:
                    results[vname]['correct'] += 1
                pred_label = IDX_TO_LABEL[pred_idx]
                mark = 'Y' if correct else 'N'
                print(f"{pred_label:>8}({mark})", end=" | ")
            print()

    # Summary
    print("\n" + "=" * 90)
    print("  ACCURACY SUMMARY")
    print("=" * 90)
    for vname in variant_names:
        c = results[vname]['correct']
        t = results[vname]['total']
        pct = c / t * 100 if t > 0 else 0
        print(f"  {descriptions[vname]:40s}: {c}/{t} = {pct:.1f}%")
    print("=" * 90)

    # Recommendation
    std_acc = results['standard']['correct'] / results['standard']['total'] * 100
    for vname in variant_names[1:]:
        v_acc = results[vname]['correct'] / results[vname]['total'] * 100
        if v_acc >= std_acc - 5:  # within 5% of standard
            print(f"\n  RECOMMENDATION: {vname} ({descriptions[vname].strip()}) is viable!")
            print(f"    Accuracy drop: {std_acc - v_acc:.1f}% (threshold: 5%)")
            if vname == 'variant_b':
                print(f"    -> Can skip bridge entirely! Just scale Q16.16 to ACT_SCALE.")
            elif vname == 'variant_a':
                print(f"    -> Need bridge with ln(2) conversion.")
            elif vname == 'variant_d':
                print(f"    -> Need log correction but not power squaring.")
            break

if __name__ == "__main__":
    main()
