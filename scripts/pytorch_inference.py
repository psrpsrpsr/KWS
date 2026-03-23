"""
pytorch_inference.py
Run inference using the original BCResNet model with dequantized weights.
This verifies the model's floating-point accuracy on real audio data.
"""

import json, re, os, sys
import numpy as np
import torch
import soundfile as sf

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'bcresnet-main'))
from bcresnet import BCResNets
import torchaudio

SR = 16000
JSON_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
    "manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json")
TEST_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "test")

LABELS = {
    "_silence_": 0, "_unknown_": 1, "down": 2, "go": 3, "left": 4,
    "no": 5, "off": 6, "on": 7, "right": 8, "stop": 9, "up": 10, "yes": 11,
}
IDX_TO_LABEL = {v: k for k, v in LABELS.items()}

def load_dequantized_model():
    """Load BCResNet-1 and set weights from quantized JSON (dequantize to float)."""
    model = BCResNets(8, num_classes=12)
    model.eval()
    
    with open(JSON_PATH) as f: d = json.load(f)
    sd_str = [p for p in d['parameters'] if p['name'] == 'quantized_state_dict'][0]['value']
    qi_str = [p for p in d['parameters'] if p['name'] == 'quantization_info'][0]['value']
    
    state_dict = model.state_dict()
    
    # Parse quantized values and dequantize
    for key in state_dict.keys():
        marker = f"'{key}': tensor("
        idx = sd_str.find(marker)
        if idx < 0:
            print(f"  WARNING: {key} not found in quantized state dict")
            continue
        
        s = idx + len(marker)
        end = -1
        for pat in ["), '", ")}", "),\n"]:
            p = sd_str.find(pat, s)
            if p >= 0 and (end < 0 or p < end): end = p
        if end < 0: end = sd_str.find(")", s)
        
        nums = [int(x) for x in re.findall(r'-?\d+', sd_str[idx:end+1])]
        
        # Get scale
        m = re.search(rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)", qi_str)
        scale = int(m.group(1)) if m else 1
        
        # Dequantize
        target_shape = state_dict[key].shape
        n_elements = state_dict[key].numel()
        
        if len(nums) > n_elements:
            nums = nums[-n_elements:]
        
        int_tensor = torch.tensor(nums, dtype=torch.float32)
        float_tensor = int_tensor / scale
        
        try:
            state_dict[key] = float_tensor.reshape(target_shape)
        except:
            print(f"  WARNING: shape mismatch for {key}: {float_tensor.shape} vs {target_shape}")
    
    model.load_state_dict(state_dict)
    return model

def load_audio(wav_path):
    data, sr = sf.read(wav_path, dtype='float32')
    if data.ndim > 1: data = data[:, 0]
    waveform = torch.from_numpy(data).unsqueeze(0)
    if waveform.shape[-1] < SR:
        waveform = torch.cat([waveform, torch.zeros(1, SR - waveform.shape[-1])], dim=-1)
    elif waveform.shape[-1] > SR:
        waveform = waveform[:, :SR]
    return waveform

def main():
    print("=== PyTorch Floating-Point Inference ===\n")
    
    model = load_dequantized_model()
    print("Model loaded with dequantized weights.\n")
    
    mel_transform = torchaudio.transforms.MelSpectrogram(
        sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
    
    test_classes = ["yes", "no", "go", "stop", "up", "down", "left", "right", "on", "off"]
    
    print(f"{'Label':>8} | {'File':>25} | {'Predicted':>10} | {'Correct':>7} | {'Score':>8}")
    print("-" * 80)
    
    correct = 0; total = 0
    
    for label_name in test_classes:
        import glob
        dir_path = os.path.join(TEST_DIR, label_name)
        wavs = sorted(glob.glob(os.path.join(dir_path, "*.wav")))[:5]
        true_label = LABELS[label_name]
        
        for wav_path in wavs:
            waveform = load_audio(wav_path)
            mel = mel_transform(waveform)
            logmel = (mel + 1e-6).log()  # (1, 1, 40, 101)
            
            with torch.no_grad():
                output = model(logmel.unsqueeze(0))  # (1, 1, 40, 101) -> model expects (B, 1, 40, 101)
            
            pred_idx = output.argmax(dim=-1).item()
            pred_name = IDX_TO_LABEL[pred_idx]
            score = output[0, pred_idx].item()
            is_correct = (pred_idx == true_label)
            correct += int(is_correct)
            total += 1
            
            fname = os.path.basename(wav_path)
            print(f"{label_name:>8} | {fname:>25} | {pred_name:>10} | {'YES' if is_correct else 'NO':>7} | {score:>8.3f}")
    
    print(f"\nAccuracy: {correct}/{total} ({correct/total*100:.1f}%)")
    print("\n=== Done ===")

if __name__ == "__main__":
    main()
