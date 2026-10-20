"""framemachine: the schedule, the steps of a frame, the cycle rule and the execution; scripts/frame_plane.py end to
end. Expected values are worked out by hand from the definitions (the arithmetic is in the comments)."""
import importlib.util
import json
import sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(ROOT / "tests"))

from kwsnpu import bcresnet as bc  # noqa: E402
from kwsnpu import framemachine as fm  # noqa: E402
from kwsnpu import mapping as mp  # noqa: E402
from test_bcresnet import conv, toy  # noqa: E402

BUNDLE = ROOT / "bundle/bcresnet_w8a8_v1"
XP = ROOT / "results/exec_plane/exec_plane.json"
needs_bundle = pytest.mark.skipif(not (BUNDLE / "manifest.json").exists(), reason="needs the bundle under bundle/")
needs_inputs = pytest.mark.skipif(not (BUNDLE / "manifest.json").exists() or not XP.exists(),
                                  reason="needs the bundle under bundle/ (not in git) and results/exec_plane")
TEMPLATE = ROOT / "scripts/templates/frame_plane.html"

LEAN = dict(word=4, layout="cf", units=1, row_load=0, pipelined=False, ctl=1)
MATCHED = dict(word="N", layout="cf", units="M", row_load=0, pipelined=True, ctl=1)


