"""
gen_kws_top_test.py
Full-chain reference: Header -> Body(12 blocks) -> Classifier -> 12 logits
Input: (1, 40, 101) = 4040 x 32-bit (21-bit signed, zero-extended)
Output: 12 x 24-bit signed logits
"""

import json, re, os, sys
import numpy as np

script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, script_dir)

# Reuse body and classifier ref models
from gen_body_full_params import (
    ALL_BLOCKS, extract_block, load_json, gen_sigmoid_lut, run_block,
    to_hex, to_signed, write_hex, clamp24, asr, DATA_W, W, W_W, BN_W, BN_FR,
    SAT_POS, SAT_NEG
)

# Header constants
HDR_INPUT_H = 40; HDR_INPUT_W = 101; HDR_OUT_H = 20; HDR_OUT_W = 101
HDR_C_OUT = 16; HDR_KH = 5; HDR_KW = 5; HDR_STRIDE_H = 2; HDR_PAD = 2
HDR_IN_W = 21; HDR_BN_FR = 8; HDR_OUT_MAX = (1 << (DATA_W - 1)) - 1

# Classifier constants
CLS_C_IN = 20; CLS_C_MID = 32; CLS_C_OUT = 12; CLS_H_IN = 5
DIV_M_W = 649; DIV_N_W = 16

JSON_PATH = os.path.join(script_dir, "..", "..",
    "manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json")

np.random.seed(42)

def get_tensor(sd, key, n=None):
    marker = f"'{key}': tensor("
    idx = sd.find(marker)
    if idx < 0: raise KeyError(key)
    s = idx + len(marker)
    end = -1
    for pat in ["), '", ")}", "),\n"]:
        p = sd.find(pat, s)
        if p >= 0 and (end < 0 or p < end): end = p
    if end < 0: end = sd.find(")", s)
    arr = np.array([int(x) for x in re.findall(r'-?\d+', sd[idx:end+1])], dtype=np.int64)
    if n and len(arr) > n: arr = arr[-n:]
    return arr

def get_scale(qi, key):
    m = re.search(rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)", qi)
    return int(m.group(1)) if m else 1

def fuse_bn_generic(params, scales, keys, n):
    eps = 1e-5
    g = params['weight'].astype(np.float64) / scales[keys['weight']]
    b = params['bias'].astype(np.float64)   / scales[keys['bias']]
    m = params['running_mean'].astype(np.float64) / scales[keys['running_mean']]
    v = params['running_var'].astype(np.float64)  / scales[keys['running_var']]
    inv = 1.0 / np.sqrt(v + eps)
    sc = np.clip(np.round(g*inv*(1<<BN_FR)).astype(np.int64), -(1<<15), (1<<15)-1)
    bi = np.clip(np.round((b - g*m*inv)*(1<<BN_FR)).astype(np.int64), -(1<<15), (1<<15)-1)
    return sc[:n], bi[:n]

# ============================================================================
# Header reference model
# ============================================================================
def load_header(sd, qi):
    conv_key = 'cnn_head.0.weight'
    conv_raw = get_tensor(sd, conv_key, HDR_C_OUT * HDR_KH * HDR_KW)
    conv_w = conv_raw.reshape(HDR_C_OUT, HDR_KH, HDR_KW)
    bn_keys = {k: f'cnn_head.1.{k}' for k in ['weight','bias','running_mean','running_var']}
    bn_params = {k: get_tensor(sd, v) for k, v in bn_keys.items()}
    bn_scales = {v: get_scale(qi, v) for v in bn_keys.values()}
    sc, bi = fuse_bn_generic(bn_params, bn_scales, bn_keys, HDR_C_OUT)
    return conv_w, sc, bi

def ref_header(inp, conv_w, bn_sc, bn_bi):
    out = np.zeros((HDR_C_OUT, HDR_OUT_H, HDR_OUT_W), dtype=np.int64)
    for co in range(HDR_C_OUT):
        for oh in range(HDR_OUT_H):
            for ow in range(HDR_OUT_W):
                acc = np.int64(0)
                for kh in range(HDR_KH):
                    for kw in range(HDR_KW):
                        ih = oh * HDR_STRIDE_H + kh - HDR_PAD
                        iw = ow + kw - HDR_PAD
                        if 0 <= ih < HDR_INPUT_H and 0 <= iw < HDR_INPUT_W:
                            pix = to_signed(int(inp[ih, iw]), HDR_IN_W)
                            acc += np.int64(pix) * np.int64(to_signed(int(conv_w[co, kh, kw]), W_W))
                v = asr(int(acc) * int(bn_sc[co]), HDR_BN_FR) + int(bn_bi[co])
                out[co,oh,ow] = max(0, min(v, HDR_OUT_MAX))
    return out

# ============================================================================
# Classifier reference model
# ============================================================================
def load_classifier(sd, qi):
    dw_w = get_tensor(sd, 'classifier.0.weight', CLS_C_IN*25).reshape(CLS_C_IN, 5, 5)
    c1_w = get_tensor(sd, 'classifier.1.weight', CLS_C_MID*CLS_C_IN).reshape(CLS_C_MID, CLS_C_IN)
    bn_keys = {k: f'classifier.2.{k}' for k in ['weight','bias','running_mean','running_var']}
    bn_params = {k: get_tensor(sd, v) for k, v in bn_keys.items()}
    bn_scales = {v: get_scale(qi, v) for v in bn_keys.values()}
    bn_s, bn_b = fuse_bn_generic(bn_params, bn_scales, bn_keys, CLS_C_MID)
    fc_w = get_tensor(sd, 'classifier.5.weight', CLS_C_OUT*CLS_C_MID).reshape(CLS_C_OUT, CLS_C_MID)
    fc_bias = np.array([to_signed(int(v), 8) for v in get_tensor(sd, 'classifier.5.bias', CLS_C_OUT)], dtype=np.int64)
    return dw_w, c1_w, bn_s, bn_b, fc_w, fc_bias

