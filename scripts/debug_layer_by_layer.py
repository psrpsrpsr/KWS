"""
Debug: compare Python integer inference layer by layer.
Print intermediate values at key points to compare with Verilog.
"""
import torch, os, sys
import numpy as np
import soundfile as sf
import torchaudio

script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, script_dir)
from integer_inference import (ACT_SCALE, BN_SHIFT, clamp, asr, SAT_POS, SAT_NEG,
                                get_w, get_s, fuse_bn_int, gen_sigmoid_lut, sig_lut)

PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
TEST_DIR = r"E:\vivado_pj\KWS\test"
SR = 16000

cp = torch.load(PTH, map_location='cpu', weights_only=False)
qi = cp['quantization_info']; qsd = cp['quantized_state_dict']

def to_signed(v, w):
    v = int(v) & ((1<<w)-1)
    return v - (1<<w) if v >= (1<<(w-1)) else v

# Load first "yes" audio
import glob
wav = sorted(glob.glob(os.path.join(TEST_DIR, "yes", "*.wav")))[0]
data, sr = sf.read(wav, dtype='float32')
if data.ndim > 1: data = data[:, 0]
w = torch.from_numpy(data).unsqueeze(0)
if w.shape[-1] < SR: w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
mel_t = torchaudio.transforms.MelSpectrogram(sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
mel = mel_t(w)
logmel = (mel + 1e-6).log().squeeze(0).numpy()

inp = np.round(logmel * ACT_SCALE).astype(np.int64)
inp = np.clip(inp, -(1<<20), (1<<20)-1)

print("=== Layer-by-Layer Debug ===\n")

# ============================================================
# HEADER
# ============================================================
hw = get_w('cnn_head.0.weight').reshape(16, 1, 5, 5)
hbn_m, hbn_a = fuse_bn_int('cnn_head.1.weight','cnn_head.1.bias',
                            'cnn_head.1.running_mean','cnn_head.1.running_var',
                            16, ACT_SCALE, get_s('cnn_head.0.weight'), ACT_SCALE)

# Compute header output for first few pixels
print("--- Header output (first 16 values: col=0, row=0, ch=0..15) ---")
header_out = np.zeros((16, 20, 101), dtype=np.int64)
for co in range(16):
    for oh in range(20):
        for ow in range(101):
            acc = np.int64(0)
            for kh in range(5):
                for kw in range(5):
                    ih = oh * 2 + kh - 2
                    iw = ow + kw - 2
                    if 0 <= ih < 40 and 0 <= iw < 101:
                        pix = to_signed(int(inp[ih, iw]), 21)
                        acc += np.int64(pix) * np.int64(int(hw[co, 0, kh, kw]))
            v = asr(int(acc) * int(hbn_m[co]), BN_SHIFT) + int(hbn_a[co])
            header_out[co, oh, ow] = clamp(max(0, v))

# Print first 16 values (col=0, row=0, all channels)
print("  Python header[ch, row=0, col=0]:")
for ch in range(16):
    print(f"    ch{ch:2d}: {header_out[ch, 0, 0]}")

# Print statistics
nz = np.count_nonzero(header_out)
print(f"\n  Header output stats: range=[{header_out.min()}, {header_out.max()}], nonzero={nz}/{header_out.size}")

# Also print what Verilog should see as the FIRST output values
# Header outputs in order: for col=0..100: for row=0..19: for ch=0..15
print("\n  First 16 output values (col=0, row=0, ch=0..15) in hex:")
for ch in range(16):
    v = header_out[ch, 0, 0]
    print(f"    {v:8d} = 0x{int(v) & 0xFFFFFF:06X}")

# Check: are most channels zero? (many BN scales are 0)
print(f"\n  BN mult_q: {hbn_m.tolist()}")
print(f"  BN add_q:  {hbn_a.tolist()}")
zero_channels = [i for i in range(16) if hbn_m[i] == 0 and hbn_a[i] == 0]
print(f"  Zero BN channels: {zero_channels}")
print(f"  Active channels: {[i for i in range(16) if i not in zero_channels]}")
