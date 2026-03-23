"""
gen_dw1d_params.py
Extract DW Conv1d(1,3) + BN params, generate sigmoid LUT and test vectors.
Stage0.Block0 f1: Conv2d(8,8,(1,3),groups=8,dilation=1,pad=1) + BN + SiLU
"""

import json
import re
import numpy as np
import os

C = 8
W = 101
DILATION = 1
PAD_W = DILATION  # padding = rate * (kernel-1)/2 = rate * 1

DATA_WIDTH = 24
WEIGHT_WIDTH = 8
BN_WIDTH = 16
BN_FRAC_BITS = 8

CONV_WEIGHT_KEY = 'BCBlocks.0.0.f1.0.block.0.weight'  # [C, 1, 1, 3]
BN_KEYS = {
    'weight':       'BCBlocks.0.0.f1.0.block.1.weight',
    'bias':         'BCBlocks.0.0.f1.0.block.1.bias',
    'running_mean': 'BCBlocks.0.0.f1.0.block.1.running_mean',
    'running_var':  'BCBlocks.0.0.f1.0.block.1.running_var',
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

    # Conv weights [C, 1, 1, 3] -> [C, 3]
    marker = f"'{CONV_WEIGHT_KEY}': tensor("
    idx = state_dict_str.find(marker)
    end_idx = state_dict_str.find("), '", idx + len(marker))
    if end_idx == -1: end_idx = state_dict_str.find(")}", idx + len(marker))
    conv_w = parse_tensor_nd(state_dict_str[idx:end_idx+1]).reshape(C, 3)
    print(f"  Conv weight shape: {conv_w.shape}, range [{conv_w.min()}, {conv_w.max()}]")

    # BN parameters
    bn_params = {}
    for key_short, key_full in BN_KEYS.items():
        marker = f"'{key_full}': tensor("
        idx = state_dict_str.find(marker)
        end_idx = state_dict_str.find("), '", idx + len(marker))
        if end_idx == -1: end_idx = state_dict_str.find(")}", idx + len(marker))
        bn_params[key_short] = parse_tensor_1d(state_dict_str[idx:end_idx+1])

    # Scales
    scales = {}
    all_keys = [CONV_WEIGHT_KEY] + list(BN_KEYS.values())
    for key in all_keys:
        m = re.search(rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)", quant_info_str)
        scales[key] = int(m.group(1)) if m else 1
        if not m: print(f"  WARNING: scale not found for {key}")

    return conv_w, bn_params, scales


def fuse_bn(bn_params, scales):
    print("\nFusing BN parameters...")
    eps = 1e-5
    gamma_f = bn_params['weight'].astype(np.float64) / scales[BN_KEYS['weight']]
    beta_f  = bn_params['bias'].astype(np.float64) / scales[BN_KEYS['bias']]
    mean_f  = bn_params['running_mean'].astype(np.float64) / scales[BN_KEYS['running_mean']]
    var_f   = bn_params['running_var'].astype(np.float64) / scales[BN_KEYS['running_var']]

    inv_std = 1.0 / np.sqrt(var_f + eps)
    fused_scale_f = gamma_f * inv_std
    fused_bias_f  = beta_f - gamma_f * mean_f * inv_std

    BN_MIN = -(1 << (BN_WIDTH - 1))
    BN_MAX = (1 << (BN_WIDTH - 1)) - 1
    fused_scale_q = np.clip(np.round(fused_scale_f * (1 << BN_FRAC_BITS)).astype(np.int64), BN_MIN, BN_MAX)
    fused_bias_q  = np.clip(np.round(fused_bias_f * (1 << BN_FRAC_BITS)).astype(np.int64), BN_MIN, BN_MAX)

    for ch in range(C):
        print(f"  ch{ch}: scale={fused_scale_q[ch]:>6d}, bias={fused_bias_q[ch]:>6d}")
    return fused_scale_q, fused_bias_q


def generate_sigmoid_lut():
    """Generate 256-entry sigmoid LUT.
    Index i (0..255) maps to signed input x_float = (i - 128) / 32.0
    Output = round(sigmoid(x_float) * 256), clamped to [0, 255]
    """
    print("\nGenerating sigmoid LUT...")
    lut = np.zeros(256, dtype=np.int64)
    for i in range(256):
        x_float = (i - 128) / 32.0
        sig = 1.0 / (1.0 + np.exp(-x_float))
        lut[i] = int(np.clip(np.round(sig * 256), 0, 255))
    print(f"  LUT[0]={lut[0]}, LUT[128]={lut[128]}, LUT[255]={lut[255]}")
    return lut


def sigmoid_hw(x_24bit, lut):
    """Hardware sigmoid: take top bits of x to index LUT."""
    # x is signed 24-bit. Map to LUT index:
    # index = clamp((x >>> 16) + 128, 0, 255)
    x_shifted = asr(x_24bit, 16)  # arithmetic right shift, gives -128..127 range approx
    idx = int(np.clip(x_shifted + 128, 0, 255))
    return int(lut[idx])


def silu_hw(x_24bit, lut):
    """Hardware SiLU: x * sigmoid_LUT(x) >>> 8"""
    sig_val = sigmoid_hw(x_24bit, lut)  # 0..255 (unsigned 8-bit)
    # x is signed 24-bit, sig_val is unsigned 8-bit
    # product = x * sig_val (signed 32-bit)
    product = int(x_24bit) * sig_val
    # Right shift 8 to get result in same scale as x
    result = asr(product, 8)
    return result


def generate_files(conv_w, fused_scale_q, fused_bias_q, sigmoid_lut):
    print("\nGenerating files...")

    # Weight ROM
    weights_flat = conv_w.flatten()
    rom_depth = 1
    while rom_depth < len(weights_flat): rom_depth *= 2
    padded = np.zeros(rom_depth, dtype=np.int64)
    padded[:len(weights_flat)] = weights_flat
    write_coe(os.path.join(script_dir, "dw1d_weights.coe"), padded, width=WEIGHT_WIDTH)

    # BN scale/bias
    rom_depth = 1
    while rom_depth < C: rom_depth *= 2
    sc_pad = np.zeros(rom_depth, dtype=np.int64); sc_pad[:C] = fused_scale_q
    bi_pad = np.zeros(rom_depth, dtype=np.int64); bi_pad[:C] = fused_bias_q
    write_coe(os.path.join(script_dir, "dw1d_bn_scale.coe"), sc_pad, width=BN_WIDTH)
    write_coe(os.path.join(script_dir, "dw1d_bn_bias.coe"), bi_pad, width=BN_WIDTH)

    # Sigmoid LUT
    write_coe(os.path.join(script_dir, "sigmoid_lut.coe"), sigmoid_lut, width=8)


def generate_test_vectors(conv_w, fused_scale_q, fused_bias_q, sigmoid_lut):
    print("\nGenerating test vectors...")

    SAT_MAX = (1 << (DATA_WIDTH - 1)) - 1
    SAT_MIN = -(1 << (DATA_WIDTH - 1))

    # Random input [C, W], signed 24-bit
    input_data = np.random.randint(-50000, 50001, size=(C, W)).astype(np.int64)
    input_data = np.clip(input_data, SAT_MIN, SAT_MAX)

    # Write input: for col: for ch
    input_flat = []
    for w in range(W):
        for ch in range(C):
            input_flat.append(input_data[ch, w])
    write_hex(os.path.join(script_dir, "dw1d_test_input.hex"), input_flat, 32)

    # Compute reference: DW Conv1d(1,3) + BN + SiLU
    output = np.zeros((C, W), dtype=np.int64)

    for ch in range(C):
        w_ch = conv_w[ch]  # [3] weights
        for col in range(W):
            # 3-tap conv with dilation
            acc = np.int64(0)
            for tap in range(3):
                in_col = col + (tap - 1) * DILATION
                if 0 <= in_col < W:
                    pix = to_signed(int(input_data[ch, in_col]), DATA_WIDTH)
                    wt = to_signed(int(w_ch[tap]), WEIGHT_WIDTH)
                    acc += np.int64(pix) * np.int64(wt)

            # BN
            sc = int(fused_scale_q[ch])
            bi = int(fused_bias_q[ch])
            bn_prod = int(acc) * sc
            bn_shifted = asr(bn_prod, BN_FRAC_BITS)
            bn_out = bn_shifted + bi

            # Clamp BN output to 24-bit signed for SiLU input
            if bn_out > SAT_MAX: bn_out = SAT_MAX
            elif bn_out < SAT_MIN: bn_out = SAT_MIN

            # SiLU
            silu_out = silu_hw(bn_out, sigmoid_lut)

            # Clamp to 24-bit signed
            if silu_out > SAT_MAX: silu_out = SAT_MAX
            elif silu_out < SAT_MIN: silu_out = SAT_MIN

            output[ch, col] = silu_out

    # Write output: for col: for ch
    output_flat = []
    for w in range(W):
        for ch in range(C):
            output_flat.append(output[ch, w])
    write_hex(os.path.join(script_dir, "dw1d_test_expected.hex"), output_flat, DATA_WIDTH)

    print(f"  Input:  [{C}, {W}] = {len(input_flat)} values")
    print(f"  Output: [{C}, {W}] = {len(output_flat)} values")
    print(f"  Output range: [{output.min()}, {output.max()}]")


def main():
    conv_w, bn_params, scales = load_params()
    fused_scale_q, fused_bias_q = fuse_bn(bn_params, scales)
    sigmoid_lut = generate_sigmoid_lut()
    generate_files(conv_w, fused_scale_q, fused_bias_q, sigmoid_lut)
    generate_test_vectors(conv_w, fused_scale_q, fused_bias_q, sigmoid_lut)
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
