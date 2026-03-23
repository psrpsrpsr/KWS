"""
gen_header_params.py
Extract Header (cnn_head) parameters from the quantized model JSON,
fuse BatchNorm, and generate weight/BN hex/coe files + test vectors.

Conv2d(1, 16, 5, stride=(2,1), pad=2): weight shape [16, 1, 5, 5]
BN(16): weight, bias, running_mean, running_var

Output files:
  header_conv_weights.hex  - 400 x 8-bit weights (16 ch * 25 weights)
  header_conv_weights.coe  - same, Vivado ROM format (padded to 416)
  header_bn_scale.hex      - 16 x 16-bit fused scale
  header_bn_bias.hex       - 16 x 16-bit fused bias
  test_input.hex           - 4040 x 32-bit input values (col-major)
  test_expected_output.hex - 32320 x 24-bit output values
"""

import json
import re
import numpy as np
import os

# ============================================================================
# Constants (must match Verilog)
# ============================================================================
INPUT_H       = 40
INPUT_W       = 101
OUTPUT_H      = 20
OUTPUT_W      = 101
C_OUT         = 16
KERNEL_H      = 5
KERNEL_W      = 5
STRIDE_H      = 2
STRIDE_W      = 1
PAD           = 2

DATA_WIDTH    = 24       # output width
INPUT_WIDTH   = 21       # input is 21-bit signed
STORE_WIDTH   = 32       # input stored as 32-bit
WEIGHT_WIDTH  = 8
BN_WIDTH      = 16
BN_FRAC_BITS  = 8

INPUT_MIN     = -50000
INPUT_MAX     = 50000
OUTPUT_MAX    = (1 << (DATA_WIDTH - 1)) - 1   # 8388607
OUTPUT_MIN    = -(1 << (DATA_WIDTH - 1))       # -8388608
BN_MIN        = -(1 << (BN_WIDTH - 1))
BN_MAX        = (1 << (BN_WIDTH - 1)) - 1

JSON_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
    "manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json")

np.random.seed(42)


# ============================================================================
# Utility functions
# ============================================================================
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
    """Arithmetic right shift (matches Verilog >>>)."""
    return int(val) >> shift


def write_hex(filepath, data_flat, width):
    with open(filepath, 'w') as f:
        for val in data_flat:
            f.write(to_hex(val, width) + '\n')
    print(f"  {os.path.basename(filepath):40s}: {len(data_flat)} entries, {width}-bit")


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
    print(f"  {os.path.basename(filepath):40s}: {len(data_flat)} entries, {width}-bit")


def parse_tensor_1d(text):
    """Parse a 1D tensor string like 'tensor([ 51, 82, ...], dtype=torch.int8)'."""
    m = re.search(r'tensor\(\[(.*?)\]', text, re.DOTALL)
    if not m:
        raise ValueError(f"Cannot parse 1D tensor from: {text[:200]}")
    nums = re.findall(r'-?\d+', m.group(1))
    return np.array([int(x) for x in nums], dtype=np.int64)


def parse_tensor_4d(text, shape):
    """Parse a 4D tensor string, extracting all integers."""
    m = re.search(r'tensor\((.*?)\], dtype', text, re.DOTALL)
    if not m:
        raise ValueError(f"Cannot parse 4D tensor from: {text[:200]}")
    nums = re.findall(r'-?\d+', m.group(1))
    arr = np.array([int(x) for x in nums], dtype=np.int64)
    return arr.reshape(shape)


# ============================================================================
# Extract parameters from JSON
# ============================================================================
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

    # --- Parse quantization scales ---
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

    # --- Parse conv weights [16, 1, 5, 5] ---
    idx = state_dict_str.find("'cnn_head.0.weight': tensor(")
    end_idx = state_dict_str.find("'cnn_head.1.weight': tensor(")
    conv_text = state_dict_str[idx:end_idx]
    conv_w = parse_tensor_4d(conv_text, (C_OUT, 1, KERNEL_H, KERNEL_W))
    print(f"\n  Conv weight shape: {conv_w.shape}, range [{conv_w.min()}, {conv_w.max()}]")

    # --- Parse BN parameters (1D, length 16 each) ---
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


