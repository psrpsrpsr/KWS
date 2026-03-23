"""
gen_avg_pool_test.py
Generate test vectors for avg_pool_freq module.
No model parameters needed — pure arithmetic.

avg_pool: (C, H, W) -> (C, 1, W), average over H dimension
Division by H via integer approximation: (acc * DIV_M) >>> DIV_N
"""

import numpy as np
import os

C = 8
H = 20
W = 101
DATA_WIDTH = 24
DIV_N = 16
DIV_M = round(2**DIV_N / H)  # 3277 for H=20

script_dir = os.path.dirname(os.path.abspath(__file__))
np.random.seed(42)


def to_hex(val, width):
    mask = (1 << width) - 1
    return format(int(val) & mask, '0{}x'.format((width + 3) // 4))

def to_signed(val, width):
    mask = (1 << width) - 1
    val = int(val) & mask
    return val - (1 << width) if val >= (1 << (width - 1)) else val

def write_hex(filepath, data, width):
    with open(filepath, 'w') as f:
        for v in data:
            f.write(to_hex(v, width) + '\n')
    print(f"  {os.path.basename(filepath):40s}: {len(data)} entries, {width}-bit")


def main():
    print(f"avg_pool_freq test vector generation")
    print(f"  C={C}, H={H}, W={W}, DIV_M={DIV_M}, DIV_N={DIV_N}")
    print(f"  Verify: DIV_M*H/2^N = {DIV_M*H/2**DIV_N:.6f}")

    SAT_MAX = (1 << (DATA_WIDTH - 1)) - 1
    SAT_MIN = -(1 << (DATA_WIDTH - 1))

    # Random input [C, H, W], signed 24-bit
    input_data = np.random.randint(-100000, 100001, size=(C, H, W)).astype(np.int64)
    input_data = np.clip(input_data, SAT_MIN, SAT_MAX)

    # Write input: for col: for row: for ch (channel-serial)
    input_flat = []
    for w in range(W):
        for h in range(H):
            for ch in range(C):
                input_flat.append(input_data[ch, h, w])
    write_hex(os.path.join(script_dir, "avg_pool_test_input.hex"), input_flat, 32)

    # Compute reference: sum over H, then integer division approximation
    output = np.zeros((C, W), dtype=np.int64)
    for ch in range(C):
        for w in range(W):
            acc = np.int64(0)
            for h in range(H):
                pix = to_signed(int(input_data[ch, h, w]), DATA_WIDTH)
                acc += np.int64(pix)

            # Integer division: (acc * DIV_M) >> DIV_N (arithmetic right shift)
            prod = int(acc) * DIV_M
            result = prod >> DIV_N  # Python >> is arithmetic for negative

            # Clamp to 24-bit signed
            if result > SAT_MAX:
                result = SAT_MAX
            elif result < SAT_MIN:
                result = SAT_MIN

            output[ch, w] = result

    # Write output: for col: for ch
    output_flat = []
    for w in range(W):
        for ch in range(C):
            output_flat.append(output[ch, w])
    write_hex(os.path.join(script_dir, "avg_pool_test_expected.hex"), output_flat, DATA_WIDTH)

    print(f"  Input:  [{C}, {H}, {W}] = {len(input_flat)} values")
    print(f"  Output: [{C}, {W}] = {len(output_flat)} values")
    print(f"  Output range: [{output.min()}, {output.max()}]")
    print("\n=== Done ===")


if __name__ == "__main__":
    main()
