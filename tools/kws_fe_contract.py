"""Executable FE-v0.1 host contract. NOT a production ABI2 hardware decoder."""
from dataclasses import dataclass, asdict
from hashlib import sha256
import json
from math import isqrt
from pathlib import Path
import struct


PROFILE = 1
FIELDS = (('opcode', 0, 8), ('profile', 8, 8), ('flags', 16, 8),
          ('src', 24, 4), ('dst', 28, 4), ('src_base', 32, 16),
          ('dst_base', 48, 16), ('count', 64, 16), ('table', 80, 8),
          ('param', 88, 8), ('reserved', 96, 32))


@dataclass(frozen=True)
class Descriptor:
    opcode: int
    profile: int = PROFILE
    flags: int = 0
    src: int = 0
    dst: int = 0
    src_base: int = 0
    dst_base: int = 0
    count: int = 0
    table: int = 0
    param: int = 0
    reserved: int = 0

    def encode(self):
        value = 0
        for name, offset, width in FIELDS:
            field = getattr(self, name)
            if type(field) is not int or not 0 <= field < (1 << width):
                raise ValueError(f'field out of range: {name}')
            value |= field << offset
        return value.to_bytes(16, 'little')

    @classmethod
    def decode(cls, raw):
        if not isinstance(raw, bytes) or len(raw) != 16:
            raise ValueError('descriptor must be exactly 16 bytes')
        value = int.from_bytes(raw, 'little')
        return cls(**{name: (value >> offset) & ((1 << width)-1)
                      for name, offset, width in FIELDS})


def canonical_program():
    # Buffer IDs: PCM=0, complex ping-pong workspace=1, power=2, Mel=3, A8=4.
    return [Descriptor(1, src=0, dst=1, count=480, table=1),
            Descriptor(2, src=1, dst=1, count=512, table=2),
            Descriptor(3, src=1, dst=2, count=257),
            Descriptor(4, src=2, dst=3, count=493, table=3),
            Descriptor(5, flags=1, src=3, dst=4, count=40, table=4, param=1)]


def preflight(program, *, pcm_addr, feature_addr, multiplier, shift,
              frame_count=101, pcm_bytes=32000, feature_bytes=4040):
    """Fail before DMA; numeric/asset binding additionally belongs to the host."""
    if not isinstance(program, bytes) or len(program) != 80:
        raise ValueError('five 128-bit FE descriptors required')
    actual = [Descriptor.decode(program[i:i+16]) for i in range(0, 80, 16)]
    if actual != canonical_program():
        raise ValueError('noncanonical FE-v0.1 program')
    for value, required in ((frame_count, 101), (pcm_bytes, 32000), (feature_bytes, 4040)):
        if type(value) is not int or value != required:
            raise ValueError('fixed profile geometry mismatch')
    if type(multiplier) is not int or not 1 <= multiplier < (1 << 31):
        raise ValueError('multiplier must be positive signed INT32')
    if type(shift) is not int or not 0 <= shift <= 63:
        raise ValueError('right shift must be 0..63')
    intervals = []
    for addr, length in ((pcm_addr, pcm_bytes), (feature_addr, feature_bytes)):
        if type(addr) is not int or addr <= 0 or addr % 8 or addr+length > (1 << 64):
            raise ValueError('invalid/alignment/wrapping byte address')
        intervals.append((addr, addr+length))
    if max(x[0] for x in intervals) < min(x[1] for x in intervals):
        raise ValueError('PCM and feature regions overlap')
    return {'descriptor_count': 5, 'frames': 101, 'pcm_beats': 4000,
            'feature_beats': 505, 'last_keep': 255}


def rne(value, shift):
    if type(shift) is not int or not 0 <= shift <= 63:
        raise ValueError('bad RNE shift')
    q, rem = divmod(abs(value), 1 << shift)
    if shift and (rem > (1 << (shift-1)) or (rem == (1 << (shift-1)) and q & 1)):
        q += 1
    return -q if value < 0 else q


