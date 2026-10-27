"""Explicit Hamming frontend; preserve all other upstream LogMel semantics."""
import hashlib
import torch
from performance_preprocess import CachedNoisePreprocess

def window_metadata(periodic=True):
    window=torch.hamming_window(480,periodic=periodic,alpha=0.54,beta=0.46,dtype=torch.float32)
    return dict(window='hamming',periodic=periodic,alpha=0.54,beta=0.46,
                sample_rate=16000,win_length=480,hop_length=160,n_fft=512,n_mels=40,
                center=True,pad_mode='reflect',power=2.0,normalized=False,mel_scale='htk',mel_norm=None,
                log='natural log(mel_power + 1e-6)',window_float32_sha256=hashlib.sha256(window.numpy().tobytes()).hexdigest(),
                training_validation_test_calibration='same Hamming frontend required',
                hardware_alignment='window family selected; periodic/symmetric, coefficients and framing not yet hardware-verified')

def apply_hamming(logmel,periodic=True):
    transform=logmel.mel;spec=transform.spectrogram
    assert spec.win_length==480 and spec.hop_length==160 and spec.n_fft==512
    assert spec.center is True and spec.pad_mode=='reflect' and transform.n_mels==40
    window=torch.hamming_window(spec.win_length,periodic=periodic,alpha=0.54,beta=0.46,
                                dtype=spec.window.dtype,device=spec.window.device)
    with torch.no_grad():spec.window.copy_(window)
    logmel.frontend_metadata=window_metadata(periodic)
    return logmel

class HammingPreprocess(CachedNoisePreprocess):
    def __init__(self,*args,**kwargs):
        super().__init__(*args,**kwargs)
        apply_hamming(self.feature)
