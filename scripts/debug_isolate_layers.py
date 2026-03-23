"""
debug_isolate_layers.py
Generate intermediate hex files for layer-by-layer Vivado debugging.
Outputs:
  1. header_input.hex + header_expected.hex (test header alone)
  2. body_input.hex + body_expected.hex (test body alone, using Python header output)
  3. cls_input.hex + cls_expected.hex (test classifier alone, using Python body output)
"""
import torch, os, sys
import numpy as np
import soundfile as sf
import torchaudio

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
    print(f"  {os.path.basename(path):40s}: {len(data)} x {width}-bit")

# Load audio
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

print("=== Generating layer-by-layer debug hex files ===\n")

# ============================================================
# 1. HEADER
# ============================================================
print("--- Header ---")
hw = get_w('cnn_head.0.weight').reshape(16, 1, 5, 5)
hbn_m, hbn_a = fuse_bn_int('cnn_head.1.weight','cnn_head.1.bias',
                            'cnn_head.1.running_mean','cnn_head.1.running_var',
                            16, ACT_SCALE, get_s('cnn_head.0.weight'), ACT_SCALE)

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
                        pix = int(inp[ih, iw])
                        if pix >= (1 << 20): pix -= (1 << 21)
                        acc += np.int64(pix) * np.int64(int(hw[co, 0, kh, kw]))
            v = asr(int(acc) * int(hbn_m[co]), BN_SHIFT) + int(hbn_a[co])
            header_out[co, oh, ow] = clamp(max(0, v))

# Header input (col-major: for w: for h)
hdr_in_flat = [inp[h, w_idx] for w_idx in range(101) for h in range(40)]
write_hex(os.path.join(script_dir, "dbg_header_input.hex"), hdr_in_flat, 32)

# Header expected output (col-major: for w: for h: for ch)
hdr_out_flat = [header_out[ch, oh, ow] for ow in range(101) for oh in range(20) for ch in range(16)]
write_hex(os.path.join(script_dir, "dbg_header_expected.hex"), hdr_out_flat, 24)

print(f"  Header output range: [{header_out.min()}, {header_out.max()}]")
print(f"  Header nonzero: {np.count_nonzero(header_out)}/{header_out.size}")
print(f"  First 16 values (col=0,row=0): {[header_out[ch,0,0] for ch in range(16)]}")

# ============================================================
# 2. BODY (12 blocks)
# ============================================================
print("\n--- Body ---")
blocks_info = [
    (0,0,16,8,True,1,1,20), (0,1,8,8,False,1,1,20),
    (1,0,8,12,True,2,2,10), (1,1,12,12,False,1,2,10),
    (2,0,12,16,True,2,4,5), (2,1,16,16,False,1,4,5), (2,2,16,16,False,1,4,5), (2,3,16,16,False,1,4,5),
    (3,0,16,20,True,1,8,5), (3,1,20,20,False,1,8,5), (3,2,20,20,False,1,8,5), (3,3,20,20,False,1,8,5),
]