def ref_classifier(inp, dw_w, c1_w, bn_s, bn_b, fc_w, fc_bias):
    # DW 5x5
    dw_out = np.zeros((CLS_C_IN, W), dtype=np.int64)
    for col in range(W):
        for ch in range(CLS_C_IN):
            acc = np.int64(0)
            for kh in range(5):
                for kw in range(5):
                    ic = col + kw - 2; ir = kh
                    if 0 <= ic < W and 0 <= ir < CLS_H_IN:
                        acc += np.int64(to_signed(int(inp[ch,ir,ic]),DATA_W))*np.int64(to_signed(int(dw_w[ch,kh,kw]),W_W))
            dw_out[ch,col] = clamp24(acc)
    # Conv1x1+BN+ReLU
    c1_out = np.zeros((CLS_C_MID, W), dtype=np.int64)
    for col in range(W):
        for co in range(CLS_C_MID):
            acc = sum(np.int64(to_signed(int(dw_out[ci,col]),DATA_W))*np.int64(to_signed(int(c1_w[co,ci]),W_W)) for ci in range(CLS_C_IN))
            c1_out[co,col] = max(0, min(asr(int(acc)*int(bn_s[co]),BN_FR)+int(bn_b[co]), SAT_POS))
    # GAP
    gap = np.zeros(CLS_C_MID, dtype=np.int64)
    for ch in range(CLS_C_MID):
        gap[ch] = clamp24(asr(sum(to_signed(int(c1_out[ch,c]),DATA_W) for c in range(W))*DIV_M_W, DIV_N_W))
    # FC+bias
    fc = np.zeros(CLS_C_OUT, dtype=np.int64)
    for co in range(CLS_C_OUT):
        acc = sum(np.int64(to_signed(int(gap[ci]),DATA_W))*np.int64(to_signed(int(fc_w[co,ci]),W_W)) for ci in range(CLS_C_MID))
        fc[co] = clamp24(int(acc) + int(fc_bias[co]))
    return fc

# ============================================================================
def main():
    print("=== KWS Top Full-Chain Reference ===\n")

    with open(JSON_PATH) as f: d = json.load(f)
    sd = qi = None
    for p in d['parameters']:
        if p['name'] == 'quantized_state_dict': sd = p['value']
        elif p['name'] == 'quantization_info': qi = p['value']

    # Header
    print("[Header] Loading params...")
    hdr_w, hdr_bn_s, hdr_bn_b = load_header(sd, qi)

    # Body
    print("[Body] Loading params for 12 blocks...")
    body_params = [extract_block(sd, qi, blk) for blk in ALL_BLOCKS]
    sig_lut = gen_sigmoid_lut()

    # Classifier
    print("[Classifier] Loading params...")
    dw_w, c1_w, bn_s, bn_b, fc_w, fc_bias = load_classifier(sd, qi)

    # Random input
    INPUT_MIN = -(1 << (HDR_IN_W - 1)); INPUT_MAX = (1 << (HDR_IN_W - 1)) - 1
    inp = np.random.randint(INPUT_MIN, INPUT_MAX + 1, size=(HDR_INPUT_H, HDR_INPUT_W)).astype(np.int64)
    print(f"\nInput: ({HDR_INPUT_H},{HDR_INPUT_W}), range [{inp.min()},{inp.max()}]")

    # Run header
    print("\nRunning header...")
    x = ref_header(inp, hdr_w, hdr_bn_s, hdr_bn_b)
    print(f"  -> ({x.shape}), range [{x.min()},{x.max()}]")

    # Run body 12 blocks
    print("\nRunning body (12 blocks)...")
    for i, (blk, bp) in enumerate(zip(ALL_BLOCKS, body_params)):
        x = run_block(x, bp, blk, sig_lut)
        if i in [0,1,2,4,8,11]: print(f"  Block {i:2d}: {x.shape} [{x.min()},{x.max()}]")
    print(f"  Body output: {x.shape}")

    # Run classifier
    print("\nRunning classifier...")
    logits = ref_classifier(x, dw_w, c1_w, bn_s, bn_b, fc_w, fc_bias)
    print(f"  Logits: {logits.tolist()}")
    print(f"  Predicted class: {np.argmax(logits)}")

    # Write test vectors
    print("\nWriting test vectors...")
    inp_flat = [inp[h, w] for w in range(HDR_INPUT_W) for h in range(HDR_INPUT_H)]
    write_hex(os.path.join(script_dir, "kws_top_test_input.hex"), inp_flat, 32)
    write_hex(os.path.join(script_dir, "kws_top_test_expected.hex"), logits.tolist(), DATA_W)

    print(f"\n  Input:  {len(inp_flat)} values x 32-bit")
    print(f"  Output: {len(logits)} logits x 24-bit")
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
