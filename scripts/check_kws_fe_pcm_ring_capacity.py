"""Pure FE PCM address/credit model; never an RTL or numerical-golden PASS.

No model checkpoint, fixture, or HDL is loaded. Frozen-profile constants below
come from the FE-v0.1 framing and AXI64 contracts. This checks a proposed ring
with complete-burst reservations and conservative release only between frames.
"""
from __future__ import annotations

import argparse
import bisect
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import sys


PCM_SAMPLES = 16000
FRAME_COUNT = 101
WINDOW_SAMPLES = 480
FFT_SAMPLES = 512
HOP = 160
CENTER_OFFSET = 256
SAMPLES_PER_BEAT = 4
BYTES_PER_BEAT = 8
MAX_BURST_BEATS = 16
PAGE_BYTES = 4096
ROOT = Path(__file__).resolve().parents[1]
SCOPE = "pure_address_credit_lifetime_model_not_RTL_not_numeric_golden"


class ModelViolation(ValueError):
    """An independently checked address, ownership, or progress invariant."""


def require(ok, reason):
    if not ok:
        raise ModelViolation(reason)


def reflected_address(frame, sample):
    require(0 <= frame < FRAME_COUNT, "invalid frame")
    require(0 <= sample < WINDOW_SAMPLES, "padding must not read PCM")
    numerator = HOP * frame - CENTER_OFFSET + sample
    if numerator < 0:
        return -numerator
    if numerator >= PCM_SAMPLES:
        return 2 * PCM_SAMPLES - 2 - numerator
    return numerator


def retain_floor(frame):
    return max(0, HOP * frame - CENTER_OFFSET)


def burst_schedule(base_mod_4k):
    """Unchanged <=16-beat/4-KiB shape, independent of ring availability."""
    require(0 <= base_mod_4k < PAGE_BYTES and base_mod_4k % BYTES_PER_BEAT == 0,
            "unaligned base residue")
    address, received_words = base_mod_4k, 0
    ends, beats = [], []
    total_words = PCM_SAMPLES // SAMPLES_PER_BEAT
    while received_words < total_words:
        page_beats = (PAGE_BYTES - address % PAGE_BYTES) // BYTES_PER_BEAT
        count = min(MAX_BURST_BEATS, total_words - received_words, page_beats)
        require(1 <= count <= MAX_BURST_BEATS, "burst length")
        require(address % PAGE_BYTES + count * BYTES_PER_BEAT <= PAGE_BYTES,
                "burst crosses 4 KiB")
        address += count * BYTES_PER_BEAT
        received_words += count
        ends.append(received_words * SAMPLES_PER_BEAT)
        beats.append(count)
    require(sum(beats) == 4000 and ends[-1] == PCM_SAMPLES, "input conservation")
    return ends, beats


def checked_store(shadow, absolute, floor):
    """Payload is its absolute index, independent of physical ring address."""
    physical = absolute % len(shadow)
    old_absolute = shadow[physical]
    require(old_absolute is None or old_absolute < floor,
            f"early overwrite: old={old_absolute} new={absolute} floor={floor}")
    shadow[physical] = absolute


