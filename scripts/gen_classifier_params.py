"""
gen_classifier_params.py
Classifier: DWConv5x5(20) -> Conv1x1(20->32)+BN+ReLU -> GlobalAvgPool -> Conv1x1(32->12)+bias

!!! DEPRECATED -- DO NOT RUN. Superseded by gen_cls_test_vectors.py. !!!
This script parses the JSON dump with the buggy regex (CLAUDE.md forbids it),
omits the DW5x5/FC log2(scale) shifts, uses BN_FR=8 (not BN_SHIFT=16), leaves
the FC bias unscaled, and uses a +/-50000 input -- all of which produced the
all-+/-saturated "garbage" cls_test_expected.hex. Use:
    .coe          : gen_all_coe_from_pth.py   (from .pth, source of truth)
    test vectors  : gen_cls_test_vectors.py   (from .pth, matches integer_inference.py)
Kept for reference only.
"""
import sys
sys.exit("DEPRECATED: use gen_cls_test_vectors.py (see header).")

import json, re, os, math
import numpy as np

C_IN = 20; C_MID = 32; C_OUT = 12; H_IN = 5; W = 101
DATA_W = 24; W_W = 8; BN_W = 16; BN_FR = 8; KH = 5; KW = 5
SAT_POS = (1 << (DATA_W-1)) - 1; SAT_NEG = -(1 << (DATA_W-1))
DIV_M_W = 649; DIV_N_W = 16  # round(2^16/101)

JSON_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
    "manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json")
script_dir = os.path.dirname(os.path.abspath(__file__))
np.random.seed(42)

