import json, re, torch
PTH = r"E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth"
JSON = r"E:\vivado_pj\KWS\manual_true_quantized_8bit_model_1127_true_quant_8bit_all_parameters.json"

cp = torch.load(PTH, map_location='cpu', weights_only=False)
qi_pth = cp['quantization_info']

with open(JSON) as f: d = json.load(f)
qi_json_str = [p for p in d['parameters'] if p['name'] == 'quantization_info'][0]['value']

print(f"{'Key':50s} | {'PTH scale':>10} | {'JSON scale':>10} | {'Match':>5}")
print("-" * 85)
for key in sorted(qi_pth.keys())[:20]:
    pth_scale = qi_pth[key]['scale']
    m = re.search(rf"'{re.escape(key)}':\s*\{{'scale':\s*(\d+)", qi_json_str)
    json_scale = int(m.group(1)) if m else 'N/A'
    match = 'YES' if str(pth_scale) == str(json_scale) else 'NO'
    print(f"{key:50s} | {pth_scale:>10} | {json_scale:>10} | {match:>5}")
