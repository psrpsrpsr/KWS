"""
gen_kws_merged_roms.py
Merge body and classifier shared ROMs (conv1x1_weight_rom, conv1x1_bn_scale/bias)
into unified .coe files for kws_top Vivado project.

Layout:
  conv1x1_weight_rom: [0..735] body trans weights, [1024..1663] classifier conv1x1 weights
  conv1x1_bn_scale:   [0..55] body trans BN, [64..95] classifier BN
  conv1x1_bn_bias:    same layout as scale
"""

import os

script_dir = os.path.dirname(os.path.abspath(__file__))

def read_coe(path):
    vals = []
    reading = False
    with open(path) as f:
        for line in f:
            line = line.strip().rstrip(';').rstrip(',')
            if 'memory_initialization_vector' in line:
                reading = True; continue
            if reading and line: vals.append(line)
    return vals

def write_coe(path, vals, radix=16):
    with open(path, 'w') as f:
        f.write(f"memory_initialization_radix={radix};\nmemory_initialization_vector=\n")
        for i, v in enumerate(vals):
            f.write(v + (';\n' if i == len(vals)-1 else ',\n'))
    print(f"  {os.path.basename(path):45s}: {len(vals)} entries")

def main():
    print("Merging body + classifier shared ROMs...")

    # conv1x1_weight_rom: body[0..1023] + classifier[1024..2047]
    body_tw = read_coe(os.path.join(script_dir, "body_full_trans_weight.coe"))  # 1024
    cls_cw = read_coe(os.path.join(script_dir, "cls_conv1x1_weights.coe"))     # 1024
    merged_w = body_tw + cls_cw  # 2048 total
    write_coe(os.path.join(script_dir, "kws_conv1x1_weight.coe"), merged_w)

    # conv1x1_bn_scale: body[0..63] + classifier[64..95]
    body_bs = read_coe(os.path.join(script_dir, "body_full_trans_bn_scale.coe"))  # 64
    cls_bs = read_coe(os.path.join(script_dir, "cls_bn_scale.coe"))               # 32
    merged_bs = body_bs + cls_bs  # 96 -> pad to 128
    while len(merged_bs) < 128: merged_bs.append("0000")
    write_coe(os.path.join(script_dir, "kws_bn_scale.coe"), merged_bs)

    # conv1x1_bn_bias
    body_bb = read_coe(os.path.join(script_dir, "body_full_trans_bn_bias.coe"))
    cls_bb = read_coe(os.path.join(script_dir, "cls_bn_bias.coe"))
    merged_bb = body_bb + cls_bb
    while len(merged_bb) < 128: merged_bb.append("0000")
    write_coe(os.path.join(script_dir, "kws_bn_bias.coe"), merged_bb)

    print("\n=== Done ===")

if __name__ == "__main__":
    main()
