import torch, json, re
import numpy as np

cp = torch.load(r'E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth', map_location='cpu', weights_only=False)
pth_w = cp['quantized_state_dict']['BCBlocks.0.0.f2.0.block.0.weight'].numpy().flatten()

with open(r'E:\vivado_pj\KWS\manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json') as f:
    d = json.load(f)
sd = [p for p in d['parameters'] if p['name']=='quantized_state_dict'][0]['value']
key = 'BCBlocks.0.0.f2.0.block.0.weight'
marker = f"'{key}': tensor("
idx = sd.find(marker)
s = idx + len(marker)
end = -1
for pat in ["), '", ")}", "),\n"]:
    p = sd.find(pat, s)
    if p >= 0 and (end < 0 or p < end): end = p
nums = [int(x) for x in re.findall(r'-?\d+', sd[idx:end+1])]
json_w = np.array(nums[-128:])  # 8*16=128

print(f"PTH shape: {pth_w.shape}, first 16: {pth_w[:16].tolist()}")
print(f"JSON count: {len(json_w)}, first 16: {json_w[:16].tolist()}")
print(f"Match: {np.array_equal(pth_w, json_w)}")

# Also check BN scale
pth_bn_s = cp['quantized_state_dict']['BCBlocks.0.0.f2.0.block.1.weight'].numpy()
pth_bn_scale = cp['quantization_info']['BCBlocks.0.0.f2.0.block.1.weight']['scale']
print(f"\nPTH BN weight (int8): {pth_bn_s.tolist()}")
print(f"PTH BN weight scale: {pth_bn_scale}")
print(f"PTH BN weight (float): {(pth_bn_s.astype(np.float64)/pth_bn_scale).tolist()}")
