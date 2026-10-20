"""kwsnpu.gapring: the gap ring and the mask ring against a plain ring.

The plain ring is the specification.  The toy traces are followed by hand in the comments; the random runs
compare every age after every append and poison the slots the model calls dead."""
import random
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from kwsnpu import gapring as gr  # noqa: E402

POISON = object()


def window(ring):
    return [ring.read(a) for a in range(ring.frames)]


def state(ring):
    return ring.h, ring.k, ring.f


def test_gap_ring_toy_trace_by_hand():
    # 4 slots, reset frame 0: one slot stands for the four reset frames
    r = gr.GapRing(4)
    assert state(r) == (0, 0, 3) and window(r) == [0, 0, 0, 0] and r.dead() == 3
    r.append("A")              # written to slot 1; the representative is now one slot back
    assert state(r) == (1, 1, 3) and window(r) == ["A", 0, 0, 0] and r.dead() == 2      # min(3, 4 - 1 - 1)
    r.append("B")
    assert state(r) == (2, 2, 3) and window(r) == ["B", "A", 0, 0] and r.dead() == 1
    r.append("B", repeat=True)  # the older gap sits at k = 2 = W - 2: it ends here, a new gap opens at the head
    assert state(r) == (2, 0, 1) and window(r) == ["B", "B", "A", 0] and r.dead() == 1
    r.append("B", repeat=True)
    assert state(r) == (2, 0, 2) and window(r) == ["B", "B", "B", "A"] and r.dead() == 2
    r.append("B", repeat=True)
    assert state(r) == (2, 0, 3) and window(r) == ["B"] * 4 and r.dead() == 3            # settled: one live slot
    r.append("B", repeat=True)  # nothing moves any more
    assert state(r) == (2, 0, 3) and (r.writes, r.copies) == (2, 0)
    r.append("C")              # the resume: one write into a dead slot, nothing restored
    assert state(r) == (3, 1, 3) and window(r) == ["C", "B", "B", "B"] and (r.writes, r.copies) == (3, 0)


def test_gap_ring_fallback_copies_once_on_four_slots():
    # the ring of the input: 4 frames, the producer repeats from the first unchanged frame on (count 1)
    r = gr.GapRing(4)
    r.append("A")                       # k = 1: the reset gap is still inside the window
    r.append("A", repeat=True)          # k = 1 < W - 2: copied like a computed frame
    assert state(r) == (2, 2, 3) and window(r) == ["A", "A", 0, 0] and (r.writes, r.copies) == (2, 1)
    r.append("A", repeat=True)          # k = 2 = W - 2: no copy
    assert state(r) == (2, 0, 1) and window(r) == ["A", "A", "A", 0] and (r.writes, r.copies) == (2, 1)
    assert gr.fallback_bound(4, 1) == 1 and gr.fallback_bound(4, 2) == 0 and gr.fallback_bound(101, 100) == 0
    assert gr.fallback_bound(16, 3) == 11 and gr.fallback_bound(16, 8, period=2) == 10   # 16 - 2 - 3; 16 - 2 - 4


def test_mask_ring_toy_trace_by_hand():
    r = gr.MaskRing(4)
    assert r.mask == [0, 0, 0] and window(r) == [0, 0, 0, 0] and r.dead() == 3
    r.append("A")
    assert r.mask == [1, 0, 0] and window(r) == ["A", 0, 0, 0] and r.dead() == 2
    r.append("A", repeat=True)
    assert r.mask == [0, 1, 0] and window(r) == ["A", "A", 0, 0] and r.writes == 1
    r.append("B")
    assert r.mask == [1, 0, 1] and window(r) == ["B", "A", "A", 0] and r.dead() == 1
    r.append("B", repeat=True)          # the reset frame leaves
    assert r.mask == [0, 1, 0] and window(r) == ["B", "B", "A", "A"] and r.dead() == 2 and r.writes == 2


def test_register_bits():
    assert gr.pointer_bits(1) == 0 and gr.pointer_bits(2) == 1 and gr.pointer_bits(101) == 7
    assert gr.register_bits(101, "gap") == dict(pointer=7, form=14, total=21)
    assert gr.register_bits(4, "gap") == dict(pointer=2, form=4, total=6)
    assert gr.register_bits(4, "mask") == dict(pointer=2, form=3, total=5)
    assert gr.register_bits(16, "plain") == dict(pointer=4, form=0, total=4)
    assert gr.register_bits(1, "gap")["total"] == 0


def poison(ring):
    """Overwrite every slot the model calls dead."""
    live = ring.frames - ring.dead()
    for p in range(live, ring.frames):
        ring.data[(ring.h - p) % ring.frames] = POISON