def reflect_index(frame, sample):
    if not 0 <= frame <= 100 or not 0 <= sample < 480:
        raise ValueError('frame/sample outside fixed profile')
    index = frame*160 + sample - 256
    return -index if index < 0 else 31998-index if index >= 16000 else index


def _ceil_sqrt(value):
    root = isqrt(value)
    return root + (root*root != value)


def range_proof(window, real, imag, mel, log_lut):
    """Integer-only conservative energy bound for ALL allowed PCM16 inputs.

    At a butterfly stage: ||y||2 <= sqrt(2)*rho*||x||2 + 16.
    The +16 covers 256 complex rotations, <=0.5 error per component.
    sqrt(2) <= 46341/32768; rho <= 32769/32768, checked below.
    """
    if len(window) != 480 or any(not 0 <= w <= 32767 for w in window):
        raise ValueError('unsupported window')
    if len(real) != 256 or len(imag) != 256:
        raise ValueError('bad twiddle geometry')
    if any(r*r+i*i > 32769**2 for r, i in zip(real, imag)):
        raise ValueError('twiddle norm bound violated')
    if len(mel) != 257*40 or any(not 0 <= c <= 32767 for c in mel):
        raise ValueError('bad nonnegative Mel table')
    if len(log_lut) != 4096 or any(not 0 <= v <= 726817 for v in log_lut):
        raise ValueError('bad log LUT')
    bounds = [_ceil_sqrt(sum(w*w for w in window))]
    for _ in range(9):
        bounds.append((46341*32769*bounds[-1] + 32768**2-1)//32768**2 + 16)
    power_sum = bounds[-1]**2
    mel_bound = power_sum*max(mel)
    positive_bound = mel_bound+35184372
    exponent_max = positive_bound.bit_length()-1
    # Wider than reachable range, but proves the int32 log/int64 product choices.
    log_abs_bound = max(32706787, exponent_max*726817+max(log_lut)-32706787)
    product_bound = log_abs_bound*((1 << 31)-1)
    if bounds[-1] > (1 << 30) or positive_bound >= (1 << 63) or product_bound >= (1 << 63):
        raise ValueError('full-range arithmetic proof failed')
    return {'method':'integer conservative whole-FFT L2 bound, not sampled maxima',
            'stage_l2_ceil_bounds':bounds, 'whole_fft_power_sum_max':power_sum,
            'mel_max':mel_bound, 'mel_plus_epsilon_max':positive_bound,
            'log_abs_max':log_abs_bound, 'requant_product_abs_max':product_bound,
            'all_pcm16_inputs_safe_for_pinned_tables':True}


def load_tables(bundle_dir):
    """Read serialized tables, not regenerated floating-point approximations."""
    root = Path(bundle_dir)
    manifest = json.loads((root/'manifest.json').read_text(encoding='utf-8'))
    tensors = {}; hashes = {}
    codes = {'<i2': 'h', '<i4': 'i', '<i8': 'q', '<f4': 'f'}
    for entry in manifest['tensors']:
        path = root/entry['file']
        if path.resolve().parent != root.resolve():
            raise ValueError('table path escapes bundle')
        raw = path.read_bytes()
        h = sha256(raw).hexdigest()
        if len(raw) != entry['nbytes'] or h != entry['sha256']:
            raise ValueError('table hash/length mismatch')
        code = codes[entry['dtype']]
        tensors[entry['name']] = list(struct.unpack('<'+code*(len(raw)//struct.calcsize(code)), raw))
        hashes[entry['name']] = h
    return tensors, hashes


def schema():
    return {'status':'draft-host-contract-not-hardware-ABI', 'version':'0.1',
            'endianness':'little', 'descriptor_bytes':16,
            'fields':[{'name':n,'lsb':b,'width':w} for n,b,w in FIELDS],
            'program':[asdict(d) for d in canonical_program()]}
