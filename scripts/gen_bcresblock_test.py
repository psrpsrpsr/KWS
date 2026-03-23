"""
gen_bcresblock_test.py
End-to-end reference model for bcresblock_engine (Stage0.Block0 transition).
Loads all sub-module parameters from existing .coe/.hex files,
generates random input, computes through each stage, outputs expected result.

Stage0.Block0: C_IN=16, C_OUT=8, H=20, W=101, stride=1, dilation=1, transition=yes
"""

import numpy as np
import os

# ============================================================================
# Configuration
# ============================================================================
C_IN  = 16
C_OUT = 8
H     = 20
W     = 101
STRIDE_H = 1
PAD_H    = 1
KERNEL_H = 3
SSN_GROUPS = 5
DILATION = 1

DATA_W = 24
W_W    = 8
BN_W   = 16
BN_FR  = 8
DIV_M  = 3277
DIV_N  = 16

SAT_POS_24  = (1 << (DATA_W - 1)) - 1
SAT_NEG_24  = -(1 << (DATA_W - 1))
ROWS_PER_GRP = H // SSN_GROUPS

np.random.seed(42)
script_dir = os.path.dirname(os.path.abspath(__file__))


# ============================================================================
# Utility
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
    return int(val) >> shift

def clamp_s24(val):
    if val > SAT_POS_24: return SAT_POS_24
    if val < SAT_NEG_24: return SAT_NEG_24
    return int(val)

def write_hex(filepath, data_flat, width):
    with open(filepath, 'w') as f:
        for val in data_flat:
            f.write(to_hex(val, width) + '\n')
    print(f"  {os.path.basename(filepath):45s}: {len(data_flat)} entries, {width}-bit")

def load_coe_signed(filepath, width):
    vals = []
    reading = False
    with open(filepath) as f:
        for line in f:
            line = line.strip().rstrip(';').rstrip(',')
            if 'memory_initialization_vector' in line:
                reading = True
                continue
            if reading and line:
                vals.append(to_signed(int(line, 16), width))
    return np.array(vals, dtype=np.int64)

def load_coe_unsigned(filepath, width):
    vals = []
    reading = False
    with open(filepath) as f:
        for line in f:
            line = line.strip().rstrip(';').rstrip(',')
            if 'memory_initialization_vector' in line:
                reading = True
                continue
            if reading and line:
                vals.append(int(line, 16) & ((1 << width) - 1))
    return np.array(vals, dtype=np.int64)


