"""Fixed-point log-mel frontend (format ``bcresnet_fixed_logmel_frontend_v1``), PCM16 -> int8 [40, frames].

Everything numeric comes from the frontend bundle at run time (window, twiddles, bit reversal, mel matrix,
log LUT, ln2, epsilon, denominator, output multiplier and shift); the code only fixes the order of operations,
which is the one the bundle manifest states:

  reflect-pad the clip (edge sample excluded) -> 480-sample frames, hop 160 -> window (one RNE after the Q15
  product, saturated to int16) -> zero-extend to 512 -> bit reversal -> radix-2 DIT FFT (int32 state, one RNE
  after each complex multiply, no stage scaling) -> 257 bins -> power re^2 + im^2 (int64) -> mel matrix (int64)
  -> + epsilon -> floor-log2 and the top 12 mantissa bits after the leading one (LUT index, rest truncated) ->
  ln = e * ln2 + LUT[index] - 45 ln2 (Q20) -> sat_int8(RNE(ln * multiplier / 2**shift)).

Frame i of a stream covers samples [hop * i - left, hop * i - left + window) of the reflect-padded signal; with
left = 256 and window = 480 that is [160 i - 256, 160 i + 224) of the unpadded stream. A long stream is padded
by reflection only at its two ends (``logmel_stream``).

``logmel`` returns int8 [B, 1, 40, frames] (the network input); the intermediate stage tensors can be captured
under the names of the golden captures of the bundle.
"""
import json
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from . import bcresnet as bc

STAGES = ("frontend.01.frames_pcm16", "frontend.02.windowed512_pcm16", "frontend.03.fft_real_int32",
          "frontend.04.fft_imag_int32", "frontend.05.power_q30_int64", "frontend.06.mel_q45_int64",
          "frontend.07.log_mel_q20_int64", "frontend.08.network_input_int8")


def load_tensors(root, verify=True):
    """Read <root>/manifest.json and every tensor file; with verify, check size and sha256 of each file.
    Returns (manifest, {name: array})."""
    import hashlib
    root = Path(root)
    manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
    out = {}
    for t in manifest["tensors"]:
        raw = (root / t["file"]).read_bytes()
        if verify and (len(raw) != t["nbytes"] or hashlib.sha256(raw).hexdigest() != t["sha256"]):
            raise ValueError(f"tensor {t['name']} fails the size/sha256 check")
        out[t["name"]] = np.frombuffer(raw, dtype=t["dtype"]).reshape(t["shape"]).copy()
    return manifest, out


@dataclass
class Frontend:
    metadata: dict
    tensors: dict

    def c(self, name):
        return self.tensors[name]

    def scalar(self, name):
        return int(self.tensors[name])

    @property
    def framing(self):
        """(left, right, hop, window, frames per clip, zero pad per frame)."""
        p = self.metadata["padding_and_framing"]
        return (p["left_samples"], p["right_samples"], p["hop_length"], p["window_length"], p["frame_count"],
                p["zero_pad_right_per_frame"])


def load_frontend(root, verify=True):
    manifest, tensors = load_tensors(root, verify)
    if manifest["metadata"].get("frontend_format") != "bcresnet_fixed_logmel_frontend_v1":
        raise ValueError("not a bcresnet_fixed_logmel_frontend_v1 bundle")
    return Frontend(manifest["metadata"], tensors)


def rne(p, s):
    """p / 2**s rounded to nearest, ties to even; p int64 array, s >= 0 (arithmetic shift: floor for negatives)."""
    p = np.asarray(p, dtype=np.int64)
    if s == 0:
        return p
    q = p >> s
    r = p - (q << s)
    half = 1 << (s - 1)
    return q + ((r > half) | ((r == half) & ((q & 1) == 1)))


def reflect_index(n, lo, hi):
    """Source index in a signal of n samples of positions lo .. hi - 1 of its reflect-padded extension (the
    edge sample is not repeated: position -k reads sample k, position n - 1 + k reads sample n - 1 - k).
    A single reflection per side: -(n - 1) <= lo and hi <= 2 n - 1."""
    if lo < -(n - 1) or hi > 2 * n - 1:
        raise ValueError(f"reflect padding of {n} samples cannot cover positions {lo} .. {hi - 1}")
    i = np.abs(np.arange(lo, hi))
    return np.where(i > n - 1, 2 * (n - 1) - i, i)


def frame_starts(first, last, hop, left):
    """First sample (in the unpadded signal) of frames first .. last - 1."""
    return hop * np.arange(first, last) - left


def floor_log2(pos):
    """floor(log2(pos)) of positive int64 values, exact (the float estimate is corrected both ways)."""
    pos = np.asarray(pos, dtype=np.int64)
    e = np.floor(np.log2(pos.astype(np.float64))).astype(np.int64)
    e = np.where((np.int64(1) << e) > pos, e - 1, e)
    return np.where((np.int64(1) << (e + 1)) <= pos, e + 1, e)


def lut_index(pos, e, bits=12):
    """The `bits` bits after the leading one of pos (leading one at bit e); lower bits are truncated."""
    shifted = np.where(e >= bits, pos >> np.maximum(e - bits, 0), pos << np.maximum(bits - e, 0))
    return shifted & ((1 << bits) - 1)


