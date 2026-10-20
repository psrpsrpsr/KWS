"""Rings that do not store a run of equal frames: reference models of two dedicated forms of the ring buffer.

A ring holds the last W frames of one tensor; readers ask for a fixed age (0 = the newest).  When the producer of
the tensor is known to repeat its last frame (it was not computed: the input has been constant for the producer's
count), a plain ring still has to receive that frame.  The two forms below receive it without touching frame data.

  gap ring   W slots, a write pointer h and two registers: k = physical age of one representative slot, f = how
             many further logical frames that slot stands for (f = 0: no gap).  A read translates the logical age
             into a physical one; a repeat only moves f.  One gap can be open at a time: a repeat that arrives
             while an older gap is still inside the window is copied like a computed frame (the fallback), unless
             the older gap has reached the last two positions, where the repeat replaces it.
  mask ring  W slots, a write pointer and W - 1 bits: bit j says that the frames of logical age j - 1 and j lie in
             different slots.  The physical age is the number of set bits up to the logical age.  Any pattern of
             runs is represented and nothing is ever copied; the bits grow with W.

Both are exact for any sequence of frames as long as every frame announced as a repeat equals the newest one.
The comparisons and updates are written in the order a register of ceil(log2 W) bits allows (no k + f, no value
of W in a register).  Pure Python, no file access; frames are opaque objects.
"""
from __future__ import annotations

import math


def pointer_bits(frames):
    """Bits of a register that holds 0 .. frames - 1."""
    return math.ceil(math.log2(frames)) if frames > 1 else 0


def register_bits(frames, form):
    """Metadata bits of one ring of `frames` slots: dict(pointer, form, total).  A plain ring needs the pointer
    only (and can share it with rings of the same depth); `gap` adds k and f, `mask` adds frames - 1 bits."""
    p = pointer_bits(frames)
    extra = {"plain": 0, "gap": 2 * p, "mask": frames - 1}[form]
    return dict(pointer=p, form=extra, total=p + extra)


class PlainRing:
    """The reference: every frame is written, the slot of the oldest frame is reused."""

    def __init__(self, frames, reset=0):
        self.frames, self.data, self.h, self.writes = frames, [reset] * frames, 0, 0

    def append(self, frame, repeat=False):
        self.h = (self.h + 1) % self.frames
        self.data[self.h] = frame
        self.writes += 1

    def phys_age(self, age):
        return age

    def read(self, age):
        return self.data[(self.h - age) % self.frames]


class GapRing:
    """The gap ring.  It starts as `frames` copies of the reset frame held in one slot (f = frames - 1).
    `writes` counts frame writes, `copies` those of them that are fallback copies of a repeated frame."""

    def __init__(self, frames, reset=0):
        self.frames, self.data = frames, [reset] * frames
        self.h, self.k, self.f = 0, 0, frames - 1
        self.writes = self.copies = 0

    def phys_age(self, age):
        """Physical age of the slot that holds the frame of logical age `age`."""
        if self.f == 0 or age < self.k:
            return age
        return self.k if age - self.k <= self.f else age - self.f

    def read(self, age):
        return self.data[(self.h - self.phys_age(age)) % self.frames]

    def dead(self):
        """Slots no reader can reach.  They are contiguous: the physical ages above max(k, frames - 1 - f)."""
        return min(self.f, self.frames - 1 - self.k) if self.f else 0

    def append(self, frame, repeat=False):
        last = self.frames - 1
        if repeat and (self.f == 0 or self.k == 0):          # no gap yet, or the newest slot is the representative
            self.k = 0
            if self.f < last:
                self.f += 1
            return
        if repeat and self.k >= last - 1:                    # the older gap ends with this append: open a new one
            self.k, self.f = 0, 1
            return
        if repeat:
            frame = self.read(0)                             # fallback: read the newest frame before h moves
            self.copies += 1
        self.h = (self.h + 1) % self.frames
        self.data[self.h] = frame
        self.writes += 1
        if self.f:
            if self.k == last:
                self.k = self.f = 0                          # the representative was the slot just reused
            else:
                self.k += 1


class MaskRing:
    """The mask ring: `mask[j - 1]` is 1 when logical ages j - 1 and j lie in different slots."""

    def __init__(self, frames, reset=0):
        self.frames, self.data, self.h, self.writes = frames, [reset] * frames, 0, 0
        self.mask = [0] * (frames - 1)

    def phys_age(self, age):
        return sum(self.mask[:age])

    def read(self, age):
        return self.data[(self.h - self.phys_age(age)) % self.frames]

    def dead(self):
        return self.frames - 1 - sum(self.mask)

    def append(self, frame, repeat=False):
        self.mask = ([0 if repeat else 1] + self.mask)[:self.frames - 1]
        if repeat:
            return
        self.h = (self.h + 1) % self.frames
        self.data[self.h] = frame
        self.writes += 1


def sum_update(ring, frame, repeat):
    """What a running sum over the whole ring adds when `frame` is appended (call it before `append`): the new
    frame minus the frame that leaves.  On a repeat nothing is read when the newest and the oldest frame lie in
    the same slot.  On a computed frame the oldest is always read first: the new frame may reuse its slot.
    Returns (delta, frames read)."""
    oldest = ring.frames - 1
    if repeat:
        if ring.phys_age(0) == ring.phys_age(oldest):
            return 0, 0
        return ring.read(0) - ring.read(oldest), 2
    return frame - ring.read(oldest), 1


def fallback_bound(frames, count, period=1):
    """Most fallback copies of a gap ring per run of repeats, when the producer repeats from `count` unchanged
    input hops on and makes a frame every `period` hops: between two runs at least floor(count / period) frames
    are computed, and a gap that has reached the last two positions needs no copy."""
    return max(0, frames - 2 - count // period)
