"""The fixed-point log-mel frontend (src/kwsnpu/frontend.py). Expected values are worked out by hand in the comments
or are the golden captures of the frontend spec bundle (bundle/, not in git; the tests that need it are skipped without
it). Nothing here is produced by the code under test."""
from pathlib import Path

import numpy as np
import pytest

from kwsnpu import frontend as fl

ROOT = Path(__file__).resolve().parents[1]
S = ROOT / "bundle/frontend_alternate"
needs_ref = pytest.mark.skipif(not (S / "frontend/manifest.json").exists()
                               or not (S / "golden20/manifest.json").exists(),
                               reason="needs the frontend bundle and golden20 under bundle/ (not in git)")


@pytest.fixture(scope="module")
def fe():
    return fl.load_frontend(S / "frontend")


@pytest.fixture(scope="module")
def golden():
    return fl.load_tensors(S / "golden20")[1]


def fake(left=256, right=256, hop=160, win=480, frames=101):
    pf = {"left_samples": left, "right_samples": right, "hop_length": hop, "window_length": win,
          "frame_count": frames, "zero_pad_right_per_frame": 32}
    return fl.Frontend({"padding_and_framing": pf}, {})


# ---------------------------------------------------------------- arithmetic helpers, hand values

def test_rne_ties_and_negatives():
    # p / 2**s: 5/2 = 2.5 -> 2 (tie, even), 7/2 = 3.5 -> 4, -5/2 = -2.5 -> -2, -7/2 = -3.5 -> -4
    assert fl.rne(np.array([5, 7, -5, -7]), 1).tolist() == [2, 4, -2, -4]
    # s = 2: 6/4 = 1.5 -> 2, 10/4 = 2.5 -> 2, -6/4 = -1.5 -> -2, -10/4 = -2.5 -> -2,
    #        9/4 = 2.25 -> 2, 11/4 = 2.75 -> 3, -9/4 = -2.25 -> -2, -11/4 = -2.75 -> -3
    assert fl.rne(np.array([6, 10, -6, -10, 9, 11, -9, -11]), 2).tolist() == [2, 2, -2, -2, 2, 3, -2, -3]
    # s = 15: 3 * 2**14 / 2**15 = 1.5 -> 2, 5 * 2**14 / 2**15 = 2.5 -> 2, one count off a tie rounds to nearest
    assert fl.rne(np.array([3 << 14, 5 << 14, (5 << 14) + 1, (5 << 14) - 1]), 15).tolist() == [2, 2, 3, 2]
    assert fl.rne(np.array([-3, 0, 4]), 0).tolist() == [-3, 0, 4]            # s = 0 is the identity


def test_requant_output_both_paths():
    # small path (product fits int64): 5 * 3 / 2 = 7.5 -> 8, -5 * 3 / 2 = -7.5 -> -8, 4 * 3 / 2 = 6
    out = fl._requant_output(np.array([5, -5, 4]), 3, 1)
    assert out.dtype == np.int8 and out.tolist() == [8, -8, 6]
    # large multiplier (the product reaches 2**62 and more, Python integers): L * 2**62 / 2**62 = L,
    # saturated to [-128, 127]; with shift 63 the values are L / 2: 1 -> 0.5 -> 0, 3 -> 1.5 -> 2, -3 -> -1.5 -> -2
    assert fl._requant_output(np.array([3, -3, 1000, -1000]), 1 << 62, 62).tolist() == [3, -3, 127, -128]
    assert fl._requant_output(np.array([1, 3, -3, -1]), 1 << 62, 63).tolist() == [0, 2, -2, 0]


def test_floor_log2_exact():
    # powers of two and their neighbours; 2**60 - 1 is rounded up to 2**60 by float64, the correction undoes it
    pos = np.array([1, 2, 3, 4, (1 << 40) - 1, 1 << 40, (1 << 40) + 1, (1 << 60) - 1, 1 << 60])
    assert fl.floor_log2(pos).tolist() == [0, 1, 1, 2, 39, 40, 40, 59, 60]


def test_lut_index_top_12_bits_after_leading_one():
    # e = 16, pos = 1 0xABC 0x7 (binary: leading one, 12 index bits 0xABC = 2748, 4 truncated bits 0x7)
    pos = (1 << 16) + (0xABC << 4) + 0x7
    assert pos == 109511
    assert int(fl.lut_index(np.int64(pos), np.int64(16))) == 0xABC == 2748
    # e = 12: no bits dropped, the index is the 12 bits below the leading one: 4096 + 5 -> 5
    assert int(fl.lut_index(np.int64(4096 + 5), np.int64(12))) == 5
    # e = 3, pos = 0b1011: bits after the leading one are 011, padded with zeros to 12 bits: 011000000000 = 1536
    assert int(fl.lut_index(np.int64(0b1011), np.int64(3))) == 1536
    # e = 0, pos = 1: no fraction bits, index 0
    assert int(fl.lut_index(np.int64(1), np.int64(0))) == 0


# ---------------------------------------------------------------- padding and framing, hand values

