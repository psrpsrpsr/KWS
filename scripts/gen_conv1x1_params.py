"""
gen_conv1x1_params.py
Extract conv1x1 (transition block) parameters from quantized model JSON.
Generates weight ROM .coe, BN scale/bias .coe/.hex, and test vectors.

Stage0.Block0 transition: Conv1x1(16, 8) + BN + ReLU
"""

import json
import re
import numpy as np
import os

# Configuration for Stage0.Block0 transition
C_IN  = 16
C_OUT = 8
DATA_WIDTH = 24
WEIGHT_WIDTH = 8
BN_WIDTH = 16
BN_FRAC_BITS = 8

INPUT_H = 20
INPUT_W = 101
TOTAL_PIXELS = INPUT_H * INPUT_W  # 2020

# Layer keys in the model JSON (BCBlocks.stage.block.f2.0=transition)
# Stage0.Block0: f2.0.block.0 = Conv1x1, f2.0.block.1 = BN
CONV_WEIGHT_KEY = 'BCBlocks.0.0.f2.0.block.0.weight'
BN_KEYS = {
    'weight':       'BCBlocks.0.0.f2.0.block.1.weight',
    'bias':         'BCBlocks.0.0.f2.0.block.1.bias',
    'running_mean': 'BCBlocks.0.0.f2.0.block.1.running_mean',
    'running_var':  'BCBlocks.0.0.f2.0.block.1.running_var',
}

JSON_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
    "manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json")

np.random.seed(42)

script_dir = os.path.dirname(os.path.abspath(__file__))


def to_hex(val, width):
    mask = (1 << width) - 1
    hex_chars = (width + 3) // 4
    return format(int(val) & mask, '0{}x'.format(hex_chars))


def to_signed(val, width):
    mask = (1 << width) - 1
    val = int(val) & mask
    if val >= (1 << (width - 1)):
        val -= (1 << width)
    return val


def asr(val, shift):
    return int(val) >> shift


def write_hex(filepath, data_flat, width):
    with open(filepath, 'w') as f:
        for val in data_flat:
            f.write(to_hex(val, width) + '\n')
    print(f"  {os.path.basename(filepath):45s}: {len(data_flat)} entries, {width}-bit")


def write_coe(filepath, data_flat, radix=16, width=8):
    with open(filepath, 'w') as f:
        f.write(f"memory_initialization_radix={radix};\n")
        f.write("memory_initialization_vector=\n")
        for i, val in enumerate(data_flat):
            hex_str = to_hex(val, width)
            if i < len(data_flat) - 1:
                f.write(f"{hex_str},\n")
            else:
                f.write(f"{hex_str};\n")
    print(f"  {os.path.basename(filepath):45s}: {len(data_flat)} entries, {width}-bit")


def parse_tensor_1d(text):
    m = re.search(r'tensor\(\[(.*?)\]', text, re.DOTALL)
    if not m:
        raise ValueError(f"Cannot parse 1D tensor")
    nums = re.findall(r'-?\d+', m.group(1))
    return np.array([int(x) for x in nums], dtype=np.int64)


def parse_tensor_nd(text):
    m = re.search(r'tensor\((.*?)(?:\], dtype|\]\))', text, re.DOTALL)
    if not m:
        raise ValueError(f"Cannot parse tensor from: {text[:200]}")
    nums = re.findall(r'-?\d+', m.group(1))
    return np.array([int(x) for x in nums], dtype=np.int64)


def load_params():
    print("Loading parameters from JSON...")
    with open(JSON_PATH, 'r') as f:
        d = json.load(f)

    params = d['parameters']
    state_dict_str = None
    quant_info_str = None

    for item in params:
        if item['name'] == 'quantized_state_dict':
            state_dict_str = item['value']
        elif item['name'] == 'quantization_info':
            quant_info_str = item['value']

    # Parse conv weights [C_OUT, C_IN, 1, 1]
    marker = f"'{CONV_WEIGHT_KEY}': tensor("
    idx = state_dict_str.find(marker)
    end = state_dict_str.find("), '", idx + len(marker))
    if end == -1:
        end = state_dict_str.find(")}", idx + len(marker))
    text = state_dict_str[idx:end + 1]
    conv_w = parse_tensor_nd(text)
    conv_w = conv_w.reshape(C_OUT, C_IN)
    print(f"  Conv weight shape: {conv_w.shape}, range [{conv_w.min()}, {conv_w.max()}]")

    # Parse BN parameters
    bn_params = {}
    for key_short, key_full in BN_KEYS.items():
        marker = f"'{key_full}': tensor("
        idx = state_dict_str.find(marker)
        end = state_dict_str.find("), '", idx + len(marker))
        if end == -1:
            end = state_dict_str.find(")}", idx + len(marker))
        text = state_dict_str[idx:end + 1]
        bn_params[key_short] = parse_tensor_1d(text)
        print(f"  {key_full}: {bn_params[key_short].tolist()}")

    # Parse scales
    scales = {}
    all_keys = [CONV_WEIGHT_KEY] + list(BN_KEYS.values())
    for key in all_keys:
        pattern = rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)"
        m = re.search(pattern, quant_info_str)
        if m:
            scales[key] = int(m.group(1))
        else:
            print(f"  WARNING: scale not found for {key}, using 1")
            scales[key] = 1

    return conv_w, bn_params, scales


