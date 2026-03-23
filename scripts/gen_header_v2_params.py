"""
gen_header_v2_params.py
Generate weight/BN/test-vector files for header_conv2d_v2 (parallelism=2).

Architecture:
  - 2 output channels computed in parallel per round, 8 rounds for 16 channels
  - Each round: 13 cycles (kernel positions 0..24, 2 per cycle, last cycle only 1)
  - Weight ROM A: stores weights for even channels (ch0,2,4,...,14)
  - Weight ROM B: stores weights for odd  channels (ch1,3,5,...,15)
  - ROM layout per channel: 25 entries (5x5 kernel), 8 channels -> 200 entries each
  - BN scale/bias: 16 entries each, stored as .coe for distributed ROM

Output files:
  header_v2_weight_rom_a.coe  - 208 x 8-bit (200 weights + 8 padding, even channels)
  header_v2_weight_rom_b.coe  - 208 x 8-bit (200 weights + 8 padding, odd channels)
  header_v2_bn_scale.coe      - 16 x 16-bit fused BN scale
  header_v2_bn_bias.coe       - 16 x 16-bit fused BN bias
  header_v2_test_input.hex    - 4040 x 32-bit input (col-major)
  header_v2_test_expected.hex - 32320 x 24-bit expected output
"""

import json
import re
import numpy as np
import os

INPUT_H       = 40
INPUT_W       = 101
OUTPUT_H      = 20
OUTPUT_W      = 101
C_OUT         = 16
KERNEL_H      = 5
KERNEL_W      = 5
K_TOTAL       = KERNEL_H * KERNEL_W  # 25
STRIDE_H      = 2
STRIDE_W      = 1
PAD           = 2

DATA_WIDTH    = 24
INPUT_WIDTH   = 21
STORE_WIDTH   = 32
WEIGHT_WIDTH  = 8
BN_WIDTH      = 16
BN_FRAC_BITS  = 8

INPUT_MIN     = -50000
INPUT_MAX     = 50000
OUTPUT_MAX    = (1 << (DATA_WIDTH - 1)) - 1
BN_MIN        = -(1 << (BN_WIDTH - 1))
BN_MAX        = (1 << (BN_WIDTH - 1)) - 1

JSON_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
    "manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json")

np.random.seed(42)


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
        raise ValueError(f"Cannot parse 1D tensor from: {text[:200]}")
    nums = re.findall(r'-?\d+', m.group(1))
    return np.array([int(x) for x in nums], dtype=np.int64)


def parse_tensor_4d(text, shape):
    m = re.search(r'tensor\((.*?)\], dtype', text, re.DOTALL)
    if not m:
        raise ValueError(f"Cannot parse 4D tensor from: {text[:200]}")
    nums = re.findall(r'-?\d+', m.group(1))
    arr = np.array([int(x) for x in nums], dtype=np.int64)
    return arr.reshape(shape)


def load_header_params():
    print("=" * 65)
    print(" Loading Header parameters from JSON")
    print("=" * 65)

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

    scales = {}
    for key in ['cnn_head.0.weight', 'cnn_head.1.weight', 'cnn_head.1.bias',
                'cnn_head.1.running_mean', 'cnn_head.1.running_var']:
        pattern = rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)"
        m = re.search(pattern, quant_info_str)
        if m:
            scales[key] = int(m.group(1))
            print(f"  {key:30s} scale = {scales[key]}")
        else:
            raise ValueError(f"Cannot find scale for {key}")

    idx = state_dict_str.find("'cnn_head.0.weight': tensor(")
    end_idx = state_dict_str.find("'cnn_head.1.weight': tensor(")
    conv_text = state_dict_str[idx:end_idx]
    conv_w = parse_tensor_4d(conv_text, (C_OUT, 1, KERNEL_H, KERNEL_W))
    print(f"\n  Conv weight shape: {conv_w.shape}, range [{conv_w.min()}, {conv_w.max()}]")

    bn_params = {}
    for key in ['cnn_head.1.weight', 'cnn_head.1.bias',
                'cnn_head.1.running_mean', 'cnn_head.1.running_var']:
        marker = f"'{key}': tensor("
        idx = state_dict_str.find(marker)
        end = state_dict_str.find("), '", idx + len(marker))
        if end == -1:
            end = state_dict_str.find(")}", idx + len(marker))
        text = state_dict_str[idx:end + 1]
        bn_params[key] = parse_tensor_1d(text)
        print(f"  {key:30s}: {bn_params[key].tolist()}")

    return conv_w, scales, bn_params


