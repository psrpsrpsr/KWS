"""
gen_power_spectrum_test.py
Generate test vectors for power_spectrum_v2 standalone verification.
Uses real FFT output from a speech audio file.
"""
import os, sys
import numpy as np
import torch
import soundfile as sf

script_dir = os.path.dirname(os.path.abspath(__file__))
TEST_DIR = os.path.join(script_dir, "..", "..", "test")
OUT_DIR = script_dir

POST_SHIFT = 5
NUM_BINS = 257  # one frame of FFT output

def to_hex(val, width):
    return format(int(val) & ((1 << width) - 1), '0{}x'.format((width + 3) // 4))

def main():
    wav_path = os.path.join(TEST_DIR, "yes", "022cd682_nohash_0.wav")
    data, sr = sf.read(wav_path, dtype='float32')
    w = torch.from_numpy(data).unsqueeze(0)
    if w.shape[-1] < 16000:
        w = torch.cat([w, torch.zeros(1, 16000 - w.shape[-1])], dim=-1)

    hamming = (0.54 - 0.46 * np.cos(2 * np.pi * np.arange(480) / 480)).astype(np.float32)
    stft = torch.stft(w.squeeze(0), n_fft=512, hop_length=160, win_length=480,
                      window=torch.from_numpy(hamming), return_complex=True)

    # Take frame 50 (mid-speech, strong signal, Im != 0)
    re_float = stft[:NUM_BINS, 50].real.numpy()
    im_float = stft[:NUM_BINS, 50].imag.numpy()

    # Convert to fix26_15 (same as hardware FFT output)
    re_int = np.round(re_float * 32768).astype(np.int64)
    im_int = np.round(im_float * 32768).astype(np.int64)

    # Compute expected output: (Re^2 + Im^2) >> POST_SHIFT, saturated to 32-bit
    power = re_int**2 + im_int**2
    power_shifted = power >> POST_SHIFT
    power_sat = np.clip(power_shifted, 0, 2**32 - 1)

    # Write FFT input (64-bit: {Im[31:0], Re[31:0]})
    with open(os.path.join(OUT_DIR, "ps_test_fft_input.hex"), 'w') as f:
        for i in range(NUM_BINS):
            re_32 = int(re_int[i]) & 0xFFFFFFFF
            im_32 = int(im_int[i]) & 0xFFFFFFFF
            val_64 = (im_32 << 32) | re_32
            f.write(f"{val_64:016x}\n")

    # Write expected power output (32-bit)
    with open(os.path.join(OUT_DIR, "ps_test_expected.hex"), 'w') as f:
        for i in range(NUM_BINS):
            f.write(f"{int(power_sat[i]):08x}\n")

    print(f"Generated {NUM_BINS} test vectors for power_spectrum_v2")
    print(f"  Re range: [{re_int.min()}, {re_int.max()}]")
    print(f"  Im range: [{im_int.min()}, {im_int.max()}]")
    print(f"  Power range: [{power.min()}, {power.max()}] ({int(np.log2(max(power.max(),1)))+1} bits)")
    print(f"  After >>5 sat32: [{power_sat.min()}, {power_sat.max()}]")
    print(f"  Files: ps_test_fft_input.hex, ps_test_expected.hex")

if __name__ == "__main__":
    main()
