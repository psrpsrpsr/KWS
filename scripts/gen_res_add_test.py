"""
gen_res_add_test.py
Generate test vectors for residual_add_relu module.

Stage0.Block0 (transition): C=8, H=20, W=101, HAS_SHORTCUT=0
  aux_2d_res: (8, 20, 101) signed 24-bit
  f1_out:     (8, 1, 101) signed 24-bit
  output:     (8, 20, 101) = ReLU(aux + broadcast(f1))
"""

import numpy as np
import os

C = 8
H = 20
W = 101
HAS_SHORTCUT = 0
DATA_WIDTH = 24
TOTAL_AUX = C * H * W     # 16160
TOTAL_F1  = C * W          # 808
TOTAL_OUT = C * H * W      # 16160

np.random.seed(42)
script_dir = os.path.dirname(os.path.abspath(__file__))

INPUT_MIN = -(1 << (DATA_WIDTH - 1))
INPUT_MAX = (1 << (DATA_WIDTH - 1)) - 1
SAT_POS = (1 << (DATA_WIDTH - 1)) - 1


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


def main():
    print("Generating residual_add_relu test vectors...")
    print(f"  C={C}, H={H}, W={W}, HAS_SHORTCUT={HAS_SHORTCUT}")

    # aux_2d_res: (C, H, W) — from dw_conv2d_3x1, signed 24-bit
    aux = np.random.randint(-500000, 500001, size=(C, H, W)).astype(np.int64)
    aux = np.clip(aux, INPUT_MIN, INPUT_MAX)

    # f1_out: (C, 1, W) — from pointwise conv1x1, signed 24-bit
    f1 = np.random.randint(-500000, 500001, size=(C, W)).astype(np.int64)
    f1 = np.clip(f1, INPUT_MIN, INPUT_MAX)

    # shortcut: (C, H, W) — only if HAS_SHORTCUT
    if HAS_SHORTCUT:
        shortcut = np.random.randint(-500000, 500001, size=(C, H, W)).astype(np.int64)
        shortcut = np.clip(shortcut, INPUT_MIN, INPUT_MAX)
    else:
        shortcut = np.zeros((C, H, W), dtype=np.int64)

    # === Write aux input: order = for col: for row: for ch ===
    aux_flat = []
    for col in range(W):
        for row in range(H):
            for ch in range(C):
                aux_flat.append(aux[ch, row, col])
    write_hex(os.path.join(script_dir, "res_add_aux_input.hex"), aux_flat, 32)

    # === Write f1 input: order = for col: for ch ===
    f1_flat = []
    for col in range(W):
        for ch in range(C):
            f1_flat.append(f1[ch, col])
    write_hex(os.path.join(script_dir, "res_add_f1_input.hex"), f1_flat, 32)

    # === Write shortcut input (if needed): for col: for row: for ch ===
    if HAS_SHORTCUT:
        sc_flat = []
        for col in range(W):
            for row in range(H):
                for ch in range(C):
                    sc_flat.append(shortcut[ch, row, col])
        write_hex(os.path.join(script_dir, "res_add_sc_input.hex"), sc_flat, 32)

    # === Compute reference output ===
    # output[ch, row, col] = ReLU(aux[ch, row, col] + f1[ch, col] + shortcut[ch, row, col])
    output = np.zeros((C, H, W), dtype=np.int64)
    for col in range(W):
        for row in range(H):
            for ch in range(C):
                s = int(aux[ch, row, col]) + int(f1[ch, col]) + int(shortcut[ch, row, col])
                if s < 0:
                    s = 0
                elif s > SAT_POS:
                    s = SAT_POS
                output[ch, row, col] = s

    # Output order: for col: for row: for ch
    out_flat = []
    for col in range(W):
        for row in range(H):
            for ch in range(C):
                out_flat.append(output[ch, row, col])
    write_hex(os.path.join(script_dir, "res_add_expected.hex"), out_flat, DATA_WIDTH)

    print(f"\n  aux_2d_res:  [{C}, {H}, {W}] = {len(aux_flat)} values")
    print(f"  f1_out:      [{C}, {W}] = {len(f1_flat)} values")
    print(f"  output:      [{C}, {H}, {W}] = {len(out_flat)} values")
    nz = np.count_nonzero(output)
    print(f"  Non-zero:    {nz}/{output.size} ({nz/output.size*100:.1f}%)")
    clamped_zero = np.sum(output == 0)
    clamped_max = np.sum(output == SAT_POS)
    print(f"  ReLU zeros:  {clamped_zero}")
    print(f"  Saturated:   {clamped_max}")

    # Sanity: print first 8 outputs
    print("\n  First 8 output values:")
    for i in range(8):
        print(f"    [{i}] = {out_flat[i]} (0x{to_hex(out_flat[i], DATA_WIDTH)})")

    print("\n=== Done ===")


if __name__ == "__main__":
    main()