def fuse_bn(conv_w_scale, bn_params, scales):
    print("\n" + "=" * 65)
    print(" Fusing BatchNorm parameters")
    print("=" * 65)

    eps = 1e-5
    gamma_q = bn_params['cnn_head.1.weight']
    beta_q  = bn_params['cnn_head.1.bias']
    mean_q  = bn_params['cnn_head.1.running_mean']
    var_q   = bn_params['cnn_head.1.running_var']

    gamma_s = scales['cnn_head.1.weight']
    beta_s  = scales['cnn_head.1.bias']
    mean_s  = scales['cnn_head.1.running_mean']
    var_s   = scales['cnn_head.1.running_var']

    gamma_f = gamma_q.astype(np.float64) / gamma_s
    beta_f  = beta_q.astype(np.float64) / beta_s
    mean_f  = mean_q.astype(np.float64) / mean_s
    var_f   = var_q.astype(np.float64) / var_s

    inv_std = 1.0 / np.sqrt(var_f + eps)
    fused_scale_f = gamma_f * inv_std
    fused_bias_f  = beta_f - gamma_f * mean_f * inv_std

    fused_scale_q = np.round(fused_scale_f * (1 << BN_FRAC_BITS)).astype(np.int64)
    fused_bias_q  = np.round(fused_bias_f * (1 << BN_FRAC_BITS)).astype(np.int64)

    fused_scale_q = np.clip(fused_scale_q, BN_MIN, BN_MAX)
    fused_bias_q  = np.clip(fused_bias_q, BN_MIN, BN_MAX)

    print("  Quantized fused parameters (Q8, 16-bit):")
    for co in range(C_OUT):
        print(f"    ch{co:2d}: scale={fused_scale_q[co]:>6d} (0x{to_hex(fused_scale_q[co], BN_WIDTH)}), "
              f"bias={fused_bias_q[co]:>6d} (0x{to_hex(fused_bias_q[co], BN_WIDTH)})")

    return fused_scale_q, fused_bias_q


def generate_files(conv_w, fused_scale_q, fused_bias_q):
    print("\n" + "=" * 65)
    print(" Generating v2 weight / BN / test files")
    print("=" * 65)

    out_dir = os.path.dirname(os.path.abspath(__file__))

    weights_flat = conv_w.reshape(C_OUT, K_TOTAL)  # [16, 25]

    # Weight ROM A: even channels (0,2,4,6,8,10,12,14) -> 8 * 25 = 200 entries
    # Weight ROM B: odd  channels (1,3,5,7,9,11,13,15) -> 8 * 25 = 200 entries
    # ROM address = round * 25 + k_idx, round = 0..7
    rom_a = []
    rom_b = []
    for rnd in range(8):
        ch_a = rnd * 2      # even channel
        ch_b = rnd * 2 + 1  # odd channel
        for k in range(K_TOTAL):
            rom_a.append(weights_flat[ch_a, k])
            rom_b.append(weights_flat[ch_b, k])

    assert len(rom_a) == 200
    assert len(rom_b) == 200

    # Pad to 208 (next multiple of 16)
    rom_a_padded = np.zeros(208, dtype=np.int64)
    rom_a_padded[:200] = rom_a
    rom_b_padded = np.zeros(208, dtype=np.int64)
    rom_b_padded[:200] = rom_b

    write_coe(os.path.join(out_dir, "header_v2_weight_rom_a.coe"),
              rom_a_padded, radix=16, width=WEIGHT_WIDTH)
    write_coe(os.path.join(out_dir, "header_v2_weight_rom_b.coe"),
              rom_b_padded, radix=16, width=WEIGHT_WIDTH)

    # BN scale/bias as .coe (16 entries, 16-bit)
    write_coe(os.path.join(out_dir, "header_v2_bn_scale.coe"),
              fused_scale_q, radix=16, width=BN_WIDTH)
    write_coe(os.path.join(out_dir, "header_v2_bn_bias.coe"),
              fused_bias_q, radix=16, width=BN_WIDTH)

    # Also write hex for testbench $readmemh
    write_hex(os.path.join(out_dir, "header_v2_bn_scale.hex"),
              fused_scale_q, BN_WIDTH)
    write_hex(os.path.join(out_dir, "header_v2_bn_bias.hex"),
              fused_bias_q, BN_WIDTH)

    return weights_flat