def script():
    spec = importlib.util.spec_from_file_location("frame_plane", ROOT / "scripts/frame_plane.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def block_toy():
    # One residual block in small: input (1 channel, 2 rows, window of 4 frames)
    #   s    1 x 1 conv, s = 2 x + 1                       a single-frame function of the input
    #   t    1 x 3 conv of ones in time, zero padded       looks 1 frame ahead
    #   res  input + s + t
    #   gpool  mean over the 4 frames of the window: RNE(sum / 4)
    #   fc   1 x 1 conv to 2 channels: 2 p + 1 and -p
    one = dict(multiplier=1, shift=0)
    return toy((1, 2, 4), [
        ("s", "conv2d", ["input"], conv([[[[2]]]], [1], [1], [0])),
        ("t", "conv2d", ["input"], conv(np.ones((1, 1, 1, 3)), [0], [1], [0], padding=(0, 1))),
        ("res", "add", ["input", "s", "t"], dict(requants=[one] * 3, relu=False)),
        ("gpool", "avg_pool2d", ["res"], dict(kernel_size=[1, 4], stride=[1, 4], padding=[0, 0],
                                             requant=dict(multiplier=1, shift=2))),
        ("fc", "conv2d", ["gpool"], conv([[[[2]]], [[[-1]]]], [1, 0], [1, 1], [0, 0])),
    ])


FEAT = np.array([[1, 2, 3, 4, 5, 6, 7], [0, 0, 8, 0, -1, 2, 0]], np.int8)
# res[q] = x[q] + (2 x[q] + 1) + (x[q-1] + x[q] + x[q+1]) = 4 x[q] + 1 + x[q-1] + x[q+1], zero before the stream.
# The frame q needs x[q+1]: 7 input frames give the frames 0 .. 5.
#   row 0: 4+1+0+2, 8+1+1+3, 12+1+2+4, 16+1+3+5, 20+1+4+6, 24+1+5+7
#   row 1: 0+1+0+0, 0+1+0+8, 32+1+0+0, 0+1+8-1, -4+1+0+2, 8+1-1+0
RES = [[7, 13, 19, 25, 31, 37], [1, 9, 33, 8, -1, 8]]
# windows of 4 frames: sums row 0 64, 88, 112 -> / 4 = 16, 22, 28; row 1 51, 49, 48 -> 12.75, 12.25, 12 -> 13, 12, 12
# fc, channel then row: [2 p0 + 1, 2 p1 + 1, -p0, -p1]
LOGITS = [[33, 27, -16, -13], [45, 25, -22, -12], [57, 25, -28, -12]]


# ---------------------------------------------------------------- schedule

def test_schedule_hold_by_hand():
    b = block_toy()
    s = fm.schedule(b)
    assert (s["order"], s["decision"]) == (["s", "t", "res"], ["gpool", "fc"])
    assert (s["pool"], s["src"], s["window"]) == ("gpool", "res", 4)
    # only t looks ahead (1 frame); res waits for it
    assert s["lag"] == {"input": 0, "s": 0, "t": 1, "res": 1}
    # t computes its frame n - 1 from the input frames n - 2, n - 1, n: ages 2, 1, 0. res computes its frame n - 1:
    # the input and s are 1 frame ahead of it (age 1), t is not (age 0)
    assert s["reads"] == {"s": [("input", [0])], "t": [("input", [0, 1, 2])],
                          "res": [("input", [1]), ("s", [1]), ("t", [0])]}
    assert s["redo"] == {}
    # rings: the input 3 frames (t), s 2 (res), res the newest + the 4 of the window; t only its newest
    assert s["depth"] == {"input": 3, "s": 2, "t": 1, "res": 5}
    assert s["keeper"] == {"input": ("line", "t"), "s": ("delay", "res"), "res": ("window", "gpool")}
    # state = frames beyond the newest, 1 channel x 2 rows = 2 B per frame: 2 x 2 + 1 x 2 + 4 x 2 = 14 B
    rows = {r["tensor"]: (r["kind"], r["node"], r["bytes_per_frame"], r["frames"], r["bytes"])
            for r in fm.state_table(b, s)}
    assert rows == {"input": ("line", "t", 2, 2, 4), "s": ("delay", "res", 2, 1, 2),
                    "res": ("window", "gpool", 2, 4, 8)}


def test_schedule_recompute_by_hand():
    b = block_toy()
    s = fm.schedule(b, "recompute")
    # s is a single-frame function of the input, and the input is an input of the same add: s is computed again from
    # the delayed input frame. t is not delayed (same lag as the add), the input has no producer.
    assert s["redo"] == {"res": {"s": ("s", "input")}}
    assert s["reads"]["res"] == [("input", [1]), ("t", [0])]
    assert s["depth"] == {"input": 3, "s": 1, "t": 1, "res": 5}
    assert sum(r["bytes"] for r in fm.state_table(b, s)) == 12          # 14 - the 2 B of the ring of s
    with pytest.raises(ValueError):
        fm.schedule(b, "drop")


def test_recompute_needs_the_other_input_in_the_same_add():
    # s2 = 2 * (s) is a single-frame function of s, but s is not an input of the add: nothing delayed to compute it
    # from, so its ring stays
    one = dict(multiplier=1, shift=0)
    b = toy((1, 2, 4), [
        ("s", "conv2d", ["input"], conv([[[[2]]]], [1], [1], [0])),
        ("s2", "conv2d", ["s"], conv([[[[2]]]], [0], [1], [0])),
        ("t", "conv2d", ["input"], conv(np.ones((1, 1, 1, 3)), [0], [1], [0], padding=(0, 1))),
        ("res", "add", ["s2", "t"], dict(requants=[one] * 2, relu=False)),
        ("gpool", "avg_pool2d", ["res"], dict(kernel_size=[1, 4], stride=[1, 4], padding=[0, 0],
                                             requant=dict(multiplier=1, shift=2))),
    ])
    s = fm.schedule(b, "recompute")
    assert s["redo"] == {} and s["depth"]["s2"] == 2


def _block(extra, add_inputs):
    one = dict(multiplier=1, shift=0)
    return toy((1, 2, 4), [
        *extra,
        ("t", "conv2d", ["input"], conv(np.ones((1, 1, 1, 3)), [0], [1], [0], padding=(0, 1))),
        ("res", "add", add_inputs, dict(requants=[one] * len(add_inputs), relu=False)),
        ("gpool", "avg_pool2d", ["res"], dict(kernel_size=[1, 4], stride=[1, 4], padding=[0, 0],
                                             requant=dict(multiplier=1, shift=2))),
    ])


def test_recompute_only_of_a_conv():
    # a table is a single-frame function of the input too, but it is not run on the PE: its ring stays, and the
    # program and the machine can be built
    b = _block([("s", "lut", ["input"], dict(table=np.arange(256) - 128))], ["input", "s", "t"])
    s = fm.schedule(b, "recompute")
    assert s["redo"] == {} and s["depth"]["s"] == 2
    fm.program(b, mp.Geometry(4, 2), "recompute")
    _, proj, mach = fm.run(b, FEAT, mp.Geometry(4, 2), "recompute")
    # the table is the identity: res[q] = 2 x[q] + x[q-1] + x[q] + x[q+1]
    assert proj.tolist() == [[5, 10, 15, 20, 25, 30], [0, 8, 24, 7, -1, 5]]
    assert mach.state_bytes() == 14


def test_recompute_of_a_chain_keeps_what_the_recomputation_reads():
    # s = 2 x + 1 and s2 = 2 s are both delayed inputs of the add. s is computed again from the delayed input; s2
    # would have to be computed from a delayed s, which then has no ring: s2 keeps its frames.
    b = _block([("s", "conv2d", ["input"], conv([[[[2]]]], [1], [1], [0])),
                ("s2", "conv2d", ["s"], conv([[[[2]]]], [0], [1], [0]))], ["input", "s", "s2", "t"])
    s = fm.schedule(b, "recompute")
    assert s["redo"] == {"res": {"s": ("s", "input")}}
    assert (s["depth"]["s"], s["depth"]["s2"]) == (1, 2)
    # hold: input 2 frames + s 1 + s2 1 + res 4, of 2 B each = 16 B; recompute: without the ring of s
    assert sum(r["bytes"] for r in fm.state_table(b, fm.schedule(b, "hold"))) == 16
    assert sum(r["bytes"] for r in fm.state_table(b, s)) == 14
    # res[q] = x + (2 x + 1) + (4 x + 2) + x[q-1] + x + x[q+1] = 8 x[q] + 3 + x[q-1] + x[q+1]
    want = [[13, 23, 33, 43, 53, 63], [3, 11, 67, 10, -3, 18]]
    for policy in fm.POLICIES:
        assert fm.run(b, FEAT, mp.Geometry(4, 2), policy)[1].tolist() == want


def test_no_recompute_when_another_node_reads_the_tensor_late():
    # u, a 1 x 3 conv in time on s, reads past frames of s: the ring of s is needed anyway, computing s again for
    # the add would cost MAC and save nothing
    b = _block([("s", "conv2d", ["input"], conv([[[[2]]]], [1], [1], [0])),
                ("u", "conv2d", ["s"], conv(np.ones((1, 1, 1, 3)), [0], [1], [0], padding=(0, 1)))],
               ["input", "s", "t", "u"])
    s = fm.schedule(b, "recompute")
    assert s["redo"] == {} and s["depth"]["s"] == 3


def test_time_kernel_wider_than_the_declared_window_is_refused():
    # a 1 x 5 kernel around the frame the program is made for (window of 4 frames) leaves the window
    b = toy((1, 2, 4), [
        ("t", "conv2d", ["input"], conv(np.ones((1, 1, 1, 5)), [0], [1], [0], padding=(0, 2))),
        ("gpool", "avg_pool2d", ["t"], dict(kernel_size=[1, 4], stride=[1, 4], padding=[0, 0],
                                           requant=dict(multiplier=1, shift=2))),
    ])
    with pytest.raises(ValueError, match="leave the declared window"):
        fm.program(b, mp.Geometry(4, 2))
    with pytest.raises(ValueError, match="leave the declared window"):
        fm.FrameMachine(b, mp.Geometry(4, 2))


# ---------------------------------------------------------------- steps

def test_words_by_hand():
    # tensor of 2 channels x 3 rows x 5 frames; element (c, f, t) has index c * 15 + f * 5 + t. A frame is 6 bytes:
    # two 4-byte words, or one 8-byte word.
    c = mp.Conv("c", (2, 3, 5), 2)
    x = np.array([[2, 17, 7, 12, -1],        # (0,0,2) (1,0,2) (0,1,2) (0,2,2) and an idle lane
                  [26, 27, -1, -1, -1],      # (1,2,1) (1,2,2): the same byte of two frames
                  [-1, -1, -1, -1, -1]])
    # channel fastest, offset f * 2 + c: beat 0 -> 0, 1, 2, 4 = words 0 and 1; beat 1 -> offset 5 = word 1 of two
    # frames; beat 2 nothing. 2 + 2 + 0
    assert fm._words(c, x, 2, "cf", 4) == 4
    # frequency fastest, offset c * 3 + f: beat 0 -> 0, 3, 1, 2 = word 0; beat 1 -> offset 5 = word 1 of two frames
    assert fm._words(c, x, 2, "fc", 4) == 3
    # one word per frame: 1 + 2
    assert fm._words(c, x, 2, "cf", 8) == 3 and fm._words(c, x, 2, "fc", 8) == 3
    # the count does not depend on which frame the program calls the current one
    assert fm._words(c, x, 0, "cf", 4) == 4


def test_pe_steps_by_hand():
    # 1 x 1 conv, 4 -> 2 channels, one position, on a PE of 2 lanes x 2 columns: an output is 4 products, so it takes
    # two rows of 2 lanes. Row 0 holds the weights of the inputs 0, 1 and row 1 those of the inputs 2, 3 (4 cells
    # each); each row is visited for one beat and gives both columns.
    c = mp.Conv("c", (4, 1, 1), 2)
    full = np.zeros((2, 2), np.int64)
    plan = SimpleNamespace(geo=mp.Geometry(2, 2), seg=1, tiles=[full, full + 4],
                           runs=[(0, np.array([[0, 1]]), np.array([[0, 1]])),
                                 (1, np.array([[2, 3]]), np.array([[0, 1]]))])
    a, b = fm._pe_steps("c", c, plan, 0, 10, (("cf", 2), ("cf", 4)))
    # visit 0: 1 REUSE beat + its trigger, 2 lane bytes, 2 sums that start an output each, nothing finished.
    # The 4 input bytes are 2 words of 2 bytes, the visit reads one; or 1 word of 4 bytes. The layer is
    # 4 inputs x 2 outputs = 8 MAC, 4 in each visit (4 cells, one beat)
    assert a == dict(node="c", op="pe", run=0, row=10, beats=1, triggers=1, lanes=2, lanes_used=2, cols_used=2,
                     cells=4, sums=2, psum_adds=0, outputs=0, macs=4, words={"cf2": 1, "cf4": 1}, again=False)
    # visit 1: its 2 sums are added to the first two; both outputs are complete
    assert b == dict(node="c", op="pe", run=1, row=11, beats=1, triggers=1, lanes=2, lanes_used=2, cols_used=2,
                     cells=4, sums=2, psum_adds=2, outputs=2, macs=4, words={"cf2": 1, "cf4": 1}, again=False)
    # a narrower use of the PE: one lane, one column, 3 beats
    plan = SimpleNamespace(geo=mp.Geometry(2, 2), seg=1, tiles=[np.array([[0, -1], [-1, -1]])],
                           runs=[(0, np.array([[0, -1], [1, -1], [2, -1]]), np.array([[0, -1], [0, -1], [1, -1]]))])
    (s,) = fm._pe_steps("c", c, plan, 0, 0, (("cf", 4),))
    # 3 sums: output 0 twice (one partial-sum add), output 1 once; both finish in this visit
    assert (s["beats"], s["triggers"], s["lanes"], s["lanes_used"], s["cols_used"], s["cells"]) == (3, 1, 3, 1, 1, 1)
    assert (s["sums"], s["psum_adds"], s["outputs"]) == (3, 1, 2)
    assert s["macs"] == 3                                      # one cell with a weight, three beats


def test_pe_steps_of_a_segmented_readout_by_hand():
    # grouped 1 x 1 conv, 4 -> 2 channels in 2 groups: an output is 2 products. PE of 4 lanes x 2 columns read out
    # in 2 segments: lanes 0, 1 give the sums 0, 1 and lanes 2, 3 the sums 2, 3. Column 0 of every lane holds a
    # weight; one beat drives the four inputs and collects sum 0 as output 0 and sum 2 as output 1
    c = mp.Conv("g", (4, 1, 1), 2, groups=2)
    tile = np.array([[0, -1], [1, -1], [2, -1], [3, -1]])
    x = np.array([[0, 1, 2, 3]])
    plan = SimpleNamespace(geo=mp.Geometry(4, 2), seg=2, tiles=[tile], runs=[(0, x, np.array([[0, -1, 1, -1]]))])
    (s,) = fm._pe_steps("g", c, plan, 0, 0, (("cf", 2), ("cf", 4)))
    # the layer is 2 outputs x 2 inputs = 4 MAC; the 4 input bytes are one word of 4 bytes or two of 2
    assert s == dict(node="g", op="pe", run=0, row=0, beats=1, triggers=1, lanes=4, lanes_used=4, cols_used=2,
                     cells=4, sums=2, psum_adds=0, outputs=2, macs=4, words={"cf2": 2, "cf4": 1}, again=False)
    # the sum of the second segment is not collected: the two cells of lanes 2, 3 do no counted MAC
    plan.runs = [(0, x, np.array([[0, -1, -1, -1]]))]
    (s,) = fm._pe_steps("g", c, plan, 0, 0, (("cf", 4),))
    assert (s["sums"], s["outputs"], s["macs"], s["cols_used"], s["cells"]) == (1, 1, 2, 1, 4)


def test_program_of_the_toy():
    b = block_toy()
    geo = mp.Geometry(4, 2)
    steps, rows = fm.program(b, geo)
    nodes = [s["node"] for s in steps]
    # graph order, the running sum of the window, then the decision
    assert [n for i, n in enumerate(nodes) if i == 0 or nodes[i - 1] != n] == ["s", "t", "res", "gpool", "fc"]
    assert {s["node"]: s["op"] for s in steps} == {"s": "pe", "t": "pe", "res": "add", "gpool": "wsum", "fc": "pe"}
    assert rows == len({s["row"] for s in steps if s["op"] == "pe"})
    # every output is finished exactly once and written by the last visit of its node: 2, 2 and 2 x 2 elements
    for name, n in (("s", 2), ("t", 2), ("fc", 4)):
        mine = [s for s in steps if s["node"] == name]
        assert sum(s["outputs"] for s in mine) == n
        assert sum(s["sums"] - s["psum_adds"] for s in mine) == n
        assert [s["write"] for s in mine] == [None] * (len(mine) - 1) + [name]
        assert not any(s["again"] for s in mine)
    # t: 2 rows x 3 taps, every product has its own input byte
    assert sum(s["lanes"] for s in steps if s["node"] == "t") == 6
    add = next(s for s in steps if s["op"] == "add")
    # the add reads its 3 inputs of 2 bytes, scales each element once, writes 2
    assert (add["in_bytes"], add["requants"], add["lookups"], add["outputs"], add["write"]) == (6, 6, 0, 2, "res")
    assert add["reads"] == [("input", [1]), ("s", [1]), ("t", [0])]
    ws = next(s for s in steps if s["op"] == "wsum")
    # the running sum reads the newest frame and the one that leaves the window (age 4), 2 bytes each
    assert (ws["in_bytes"], ws["requants"], ws["outputs"], ws["reads"]) == (4, 2, 2, [("res", [0, 4])])

    tot = fm.totals(steps)
    assert (tot["pe_outputs"], tot["ew_outputs"], tot["written"]) == (8, 4, 12)
    assert (tot["ew_in_bytes"], tot["ew_requants"], tot["lookups"], tot["again_beats"]) == (10, 8, 0, 0)

    # recompute: the visits of s once more, directly before the add, reading the input frame of age 1 and writing no
    # ring; the add then reads the same 6 bytes
    redo, _ = fm.program(b, geo, "recompute")
    again = [s for s in redo if s.get("again")]
    first = [s for s in steps if s["node"] == "s"]
    assert len(again) == len(first) and len(redo) == len(steps) + len(first)
    assert [s["node"] for s in again] == ["s"] * len(again)
    assert all(s["reads"] == [("input", [1])] and s["write"] is None for s in again)
    assert redo[redo.index(again[-1]) + 1]["op"] == "add"
    tot2 = fm.totals(redo)
    assert tot2["written"] == 14 and tot2["again_beats"] == sum(s["beats"] + s["triggers"] for s in first)
    assert tot2["ew_in_bytes"] == 10


# ---------------------------------------------------------------- cycles

PE_STEP = dict(op="pe", cells=10, beats=5, triggers=1, outputs=6, words={"cf4": 7, "cf8": 3})
ADD_STEP = dict(op="add", in_bytes=9, requants=9, lookups=0, outputs=5)
LUT_STEP = dict(op="lut", in_bytes=4, requants=0, lookups=4, outputs=4)


def test_cost_lean_by_hand():
    geo = mp.Geometry(8, 2)
    pe, add, lut = fm.cost([PE_STEP, ADD_STEP, LUT_STEP], geo, LEAN)
    # a visit: 7 words read, 5 + 1 beats, 6 outputs through 1 unit, 6 bytes = 2 words written, 1 cycle of control
    assert pe == dict(weights=0, read=7, compute=6, requant=6, write=2, control=1, cycles=22)
    # an add: 9 bytes = 3 words, 9 scalings, 5 bytes = 2 words
    assert add == dict(weights=0, read=3, compute=0, requant=9, write=2, control=1, cycles=15)
    # a lookup of 4 bytes: 1 word, 4 lookups through the unit, 1 word
    assert lut == dict(weights=0, read=1, compute=0, requant=4, write=1, control=1, cycles=7)
    # rows loaded from a store: 10 cells = 3 words more per visit; the nodes outside the PE do not change
    pe, add, _ = fm.cost([PE_STEP, ADD_STEP, LUT_STEP], geo, dict(LEAN, row_load="cells"))
    assert (pe["weights"], pe["cycles"], add["cycles"]) == (3, 25, 15)


def test_cost_matched_by_hand():
    geo = mp.Geometry(8, 2)
    pe, add, lut = fm.cost([PE_STEP, ADD_STEP, LUT_STEP], geo, MATCHED)
    # words of 8 bytes, 2 units, the stages overlap. Visit: read 3, compute 6, re-quantise 6 / 2 = 3, write 1 ->
    # the 6 beats, + control
    assert pe == dict(weights=0, read=0, compute=6, requant=0, write=0, control=1, cycles=7)
    # add: read ceil(9 / 8) = 2, re-quantise ceil(9 / 2) = 5, write 1 -> 5
    assert add == dict(weights=0, read=0, compute=0, requant=5, write=0, control=1, cycles=6)
    # lookup: read 1, 4 / 2 = 2, write 1 -> 2
    assert lut == dict(weights=0, read=0, compute=0, requant=2, write=0, control=1, cycles=3)
    # loading a row is not overlapped: ceil(10 / 8) = 2 cycles before the visit
    (pe,) = fm.cost([PE_STEP], geo, dict(MATCHED, row_load="cells"))
    assert (pe["weights"], pe["cycles"]) == (2, 9)
    # a tie goes to the earliest stage: 6 words read and 6 beats are booked as reading
    (pe,) = fm.cost([dict(PE_STEP, words={"cf8": 6})], geo, MATCHED)
    assert (pe["read"], pe["compute"], pe["cycles"]) == (6, 0, 7)
    # a pipelined step never takes longer than the same step with its stages one after the other
    seq = fm.cost([PE_STEP, ADD_STEP, LUT_STEP], geo, dict(MATCHED, pipelined=False))
    assert [c["cycles"] for c in seq] == [3 + 6 + 3 + 1 + 1, 2 + 5 + 1 + 1, 1 + 2 + 1 + 1]


# ---------------------------------------------------------------- execution

@pytest.mark.parametrize("policy,state,macs", [("hold", 14, 62), ("recompute", 12, 74)])
@pytest.mark.parametrize("n,m", [(4, 2), (2, 1), (8, 4)])
def test_machine_on_the_toy_by_hand(policy, state, macs, n, m):
    b = block_toy()
    logits, proj, mach = fm.run(b, FEAT, mp.Geometry(n, m), policy)
    assert proj.tolist() == RES
    assert logits.tolist() == LOGITS
    assert (mach.lag, mach.state_bytes()) == (1, state)
    # MAC over the 7 frames: s (2 per frame) on every frame = 14; t (6 per frame) from the second frame on = 36;
    # fc (4) for 3 decisions = 12 -> 62. recompute: s once more for each of the 6 frames of res = 12 more
    assert mach.macs == macs


def test_machine_emits_nothing_before_the_first_window():
    b = block_toy()
    mach = fm.FrameMachine(b, mp.Geometry(4, 2))
    assert mach.projection() is None
    out = [mach.push(FEAT[:, k]) for k in range(7)]
    # the first window ends with frame 3, which needs input frame 4
    assert [o is None for o in out] == [True, True, True, True, False, False, False]
    assert out[4].dtype == np.int8 and out[4].tolist() == LOGITS[0]


def test_machine_follows_the_stream_not_the_window():
    # running the graph on the window of the frames 0 .. 3 pads frame 4 with zeros: res[3] = 16 + 1 + 3 + 0 = 20 and
    # 0 + 1 + 8 + 0 = 9. The machine waits for frame 4 instead (25 and 8), as stream execution does.
    b = block_toy()
    vals, _ = bc.run_integer(b, FEAT[None, None, :, :4].astype(np.int64))
    assert vals["res"][0, 0].tolist() == [[7, 13, 19, 20], [1, 9, 33, 9]]
    _, proj, _ = fm.run(b, FEAT, mp.Geometry(4, 2))
    assert proj[:, 3].tolist() == [25, 8]


@needs_bundle
def test_real_schedule_by_hand():
    b = bc.load_bundle(BUNDLE)
    hold, redo = fm.schedule(b), fm.schedule(b, "recompute")
    # look-ahead along the path: head 5 x 5 -> 2; temporal convs of dilation 1, 2, 4, 8 in 2, 2, 4, 4 blocks ->
    # 2 + 4 + 16 + 32 = 54; classifier depthwise 5 x 5 -> 2
    assert hold["lag"][hold["src"]] == 2 + 54 + 2 and hold["window"] == 101
    by_kind = {}
    for r in fm.state_table(b, hold):
        by_kind[r["kind"]] = by_kind.get(r["kind"], 0) + r["bytes"]
    # line: input 4 x 40; pooled vectors 2 d frames x C: 2 (2 x 8) + 2 (4 x 12) + 4 (8 x 16) + 4 (16 x 20) = 1,920;
    #       last residual 4 x 100 for the classifier depthwise
    # delay: d frames x C x F per waiting tensor: stage 0 3 x 160, stage 1 3 x 2 x 120, stage 2 7 x 4 x 80,
    #       stage 3 7 x 8 x 100 (the depthwise output of every block and the residual of every block but the last)
    # window: 101 x 32
    assert by_kind == {"line": 160 + 1920 + 400, "delay": 480 + 720 + 2240 + 5600, "window": 3232}
    # recompute: the depthwise output of every block that has a previous residual in the same add (all but the first
    # of a stage): 1 + 1 + 3 + 3 = 8 nodes, 160 + 240 + 3 x 320 + 3 x 800 = 3,760 B
    assert sum(len(v) for v in redo["redo"].values()) == 8
    assert sum(r["bytes"] for r in fm.state_table(b, redo)) == 14752 - 3760
    assert all(k.endswith("spatial_ssn") for v in redo["redo"].values() for k in v)


@pytest.fixture(scope="module")
def generated(tmp_path_factory):
    out = tmp_path_factory.mktemp("frame_plane")
    code = script().main(["--out", str(out), "--frames", "165"])
    return code, out


@needs_inputs
def test_script_end_to_end(generated):
    code, out = generated
    assert code == 0
    assert sorted(p.name for p in out.iterdir()) == ["bit_exact.csv", "builds.csv", "candidates.csv",
                                                     "frame_plane.html", "frame_plane.json", "frame_plane.md",
                                                     "schedule.csv", "state.csv", "steps.csv"]
    res = json.loads((out / "frame_plane.json").read_text(encoding="utf-8"))
    assert all(c["ok"] for c in res["checks"]) and len(res["checks"]) == 12
    # 165 frames: the first decision needs frame 58 + 101 - 1 = 158, so the frames 158 .. 164 give 7 decisions;
    # the pool input has 165 - 58 = 107 frames of 32 values
    assert len(res["runs"]) == 10
    for r in res["runs"]:
        assert (r["decisions"], r["decisions_differ"], r["values"], r["values_differ"]) == (7, 0, 107 * 32, 0)
        assert r["state_bytes"] == (14752 if r["policy"] == "hold" else 10992)
    summary = {r["policy"]: r for r in res["state_summary"]}
    assert (summary["hold"]["bytes"], summary["recompute"]["bytes"]) == (14752, 10992)
    # 5 candidates x 2 policies x 2 builds x 2 ways to hold the weights
    assert len(res["candidates"]) == 40
    for c in res["candidates"]:
        assert c["cycles"] == sum(c[k] for k in fm.CATEGORIES)
        assert c["weights"] == 0 or c["residency"] == "direct"
        # left out of the cycle rule. Parameters outside the tables: 24,936 - 3,072 = 21,864 B (bias 2,752,
        # multipliers and shifts 5,876 each, offsets 7,360), through 4-byte words 5,466 accesses, through
        # 16-byte words ceil(1366.5) = 1,367; two accesses per partial-sum add
        assert c["param_cycles"] == -(-21864 // c["word"]) and c["psum_cycles"] == 2 * c["psum_adds"]
        assert c["pe_share"] == pytest.approx(c["beats"] / c["cycles"], rel=1e-5)
    lean = next(c for c in res["candidates"]
                if (c["N"], c["M"], c["policy"], c["build"], c["residency"]) == (16, 4, "hold", "lean", "rows"))
    assert (lean["word"], lean["param_cycles"], lean["psum_cycles"]) == (4, 5466, 2 * 524)
    assert 2752 + 2 * 5876 + 7360 == 21864
    # the build grid: 5 candidates x 2 policies x 2 residencies x (5 word sizes x 4 unit counts x 2)
    assert len(res["sweep"]) == 5 * 2 * 2 * 40
    at = {(r["N"], r["M"], r["policy"], r["residency"], r["word"], r["units"], r["pipelined"]): r
          for r in res["sweep"]}
    for c in res["candidates"]:
        if c["build"] == "lean":                    # 4-byte words, 1 unit, one stage after the other
            assert at[c["N"], c["M"], c["policy"], c["residency"], 4, 1, 0]["cycles"] == c["cycles"]
    # more units only shorten the re-quantisation; overlapping changes neither the row loads nor the control
    a, b = at[16, 4, "hold", "direct", 4, 1, 0], at[16, 4, "hold", "direct", 4, 8, 0]
    assert all(a[k] == b[k] for k in ("weights", "read", "compute", "write", "control")) and b["requant"] < a["requant"]
    c = at[16, 4, "hold", "direct", 4, 1, 1]
    assert (c["weights"], c["control"]) == (a["weights"], a["control"]) and c["cycles"] < a["cycles"]


@needs_inputs
def test_page_is_filled_and_carries_no_local_path_or_values(generated):
    _, out = generated
    page = (out / "frame_plane.html").read_text(encoding="utf-8")
    assert "/*DATA*/null" not in page and "const D = {" in page
    for text in (page, (out / "frame_plane.md").read_text(encoding="utf-8"),
                 (out / "frame_plane.json").read_text(encoding="utf-8")):
        assert "/home/" not in text and str(ROOT) not in text
    data = json.loads(page.split("const D = ", 1)[1].split(";\n", 1)[0])
    # counts and names only: no tensor of the bundle is in the page
    assert set(data) == {"command", "facts", "config", "nodes", "step_fields", "ops", "categories", "base_categories",
                         "programs", "state", "state_summary", "lookahead", "redo", "candidates", "baseline", "runs",
                         "stream", "checks", "sweep", "pseudo"}
    # the pseudocode is the table of the scenario pages, with Chinese text for every line
    ps = data["pseudo"]
    assert set(ps["blocks"]) == set(data["ops"])
    assert {f"{b}.{r['id']}" for b, rows in ps["blocks"].items() for r in rows} <= set(ps["zh"]["lines"])
    prog = data["programs"]["16x4"]["hold"]
    assert len(prog["steps"]) == len(prog["reads"]) and all(len(s) == len(data["step_fields"]) for s in prog["steps"])


def test_template_holds_no_results():
    tpl = TEMPLATE.read_text(encoding="utf-8")
    assert tpl.count("/*DATA*/null") == 1
    # the numbers of the findings come from the data, never from the template
    for number in ("14,752", "14752", "10,992", "3,760", "36,849", "12,136", "24,956", "27,416", "58 帧", "61%"):
        assert number not in tpl
    assert "http://" not in tpl.replace("http://www.w3.org/2000/svg", "") and "https://" not in tpl


def test_script_reports_missing_inputs(tmp_path, capsys):
    assert script().main(["--bundle", str(tmp_path / "none"), "--out", str(tmp_path / "out")]) == 2
    assert "missing input" in capsys.readouterr().err
    assert not (tmp_path / "out").exists()
