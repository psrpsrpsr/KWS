"""
full_quant_analysis.py
Trace activation scale through the entire BCResNet network.
Determine the correct BN parameters and shift amounts for pure integer inference.

Quantization rule: int_val = round(float_val * scale), float_val = int_val / scale
Convention: activation_scale means int_activation = round(float_activation * activation_scale)

For Conv: int_acc = sum(int_input * int_weight)
  float equivalent: float_acc = int_acc / (input_act_scale * weight_scale)
  So: acc_scale = input_act_scale * weight_scale

For BN (fused): float_out = float_acc * fused_s + fused_b
  int_out = round(float_out * output_act_scale)
  = round((int_acc / acc_scale) * fused_s * output_act_scale + fused_b * output_act_scale)
  = round(int_acc * (fused_s * output_act_scale / acc_scale) + fused_b * output_act_scale)
  
  Define: bn_mult = fused_s * output_act_scale / acc_scale  (small float)
          bn_add  = fused_b * output_act_scale              (integer)
  
  Hardware: int_out = (int_acc * bn_mult_q) >> BN_SHIFT + bn_add_q
  Where: bn_mult_q = round(bn_mult * 2^BN_SHIFT)

For layers WITHOUT BN: need explicit right-shift to scale down
  int_acc = sum(int_input * int_weight), acc_scale = input_act_scale * weight_scale
  int_out = int_acc >> shift, where shift = log2(acc_scale / output_act_scale)
"""

import torch, os, json, re
import numpy as np

PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"

cp = torch.load(PTH, map_location='cpu', weights_only=False)
qi = cp['quantization_info']
qsd = cp['quantized_state_dict']

def get_scale(name):
    return qi[name]['scale']

def fuse_bn(w_name, b_name, m_name, v_name, n_ch):
    gamma = qsd[w_name].numpy().astype(np.float64) / get_scale(w_name)
    beta  = qsd[b_name].numpy().astype(np.float64) / get_scale(b_name)
    mean  = qsd[m_name].numpy().astype(np.float64) / get_scale(m_name)
    var   = qsd[v_name].numpy().astype(np.float64) / get_scale(v_name)
    eps = 1e-5
    inv_std = 1.0 / np.sqrt(var + eps)
    fused_s = (gamma * inv_std)[:n_ch]
    fused_b = (beta - gamma * mean * inv_std)[:n_ch]
    return fused_s, fused_b

# Choose a global activation scale. We want activations to fit in 24-bit signed.
# log-mel range: [-14, 10], so with scale=4096 (Q12): range [-57344, 40960], fits in 17 bits.
# After ReLU, values are non-negative, so 23 useful bits.
# We'll use a UNIFORM activation scale for simplicity: ACT_SCALE = 4096 (2^12)
ACT_SCALE = 4096
BN_SHIFT = 20  # shift for BN multiply: bn_mult_q = round(bn_mult_float * 2^BN_SHIFT)

print("=" * 80)
print(f"FULL QUANTIZATION ANALYSIS")
print(f"Activation scale = {ACT_SCALE} (2^{int(np.log2(ACT_SCALE))})")
print(f"BN shift = {BN_SHIFT}")
print("=" * 80)

def analyze_conv_bn(label, conv_w_name, bn_prefix, input_scale, output_scale, is_ssn=False, ssn_n=0):
    """Analyze a Conv + BN layer."""
    w_scale = get_scale(conv_w_name)
    acc_scale = input_scale * w_scale
    
    if is_ssn:
        fs, fb = fuse_bn(f'{bn_prefix}.weight', f'{bn_prefix}.bias',
                         f'{bn_prefix}.running_mean', f'{bn_prefix}.running_var', ssn_n)
    else:
        fs, fb = fuse_bn(f'{bn_prefix}.weight', f'{bn_prefix}.bias',
                         f'{bn_prefix}.running_mean', f'{bn_prefix}.running_var', 100)
    
    # bn_mult_float = fused_s * output_scale / acc_scale
    bn_mult_f = fs * output_scale / acc_scale
    bn_add_f = fb * output_scale
    
    # Quantize for hardware
    bn_mult_q = np.round(bn_mult_f * (2**BN_SHIFT)).astype(np.int64)
    bn_add_q = np.round(bn_add_f).astype(np.int64)
    
    max_mult = np.max(np.abs(bn_mult_q))
    max_add = np.max(np.abs(bn_add_q))
    
    print(f"\n  [{label}]")
    print(f"    weight_scale={w_scale}, acc_scale={acc_scale}")
    print(f"    bn_mult_q range: [{bn_mult_q.min()}, {bn_mult_q.max()}] (max |{max_mult}|)")
    print(f"    bn_add_q range:  [{bn_add_q.min()}, {bn_add_q.max()}] (max |{max_add}|)")
    
    # Check: bn_mult_q should fit in 16 bits for our bn_mult IP (34x16)
    if max_mult > 32767:
        print(f"    *** WARNING: bn_mult_q exceeds 16-bit! Need larger BN_SHIFT or different scale ***")
    
    return bn_mult_q, bn_add_q