def fuse_bn(bn_params, scales):
    eps = 1e-5
    gamma_q = bn_params['weight']
    beta_q  = bn_params['bias']
    mean_q  = bn_params['running_mean']
    var_q   = bn_params['running_var']

    gamma_f = gamma_q.astype(np.float64) / scales[BN_KEYS['weight']]
    beta_f  = beta_q.astype(np.float64) / scales[BN_KEYS['bias']]
    mean_f  = mean_q.astype(np.float64) / scales[BN_KEYS['running_mean']]
    var_f   = var_q.astype(np.float64) / scales[BN_KEYS['running_var']]

    inv_std = 1.0 / np.sqrt(var_f + eps)
    fused_scale_f = gamma_f * inv_std
    fused_bias_f  = beta_f - gamma_f * mean_f * inv_std

    BN_MIN = -(1 << (BN_WIDTH - 1))
    BN_MAX = (1 << (BN_WIDTH - 1)) - 1
    fused_scale_q = np.clip(np.round(fused_scale_f * (1 << BN_FRAC_BITS)).astype(np.int64), BN_MIN, BN_MAX)
    fused_bias_q  = np.clip(np.round(fused_bias_f * (1 << BN_FRAC_BITS)).astype(np.int64), BN_MIN, BN_MAX)

    print("  Fused BN parameters (Q8, 16-bit):")
    for co in range(C_OUT):
        print(f"    ch{co:2d}: scale={fused_scale_q[co]:>6d}, bias={fused_bias_q[co]:>6d}")

    return fused_scale_q, fused_bias_q


def generate_files(conv_w, fused_scale_q, fused_bias_q):
    print("\nGenerating files...")

    # Weight ROM: layout [round0_even_ch_cin0..cin_last, round0_odd_ch_cin0..cin_last, ...]
    # round r: even_ch = r*2, odd_ch = r*2+1
    weights_flat = []
    for r in range(NUM_ROUNDS := C_OUT // 2):
        ch_e = r * 2
        ch_o = r * 2 + 1
        for ci in range(C_IN):
            weights_flat.append(conv_w[ch_e, ci])
        for ci in range(C_IN):
            weights_flat.append(conv_w[ch_o, ci])

    # Pad to power of 2
    rom_depth = 1
    while rom_depth < len(weights_flat):
        rom_depth *= 2
    padded = np.zeros(rom_depth, dtype=np.int64)
    padded[:len(weights_flat)] = weights_flat

    write_coe(os.path.join(script_dir, "conv1x1_weights.coe"), padded, radix=16, width=WEIGHT_WIDTH)

    # BN scale/bias
    write_coe(os.path.join(script_dir, "conv1x1_bn_scale.coe"), fused_scale_q, radix=16, width=BN_WIDTH)
    write_coe(os.path.join(script_dir, "conv1x1_bn_bias.coe"), fused_bias_q, radix=16, width=BN_WIDTH)
    write_hex(os.path.join(script_dir, "conv1x1_bn_scale.hex"), fused_scale_q, BN_WIDTH)
    write_hex(os.path.join(script_dir, "conv1x1_bn_bias.hex"), fused_bias_q, BN_WIDTH)

    return conv_w


def generate_test_vectors(conv_w, fused_scale_q, fused_bias_q):
    print("\nGenerating test vectors...")

    INPUT_MIN = -(1 << (DATA_WIDTH - 1))
    INPUT_MAX = (1 << (DATA_WIDTH - 1)) - 1
    SAT_MAX = (1 << (DATA_WIDTH - 1)) - 1

    # Random input [C_IN, H, W]
    input_data = np.random.randint(-100000, 100001, size=(C_IN, INPUT_H, INPUT_W)).astype(np.int64)
    input_data = np.clip(input_data, INPUT_MIN, INPUT_MAX)

    # Write input: channel-serial order: for w: for h: for ci
    input_flat = []
    for w in range(INPUT_W):
        for h in range(INPUT_H):
            for ci in range(C_IN):
                input_flat.append(input_data[ci, h, w])
    write_hex(os.path.join(script_dir, "conv1x1_test_input.hex"), input_flat, 32)

    # Compute reference output
    output = np.zeros((C_OUT, INPUT_H, INPUT_W), dtype=np.int64)

    for co in range(C_OUT):
        for h in range(INPUT_H):
            for w in range(INPUT_W):
                acc = np.int64(0)
                for ci in range(C_IN):
                    pix = to_signed(int(input_data[ci, h, w]), DATA_WIDTH)
                    wt = to_signed(int(conv_w[co, ci]), WEIGHT_WIDTH)
                    acc += np.int64(pix) * np.int64(wt)

                bn_prod = int(acc) * int(fused_scale_q[co])
                shifted = asr(bn_prod, BN_FRAC_BITS)
                biased = shifted + int(fused_bias_q[co])

                if biased < 0:
                    output[co, h, w] = 0
                elif biased > SAT_MAX:
                    output[co, h, w] = SAT_MAX
                else:
                    output[co, h, w] = biased

    # Write output: channel-serial: for w: for h: for co
    output_flat = []
    for w in range(INPUT_W):
        for h in range(INPUT_H):
            for co in range(C_OUT):
                output_flat.append(output[co, h, w])

    write_hex(os.path.join(script_dir, "conv1x1_test_expected.hex"), output_flat, DATA_WIDTH)

    print(f"  Input:  [{C_IN}, {INPUT_H}, {INPUT_W}] = {len(input_flat)} values")
    print(f"  Output: [{C_OUT}, {INPUT_H}, {INPUT_W}] = {len(output_flat)} values")
    nz = np.count_nonzero(output)
    print(f"  Non-zero: {nz}/{output.size} ({nz/output.size*100:.1f}%)")


def main():
    conv_w, bn_params, scales = load_params()
    fused_scale_q, fused_bias_q = fuse_bn(bn_params, scales)
    generate_files(conv_w, fused_scale_q, fused_bias_q)
    generate_test_vectors(conv_w, fused_scale_q, fused_bias_q)
    print("\n=== Done ===")


if __name__ == "__main__":
    main()
