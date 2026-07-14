"""
gen_cls_test_vectors.py
Regenerate the STANDALONE classifier test vectors (cls_test_input.hex,
cls_test_expected.hex) AND the 6 classifier .coe files, ALL from the QAT .pth
(the single source of truth).

Supersedes gen_classifier_params.py, which produced an all-+/-saturated
"garbage" expected vector because it:
  (a) parsed the JSON dump with the buggy regex (mixes key-name digits into
      weight arrays -- see design_improvements.md S5; CLAUDE.md forbids it),
  (b) omitted the DW5x5 / FC log2(weight_scale) right-shifts,
  (c) used BN_FR=8 instead of BN_SHIFT=16,
  (d) left the FC bias unscaled (no * ACT_SCALE),
  (e) drove a +/-50000 input that saturated every stage.

The .coe layout here is copied verbatim from gen_all_coe_from_pth.py (the
weight source of truth) and the reference math is copied verbatim from
integer_inference.py's classifier stage (the bit-exact reference the
full-system tb already trusts). So the standalone classifier tb self-checks
against the exact datapath + weights the deployed system uses.

Run:  python gen_cls_test_vectors.py
Then: vivado -mode batch -source run_classifier.tcl   (expect >>> PASS <<<)
"""
import torch, os
import numpy as np

PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
script_dir = os.path.dirname(os.path.abspath(__file__))

ACT_SCALE = 4096
BN_SHIFT  = 16
DATA_W = 24
SAT_POS = (1 << (DATA_W - 1)) - 1
SAT_NEG = -(1 << (DATA_W - 1))
C_IN, C_MID, C_OUT, H_IN, W = 20, 32, 12, 5, 101
KH = KW = 5
PAD_W = 2

cp = torch.load(PTH, map_location='cpu', weights_only=False)
qi  = cp['quantization_info']
qsd = cp['quantized_state_dict']

