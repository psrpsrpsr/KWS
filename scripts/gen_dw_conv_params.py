"""
gen_dw_conv_params.py
Extract DW Conv2d(3,1) + SSN parameters from quantized model JSON.
Generates weight ROM .coe, SSN scale/bias .coe/.hex, and test vectors.

Stage0.Block0 DW conv: Conv2d(8, 8, (3,1), stride=1, pad=1, groups=8) + SSN(8, S=5)
"""

import json
import re
import numpy as np
import os

# Configuration for Stage0.Block0 DW conv
C       = 8
H_IN    = 20
H_OUT   = 20
W       = 101
STRIDE_H = 1
PAD_H   = 1
KERNEL_H = 3
SSN_GROUPS = 5

DATA_WIDTH   = 24
WEIGHT_WIDTH = 8
BN_WIDTH     = 16
BN_FRAC_BITS = 8

ROWS_PER_GRP = H_OUT // SSN_GROUPS  # 4

# Layer keys in JSON
CONV_WEIGHT_KEY = 'BCBlocks.0.0.f2.1.block.0.weight'  # shape [C, 1, 3, 1]
SSN_KEYS = {
    'weight':       'BCBlocks.0.0.f2.1.block.1.ssnorm.weight',
    'bias':         'BCBlocks.0.0.f2.1.block.1.ssnorm.bias',
    'running_mean': 'BCBlocks.0.0.f2.1.block.1.ssnorm.running_mean',
    'running_var':  'BCBlocks.0.0.f2.1.block.1.ssnorm.running_var',
}

JSON_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
    "manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json")

np.random.seed(42)
script_dir = os.path.dirname(os.path.abspath(__file__))


