"""
integer_inference.py
Pure integer inference reference model for BCResNet KWS.
All computations use integer arithmetic matching the hardware.

Quantization scheme:
- Activation scale: ACT_SCALE = 4096 (2^12), uniform across all layers
- Weight scale: per-layer from quantization_info (varies: 64, 128, 256, 512, 1024)
- BN_SHIFT = 16: bn_out = (acc * bn_mult_q) >> 16 + bn_add_q
- No-BN layers: out = acc >> shift (shift = log2(weight_scale))
- Sigmoid LUT: 256 entries, 8-bit unsigned
- SiLU: (bn_out * sigmoid(bn_out)) >> 8
"""

import torch, os, sys, json, re
import numpy as np
import soundfile as sf
import torchaudio

PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
TEST_DIR = r"E:\vivado_pj\KWS\test"
SR = 16000

ACT_SCALE = 4096   # 2^12
BN_SHIFT = 16
DATA_W = 24
SAT_POS = (1 << (DATA_W - 1)) - 1
SAT_NEG = -(1 << (DATA_W - 1))

LABELS = {"_silence_":0,"_unknown_":1,"down":2,"go":3,"left":4,"no":5,"off":6,"on":7,"right":8,"stop":9,"up":10,"yes":11}
IDX_TO_LABEL = {v:k for k,v in LABELS.items()}

cp = torch.load(PTH, map_location='cpu', weights_only=False)
qi = cp['quantization_info']
qsd = cp['quantized_state_dict']

def get_w(name): return qsd[name].numpy().astype(np.int64)
def get_s(name): return qi[name]['scale']
def clamp(v): return max(SAT_NEG, min(SAT_POS, int(v)))
def asr(v, s): return int(v) >> s

def fuse_bn_int(w_name, b_name, m_name, v_name, n_ch, input_act_scale, weight_scale, output_act_scale):
    """Compute integer BN parameters for hardware."""
    gamma = qsd[w_name].numpy().astype(np.float64) / get_s(w_name)
    beta  = qsd[b_name].numpy().astype(np.float64) / get_s(b_name)
    mean  = qsd[m_name].numpy().astype(np.float64) / get_s(m_name)
    var   = qsd[v_name].numpy().astype(np.float64) / get_s(v_name)
    eps = 1e-5
    inv_std = 1.0 / np.sqrt(var + eps)
    fused_s = (gamma * inv_std)[:n_ch]
    fused_b = (beta - gamma * mean * inv_std)[:n_ch]
    
    acc_scale = input_act_scale * weight_scale
    bn_mult_f = fused_s * output_act_scale / acc_scale
    bn_add_f = fused_b * output_act_scale
    
    bn_mult_q = np.round(bn_mult_f * (2**BN_SHIFT)).astype(np.int64)
    bn_add_q = np.round(bn_add_f).astype(np.int64)
    return bn_mult_q, bn_add_q

def gen_sigmoid_lut():
    lut = np.zeros(256, dtype=np.int64)
    for i in range(256):
        x = (i - 128) / 32.0
        lut[i] = max(0, min(255, int(round(1.0/(1.0+np.exp(-x))*256))))
    return lut

sig_lut = gen_sigmoid_lut()

# ============================================================================
# Integer computation primitives
# ============================================================================
def int_conv2d(inp, w_int, stride_h=1, pad_h=0, pad_w=0, groups=1):
    """Integer conv2d. inp: (C_in, H, W), w_int: int8 weights."""
    c_out = w_int.shape[0]
    c_in_per_group = inp.shape[0] // groups
    h_in, w_in = inp.shape[1], inp.shape[2]
    kh, kw = w_int.shape[2], w_int.shape[3]
    h_out = (h_in + 2*pad_h - kh) // stride_h + 1
    w_out = (w_in + 2*pad_w - kw) + 1 if pad_w else w_in - kw + 1
    w_out = (w_in + 2*pad_w - kw) // 1 + 1
    
    out = np.zeros((c_out, h_out, w_out), dtype=np.int64)
    for co in range(c_out):
        g = co // (c_out // groups)
        for oh in range(h_out):
            for ow in range(w_out):
                acc = np.int64(0)
                for ci in range(c_in_per_group):
                    for khi in range(kh):
                        for kwi in range(kw):
                            ih = oh * stride_h + khi - pad_h
                            iw = ow + kwi - pad_w
                            if 0 <= ih < h_in and 0 <= iw < w_in:
                                acc += np.int64(int(inp[g*c_in_per_group+ci, ih, iw])) * np.int64(int(w_int[co, ci, khi, kwi]))
                out[co, oh, ow] = acc
    return out