def drive(frames, count, p_same, hops, seed):
    """One random run: the input stays the same with probability p_same, the producer repeats when the input has
    been unchanged for `count` hops.  Returns (reads compared, runs of repeats, gap ring, mask ring)."""
    rng = random.Random(seed)
    plain, gap, mask = gr.PlainRing(frames), gr.GapRing(frames), gr.MaskRing(frames)
    total = sum(plain.read(a) for a in range(frames))
    sums = {id(gap): total, id(mask): total}
    newest, label, n, runs, in_run, reads = 0, 0, 0, 0, False, 0
    for hop in range(hops):
        n = n + 1 if hop and rng.random() < p_same else 0
        repeat = n >= count
        runs += repeat and not in_run
        in_run = repeat
        if not repeat:
            label += 1
            newest = label                                  # every computed frame is unique
        for ring in (gap, mask):
            delta, _ = gr.sum_update(ring, newest, repeat)
            sums[id(ring)] += delta
            ring.append(newest, repeat)
            poison(ring)
            assert 0 <= ring.h < frames
        plain.append(newest)
        assert 0 <= gap.k < max(frames, 1) and 0 <= gap.f < max(frames, 1)
        expected = [plain.read(a) for a in range(frames)]
        assert window(gap) == expected and window(mask) == expected
        assert sums[id(gap)] == sum(expected) == sums[id(mask)]
        reads += 2 * frames
    return reads, runs, gap, mask


@pytest.mark.parametrize("frames,hops", [(1, 1000), (2, 1000), (3, 1000), (4, 1000), (5, 1000), (8, 1000),
                                         (16, 1000), (101, 300)])
def test_rings_equal_the_plain_ring(frames, hops):
    reads = 0
    for count in (1, 2, 3, 7, 20, 120):
        for p_same in (0.5, 0.9, 0.98):
            got, runs, gap, mask = drive(frames, count, p_same, hops, seed=1000 * frames + 10 * count)
            reads += got
            assert mask.writes == gap.writes - gap.copies          # the mask ring writes computed frames only
            assert gap.copies <= runs * gr.fallback_bound(frames, count)
            if count >= frames - 2:
                assert gap.copies == 0
    assert reads == 6 * 3 * hops * 2 * frames


def test_settle_and_resume_on_the_longest_ring():
    # 101 slots: 106 computed frames (the reset gap has left after 101), 300 repeats, then one computed frame
    for cls in (gr.GapRing, gr.MaskRing):
        ring, plain = cls(101), gr.PlainRing(101)
        for i in range(1, 107):
            ring.append(i)
            plain.append(i)
        assert ring.dead() == 0 and window(ring) == window(plain)
        for _ in range(300):
            ring.append(106, repeat=True)
            plain.append(106)
            poison(ring)
        assert ring.dead() == 100 and ring.writes == 106 and window(ring) == [106] * 101
        ring.append(107)
        plain.append(107)
        poison(ring)
        assert ring.writes == 107 and ring.dead() == 99 and window(ring) == window(plain) == [107] + [106] * 100
        assert getattr(ring, "copies", 0) == 0


def test_gap_ring_copies_when_the_count_is_shorter_than_the_ring():
    # 5 computed frames after reset, then repeats: the reset gap is still inside the window, so the repeats are
    # copied until it has reached the last two positions: 101 - 2 - 5 = 94 copies; the mask ring copies nothing
    gap, mask, plain = gr.GapRing(101), gr.MaskRing(101), gr.PlainRing(101)
    for i in range(1, 6):
        for ring in (gap, mask, plain):
            ring.append(i)
    for _ in range(150):
        for ring in (gap, mask, plain):
            ring.append(5, repeat=True)
    assert gap.copies == 94 == gr.fallback_bound(101, 5) and gap.writes == 99 and mask.writes == 5
    assert window(gap) == window(mask) == window(plain)


def test_sum_update_reads():
    # a computed frame always reads the frame that leaves, also when the new frame reuses its slot (W = 1, 2)
    one = gr.GapRing(1, reset=3)
    assert gr.sum_update(one, 7, False) == (4, 1) and gr.sum_update(one, 3, True) == (0, 0)
    two = gr.GapRing(2, reset=1)
    two.append(2)                                           # window, newest first: [2, 1]
    assert gr.sum_update(two, 5, False) == (4, 1)           # 5 - 1: the sum goes from 3 to 7
    assert gr.sum_update(two, 2, True) == (1, 2)            # a repeat while the window is not uniform: 2 - 1
    two.append(2, repeat=True)                              # [2, 2]
    assert gr.sum_update(two, 2, True) == (0, 0)            # uniform: nothing is read
