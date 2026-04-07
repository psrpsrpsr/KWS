"""
gen_system_test.py
Generate end-to-end test vectors for kws_system_top (preprocessor + model).

Outputs:
  - system_audio_input.hex:    16-bit PCM hex (16000 samples) for preprocessor
  - system_expected_logits.hex: 24-bit logits from integer inference (12 values)
  - system_expected_argmax.txt: predicted class index and label

Usage:
  python gen_system_test.py [wav_path]
  Default: first "yes" wav in test directory
"""

import os, sys, glob
import numpy as np
import soundfile as sf

script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, script_dir)

from integer_inference import (
    run_inference, ACT_SCALE, DATA_W,
    LABELS, IDX_TO_LABEL, SR
)

TEST_DIR = os.path.join(script_dir, "..", "..", "test")
OUT_DIR  = script_dir

def to_hex(val, width):
    """Convert signed integer to hex string of given bit width."""
    return format(int(val) & ((1 << width) - 1), '0{}x'.format((width + 3) // 4))

def write_hex(path, data, width):
    with open(path, 'w') as f:
        for v in data:
            f.write(to_hex(v, width) + '\n')
    print(f"  {os.path.basename(path):40s}: {len(data)} x {width}-bit")

def load_audio_pcm16(wav_path):
    """Load wav file and return 16-bit signed PCM samples (16000 samples)."""
    data, sr = sf.read(wav_path, dtype='float32')
    if data.ndim > 1:
        data = data[:, 0]

    # Resample if needed (simple truncate/pad for 16 kHz)
    if len(data) < SR:
        data = np.concatenate([data, np.zeros(SR - len(data))])
    elif len(data) > SR:
        data = data[:SR]

    # Convert to 16-bit PCM
    pcm16 = np.round(data * 32767).astype(np.int16)
    return pcm16

def load_logmel_for_inference(wav_path):
    """Load wav and compute log-mel spectrogram for integer inference."""
    import torch
    import torchaudio

    data, sr = sf.read(wav_path, dtype='float32')
    if data.ndim > 1:
        data = data[:, 0]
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

def main():
    print("=== gen_system_test.py ===\n")

    # Select wav file
    if len(sys.argv) > 1:
        wav_path = sys.argv[1]
    else:
        # Default: first "yes" wav
        wavs = sorted(glob.glob(os.path.join(TEST_DIR, "yes", "*.wav")))
        if not wavs:
            print("ERROR: No wav files found in test/yes/")
            sys.exit(1)
        wav_path = wavs[0]

    print(f"Audio file: {wav_path}")

    # 1. Generate PCM hex for preprocessor input
    pcm16 = load_audio_pcm16(wav_path)
    print(f"PCM16 range: [{pcm16.min()}, {pcm16.max()}]")

    audio_hex_path = os.path.join(OUT_DIR, "system_audio_input.hex")
    write_hex(audio_hex_path, pcm16.tolist(), 16)

    # 2. Run integer inference to get expected logits
    logmel = load_logmel_for_inference(wav_path)
    logits = run_inference(logmel)

    logits_hex_path = os.path.join(OUT_DIR, "system_expected_logits.hex")
    write_hex(logits_hex_path, logits.tolist(), DATA_W)

    # 3. Save argmax info
    pred_idx = int(np.argmax(logits))
    pred_label = IDX_TO_LABEL[pred_idx]

    argmax_path = os.path.join(OUT_DIR, "system_expected_argmax.txt")
    with open(argmax_path, 'w') as f:
        f.write(f"{pred_idx}\n")
        f.write(f"{pred_label}\n")
    print(f"  {'system_expected_argmax.txt':40s}: idx={pred_idx} label={pred_label}")

    # 4. Print summary
    print(f"\nLogits: {logits.tolist()}")
    print(f"Predicted: {pred_label} (index {pred_idx})")

    # Also show top-3
    top3 = np.argsort(logits)[::-1][:3]
    for rank, i in enumerate(top3):
        print(f"  #{rank+1}: {IDX_TO_LABEL[i]:>12s} = {logits[i]}")

    print("\n=== Done ===")

if __name__ == "__main__":
    main()