def get_int(name):   return qsd[name].numpy().astype(np.int64)
def get_scale(name): return qi[name]['scale']
def clamp(v):        return max(SAT_NEG, min(SAT_POS, int(v)))
def asr(v, s):       return int(v) >> s
def to_hex(val, width): return format(int(val) & ((1 << width) - 1), '0{}x'.format((width + 3) // 4))

def write_coe(path, data, width=8):
    with open(path, 'w') as f:
        f.write("memory_initialization_radix=16;\nmemory_initialization_vector=\n")
        for i, v in enumerate(data):
            f.write(to_hex(v, width) + (';\n' if i == len(data) - 1 else ',\n'))
    print(f"  {os.path.basename(path):28s}: {len(data)} x {width}-bit")

def write_hex(path, data, width):
    with open(path, 'w') as f:
        for v in data:
            f.write(to_hex(v, width) + '\n')
    print(f"  {os.path.basename(path):28s}: {len(data)} x {width}-bit")

def pad_pow2(data):
    depth = 1
    while depth < max(len(data), 1):
        depth *= 2
    return data + [0] * (depth - len(data))

def flatten_conv_weights(w_tensor, c_out, c_in):
    """ROM layout: round*2*c_in + ci (even), +c_in + ci (odd) -- verbatim from gen_all_coe_from_pth.py"""
    w = w_tensor.reshape(c_out, c_in)
    flat = []
    for r in range(c_out // 2):
        for ci in range(c_in): flat.append(int(w[r * 2,     ci]))
        for ci in range(c_in): flat.append(int(w[r * 2 + 1, ci]))
    return flat

def fuse_bn(prefix, n_ch, weight_scale):
    """Fused integer BN params with int16 ROM clipping -- verbatim from gen_all_coe_from_pth.py"""
    gamma = qsd[f'{prefix}.weight'].numpy().astype(np.float64)       / get_scale(f'{prefix}.weight')
    beta  = qsd[f'{prefix}.bias'].numpy().astype(np.float64)         / get_scale(f'{prefix}.bias')
    mean  = qsd[f'{prefix}.running_mean'].numpy().astype(np.float64) / get_scale(f'{prefix}.running_mean')
    var   = qsd[f'{prefix}.running_var'].numpy().astype(np.float64)  / get_scale(f'{prefix}.running_var')
    inv_std = 1.0 / np.sqrt(var + 1e-5)
    fused_s = (gamma * inv_std)[:n_ch]
    fused_b = (beta - gamma * mean * inv_std)[:n_ch]
    bn_mult_q = np.clip(np.round(fused_s / weight_scale * (2 ** BN_SHIFT)).astype(np.int64), -(1 << 15), (1 << 15) - 1)
    bn_add_q  = np.clip(np.round(fused_b * ACT_SCALE).astype(np.int64),                      -(1 << 15), (1 << 15) - 1)
    return bn_mult_q, bn_add_q

# ---------------------------------------------------------------------------
# 1. classifier .coe from .pth  (layout identical to gen_all_coe_from_pth.py)
# ---------------------------------------------------------------------------
print("Regenerating classifier .coe from .pth ...")
cls_dw = get_int('classifier.0.weight').reshape(C_IN, KH, KW)
cls_dw_flat = [int(cls_dw[ch, kh, kw]) for ch in range(C_IN) for kh in range(KH) for kw in range(KW)]
write_coe(os.path.join(script_dir, "cls_dw5x5_weights.coe"), pad_pow2(cls_dw_flat), 8)

cls_c1 = get_int('classifier.1.weight')
write_coe(os.path.join(script_dir, "cls_conv1x1_weights.coe"), pad_pow2(flatten_conv_weights(cls_c1, C_MID, C_IN)), 8)

cls_bn_m, cls_bn_a = fuse_bn('classifier.2', C_MID, get_scale('classifier.1.weight'))
write_coe(os.path.join(script_dir, "cls_bn_scale.coe"), pad_pow2(cls_bn_m.tolist()), 16)
write_coe(os.path.join(script_dir, "cls_bn_bias.coe"),  pad_pow2(cls_bn_a.tolist()), 16)

fc_w = get_int('classifier.5.weight')
write_coe(os.path.join(script_dir, "cls_fc_weights.coe"), pad_pow2(flatten_conv_weights(fc_w, C_OUT, C_MID)), 8)

fc_bias_float = qsd['classifier.5.bias'].numpy().astype(np.float64) / get_scale('classifier.5.bias')
fc_bias_q = np.round(fc_bias_float * ACT_SCALE).astype(np.int64)
write_coe(os.path.join(script_dir, "cls_fc_bias.coe"), pad_pow2(fc_bias_q.tolist()), 24)

# ---------------------------------------------------------------------------
# 2. random input -- realistic post-ReLU range (non-negative, ACT_SCALE units)
#    classifier input = body output, post-ReLU (>=0), clamped 24-bit. Use
#    0..40000 (~0..10 activation units) so the datapath is exercised without
#    every output pinning to +/- saturation.
# ---------------------------------------------------------------------------
np.random.seed(1205)
inp = np.random.randint(0, 40001, size=(C_IN, H_IN, W)).astype(np.int64)

# ---------------------------------------------------------------------------
# 3. bit-exact classifier reference  (verbatim from integer_inference.py)
# ---------------------------------------------------------------------------
# DW Conv 5x5 (no BN) -> shift
cls_dw_w = get_int('classifier.0.weight').reshape(C_IN, 1, KH, KW)
cls_dw_shift = int(np.log2(get_scale('classifier.0.weight')))
cls_dw_acc = np.zeros((C_IN, W), dtype=np.int64)
for col in range(W):
    for ch in range(C_IN):
        acc_v = np.int64(0)
        for kh in range(KH):
            for kw in range(KW):
                ic = col + kw - PAD_W; ir = kh
                if 0 <= ic < W and 0 <= ir < H_IN:
                    acc_v += np.int64(int(inp[ch, ir, ic])) * np.int64(int(cls_dw_w[ch, 0, kh, kw]))
        cls_dw_acc[ch, col] = clamp(asr(acc_v, cls_dw_shift))

# Conv1x1(20->32) + BN + ReLU
cls_c1w = get_int('classifier.1.weight').reshape(C_MID, C_IN, 1, 1)
cls_c1_acc = np.zeros((C_MID, W), dtype=np.int64)
for col in range(W):
    for co_i in range(C_MID):
        acc_v = np.int64(0)
        for ci_i in range(C_IN):
            acc_v += np.int64(int(cls_dw_acc[ci_i, col])) * np.int64(int(cls_c1w[co_i, ci_i, 0, 0]))
        cls_c1_acc[co_i, col] = acc_v
cls_c1_out = np.zeros((C_MID, W), dtype=np.int64)
for co_i in range(C_MID):
    for col in range(W):
        v = asr(int(cls_c1_acc[co_i, col]) * int(cls_bn_m[co_i]), BN_SHIFT) + int(cls_bn_a[co_i])
        cls_c1_out[co_i, col] = clamp(max(0, v))

# GlobalAvgPool along W
div_m = round(65536 / W)
cls_gap = np.zeros(C_MID, dtype=np.int64)
for ch in range(C_MID):
    acc = sum(int(cls_c1_out[ch, col]) for col in range(W))
    cls_gap[ch] = clamp(asr(int(acc) * div_m, 16))

# FC(32->12) + bias (no BN) -> shift
fc_shift = int(np.log2(get_scale('classifier.5.weight')))
fc_w2 = get_int('classifier.5.weight').reshape(C_OUT, C_MID, 1, 1)
logits = np.zeros(C_OUT, dtype=np.int64)
for co_i in range(C_OUT):
    acc_v = np.int64(0)
    for ci_i in range(C_MID):
        acc_v += np.int64(int(cls_gap[ci_i])) * np.int64(int(fc_w2[co_i, ci_i, 0, 0]))
    logits[co_i] = clamp(asr(acc_v, fc_shift) + int(fc_bias_q[co_i]))

# ---------------------------------------------------------------------------
# 4. write test vectors. input stream order = col -> row -> ch (channel-serial),
#    matching gen_classifier_params.py's ordering and the RTL DW5x5 consumer.
# ---------------------------------------------------------------------------
print("\nWriting test vectors ...")
inp_flat = [int(inp[ch, r, c]) for c in range(W) for r in range(H_IN) for ch in range(C_IN)]
write_hex(os.path.join(script_dir, "cls_test_input.hex"), inp_flat, 32)
write_hex(os.path.join(script_dir, "cls_test_expected.hex"), logits.tolist(), DATA_W)

# ---------------------------------------------------------------------------
# sanity: outputs must not be all saturated (that was the old "garbage" symptom)
# ---------------------------------------------------------------------------
n_sat = int(np.sum((logits == SAT_POS) | (logits == SAT_NEG)))
print(f"\n  cls_dw_shift={cls_dw_shift}  fc_shift={fc_shift}")
print(f"  input range: [{int(inp.min())}, {int(inp.max())}]  (C_IN,H,W)={inp.shape}")
print(f"  logits = {logits.tolist()}")
print(f"  saturated outputs: {n_sat}/{C_OUT}")
assert n_sat < C_OUT, "ALL outputs saturated -- reduce input range"
print("\n=== Done. Run run_classifier.tcl and expect >>> PASS <<< ===")
