"""One decision period (hop) of a network on the reference CIM macro.

mapping.py describes one layer over some output frames. An always-on network repeats a decision every `hop`
frames, so this module adds the time axis: the frames every layer computes per hop, the row visits that follow,
the rows that have to be rewritten when fewer rows are resident than the network has tiles, the clock the period
needs, and an order-of-magnitude power and area split.

Vocabulary (kept apart from T17, docs/design/memory_cim_forms.md, where "residency" is one fraction of the weights
and "granularity" is storage rounding):
  hop            frames between two decisions
  mode           which output frames a layer computes per hop
                   window           every frame of the window
                   reuse_hold       bcresnet.reuse_schedule "hold": frames equal to a frame of the previous window
                                    are not computed again (bit-exact on the reference integer engine, hops 1
                                    and 10: tests/test_bcresnet.py::test_real_reuse_replay; here the programs of
                                    the remaining frames are counted and coverage-checked, not replayed)
                   reuse_recompute  bcresnet.reuse_schedule "recompute"
                   stream           `hop` frames no window edge reaches: the steady state of a frame-by-frame
                                    network (its accuracy is a prediction, see docs/design/bcresnet1_workload.md)
  visit          one run of a tile on a macro: RELOAD beats (one per trigger) and REUSE beats
  row residency  `capacity` row images stay in CIM rows between visits; a visit to another image first writes it
                 from a backing store through the global write port (N / 2 beats)

hop_frames and mode_memory read a BC-ResNet export (bcresnet.Bundle); everything else takes mapping programs of any
network.

Cost model. Every energy, leakage and area constant is a parameter of the `assumed` block of configs/memcim.json
(memcim.param_values) and none is a measured value, so hop_power shows orders of magnitude and break-even conditions,
not a silicon prediction. The reference macro shares its N x M multipliers among the R rows, so its compute is
priced with T17's near-memory constants (mac_pj, pe_idle_frac, mac_area_um2) and only its cells with the DCIM
ratios (dcim_leak_over_sram, dcim_area_over_sram). Not costed: add, LUT, pool and requant operators, bias and
requant parameter reads, retention entry and exit, the controller, the clock tree, the bus and the host.
"""
import heapq
import math

import numpy as np

from . import bcresnet as bc
from . import mapping as mp
from . import memcim as mc

MODES = ("window", "reuse_hold", "reuse_recompute", "stream")
POLICIES = ("opt", "lru")
XIN_READS = ("driven", "unique")
STORE_DUTY = ("hop", "own")
BACKING = ("weights", "rows")
# the T17 parameters hop_power reads, and the role each prices in the reference macro
COST_KEYS = {
    "mac_pj": "one product of a cell that holds a weight and sees an input",
    "pe_idle_frac": "a multiplier position in a REUSE beat without a useful product, as a share of mac_pj",
    "sram_read_pj_per_bit_8kb": "row -> S1 read, backing-store read, activation read",
    "sram_size_exp": "size scaling of those reads",
    "sram_min_bank_kb": "smallest bank of that scaling; prices the row -> S1 read while R x R bits are fewer",
    "bank_kb": "largest store read as one bank; the bank that is active under banked retention",
    "reg_pj_per_bit": "loading one bit into the S1 latches",
    "cim_write_pj_per_bit": "global write of one bit into a row",
    "sram_write_over_read": "activation write / read",
    "sram_leak_active_pw_per_bit": "HD cell, active",
    "sram_leak_ret_pw_per_bit": "HD cell, retention",
    "ull_leak_active_pw_per_bit": "ULL cell, active",
    "ull_leak_ret_pw_per_bit": "ULL cell, retention",
    "dcim_leak_over_sram": "leakage of a bit in the macro's rows / a compiled bit of the same class",
    "nn_retention": "1: compiled stores go to retention outside the duty",
    "cim_retention": "1: the macro's rows do too",
    "banked_retention": "1: during the duty only the accessed bank and the macro computing are active",
    "logic_leak_pw_per_um2": "multipliers, S1, S2 and adder trees while powered",
    "cim_logic_gating": "share of the logic of the macros not computing that is off during the duty",
    "gated_logic_residual": "leakage of that logic when off / when on",
    "temp_leak_factor": "leakage at temperature / leakage at 25 C",
    "sram_area_um2_per_bit": "compiled bit",
    "dcim_area_over_sram": "bit in the macro's rows / compiled bit",
    "mac_area_um2": "one multiplier position (S1 byte, 8 x 8 multiplier, S2, adder-tree share)",
}


