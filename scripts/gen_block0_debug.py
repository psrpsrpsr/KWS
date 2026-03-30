"""
gen_block0_debug.py
Generate debug vectors for Block 0 (Stage0.Block0 transition) using the
current integer_inference.py reference path from .pth.
"""
import os
import sys
import glob
import numpy as np
import torch
import torchaudio
import soundfile as sf

script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, script_dir)

from integer_inference import *

TEST_DIR = r"E:\vivado_pj\KWS\test"
SR = 16000

def write_hex(path, data, width):
    with open(path, 'w') as f:
        for v in data:
            mask = (1 << width) - 1
            f.write(format(int(v) & mask, '0{}x'.format((width+3)//4)) + '\n')
    print(f"  {os.path.basename(path):36s}: {len(data)} x {width}-bit")

wav = sorted(glob.glob(os.path.join(TEST_DIR, "yes", "*.wav")))[0]
data, sr = sf.read(wav, dtype='float32')
if data.ndim > 1:
    data = data[:, 0]
w = torch.from_numpy(data).unsqueeze(0)
if w.shape[-1] < SR:
    w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
mel_t = torchaudio.transforms.MelSpectrogram(sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
mel = mel_t(w)
logmel = (mel + 1e-6).log().squeeze(0).numpy()

inp = np.round(logmel * ACT_SCALE).astype(np.int64)
inp = np.clip(inp, SAT_NEG, SAT_POS)
x = inp.reshape(1, 40, 101)

# Header
hw = get_w('cnn_head.0.weight').reshape(16, 1, 5, 5)
hbn_m, hbn_a = fuse_bn_int('cnn_head.1.weight','cnn_head.1.bias',
                            'cnn_head.1.running_mean','cnn_head.1.running_var',
                            16, ACT_SCALE, get_s('cnn_head.0.weight'), ACT_SCALE)
acc = int_conv2d(x, hw, stride_h=2, pad_h=2, pad_w=2, groups=1)
hdr_out = int_bn_relu(acc, hbn_m, hbn_a, relu=True)   # (16,20,101)

# Block 0 only
s, b, ci, co, trans, stride, dil, h_out = (0,0,16,8,True,1,1,20)

# Transition conv1x1 + BN + ReLU
tw = get_w(f'BCBlocks.{s}.{b}.f2.0.block.0.weight').reshape(co, ci, 1, 1)
tbn_m, tbn_a = fuse_bn_int(f'BCBlocks.{s}.{b}.f2.0.block.1.weight',
                            f'BCBlocks.{s}.{b}.f2.0.block.1.bias',
                            f'BCBlocks.{s}.{b}.f2.0.block.1.running_mean',
                            f'BCBlocks.{s}.{b}.f2.0.block.1.running_var',
                            co, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f2.0.block.0.weight'), ACT_SCALE)
acc = int_conv2d(hdr_out, tw)
x = int_bn_relu(acc, tbn_m, tbn_a, relu=True)
trans_out = x.copy()

# DW Conv(3,1) + SSN
dw_w = get_w(f'BCBlocks.{s}.{b}.f2.1.block.0.weight').reshape(co, 1, 3, 1)
ssn_prefix = f'BCBlocks.{s}.{b}.f2.1.block.1.ssnorm'
ssn_m, ssn_a = fuse_bn_int(f'{ssn_prefix}.weight', f'{ssn_prefix}.bias',
                            f'{ssn_prefix}.running_mean', f'{ssn_prefix}.running_var',
                            co*5, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f2.1.block.0.weight'), ACT_SCALE)
acc = int_conv2d(x, dw_w, stride_h=stride, pad_h=1, groups=co)
aux_2d = int_bn_ssn(acc, ssn_m, ssn_a, h_out)

# AvgPool
avg_out = int_avgpool_h(aux_2d, h_out)

# DW Conv1D + BN + SiLU
d1w = get_w(f'BCBlocks.{s}.{b}.f1.0.block.0.weight').reshape(co, 3)
d1bn_m, d1bn_a = fuse_bn_int(f'BCBlocks.{s}.{b}.f1.0.block.1.weight',
                              f'BCBlocks.{s}.{b}.f1.0.block.1.bias',
                              f'BCBlocks.{s}.{b}.f1.0.block.1.running_mean',
                              f'BCBlocks.{s}.{b}.f1.0.block.1.running_var',
                              co, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f1.0.block.0.weight'), ACT_SCALE)
d1_acc = np.zeros((co, 101), dtype=np.int64)
for col in range(101):
    for ch in range(co):
        acc_v = np.int64(0)
        for tap in range(3):
            ic = col + (tap - 1)
            if 0 <= ic < 101:
                acc_v += np.int64(int(avg_out[ch, ic])) * np.int64(int(d1w[ch, tap]))
        d1_acc[ch, col] = acc_v
d1_bn = np.zeros((co, 101), dtype=np.int64)
for ch in range(co):
    for col in range(101):
        v = asr(int(d1_acc[ch, col]) * int(d1bn_m[ch]), BN_SHIFT) + int(d1bn_a[ch])
        d1_bn[ch, col] = clamp(v)
d1_silu = int_silu(d1_bn, sig_lut)

# PW Conv1x1
pw_w = get_w(f'BCBlocks.{s}.{b}.f1.1.weight').reshape(co, co)
pw_shift = int(np.log2(get_s(f'BCBlocks.{s}.{b}.f1.1.weight')))
pw_acc = np.zeros((co, 101), dtype=np.int64)
for col in range(101):
    for co_i in range(co):
        acc_v = np.int64(0)
        for ci_i in range(co):
            acc_v += np.int64(int(d1_silu[ci_i, col])) * np.int64(int(pw_w[co_i, ci_i]))
        pw_acc[co_i, col] = clamp(asr(acc_v, pw_shift))

# Residual add + ReLU
blk0_out = np.zeros((co, h_out, 101), dtype=np.int64)
for col in range(101):
    for row in range(h_out):
        for ch in range(co):
            v = int(aux_2d[ch, row, col]) + int(pw_acc[ch, col])
            blk0_out[ch, row, col] = clamp(max(0, v))

print("=== Block0 Debug Vector Generation ===")
print(f"  Transition first 8 (col0,row0): {trans_out[:,0,0][:8].tolist()}")
print(f"  DW/SSN first 8 (col0,row0):     {aux_2d[:,0,0][:8].tolist()}")
print(f"  AvgPool first 8 (col0):         {avg_out[:,0][:8].tolist()}")
print(f"  DW1D+SiLU first 8 (col0):       {d1_silu[:,0][:8].tolist()}")
print(f"  PW first 8 (col0):              {pw_acc[:,0][:8].tolist()}")
print(f"  Block0 first 8 values (col0,row0): {blk0_out[:,0,0][:8].tolist()}")
print(f"  Block0 first 48 stream vals:     {[int(blk0_out[ch,row,0]) for row in range(6) for ch in range(8)]}")

# Input = header output, same order as engine expects: col,row,ch
inp_flat = [int(hdr_out[ch, row, col]) for col in range(101) for row in range(20) for ch in range(16)]
exp_flat = [int(blk0_out[ch, row, col]) for col in range(101) for row in range(20) for ch in range(8)]

write_hex(os.path.join(script_dir, "dbg_blk0_input.hex"), inp_flat, 24)
write_hex(os.path.join(script_dir, "dbg_blk0_expected.hex"), exp_flat, 24)
