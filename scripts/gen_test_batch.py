"""
gen_test_batch.py — Extract test audio from Google Speech Commands
Generates a C header with multiple test samples for on-board testing.

KWS 12 classes:
  0=silence, 1=unknown, 2=down, 3=go, 4=left, 5=no,
  6=off, 7=on, 8=right, 9=stop, 10=up, 11=yes
"""
import os, wave, struct, random

DATA_ROOT = r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\data_2\speech_commands_v0.01"
OUT_FILE = r"E:\vivado_pj\KWS\KWS_serial\vitis_app\test_batch.h"

# Map class index -> folder name (silence/unknown handled specially)
CLASS_FOLDERS = {
    2: "down", 3: "go", 4: "left", 5: "no",
    6: "off", 7: "on", 8: "right", 9: "stop", 10: "up", 11: "yes"
}

SAMPLES_PER_CLASS = 3
TARGET_LEN = 16000

def read_wav(path):
    """Read wav file, return list of int16 samples padded/truncated to 16000."""
    with wave.open(path, 'rb') as w:
        assert w.getsampwidth() == 2 and w.getnchannels() == 1
        data = w.readframes(w.getnframes())
    samples = list(struct.unpack(f'<{len(data)//2}h', data))
    # Pad or truncate
    if len(samples) < TARGET_LEN:
        samples += [0] * (TARGET_LEN - len(samples))
    else:
        samples = samples[:TARGET_LEN]
    return samples

def main():
    random.seed(42)  # Reproducible

    all_tests = []  # list of (class_idx, class_name, filename, samples)

    for cls_idx, folder in sorted(CLASS_FOLDERS.items()):
        folder_path = os.path.join(DATA_ROOT, folder)
        wavs = [f for f in os.listdir(folder_path) if f.endswith('.wav')]
        selected = random.sample(wavs, min(SAMPLES_PER_CLASS, len(wavs)))

        for fname in selected:
            fpath = os.path.join(folder_path, fname)
            try:
                samples = read_wav(fpath)
                all_tests.append((cls_idx, folder, fname, samples))
                print(f"  [{cls_idx}] {folder}/{fname} OK")
            except Exception as e:
                print(f"  [{cls_idx}] {folder}/{fname} SKIP: {e}")

    print(f"\nTotal test samples: {len(all_tests)}")

    # Write C header
    with open(OUT_FILE, 'w') as f:
        f.write("#ifndef TEST_BATCH_H\n#define TEST_BATCH_H\n\n")
        f.write("#include <stdint.h>\n\n")
        f.write(f"#define NUM_TEST_SAMPLES {len(all_tests)}\n")
        f.write(f"#define AUDIO_LEN {TARGET_LEN}\n\n")

        # Class labels
        f.write("typedef struct {\n")
        f.write("    const int16_t *audio;\n")
        f.write("    int expected_class;\n")
        f.write("    const char *filename;\n")
        f.write("} TestSample;\n\n")

        # Audio arrays
        for i, (cls_idx, cls_name, fname, samples) in enumerate(all_tests):
            f.write(f"static const int16_t test_audio_{i}[{TARGET_LEN}] = {{\n")
            for row in range(0, TARGET_LEN, 16):
                f.write("    ")
                for col in range(16):
                    idx = row + col
                    if idx < TARGET_LEN:
                        f.write(f"{samples[idx]},")
                        if col < 15:
                            f.write(" ")
                f.write("\n")
            f.write("};\n\n")

        # Test table
        f.write(f"static const TestSample test_samples[{len(all_tests)}] = {{\n")
        for i, (cls_idx, cls_name, fname, _) in enumerate(all_tests):
            f.write(f'    {{test_audio_{i}, {cls_idx}, "{cls_name}/{fname}"}},\n')
        f.write("};\n\n")
        f.write("#endif\n")

    print(f"Written to {OUT_FILE}")
    size_kb = os.path.getsize(OUT_FILE) / 1024
    print(f"File size: {size_kb:.0f} KB")

if __name__ == "__main__":
    main()
