"""
gen_full_quant_params.py
Regenerate ALL BN scale/bias .coe files with correct activation scale fusion.
BN_SHIFT = 16 (matching hardware BN_FR=16)
ACT_SCALE = 4096 (uniform)

BN formula: bn_out = (acc * bn_mult_q) >> 16 + bn_add_q
Where: bn_mult_q = round(fused_scale * output_act_scale / (input_act_scale * weight_scale) * 2^16)
       bn_add_q  = round(fused_bias * output_act_scale)

Also regenerates FC bias .coe (scaled to ACT_SCALE).
Weight .coe files are NOT regenerated (unchanged).
"""

import torch, os, json, re
import numpy as np

PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
script_dir = os.path.dirname(os.path.abspath(__file__))

ACT_SCALE = 4096
BN_SHIFT = 16
BN_W = 16
DATA_W = 24

cp = torch.load(PTH, map_location='cpu', weights_only=False)
qi = cp['quantization_info']
qsd = cp['quantized_state_dict']

def get_s(name): return qi[name]['scale']

def to_hex(val, width):
    return format(int(val) & ((1 << width) - 1), '0{}x'.format((width + 3) // 4))

def write_coe(path, data, width=16):
    with open(path, 'w') as f:
        f.write(f"memory_initialization_radix=16;\nmemory_initialization_vector=\n")
        for i, v in enumerate(data):
            f.write(to_hex(v, width) + (';\n' if i == len(data)-1 else ',\n'))
    print(f"  {os.path.basename(path):45s}: {len(data)} x {width}-bit")

def fuse_bn_q(w_name, b_name, m_name, v_name, n_ch, weight_scale):
    """Compute fused BN parameters for hardware with activation scale fusion."""
    gamma = qsd[w_name].numpy().astype(np.float64) / get_s(w_name)
    beta  = qsd[b_name].numpy().astype(np.float64) / get_s(b_name)
    mean  = qsd[m_name].numpy().astype(np.float64) / get_s(m_name)
    var   = qsd[v_name].numpy().astype(np.float64) / get_s(v_name)
    eps = 1e-5
    inv_std = 1.0 / np.sqrt(var + eps)
    fused_s = (gamma * inv_std)[:n_ch]
    fused_b = (beta - gamma * mean * inv_std)[:n_ch]
    
    acc_scale = ACT_SCALE * weight_scale
    bn_mult_f = fused_s * ACT_SCALE / acc_scale
    bn_add_f = fused_b * ACT_SCALE
    
    bn_mult_q = np.round(bn_mult_f * (2**BN_SHIFT)).astype(np.int64)
    bn_add_q = np.round(bn_add_f).astype(np.int64)
    
    # Clamp to 16-bit signed
    bn_mult_q = np.clip(bn_mult_q, -(1<<15), (1<<15)-1)
    bn_add_q = np.clip(bn_add_q, -(1<<15), (1<<15)-1)
    
    return bn_mult_q, bn_add_q

def pad_to_pow2(data):
    depth = 1
    while depth < max(len(data), 1): depth *= 2
    padded = [0] * depth
    for i, v in enumerate(data): padded[i] = int(v)
    return padded

def main():
    print("=== Regenerating BN .coe files with full quantization ===\n")
    
    # ============================================================
    # Header BN
    # ============================================================
    print("--- Header ---")
    hbn_m, hbn_a = fuse_bn_q('cnn_head.1.weight','cnn_head.1.bias',
                              'cnn_head.1.running_mean','cnn_head.1.running_var',
                              16, get_s('cnn_head.0.weight'))
    write_coe(os.path.join(script_dir, "header_v2_bn_scale.coe"), pad_to_pow2(hbn_m.tolist()), BN_W)
    write_coe(os.path.join(script_dir, "header_v2_bn_bias.coe"), pad_to_pow2(hbn_a.tolist()), BN_W)
    print(f"  bn_mult_q: {hbn_m.tolist()}")
    print(f"  bn_add_q:  {hbn_a.tolist()}")
    
    # ============================================================
    # Body: 12 blocks
    # ============================================================
    print("\n--- Body (12 blocks) ---")
    blocks = [
        (0,0,16,8,True), (0,1,8,8,False),
        (1,0,8,12,True), (1,1,12,12,False),
        (2,0,12,16,True), (2,1,16,16,False), (2,2,16,16,False), (2,3,16,16,False),
        (3,0,16,20,True), (3,1,20,20,False), (3,2,20,20,False), (3,3,20,20,False),
    ]
    
    # Collect all BN params for unified ROMs
    all_trans_bn_s = []; all_trans_bn_b = []
    all_ssn_s = []; all_ssn_b = []
    all_d1bn_s = []; all_d1bn_b = []
    
    trans_offsets = []; ssn_offsets = []; d1bn_offsets = []
    
    for i, (s, b, ci, co, trans) in enumerate(blocks):
        print(f"\n  Block {i}: S{s}.B{b}")
        
        # Transition conv1x1 BN
        trans_offsets.append(len(all_trans_bn_s))
        if trans:
            tm, ta = fuse_bn_q(f'BCBlocks.{s}.{b}.f2.0.block.1.weight',
                               f'BCBlocks.{s}.{b}.f2.0.block.1.bias',
                               f'BCBlocks.{s}.{b}.f2.0.block.1.running_mean',
                               f'BCBlocks.{s}.{b}.f2.0.block.1.running_var',
                               co, get_s(f'BCBlocks.{s}.{b}.f2.0.block.0.weight'))
            all_trans_bn_s.extend(tm.tolist())
            all_trans_bn_b.extend(ta.tolist())
            print(f"    trans BN: max|mult|={np.max(np.abs(tm))}, max|add|={np.max(np.abs(ta))}")
        
        # DW Conv SSN
        dw_idx = 1 if trans else 0
        ssn_offsets.append(len(all_ssn_s))
        ssn_prefix = f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.1.ssnorm'
        sm, sa = fuse_bn_q(f'{ssn_prefix}.weight', f'{ssn_prefix}.bias',
                           f'{ssn_prefix}.running_mean', f'{ssn_prefix}.running_var',
                           co*5, get_s(f'BCBlocks.{s}.{b}.f2.{dw_idx}.block.0.weight'))
        all_ssn_s.extend(sm.tolist())
        all_ssn_b.extend(sa.tolist())
        print(f"    SSN: max|mult|={np.max(np.abs(sm))}, max|add|={np.max(np.abs(sa))}")
        
        # DW1D BN
        d1bn_offsets.append(len(all_d1bn_s))
        dm, da = fuse_bn_q(f'BCBlocks.{s}.{b}.f1.0.block.1.weight',
                           f'BCBlocks.{s}.{b}.f1.0.block.1.bias',
                           f'BCBlocks.{s}.{b}.f1.0.block.1.running_mean',
                           f'BCBlocks.{s}.{b}.f1.0.block.1.running_var',
                           co, get_s(f'BCBlocks.{s}.{b}.f1.0.block.0.weight'))
        all_d1bn_s.extend(dm.tolist())
        all_d1bn_b.extend(da.tolist())
        print(f"    DW1D BN: max|mult|={np.max(np.abs(dm))}, max|add|={np.max(np.abs(da))}")
    
    # Write body unified BN .coe files
    print("\n  Writing body BN .coe files...")
    write_coe(os.path.join(script_dir, "body_full_trans_bn_scale.coe"), pad_to_pow2(all_trans_bn_s), BN_W)
    write_coe(os.path.join(script_dir, "body_full_trans_bn_bias.coe"), pad_to_pow2(all_trans_bn_b), BN_W)
    write_coe(os.path.join(script_dir, "body_full_ssn_scale.coe"), pad_to_pow2(all_ssn_s), BN_W)
    write_coe(os.path.join(script_dir, "body_full_ssn_bias.coe"), pad_to_pow2(all_ssn_b), BN_W)
    write_coe(os.path.join(script_dir, "body_full_dw1d_bn_scale.coe"), pad_to_pow2(all_d1bn_s), BN_W)
    write_coe(os.path.join(script_dir, "body_full_dw1d_bn_bias.coe"), pad_to_pow2(all_d1bn_b), BN_W)
    
    # ============================================================
    # Classifier BN
    # ============================================================
    print("\n--- Classifier ---")
    cls_m, cls_a = fuse_bn_q('classifier.2.weight','classifier.2.bias',
                              'classifier.2.running_mean','classifier.2.running_var',
                              32, get_s('classifier.1.weight'))
    write_coe(os.path.join(script_dir, "cls_bn_scale.coe"), pad_to_pow2(cls_m.tolist()), BN_W)
    write_coe(os.path.join(script_dir, "cls_bn_bias.coe"), pad_to_pow2(cls_a.tolist()), BN_W)
    print(f"  Cls BN: max|mult|={np.max(np.abs(cls_m))}, max|add|={np.max(np.abs(cls_a))}")
    
    # Classifier FC bias (scaled to ACT_SCALE)
    fc_bias_float = qsd['classifier.5.bias'].numpy().astype(np.float64) / get_s('classifier.5.bias')
    fc_bias_q = np.round(fc_bias_float * ACT_SCALE).astype(np.int64)
    write_coe(os.path.join(script_dir, "cls_fc_bias.coe"), pad_to_pow2(fc_bias_q.tolist()), DATA_W)
    print(f"  FC bias (ACT_SCALE): {fc_bias_q.tolist()}")
    
    # Also regenerate merged ROMs for kws_top
    print("\n--- Merged ROMs for kws_top ---")
    # kws_bn_scale = body_trans_bn_scale + cls_bn_scale (at offset 64)
    merged_s = pad_to_pow2(all_trans_bn_s)[:64] + pad_to_pow2(cls_m.tolist())[:32]
    while len(merged_s) < 128: merged_s.append(0)
    write_coe(os.path.join(script_dir, "kws_bn_scale.coe"), merged_s, BN_W)
    
    merged_b = pad_to_pow2(all_trans_bn_b)[:64] + pad_to_pow2(cls_a.tolist())[:32]
    while len(merged_b) < 128: merged_b.append(0)
    write_coe(os.path.join(script_dir, "kws_bn_bias.coe"), merged_b, BN_W)
    
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