def analyze_conv_no_bn(label, conv_w_name, input_scale, output_scale):
    """Analyze a Conv layer WITHOUT BN — needs explicit shift."""
    w_scale = get_scale(conv_w_name)
    acc_scale = input_scale * w_scale
    
    # Need to shift acc to match output_scale
    # int_out = int_acc * output_scale / acc_scale
    # = int_acc / (acc_scale / output_scale)
    # = int_acc >> log2(acc_scale / output_scale)  (if ratio is power of 2)
    
    ratio = acc_scale / output_scale
    shift = int(np.round(np.log2(ratio)))
    actual_ratio = 2**shift
    error = abs(ratio - actual_ratio) / ratio
    
    print(f"\n  [{label}]")
    print(f"    weight_scale={w_scale}, acc_scale={acc_scale}")
    print(f"    Needed ratio: {ratio:.2f}, shift={shift} (2^{shift}={actual_ratio}), error={error:.4f}")
    
    return shift

def analyze_avgpool(label, h, input_scale, output_scale):
    """AvgPool divides by H. This naturally scales down."""
    # float_out = sum(float_in) / H
    # int_out = sum(int_in) / H * output_scale / input_scale
    # If input_scale == output_scale: int_out = sum(int_in) / H
    # Hardware: (sum * DIV_M) >> DIV_N where DIV_M ≈ 2^DIV_N / H
    
    ratio = input_scale / output_scale
    print(f"\n  [{label}]")
    print(f"    H={h}, input_scale={input_scale}, output_scale={output_scale}")
    print(f"    Scale ratio: {ratio:.2f} (should be 1.0 if same scale)")
    if ratio != 1.0:
        print(f"    *** Need to adjust DIV_M to include scale ratio ***")

def analyze_residual_add(label, scales):
    """Check that all addends have the same scale."""
    print(f"\n  [{label}]")
    print(f"    Addend scales: {scales}")
    if len(set(scales)) > 1:
        print(f"    *** WARNING: scales differ! Need alignment ***")
    else:
        print(f"    OK: all same scale")

# ============================================================================
# Trace through the network
# ============================================================================
print("\n--- HEADER ---")
input_scale = ACT_SCALE  # log-mel quantized to Q12
analyze_conv_bn("Header Conv+BN+ReLU", 'cnn_head.0.weight', 'cnn_head.1',
                input_scale, ACT_SCALE)
header_out_scale = ACT_SCALE

print("\n--- BODY (12 BCResBlocks) ---")
# Each BCResBlock:
blocks = [
    (0,0,16,8,True), (0,1,8,8,False),
    (1,0,8,12,True), (1,1,12,12,False),
    (2,0,12,16,True), (2,1,16,16,False), (2,2,16,16,False), (2,3,16,16,False),
    (3,0,16,20,True), (3,1,20,20,False), (3,2,20,20,False), (3,3,20,20,False),
]

act_scale = header_out_scale

