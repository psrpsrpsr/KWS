"""
gen_all_coe_from_pth.py
Generate ALL .coe files (weights + BN) from .pth file ONLY.
No JSON parsing. Unified source of truth.

Full quantization scheme:
  ACT_SCALE = 4096, BN_SHIFT = 16
  BN layers: bn_out = (acc * bn_mult_q) >> 16 + bn_add_q
  No-BN layers: out = acc >> log2(weight_scale)
"""

import torch, os, math
import numpy as np

PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
script_dir = os.path.dirname(os.path.abspath(__file__))

ACT_SCALE = 4096
BN_SHIFT = 16

cp = torch.load(PTH, map_location='cpu', weights_only=False)
qi = cp['quantization_info']
qsd = cp['quantized_state_dict']

def get_int(name):
    """Get int8 weight tensor as int64 numpy array."""
    return qsd[name].numpy().astype(np.int64)

def get_scale(name):
    return qi[name]['scale']

def to_hex(val, width):
    return format(int(val) & ((1 << width) - 1), '0{}x'.format((width + 3) // 4))

def write_coe(path, data, width=8):
    with open(path, 'w') as f:
        f.write(f"memory_initialization_radix=16;\nmemory_initialization_vector=\n")
        for i, v in enumerate(data):
            f.write(to_hex(v, width) + (';\n' if i == len(data)-1 else ',\n'))
    print(f"  {os.path.basename(path):45s}: {len(data)} x {width}-bit")

def pad_pow2(data):
    depth = 1
    while depth < max(len(data), 1): depth *= 2
    return data + [0] * (depth - len(data))

def flatten_conv_weights(w_tensor, c_out, c_in):
    """Flatten conv1x1 weights to ROM layout: [round0_even_cin0..cin_last, round0_odd_cin0..cin_last, ...]"""
    w = w_tensor.reshape(c_out, c_in)
    flat = []
    for r in range(c_out // 2):
        for ci in range(c_in): flat.append(int(w[r*2, ci]))
        for ci in range(c_in): flat.append(int(w[r*2+1, ci]))
    return flat

def flatten_dw_weights(w_tensor, c, k):
    """Flatten DW conv weights: [ch0_k0, ch0_k1, ..., ch1_k0, ...]"""
    w = w_tensor.reshape(c, k)
    return [int(w[ch, ki]) for ch in range(c) for ki in range(k)]

def fuse_bn(prefix, n_ch, weight_scale):
    """Compute fused BN parameters for hardware.
    
    Hardware formula: bn_out = (acc * bn_mult_q) >>> BN_SHIFT + bn_add_q
    where acc = sum(input * weight) for one output channel.
    
    Since input is scaled by ACT_SCALE and weight is int8 (scaled by weight_scale):
      acc ~= float_conv_result * ACT_SCALE * weight_scale
    We want output ~= BN(float_conv_result) * ACT_SCALE, so:
      bn_mult_q = round(fused_scale / weight_scale * 2^BN_SHIFT)
      bn_add_q  = round(fused_bias * ACT_SCALE)
    """
    gamma = qsd[f'{prefix}.weight'].numpy().astype(np.float64) / get_scale(f'{prefix}.weight')
    beta  = qsd[f'{prefix}.bias'].numpy().astype(np.float64) / get_scale(f'{prefix}.bias')
    mean  = qsd[f'{prefix}.running_mean'].numpy().astype(np.float64) / get_scale(f'{prefix}.running_mean')
    var   = qsd[f'{prefix}.running_var'].numpy().astype(np.float64) / get_scale(f'{prefix}.running_var')
    eps = 1e-5
    inv_std = 1.0 / np.sqrt(var + eps)
    fused_s = gamma * inv_std
    fused_b = beta - gamma * mean * inv_std
    assert len(fused_s) >= n_ch, f"{prefix}: expected {n_ch} channels, got {len(fused_s)}"
    fused_s = fused_s[:n_ch]
    fused_b = fused_b[:n_ch]
    
    bn_mult_f = fused_s / weight_scale
    bn_add_f = fused_b * ACT_SCALE
    
    bn_mult_q = np.clip(np.round(bn_mult_f * (2**BN_SHIFT)).astype(np.int64), -(1<<15), (1<<15)-1)
    bn_add_q = np.clip(np.round(bn_add_f).astype(np.int64), -(1<<15), (1<<15)-1)
    
    clipped_m = np.sum(np.abs(bn_mult_q) == (1<<15)-1)
    clipped_a = np.sum(np.abs(bn_add_q) == (1<<15)-1)
    if clipped_m > 0 or clipped_a > 0:
        print(f"    WARNING: {prefix} clipped mult={clipped_m} add={clipped_a}")
    
    return bn_mult_q.tolist(), bn_add_q.tolist()

# ============================================================================
print("=== Generating ALL .coe files from .pth ===\n")

# ============================================================================
# HEADER
# ============================================================================
print("--- Header ---")
# Weight ROMs (even/odd channels)
hw = get_int('cnn_head.0.weight').reshape(16, 5, 5)  # [16, 1, 5, 5] -> [16, 25]
rom_a, rom_b = [], []
for rnd in range(8):
    for k in range(25): rom_a.append(int(hw[rnd*2, k//5, k%5]))
    for k in range(25): rom_b.append(int(hw[rnd*2+1, k//5, k%5]))
write_coe(os.path.join(script_dir, "header_v2_weight_rom_a.coe"), pad_pow2(rom_a), 8)
write_coe(os.path.join(script_dir, "header_v2_weight_rom_b.coe"), pad_pow2(rom_b), 8)

# BN
hbn_s, hbn_b = fuse_bn('cnn_head.1', 16, get_scale('cnn_head.0.weight'))
write_coe(os.path.join(script_dir, "header_v2_bn_scale.coe"), pad_pow2(hbn_s), 16)
write_coe(os.path.join(script_dir, "header_v2_bn_bias.coe"), pad_pow2(hbn_b), 16)

# ============================================================================
# BODY (12 blocks, unified ROMs)
# ============================================================================
print("\n--- Body ---")
BLOCKS = [
    (0,0,16,8,True), (0,1,8,8,False),
    (1,0,8,12,True), (1,1,12,12,False),
    (2,0,12,16,True), (2,1,16,16,False), (2,2,16,16,False), (2,3,16,16,False),
    (3,0,16,20,True), (3,1,20,20,False), (3,2,20,20,False), (3,3,20,20,False),
]

all_tw, all_tbn_s, all_tbn_b = [], [], []
all_dw, all_ssn_s, all_ssn_b = [], [], []
all_d1w, all_d1bn_s, all_d1bn_b = [], [], []
all_pw = []
tw_off, dw_off, ssn_off, d1w_off, d1bn_off, pw_off, tbn_off = [],[],[],[],[],[],[]

for i, (s, b, ci, co, trans) in enumerate(BLOCKS):
    print(f"  Block {i}: S{s}.B{b} ({ci}->{co}) {'T' if trans else 'N'}")
    
    # Transition conv1x1
    tw_off.append(len(all_tw)); tbn_off.append(len(all_tbn_s))
    if trans:
        tw = get_int(f'BCBlocks.{s}.{b}.f2.0.block.0.weight')
        all_tw.extend(flatten_conv_weights(tw, co, ci))
        ts, tb = fuse_bn(f'BCBlocks.{s}.{b}.f2.0.block.1', co, get_scale(f'BCBlocks.{s}.{b}.f2.0.block.0.weight'))
        all_tbn_s.extend(ts); all_tbn_b.extend(tb)
    
    # DW Conv(3,1)
    dw_idx = 1 if trans else 0
    dw_off.append(len(all_dw))
    dw_w = get_int(f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.0.weight')
    all_dw.extend(flatten_dw_weights(dw_w, co, 3))
    
    # SSN
    ssn_off.append(len(all_ssn_s))
    ssn_prefix = f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.1.ssnorm'
    ss, sb = fuse_bn(ssn_prefix, co*5, get_scale(f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.0.weight'))
    all_ssn_s.extend(ss); all_ssn_b.extend(sb)
    
    # DW1D Conv(1,3)
    d1w_off.append(len(all_d1w))
    d1w = get_int(f'BCBlocks.{s}.{b}.f1.0.block.0.weight')
    all_d1w.extend(flatten_dw_weights(d1w, co, 3))
    
    # DW1D BN
    d1bn_off.append(len(all_d1bn_s))
    ds, db = fuse_bn(f'BCBlocks.{s}.{b}.f1.0.block.1', co, get_scale(f'BCBlocks.{s}.{b}.f1.0.block.0.weight'))
    all_d1bn_s.extend(ds); all_d1bn_b.extend(db)
    
    # PW Conv1x1
    pw_off.append(len(all_pw))
    pw_w = get_int(f'BCBlocks.{s}.{b}.f1.1.weight')
    all_pw.extend(flatten_conv_weights(pw_w, co, co))

# Write body .coe files
write_coe(os.path.join(script_dir, "body_full_trans_weight.coe"), pad_pow2(all_tw), 8)
write_coe(os.path.join(script_dir, "body_full_trans_bn_scale.coe"), pad_pow2(all_tbn_s), 16)
write_coe(os.path.join(script_dir, "body_full_trans_bn_bias.coe"), pad_pow2(all_tbn_b), 16)
write_coe(os.path.join(script_dir, "body_full_dw_weight.coe"), pad_pow2(all_dw), 8)
write_coe(os.path.join(script_dir, "body_full_ssn_scale.coe"), pad_pow2(all_ssn_s), 16)
write_coe(os.path.join(script_dir, "body_full_ssn_bias.coe"), pad_pow2(all_ssn_b), 16)
write_coe(os.path.join(script_dir, "body_full_dw1d_weight.coe"), pad_pow2(all_d1w), 8)
write_coe(os.path.join(script_dir, "body_full_dw1d_bn_scale.coe"), pad_pow2(all_d1bn_s), 16)
write_coe(os.path.join(script_dir, "body_full_dw1d_bn_bias.coe"), pad_pow2(all_d1bn_b), 16)
write_coe(os.path.join(script_dir, "body_full_pw_weight.coe"), pad_pow2(all_pw), 8)

# Sigmoid LUT (fixed, not from model)
sig_lut = []
for i in range(256):
    x = (i - 128) / 32.0
    sig_lut.append(max(0, min(255, int(round(1.0/(1.0+np.exp(-x))*256)))))
write_coe(os.path.join(script_dir, "body_full_sigmoid_lut.coe"), pad_pow2(sig_lut), 8)

# Print offset table
print("\n  Offset table:")
print("  blk: tw    tbn   dw    ssn   d1w   d1bn  pw    pw_shift")
for i, (s, b, ci, co, trans) in enumerate(BLOCKS):
    pws = int(math.log2(get_scale(f'BCBlocks.{s}.{b}.f1.1.weight')))
    print(f"  {i:3d}: {tw_off[i]:5d} {tbn_off[i]:5d} {dw_off[i]:5d} {ssn_off[i]:5d} {d1w_off[i]:5d} {d1bn_off[i]:5d} {pw_off[i]:5d} {pws}")

# ============================================================================
# CLASSIFIER
# ============================================================================
print("\n--- Classifier ---")
# DW5x5 weights
cls_dw = get_int('classifier.0.weight').reshape(20, 5, 5)
cls_dw_flat = [int(cls_dw[ch, kh, kw]) for ch in range(20) for kh in range(5) for kw in range(5)]
write_coe(os.path.join(script_dir, "cls_dw5x5_weights.coe"), pad_pow2(cls_dw_flat), 8)

# Conv1x1(20->32) weights
cls_c1 = get_int('classifier.1.weight')
cls_c1_flat = flatten_conv_weights(cls_c1, 32, 20)
write_coe(os.path.join(script_dir, "cls_conv1x1_weights.coe"), pad_pow2(cls_c1_flat), 8)

# BN
cls_bn_s, cls_bn_b = fuse_bn('classifier.2', 32, get_scale('classifier.1.weight'))
write_coe(os.path.join(script_dir, "cls_bn_scale.coe"), pad_pow2(cls_bn_s), 16)
write_coe(os.path.join(script_dir, "cls_bn_bias.coe"), pad_pow2(cls_bn_b), 16)

# FC(32->12) weights
fc_w = get_int('classifier.5.weight')
fc_flat = flatten_conv_weights(fc_w, 12, 32)
write_coe(os.path.join(script_dir, "cls_fc_weights.coe"), pad_pow2(fc_flat), 8)

# FC bias (scaled to ACT_SCALE)
fc_bias_float = qsd['classifier.5.bias'].numpy().astype(np.float64) / get_scale('classifier.5.bias')
fc_bias_q = np.round(fc_bias_float * ACT_SCALE).astype(np.int64).tolist()
write_coe(os.path.join(script_dir, "cls_fc_bias.coe"), pad_pow2(fc_bias_q), 24)

# ============================================================================
# MERGED ROMs for kws_top (body trans + classifier conv1x1 share conv1x1_weight_rom)
# ============================================================================
print("\n--- Classifier shifts ---")
dw5x5_shift = int(math.log2(get_scale('classifier.0.weight')))
fc_shift = int(math.log2(get_scale('classifier.5.weight')))
print(f"  DW5x5 OUTPUT_SHIFT = {dw5x5_shift}")
print(f"  FC    OUTPUT_SHIFT = {fc_shift}")

print("\n--- Merged ROMs for kws_top ---")
# conv1x1_weight_rom: body[0..] + classifier[1024..]
merged_tw = pad_pow2(all_tw)
while len(merged_tw) < 1024: merged_tw.append(0)
merged_tw.extend(pad_pow2(cls_c1_flat))
write_coe(os.path.join(script_dir, "kws_conv1x1_weight.coe"), merged_tw, 8)

# BN scale/bias: body[0..63] + classifier[64..95]
merged_bs = pad_pow2(all_tbn_s)[:64] + pad_pow2(cls_bn_s)[:32]
while len(merged_bs) < 128: merged_bs.append(0)
write_coe(os.path.join(script_dir, "kws_bn_scale.coe"), merged_bs, 16)

merged_bb = pad_pow2(all_tbn_b)[:64] + pad_pow2(cls_bn_b)[:32]
while len(merged_bb) < 128: merged_bb.append(0)
write_coe(os.path.join(script_dir, "kws_bn_bias.coe"), merged_bb, 16)

print("\n=== ALL .coe files generated from .pth ===")
