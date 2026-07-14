"""
pytorch_pth_inference.py
Load the actual .pth quantized model and run inference on real audio.
"""
import os, sys
import numpy as np
import torch
import soundfile as sf
import torchaudio

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'bcresnet-main'))
from bcresnet import BCResNets

SR = 16000
PTH_PATH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
FLOAT_PTH = r"E:\vivado_pj\KWS\KWS_serial\model\bcresnet_v1_tau1.0_best_1118.pth"
TEST_DIR = r"E:\vivado_pj\KWS\test"

LABELS = {"_silence_":0,"_unknown_":1,"down":2,"go":3,"left":4,"no":5,"off":6,"on":7,"right":8,"stop":9,"up":10,"yes":11}
IDX_TO_LABEL = {v:k for k,v in LABELS.items()}

def load_quant_model_from_pth():
    """Load the quantized .pth and dequantize back to float."""
    model = BCResNets(8, num_classes=12)
    checkpoint = torch.load(PTH_PATH, map_location='cpu', weights_only=False)
    qi = checkpoint['quantization_info']
    qsd = checkpoint['quantized_state_dict']
    sd = model.state_dict()
    
    for name in sd.keys():
        if name in qi:
            int_param = qsd[name].float()
            scale = qi[name]['scale']
            sd[name].data.copy_(int_param / scale)
        elif name in qsd:
            sd[name].data.copy_(qsd[name].float())
    
    model.load_state_dict(sd)
    model.eval()
    return model

def load_float_model():
    """Load the original float model."""
    model = BCResNets(8, num_classes=12)
    sd = torch.load(FLOAT_PTH, map_location='cpu', weights_only=False)
    if isinstance(sd, dict) and 'model_state_dict' in sd:
        sd = sd['model_state_dict']
    model.load_state_dict(sd)
    model.eval()
    return model

def load_audio(wav_path):
    data, sr = sf.read(wav_path, dtype='float32')
    if data.ndim > 1: data = data[:, 0]
    w = torch.from_numpy(data).unsqueeze(0)
    if w.shape[-1] < SR: w = torch.cat([w, torch.zeros(1, SR - w.shape[-1])], dim=-1)
    elif w.shape[-1] > SR: w = w[:, :SR]
    return w

def test_model(model, label):
    mel_t = torchaudio.transforms.MelSpectrogram(sample_rate=SR, hop_length=160, win_length=480, n_fft=512, n_mels=40)
    import glob
    correct = 0; total = 0
    test_classes = ["yes","no","go","stop","up","down","left","right","on","off"]
    
    print(f"\n{'Label':>8} | {'File':>25} | {'Predicted':>10} | {'OK':>3} | Top logit")
    print("-" * 75)
    
    for cls in test_classes:
        wavs = sorted(glob.glob(os.path.join(TEST_DIR, cls, "*.wav")))[:3]
        for wp in wavs:
            w = load_audio(wp)
            mel = mel_t(w)
            lm = (mel + 1e-6).log().unsqueeze(0)
            with torch.no_grad():
                out = model(lm)
            pi = out.argmax(-1).item()
            pn = IDX_TO_LABEL[pi]
            ok = pi == LABELS[cls]
            correct += int(ok)
            total += 1
            fn = os.path.basename(wp)
            top = out[0, pi].item()
            print(f"{cls:>8} | {fn:>25} | {pn:>10} | {'Y' if ok else 'N':>3} | {top:.3f}")
    
    acc = correct / total * 100
    print(f"\n{label} Accuracy: {correct}/{total} ({acc:.1f}%)")
    return acc

def main():
    print("=== PyTorch Inference Comparison ===\n")
    
    # Test 1: Original float model
    print("[1] Loading ORIGINAL float model...")
    try:
        fmodel = load_float_model()
        print("    Float model loaded.")
        test_model(fmodel, "Float")
    except Exception as e:
        print(f"    Error: {e}")
    
    # Test 2: Dequantized model from .pth
    print("\n[2] Loading DEQUANTIZED model from .pth...")
    qmodel = load_quant_model_from_pth()
    print("    Quant model loaded.")
    test_model(qmodel, "Quant")

if __name__ == "__main__":
    main()