# ---------------------------------------------------------------- frames per hop

def hop_frames(bundle, mode, hop):
    """{conv or SSN node: the output frames it computes per hop}. Nodes after the window pool run once per decision
    in every mode. `stream` takes `hop` consecutive frames in the middle of the window."""
    if mode not in MODES:
        raise ValueError(f"mode {mode!r}, expected one of {MODES}")
    if hop < 1:
        raise ValueError("hop must be at least one frame")
    shapes, ctx = bc.infer_shapes(bundle), bc.cumulative_context(bundle)
    sched = bc.reuse_schedule(bundle, hop, mode[len("reuse_"):])["tensors"] if mode.startswith("reuse_") else {}
    out = {}
    for node in bundle.nodes:
        if node["op"] not in bc.CONV_OPS:
            continue
        name = node["name"]
        t = shapes[name][2]
        if mode == "window" or ctx[name] is None:
            out[name] = tuple(range(t))
        elif mode == "stream":
            n = min(hop, t)
            out[name] = tuple(range((t - n) // 2, (t - n) // 2 + n))
        else:
            out[name] = tuple(sched[name]["computed"])
    return out


def mode_memory(bundle, mode, hop, causal=False):
    """int8 activation bytes of a mode. state_bytes are kept between two decisions (reuse: the held frames; stream:
    line, delay and pool buffers of bcresnet.streaming_buffers, without the delay buffers when causal). work_bytes
    is the peak of the tensors alive while one hop is computed in graph order: whole windows for window and reuse
    (for reuse an upper bound, held frames are counted in both), `hop` frames per tensor for stream. The network
    input, the front end's feature buffer, is counted in no mode's state."""
    if mode not in MODES:
        raise ValueError(f"mode {mode!r}, expected one of {MODES}")
    if mode == "stream":
        shapes, ctx = bc.infer_shapes(bundle), bc.cumulative_context(bundle)
        batch = {k: c * f * min(hop, t) for k, (c, f, t) in shapes.items()
                 if k == bundle.input_name or ctx.get(k) is not None}
        work, _ = bc.window_liveness(bundle, size_override=batch)
        return dict(state_bytes=sum(b["bytes"] for b in bc.streaming_buffers(bundle, causal)), work_bytes=work)
    work, _ = bc.window_liveness(bundle)
    state = 0 if mode == "window" else bc.reuse_schedule(bundle, hop, mode[len("reuse_"):])["state_bytes"]
    return dict(state_bytes=state, work_bytes=work)


def hop_plans(convs, geo, frames=None, dw="packed", objective="beats"):
    """One mapping program per layer for the frames it computes per hop (frames: {layer: frames}; a layer that is
    not listed computes all its frames)."""
    frames = frames or {}
    return [mp.map_layer(c, geo, frames=frames.get(c.name), dw=dw, objective=objective) for c in convs]


# ---------------------------------------------------------------- visits and row residency

def visits(plans):
    """Row images in the order one hop visits them: [((layer, tile), REUSE beats)]."""
    return [((k, t), len(x_idx)) for k, plan in enumerate(plans) for t, x_idx, _ in plan.runs]


def _row_changes(images):
    """The visits that select another row image than the visit before them, the sequence being repeated forever."""
    return [k for i, k in enumerate(images) if k != images[i - 1]] if len(set(images)) > 1 else []


def row_writes(images, capacity, policy="opt", passes=4096):
    """Rows written per pass when the visit sequence `images` repeats forever and `capacity` row images are
    resident. policy "opt" replaces the image whose next visit is farthest away (Belady): the sequence is fixed at
    compile time, and for this sequence of these images no replacement order writes fewer rows. Other tiles (rows
    shared between layers, rows read at taps) or another visit order are another sequence and can write fewer;
    mapexec.lower does not implement this policy. "lru" replaces the image visited longest ago, as a cache
    without that knowledge would. Passes are simulated until the resident images at the end of a pass repeat, and
    the average over that cycle is exact; without a repeat within `passes` passes the second half is averaged.
    T images visited once each in a fixed order: opt writes T (T - C) / (T - 1) rows per pass, lru writes T."""
    if policy not in POLICIES:
        raise ValueError(f"policy {policy!r}, expected one of {POLICIES}")
    if capacity < 1:
        raise ValueError("capacity must be at least one row")
    if len(set(images)) <= capacity:
        return 0.0
    seq = _row_changes(images)
    ids = {k: i for i, k in enumerate(dict.fromkeys(seq))}
    seq = [ids[k] for k in seq]
    n = len(seq)
    gap, nxt = [0] * n, {}                               # visits until the same image comes again
    for i in range(2 * n - 1, -1, -1):
        if i < n:
            gap[i] = nxt[seq[i]] - i
        nxt[seq[i % n]] = i
    key, heap = {}, []                                   # resident image -> its heap key; the smallest key leaves
    seen, misses = {}, [0]                               # resident images at a pass end -> pass; misses so far
    for done in range(1, passes + 1):
        base, m = (done - 1) * n, misses[-1]
        for i, k in enumerate(seq):
            if k not in key:
                m += 1
                if len(key) == capacity:
                    while True:
                        v, old = heapq.heappop(heap)
                        if key.get(old) == v:            # entries of earlier visits are stale
                            del key[old]
                            break
            key[k] = -(base + i + gap[i]) if policy == "opt" else base + i
            heapq.heappush(heap, (key[k], k))
        misses.append(m)
        state = tuple(sorted(key, key=key.get))          # opt: the set decides; lru: with its order of last visits
        if state in seen:
            return (m - misses[seen[state]]) / (done - seen[state])
        seen[state] = done
        if len(heap) > 8 * (capacity + n):
            heap = [(v, k) for k, v in key.items()]
            heapq.heapify(heap)
    return (misses[-1] - misses[passes // 2]) / (passes - passes // 2)


def shared_rows(plans):
    """Rows the tiles of all layers need when tiles may share a row, each on lanes of its own (xin is zero on the
    other lanes while a tile runs): best-fit decreasing over the lanes the tiles use. No beat changes. A count a
    row allocator can reach (the packing is not optimal and is not a lower bound); no program is generated for
    it."""
    n = plans[0].geo.N
    free, rows = [0] * (n + 1), 0                        # open rows by free lanes
    for lanes in sorted((int((w >= 0).any(axis=1).sum()) for p in plans for w in p.tiles), reverse=True):
        r = next((r for r in range(lanes, n + 1) if free[r]), None)
        if r is None:
            rows, r = rows + 1, n
        else:
            free[r] -= 1
        free[r - lanes] += 1
    return rows


def hop_budget(plans, capacity=None, policy="opt"):
    """Counts of one hop on one macro geometry, summed over the layers' programs. capacity: resident row images
    (None: every tile, nothing is rewritten).
      row_reads    visits that select another row than the visit before (a RELOAD that reads the subarray)
      xin_bytes    input bytes driven on xin over all beats (an input is read again for every beat that uses it,
                   as T17 counts activation reads); xin_unique: distinct input elements per layer, the floor a
                   buffer between the activation memory and xin could reach
      beats        REUSE + RELOAD + global-write beats, the writes taking their own beats as in mapexec.lower
      beats_min    RELOAD + max(REUSE, write): every write hidden under a REUSE beat of another row. A lower bound
                   that a sequencer need not reach: the beats in which the macro refuses a write (contract C9,
                   C10) are not excluded
    Idle beats of a sequencer (trigger from IDLE, settle, drain) are not counted."""
    geo = plans[0].geo
    seq = visits(plans)
    images = [k for k, _ in seq]
    counts = [mp.count(p) for p in plans]
    total = lambda key: sum(c[key] for c in counts)
    tiles = total("rows")
    capacity = tiles if capacity is None else capacity
    written = row_writes(images, capacity, policy)
    reuse, reload = total("reuse_beats"), total("triggers")
    write = written * geo.write_beats
    unique = sum(int(np.unique(np.concatenate([x[x >= 0] for _, x, _ in p.runs])).size) for p in plans if p.runs)
    return dict(
        tiles=tiles, capacity=capacity, visits=len(seq), row_reads=len(_row_changes(images)) or min(1, len(seq)),
        triggers=reload, reuse_beats=reuse, rows_written=written, write_beats=write,
        beats=reuse + reload + write, beats_min=reload + max(reuse, write), macs=total("macs"),
        products=total("products"), cells_used=total("cells_used"), fill=total("cells_used") / (tiles * geo.cells),
        utilization=total("macs") / ((reuse + reload) * geo.cells), xin_bytes=total("xin_bytes"),
        xin_unique=unique, outputs=total("outputs"), psum_adds=total("psum_adds"),
        psum_peak=max(c["psum_peak"] for c in counts))


# ---------------------------------------------------------------- order-of-magnitude power and area

def _read(p, nbytes):
    return mc.sram_read_pj_per_bit(nbytes / mc.KB_BYTES, p)


def _store_leak(p, cell, nbytes, duty):
    """pW of a compiled store of `nbytes`, by T17's rule: retention outside the duty; during the duty the whole
    store is active, or only the accessed bank of bank_kb under banked retention. The duty is capped at 1 before
    the bank share is applied (memcim caps their product; the two differ only when the hop is not real time)."""
    if nbytes <= 0:
        return 0.0
    share = min(1.0, mc.KB_BYTES * p["bank_kb"] / nbytes) if p["banked_retention"] >= 0.5 else 1.0
    ret, act = mc.retention_leak_pw(p, cell), mc.active_leak_pw(p, cell)
    return mc.BITS * nbytes * (ret + min(duty, 1.0) * share * (act - ret)) * p["temp_leak_factor"]


def _cim_retention_pw(p, cell):
    return mc.retention_leak_pw(p, cell) if p["cim_retention"] >= 0.5 else mc.active_leak_pw(p, cell)


def hop_power(budget, geo, p, hop_s, clock_hz, act_bytes=0, aux_bytes=0, rows_per_macro=None, cell="hd",
              backing_cell="hd", act_cell="hd", xin="driven", store_duty="hop", backing="weights"):
    """Power (uW) and area (um2) split of a hop_budget repeated every `hop_s` seconds on macros of geometry `geo`.
    p: memcim.param_values(...).
      act_bytes        activation memory (state + work bytes of mode_memory), one compiled store
      aux_bytes        parameters kept outside the macro (bias, requant, tables): leakage and area only
      rows_per_macro   rows of one physical macro (default geo.R). The resident rows take
                       ceil(capacity / rows_per_macro) macros, each with its own N x M multiplier positions; one
                       macro computes at a time. A row is read into S1 over a bitline of rows_per_macro cells,
                       priced as the compiled bank with as long a bitline (rows_per_macro squared bits); a
                       bitline is not split into banks, so bank_kb does not cap this read
      cell, backing_cell, act_cell   "hd" or "ull" cells of the rows, of the backing and aux stores, of the
                       activation memory
      xin              "driven": every input byte on xin is an activation read; "unique": one read per input
                       element and layer
      store_duty       "hop": every compiled store is active for all beats of the hop, the write beats included
                       (T17's rule, one duty for the whole core); "own": a store is active only in the beats that
                       access it, the backing store in the write beats, the activation and aux stores in the RELOAD
                       and REUSE beats
      backing          what the backing store holds per tile. "weights": its weights without padding (the sequencer
                       knows where they go in the row; that table is neither stored nor costed); "rows": the row
                       image of N x M bytes as the global write port stores it
    A backing store exists only when rows are rewritten. Both options leave a hop without row writes unchanged."""
    if xin not in XIN_READS:
        raise ValueError(f"xin {xin!r}, expected one of {XIN_READS}")
    if store_duty not in STORE_DUTY:
        raise ValueError(f"store_duty {store_duty!r}, expected one of {STORE_DUTY}")
    if backing not in BACKING:
        raise ValueError(f"backing {backing!r}, expected one of {BACKING}")
    rows_per_macro = rows_per_macro or geo.R
    macros = math.ceil(budget["capacity"] / rows_per_macro)
    rows = macros * rows_per_macro
    row_bits = mc.BITS * geo.cells
    stored = budget["tiles"] * geo.cells if backing == "rows" else budget["cells_used"]
    backing_bytes = stored if budget["rows_written"] else 0
    read_per_row = stored / budget["tiles"]
    duty = budget["beats"] / (clock_hz * hop_s)
    on = min(duty, 1.0)
    duty_backing = duty_act = duty
    if store_duty == "own":
        duty_backing = budget["write_beats"] / (clock_hz * hop_s)
        duty_act = (budget["triggers"] + budget["reuse_beats"]) / (clock_hz * hop_s)
    row_read = mc.sram_read_pj_per_bit(rows_per_macro ** 2 / mc.BITS / mc.KB_BYTES, dict(p, bank_kb=math.inf))
    reads = budget["xin_bytes" if xin == "driven" else "xin_unique"]
    pj = dict(
        compute=mc.fabric_energy_pj(p["mac_pj"], p["pe_idle_frac"], budget["products"], budget["reuse_beats"],
                                    geo.N, geo.M),
        row_load=budget["row_reads"] * row_bits * (row_read + p["reg_pj_per_bit"]),
        row_write=budget["rows_written"] * mc.BITS * (geo.cells * p["cim_write_pj_per_bit"]
                                                      + read_per_row * _read(p, backing_bytes)),
        act=mc.BITS * _read(p, act_bytes) * (reads + p["sram_write_over_read"] * budget["outputs"]))
    banked = p["banked_retention"] >= 0.5
    ret, act = _cim_retention_pw(p, cell), mc.active_leak_pw(p, cell)
    row_pw = p["dcim_leak_over_sram"] * (ret + on * (1 / macros if banked else 1.0) * (act - ret))
    g, r = p["cim_logic_gating"], p["gated_logic_residual"]
    logic_um2 = macros * geo.cells * p["mac_area_um2"]
    pw = dict(
        leak_rows=rows * row_bits * row_pw * p["temp_leak_factor"],
        leak_backing=_store_leak(p, backing_cell, backing_bytes, duty_backing),
        leak_aux=_store_leak(p, backing_cell, aux_bytes, duty_act),
        leak_act=_store_leak(p, act_cell, act_bytes, duty_act),
        leak_logic=logic_um2 * p["logic_leak_pw_per_um2"] * (r + (1 - r) * (1 - g + g / macros) * on)
        * p["temp_leak_factor"])
    out = {k: v / hop_s * 1e-6 for k, v in pj.items()}
    out.update({k: v * 1e-6 for k, v in pw.items()})
    out["dynamic"] = sum(out[k] for k in pj)
    out["leakage"] = sum(out[k] for k in pw)
    out["total"] = out["dynamic"] + out["leakage"]
    bit = p["sram_area_um2_per_bit"]
    area = dict(area_rows_um2=rows * row_bits * bit * p["dcim_area_over_sram"], area_logic_um2=logic_um2,
                area_backing_um2=mc.BITS * backing_bytes * bit, area_aux_um2=mc.BITS * aux_bytes * bit,
                area_act_um2=mc.BITS * act_bytes * bit)
    out.update(area, area_um2=sum(area.values()), duty=duty, realtime=duty <= 1.0,
               clock_needed_hz=budget["beats"] / hop_s, clock_needed_min_hz=budget["beats_min"] / hop_s,
               macros=macros, rows=rows, backing_bytes=backing_bytes)
    return out


def residency_breakeven_s(p, fill=1.0, backing_bytes=0, cell="hd", backing_cell="hd"):
    """Visit period (seconds) above which writing a row before every visit takes less energy than keeping it
    resident. Per bit of the row, both stores in retention between visits:
        (global write + fill x backing read) / (leakage in a CIM row - fill x leakage in the backing store)
    fill: weights per cell of the row when the backing store holds the weights without padding, 1 when it holds
    whole row images (hop_power, `backing`). inf when a resident bit does not leak more. Macro geometry and network
    enter through `fill` only."""
    t = p["temp_leak_factor"]
    saved = (p["dcim_leak_over_sram"] * _cim_retention_pw(p, cell) - fill * mc.retention_leak_pw(p, backing_cell)) * t
    if saved <= 0:
        return math.inf
    return (p["cim_write_pj_per_bit"] + fill * _read(p, backing_bytes)) / saved