def generate_test_vectors(weights_flat, fused_scale_q, fused_bias_q):
    print("\n" + "=" * 65)
    print(" Generating test vectors")
    print("=" * 65)

    out_dir = os.path.dirname(os.path.abspath(__file__))

    input_data = np.random.randint(INPUT_MIN, INPUT_MAX + 1,
                                   size=(INPUT_H, INPUT_W)).astype(np.int64)
    print(f"  Input shape: [{INPUT_H}, {INPUT_W}]")
    print(f"  Input range: [{input_data.min()}, {input_data.max()}]")

    # Column-major: for w in 0..100: for h in 0..39 -> 4040 entries
    input_flat = []
    for w in range(INPUT_W):
        for h in range(INPUT_H):
            input_flat.append(input_data[h, w])
    assert len(input_flat) == INPUT_H * INPUT_W

    write_hex(os.path.join(out_dir, "header_v2_test_input.hex"),
              input_flat, STORE_WIDTH)

    # Reference output: Conv2d(1, 16, 5, stride=(2,1), pad=2) + fused BN + ReLU
    output = np.zeros((C_OUT, OUTPUT_H, OUTPUT_W), dtype=np.int64)
    sat_max = OUTPUT_MAX

    for co in range(C_OUT):
        w_ch = weights_flat[co]
        for oh in range(OUTPUT_H):
            for ow in range(OUTPUT_W):
                acc = np.int64(0)
                for kh in range(KERNEL_H):
                    for kw in range(KERNEL_W):
                        ih = oh * STRIDE_H + kh - PAD
                        iw = ow * STRIDE_W + kw - PAD
                        if 0 <= ih < INPUT_H and 0 <= iw < INPUT_W:
                            pix = int(input_data[ih, iw]) & ((1 << INPUT_WIDTH) - 1)
                            if pix >= (1 << (INPUT_WIDTH - 1)):
                                pix -= (1 << INPUT_WIDTH)
                            acc += np.int64(pix) * np.int64(w_ch[kh * KERNEL_W + kw])

                bn_prod = int(acc) * int(fused_scale_q[co])
                shifted = asr(bn_prod, BN_FRAC_BITS)
                biased = shifted + int(fused_bias_q[co])

                if biased < 0:
                    output[co][oh][ow] = 0
                elif biased > sat_max:
                    output[co][oh][ow] = sat_max
                else:
                    output[co][oh][ow] = biased

    print(f"  Output shape: [{C_OUT}, {OUTPUT_H}, {OUTPUT_W}]")
    print(f"  Output range: [{output.min()}, {output.max()}]")
    nz = np.count_nonzero(output)
    print(f"  Non-zero: {nz}/{output.size} ({nz/output.size*100:.1f}%)")

    # Output order: for ow: for oh: for co (channel-serial)
    output_flat = []
    for ow in range(OUTPUT_W):
        for oh in range(OUTPUT_H):
            for co in range(C_OUT):
                output_flat.append(output[co][oh][ow])
    assert len(output_flat) == OUTPUT_H * OUTPUT_W * C_OUT

    write_hex(os.path.join(out_dir, "header_v2_test_expected.hex"),
              output_flat, DATA_WIDTH)

    return input_data, output


def main():
    conv_w, scales, bn_params = load_header_params()
    fused_scale_q, fused_bias_q = fuse_bn(
        scales['cnn_head.0.weight'], bn_params, scales)
    weights_flat = generate_files(conv_w, fused_scale_q, fused_bias_q)
    input_data, output = generate_test_vectors(
        weights_flat, fused_scale_q, fused_bias_q)

    print("\n" + "=" * 65)
    print(" Summary (v2, parallelism=2)")
    print("=" * 65)
    print(f"  Weight ROM A (even ch): 8 ch x 25 = 200 entries (8-bit), padded to 208")
    print(f"  Weight ROM B (odd  ch): 8 ch x 25 = 200 entries (8-bit), padded to 208")
    print(f"  BN scale:  {C_OUT} entries (16-bit Q8)")
    print(f"  BN bias:   {C_OUT} entries (16-bit Q8)")
    print(f"  Test input:  [{INPUT_H}, {INPUT_W}] = {INPUT_H*INPUT_W} pixels (32-bit)")
    print(f"  Test output: [{C_OUT}, {OUTPUT_H}, {OUTPUT_W}] = {C_OUT*OUTPUT_H*OUTPUT_W} values (24-bit)")
    print(f"  Output order: for ow: for oh: for co")
    print(f"\n  Estimated cycles: 2020 pixels x 8 rounds x 15 cycles/round = {2020*8*15}")
    print("\n=== Done ===")


if __name__ == "__main__":
    main()