def run_frames(capacity, ends, windows, physical_shadow=False):
    """Fair service stutter-reduced to burst completion then frame consumption.

    The producer greedily reserves/commits unchanged bursts that fit. No frame
    releases any prefix until all its reads/responses have been consumed. This
    stronger frame-at-once readiness condition proves that an in-order consumer
    need not release a frame early to obtain any of that frame's missing data.
    """
    frontier, next_burst, peak, checked_reads = 0, 0, 0, 0
    shadow = [None] * capacity if physical_shadow else None
    for frame, reads in enumerate(windows):
        floor = retain_floor(frame)
        require(floor <= min(reads), "wrong floor releases current sample")
        while next_burst < len(ends) and ends[next_burst] - floor <= capacity:
            reserved_end = ends[next_burst]
            # Reservation uses the complete offered burst, not only R beats or
            # PCM lanes that have reached memory. AR wait does not drop credit.
            require(frontier <= reserved_end <= PCM_SAMPLES, "reservation bounds")
            if shadow is not None:
                for absolute in range(frontier, reserved_end):
                    checked_store(shadow, absolute, floor)
            frontier = reserved_end
            next_burst += 1
            peak = max(peak, frontier - floor)
        if max(reads) >= frontier:
            require(next_burst < len(ends), "missing data after final burst")
            return dict(completed=False, frame=frame, floor=floor,
                        committed_frontier=frontier, required_index=max(reads),
                        first_missing=next(a for a in reads if a >= frontier),
                        next_burst_end=ends[next_burst],
                        next_occupied=ends[next_burst] - floor, peak_occupancy=peak)
        if shadow is not None:
            for absolute in reads:
                require(floor <= absolute < frontier, "absolute read outside live range")
                require(shadow[absolute % capacity] == absolute,
                        "stale or overwritten physical slot")
                checked_reads += 1
    require(frontier == PCM_SAMPLES and next_burst == len(ends), "incomplete PCM load")
    return dict(completed=True, committed_samples=frontier,
                checked_reads=checked_reads, peak_occupancy=peak)


def expect_rejection(name, function, required_reason):
    try:
        function()
    except ModelViolation as exc:
        require(required_reason in str(exc), "negative failed for unexpected reason")
        return dict(name=name, rejected=True, reason=str(exc))
    raise ModelViolation("negative not rejected: " + name)