def to_hex(val, width):
    mask = (1 << width) - 1
    return format(int(val) & mask, '0{}x'.format((width + 3) // 4))

def to_signed(val, width):
    mask = (1 << width) - 1
    val = int(val) & mask
    return val - (1 << width) if val >= (1 << (width - 1)) else val

def asr(val, shift):
    return int(val) >> shift

def write_hex(filepath, data, width):
    with open(filepath, 'w') as f:
        for v in data:
            f.write(to_hex(v, width) + '\n')
    print(f"  {os.path.basename(filepath):40s}: {len(data)} entries, {width}-bit")

def write_coe(filepath, data, radix=16, width=8):
    with open(filepath, 'w') as f:
        f.write(f"memory_initialization_radix={radix};\nmemory_initialization_vector=\n")
        for i, v in enumerate(data):
            f.write(to_hex(v, width) + (',\n' if i < len(data)-1 else ';\n'))
    print(f"  {os.path.basename(filepath):40s}: {len(data)} entries, {width}-bit")

def parse_tensor_1d(text):
    m = re.search(r'tensor\(\[(.*?)\]', text, re.DOTALL)
    if not m: raise ValueError("Cannot parse 1D tensor")
    return np.array([int(x) for x in re.findall(r'-?\d+', m.group(1))], dtype=np.int64)

def parse_tensor_nd(text):
    m = re.search(r'tensor\((.*?)(?:\], dtype|\]\))', text, re.DOTALL)
    if not m: raise ValueError(f"Cannot parse tensor: {text[:200]}")
    return np.array([int(x) for x in re.findall(r'-?\d+', m.group(1))], dtype=np.int64)


def load_params():
    print("Loading parameters from JSON...")
    with open(JSON_PATH, 'r') as f:
        d = json.load(f)
    params = d['parameters']
    state_dict_str = [p['value'] for p in params if p['name']=='quantized_state_dict'][0]
    quant_info_str = [p['value'] for p in params if p['name']=='quantization_info'][0]

    # Conv weights [C, 1, 3, 1] -> [C, 3]
    marker = f"'{CONV_WEIGHT_KEY}': tensor("
    idx = state_dict_str.find(marker)
    end_idx = state_dict_str.find("), '", idx + len(marker))
    if end_idx == -1: end_idx = state_dict_str.find(")}", idx + len(marker))
    conv_w = parse_tensor_nd(state_dict_str[idx:end_idx+1]).reshape(C, KERNEL_H)
    print(f"  Conv weight shape: {conv_w.shape}, range [{conv_w.min()}, {conv_w.max()}]")

    # SSN parameters (C*SSN_GROUPS = 40 elements each)
    ssn_params = {}
    for key_short, key_full in SSN_KEYS.items():
        marker = f"'{key_full}': tensor("
        idx = state_dict_str.find(marker)
        end_idx = state_dict_str.find("), '", idx + len(marker))
        if end_idx == -1: end_idx = state_dict_str.find(")}", idx + len(marker))
        ssn_params[key_short] = parse_tensor_1d(state_dict_str[idx:end_idx+1])
        print(f"  {key_full}: len={len(ssn_params[key_short])}")

    # Scales
    scales = {}
    all_keys = [CONV_WEIGHT_KEY] + list(SSN_KEYS.values())
    for key in all_keys:
        m = re.search(rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)", quant_info_str)
        scales[key] = int(m.group(1)) if m else 1
        if not m: print(f"  WARNING: scale not found for {key}")

    return conv_w, ssn_params, scales


def fuse_ssn(ssn_params, scales):
    """Fuse SSN (BatchNorm on C*S groups) into per-group scale/bias."""
    print("\nFusing SSN parameters...")
    eps = 1e-5
    TOTAL_SSN = C * SSN_GROUPS  # 40

    gamma_q = ssn_params['weight']
    beta_q  = ssn_params['bias']
    mean_q  = ssn_params['running_mean']
    var_q   = ssn_params['running_var']

    gamma_f = gamma_q.astype(np.float64) / scales[SSN_KEYS['weight']]
    beta_f  = beta_q.astype(np.float64) / scales[SSN_KEYS['bias']]
    mean_f  = mean_q.astype(np.float64) / scales[SSN_KEYS['running_mean']]
    var_f   = var_q.astype(np.float64) / scales[SSN_KEYS['running_var']]

    inv_std = 1.0 / np.sqrt(var_f + eps)
    fused_scale_f = gamma_f * inv_std
    fused_bias_f  = beta_f - gamma_f * mean_f * inv_std

    BN_MIN = -(1 << (BN_WIDTH - 1))
    BN_MAX = (1 << (BN_WIDTH - 1)) - 1
    fused_scale_q = np.clip(np.round(fused_scale_f * (1 << BN_FRAC_BITS)).astype(np.int64), BN_MIN, BN_MAX)
    fused_bias_q  = np.clip(np.round(fused_bias_f * (1 << BN_FRAC_BITS)).astype(np.int64), BN_MIN, BN_MAX)

    # SSN layout: index = ch * SSN_GROUPS + grp
    print(f"  Total SSN groups: {TOTAL_SSN}")
    for ch in range(min(C, 4)):
        for g in range(SSN_GROUPS):
            si = ch * SSN_GROUPS + g
            print(f"    ch{ch} grp{g}: scale={fused_scale_q[si]:>6d}, bias={fused_bias_q[si]:>6d}")

    return fused_scale_q, fused_bias_q


def generate_files(conv_w, fused_scale_q, fused_bias_q):
    print("\nGenerating files...")

    # Weight ROM: layout [ch0_w0, ch0_w1, ch0_w2, ch1_w0, ...] = C*3 entries
    weights_flat = conv_w.flatten()  # [C*3]
    rom_depth = 1
    while rom_depth < len(weights_flat): rom_depth *= 2
    padded = np.zeros(rom_depth, dtype=np.int64)
    padded[:len(weights_flat)] = weights_flat
    write_coe(os.path.join(script_dir, "dw_conv_weights.coe"), padded, width=WEIGHT_WIDTH)

    # SSN scale/bias ROM: layout [ch0_grp0, ch0_grp1, ..., ch0_grp4, ch1_grp0, ...] = C*5 entries
    TOTAL_SSN = C * SSN_GROUPS
    rom_depth = 1
    while rom_depth < TOTAL_SSN: rom_depth *= 2
    sc_padded = np.zeros(rom_depth, dtype=np.int64)
    bi_padded = np.zeros(rom_depth, dtype=np.int64)
    sc_padded[:TOTAL_SSN] = fused_scale_q
    bi_padded[:TOTAL_SSN] = fused_bias_q
    write_coe(os.path.join(script_dir, "dw_ssn_scale.coe"), sc_padded, width=BN_WIDTH)
    write_coe(os.path.join(script_dir, "dw_ssn_bias.coe"), bi_padded, width=BN_WIDTH)
    write_hex(os.path.join(script_dir, "dw_ssn_scale.hex"), fused_scale_q, BN_WIDTH)
    write_hex(os.path.join(script_dir, "dw_ssn_bias.hex"), fused_bias_q, BN_WIDTH)

    return conv_w


def generate_test_vectors(conv_w, fused_scale_q, fused_bias_q):
    print("\nGenerating test vectors...")

    SAT_MAX = (1 << (DATA_WIDTH - 1)) - 1
    SAT_MIN = -(1 << (DATA_WIDTH - 1))

    # Random input [C, H_IN, W]
    input_data = np.random.randint(-100000, 100001, size=(C, H_IN, W)).astype(np.int64)
    input_data = np.clip(input_data, SAT_MIN, SAT_MAX)

    # Write input: for col: for row: for ch (channel-serial)
    input_flat = []
    for w in range(W):
        for h in range(H_IN):
            for ch in range(C):
                input_flat.append(input_data[ch, h, w])
    write_hex(os.path.join(script_dir, "dw_conv_test_input.hex"), input_flat, 32)

    # Compute reference: DW Conv(3,1) + SSN
    # For each channel independently:
    #   out[ch, oh, w] = SSN(sum_kh(in[ch, oh*stride+kh-pad, w] * weight[ch, kh]))
    output = np.zeros((C, H_OUT, W), dtype=np.int64)

    for ch in range(C):
        w_ch = conv_w[ch]  # [3] weights
        for oh in range(H_OUT):
            for col in range(W):
                acc = np.int64(0)
                for kh in range(KERNEL_H):
                    ih = oh * STRIDE_H + kh - PAD_H
                    if 0 <= ih < H_IN:
                        pix = to_signed(int(input_data[ch, ih, col]), DATA_WIDTH)
                        wt = to_signed(int(w_ch[kh]), WEIGHT_WIDTH)
                        acc += np.int64(pix) * np.int64(wt)

                # SSN: group index
                grp = oh // ROWS_PER_GRP
                si = ch * SSN_GROUPS + grp
                sc = int(fused_scale_q[si])
                bi = int(fused_bias_q[si])

                bn_prod = int(acc) * sc
                shifted = asr(bn_prod, BN_FRAC_BITS)
                biased = shifted + bi

                # Signed saturation (no ReLU!)
                if biased > SAT_MAX:
                    output[ch, oh, col] = SAT_MAX
                elif biased < SAT_MIN:
                    output[ch, oh, col] = SAT_MIN
                else:
                    output[ch, oh, col] = biased

    # Write output: for col: for row: for ch
    output_flat = []
    for col in range(W):
        for oh in range(H_OUT):
            for ch in range(C):
                output_flat.append(output[ch, oh, col])
    write_hex(os.path.join(script_dir, "dw_conv_test_expected.hex"), output_flat, DATA_WIDTH)

    print(f"  Input:  [{C}, {H_IN}, {W}] = {len(input_flat)} values")
    print(f"  Output: [{C}, {H_OUT}, {W}] = {len(output_flat)} values")
    nz = np.count_nonzero(output)
    print(f"  Non-zero: {nz}/{output.size} ({nz/output.size*100:.1f}%)")


def main():
    conv_w, ssn_params, scales = load_params()
    fused_scale_q, fused_bias_q = fuse_ssn(ssn_params, scales)
    generate_files(conv_w, fused_scale_q, fused_bias_q)
    generate_test_vectors(conv_w, fused_scale_q, fused_bias_q)
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
