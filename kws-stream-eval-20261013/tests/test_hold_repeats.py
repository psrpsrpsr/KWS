"""A held input on the exported network: every frame-level tensor repeats from the count that the structure gives
(its left context + 1 frames after the hold begins) until its right context before the hold ends, and the decision
repeats once the pool window lies inside that range. This is the property that stopping a node after a count of
identical input frames rests on. The input features are synthetic; the network bundle is in bundle/ (not in git;
skipped without it). Only equalities between columns are looked at, no value is printed or stored."""
from pathlib import Path

import numpy as np
import pytest

from kwsnpu import bcresnet as bc
from kwsnpu import streamexec as se

ROOT = Path(__file__).resolve().parents[1]
S = ROOT / "bundle/frontend_alternate"
needs_ref = pytest.mark.skipif(not (S / "network/manifest.json").exists(),
                               reason="needs the network bundle under bundle/ (not in git)")

ENTER, HOLD, EXIT = 150, 300, 150               # frames before the hold, of the hold, after it
LAG, WINDOW = 58, 101                           # spec: the decision waits for 58 frames (580 ms); pool of 101 frames


@pytest.fixture(scope="module")
def bundle():
    return bc.load_bundle(S / "network", verify=False)


def held_stream(seed, repeat_the_frame_before):
    """int8 features [40, ENTER + HOLD + EXIT], random except HOLD equal frames; (features, first, last) with
    first .. last the frames that are equal to each other."""
    rng = np.random.default_rng(seed)
    feat = rng.integers(-128, 128, size=(40, ENTER + HOLD + EXIT)).astype(np.int8)
    src = ENTER - 1 if repeat_the_frame_before else ENTER
    feat[:, ENTER:ENTER + HOLD] = feat[:, src:src + 1]
    return feat, src, ENTER + HOLD - 1


def repeats(y):
    """bool [T - 1]: entry i is True iff column i + 1 of y [..., T] equals column i."""
    return np.all(y[..., 1:] == y[..., :-1], axis=tuple(range(y.ndim - 1)))


def test_repeats_by_hand():
    y = np.array([[1, 1, 2, 2, 2], [0, 0, 0, 0, 1]])
    assert repeats(y).tolist() == [True, False, True, False]


@needs_ref
@pytest.mark.parametrize("seed, repeat_the_frame_before", [(1, False), (2, False), (3, True)])
def test_every_frame_level_tensor_repeats_from_its_count(bundle, seed, repeat_the_frame_before):
    feat, first, last = held_stream(seed, repeat_the_frame_before)
    nf = feat.shape[1]
    vals, _ = bc.run_integer(bundle, feat[None, None])
    ctx = bc.cumulative_context(bundle)
    checked = 0
    for name, c in ctx.items():
        if c is None or name not in vals or np.asarray(vals[name]).shape[-1] != nf:
            continue
        left, right = c
        same = repeats(np.asarray(vals[name]))
        # column t depends on the frames t - left .. t + right; it equals column t - 1 when the frames
        # t - left - 1 .. t + right are equal: t = first + left + 1 .. last - right, entries first + left .. of `same`
        assert same[first + left:last - right].all(), (left, right)
        assert not same[:ENTER - 2].all(), (left, right)          # the tensor does change while the input changes
        checked += 1
    assert checked >= 20

    # the input itself: frames first + 1 .. last repeat (HOLD - 1 of them, one more when the frame before is held)
    x = repeats(feat)
    assert x[first:last].all() and x.sum() == last - first and last - first == HOLD - 1 + repeat_the_frame_before

    # the tensor that feeds the pool has the largest context, LAG frames on each side: 2 * 58 + 1 = 117 frames
    _, src, window, _, _ = se.pool_node(bundle)
    assert ctx[src] == (LAG, LAG) and window == WINDOW
    assert max(sum(c) + 1 for c in ctx.values() if c is not None) == 117

    # decision w pools the columns w .. w + 100 of that tensor, so it depends on the frames w - 58 .. w + 158; it
    # equals decision w - 1 when the frames w - 59 .. w + 158 are equal: 218 frames, w = first + 59 .. last - 158.
    # With 300 equal frames that is 300 - 217 = 83 decisions (84 when the frame before is held too).
    logits = se.logits_from_projection(bundle, np.asarray(vals[src][0, :, 0, :]).astype(np.int8))
    assert logits.shape[0] == nf - WINDOW + 1
    d = np.all(logits[1:] == logits[:-1], axis=1)
    lo, hi = first + LAG + 1, last - (WINDOW - 1) - LAG
    assert hi - lo + 1 == HOLD - 217 + repeat_the_frame_before == 83 + repeat_the_frame_before
    assert d[lo - 1:hi].all()