def evaluate():
    windows = [[reflected_address(f, n) for n in range(WINDOW_SAMPLES)]
               for f in range(FRAME_COUNT)]
    require(all(0 <= a < PCM_SAMPLES for reads in windows for a in reads),
            "reflected address range")
    future_minimum = PCM_SAMPLES
    for frame in reversed(range(FRAME_COUNT)):
        future_minimum = min(future_minimum, min(windows[frame]))
        require(retain_floor(frame) <= future_minimum, "wrong floor releases future sample")
    schedules = {base: burst_schedule(base) for base in range(0, PAGE_BYTES, BYTES_PER_BEAT)}
    worst = dict(required_capacity=0)
    for base, (ends, _) in schedules.items():
        for frame, reads in enumerate(windows):
            end = ends[bisect.bisect_left(ends, max(reads) + 1)]
            required = end - retain_floor(frame)
            if required > worst["required_capacity"]:
                worst = dict(required_capacity=required, base_mod_4k=base, frame=frame,
                             floor=retain_floor(frame), required_index=max(reads),
                             covering_burst_end=end)
    require(worst["required_capacity"] == 540, "aligned minimum changed")
    capacities = {}
    for capacity in (512, 539, 540, 543, 1024):
        failures, peak, shadow_reads, commits = [], 0, 0, 0
        for base, (ends, _) in schedules.items():
            result = run_frames(capacity, ends, windows, physical_shadow=capacity == 1024)
            peak = max(peak, result["peak_occupancy"])
            if not result["completed"]:
                failures.append(dict(base_mod_4k=base, **result))
            else:
                shadow_reads += result["checked_reads"]
                commits += result["committed_samples"]
        capacities[str(capacity)] = dict(passing_bases=512-len(failures),
            failing_bases=len(failures), peak_occupancy=peak,
            first_failure=failures[0] if failures else None,
            physical_shadow_reads=shadow_reads, completed_pcm_commits=commits)
    require([capacities[str(c)]["passing_bases"] for c in (512,539,540,543,1024)]
            == [64,448,512,512,512], "capacity sweep changed")
    require(capacities["1024"]["physical_shadow_reads"] == 512*101*480,
            "physical shadow read conservation")
    witness = run_frames(512, schedules[0xff8][0], windows)
    require(not witness["completed"] and witness["frame"] == 2
            and witness["floor"] == 64 and witness["committed_frontier"] == 516
            and witness["next_burst_end"] == 580, "512 deadlock witness changed")

    def wrong_floor():
        # Mutate release timing only; retain the original independent reads.
        floor = retain_floor(2)
        require(all(a >= floor for a in windows[1]), "wrong floor releases current sample")

    def early_overwrite():
        # Fill known live [64,516), then incorrectly admit the blocked burst.
        shadow = [None] * 512
        for absolute in range(64, 516):
            checked_store(shadow, absolute, 64)
        for absolute in range(516, 580):
            checked_store(shadow, absolute, 64)

    def assert_512_progress():
        require(witness["completed"], "capacity deadlock: frame2 needs next burst")

    negatives = [expect_rejection("wrong_floor", wrong_floor, "wrong floor"),
                 expect_rejection("early_overwrite", early_overwrite, "early overwrite"),
                 expect_rejection("512_deadlock", assert_512_progress, "capacity deadlock"),
                 expect_rejection("padding_read", lambda: reflected_address(0, 480), "padding"),
                 expect_rejection("invalid_frame", lambda: reflected_address(101, 0), "invalid frame")]
    # Exhaustively reject the remaining invalid seven-bit frame values and all
    # padding positions. These are oracle-domain checks, not RTL observations.
    for frame in range(101, 128):
        expect_rejection("invalid_frame", lambda f=frame: reflected_address(f, 0), "invalid frame")
    for frame in range(101):
        for sample in range(480, 512):
            expect_rejection("padding_read", lambda f=frame,n=sample: reflected_address(f,n), "padding")
    return dict(model_passed=True, rtl_passed=None, scope=SCOPE,
        assumptions=[
            "Fixed 16000-sample PCM job, 101 sequential frames; frame f reads reflect(160*f-256+n), n=0..479.",
            "Padding n=480..511 writes zero and makes no PCM request.",
            "Release floor is max(0,160*f-256), updated only after the previous frame and its sample responses retire.",
            "Every offered AR reserves its entire unchanged <=16-beat, non-crossing-4-KiB burst until commit/discard; one outstanding read burst.",
            "Under normal success, fair AXI and PCM services eventually accept/complete each offered transaction; stalls only insert finite stuttering.",
            "Producer and consumer have no additional circular arbitration dependency; outstanding response data are captured before slot reuse.",
            "Soft abort, bus errors, reset/flush, RTL widths, response latency and feature publication are outside this model and require independent RTL tests."
        ],
        profile=dict(pcm_samples=16000,frames=101,window_samples=480,padding_samples=32,
                     hop=160,center_offset=256,axi_bytes=8,max_burst_beats=16),
        checks=dict(aligned_bases=512,frames_per_base=101,frame_base_pairs=51712,
                    reflected_addresses_per_job=48480,padding_no_read_positions_per_job=3232,
                    invalid_frames_rejected=27,physical_shadow_samples_written=8192000,
                    physical_shadow_sample_reads=24821760),
        exact_aligned_minimum=worst, conservative_sufficient_capacity=543,
        conservative_bound="480 live samples + at most 63 extra reserved samples = 543; 8-byte alignment reduces maximum overshoot to 60, giving exact 540.",
        capacity_sweep=capacities,
        deadlock_512_base_0x1ff8=dict(base=0x1ff8,base_mod_4k=0xff8,**witness),
        burst_counts=sorted({len(beats) for _,beats in schedules.values()}),
        frame_ranges={str(f):dict(min=min(windows[f]),max=max(windows[f]),floor=retain_floor(f))
                      for f in (0,1,2,98,99,100)}, negatives=negatives)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path)
    args = parser.parse_args()
    script = Path(__file__).resolve()
    report = evaluate()
    report.update(script=str(script), script_sha256=hashlib.sha256(script.read_bytes()).hexdigest(),
                  python=sys.version, generated_at=datetime.now(timezone.utc).isoformat())
    directory = (args.output_dir or ROOT / "build" /
                 ("kws-fe-pcm-ring-capacity-" + datetime.now().strftime("%Y%m%d-%H%M%S-%f"))).resolve()
    require(directory.is_relative_to((ROOT / "build").resolve()) and directory != (ROOT / "build").resolve(),
            "report must use a fresh child of build")
    directory.mkdir(parents=True, exist_ok=False)
    path = directory / "report.json"
    path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"FE_PCM_RING_MODEL scope={SCOPE} bases=512 frames=101 exact_minimum=540 conservative=543 capacity1024=512/512 negative_rejections=5")
    print(str(path))
    print("report_sha256=" + hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
