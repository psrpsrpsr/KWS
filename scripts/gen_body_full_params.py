"""
gen_body_full_params.py
Generate unified ROM .coe files and end-to-end test vectors for ALL 12 BCResBlocks.
Input: (16,20,101) from header. Output: (20,5,101) for classifier.
"""

import json, re, os, math
import numpy as np

W_W = 8; BN_W = 16; BN_FR = 8; DATA_W = 24; KERNEL_H = 3; SSN_GROUPS = 5; W = 101
SAT_POS = (1 << (DATA_W - 1)) - 1; SAT_NEG = -(1 << (DATA_W - 1)); DIV_N = 16

ALL_BLOCKS = [
    dict(stage=0, block=0, c_in=16, c_out=8,  h_in=20, h_out=20, stride=1, dilation=1, transition=True),
    dict(stage=0, block=1, c_in=8,  c_out=8,  h_in=20, h_out=20, stride=1, dilation=1, transition=False),
    dict(stage=1, block=0, c_in=8,  c_out=12, h_in=20, h_out=10, stride=2, dilation=2, transition=True),
    dict(stage=1, block=1, c_in=12, c_out=12, h_in=10, h_out=10, stride=1, dilation=2, transition=False),
    dict(stage=2, block=0, c_in=12, c_out=16, h_in=10, h_out=5,  stride=2, dilation=4, transition=True),
    dict(stage=2, block=1, c_in=16, c_out=16, h_in=5,  h_out=5,  stride=1, dilation=4, transition=False),
    dict(stage=2, block=2, c_in=16, c_out=16, h_in=5,  h_out=5,  stride=1, dilation=4, transition=False),
    dict(stage=2, block=3, c_in=16, c_out=16, h_in=5,  h_out=5,  stride=1, dilation=4, transition=False),
    dict(stage=3, block=0, c_in=16, c_out=20, h_in=5,  h_out=5,  stride=1, dilation=8, transition=True),
    dict(stage=3, block=1, c_in=20, c_out=20, h_in=5,  h_out=5,  stride=1, dilation=8, transition=False),
    dict(stage=3, block=2, c_in=20, c_out=20, h_in=5,  h_out=5,  stride=1, dilation=8, transition=False),
    dict(stage=3, block=3, c_in=20, c_out=20, h_in=5,  h_out=5,  stride=1, dilation=8, transition=False),
]

JSON_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
    "manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json")
script_dir = os.path.dirname(os.path.abspath(__file__))
np.random.seed(42)

