import json, re
JSON_PATH = r"E:\vivado_pj\KWS\manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json"
with open(JSON_PATH) as f: d = json.load(f)
qi = [p for p in d['parameters'] if p['name'] == 'quantization_info'][0]['value']
sd = [p for p in d['parameters'] if p['name'] == 'quantized_state_dict'][0]['value']

# Find input quantization scale
for key in ['cnn_head.0.weight', 'input', 'cnn_head.0.input']:
    m = re.search(rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)", qi)
    if m: print(f"  {key}: scale={m.group(1)}")
    else: print(f"  {key}: not found in quant_info")

# Print all keys in quant_info
all_keys = re.findall(r"'([^']+)':\s*\{'scale':\s*(\d+)", qi)
print(f"\nAll quant scales ({len(all_keys)} entries):")
for k, s in all_keys[:20]:
    print(f"  {k}: scale={s}")
if len(all_keys) > 20:
    print(f"  ... and {len(all_keys)-20} more")

# Check the header weight values
marker = "'cnn_head.0.weight': tensor("
idx = sd.find(marker)
s = idx + len(marker)
end = sd.find("), '", s)
if end < 0: end = sd.find(")}", s)
nums = re.findall(r'-?\d+', sd[idx:end+1])
print(f"\nHeader weights: {len(nums)} numbers, first 10: {nums[:10]}")
print(f"  Range: [{min(int(x) for x in nums)}, {max(int(x) for x in nums)}]")
