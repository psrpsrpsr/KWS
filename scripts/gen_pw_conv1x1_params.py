"""
gen_pw_conv1x1_params.py
Extract pointwise conv1x1 (f1.1) parameters from quantized model JSON.
Generates weight ROM .coe and test vectors.

Stage0.Block0: Conv1x1(8, 8) -- NO BN, NO activation
This conv is in f1 path: after dw_conv1d_1x3_silu, before residual_add.
Input dim: (C=8, H=1, W=101)
"""

import json
import re
import numpy as np
import os

C_IN  = 8
C_OUT = 8
DATA_WIDTH = 24
WEIGHT_WIDTH = 8
INPUT_W = 101
INPUT_H = 1
TOTAL_PIXELS = INPUT_H * INPUT_W  # 101

CONV_WEIGHT_KEY = 'BCBlocks.0.0.f1.1.weight'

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

    for item in params:
        if item['name'] == 'quantized_state_dict':
            state_dict_str = item['value']

    marker = f"'{CONV_WEIGHT_KEY}': tensor("
    idx = state_dict_str.find(marker)
    end = state_dict_str.find("), '", idx + len(marker))
    if end == -1:
        end = state_dict_str.find(")}", idx + len(marker))
    text = state_dict_str[idx:end + 1]
    conv_w_raw = parse_tensor_nd(text)
    # raw contains shape prefix [C_OUT, C_IN, 1, 1], then actual weights
    # For [8,8,1,1], first 4 numbers might be dims; actual data is 64 values
    # Let's check: if len > C_OUT*C_IN, strip leading shape info
    expected = C_OUT * C_IN
    if len(conv_w_raw) > expected:
        conv_w_raw = conv_w_raw[-expected:]
    conv_w = conv_w_raw.reshape(C_OUT, C_IN)
    print(f"  Conv weight shape: {conv_w.shape}")
    print(f"  Range: [{conv_w.min()}, {conv_w.max()}]")
    for co in range(C_OUT):
        print(f"    ch{co}: {conv_w[co].tolist()}")

    return conv_w


def generate_files(conv_w):
    print("\nGenerating weight ROM files...")

    NUM_ROUNDS = C_OUT // 2
    # Layout matches conv1x1_serial addressing:
    # [round0_even_cin0..cin_last, round0_odd_cin0..cin_last, ...]
    weights_flat = []
    for r in range(NUM_ROUNDS):
        ch_e = r * 2
        ch_o = r * 2 + 1
        for ci in range(C_IN):
            weights_flat.append(conv_w[ch_e, ci])
        for ci in range(C_IN):
            weights_flat.append(conv_w[ch_o, ci])

    rom_depth = 1
    while rom_depth < len(weights_flat):
        rom_depth *= 2

    padded = np.zeros(rom_depth, dtype=np.int64)
    padded[:len(weights_flat)] = weights_flat
    print(f"  Weight count: {len(weights_flat)}, ROM depth: {rom_depth}")

    write_coe(os.path.join(script_dir, "pw_conv1x1_weights.coe"), padded, radix=16, width=WEIGHT_WIDTH)

    return conv_w


def generate_test_vectors(conv_w):
    print("\nGenerating test vectors...")

    INPUT_MIN = -(1 << (DATA_WIDTH - 1))
    INPUT_MAX = (1 << (DATA_WIDTH - 1)) - 1

    input_data = np.random.randint(-100000, 100001, size=(C_IN, INPUT_H, INPUT_W)).astype(np.int64)
    input_data = np.clip(input_data, INPUT_MIN, INPUT_MAX)

    # Input: channel-serial: for w in W: for h in H: for ci in C_IN
    input_flat = []
    for w in range(INPUT_W):
        for h in range(INPUT_H):
            for ci in range(C_IN):
                input_flat.append(input_data[ci, h, w])
    write_hex(os.path.join(script_dir, "pw_conv1x1_test_input.hex"), input_flat, 32)

    # Compute reference: pure conv1x1 (no BN, no ReLU)
    output = np.zeros((C_OUT, INPUT_H, INPUT_W), dtype=np.int64)

    for co in range(C_OUT):
        for h in range(INPUT_H):
            for w in range(INPUT_W):
                acc = np.int64(0)
                for ci in range(C_IN):
                    pix = to_signed(int(input_data[ci, h, w]), DATA_WIDTH)
                    wt  = to_signed(int(conv_w[co, ci]), WEIGHT_WIDTH)
                    acc += np.int64(pix) * np.int64(wt)

                # BN_ENABLE=0 path in conv1x1_serial:
                # bn_in = acc
                # bn_mult: acc * 256 (scale=256=1.0 in Q8)
                # bn_scaled = (acc * 256) >>> 8 = acc
                # bn_sum = acc + 0 (bias=0)
                # result = signed saturate to 24-bit (no ReLU)
                bn_prod = int(acc) * 256
                shifted = bn_prod >> 8
                result = shifted

                SAT_POS = (1 << (DATA_WIDTH - 1)) - 1
                SAT_NEG = -(1 << (DATA_WIDTH - 1))
                if result > SAT_POS:
                    result = SAT_POS
                elif result < SAT_NEG:
                    result = SAT_NEG

                output[co, h, w] = result

    # Output: channel-serial: for w: for h: for co
    output_flat = []
    for w in range(INPUT_W):
        for h in range(INPUT_H):
            for co in range(C_OUT):
                output_flat.append(output[co, h, w])

    write_hex(os.path.join(script_dir, "pw_conv1x1_test_expected.hex"), output_flat, DATA_WIDTH)

    print(f"  Input:  [{C_IN}, {INPUT_H}, {INPUT_W}] = {len(input_flat)} values")
    print(f"  Output: [{C_OUT}, {INPUT_H}, {INPUT_W}] = {len(output_flat)} values")
    nz = np.count_nonzero(output)
    print(f"  Non-zero: {nz}/{output.size} ({nz/output.size*100:.1f}%)")

    # Print first few for verification
    print("\n  First 8 output values:")
    for i in range(8):
        print(f"    [{i}] = {output_flat[i]} ({to_hex(output_flat[i], DATA_WIDTH)})")


def main():
    conv_w = load_params()
    generate_files(conv_w)
    generate_test_vectors(conv_w)
    print("\n=== Done ===")


if __name__ == "__main__":
    main()