def to_hex(v, w): return format(int(v) & ((1<<w)-1), '0{}x'.format((w+3)//4))
def to_signed(v, w):
    v = int(v) & ((1<<w)-1)
    return v - (1<<w) if v >= (1<<(w-1)) else v
def asr(v, s): return int(v) >> s
def clamp24(v): return max(SAT_NEG, min(SAT_POS, int(v)))
def write_coe(path, data, width=8):
    with open(path, 'w') as f:
        f.write(f"memory_initialization_radix=16;\nmemory_initialization_vector=\n")
        for i, v in enumerate(data):
            f.write(to_hex(v, width) + (';\n' if i==len(data)-1 else ',\n'))
    print(f"  {os.path.basename(path):40s}: {len(data)} x {width}-bit")
def write_hex(path, data, width):
    with open(path, 'w') as f:
        for v in data: f.write(to_hex(v, width) + '\n')
    print(f"  {os.path.basename(path):40s}: {len(data)} x {width}-bit")

def load_json():
    with open(JSON_PATH) as f: d = json.load(f)
    sd = qi = None
    for p in d['parameters']:
        if p['name'] == 'quantized_state_dict': sd = p['value']
        elif p['name'] == 'quantization_info': qi = p['value']
    return sd, qi

def get_tensor(sd, key, n=None):
    marker = f"'{key}': tensor("
    idx = sd.find(marker)
    if idx < 0: raise KeyError(key)
    s = idx + len(marker)
    end = -1
    for pat in ["), '", ")}", "),\n"]:
        p = sd.find(pat, s)
        if p >= 0 and (end < 0 or p < end): end = p
    if end < 0: end = sd.find(")", s)
    arr = np.array([int(x) for x in re.findall(r'-?\d+', sd[idx:end+1])], dtype=np.int64)
    if n and len(arr) > n: arr = arr[-n:]
    return arr

def get_scale(qi, key):
    m = re.search(rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)", qi)
    return int(m.group(1)) if m else 1

def fuse_bn(params, scales, keys, n):
    eps = 1e-5
    g = params['weight'].astype(np.float64) / scales[keys['weight']]
    b = params['bias'].astype(np.float64)   / scales[keys['bias']]
    m = params['running_mean'].astype(np.float64) / scales[keys['running_mean']]
    v = params['running_var'].astype(np.float64)  / scales[keys['running_var']]
    inv = 1.0 / np.sqrt(v + eps)
    sc = np.clip(np.round(g*inv*(1<<BN_FR)).astype(np.int64), -(1<<15), (1<<15)-1)
    bi = np.clip(np.round((b - g*m*inv)*(1<<BN_FR)).astype(np.int64), -(1<<15), (1<<15)-1)
    return sc[:n], bi[:n]

def get_bn(sd, qi, prefix, n):
    keys = {k: f"{prefix}.{k}" for k in ['weight','bias','running_mean','running_var']}
    params = {k: get_tensor(sd, v) for k, v in keys.items()}
    scales = {v: get_scale(qi, v) for v in keys.values()}
    return fuse_bn(params, scales, keys, n)

def extract_block(sd, qi, blk):
    S, B, c_in, c_out = blk['stage'], blk['block'], blk['c_in'], blk['c_out']
    result = {}
    if blk['transition']:
        tw = get_tensor(sd, f'BCBlocks.{S}.{B}.f2.0.block.0.weight', c_out*c_in).reshape(c_out, c_in)
        tbn_s, tbn_b = get_bn(sd, qi, f'BCBlocks.{S}.{B}.f2.0.block.1', c_out)
        result['trans_w'] = tw; result['trans_bn_s'] = tbn_s; result['trans_bn_b'] = tbn_b
    dw_idx = 1 if blk['transition'] else 0
    dw_w = get_tensor(sd, f'BCBlocks.{S}.{B}.f2.{dw_idx}.block.0.weight', c_out*KERNEL_H).reshape(c_out, KERNEL_H)
    ssn_base = f'BCBlocks.{S}.{B}.f2.{dw_idx}.block.1.ssnorm'
    ssn_keys = {k: f"{ssn_base}.{k}" for k in ['weight','bias','running_mean','running_var']}
    ssn_params = {k: get_tensor(sd, v) for k, v in ssn_keys.items()}
    ssn_scales = {v: get_scale(qi, v) for v in ssn_keys.values()}
    ssn_s, ssn_b = fuse_bn(ssn_params, ssn_scales, ssn_keys, c_out*SSN_GROUPS)
    result['dw_w'] = dw_w; result['ssn_s'] = ssn_s; result['ssn_b'] = ssn_b
    d1_w = get_tensor(sd, f'BCBlocks.{S}.{B}.f1.0.block.0.weight', c_out*3).reshape(c_out, 3)
    d1s, d1b = get_bn(sd, qi, f'BCBlocks.{S}.{B}.f1.0.block.1', c_out)
    result['dw1d_w'] = d1_w; result['dw1d_bn_s'] = d1s; result['dw1d_bn_b'] = d1b
    pw_w = get_tensor(sd, f'BCBlocks.{S}.{B}.f1.1.weight', c_out*c_out).reshape(c_out, c_out)
    result['pw_w'] = pw_w
    return result

def flatten_conv_weights(w):
    c_out, c_in = w.shape; flat = []
    for r in range(c_out // 2):
        for ci in range(c_in): flat.append(w[r*2, ci])
        for ci in range(c_in): flat.append(w[r*2+1, ci])
    return flat

def flatten_dw_weights(w):
    flat = []
    for ch in range(w.shape[0]):
        for k in range(w.shape[1]): flat.append(w[ch, k])
    return flat

def build_unified_roms(block_params):
    roms = {}
    for name in ['trans_w','trans_bn_s','trans_bn_b','dw_w','ssn_s','ssn_b',
                  'dw1d_w','dw1d_bn_s','dw1d_bn_b','pw_w']:
        roms[name] = {'data': [], 'offsets': []}
    for bp in block_params:
        for name in roms:
            roms[name]['offsets'].append(len(roms[name]['data']))
            if name not in bp: continue
            arr = bp[name]
            if name in ('trans_w', 'pw_w'): roms[name]['data'].extend(flatten_conv_weights(arr))
            elif name in ('dw_w', 'dw1d_w'): roms[name]['data'].extend(flatten_dw_weights(arr))
            else: roms[name]['data'].extend(arr.tolist())
    return roms

def gen_sigmoid_lut():
    lut = np.zeros(256, dtype=np.int64)
    for i in range(256):
        x = (i - 128) / 32.0
        lut[i] = max(0, min(255, int(round(1.0/(1.0+np.exp(-x))*256))))
    return lut

# ============================================================================
# Reference model functions (parameterized)
# ============================================================================
def ref_conv1x1_bn_relu(inp, w, sc, bi):
    c_out, c_in = w.shape; _, h, width = inp.shape
    out = np.zeros((c_out, h, width), dtype=np.int64)
    for co in range(c_out):
        for r in range(h):
            for c in range(width):
                acc = sum(np.int64(to_signed(int(inp[ci,r,c]),DATA_W))*np.int64(to_signed(int(w[co,ci]),W_W)) for ci in range(c_in))
                v = asr(int(acc)*int(sc[co]), BN_FR) + int(bi[co])
                out[co,r,c] = max(0, min(v, SAT_POS))
    return out

def ref_dw_conv_ssn(inp, w, ssn_sc, ssn_bi, h_out, stride):
    c = inp.shape[0]; h_in = inp.shape[1]; width = inp.shape[2]
    rpg = max(1, h_out // SSN_GROUPS)
    out = np.zeros((c, h_out, width), dtype=np.int64)
    for col in range(width):
        for oh in range(h_out):
            for ch in range(c):
                acc = np.int64(0)
                for kh in range(KERNEL_H):
                    ih = oh * stride + kh - 1
                    if 0 <= ih < h_in:
                        acc += np.int64(to_signed(int(inp[ch,ih,col]),DATA_W))*np.int64(to_signed(int(w[ch,kh]),W_W))
                si = ch * SSN_GROUPS + min(oh // rpg, SSN_GROUPS - 1)
                out[ch,oh,col] = clamp24(asr(int(acc)*int(ssn_sc[si]), BN_FR) + int(ssn_bi[si]))
    return out

def ref_avg_pool(inp, h):
    c = inp.shape[0]; width = inp.shape[2]
    div_m = round(65536 / h)
    out = np.zeros((c, width), dtype=np.int64)
    for col in range(width):
        for ch in range(c):
            acc = sum(to_signed(int(inp[ch,r,col]),DATA_W) for r in range(h))
            out[ch,col] = clamp24(asr(int(acc)*div_m, DIV_N))
    return out

def ref_dw1d_bn_silu(inp, w, bn_sc, bn_bi, sig_lut, dilation):
    c, width = inp.shape; out = np.zeros((c, width), dtype=np.int64)
    for col in range(width):
        for ch in range(c):
            acc = np.int64(0)
            for tap in range(3):
                ic = col + (tap-1)*dilation
                if 0 <= ic < width:
                    acc += np.int64(to_signed(int(inp[ch,ic]),DATA_W))*np.int64(to_signed(int(w[ch,tap]),W_W))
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

def run_block(inp, bp, blk, sig_lut):
    h_out = blk['h_out']; stride = blk['stride']; dilation = blk['dilation']
    is_transition = bp.get('trans_w') is not None
    shortcut = inp if not is_transition else None
    if is_transition:
        x = ref_conv1x1_bn_relu(inp, bp['trans_w'], bp['trans_bn_s'], bp['trans_bn_b'])
    else:
        x = inp.copy()
    dw_out = ref_dw_conv_ssn(x, bp['dw_w'], bp['ssn_s'], bp['ssn_b'], h_out, stride)
    avg_out = ref_avg_pool(dw_out, h_out)
    d1_out = ref_dw1d_bn_silu(avg_out, bp['dw1d_w'], bp['dw1d_bn_s'], bp['dw1d_bn_b'], sig_lut, dilation)
    pw_out = ref_pw(d1_out, bp['pw_w'])
    return ref_res_add(dw_out, pw_out, shortcut)

def main():
    sd, qi = load_json()
    print("Extracting parameters for all 12 blocks...")

    block_params = []
    for i, blk in enumerate(ALL_BLOCKS):
        print(f"\n--- Block {i}: S{blk['stage']}.B{blk['block']} C:{blk['c_in']}->{blk['c_out']} H:{blk['h_in']}->{blk['h_out']} s={blk['stride']} d={blk['dilation']} trans={blk['transition']} ---")
        bp = extract_block(sd, qi, blk)
        block_params.append(bp)
        for k, v in bp.items():
            if isinstance(v, np.ndarray): print(f"  {k}: {v.shape}")

    # Build unified ROMs
    print("\n=== Building unified ROMs ===")
    roms = build_unified_roms(block_params)
    sig_lut = gen_sigmoid_lut()

    rom_files = {
        'trans_w':('body_full_trans_weight.coe',W_W),'trans_bn_s':('body_full_trans_bn_scale.coe',BN_W),
        'trans_bn_b':('body_full_trans_bn_bias.coe',BN_W),'dw_w':('body_full_dw_weight.coe',W_W),
        'ssn_s':('body_full_ssn_scale.coe',BN_W),'ssn_b':('body_full_ssn_bias.coe',BN_W),
        'dw1d_w':('body_full_dw1d_weight.coe',W_W),'dw1d_bn_s':('body_full_dw1d_bn_scale.coe',BN_W),
        'dw1d_bn_b':('body_full_dw1d_bn_bias.coe',BN_W),'pw_w':('body_full_pw_weight.coe',W_W),
    }

    offset_table = {}
    for name, (fname, width) in rom_files.items():
        data = roms[name]['data']; offsets = roms[name]['offsets']
        depth = 1
        while depth < max(len(data), 1): depth *= 2
        padded = [0]*depth
        for i, v in enumerate(data): padded[i] = v
        write_coe(os.path.join(script_dir, fname), padded, width=width)
        offset_table[name] = offsets
        print(f"    entries={len(data)}, depth={depth}, offsets={offsets}")

    write_coe(os.path.join(script_dir, "body_full_sigmoid_lut.coe"), sig_lut.tolist(), width=8)

    # Print Verilog offset table
    print("\n=== Offset Table for Verilog (12 blocks x 7 ROM types) ===")
    print("// block: trans_w, trans_bn, dw_w, ssn, dw1d_w, dw1d_bn, pw_w")
    for i in range(12):
        tw = offset_table['trans_w'][i]; tb = offset_table['trans_bn_s'][i]
        dw = offset_table['dw_w'][i]; ss = offset_table['ssn_s'][i]
        d1w = offset_table['dw1d_w'][i]; d1b = offset_table['dw1d_bn_s'][i]
        pw = offset_table['pw_w'][i]
        print(f"  {i:2d}: trans_w={tw:5d} trans_bn={tb:4d} dw_w={dw:4d} ssn={ss:5d} dw1d_w={d1w:4d} dw1d_bn={d1b:4d} pw_w={pw:5d}")

    # End-to-end test: run all 12 blocks
    print("\n=== End-to-end test: 12 blocks ===")
    x = np.random.randint(-50000, 50001, size=(16, 20, W)).astype(np.int64)

    for i, (blk, bp) in enumerate(zip(ALL_BLOCKS, block_params)):
        print(f"  Block {i}: {x.shape} -> ", end="")
        x = run_block(x, bp, blk, sig_lut)
        print(f"{x.shape}, range [{x.min()},{x.max()}]")

    # Write test vectors
    print("\nWriting test vectors...")
    inp = np.random.RandomState(42).randint(-50000, 50001, size=(16, 20, W)).astype(np.int64)
    inp_flat = [inp[ch,r,c] for c in range(W) for r in range(20) for ch in range(16)]
    write_hex(os.path.join(script_dir, "body_full_test_input.hex"), inp_flat, 32)

    c_out = x.shape[0]; h_out = x.shape[1]
    out_flat = [x[ch,r,c] for c in range(W) for r in range(h_out) for ch in range(c_out)]
    write_hex(os.path.join(script_dir, "body_full_test_expected.hex"), out_flat, DATA_W)

    print(f"\n  Input:  (16,20,101) = {len(inp_flat)}")
    print(f"  Output: ({c_out},{h_out},{W}) = {len(out_flat)}")
    nz = np.count_nonzero(x)
    print(f"  Non-zero: {nz}/{x.size} ({nz/x.size*100:.1f}%)")
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
