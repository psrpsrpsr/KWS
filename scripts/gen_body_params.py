"""
gen_body_params.py
Generate unified ROM .coe files and end-to-end test vectors for body_engine.
Verifies Block 0 (transition) + Block 1 (non-transition) of Stage 0.

Block 0: C_IN=16, C_OUT=8, H=20, stride=1, dilation=1, transition=yes
Block 1: C_IN=8,  C_OUT=8, H=20, stride=1, dilation=1, transition=no, shortcut=yes
"""

import json, re, os, math
import numpy as np

# ============================================================================
# Constants
# ============================================================================
W_W = 8; BN_W = 16; BN_FR = 8; DATA_W = 24; KERNEL_H = 3; SSN_GROUPS = 5
W = 101; H = 20; DIV_M = 3277; DIV_N = 16; DILATION = 1
SAT_POS = (1 << (DATA_W - 1)) - 1; SAT_NEG = -(1 << (DATA_W - 1))

BLOCKS = [
    dict(stage=0, block=0, c_in=16, c_out=8, h_in=20, h_out=20, stride=1, dilation=1, transition=True),
    dict(stage=0, block=1, c_in=8,  c_out=8, h_in=20, h_out=20, stride=1, dilation=1, transition=False),
]

JSON_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
    "manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json")
script_dir = os.path.dirname(os.path.abspath(__file__))
np.random.seed(42)