for i, (stage, block, c_in, c_out, is_trans) in enumerate(blocks):
    print(f"\n  ====== Block {i}: S{stage}.B{block} ({c_in}->{c_out}) {'TRANS' if is_trans else 'non-trans'} ======")
    blk_input_scale = act_scale
    
    # f2 path
    if is_trans:
        # Transition conv1x1 + BN + ReLU
        analyze_conv_bn(f"B{i} trans conv1x1+BN",
                       f'BCBlocks.{stage}.{block}.f2.0.block.0.weight',
                       f'BCBlocks.{stage}.{block}.f2.0.block.1',
                       blk_input_scale, ACT_SCALE)
        dw_input_scale = ACT_SCALE
        dw_idx = 1
    else:
        dw_input_scale = blk_input_scale
        dw_idx = 0
    
    # DW Conv(3,1) + SSN
    ssn_prefix = f'BCBlocks.{stage}.{block}.f2.{dw_idx}.block.1.ssnorm'
    analyze_conv_bn(f"B{i} DW Conv+SSN",
                   f'BCBlocks.{stage}.{block}.f2.{dw_idx}.block.0.weight',
                   ssn_prefix,
                   dw_input_scale, ACT_SCALE, is_ssn=True, ssn_n=c_out*5)
    aux_2d_scale = ACT_SCALE  # after SSN
    
    # AvgPool
    h_out_map = {(0,0):20,(0,1):20,(1,0):10,(1,1):10,(2,0):5,(2,1):5,(2,2):5,(2,3):5,
                 (3,0):5,(3,1):5,(3,2):5,(3,3):5}
    h_out = h_out_map[(stage, block)]
    analyze_avgpool(f"B{i} AvgPool", h_out, ACT_SCALE, ACT_SCALE)
    
    # DW Conv1D + BN + SiLU
    analyze_conv_bn(f"B{i} DW1D+BN+SiLU",
                   f'BCBlocks.{stage}.{block}.f1.0.block.0.weight',
                   f'BCBlocks.{stage}.{block}.f1.0.block.1',
                   ACT_SCALE, ACT_SCALE)
    # After SiLU: x * sigmoid(x), sigmoid output is 0..1 (8-bit, /256)
    # SiLU output scale = ACT_SCALE * 256 / 256 = ACT_SCALE (if we shift by 8 after multiply)
    # Actually SiLU: (bn_out * sig_lut) >> 8, so scale stays ACT_SCALE
    
    # Pointwise Conv1x1 (NO BN!)
    pw_shift = analyze_conv_no_bn(f"B{i} PW Conv1x1 (no BN)",
                                  f'BCBlocks.{stage}.{block}.f1.1.weight',
                                  ACT_SCALE, ACT_SCALE)
    f1_out_scale = ACT_SCALE
    
    # Residual add: f1_out + aux_2d_res [+ shortcut]
    if is_trans:
        analyze_residual_add(f"B{i} ResAdd (no shortcut)", [f1_out_scale, aux_2d_scale])
    else:
        analyze_residual_add(f"B{i} ResAdd (with shortcut)", 
                           [f1_out_scale, aux_2d_scale, blk_input_scale])
    
    act_scale = ACT_SCALE  # after ReLU

print("\n--- CLASSIFIER ---")
# DW Conv 5x5 (NO BN!)
cls_dw_shift = analyze_conv_no_bn("Cls DW5x5 (no BN)", 'classifier.0.weight', ACT_SCALE, ACT_SCALE)

# Conv1x1 + BN + ReLU
analyze_conv_bn("Cls Conv1x1+BN+ReLU", 'classifier.1.weight', 'classifier.2',
               ACT_SCALE, ACT_SCALE)

# GlobalAvgPool
analyze_avgpool("Cls GlobalAvgPool", 101, ACT_SCALE, ACT_SCALE)

# FC Conv1x1 + bias (NO BN!)
cls_fc_shift = analyze_conv_no_bn("Cls FC (no BN)", 'classifier.5.weight', ACT_SCALE, ACT_SCALE)
# Note: FC bias also needs to be scaled: int_bias = round(float_bias * output_scale)
fc_bias_float = qsd['classifier.5.bias'].numpy().astype(np.float64) / get_scale('classifier.5.bias')
fc_bias_q = np.round(fc_bias_float * ACT_SCALE).astype(np.int64)
print(f"    FC bias (scaled to ACT_SCALE): {fc_bias_q.tolist()}")

print("\n" + "=" * 80)
print("SUMMARY")
print("=" * 80)
print(f"Activation scale: {ACT_SCALE} (uniform across all layers)")
print(f"BN shift: {BN_SHIFT}")
print(f"Layers needing explicit right-shift (no BN):")
print(f"  - PW Conv1x1 in each BCResBlock: shift by weight_scale (varies per block)")
print(f"  - Classifier DW5x5: shift={cls_dw_shift}")
print(f"  - Classifier FC: shift={cls_fc_shift}")