def _requant_output(logq, mult, sh):
    """sat_int8(RNE(logq * mult / 2**sh)); int64 when the product provably fits, Python ints otherwise."""
    if int(np.abs(logq).max(initial=0)) * abs(mult) < 1 << 62:
        code = rne(logq * np.int64(mult), sh)
    else:
        code = bc.rshift_round(logq.astype(object) * mult, sh, "rne")
    return np.clip(np.asarray(code, dtype=object).astype(np.int64), -128, 127).astype(np.int8)


def _fft(w512, fe):
    """Radix-2 DIT FFT of int64 [..., N] (real input), int32-saturating butterflies, no scaling."""
    n = int(fe.metadata["fft"]["length"])
    re = w512[..., fe.c("fft.bit_reverse")].copy()
    im = np.zeros_like(re)
    wr, wi = fe.c("coeff.twiddle_real_q15").astype(np.int64), fe.c("coeff.twiddle_imag_q15").astype(np.int64)
    sat = lambda v: np.clip(v, -2 ** 31, 2 ** 31 - 1)
    m = 2
    while m <= n:
        h, step = m // 2, n // m
        a = (np.arange(0, n, m)[:, None] + np.arange(h)[None, :]).ravel()
        b = a + h
        k = np.tile(np.arange(h) * step, n // m)
        tr = rne(wr[k] * re[..., b] - wi[k] * im[..., b], 15)
        ti = rne(wr[k] * im[..., b] + wi[k] * re[..., b], 15)
        ar, ai = re[..., a], im[..., a]
        re[..., a], im[..., a] = sat(ar + tr), sat(ai + ti)
        re[..., b], im[..., b] = sat(ar - tr), sat(ai - ti)
        m *= 2
    return re[..., :n // 2 + 1], im[..., :n // 2 + 1]


def _logmel_frames(frames, fe, stages=None):
    """frames int64 [B, F, window] -> int8 [B, 1, 40, F]."""
    frames = np.asarray(frames, dtype=np.int64)
    w = np.clip(rne(frames * fe.c("coeff.hamming_q15").astype(np.int64), 15), -32768, 32767)
    w512 = np.concatenate([w, np.zeros(w.shape[:2] + (fe.framing[5],), np.int64)], axis=2)
    re, im = _fft(w512, fe)
    power = re * re + im * im
    mel = power @ fe.c("coeff.mel_q15").astype(np.int64)                           # [B, F, 40]
    pos = mel + fe.scalar("constant.epsilon_mel_q45")
    e = floor_log2(pos)
    idx = lut_index(pos, e)
    logq = e * fe.scalar("constant.ln2_q20") + fe.c("coeff.log_mantissa_lut_q20").astype(np.int64)[idx] \
        - fe.scalar("constant.mel_log_denominator_q20")
    out = _requant_output(logq, fe.scalar("requant.output_multiplier"), fe.scalar("requant.output_shift"))
    out = out.transpose(0, 2, 1)[:, None]
    if stages is not None:
        stages.update(dict(zip(STAGES, (frames, w512, re, im, power, mel, logq, out))))
    return out


def logmel(pcm, fe, stages=None):
    """pcm int16 [B, n] (n = 16000 for the network) -> int8 [B, 1, 40, frames]; `stages`, if a dict, is filled
    with the eight intermediate tensors (names in STAGES)."""
    pcm = np.asarray(pcm)
    left, right, hop, win, nfr, _ = fe.framing
    n = pcm.shape[1]
    src = reflect_index(n, -left, n + right)
    padded = pcm.astype(np.int64)[:, src]
    idx = hop * np.arange(nfr)[:, None] + np.arange(win)[None, :]
    return _logmel_frames(padded[:, idx], fe, stages)


def stream_frame_count(n, fe):
    """Number of frames of a stream of n samples, padded by `left` and `right` reflected samples."""
    left, right, hop, win, _, _ = fe.framing
    return (n + left + right - win) // hop + 1


def logmel_stream(pcm, fe, first=0, last=None, chunk_frames=2000):
    """Frames first .. last - 1 of a 1-D PCM stream as int8 [40, last - first]; the stream is reflect-padded only
    at its two ends, every frame sees the real neighbouring samples. Chunking does not change the values."""
    pcm = np.asarray(pcm)
    left, right, hop, win, _, _ = fe.framing
    n = len(pcm)
    nf = stream_frame_count(n, fe)
    last = nf if last is None else last
    if not 0 <= first <= last <= nf:
        raise ValueError(f"frames {first}..{last} outside 0..{nf}")
    out = np.zeros((40, last - first), np.int8)
    for a in range(first, last, chunk_frames):
        e = min(last, a + chunk_frames)
        lo = hop * a - left
        src = reflect_index(n, lo, hop * (e - 1) - left + win)
        seg = pcm[src].astype(np.int64)
        idx = hop * np.arange(e - a)[:, None] + np.arange(win)[None, :]
        out[:, a - first:e - first] = _logmel_frames(seg[idx][None], fe)[0, 0]
    return out
