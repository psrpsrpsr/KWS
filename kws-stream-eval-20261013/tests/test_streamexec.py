"""Stream execution of a bundle over a feature stream (src/kwsnpu/streamexec.py) and the scripts/stream_eval.py
analysis helpers. Hand-computed values are in the comments; the network checks use the golden captures of the
network bundle in bundle/ (not in git; skipped without it)."""
import importlib.util
from pathlib import Path

import numpy as np
import pytest

from kwsnpu import bcresnet as bc
from kwsnpu import frontend as fl
from kwsnpu import streamexec as se

ROOT = Path(__file__).resolve().parents[1]
S = ROOT / "bundle/frontend_alternate"
needs_ref = pytest.mark.skipif(not (S / "network/manifest.json").exists()
                               or not (S / "golden20/manifest.json").exists(),
                               reason="needs the network bundle and golden20 under bundle/ (not in git)")
_spec = importlib.util.spec_from_file_location("stream_eval", ROOT / "scripts" / "stream_eval.py")
sev = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(sev)


@pytest.fixture(scope="module")
def bundle():
    return bc.load_bundle(S / "network", verify=False)


@pytest.fixture(scope="module")
def golden():
    return fl.load_tensors(S / "golden20")[1]


# ---------------------------------------------------------------- running pool and its re-quantisation, hand values

def test_running_sum_hand():
    # rows are channels, columns time. Window 3:
    #   w0: ch0 1 + 2 + 3 = 6,  ch1 10 - 10 + 10 = 10
    #   w1: ch0 2 + 3 + 4 = 9,  ch1 -10 + 10 - 10 = -10
    #   w2: ch0 3 + 4 + 5 = 12, ch1 10 - 10 + 10 = 10
    x = np.array([[1, 2, 3, 4, 5], [10, -10, 10, -10, 10]])
    assert se.running_sum(x, 3).tolist() == [[6, 10], [9, -10], [12, 10]]
    assert se.running_sum(x, 5).tolist() == [[15, 10]]                         # window = length: one row
    assert se.running_sum(x, 1).tolist() == x.T.tolist()                       # window 1: the input
    # int8 input does not wrap: 4 * 127 = 508, 4 * -128 = -512
    y = np.array([[127] * 6, [-128] * 6], dtype=np.int8)
    assert se.running_sum(y, 4).tolist() == [[508, -512]] * 3


def test_pool_requant_hand():
    # multiplier 5, shift 4 (divide by 16): 8 * 5 / 16 = 2.5 -> 2 (tie, even), -2.5 -> -2, 24 * 5 / 16 = 7.5 -> 8,
    # 1000 * 5 / 16 = 312.5 -> saturates to 127, -1000 -> -128, 3 * 5 / 16 = 0.9375 -> 1
    acc = np.array([[8, -8, 24, 1000, -1000, 3]])
    assert se.pool_requant(acc, 5, 4).tolist() == [[2, -2, 8, 127, -128, 1]]


# ---------------------------------------------------------------- analysis helpers of the script, hand values

def test_run_widths_hand():
    # 4 clips of 4 decisions each (hop_clip 4), 13 decisions; labels: unknown(1), keyword 2, keyword 3, unknown.
    # Clip 1 (label 2): aligned decision 4 is right; the run covers decisions 2 .. 5 (1 and 6 differ): width 4.
    # Clip 2 (label 3): aligned decision 8 is wrong; within +-2 the right ones are 7 and 9 at the same distance, the
    # lower one (7) is taken: its neighbours 6 and 8 are wrong, width 1 (taking 9 would give 9 .. 11 = 3).
    pred = np.array([1, 1, 2, 2, 2, 2, 0, 3, 0, 3, 3, 3, 1])
    labels = np.array([1, 2, 3, 1])
    w, clips = sev.run_widths(pred, labels, span=2, hop_clip=4)
    assert clips.tolist() == [1, 2] and w.tolist() == [4, 1]
    # never right within +-2: width 0
    w, _ = sev.run_widths(np.zeros(9, int), np.array([1, 2, 1]), span=2, hop_clip=4)
    assert w.tolist() == [0]


def test_top_ties_and_categories():
    # rows: max 5 twice (tie), max 7 once, max -3 twice (tie), all equal (tie)
    lg = np.array([[5, 5, 1], [1, 7, 7 - 1], [-3, -3, -9], [0, 0, 0]])
    assert sev.top_ties(lg) == 3
    cm = np.zeros((12, 12), int)
    cm[0, 0], cm[0, 5], cm[1, 1], cm[1, 3], cm[4, 1], cm[4, 4], cm[4, 7] = 3, 1, 2, 4, 5, 6, 7
    # silence row: 3 right, 1 to a keyword; unknown: 2 right, 4 to a keyword; keyword class 4: 5 unknown, 13 keyword
    assert sev.category_confusion(cm).tolist() == [[3, 0, 1], [0, 2, 4], [0, 5, 13]]


# ---------------------------------------------------------------- the network bundle

@needs_ref
def test_pool_node_and_margin(bundle):
    node, src, window, mult, shift = se.pool_node(bundle)
    assert (node["name"], src, window) == ("classifier_pool", "classifier_project", 101)   # kernel [1, 101]
    assert se.margins(bundle) == (58, 58)          # the 58 frames of context per side found for the scratch run


@needs_ref
def test_pool_and_head_equal_golden(bundle, golden):
    # the golden classifier_project of each clip (101 frames) -> running sum -> re-quantisation must give the golden
    # classifier_pool, and the head must give the golden logits
    proj = golden["network.node.078.classifier_project"][:, :, 0, :]
    _, _, window, mult, shift = se.pool_node(bundle)
    pooled = np.concatenate([se.pool_requant(se.running_sum(p, window), mult, shift) for p in proj])
    assert np.array_equal(pooled, golden["network.node.079.classifier_pool"][:, :, 0, 0])
    assert np.array_equal(se.head_logits(bundle, pooled), golden["network.logits_int8"])
    assert np.array_equal(se.logits_from_projection(bundle, proj[3])[0], golden["network.logits_int8"][3])


@needs_ref
def test_stream_of_one_window_equals_golden(bundle, golden):
    # a stream of exactly 101 frames is zero padded only at its two ends, as the exported graph is: the one decision
    # is the golden logits; the window re-run of the same features (also inside a longer array) is too
    for k in (0, 5, 11):
        x = golden["network.input_int8"][k, 0]
        want = golden["network.logits_int8"][k]
        assert np.array_equal(se.stream_logits(bundle, x)[0], want)
        longer = np.concatenate([x, np.zeros((40, 17), np.int8)], axis=1)
        assert np.array_equal(se.window_logits(bundle, longer, [0])[0], want)


@needs_ref
def test_chunking_invariance(bundle):
    # any chunk size gives the same pool-input tensor and logits (the margin supplies the context)
    rng = np.random.default_rng(7)
    feat = rng.integers(-128, 128, size=(40, 260), dtype=np.int8)
    ref = se.project_stream(bundle, feat, chunk=260)
    for chunk in (61, 130):
        assert np.array_equal(se.project_stream(bundle, feat, chunk=chunk), ref)
    assert np.array_equal(se.project_stream(bundle, feat, chunk=64, first=70, last=199), ref[:, 70:199])
    # 260 frames -> 160 decisions of 101-frame windows
    assert se.logits_from_projection(bundle, ref).shape == (160, 12)
