import json
JSON_PATH = r"E:\vivado_pj\KWS\manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json"
with open(JSON_PATH) as f: d = json.load(f)

print("Top-level keys:", list(d.keys()))
print("\nParameters names:")
for p in d['parameters']:
    val = str(p['value'])[:200]
    print(f"  {p['name']}: {val[:150]}...")

# Check if there's input scale info
qi = [p for p in d['parameters'] if p['name'] == 'quantization_info'][0]['value']
# Search for anything related to input
import re
for pat in ['input', 'Input', 'activation', 'feature', 'scale_factor']:
    found = re.findall(rf'{pat}[^,]*scale[^,]*\d+', qi[:5000])
    if found: print(f"\n  Match '{pat}': {found[:3]}")

# Check if there's a global input_scale
if 'input_scale' in qi: print("\nFound input_scale in qi!")
if 'input_scale' in str(d): print("Found input_scale in d!")

# Print first 500 chars of quant_info
print(f"\n--- quant_info snippet ---\n{qi[:500]}")