# ============================================================================
# Fuse BatchNorm
# ============================================================================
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

    print("\n  Float BN parameters:")
    for co in range(C_OUT):
        print(f"    ch{co:2d}: gamma={gamma_f[co]:+.6f}, beta={beta_f[co]:+.6f}, "
              f"mean={mean_f[co]:+.6f}, var={var_f[co]:+.6f}")

    inv_std = 1.0 / np.sqrt(var_f + eps)
    fused_scale_f = gamma_f * inv_std
    fused_bias_f  = beta_f - gamma_f * mean_f * inv_std

    print("\n  Float fused parameters:")
    for co in range(C_OUT):
        print(f"    ch{co:2d}: fused_scale={fused_scale_f[co]:+.6f}, fused_bias={fused_bias_f[co]:+.6f}")

    fused_scale_q = np.round(fused_scale_f * (1 << BN_FRAC_BITS)).astype(np.int64)
    fused_bias_q  = np.round(fused_bias_f * (1 << BN_FRAC_BITS)).astype(np.int64)

    fused_scale_q = np.clip(fused_scale_q, BN_MIN, BN_MAX)
    fused_bias_q  = np.clip(fused_bias_q, BN_MIN, BN_MAX)

    print("\n  Quantized fused parameters (Q8, 16-bit):")
    for co in range(C_OUT):
        print(f"    ch{co:2d}: scale={fused_scale_q[co]:>6d} (0x{to_hex(fused_scale_q[co], BN_WIDTH)}), "
              f"bias={fused_bias_q[co]:>6d} (0x{to_hex(fused_bias_q[co], BN_WIDTH)})")

    return fused_scale_q, fused_bias_q


# ============================================================================
# Generate weight files
# ============================================================================
def generate_weight_files(conv_w, fused_scale_q, fused_bias_q):
    print("\n" + "=" * 65)
    print(" Generating weight / BN files")
    print("=" * 65)

    out_dir = os.path.dirname(os.path.abspath(__file__))

    # Conv weights: [16, 1, 5, 5] -> flatten per channel, row-major
    # ch0: 25 weights, ch1: 25 weights, ... ch15: 25 weights = 400 total
    weights_flat = conv_w.reshape(C_OUT, KERNEL_H * KERNEL_W)  # [16, 25]
    weights_1d = weights_flat.flatten()  # 400 entries

    write_hex(os.path.join(out_dir, "header_conv_weights.hex"),
              weights_1d, WEIGHT_WIDTH)

    # COE file: pad to 416 (next multiple of 16 after 400)
    padded = np.zeros(416, dtype=np.int64)
    padded[:400] = weights_1d
    write_coe(os.path.join(out_dir, "header_conv_weights.coe"),
              padded, radix=16, width=WEIGHT_WIDTH)

    # BN files
    write_hex(os.path.join(out_dir, "header_bn_scale.hex"),
              fused_scale_q, BN_WIDTH)
    write_hex(os.path.join(out_dir, "header_bn_bias.hex"),
              fused_bias_q, BN_WIDTH)

    return weights_flat


# ============================================================================
# Generate test vectors
# ============================================================================
def generate_test_vectors(weights_flat, fused_scale_q, fused_bias_q):
    print("\n" + "=" * 65)
    print(" Generating test vectors")
    print("=" * 65)

    out_dir = os.path.dirname(os.path.abspath(__file__))

    # Random input [INPUT_H, INPUT_W] = [40, 101], 21-bit signed
    input_data = np.random.randint(INPUT_MIN, INPUT_MAX + 1,
                                   size=(INPUT_H, INPUT_W)).astype(np.int64)
    print(f"  Input shape: [{INPUT_H}, {INPUT_W}]")
    print(f"  Input range: [{input_data.min()}, {input_data.max()}]")

    # --- Write test_input.hex ---
    # Column-major: for w in 0..100: for h in 0..39 -> 4040 entries, 32-bit
    input_flat = []
    for w in range(INPUT_W):
        for h in range(INPUT_H):
            input_flat.append(input_data[h, w])
    assert len(input_flat) == INPUT_H * INPUT_W  # 4040

    write_hex(os.path.join(out_dir, "test_input.hex"),
              input_flat, STORE_WIDTH)

    # --- Compute reference output ---
    # Conv2d(1, 16, 5, stride=(2,1), pad=2)
    # Output: [C_OUT, OUTPUT_H, OUTPUT_W] = [16, 20, 101]
    # For each (oh, ow, co):
    #   acc = sum_{kh,kw} input[oh*2+kh-2, ow+kw-2] * weight[co][kh*5+kw]
    #   result = ReLU((acc * fused_scale[co]) >>> 8 + fused_bias[co])
    #   clamp to 24-bit signed

    output = np.zeros((C_OUT, OUTPUT_H, OUTPUT_W), dtype=np.int64)
    sat_max = OUTPUT_MAX

    for co in range(C_OUT):
        w_ch = weights_flat[co]  # 25 weights for this channel
        for oh in range(OUTPUT_H):
            for ow in range(OUTPUT_W):
                acc = np.int64(0)
                for kh in range(KERNEL_H):
                    for kw in range(KERNEL_W):
                        ih = oh * STRIDE_H + kh - PAD
                        iw = ow * STRIDE_W + kw - PAD
                        if 0 <= ih < INPUT_H and 0 <= iw < INPUT_W:
                            # Truncate to IN_WIDTH bits (matching Verilog)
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

    # --- Write test_expected_output.hex ---
    # Order: for ow in 0..100: for oh in 0..19: for co in 0..15
    output_flat = []
    for ow in range(OUTPUT_W):
        for oh in range(OUTPUT_H):
            for co in range(C_OUT):
                output_flat.append(output[co][oh][ow])
    assert len(output_flat) == OUTPUT_H * OUTPUT_W * C_OUT  # 32320

    write_hex(os.path.join(out_dir, "test_expected_output.hex"),
              output_flat, DATA_WIDTH)

    return input_data, output


