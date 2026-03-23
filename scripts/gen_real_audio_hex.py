"""
gen_real_audio_hex.py
Generate kws_top test vectors from a real "yes" audio file.
Uses the integer_inference model (which matches the updated RTL).
"""
import os, sys
import numpy as np
import torch
import soundfile as sf
import torchaudio

script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, script_dir)

from integer_inference import run_inference, ACT_SCALE, IDX_TO_LABEL
from gen_body_full_params import to_hex, write_hex, DATA_W

SR = 16000
TEST_DIR = os.path.join(script_dir, "..", "..", "test")

def main():
    mel_t = torchaudio.transforms.MelSpectrogram(sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
    
    # Load first "yes" audio
    import glob
    wav_path = sorted(glob.glob(os.path.join(TEST_DIR, "yes", "*.wav")))[0]
    print(f"Audio: {wav_path}")
    
    data, sr = sf.read(wav_path, dtype='float32')
    if data.ndim > 1: data = data[:, 0]
    w = torch.from_numpy(data).unsqueeze(0)
    if w.shape[-1] < SR: w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
    elif w.shape[-1] > SR: w = w[:, :SR]
    
    mel = mel_t(w)
    logmel = (mel + 1e-6).log().squeeze(0).numpy()  # (40, 101)
    
    # Quantize input
    inp_q = np.round(logmel * ACT_SCALE).astype(np.int64)
    inp_q = np.clip(inp_q, -(1<<20), (1<<20)-1)
    
    print(f"LogMel range: [{logmel.min():.4f}, {logmel.max():.4f}]")
    print(f"Quantized range: [{inp_q.min()}, {inp_q.max()}]")
    
    # Run integer inference
    logits = run_inference(logmel)
    pred = IDX_TO_LABEL[np.argmax(logits)]
    print(f"Logits: {logits.tolist()}")
    print(f"Predicted: {pred}")
    
    # Write hex files
    # Input: col-major for header (for w: for h)
    inp_flat = [inp_q[h, w_idx] for w_idx in range(101) for h in range(40)]
    write_hex(os.path.join(script_dir, "kws_real_audio_input.hex"), inp_flat, 32)
    write_hex(os.path.join(script_dir, "kws_real_audio_expected.hex"), logits.tolist(), DATA_W)
    
    print(f"\nInput: {len(inp_flat)} x 32-bit")
    print(f"Expected: {len(logits)} x 24-bit")
    print("Done!")

if __name__ == "__main__":
    main()
