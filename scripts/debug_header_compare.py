"""
Compare header output: Python integer_inference vs what Verilog should produce.
Check if the BN parameters in .coe match what integer_inference uses.
"""
import torch, os, sys, json, re
import numpy as np
import soundfile as sf
import torchaudio

script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, script_dir)

from integer_inference import ACT_SCALE, BN_SHIFT, clamp, asr, SAT_POS, SAT_NEG, DATA_W

PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
TEST_DIR = r"E:\vivado_pj\KWS\test"
SR = 16000

cp = torch.load(PTH, map_location='cpu', weights_only=False)
qi = cp['quantization_info']; qsd = cp['quantized_state_dict']

def to_signed(v, w):
    v = int(v) & ((1<<w)-1)
    return v - (1<<w) if v >= (1<<(w-1)) else v

def load_coe_signed(path, width):
    vals = []
    reading = False
    with open(path) as f:
        for line in f:
            line = line.strip().rstrip(';').rstrip(',')
            if 'memory_initialization_vector' in line:
                reading = True; continue
            if reading and line:
                vals.append(to_signed(int(line, 16), width))
    return vals

def main():
    # Load audio
    import glob
    wav = sorted(glob.glob(os.path.join(TEST_DIR, "yes", "*.wav")))[0]
    data, sr = sf.read(wav, dtype='float32')
    if data.ndim > 1: data = data[:, 0]
    w = torch.from_numpy(data).unsqueeze(0)
    if w.shape[-1] < SR: w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
    mel_t = torchaudio.transforms.MelSpectrogram(sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
    mel = mel_t(w)
    logmel = (mel + 1e-6).log().squeeze(0).numpy()
    
    # Quantize input
    inp = np.round(logmel * ACT_SCALE).astype(np.int64)
    inp = np.clip(inp, -(1<<20), (1<<20)-1)
    
    # Header weights (int8)
    hw = qsd['cnn_head.0.weight'].numpy().astype(np.int64).reshape(16, 1, 5, 5)
    hw_scale = qi['cnn_head.0.weight']['scale']
    
    # Python BN params (from integer_inference)
    gamma = qsd['cnn_head.1.weight'].numpy().astype(np.float64) / qi['cnn_head.1.weight']['scale']
    beta = qsd['cnn_head.1.bias'].numpy().astype(np.float64) / qi['cnn_head.1.bias']['scale']
    mean = qsd['cnn_head.1.running_mean'].numpy().astype(np.float64) / qi['cnn_head.1.running_mean']['scale']
    var = qsd['cnn_head.1.running_var'].numpy().astype(np.float64) / qi['cnn_head.1.running_var']['scale']
    eps = 1e-5
    inv_std = 1.0 / np.sqrt(var + eps)
    fused_s = gamma * inv_std
    fused_b = beta - gamma * mean * inv_std
    
    acc_scale = ACT_SCALE * hw_scale
    bn_mult_f = fused_s * ACT_SCALE / acc_scale
    bn_add_f = fused_b * ACT_SCALE
    bn_mult_q_py = np.round(bn_mult_f * (2**BN_SHIFT)).astype(np.int64)
    bn_add_q_py = np.round(bn_add_f).astype(np.int64)
    
    # .coe BN params (what Verilog uses)
    bn_mult_q_coe = load_coe_signed(os.path.join(script_dir, "header_v2_bn_scale.coe"), 16)[:16]
    bn_add_q_coe = load_coe_signed(os.path.join(script_dir, "header_v2_bn_bias.coe"), 16)[:16]
    
    print("=== Header BN Parameter Comparison ===")
    print(f"{'Ch':>3} | {'Python mult':>12} | {'COE mult':>10} | {'Match':>5} | {'Python add':>11} | {'COE add':>10} | {'Match':>5}")
    all_match = True
    for i in range(16):
        mm = bn_mult_q_py[i] == bn_mult_q_coe[i]
        am = bn_add_q_py[i] == bn_add_q_coe[i]
        if not mm or not am: all_match = False
        print(f"{i:3d} | {bn_mult_q_py[i]:>12d} | {bn_mult_q_coe[i]:>10d} | {'YES' if mm else 'NO':>5} | {bn_add_q_py[i]:>11d} | {bn_add_q_coe[i]:>10d} | {'YES' if am else 'NO':>5}")
    
    print(f"\nAll match: {all_match}")
    
    # Compute header output for pixel (0,0) channel 0
    print("\n=== Header Conv pixel (oh=0, ow=0), channel 0 ===")
    co = 0; oh = 0; ow = 0
    acc = np.int64(0)
    for kh in range(5):
        for kw in range(5):
            ih = oh * 2 + kh - 2
            iw = ow + kw - 2
            if 0 <= ih < 40 and 0 <= iw < 101:
                pix = to_signed(int(inp[ih, iw]), 21)
                wt = int(hw[co, 0, kh, kw])
                prod = np.int64(pix) * np.int64(wt)
                acc += prod
    
    bn_prod = int(acc) * int(bn_mult_q_py[co])
    bn_shifted = asr(bn_prod, BN_SHIFT)
    bn_biased = bn_shifted + int(bn_add_q_py[co])
    result = max(0, clamp(bn_biased))
    
    print(f"  acc = {acc}")
    print(f"  bn_mult_q = {bn_mult_q_py[co]}")
    print(f"  bn_prod = {bn_prod}")
    print(f"  bn_shifted (>>16) = {bn_shifted}")
    print(f"  bn_biased = {bn_biased}")
    print(f"  result (ReLU) = {result}")
    print(f"  acc fits in 34-bit: {abs(acc) < (1<<33)}")
    print(f"  bn_prod fits in 50-bit: {abs(bn_prod) < (1<<49)}")

main()
