"""
Analyze the quantization scheme to understand how to do pure integer inference.

Key insight from user: 
- JSON contains int8 weights = round(float_weight * scale)
- So float_weight = int8_weight / scale
- For conv: float_output = sum(float_input * float_weight) 
-                        = sum(float_input * int8_weight / weight_scale)
-                        = sum(float_input * int8_weight) / weight_scale
- If input is also quantized: int_input = round(float_input * input_scale)
-   Then: int_output = sum(int_input * int8_weight) 
-   And: float_output = int_output / (input_scale * weight_scale)
- For BN: float_bn_output = gamma * (conv_out - mean) / sqrt(var + eps) + beta
-   With fused BN: float_bn_output = conv_out * fused_scale + fused_bias
-   In integer: int_bn_output = int_conv_out * int_fused_scale / bn_scale + int_fused_bias / bn_scale
-   The key is tracking the scale through each layer!

Let's trace the scale through the full network.
"""

import json, re, torch, os
import numpy as np

PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
cp = torch.load(PTH, map_location='cpu', weights_only=False)
qi = cp['quantization_info']
qsd = cp['quantized_state_dict']

print("=== Quantization Scale Analysis ===\n")

# Header: cnn_head.0 (Conv2d) + cnn_head.1 (BN) + ReLU
hw_scale = qi['cnn_head.0.weight']['scale']
bn_w_scale = qi['cnn_head.1.weight']['scale']
bn_b_scale = qi['cnn_head.1.bias']['scale']
bn_m_scale = qi['cnn_head.1.running_mean']['scale']
bn_v_scale = qi['cnn_head.1.running_var']['scale']

print("Header Conv2d + BN:")
print(f"  weight scale = {hw_scale}")
print(f"  BN weight scale = {bn_w_scale}")
print(f"  BN bias scale = {bn_b_scale}")
print(f"  BN mean scale = {bn_m_scale}")
print(f"  BN var scale = {bn_v_scale}")

# The quantization is: int_val = round(float_val * scale)
# So: float_val = int_val / scale
# 
# For header conv: 
#   float_conv_out = sum(float_input * float_weight)
#   If we define input_scale such that int_input = round(float_input * input_scale):
#   float_conv_out = sum(int_input * int_weight) / (input_scale * weight_scale)
#
# For BN (fused):
#   float_bn_out = float_conv_out * fused_scale_float + fused_bias_float
#   
# The challenge: BN parameters (gamma, beta, mean, var) are also quantized with their own scales.
# We need to compute fused BN in a way that preserves integer arithmetic.

# Let's check: what are the actual fused BN values?
gamma = qsd['cnn_head.1.weight'].numpy().astype(np.float64) / bn_w_scale
beta = qsd['cnn_head.1.bias'].numpy().astype(np.float64) / bn_b_scale
mean = qsd['cnn_head.1.running_mean'].numpy().astype(np.float64) / bn_m_scale
var = qsd['cnn_head.1.running_var'].numpy().astype(np.float64) / bn_v_scale

eps = 1e-5
inv_std = 1.0 / np.sqrt(var + eps)
fused_scale = gamma * inv_std
fused_bias = beta - gamma * mean * inv_std

print(f"\n  Fused scale (float): {fused_scale.tolist()}")
print(f"  Fused bias (float):  {fused_bias.tolist()}")
print(f"  Fused scale range: [{fused_scale.min():.6f}, {fused_scale.max():.6f}]")

# For pure integer inference:
# conv_out_float = sum(input_float * weight_float) 
#                = sum(input_int * weight_int) / (input_scale * weight_scale)
# bn_out_float = conv_out_float * fused_scale + fused_bias
#              = sum(input_int * weight_int) * fused_scale / (input_scale * weight_scale) + fused_bias
#
# To keep everything integer:
# We need to express fused_scale and fused_bias as integers with known scales.
# 
# Current approach in hardware: 
#   fused_scale_q = round(fused_scale * 2^BN_FR) where BN_FR=8
#   fused_bias_q = round(fused_bias * 2^BN_FR)
#   bn_out_int = (conv_acc * fused_scale_q) >> BN_FR + fused_bias_q
#   
# But conv_acc = sum(input_q * weight_int8), and its scale depends on input_scale * weight_scale
# The output scale is: output_float = bn_out_int / (input_scale * weight_scale / 2^BN_FR ... )
# This gets complicated.
#
# SIMPLER APPROACH: Don't try to track scales through the network.
# Instead, pick a FIXED POINT FORMAT for all activations (e.g., Q12 or Q8)
# and adjust the BN parameters to compensate.

# Let's try: if we use Q12 for input (input_scale = 4096):
input_scale = 4096
print(f"\n=== With INPUT_SCALE = {input_scale} ===")

# conv_acc = sum(input_q * weight_int8) 
# conv_acc represents: sum(input_float * weight_float) * input_scale * weight_scale
# = conv_out_float * input_scale * weight_scale
conv_scale = input_scale * hw_scale  # = 4096 * 128 = 524288
print(f"  Conv accumulator scale = {conv_scale}")

# BN: bn_out_float = conv_out_float * fused_scale + fused_bias
# = (conv_acc / conv_scale) * fused_scale + fused_bias
# = conv_acc * fused_scale / conv_scale + fused_bias
#
# If we want bn_out as Q12 (output_scale = 4096):
# bn_out_q = bn_out_float * output_scale
# = conv_acc * fused_scale * output_scale / conv_scale + fused_bias * output_scale
#
# Define: bn_mult_factor = fused_scale * output_scale / conv_scale
#         bn_add_factor = fused_bias * output_scale
output_scale = input_scale  # keep same scale through network

bn_mult_factor = fused_scale * output_scale / conv_scale
bn_add_factor = fused_bias * output_scale

print(f"  BN mult factor (float): {bn_mult_factor.tolist()}")
print(f"  BN add factor (float):  {bn_add_factor.tolist()}")

# These factors are very small (mult ~0.0001) - need to scale them up
# Use fixed-point: bn_mult_q = round(bn_mult_factor * 2^N)
# Then: bn_out_q = (conv_acc * bn_mult_q) >> N + bn_add_q
# Choose N so bn_mult_q fits in 16 bits

for N in [16, 20, 24]:
    bn_mult_q = np.round(bn_mult_factor * (2**N)).astype(np.int64)
    bn_add_q = np.round(bn_add_factor).astype(np.int64)
    print(f"\n  N={N}: bn_mult_q = {bn_mult_q.tolist()}")
    print(f"         bn_add_q  = {bn_add_q.tolist()}")
    print(f"         max |bn_mult_q| = {np.max(np.abs(bn_mult_q))}")

# This shows the fundamental issue: the BN parameters depend on the input/output scale choice.
# Our current hardware uses a FIXED fused BN approach that doesn't account for the 
# input quantization scale. We need to recompute the fused BN parameters to include
# the input_scale and weight_scale in the fusion.

print("\n\n=== CONCLUSION ===")
print("The current hardware BN parameters were computed assuming:")
print("  fused_scale_q = round(gamma * inv_std * 256)")
print("  fused_bias_q = round((beta - gamma*mean*inv_std) * 256)")
print("This is correct for FLOAT conv output -> BN -> FLOAT output.")
print("")
print("For INTEGER inference, we need:")
print("  fused_scale_q = round(gamma * inv_std * output_scale * 2^N / (input_scale * weight_scale))")
print("  fused_bias_q = round((beta - gamma*mean*inv_std) * output_scale)")
print("Where N is the shift amount for the multiply.")
print("")
print("This means ALL .coe files for BN scale/bias need to be regenerated")
print("with the correct scale factors for each layer!")