# ============================================================================
# Utility
# ============================================================================
def to_hex(val, width):
    return format(int(val) & ((1 << width) - 1), '0{}x'.format((width + 3) // 4))

def to_signed(val, width):
    val = int(val) & ((1 << width) - 1)
    return val - (1 << width) if val >= (1 << (width - 1)) else val

def asr(val, shift): return int(val) >> shift

def clamp24(val):
    if val > SAT_POS: return SAT_POS
    if val < SAT_NEG: return SAT_NEG
    return int(val)

def write_coe(path, data, radix=16, width=8):
    with open(path, 'w') as f:
        f.write(f"memory_initialization_radix={radix};\nmemory_initialization_vector=\n")
        for i, v in enumerate(data):
            f.write(to_hex(v, width) + (';\n' if i == len(data)-1 else ',\n'))
    print(f"  {os.path.basename(path):40s}: {len(data)} x {width}-bit")

def write_hex(path, data, width):
    with open(path, 'w') as f:
        for v in data: f.write(to_hex(v, width) + '\n')
    print(f"  {os.path.basename(path):40s}: {len(data)} x {width}-bit")

def parse_tensor(text):
    m = re.search(r'tensor\((.*?)(?:\],\s*dtype|\]\))', text, re.DOTALL)
    if not m:
        m = re.search(r'tensor\(\[(.*?)\]', text, re.DOTALL)
    if not m: raise ValueError(f"Cannot parse: {text[:200]}")
    return np.array([int(x) for x in re.findall(r'-?\d+', m.group(1))], dtype=np.int64)

def fuse_bn(bn_params, scales, bn_keys, n_ch):
    eps = 1e-5
    g = bn_params['weight'].astype(np.float64) / scales[bn_keys['weight']]
    b = bn_params['bias'].astype(np.float64)   / scales[bn_keys['bias']]
    m = bn_params['running_mean'].astype(np.float64) / scales[bn_keys['running_mean']]
    v = bn_params['running_var'].astype(np.float64)  / scales[bn_keys['running_var']]
    inv = 1.0 / np.sqrt(v + eps)
    sc = np.clip(np.round(g * inv * (1 << BN_FR)).astype(np.int64), -(1<<15), (1<<15)-1)
    bi = np.clip(np.round((b - g * m * inv) * (1 << BN_FR)).astype(np.int64), -(1<<15), (1<<15)-1)
    return sc[:n_ch], bi[:n_ch]

# ============================================================================
# Load model JSON
# ============================================================================
def load_json():
    print("Loading JSON...")
    with open(JSON_PATH) as f: d = json.load(f)
    sd = qi = None
    for p in d['parameters']:
        if p['name'] == 'quantized_state_dict': sd = p['value']
        elif p['name'] == 'quantization_info': qi = p['value']
    return sd, qi

def get_tensor(sd, key, expected_n=None):
    marker = f"'{key}': tensor("
    idx = sd.find(marker)
    if idx < 0: raise KeyError(key)
    # Find the closing of tensor(...) - search for ]), or )}, or ), '
    search_start = idx + len(marker)
    end = -1
    for pattern in ["), '", ")}", "),\n"]:
        pos = sd.find(pattern, search_start)
        if pos >= 0 and (end < 0 or pos < end): end = pos
    if end < 0: end = sd.find(")", search_start)
    text = sd[idx:end+1]
    nums = re.findall(r'-?\d+', text)
    arr = np.array([int(x) for x in nums], dtype=np.int64)
    if expected_n and len(arr) > expected_n: arr = arr[-expected_n:]
    return arr

def get_scale(qi, key):
    m = re.search(rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)", qi)
    return int(m.group(1)) if m else 1

def get_bn(sd, qi, prefix, n_ch):
    keys = {k: f"{prefix}.{k}" for k in ['weight','bias','running_mean','running_var']}
    params = {k: get_tensor(sd, v) for k, v in keys.items()}
    scales = {v: get_scale(qi, v) for v in keys.values()}
    return fuse_bn(params, scales, keys, n_ch)

# ============================================================================
# Extract block parameters
# ============================================================================
def extract_block(sd, qi, blk):
    S, B, c_in, c_out = blk['stage'], blk['block'], blk['c_in'], blk['c_out']
    result = {}

    # Transition conv1x1 (f2.0)
    if blk['transition']:
        tw_key = f'BCBlocks.{S}.{B}.f2.0.block.0.weight'
        tw = get_tensor(sd, tw_key, c_out * c_in).reshape(c_out, c_in)
        bn_prefix = f'BCBlocks.{S}.{B}.f2.0.block.1'
        tbn_s, tbn_b = get_bn(sd, qi, bn_prefix, c_out)
        result['trans_w'] = tw; result['trans_bn_s'] = tbn_s; result['trans_bn_b'] = tbn_b

    # DW conv (f2.1 for transition, f2.0 for non-transition)
    dw_idx = 1 if blk['transition'] else 0
    dw_key = f'BCBlocks.{S}.{B}.f2.{dw_idx}.block.0.weight'
    dw_w = get_tensor(sd, dw_key, c_out * KERNEL_H).reshape(c_out, KERNEL_H)
    ssn_base = f'BCBlocks.{S}.{B}.f2.{dw_idx}.block.1.ssnorm'
    ssn_keys = {k: f"{ssn_base}.{k}" for k in ['weight','bias','running_mean','running_var']}
    ssn_params = {k: get_tensor(sd, v) for k, v in ssn_keys.items()}
    ssn_scales = {v: get_scale(qi, v) for v in ssn_keys.values()}
    ssn_s, ssn_b = fuse_bn(ssn_params, ssn_scales, ssn_keys, c_out * SSN_GROUPS)
    result['dw_w'] = dw_w; result['ssn_s'] = ssn_s; result['ssn_b'] = ssn_b

    # DW1D (f1.0)
    d1_key = f'BCBlocks.{S}.{B}.f1.0.block.0.weight'
    d1_w = get_tensor(sd, d1_key, c_out * 3).reshape(c_out, 3)
    d1_bn_prefix = f'BCBlocks.{S}.{B}.f1.0.block.1'
    d1s, d1b = get_bn(sd, qi, d1_bn_prefix, c_out)
    result['dw1d_w'] = d1_w; result['dw1d_bn_s'] = d1s; result['dw1d_bn_b'] = d1b

    # PW conv (f1.1)
    pw_key = f'BCBlocks.{S}.{B}.f1.1.weight'
    pw_w = get_tensor(sd, pw_key, c_out * c_out).reshape(c_out, c_out)
    result['pw_w'] = pw_w

    return result

# ============================================================================
# Build unified ROM
# ============================================================================
def flatten_conv_weights(w):
    """[C_OUT, C_IN] -> ROM layout: for round: even_ch_all_ci, odd_ch_all_ci"""
    c_out, c_in = w.shape
    flat = []
    for r in range(c_out // 2):
        for ci in range(c_in): flat.append(w[r*2, ci])
        for ci in range(c_in): flat.append(w[r*2+1, ci])
    return flat

def flatten_dw_weights(w):
    """[C, K] -> ROM layout: ch0_k0,ch0_k1,ch0_k2,ch1_k0,..."""
    flat = []
    for ch in range(w.shape[0]):
        for k in range(w.shape[1]): flat.append(w[ch, k])
    return flat

def build_unified_roms(block_params):
    roms = {}
    for name in ['trans_w', 'trans_bn_s', 'trans_bn_b',
                  'dw_w', 'ssn_s', 'ssn_b',
                  'dw1d_w', 'dw1d_bn_s', 'dw1d_bn_b', 'pw_w']:
        roms[name] = {'data': [], 'offsets': []}

    for bp in block_params:
        for name in roms:
            roms[name]['offsets'].append(len(roms[name]['data']))
            if name not in bp:
                continue
            arr = bp[name]
            if name in ('trans_w', 'pw_w'):
                roms[name]['data'].extend(flatten_conv_weights(arr))
            elif name in ('dw_w', 'dw1d_w'):
                roms[name]['data'].extend(flatten_dw_weights(arr))
            else:
                roms[name]['data'].extend(arr.tolist())

    return roms

# ============================================================================
# Reference model (from gen_bcresblock_test.py)
# ============================================================================
def ref_conv1x1_bn_relu(inp, w, sc, bi):
    c_out, c_in = w.shape; _, h, width = inp.shape
    out = np.zeros((c_out, h, width), dtype=np.int64)
    for co in range(c_out):
        for r in range(h):
            for c in range(width):
                acc = sum(np.int64(to_signed(int(inp[ci,r,c]),DATA_W)) * np.int64(to_signed(int(w[co,ci]),W_W)) for ci in range(c_in))
                v = asr(int(acc)*int(sc[co]), BN_FR) + int(bi[co])
                out[co,r,c] = max(0, min(v, SAT_POS))
    return out

def ref_dw_conv_ssn(inp, w, ssn_sc, ssn_bi, h_out, stride):
    c = inp.shape[0]; h_in = inp.shape[1]; width = inp.shape[2]; rpg = h_out // SSN_GROUPS
    out = np.zeros((c, h_out, width), dtype=np.int64)
    for col in range(width):
        for oh in range(h_out):
            for ch in range(c):
                acc = np.int64(0)
                for kh in range(KERNEL_H):
                    ih = oh * stride + kh - 1
                    if 0 <= ih < h_in:
                        acc += np.int64(to_signed(int(inp[ch,ih,col]),DATA_W)) * np.int64(to_signed(int(w[ch,kh]),W_W))
                si = ch * SSN_GROUPS + oh // rpg
                out[ch,oh,col] = clamp24(asr(int(acc)*int(ssn_sc[si]), BN_FR) + int(ssn_bi[si]))
    return out

def ref_avg_pool(inp):
    c, h, width = inp.shape; out = np.zeros((c, width), dtype=np.int64)
    for col in range(width):
        for ch in range(c):
            acc = sum(to_signed(int(inp[ch,r,col]),DATA_W) for r in range(h))
            out[ch,col] = clamp24(asr(int(acc)*DIV_M, DIV_N))
    return out

def ref_dw1d_bn_silu(inp, w, bn_sc, bn_bi, sig_lut):
    c, width = inp.shape; out = np.zeros((c, width), dtype=np.int64)
    for col in range(width):
        for ch in range(c):
            acc = np.int64(0)
            for tap in range(3):
                ic = col + (tap-1)*DILATION
                if 0 <= ic < width:
                    acc += np.int64(to_signed(int(inp[ch,ic]),DATA_W)) * np.int64(to_signed(int(w[ch,tap]),W_W))
            bn_out = clamp24(asr(int(acc)*int(bn_sc[ch]), BN_FR) + int(bn_bi[ch]))
            idx = max(0, min(255, asr(bn_out,16)+128))
            out[ch,col] = clamp24(asr(bn_out * int(sig_lut[idx]), 8))
    return out

def ref_pw(inp, w):
    c_out, c_in = w.shape; width = inp.shape[1]
    out = np.zeros((c_out, width), dtype=np.int64)
    for col in range(width):
        for co in range(c_out):
            acc = sum(np.int64(to_signed(int(inp[ci,col]),DATA_W))*np.int64(to_signed(int(w[co,ci]),W_W)) for ci in range(c_in))
            out[co,col] = clamp24(asr(int(acc)*256, 8))
    return out

def ref_res_add(aux, f1, shortcut=None):
    c, h, width = aux.shape; out = np.zeros_like(aux)
    for col in range(width):
        for r in range(h):
            for ch in range(c):
                s = int(aux[ch,r,col]) + int(f1[ch,col])
                if shortcut is not None: s += int(shortcut[ch,r,col])
                out[ch,r,col] = max(0, min(s, SAT_POS))
    return out

def run_block(inp, bp, has_shortcut, shortcut_data, sig_lut):
    if bp.get('trans_w') is not None:
        x = ref_conv1x1_bn_relu(inp, bp['trans_w'], bp['trans_bn_s'], bp['trans_bn_b'])
    else:
        x = inp.copy()
    dw_out = ref_dw_conv_ssn(x, bp['dw_w'], bp['ssn_s'], bp['ssn_b'], H, 1)
    avg_out = ref_avg_pool(dw_out)
    d1_out = ref_dw1d_bn_silu(avg_out, bp['dw1d_w'], bp['dw1d_bn_s'], bp['dw1d_bn_b'], sig_lut)
    pw_out = ref_pw(d1_out, bp['pw_w'])
    sc = shortcut_data if has_shortcut else None
    return ref_res_add(dw_out, pw_out, sc)

# ============================================================================
# Generate sigmoid LUT
# ============================================================================
def gen_sigmoid_lut():
    lut = np.zeros(256, dtype=np.int64)
    for i in range(256):
        x = (i - 128) / 32.0
        sig = 1.0 / (1.0 + np.exp(-x))
        lut[i] = max(0, min(255, int(round(sig * 256))))
    return lut

# ============================================================================
# Main
# ============================================================================
def main():
    sd, qi = load_json()

    # Extract params for both blocks
    block_params = []
    for blk in BLOCKS:
        print(f"\n--- Block S{blk['stage']}.B{blk['block']} (transition={blk['transition']}) ---")
        bp = extract_block(sd, qi, blk)
        block_params.append(bp)
        for k, v in bp.items():
            if isinstance(v, np.ndarray):
                print(f"  {k}: shape={v.shape}, range=[{v.min()},{v.max()}]")

    # Build unified ROMs
    print("\n=== Building unified ROMs ===")
    roms = build_unified_roms(block_params)

    sig_lut = gen_sigmoid_lut()

    # Pad to powers of 2 and write .coe
    rom_files = {
        'trans_w':    ('body_trans_weight.coe', W_W),
        'trans_bn_s': ('body_trans_bn_scale.coe', BN_W),
        'trans_bn_b': ('body_trans_bn_bias.coe', BN_W),
        'dw_w':       ('body_dw_weight.coe', W_W),
        'ssn_s':      ('body_ssn_scale.coe', BN_W),
        'ssn_b':      ('body_ssn_bias.coe', BN_W),
        'dw1d_w':     ('body_dw1d_weight.coe', W_W),
        'dw1d_bn_s':  ('body_dw1d_bn_scale.coe', BN_W),
        'dw1d_bn_b':  ('body_dw1d_bn_bias.coe', BN_W),
        'pw_w':       ('body_pw_weight.coe', W_W),
    }

    print("\nROM contents and offsets:")
    offset_table = {}
    for name, (fname, width) in rom_files.items():
        data = roms[name]['data']
        offsets = roms[name]['offsets']
        depth = 1
        while depth < max(len(data), 1): depth *= 2
        padded = [0] * depth
        for i, v in enumerate(data): padded[i] = v
        write_coe(os.path.join(script_dir, fname), padded, width=width)
        offset_table[name] = offsets
        print(f"    offsets: {offsets}, total entries: {len(data)}, ROM depth: {depth}")

    # Sigmoid LUT
    write_coe(os.path.join(script_dir, "body_sigmoid_lut.coe"), sig_lut.tolist(), width=8)

    # Print offset table for RTL
    print("\n=== Offset Table (for Verilog) ===")
    for name, offsets in offset_table.items():
        print(f"  {name:15s}: block0={offsets[0]:4d}, block1={offsets[1]:4d}")

    # === End-to-end test ===
    print("\n=== End-to-end test: Block 0 -> Block 1 ===")
    inp = np.random.randint(-50000, 50001, size=(16, H, W)).astype(np.int64)

    # Block 0 (transition)
    print("Running Block 0...")
    out0 = run_block(inp, block_params[0], False, None, sig_lut)
    print(f"  Block 0 output: {out0.shape}, range [{out0.min()}, {out0.max()}]")

    # Block 1 (non-transition, shortcut DISABLED for initial verification)
    print("Running Block 1 (no shortcut for initial verification)...")
    out1 = run_block(out0, block_params[1], False, None, sig_lut)
    print(f"  Block 1 output: {out1.shape}, range [{out1.min()}, {out1.max()}]")

    # Write test vectors
    print("\nWriting test vectors...")
    # Input: (16, 20, 101) for col: for row: for ch
    inp_flat = [inp[ch, r, c] for c in range(W) for r in range(H) for ch in range(16)]
    write_hex(os.path.join(script_dir, "body_test_input.hex"), inp_flat, 32)

    # Expected output after Block 1: (8, 20, 101)
    out_flat = [out1[ch, r, c] for c in range(W) for r in range(H) for ch in range(8)]
    write_hex(os.path.join(script_dir, "body_test_expected.hex"), out_flat, DATA_W)

    # Also write Block 0 output for intermediate check
    mid_flat = [out0[ch, r, c] for c in range(W) for r in range(H) for ch in range(8)]
    write_hex(os.path.join(script_dir, "body_test_block0_out.hex"), mid_flat, DATA_W)

    total_in = 16 * H * W; total_out = 8 * H * W
    nz = np.count_nonzero(out1)
    print(f"\n  Input:  (16,20,101) = {total_in}")
    print(f"  Output: (8,20,101)  = {total_out}")
    print(f"  Non-zero: {nz}/{out1.size} ({nz/out1.size*100:.1f}%)")
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
