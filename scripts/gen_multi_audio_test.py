"""
gen_multi_audio_test.py
Generate a multi-sample test: 10 audio files (one per class), 
concatenated into a single hex file. TB will reset between samples.
Also output the expected argmax for each sample.
"""
import os, sys, glob
import numpy as np
import torch
import soundfile as sf
import torchaudio

script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, script_dir)
from integer_inference import run_inference, ACT_SCALE, IDX_TO_LABEL, LABELS
from gen_body_full_params import to_hex, write_hex, DATA_W

SR = 16000
TEST_DIR = os.path.join(script_dir, "..", "..", "test")

mel_t = torchaudio.transforms.MelSpectrogram(sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)

test_classes = ["yes", "no", "go", "stop", "up", "down", "left", "right", "on", "off"]

print("=== Generating multi-sample test ===\n")

all_inputs = []
all_expected_labels = []
all_logits = []

for cls in test_classes:
    wavs = sorted(glob.glob(os.path.join(TEST_DIR, cls, "*.wav")))
    wav = wavs[0]  # first sample per class
    
    data, sr = sf.read(wav, dtype='float32')
    if data.ndim > 1: data = data[:, 0]
    w = torch.from_numpy(data).unsqueeze(0)
    if w.shape[-1] < SR: w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
    elif w.shape[-1] > SR: w = w[:, :SR]
    
    mel = mel_t(w)
    logmel = (mel + 1e-6).log().squeeze(0).numpy()
    
    inp_q = np.round(logmel * ACT_SCALE).astype(np.int64)
    inp_q = np.clip(inp_q, -(1<<20), (1<<20)-1)
    
    logits = run_inference(logmel)
    pred = IDX_TO_LABEL[np.argmax(logits)]
    
    # Flatten for hex (col-major: for w: for h)
    inp_flat = [inp_q[h, w_idx] for w_idx in range(101) for h in range(40)]
    all_inputs.append(inp_flat)
    all_expected_labels.append(LABELS[cls])
    all_logits.append(logits)
    
    fn = os.path.basename(wav)
    print(f"  {cls:>8}: {fn:>25} -> Python pred: {pred:>10} ({'OK' if pred == cls else 'WRONG'})")
    print(f"           logits: {logits.tolist()}")

# Write concatenated hex (10 samples x 4040 values)
all_flat = []
for inp in all_inputs:
    all_flat.extend(inp)
write_hex(os.path.join(script_dir, "kws_multi_input.hex"), all_flat, 32)

# Write expected labels
with open(os.path.join(script_dir, "kws_multi_expected.txt"), 'w') as f:
    for i, (cls, label, logits) in enumerate(zip(test_classes, all_expected_labels, all_logits)):
        f.write(f"{i} {cls} {label} {np.argmax(logits)} {' '.join(str(x) for x in logits)}\n")

print(f"\nTotal: {len(all_inputs)} samples x 4040 = {len(all_flat)} values")
print(f"Written to kws_multi_input.hex and kws_multi_expected.txt")