def to_hex(val, width):
    return format(int(val) & ((1<<width)-1), '0{}x'.format((width+3)//4))
def to_signed(val, width):
    val = int(val) & ((1<<width)-1)
    return val - (1<<width) if val >= (1<<(width-1)) else val
def asr(val, shift): return int(val) >> shift
def clamp24(val): return max(SAT_NEG, min(SAT_POS, int(val)))
def write_coe(path, data, width=8):
    with open(path, 'w') as f:
        f.write(f"memory_initialization_radix=16;\nmemory_initialization_vector=\n")
        for i, v in enumerate(data):
            f.write(to_hex(v, width) + (';\n' if i==len(data)-1 else ',\n'))
    print(f"  {os.path.basename(path):40s}: {len(data)} x {width}-bit")
def write_hex(path, data, width):
    with open(path, 'w') as f:
        for v in data: f.write(to_hex(v, width) + '\n')
    print(f"  {os.path.basename(path):40s}: {len(data)} x {width}-bit")

def load_json():
    with open(JSON_PATH) as f: d = json.load(f)
    sd = qi = None
    for p in d['parameters']:
        if p['name'] == 'quantized_state_dict': sd = p['value']
        elif p['name'] == 'quantization_info': qi = p['value']
    return sd, qi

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

def fuse_bn(sd, qi, prefix, n_ch):
    keys = {k: f"{prefix}.{k}" for k in ['weight','bias','running_mean','running_var']}
    params = {k: get_tensor(sd, v) for k, v in keys.items()}
    scales = {v: get_scale(qi, v) for v in keys.values()}
    eps = 1e-5
    g = params['weight'].astype(np.float64) / scales[keys['weight']]
    b = params['bias'].astype(np.float64) / scales[keys['bias']]
    m = params['running_mean'].astype(np.float64) / scales[keys['running_mean']]
    v = params['running_var'].astype(np.float64) / scales[keys['running_var']]
    inv = 1.0 / np.sqrt(v + eps)
    sc = np.clip(np.round(g*inv*(1<<BN_FR)).astype(np.int64), -(1<<15), (1<<15)-1)
    bi = np.clip(np.round((b - g*m*inv)*(1<<BN_FR)).astype(np.int64), -(1<<15), (1<<15)-1)
    return sc[:n_ch], bi[:n_ch]

def main():
    sd, qi = load_json()
    print("Extracting classifier parameters...")

    # 1. DW5x5 weights [20, 1, 5, 5] -> per-channel 25 weights
    dw_raw = get_tensor(sd, 'classifier.0.weight', C_IN*KH*KW)
    dw_w = dw_raw.reshape(C_IN, KH, KW)
    print(f"  DW5x5 weight: {dw_w.shape}, range [{dw_w.min()},{dw_w.max()}]")

    # ROM layout: ch*25 + kh*5 + kw
    dw_flat = [int(dw_w[ch, kh, kw]) for ch in range(C_IN) for kh in range(KH) for kw in range(KW)]
    depth = 1
    while depth < len(dw_flat): depth *= 2
    dw_flat_padded = dw_flat + [0]*(depth - len(dw_flat))
    write_coe(os.path.join(script_dir, "cls_dw5x5_weights.coe"), dw_flat_padded, W_W)

    # 2. Conv1x1 (20->32) weights
    c1_raw = get_tensor(sd, 'classifier.1.weight', C_MID*C_IN)
    c1_w = c1_raw.reshape(C_MID, C_IN)
    print(f"  Conv1x1 weight: {c1_w.shape}, range [{c1_w.min()},{c1_w.max()}]")

    # ROM layout: round*2*C_IN + ci (even), round*2*C_IN + C_IN + ci (odd)
    c1_flat = []
    for r in range(C_MID//2):
        for ci in range(C_IN): c1_flat.append(int(c1_w[r*2, ci]))
        for ci in range(C_IN): c1_flat.append(int(c1_w[r*2+1, ci]))
    depth = 1
    while depth < len(c1_flat): depth *= 2
    c1_flat_padded = c1_flat + [0]*(depth - len(c1_flat))
    write_coe(os.path.join(script_dir, "cls_conv1x1_weights.coe"), c1_flat_padded, W_W)

    # 3. BN (classifier.2)
    bn_s, bn_b = fuse_bn(sd, qi, 'classifier.2', C_MID)
    print(f"  BN scale: {bn_s.tolist()}")
    print(f"  BN bias:  {bn_b.tolist()}")
    write_coe(os.path.join(script_dir, "cls_bn_scale.coe"), bn_s.tolist(), BN_W)
    write_coe(os.path.join(script_dir, "cls_bn_bias.coe"), bn_b.tolist(), BN_W)

    # 4. FC weights (32->12)
    fc_raw = get_tensor(sd, 'classifier.5.weight', C_OUT*C_MID)
    fc_w = fc_raw.reshape(C_OUT, C_MID)
    print(f"  FC weight: {fc_w.shape}, range [{fc_w.min()},{fc_w.max()}]")

    fc_flat = []
    for r in range(C_OUT//2):
        for ci in range(C_MID): fc_flat.append(int(fc_w[r*2, ci]))
        for ci in range(C_MID): fc_flat.append(int(fc_w[r*2+1, ci]))
    depth = 1
    while depth < len(fc_flat): depth *= 2
    fc_flat_padded = fc_flat + [0]*(depth - len(fc_flat))
    write_coe(os.path.join(script_dir, "cls_fc_weights.coe"), fc_flat_padded, W_W)

    # 5. FC bias (12 values, int8 -> extend to 24-bit signed)
    fc_bias_raw = get_tensor(sd, 'classifier.5.bias', C_OUT)
    fc_bias = np.array([to_signed(int(v), 8) for v in fc_bias_raw], dtype=np.int64)
    fc_bias_scale = get_scale(qi, 'classifier.5.bias')
    print(f"  FC bias raw: {fc_bias.tolist()}, scale={fc_bias_scale}")

    # Bias in the quantized domain: the conv output is in acc units (pixel_scale * weight_scale).
    # The bias is quantized with its own scale. We need bias in acc units.
    # For simplicity, store bias as-is (int8 sign-extended to 24-bit). The Python ref will match.
    fc_bias_24 = fc_bias.tolist()
    depth = 1
    while depth < len(fc_bias_24): depth *= 2
    fc_bias_padded = fc_bias_24 + [0]*(depth - len(fc_bias_24))
    write_coe(os.path.join(script_dir, "cls_fc_bias.coe"), fc_bias_padded, DATA_W)

    # ========================================================
    # End-to-end reference model
    # ========================================================
    print("\nComputing end-to-end reference...")
    inp = np.random.randint(-50000, 50001, size=(C_IN, H_IN, W)).astype(np.int64)

    # Stage 1: DW Conv 5x5
    # H_IN=5, kernel=5, no H padding -> output H=1
    # W padding=2 -> output W=101
    dw_out = np.zeros((C_IN, W), dtype=np.int64)
    for col in range(W):
        for ch in range(C_IN):
            acc = np.int64(0)
            for kh in range(KH):
                for kw_idx in range(KW):
                    in_col = col + kw_idx - 2  # PAD_W=2
                    in_row = kh  # no H padding, H_IN=5
                    if 0 <= in_col < W and 0 <= in_row < H_IN:
                        pix = to_signed(int(inp[ch, in_row, in_col]), DATA_W)
                        wt = to_signed(int(dw_w[ch, kh, kw_idx]), W_W)
                        acc += np.int64(pix) * np.int64(wt)
            dw_out[ch, col] = clamp24(acc)
    print(f"  DW5x5 output: ({C_IN},{W}), range [{dw_out.min()},{dw_out.max()}]")

    # Stage 2: Conv1x1 (20->32) + BN + ReLU
    c1_out = np.zeros((C_MID, W), dtype=np.int64)
    for col in range(W):
        for co in range(C_MID):
            acc = np.int64(0)
            for ci in range(C_IN):
                pix = to_signed(int(dw_out[ci, col]), DATA_W)
                wt = to_signed(int(c1_w[co, ci]), W_W)
                acc += np.int64(pix) * np.int64(wt)
            bn_prod = int(acc) * int(bn_s[co])
            shifted = asr(bn_prod, BN_FR)
            biased = shifted + int(bn_b[co])
            c1_out[co, col] = max(0, min(biased, SAT_POS))
    print(f"  Conv1x1+BN+ReLU output: ({C_MID},{W}), range [{c1_out.min()},{c1_out.max()}]")

    # Stage 3: GlobalAvgPool along W
    gap_out = np.zeros(C_MID, dtype=np.int64)
    for ch in range(C_MID):
        acc = sum(to_signed(int(c1_out[ch, col]), DATA_W) for col in range(W))
        gap_out[ch] = clamp24(asr(int(acc) * DIV_M_W, DIV_N_W))
    print(f"  GAP output: ({C_MID},), range [{gap_out.min()},{gap_out.max()}]")

    # Stage 4: FC (32->12) + bias
    fc_out = np.zeros(C_OUT, dtype=np.int64)
    for co in range(C_OUT):
        acc = np.int64(0)
        for ci in range(C_MID):
            pix = to_signed(int(gap_out[ci]), DATA_W)
            wt = to_signed(int(fc_w[co, ci]), W_W)
            acc += np.int64(pix) * np.int64(wt)
        biased = int(acc) + int(fc_bias[co])
        fc_out[co] = clamp24(biased)
    print(f"  FC output: ({C_OUT},), values: {fc_out.tolist()}")

    # Write test vectors
    print("\nWriting test vectors...")
    # Input: for col: for row: for ch
    inp_flat = [inp[ch, r, c] for c in range(W) for r in range(H_IN) for ch in range(C_IN)]
    write_hex(os.path.join(script_dir, "cls_test_input.hex"), inp_flat, 32)

    # Expected output: 12 values (for ch)
    out_flat = fc_out.tolist()
    write_hex(os.path.join(script_dir, "cls_test_expected.hex"), out_flat, DATA_W)

    print(f"\n  Input:  ({C_IN},{H_IN},{W}) = {len(inp_flat)}")
    print(f"  Output: ({C_OUT},) = {len(out_flat)}")
    print(f"  Logits: {fc_out.tolist()}")
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