x = header_out.copy()
for i, (s, b, ci, co, trans, stride, dil, h_out) in enumerate(blocks_info):
    shortcut = x.copy() if not trans else None
    if trans:
        tw = get_w(f'BCBlocks.{s}.{b}.f2.0.block.0.weight').reshape(co, ci, 1, 1)
        tbn_m, tbn_a = fuse_bn_int(f'BCBlocks.{s}.{b}.f2.0.block.1.weight',
                                    f'BCBlocks.{s}.{b}.f2.0.block.1.bias',
                                    f'BCBlocks.{s}.{b}.f2.0.block.1.running_mean',
                                    f'BCBlocks.{s}.{b}.f2.0.block.1.running_var',
                                    co, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f2.0.block.0.weight'), ACT_SCALE)
        acc_t = np.zeros((co, x.shape[1], 101), dtype=np.int64)
        for col in range(101):
            for row in range(x.shape[1]):
                for co_i in range(co):
                    a = np.int64(0)
                    for ci_i in range(ci):
                        a += np.int64(int(x[ci_i,row,col])) * np.int64(int(tw[co_i,ci_i,0,0]))
                    v = asr(int(a)*int(tbn_m[co_i]), BN_SHIFT) + int(tbn_a[co_i])
                    acc_t[co_i,row,col] = clamp(max(0, v))
        x = acc_t
    
    # DW Conv + SSN
    dw_idx = 1 if trans else 0
    dw_w = get_w(f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.0.weight').reshape(co, 1, 3, 1)
    ssn_prefix = f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.1.ssnorm'
    ssn_m, ssn_a = fuse_bn_int(f'{ssn_prefix}.weight', f'{ssn_prefix}.bias',
                                f'{ssn_prefix}.running_mean', f'{ssn_prefix}.running_var',
                                co*5, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.0.weight'), ACT_SCALE)
    h_in = x.shape[1]
    rpg = max(1, h_out // 5)
    aux_2d = np.zeros((co, h_out, 101), dtype=np.int64)
    for col in range(101):
        for oh in range(h_out):
            for ch in range(co):
                acc = np.int64(0)
                for kh in range(3):
                    ih = oh * stride + kh - 1
                    if 0 <= ih < h_in:
                        acc += np.int64(int(x[ch,ih,col])) * np.int64(int(dw_w[ch,0,kh,0]))
                si = ch * 5 + min(oh // rpg, 4)
                aux_2d[ch,oh,col] = clamp(asr(int(acc)*int(ssn_m[si]), BN_SHIFT) + int(ssn_a[si]))
    
    # AvgPool
    div_m = round(65536 / h_out)
    avg_out = np.zeros((co, 101), dtype=np.int64)
    for col in range(101):
        for ch in range(co):
            acc = sum(int(aux_2d[ch,r,col]) for r in range(h_out))
            avg_out[ch,col] = clamp(asr(int(acc)*div_m, 16))
    
    # DW1D + BN + SiLU
    d1w = get_w(f'BCBlocks.{s}.{b}.f1.0.block.0.weight').reshape(co, 3)
    d1bn_m, d1bn_a = fuse_bn_int(f'BCBlocks.{s}.{b}.f1.0.block.1.weight',
                                   f'BCBlocks.{s}.{b}.f1.0.block.1.bias',
                                   f'BCBlocks.{s}.{b}.f1.0.block.1.running_mean',
                                   f'BCBlocks.{s}.{b}.f1.0.block.1.running_var',
                                   co, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f1.0.block.0.weight'), ACT_SCALE)
    d1_out = np.zeros((co, 101), dtype=np.int64)
    for col in range(101):
        for ch in range(co):
            acc = np.int64(0)
            for tap in range(3):
                ic = col + (tap-1)*dil
                if 0 <= ic < 101:
                    acc += np.int64(int(avg_out[ch,ic])) * np.int64(int(d1w[ch,tap]))
            bn_out = clamp(asr(int(acc)*int(d1bn_m[ch]), BN_SHIFT) + int(d1bn_a[ch]))
            idx = max(0, min(255, asr(bn_out,16)+128))
            d1_out[ch,col] = clamp(asr(bn_out * int(sig_lut[idx]), 8))
    
    # PW Conv1x1 (no BN, right shift)
    pw_w = get_w(f'BCBlocks.{s}.{b}.f1.1.weight').reshape(co, co, 1, 1)
    pw_shift = int(np.log2(get_s(f'BCBlocks.{s}.{b}.f1.1.weight')))
    pw_out = np.zeros((co, 101), dtype=np.int64)
    for col in range(101):
        for co_i in range(co):
            acc = np.int64(0)
            for ci_i in range(co):
                acc += np.int64(int(d1_out[ci_i,col])) * np.int64(int(pw_w[co_i,ci_i,0,0]))
            pw_out[co_i,col] = clamp(asr(acc, pw_shift))
    
    # Residual add + ReLU
    x_new = np.zeros((co, h_out, 101), dtype=np.int64)
    for col in range(101):
        for row in range(h_out):
            for ch in range(co):
                v = int(aux_2d[ch,row,col]) + int(pw_out[ch,col])
                if shortcut is not None:
                    v += int(shortcut[ch,row,col])
                x_new[ch,row,col] = clamp(max(0, v))
    x = x_new
    
    print(f"  Block {i:2d}: {x.shape}, range=[{x.min()},{x.max()}], nz={np.count_nonzero(x)}/{x.size}")
    if i <= 2:
        print(f"           first 8 (col=0,row=0): {[x[ch,0,0] for ch in range(min(8,x.shape[0]))]}")

body_out = x

# Body input (= header output, col-major)
body_in_flat = [header_out[ch,oh,ow] for ow in range(101) for oh in range(20) for ch in range(16)]
write_hex(os.path.join(script_dir, "dbg_body_input.hex"), body_in_flat, 24)

# Body expected output
body_out_flat = [body_out[ch,oh,ow] for ow in range(101) for oh in range(5) for ch in range(20)]
write_hex(os.path.join(script_dir, "dbg_body_expected.hex"), body_out_flat, 24)

# ============================================================
# 3. CLASSIFIER
# ============================================================
print("\n--- Classifier ---")
cls_dw = get_w('classifier.0.weight').reshape(20, 1, 5, 5)
cls_dw_shift = int(np.log2(get_s('classifier.0.weight')))
cls_dw_out = np.zeros((20, 101), dtype=np.int64)
for col in range(101):
    for ch in range(20):
        acc = np.int64(0)
        for kh in range(5):
            for kw in range(5):
                ic = col + kw - 2; ir = kh
                if 0 <= ic < 101 and 0 <= ir < 5:
                    acc += np.int64(int(body_out[ch,ir,ic])) * np.int64(int(cls_dw[ch,0,kh,kw]))
        cls_dw_out[ch,col] = clamp(asr(acc, cls_dw_shift))

cls_c1w = get_w('classifier.1.weight').reshape(32, 20, 1, 1)
cls_bn_m, cls_bn_a = fuse_bn_int('classifier.2.weight','classifier.2.bias',
                                  'classifier.2.running_mean','classifier.2.running_var',
                                  32, ACT_SCALE, get_s('classifier.1.weight'), ACT_SCALE)
cls_c1_out = np.zeros((32, 101), dtype=np.int64)
for col in range(101):
    for co in range(32):
        acc = sum(np.int64(int(cls_dw_out[ci,col]))*np.int64(int(cls_c1w[co,ci,0,0])) for ci in range(20))
        cls_c1_out[co,col] = clamp(max(0, asr(int(acc)*int(cls_bn_m[co]), BN_SHIFT) + int(cls_bn_a[co])))

div_m_w = round(65536 / 101)
cls_gap = np.zeros(32, dtype=np.int64)
for ch in range(32):
    cls_gap[ch] = clamp(asr(sum(int(cls_c1_out[ch,c]) for c in range(101))*div_m_w, 16))

fc_w = get_w('classifier.5.weight').reshape(12, 32, 1, 1)
fc_shift = int(np.log2(get_s('classifier.5.weight')))
fc_bias_float = qsd['classifier.5.bias'].numpy().astype(np.float64) / get_s('classifier.5.bias')
fc_bias_q = np.round(fc_bias_float * ACT_SCALE).astype(np.int64)

logits = np.zeros(12, dtype=np.int64)
for co in range(12):
    acc = sum(np.int64(int(cls_gap[ci]))*np.int64(int(fc_w[co,ci,0,0])) for ci in range(32))
    logits[co] = clamp(asr(acc, fc_shift) + int(fc_bias_q[co]))

print(f"  Logits: {logits.tolist()}")
print(f"  Predicted: {IDX_TO_LABEL[np.argmax(logits)]}")

# Classifier input (= body output)
cls_in_flat = [body_out[ch,oh,ow] for ow in range(101) for oh in range(5) for ch in range(20)]
write_hex(os.path.join(script_dir, "dbg_cls_input.hex"), cls_in_flat, 24)
write_hex(os.path.join(script_dir, "dbg_cls_expected.hex"), logits.tolist(), 24)

print("\n=== Done ===")