# ============================================================================
# Load parameters from existing .coe files
# ============================================================================
def load_all_params():
    print("Loading parameters from .coe files...")

    # Transition conv1x1 weights [C_OUT*C_IN layout in ROM order]
    trans_w_flat = load_coe_signed(os.path.join(script_dir, "conv1x1_weights.coe"), W_W)
    trans_w = np.zeros((C_OUT, C_IN), dtype=np.int64)
    for r in range(C_OUT // 2):
        for ci in range(C_IN):
            trans_w[r*2,   ci] = trans_w_flat[r * 2 * C_IN + ci]
            trans_w[r*2+1, ci] = trans_w_flat[r * 2 * C_IN + C_IN + ci]
    print(f"  trans_w: {trans_w.shape}")

    # Transition BN
    trans_bn_scale = load_coe_signed(os.path.join(script_dir, "conv1x1_bn_scale.coe"), BN_W)[:C_OUT]
    trans_bn_bias  = load_coe_signed(os.path.join(script_dir, "conv1x1_bn_bias.coe"), BN_W)[:C_OUT]
    print(f"  trans BN: scale={trans_bn_scale.tolist()}, bias={trans_bn_bias.tolist()}")

    # DW conv weights [C * KERNEL_H in ROM order]
    dw_w_flat = load_coe_signed(os.path.join(script_dir, "dw_conv_weights.coe"), W_W)
    dw_w = np.zeros((C_OUT, KERNEL_H), dtype=np.int64)
    for ch in range(C_OUT):
        for kh in range(KERNEL_H):
            dw_w[ch, kh] = dw_w_flat[ch * KERNEL_H + kh]
    print(f"  dw_w: {dw_w.shape}")

    # SSN scale/bias [C * SSN_GROUPS]
    ssn_scale = load_coe_signed(os.path.join(script_dir, "dw_ssn_scale.coe"), BN_W)[:C_OUT * SSN_GROUPS]
    ssn_bias  = load_coe_signed(os.path.join(script_dir, "dw_ssn_bias.coe"), BN_W)[:C_OUT * SSN_GROUPS]
    print(f"  ssn: scale[{len(ssn_scale)}], bias[{len(ssn_bias)}]")

    # DW1D weights [C * 3 in ROM order]
    dw1d_w_flat = load_coe_signed(os.path.join(script_dir, "dw1d_weights.coe"), W_W)
    dw1d_w = np.zeros((C_OUT, 3), dtype=np.int64)
    for ch in range(C_OUT):
        for tap in range(3):
            dw1d_w[ch, tap] = dw1d_w_flat[ch * 3 + tap]
    print(f"  dw1d_w: {dw1d_w.shape}")

    # DW1D BN
    dw1d_bn_scale = load_coe_signed(os.path.join(script_dir, "dw1d_bn_scale.coe"), BN_W)[:C_OUT]
    dw1d_bn_bias  = load_coe_signed(os.path.join(script_dir, "dw1d_bn_bias.coe"), BN_W)[:C_OUT]
    print(f"  dw1d BN: scale={dw1d_bn_scale.tolist()}, bias={dw1d_bn_bias.tolist()}")

    # Sigmoid LUT
    sig_lut = load_coe_unsigned(os.path.join(script_dir, "sigmoid_lut.coe"), 8)
    print(f"  sigmoid LUT: {len(sig_lut)} entries")

    # PW conv weights
    pw_w_flat = load_coe_signed(os.path.join(script_dir, "pw_conv1x1_weights.coe"), W_W)
    pw_w = np.zeros((C_OUT, C_OUT), dtype=np.int64)
    for r in range(C_OUT // 2):
        for ci in range(C_OUT):
            pw_w[r*2,   ci] = pw_w_flat[r * 2 * C_OUT + ci]
            pw_w[r*2+1, ci] = pw_w_flat[r * 2 * C_OUT + C_OUT + ci]
    print(f"  pw_w: {pw_w.shape}")

    return dict(trans_w=trans_w, trans_bn_scale=trans_bn_scale, trans_bn_bias=trans_bn_bias,
                dw_w=dw_w, ssn_scale=ssn_scale, ssn_bias=ssn_bias,
                dw1d_w=dw1d_w, dw1d_bn_scale=dw1d_bn_scale, dw1d_bn_bias=dw1d_bn_bias,
                sig_lut=sig_lut, pw_w=pw_w)


# ============================================================================
# Sub-module reference models
# ============================================================================
def ref_conv1x1_bn_relu(inp, w, scale, bias):
    """Conv1x1 + BN + ReLU. inp: (C_IN, H, W), w: (C_OUT, C_IN)"""
    c_out = w.shape[0]
    _, h, width = inp.shape
    out = np.zeros((c_out, h, width), dtype=np.int64)
    for co in range(c_out):
        for row in range(h):
            for col in range(width):
                acc = np.int64(0)
                for ci in range(inp.shape[0]):
                    acc += np.int64(to_signed(int(inp[ci, row, col]), DATA_W)) * \
                           np.int64(to_signed(int(w[co, ci]), W_W))
                bn_prod = int(acc) * int(scale[co])
                shifted = asr(bn_prod, BN_FR)
                biased  = shifted + int(bias[co])
                if biased < 0:      out[co, row, col] = 0
                elif biased > SAT_POS_24: out[co, row, col] = SAT_POS_24
                else:               out[co, row, col] = biased
    return out


def ref_dw_conv_ssn(inp, w, ssn_sc, ssn_bi):
    """DW Conv(3,1) + SSN. inp: (C, H_IN, W), w: (C, 3)"""
    c, h_in, width = inp.shape
    h_out = H
    out = np.zeros((c, h_out, width), dtype=np.int64)
    for col in range(width):
        for oh in range(h_out):
            for ch in range(c):
                acc = np.int64(0)
                for kh in range(KERNEL_H):
                    ih = oh * STRIDE_H + kh - PAD_H
                    if 0 <= ih < h_in:
                        pix = to_signed(int(inp[ch, ih, col]), DATA_W)
                        wt  = to_signed(int(w[ch, kh]), W_W)
                        acc += np.int64(pix) * np.int64(wt)
                grp = oh // ROWS_PER_GRP
                si  = ch * SSN_GROUPS + grp
                bn_prod = int(acc) * int(ssn_sc[si])
                shifted = asr(bn_prod, BN_FR)
                biased  = shifted + int(ssn_bi[si])
                out[ch, oh, col] = clamp_s24(biased)
    return out


def ref_avg_pool(inp):
    """AvgPool freq: (C, H, W) -> (C, W)"""
    c, h, width = inp.shape
    out = np.zeros((c, width), dtype=np.int64)
    for col in range(width):
        for ch in range(c):
            acc = np.int64(0)
            for row in range(h):
                acc += to_signed(int(inp[ch, row, col]), DATA_W)
            prod = int(acc) * DIV_M
            result = asr(prod, DIV_N)
            out[ch, col] = clamp_s24(result)
    return out


def ref_dw1d_bn_silu(inp, w, bn_sc, bn_bi, sig_lut):
    """DW Conv1d(1,3) + BN + SiLU. inp: (C, W), w: (C, 3)"""
    c, width = inp.shape
    out = np.zeros((c, width), dtype=np.int64)
    for col in range(width):
        for ch in range(c):
            acc = np.int64(0)
            for tap in range(3):
                in_col = col + (tap - 1) * DILATION
                if 0 <= in_col < width:
                    pix = to_signed(int(inp[ch, in_col]), DATA_W)
                    wt  = to_signed(int(w[ch, tap]), W_W)
                    acc += np.int64(pix) * np.int64(wt)
            bn_prod = int(acc) * int(bn_sc[ch])
            shifted = asr(bn_prod, BN_FR)
            biased  = shifted + int(bn_bi[ch])
            bn_out  = clamp_s24(biased)
            # SiLU: x * sigmoid(x) >>> 8
            x_shifted = asr(bn_out, 16)
            idx = int(x_shifted) + 128
            if idx < 0:   idx = 0
            if idx > 255: idx = 255
            sig_val = int(sig_lut[idx])
            product = bn_out * sig_val
            silu_out = asr(product, 8)
            out[ch, col] = clamp_s24(silu_out)
    return out


def ref_pw_conv1x1(inp, w):
    """Pointwise Conv1x1, no BN. inp: (C_IN, W), w: (C_OUT, C_IN)"""
    c_out, c_in = w.shape
    width = inp.shape[1]
    out = np.zeros((c_out, width), dtype=np.int64)
    for col in range(width):
        for co in range(c_out):
            acc = np.int64(0)
            for ci in range(c_in):
                pix = to_signed(int(inp[ci, col]), DATA_W)
                wt  = to_signed(int(w[co, ci]), W_W)
                acc += np.int64(pix) * np.int64(wt)
            bn_prod = int(acc) * 256
            shifted = asr(bn_prod, 8)
            out[co, col] = clamp_s24(shifted)
    return out


def ref_res_add_relu(aux_2d, f1_1d):
    """ResAdd + ReLU. aux: (C, H, W), f1: (C, W) broadcast over H. No shortcut."""
    c, h, width = aux_2d.shape
    out = np.zeros((c, h, width), dtype=np.int64)
    for col in range(width):
        for row in range(h):
            for ch in range(c):
                s = int(aux_2d[ch, row, col]) + int(f1_1d[ch, col])
                if s < 0:            out[ch, row, col] = 0
                elif s > SAT_POS_24: out[ch, row, col] = SAT_POS_24
                else:                out[ch, row, col] = s
    return out


# ============================================================================
# Main
# ============================================================================
def main():
    params = load_all_params()

    # Generate random input (16, 20, 101)
    print("\nGenerating random input...")
    inp = np.random.randint(-50000, 50001, size=(C_IN, H, W)).astype(np.int64)

    # Stage 1: Transition conv1x1 + BN + ReLU
    print("\n[1] Transition conv1x1 + BN + ReLU...")
    trans_out = ref_conv1x1_bn_relu(inp, params['trans_w'],
                                     params['trans_bn_scale'], params['trans_bn_bias'])
    print(f"  Output shape: {trans_out.shape}, range [{trans_out.min()}, {trans_out.max()}]")

    # Stage 2: DW Conv(3,1) + SSN
    print("\n[2] DW Conv(3,1) + SSN...")
    dw_out = ref_dw_conv_ssn(trans_out, params['dw_w'],
                              params['ssn_scale'], params['ssn_bias'])
    print(f"  Output shape: {dw_out.shape}, range [{dw_out.min()}, {dw_out.max()}]")

    # aux_2d_res = dw_out (saved for residual add)
    aux_2d_res = dw_out.copy()

    # Stage 3: AvgPool
    print("\n[3] AvgPool freq...")
    avg_out = ref_avg_pool(dw_out)
    print(f"  Output shape: {avg_out.shape}, range [{avg_out.min()}, {avg_out.max()}]")

    # Stage 4: DW Conv1D + BN + SiLU
    print("\n[4] DW Conv1D + BN + SiLU...")
    dw1d_out = ref_dw1d_bn_silu(avg_out, params['dw1d_w'],
                                  params['dw1d_bn_scale'], params['dw1d_bn_bias'],
                                  params['sig_lut'])
    print(f"  Output shape: {dw1d_out.shape}, range [{dw1d_out.min()}, {dw1d_out.max()}]")

    # Stage 5: PW Conv1x1
    print("\n[5] PW Conv1x1...")
    pw_out = ref_pw_conv1x1(dw1d_out, params['pw_w'])
    print(f"  Output shape: {pw_out.shape}, range [{pw_out.min()}, {pw_out.max()}]")

    # Stage 6: Residual Add + ReLU
    print("\n[6] Residual Add + ReLU...")
    final_out = ref_res_add_relu(aux_2d_res, pw_out)
    print(f"  Output shape: {final_out.shape}, range [{final_out.min()}, {final_out.max()}]")

    # Write input hex: for col: for row: for ch (C_IN channels)
    print("\nWriting test vectors...")
    inp_flat = []
    for col in range(W):
        for row in range(H):
            for ch in range(C_IN):
                inp_flat.append(inp[ch, row, col])
    write_hex(os.path.join(script_dir, "bcresblock_test_input.hex"), inp_flat, 32)

    # Write expected output hex: for col: for row: for ch (C_OUT channels)
    out_flat = []
    for col in range(W):
        for row in range(H):
            for ch in range(C_OUT):
                out_flat.append(final_out[ch, row, col])
    write_hex(os.path.join(script_dir, "bcresblock_test_expected.hex"), out_flat, DATA_W)

    total_in  = C_IN * H * W
    total_out = C_OUT * H * W
    nz = np.count_nonzero(final_out)
    print(f"\n  Input:  ({C_IN},{H},{W}) = {total_in}")
    print(f"  Output: ({C_OUT},{H},{W}) = {total_out}")
    print(f"  Non-zero: {nz}/{final_out.size} ({nz/final_out.size*100:.1f}%)")
    print(f"\n  First 8 outputs: {out_flat[:8]}")
    print("\n=== Done ===")


if __name__ == "__main__":
    main()