def int_bn_relu(acc, bn_mult_q, bn_add_q, relu=True):
    """Apply integer BN: (acc * bn_mult_q) >> BN_SHIFT + bn_add_q, then optional ReLU."""
    c = acc.shape[0]
    out = np.zeros_like(acc)
    for co in range(c):
        si = co if bn_mult_q.ndim == 1 else co  # simple channel indexing
        for idx in np.ndindex(acc.shape[1:]):
            v = asr(int(acc[(co,)+idx]) * int(bn_mult_q[si]), BN_SHIFT) + int(bn_add_q[si])
            if relu:
                v = max(0, v)
            out[(co,)+idx] = clamp(v)
    return out

def int_bn_ssn(acc, bn_mult_q, bn_add_q, h_out, ssn_groups=5):
    """Apply integer SSN (per-group BN). No activation."""
    c = acc.shape[0]; w = acc.shape[2]
    rpg = max(1, h_out // ssn_groups)
    out = np.zeros_like(acc)
    for co in range(c):
        for oh in range(h_out):
            grp = min(oh // rpg, ssn_groups - 1)
            si = co * ssn_groups + grp
            for ow in range(w):
                v = asr(int(acc[co, oh, ow]) * int(bn_mult_q[si]), BN_SHIFT) + int(bn_add_q[si])
                out[co, oh, ow] = clamp(v)
    return out

def int_shift(acc, shift):
    """Right-shift for layers without BN."""
    out = np.zeros_like(acc)
    for idx in np.ndindex(acc.shape):
        out[idx] = clamp(asr(int(acc[idx]), shift))
    return out

def int_avgpool_h(inp, h):
    """Average pool along H dimension: (C, H, W) -> (C, 1, W)."""
    c, _, w = inp.shape
    div_m = round(65536 / h)
    out = np.zeros((c, w), dtype=np.int64)
    for ch in range(c):
        for col in range(w):
            acc = sum(int(inp[ch, r, col]) for r in range(h))
            out[ch, col] = clamp(asr(int(acc) * div_m, 16))
    return out

def int_avgpool_w(inp, w):
    """Average pool along W dimension: (C, W) -> (C,)."""
    c = inp.shape[0]
    div_m = round(65536 / w)
    out = np.zeros(c, dtype=np.int64)
    for ch in range(c):
        acc = sum(int(inp[ch, col]) for col in range(w))
        out[ch] = clamp(asr(int(acc) * div_m, 16))
    return out

def int_silu(x, lut):
    """SiLU: x * sigmoid(x) >> 8."""
    out = np.zeros_like(x)
    for idx in np.ndindex(x.shape):
        v = int(x[idx])
        sig_idx = max(0, min(255, asr(v, 16) + 128))
        sig_val = int(lut[sig_idx])
        out[idx] = clamp(asr(v * sig_val, 8))
    return out

# ============================================================================
# Full network inference
# ============================================================================
def run_inference(logmel_float):
    """Run full integer inference on log-mel spectrogram."""
    # Quantize input
    inp = np.round(logmel_float * ACT_SCALE).astype(np.int64)
    inp = np.clip(inp, SAT_NEG, SAT_POS)
    x = inp.reshape(1, 40, 101)  # (1, 40, 101)
    
    # Header: Conv2d(1->16, 5x5, stride=(2,1), pad=2) + BN + ReLU
    hw = get_w('cnn_head.0.weight').reshape(16, 1, 5, 5)
    hbn_m, hbn_a = fuse_bn_int('cnn_head.1.weight','cnn_head.1.bias',
                                'cnn_head.1.running_mean','cnn_head.1.running_var',
                                16, ACT_SCALE, get_s('cnn_head.0.weight'), ACT_SCALE)
    acc = int_conv2d(x, hw, stride_h=2, pad_h=2, pad_w=2, groups=1)
    x = int_bn_relu(acc, hbn_m, hbn_a, relu=True)
    
    # Body: 12 BCResBlocks
    blocks = [
        (0,0,16,8,True,1,1,20), (0,1,8,8,False,1,1,20),
        (1,0,8,12,True,2,2,10), (1,1,12,12,False,1,2,10),
        (2,0,12,16,True,2,4,5), (2,1,16,16,False,1,4,5), (2,2,16,16,False,1,4,5), (2,3,16,16,False,1,4,5),
        (3,0,16,20,True,1,8,5), (3,1,20,20,False,1,8,5), (3,2,20,20,False,1,8,5), (3,3,20,20,False,1,8,5),
    ]
    
    for i, (s, b, ci, co, trans, stride, dil, h_out) in enumerate(blocks):
        shortcut = x.copy() if not trans else None
        
        # Transition conv1x1 + BN + ReLU
        if trans:
            tw = get_w(f'BCBlocks.{s}.{b}.f2.0.block.0.weight').reshape(co, ci, 1, 1)
            tbn_m, tbn_a = fuse_bn_int(f'BCBlocks.{s}.{b}.f2.0.block.1.weight',
                                        f'BCBlocks.{s}.{b}.f2.0.block.1.bias',
                                        f'BCBlocks.{s}.{b}.f2.0.block.1.running_mean',
                                        f'BCBlocks.{s}.{b}.f2.0.block.1.running_var',
                                        co, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f2.0.block.0.weight'), ACT_SCALE)
            acc = int_conv2d(x, tw)
            x = int_bn_relu(acc, tbn_m, tbn_a, relu=True)
        
        # DW Conv(3,1) + SSN
        dw_idx = 1 if trans else 0
        dw_w = get_w(f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.0.weight').reshape(co, 1, 3, 1)
        ssn_prefix = f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.1.ssnorm'
        ssn_m, ssn_a = fuse_bn_int(f'{ssn_prefix}.weight', f'{ssn_prefix}.bias',
                                    f'{ssn_prefix}.running_mean', f'{ssn_prefix}.running_var',
                                    co*5, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.0.weight'), ACT_SCALE)
        acc = int_conv2d(x, dw_w, stride_h=stride, pad_h=1, groups=co)
        aux_2d = int_bn_ssn(acc, ssn_m, ssn_a, h_out)
        
        # AvgPool
        avg_out = int_avgpool_h(aux_2d, h_out)
        
        # DW Conv1D + BN + SiLU
        d1w = get_w(f'BCBlocks.{s}.{b}.f1.0.block.0.weight').reshape(co, 1, 1, 3)
        d1bn_m, d1bn_a = fuse_bn_int(f'BCBlocks.{s}.{b}.f1.0.block.1.weight',
                                       f'BCBlocks.{s}.{b}.f1.0.block.1.bias',
                                       f'BCBlocks.{s}.{b}.f1.0.block.1.running_mean',
                                       f'BCBlocks.{s}.{b}.f1.0.block.1.running_var',
                                       co, ACT_SCALE, get_s(f'BCBlocks.{s}.{b}.f1.0.block.0.weight'), ACT_SCALE)
        # Reshape for 1D conv: (C, W) -> (C, 1, W)
        avg_3d = avg_out.reshape(co, 1, 101)
        acc = int_conv2d(avg_3d, d1w, pad_w=dil, groups=co)  # dilation handled by padding
        # Actually dilation needs special handling...
        # For simplicity, do manual 1D conv with dilation
        d1w_flat = d1w.reshape(co, 3)
        d1_acc = np.zeros((co, 101), dtype=np.int64)
        for col in range(101):
            for ch in range(co):
                acc_v = np.int64(0)
                for tap in range(3):
                    ic = col + (tap - 1) * dil
                    if 0 <= ic < 101:
                        acc_v += np.int64(int(avg_out[ch, ic])) * np.int64(int(d1w_flat[ch, tap]))
                d1_acc[ch, col] = acc_v
        
        d1_bn = np.zeros((co, 101), dtype=np.int64)
        for ch in range(co):
            for col in range(101):
                v = asr(int(d1_acc[ch, col]) * int(d1bn_m[ch]), BN_SHIFT) + int(d1bn_a[ch])
                d1_bn[ch, col] = clamp(v)
        
        d1_silu = int_silu(d1_bn, sig_lut)
        
        # PW Conv1x1 (no BN) -> right shift
        pw_w = get_w(f'BCBlocks.{s}.{b}.f1.1.weight').reshape(co, co, 1, 1)
        pw_scale = get_s(f'BCBlocks.{s}.{b}.f1.1.weight')
        pw_shift = int(np.log2(pw_scale))
        pw_acc = np.zeros((co, 101), dtype=np.int64)
        for col in range(101):
            for co_i in range(co):
                acc_v = np.int64(0)
                for ci_i in range(co):
                    acc_v += np.int64(int(d1_silu[ci_i, col])) * np.int64(int(pw_w[co_i, ci_i, 0, 0]))
                pw_acc[co_i, col] = clamp(asr(acc_v, pw_shift))
        
        # Residual add + ReLU
        f1_out = pw_acc
        x = np.zeros((co, h_out, 101), dtype=np.int64)
        for col in range(101):
            for row in range(h_out):
                for ch in range(co):
                    v = int(aux_2d[ch, row, col]) + int(f1_out[ch, col])
                    if shortcut is not None:
                        v += int(shortcut[ch, row, col])
                    x[ch, row, col] = clamp(max(0, v))
    
    # Classifier
    # DW Conv 5x5 (no BN) -> shift
    cls_dw_w = get_w('classifier.0.weight').reshape(20, 1, 5, 5)
    cls_dw_shift = int(np.log2(get_s('classifier.0.weight')))
    cls_dw_acc = np.zeros((20, 101), dtype=np.int64)
    for col in range(101):
        for ch in range(20):
            acc_v = np.int64(0)
            for kh in range(5):
                for kw in range(5):
                    ic = col + kw - 2; ir = kh
                    if 0 <= ic < 101 and 0 <= ir < 5:
                        acc_v += np.int64(int(x[ch, ir, ic])) * np.int64(int(cls_dw_w[ch, 0, kh, kw]))
            cls_dw_acc[ch, col] = clamp(asr(acc_v, cls_dw_shift))
    
    # Conv1x1(20->32) + BN + ReLU
    cls_c1w = get_w('classifier.1.weight').reshape(32, 20, 1, 1)
    cls_bn_m, cls_bn_a = fuse_bn_int('classifier.2.weight','classifier.2.bias',
                                      'classifier.2.running_mean','classifier.2.running_var',
                                      32, ACT_SCALE, get_s('classifier.1.weight'), ACT_SCALE)
    cls_c1_acc = np.zeros((32, 101), dtype=np.int64)
    for col in range(101):
        for co_i in range(32):
            acc_v = np.int64(0)
            for ci_i in range(20):
                acc_v += np.int64(int(cls_dw_acc[ci_i, col])) * np.int64(int(cls_c1w[co_i, ci_i, 0, 0]))
            cls_c1_acc[co_i, col] = acc_v
    cls_c1_out = np.zeros((32, 101), dtype=np.int64)
    for co_i in range(32):
        for col in range(101):
            v = asr(int(cls_c1_acc[co_i, col]) * int(cls_bn_m[co_i]), BN_SHIFT) + int(cls_bn_a[co_i])
            cls_c1_out[co_i, col] = clamp(max(0, v))
    
    # GlobalAvgPool along W
    cls_gap = int_avgpool_w(cls_c1_out, 101)
    
    # FC(32->12) + bias (no BN) -> shift
    fc_w = get_w('classifier.5.weight').reshape(12, 32, 1, 1)
    fc_shift = int(np.log2(get_s('classifier.5.weight')))
    fc_bias_float = qsd['classifier.5.bias'].numpy().astype(np.float64) / get_s('classifier.5.bias')
    fc_bias_q = np.round(fc_bias_float * ACT_SCALE).astype(np.int64)
    
    logits = np.zeros(12, dtype=np.int64)
    for co_i in range(12):
        acc_v = np.int64(0)
        for ci_i in range(32):
            acc_v += np.int64(int(cls_gap[ci_i])) * np.int64(int(fc_w[co_i, ci_i, 0, 0]))
        logits[co_i] = clamp(asr(acc_v, fc_shift) + int(fc_bias_q[co_i]))
    
    return logits

# ============================================================================
# Test with real audio
# ============================================================================
def main():
    print("=== Pure Integer Inference Test ===\n")
    
    mel_t = torchaudio.transforms.MelSpectrogram(sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
    
    import glob
    test_classes = ["yes","no","go","stop","up","down","left","right","on","off"]
    
    print(f"{'Label':>8} | {'File':>25} | {'Predicted':>10} | {'OK':>3} | Top 3 logits")
    print("-" * 90)
    
    correct = 0; total = 0
    
    for cls in test_classes:
        wavs = sorted(glob.glob(os.path.join(TEST_DIR, cls, "*.wav")))[:3]
        for wp in wavs:
            data, sr = sf.read(wp, dtype='float32')
            if data.ndim > 1: data = data[:, 0]
            w = torch.from_numpy(data).unsqueeze(0)
            if w.shape[-1] < SR: w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
            elif w.shape[-1] > SR: w = w[:, :SR]
            
            mel = mel_t(w)
            logmel = (mel + 1e-6).log().squeeze(0).numpy()  # (40, 101)
            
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
    
    print(f"\nAccuracy: {correct}/{total} ({correct/total*100:.1f}%)")

if __name__ == "__main__":
    main()