# ============================================================================
# Print sample computation
# ============================================================================
def print_sample(input_data, weights_flat, fused_scale_q, fused_bias_q, output):
    print("\n" + "=" * 65)
    print(" Step-by-step: pixel[0][0] (oh=0, ow=0), all channels")
    print("=" * 65)

    oh, ow = 0, 0
    sat_max = OUTPUT_MAX

    for co in range(C_OUT):
        print(f"\n--- Output channel {co} ---")
        w_ch = weights_flat[co]
        print(f"  Weights: {w_ch.tolist()}")

        acc = np.int64(0)
        terms = []
        for kh in range(KERNEL_H):
            for kw in range(KERNEL_W):
                ih = oh * STRIDE_H + kh - PAD
                iw = ow * STRIDE_W + kw - PAD
                w_val = int(w_ch[kh * KERNEL_W + kw])
                if 0 <= ih < INPUT_H and 0 <= iw < INPUT_W:
                    i_raw = int(input_data[ih, iw]) & ((1 << INPUT_WIDTH) - 1)
                    i_val = i_raw - (1 << INPUT_WIDTH) if i_raw >= (1 << (INPUT_WIDTH-1)) else i_raw
                    prod = i_val * w_val
                    acc += np.int64(prod)
                    terms.append(f"in[{ih},{iw}]={i_val}*w={w_val}={prod}")
                else:
                    terms.append(f"in[{ih},{iw}]=PAD")

        if co < 2:
            for t in terms:
                print(f"    {t}")

        print(f"  ACC           = {acc}")

        bn_prod = int(acc) * int(fused_scale_q[co])
        print(f"  fused_scale   = {fused_scale_q[co]}")
        print(f"  bn_product    = {bn_prod}")

        shifted = asr(bn_prod, BN_FRAC_BITS)
        print(f"  >>> {BN_FRAC_BITS}         = {shifted}")

        biased = shifted + int(fused_bias_q[co])
        print(f"  fused_bias    = {fused_bias_q[co]}")
        print(f"  biased        = {biased}")

        if biased < 0:
            result = 0
        elif biased > sat_max:
            result = sat_max
        else:
            result = biased
        print(f"  ReLU+clamp    = {result}")
        print(f"  expected      = {output[co][oh][ow]}")
        assert result == output[co][oh][ow], "MISMATCH!"


# ============================================================================
# Main
# ============================================================================
def main():
    conv_w, scales, bn_params = load_header_params()

    fused_scale_q, fused_bias_q = fuse_bn(
        scales['cnn_head.0.weight'], bn_params, scales)

    weights_flat = generate_weight_files(conv_w, fused_scale_q, fused_bias_q)

    input_data, output = generate_test_vectors(
        weights_flat, fused_scale_q, fused_bias_q)

    print_sample(input_data, weights_flat, fused_scale_q, fused_bias_q, output)

    # Summary
    print("\n" + "=" * 65)
    print(" Summary")
    print("=" * 65)
    print(f"  Conv weights:  {C_OUT} channels x {KERNEL_H*KERNEL_W} = {C_OUT*KERNEL_H*KERNEL_W} (8-bit)")
    print(f"  Fused BN:      {C_OUT} scale + {C_OUT} bias (16-bit Q8)")
    print(f"  Test input:    [{INPUT_H}, {INPUT_W}] = {INPUT_H*INPUT_W} pixels (32-bit, col-major)")
    print(f"  Test output:   [{C_OUT}, {OUTPUT_H}, {OUTPUT_W}] = {C_OUT*OUTPUT_H*OUTPUT_W} values (24-bit)")
    print(f"  Output order:  for ow: for oh: for co (channel-serial)")
    print("\n=== Done ===")


if __name__ == "__main__":
    main()