def test_reflect_index_hand():
    # n = 5 samples a b c d e (0..4); positions -2 .. 7 read: 2 1 | 0 1 2 3 4 | 3 2 1 (edge not repeated)
    assert fl.reflect_index(5, -2, 8).tolist() == [2, 1, 0, 1, 2, 3, 4, 3, 2, 1]
    assert fl.reflect_index(5, 3, 7).tolist() == [3, 4, 3, 2]                 # positions 3, 4, 5, 6
    assert fl.reflect_index(5, -4, 9).tolist() == [4, 3, 2, 1, 0, 1, 2, 3, 4, 3, 2, 1, 0]   # the widest range
    with pytest.raises(ValueError):
        fl.reflect_index(5, -5, 5)                                              # -(n - 1) = -4 is the first usable
    with pytest.raises(ValueError):
        fl.reflect_index(5, 0, 10)                                              # 2 n - 1 = 9 is the end


def test_frame_sample_ranges():
    # frame i covers [160 i - 256, 160 i - 256 + 480): frame 0 starts at -256, frame 1 at -96, frame 2 at 64
    assert fl.frame_starts(0, 3, 160, 256).tolist() == [-256, -96, 64]
    # frame 100 of a 1 s clip: start 15744, end 15744 + 480 = 16224 = 16000 + 224 (right reflection covers 224 <= 256)
    assert fl.frame_starts(100, 101, 160, 256).tolist() == [15744]
    assert 15744 + 480 == 16000 + 224


def test_stream_frame_count_hand():
    # (n + left + right - window) // hop + 1: 16000 -> (16000 + 512 - 480) // 160 + 1 = 100 + 1 (16032 / 160 = 100.2)
    assert fl.stream_frame_count(16000, fake()) == 101
    # two clips: 32032 // 160 = 200 (200.2) -> 201; 4890 clips: (78240000 + 32) // 160 = 489000 -> 489001
    assert fl.stream_frame_count(32000, fake()) == 201
    assert fl.stream_frame_count(4890 * 16000, fake()) == 489001


# ---------------------------------------------------------------- against the spec bundle and its golden captures

@needs_ref
@pytest.mark.parametrize("stage", fl.STAGES)
def test_golden_stages(fe, golden, stage):
    stages = {}
    out = fl.logmel(golden["frontend.00.pcm16"], fe, stages)
    want = golden[stage]
    assert np.asarray(stages[stage]).shape == want.shape
    assert np.array_equal(np.asarray(stages[stage]).astype(np.int64), want.astype(np.int64))
    assert np.array_equal(out[:, :, :, :], golden["network.input_int8"])


@needs_ref
def test_golden_pcm_aliases_and_framing(fe, golden):
    assert np.array_equal(golden["raw.pcm16"], golden["frontend.00.pcm16"])
    assert fe.framing == (256, 256, 160, 480, 101, 32)          # the manifest's own numbers


@needs_ref
def test_stream_of_one_clip_equals_golden(fe, golden):
    # a stream is reflect padded at its two ends only: one 16000-sample stream is the isolated-clip frontend
    for k in (0, 7):
        got = fl.logmel_stream(golden["frontend.00.pcm16"][k], fe)
        assert np.array_equal(got, golden["frontend.08.network_input_int8"][k, 0])


@needs_ref
def test_stream_interior_frames_equal_golden(fe, golden):
    # two clips back to back. Frame i reads samples [160 i - 256, 160 i + 224) of the stream. Clip 0 frames 0 .. 98
    # (window ends at 160 * 98 + 224 = 15904 <= 16000) read only clip 0 and its start padding: equal to golden
    # frames 0 .. 98 of clip 0. Stream frame 100 + k reads clip 1 samples [160 k - 256, 160 k + 224): inside clip 1
    # for k >= 2 (160 * 2 - 256 = 64 >= 0) and k <= 98, so equal to golden frame k of clip 1 for k = 2 .. 98.
    pcm = golden["frontend.00.pcm16"]
    feat = fl.logmel_stream(np.concatenate([pcm[0], pcm[1]]), fe)
    g = golden["frontend.08.network_input_int8"][:, 0]
    assert feat.shape == (40, 201)
    assert np.array_equal(feat[:, 0:99], g[0][:, 0:99])
    assert np.array_equal(feat[:, 102:199], g[1][:, 2:99])


@needs_ref
def test_stream_chunking_and_ranges(fe, golden):
    pcm = np.concatenate([golden["frontend.00.pcm16"][2], golden["frontend.00.pcm16"][3]])
    a = fl.logmel_stream(pcm, fe, chunk_frames=37)
    b = fl.logmel_stream(pcm, fe, chunk_frames=500)
    assert np.array_equal(a, b)
    # a sub-range of frames is the same columns
    assert np.array_equal(fl.logmel_stream(pcm, fe, 50, 123, chunk_frames=20), a[:, 50:123])
    with pytest.raises(ValueError):
        fl.logmel_stream(pcm, fe, 0, 202)
