"""
gen_block2_debug.py
Generate debug vectors for Block 2 (Stage1.Block0 transition, stride=2, dilation=2).
"""
import os, sys, glob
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

def run_block(x, s, b, ci, co, trans, stride, dil, h_out):
    shortcut = x.copy() if not trans else None
    trans_out = None
    if trans:
        tw = get_w(f'BCBlocks.{s}.{b}.f2.0.block.0.weight').reshape(co, ci, 1, 1)
        tbn_m, tbn_a = fuse_bn_int(f'BCBlocks.{s}.{b}.f2.0.block.1.weight',
                                    f'BCBlocks.{s}.{b}.f2.0.block.1.bias',
                                    f'BCBlocks.{s}.{b}.f2.0.block.1.running_mean',
                                    f'BCBlocks.{s}.{b}.f2.0.block.1.running_var',
                                    co, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f2.0.block.0.weight'), ACT_SCALE)
        acc = int_conv2d(x, tw)
        x = int_bn_relu(acc, tbn_m, tbn_a, relu=True)
        trans_out = x.copy()

    dw_idx = 1 if trans else 0
    dw_w = get_w(f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.0.weight').reshape(co, 1, 3, 1)
    ssn_prefix = f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.1.ssnorm'
    ssn_m, ssn_a = fuse_bn_int(f'{ssn_prefix}.weight', f'{ssn_prefix}.bias',
                                f'{ssn_prefix}.running_mean', f'{ssn_prefix}.running_var',
                                co*5, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.0.weight'), ACT_SCALE)
    acc = int_conv2d(x, dw_w, stride_h=stride, pad_h=1, groups=co)
    aux_2d = int_bn_ssn(acc, ssn_m, ssn_a, h_out)

    avg_out = int_avgpool_h(aux_2d, h_out)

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
                ic = col + (tap - 1) * dil
                if 0 <= ic < 101:
                    acc_v += np.int64(int(avg_out[ch, ic])) * np.int64(int(d1w[ch, tap]))
            d1_acc[ch, col] = acc_v
    d1_bn = np.zeros((co, 101), dtype=np.int64)
    for ch in range(co):
        for col in range(101):
            v = asr(int(d1_acc[ch, col]) * int(d1bn_m[ch]), BN_SHIFT) + int(d1bn_a[ch])
            d1_bn[ch, col] = clamp(v)
    d1_silu = int_silu(d1_bn, sig_lut)

    pw_w = get_w(f'BCBlocks.{s}.{b}.f1.1.weight').reshape(co, co)
    pw_shift = int(np.log2(get_s(f'BCBlocks.{s}.{b}.f1.1.weight')))
    pw_out = np.zeros((co, 101), dtype=np.int64)
    for col in range(101):
        for co_i in range(co):
            acc_v = np.int64(0)
            for ci_i in range(co):
                acc_v += np.int64(int(d1_silu[ci_i, col])) * np.int64(int(pw_w[co_i, ci_i]))
            pw_out[co_i, col] = clamp(asr(acc_v, pw_shift))

    x_new = np.zeros((co, h_out, 101), dtype=np.int64)
    for col in range(101):
        for row in range(h_out):
            for ch in range(co):
                v = int(aux_2d[ch, row, col]) + int(pw_out[ch, col])
                if shortcut is not None:
                    v += int(shortcut[ch, row, col])
                x_new[ch, row, col] = clamp(max(0, v))
    return x_new, trans_out, aux_2d, avg_out, d1_silu, pw_out

wav = sorted(glob.glob(os.path.join(TEST_DIR, "yes", "*.wav")))[0]
data, sr = sf.read(wav, dtype='float32')
if data.ndim > 1: data = data[:, 0]
w = torch.from_numpy(data).unsqueeze(0)
if w.shape[-1] < SR: w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
mel_t = torchaudio.transforms.MelSpectrogram(sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
logmel = (mel_t(w) + 1e-6).log().squeeze(0).numpy()
inp = np.round(logmel * ACT_SCALE).astype(np.int64)
inp = np.clip(inp, SAT_NEG, SAT_POS)
x = inp.reshape(1, 40, 101)

# header
hw = get_w('cnn_head.0.weight').reshape(16, 1, 5, 5)
hbn_m, hbn_a = fuse_bn_int('cnn_head.1.weight','cnn_head.1.bias',
                            'cnn_head.1.running_mean','cnn_head.1.running_var',
                            16, ACT_SCALE, get_s('cnn_head.0.weight'), ACT_SCALE)
x = int_bn_relu(int_conv2d(x, hw, stride_h=2, pad_h=2, pad_w=2, groups=1), hbn_m, hbn_a, relu=True)

x, _, _, _, _, _ = run_block(x, 0, 0, 16, 8, True, 1, 1, 20)
x, _, _, _, _, _ = run_block(x, 0, 1, 8, 8, False, 1, 1, 20)
blk2_out, trans_out, aux_2d, avg_out, d1_silu, pw_out = run_block(x, 1, 0, 8, 12, True, 2, 2, 10)

print("=== Block2 Debug Vector Generation ===")
print(f"  Transition first 8 (col0,row0): {trans_out[:,0,0][:8].tolist()}")
print(f"  DW/SSN first 8 (col0,row0):     {aux_2d[:,0,0][:8].tolist()}")
print(f"  DW/SSN first 24 stream vals:    {[int(aux_2d[ch,row,0]) for row in range(2) for ch in range(aux_2d.shape[0])]}")
print(f"  DW/SSN first 120 stream vals:   {[int(aux_2d[ch,row,0]) for row in range(aux_2d.shape[1]) for ch in range(aux_2d.shape[0])]}")
print(f"  AvgPool first 8 (col0):         {avg_out[:,0][:8].tolist()}")
print(f"  DW1D+SiLU first 8 (col0):       {d1_silu[:,0][:8].tolist()}")
print(f"  PW first 8 (col0):              {pw_out[:,0][:8].tolist()}")
print(f"  Block2 first 8 values (col0,row0): {blk2_out[:,0,0][:8].tolist()}")

inp_flat = [int(x[ch, row, col]) for col in range(101) for row in range(20) for ch in range(8)]
exp_flat = [int(blk2_out[ch, row, col]) for col in range(101) for row in range(10) for ch in range(12)]

write_hex(os.path.join(script_dir, "dbg_blk2_input.hex"), inp_flat, 24)
write_hex(os.path.join(script_dir, "dbg_blk2_expected.hex"), exp_flat, 24)
