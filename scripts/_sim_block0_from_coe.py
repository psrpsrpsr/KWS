"""Simulate Block 0 transition conv using actual .coe file values."""
import numpy as np

def to_signed(v, w):
    v = int(v) & ((1<<w)-1)
    return v - (1<<w) if v >= (1<<(w-1)) else v

def load_coe(path, width):
    vals = []
    reading = False
    with open(path) as f:
        for line in f:
            line = line.strip().rstrip(';').rstrip(',')
            if 'memory_initialization_vector' in line:
                reading = True; continue
            if reading and line:
                vals.append(to_signed(int(line, 16), width))
    return vals

def load_hex(path, width):
    vals = []
    with open(path) as f:
        for line in f:
            v = int(line.strip(), 16)
            if v >= (1 << (width-1)): v -= (1 << width)
            vals.append(v)
    return vals

sd = r'E:\vivado_pj\KWS\KWS_serial\scripts'

# Load .coe files
trans_w = load_coe(f'{sd}/body_full_trans_weight.coe', 8)
trans_bn_s = load_coe(f'{sd}/body_full_trans_bn_scale.coe', 16)
trans_bn_b = load_coe(f'{sd}/body_full_trans_bn_bias.coe', 16)

# Header output
hdr = load_hex(f'{sd}/dbg_header_expected.hex', 24)

print(f"trans_w first 32: {trans_w[:32]}")
print(f"trans_bn_s first 8: {trans_bn_s[:8]}")
print(f"trans_bn_b first 8: {trans_bn_b[:8]}")
print(f"hdr first 16: {hdr[:16]}")

BN_FR = 16

print(f"\nBlock 0 transition conv1x1 output (col=0, row=0, ch=0..7), BN_FR={BN_FR}:")
for co in range(8):
    r = co // 2
    is_odd = co % 2
    # ROM layout: round r -> even ch weights at r*2*16, odd at r*2*16+16
    w_offset = r * 2 * 16 + (16 if is_odd else 0)
    
    acc = np.int64(0)
    for ci in range(16):
        acc += np.int64(hdr[ci]) * np.int64(trans_w[w_offset + ci])
    
    bn_s = trans_bn_s[co]
    bn_b = trans_bn_b[co]
    
    bn_prod = int(acc) * int(bn_s)
    bn_shifted = bn_prod >> BN_FR
    bn_biased = bn_shifted + int(bn_b)
    result = max(0, min(bn_biased, (1<<23)-1))
    
    print(f"  ch{co}: acc={acc:>10}, bn_s={bn_s:>6}, bn_b={bn_b:>6}, shifted={bn_shifted:>8}, biased={bn_biased:>8}, result={result}")

# Now check: what would BN_FR=8 give?
print(f"\nSame with BN_FR=8 (OLD):")
for co in range(8):
    r = co // 2
    is_odd = co % 2
    w_offset = r * 2 * 16 + (16 if is_odd else 0)
    acc = np.int64(0)
    for ci in range(16):
        acc += np.int64(hdr[ci]) * np.int64(trans_w[w_offset + ci])
    bn_s = trans_bn_s[co]; bn_b = trans_bn_b[co]
    bn_shifted_8 = (int(acc) * int(bn_s)) >> 8
    bn_biased_8 = bn_shifted_8 + int(bn_b)
    result_8 = max(0, min(bn_biased_8, (1<<23)-1))
    print(f"  ch{co}: result_BN8={result_8}")
