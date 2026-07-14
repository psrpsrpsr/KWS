"""
Find the optimal input quantization scale for hardware.
Strategy: run float model through header, check activation ranges.
"""
import torch, os, sys
import numpy as np
import soundfile as sf
import torchaudio

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'bcresnet-main'))
from bcresnet import BCResNets

SR = 16000
PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
TEST_DIR = r"E:\vivado_pj\KWS\test"

def load_model():
    model = BCResNets(8, 12)
    cp = torch.load(PTH, map_location='cpu', weights_only=False)
    qi = cp['quantization_info']; qsd = cp['quantized_state_dict']
    sd = model.state_dict()
    for name in sd:
        if name in qi:
            sd[name].data.copy_(qsd[name].float() / qi[name]['scale'])
        elif name in qsd:
            sd[name].data.copy_(qsd[name].float())
    model.load_state_dict(sd)
    model.eval()
    return model

def load_wav(path):
    data, sr = sf.read(path, dtype='float32')
    if data.ndim > 1: data = data[:, 0]
    w = torch.from_numpy(data).unsqueeze(0)
    if w.shape[-1] < SR: w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
    elif w.shape[-1] > SR: w = w[:, :SR]
    return w

def main():
    model = load_model()
    mel_t = torchaudio.transforms.MelSpectrogram(sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
    
    import glob
    # Collect logmel stats from multiple samples
    all_logmel = []
    all_header_out = []
    
    for cls in ["yes","no","go","stop","up","down"]:
        wavs = sorted(glob.glob(os.path.join(TEST_DIR, cls, "*.wav")))[:3]
        for wp in wavs:
            w = load_wav(wp)
            mel = mel_t(w)
            lm = (mel + 1e-6).log()  # (1, 40, 101)
            all_logmel.append(lm.numpy().flatten())
            
            # Run through header only
            with torch.no_grad():
                x = lm.unsqueeze(0)  # (1, 1, 40, 101)
                x = model.cnn_head(x)
                all_header_out.append(x.numpy().flatten())
    
    logmel_all = np.concatenate(all_logmel)
    header_all = np.concatenate(all_header_out)
    
    print("=== Log-Mel Feature Statistics ===")
    print(f"  Range: [{logmel_all.min():.4f}, {logmel_all.max():.4f}]")
    print(f"  Mean:  {logmel_all.mean():.4f}")
    print(f"  Std:   {logmel_all.std():.4f}")
    print(f"  p1/p99: [{np.percentile(logmel_all, 1):.4f}, {np.percentile(logmel_all, 99):.4f}]")
    
    print("\n=== Header Output Statistics (float) ===")
    print(f"  Range: [{header_all.min():.4f}, {header_all.max():.4f}]")
    print(f"  Mean:  {header_all.mean():.4f}")
    print(f"  Std:   {header_all.std():.4f}")
    
    # Try different input scales
    print("\n=== Input Scale Analysis ===")
    print("Goal: input_quant * weight_int8 accumulated over 25 taps should fit in 34-bit")
    print("Then BN (34b * 16b) >> 8 should fit in 24-bit [-8388608, 8388607]")
    
    # Header weight scale = 128, so float_weight ≈ [-0.7, 0.7]
    # Header conv: 25 taps, input * weight_int8
    # acc = sum(input_q * w_int8) over 25 taps
    # If input_q = logmel * INPUT_SCALE, then acc ≈ 25 * INPUT_SCALE * |logmel| * |w|
    # acc should fit in 34 bits: |acc| < 2^33 = 8.6e9
    # With |logmel| ≈ 10, |w_int8| ≈ 50: acc ≈ 25 * 10 * 50 * INPUT_SCALE = 12500 * INPUT_SCALE
    # For acc < 8.6e9: INPUT_SCALE < 688000
    # But BN: acc * bn_scale (≈2000) >> 8 should < 8.4e6
    # acc * 2000 / 256 < 8.4e6 -> acc < 1075200
    # 25 * 10 * 50 * INPUT_SCALE < 1075200 -> INPUT_SCALE < 86
    # That's very small! Only ~7 fractional bits.
    
    # Let's compute more precisely with real header weights
    cp = torch.load(PTH, map_location='cpu', weights_only=False)
    hw = cp['quantized_state_dict']['cnn_head.0.weight'].numpy().astype(np.float64)  # int8 values
    bn_s_int = cp['quantized_state_dict']['cnn_head.1.weight'].numpy().astype(np.float64)
    bn_b_int = cp['quantized_state_dict']['cnn_head.1.bias'].numpy().astype(np.float64)
    bn_m_int = cp['quantized_state_dict']['cnn_head.1.running_mean'].numpy().astype(np.float64)
    bn_v_int = cp['quantized_state_dict']['cnn_head.1.running_var'].numpy().astype(np.float64)
    
    bn_s_scale = cp['quantization_info']['cnn_head.1.weight']['scale']
    bn_b_scale = cp['quantization_info']['cnn_head.1.bias']['scale']
    bn_m_scale = cp['quantization_info']['cnn_head.1.running_mean']['scale']
    bn_v_scale = cp['quantization_info']['cnn_head.1.running_var']['scale']
    
    print(f"\n  Header weight int8 range: [{hw.min()}, {hw.max()}]")
    print(f"  BN weight int8: {bn_s_int.tolist()}")
    print(f"  BN scales: w={bn_s_scale}, b={bn_b_scale}, m={bn_m_scale}, v={bn_v_scale}")
    
    # Our fused BN scale (from gen_header_v2_params.py):
    # fused_scale = gamma * inv_std, quantized as Q8 (16-bit)
    # The fused BN computation: (acc * fused_scale) >> 8 + fused_bias
    # For output to be in 24-bit: |(acc * fused_scale) >> 8| < 2^23
    # So |acc * fused_scale| < 2^31
    # With fused_scale in [-32768, 32767]: |acc| < 2^31 / 32768 = 65536
    # But our fused_scale values are much smaller (typically ~300-2000)
    # Let's check actual fused BN scale values
    
    eps = 1e-5
    gamma = bn_s_int / bn_s_scale
    beta = bn_b_int / bn_b_scale
    mean = bn_m_int / bn_m_scale
    var = bn_v_int / bn_v_scale
    inv_std = 1.0 / np.sqrt(var + eps)
    fused_scale_f = gamma * inv_std
    fused_bias_f = beta - gamma * mean * inv_std
    fused_scale_q = np.round(fused_scale_f * 256).astype(np.int64)  # Q8
    
    print(f"\n  Fused BN scale (Q8): {fused_scale_q.tolist()}")
    print(f"  Max |fused_scale|: {np.max(np.abs(fused_scale_q))}")
    
    max_fused = np.max(np.abs(fused_scale_q))
    # For (acc * max_fused) >> 8 to be in [-8388608, 8388607]:
    # |acc * max_fused| < 8388608 * 256 = 2147483648
    # |acc| < 2147483648 / max_fused
    max_acc = 2147483648 / max_fused
    print(f"  Max |acc| for 24-bit output: {max_acc:.0f}")
    
    # acc = sum of 25 products: input_q * weight_int8
    # worst case: all 25 products have same sign
    max_w_sum = np.max(np.abs(hw.reshape(16, 25)).sum(axis=1))
    print(f"  Max sum|weight_int8| per channel: {max_w_sum}")
    
    max_input_q = max_acc / max_w_sum
    print(f"  Max |input_q| for no overflow: {max_input_q:.0f}")
    
    max_logmel = np.max(np.abs(logmel_all))
    optimal_scale = max_input_q / max_logmel
    print(f"  Max |logmel|: {max_logmel:.4f}")
    print(f"  Optimal INPUT_SCALE: {optimal_scale:.0f}")
    print(f"  That's about 2^{np.log2(optimal_scale):.1f}")
    
    # Practical: use power of 2
    scale_bits = int(np.floor(np.log2(optimal_scale)))
    practical_scale = 2 ** scale_bits
    print(f"\n  Practical INPUT_SCALE = 2^{scale_bits} = {practical_scale}")
    print(f"  Input bits needed: {int(np.ceil(np.log2(max_logmel * practical_scale)))+1} (signed)")

main()
