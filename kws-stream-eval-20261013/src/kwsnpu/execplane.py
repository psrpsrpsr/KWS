"""What one frame of a streaming network asks of a PE of N lanes x M columns, before any RTL exists.

Three views of the same network, each in the unit a hardware designer sizes with:

    demand      per layer and frame, independent of the hardware: the products one output sums (its reduction K),
                the outputs that share one input vector, the outputs and the MAC of the frame
    point       one geometry (N, M): the mapping programs of kwsnpu.mapping for the frames of one hop, counted by
                kwsnpu.cimsched.hop_budget, with every tile resident and with a single row that is written before
                each visit
    streamed    a measured window re-run (descriptor rows of results/hw/nc_probe) rescheduled column by column on
                the same data path: a counting model, not a simulation

A PE here is what the reference macro is behind its pins: N x M multipliers and M adder trees fed by one row of
N x M int8 weights (kwsnpu.mapping.Geometry). (2, 1) is close to a serial MAC, (64, 8) is the macro of the
collaborator's NPU; where the rows are kept (cells next to the multipliers, a latch array, a compiled store) is
the residency, not the geometry.
"""
import math

from . import cimsched as cs
from . import mapping as mp

KINDS = ("conv", "pointwise", "dw_freq", "dw_time", "dw_2d")


def kind(conv):
    """conv: dense with a kernel; pointwise: dense 1 x 1; dw_freq / dw_time / dw_2d: depthwise along frequency,
    along time, or both."""
    kf, kt = conv.kernel
    if not conv.depthwise:
        if conv.groups != 1:
            raise ValueError(f"{conv.name}: grouped convolution that is not depthwise")
        return "pointwise" if (kf, kt) == (1, 1) else "conv"
    return "dw_freq" if kt == 1 else "dw_time" if kf == 1 else "dw_2d"


def demand(convs, frames=None):
    """One row per layer for the output frames it computes per hop (frames: {layer: frames}; a layer that is not
    listed computes all of them).
      reduction   products summed into one output element (K = Cin / groups x KF x KT)
      shared      output elements that take the same input vector: the output channels of a dense layer, 1 for a
                  depthwise one (every channel has its own patch)
      vectors     distinct input vectors of the hop = outputs / shared
      outputs, macs, weights   of the hop, MAC in the project convention (taps on padding included)"""
    frames = frames or {}
    rows = []
    for c in convs:
        o, of, ot = c.out_shape
        n = ot if frames.get(c.name) is None else len(set(frames[c.name]))
        shared = 1 if c.depthwise else o
        outputs = o * of * n
        rows.append(dict(name=c.name, kind=kind(c), reduction=c.reduction, cout=o, shared=shared, of=of, frames=n,
                         vectors=outputs // shared, outputs=outputs, macs=outputs * c.reduction, weights=c.weights))
    return rows


def point(convs, geo, frames=None, check=True):
    """One hop on geometry `geo`: dict(resident=hop_budget with every tile resident, paged=hop_budget with one
    row that is written before every visit to another tile, layers=[mapping.count per layer]). check: every
    program is verified to compute each MAC of its frames exactly once (mapping.check)."""
    plans = cs.hop_plans(convs, geo, frames)
    if check:
        for plan in plans:
            mp.check(plan)
    return dict(resident=cs.hop_budget(plans), paged=cs.hop_budget(plans, capacity=1),
                layers=[mp.count(p) for p in plans])


def geometry_row(geo, pt):
    """The counts of `point` a designer compares geometries on, per hop.
      rows          row images for full residency; cell_bytes = rows x N x M, the weight storage they take
      weights       cells that hold a weight (a depthwise packing may store a weight in more than one row)
      fill          weights / cell_bytes
      beats         RELOAD + REUSE beats with every row resident
      utilization   MAC / (beats x N x M)
      xin_bytes     input bytes driven on the lanes; xin_unique: distinct input elements per layer
      psum_adds     partial sums added outside the PE (reductions wider than N)
      paged_rows_written   rows written per hop with a single row (one per visit to another row image)
      paged_beats   beats of that hop when a row is written two lanes per beat (the reference macro's port)"""
    r, p = pt["resident"], pt["paged"]
    whole = lambda v: int(v) if v == int(v) else v            # hop_budget counts row writes as a float
    return dict(N=geo.N, M=geo.M, cells=geo.cells, rows=r["tiles"], cell_bytes=r["tiles"] * geo.cells,
                weights=int(r["cells_used"]), fill=r["fill"], visits=r["visits"], row_reads=r["row_reads"],
                triggers=r["triggers"], reuse_beats=r["reuse_beats"], beats=whole(r["beats"]), macs=r["macs"],
                utilization=r["utilization"], xin_bytes=r["xin_bytes"], xin_unique=r["xin_unique"],
                outputs=r["outputs"], psum_adds=r["psum_adds"], psum_peak=r["psum_peak"],
                paged_rows_written=whole(p["rows_written"]), paged_beats=whole(p["beats"]))


def pareto(rows, keys):
    """Indices of the rows no other row beats: another row beats a row when it is no larger in every key and
    smaller in one. Equal rows all stay."""
    out = []
    for i, a in enumerate(rows):
        va = [a[k] for k in keys]
        beaten = False
        for j, b in enumerate(rows):
            vb = [b[k] for k in keys]
            if j != i and all(y <= x for x, y in zip(va, vb)) and any(y < x for x, y in zip(va, vb)):
                beaten = True
                break
        if not beaten:
            out.append(i)
    return out


# ---------------------------------------------------------------- a measured window re-run, column by column

CATEGORIES = ("weights", "address", "read", "compute", "emit", "control")


def per_call(row, dense_engine):
    """Cycles of a descriptor that do not grow with the columns it computes: `control`, and on the dense engine
    `weights` (the rows of the macro are programmed once per descriptor). The NFU fetches a weight for every tap,
    so its `weights` cycles grow with the work and count as per column here."""
    return row["control"] + (row["weights"] if row["engine"] == dense_engine else 0)


def streamed(rows, per_frame, dense_engine):
    """A window re-run rescheduled as one column per call on the same data path. rows: descriptor rows (cycles,
    the CATEGORIES, engine, width = columns the descriptor computed, desc); per_frame: the descriptors that run
    once per frame, the others run once per decision.
    Model: a per-frame descriptor called for one column pays its per-call cycles in full and 1 / width of all its
    other cycles; a per-decision descriptor is unchanged. Returns one dict per descriptor with
      call, column    per-call cycles and cycles per column (a fraction)
      by_category     {category: cycles per frame}, the per-call part under `weights` and `control`
    The model keeps the engines' loops as they are and assumes they could be started on one column; whether the
    design can do that is not checked."""
    out = []
    for r in rows:
        if r["desc"] in per_frame:
            w = r["width"]
            if w < 1:
                raise ValueError(f"descriptor {r['desc']}: width {w}")
            call = per_call(r, dense_engine)
            cats = {c: r[c] / w for c in CATEGORIES}
            cats["control"] = r["control"]
            if r["engine"] == dense_engine:
                cats["weights"] = r["weights"]
            out.append(dict(desc=r["desc"], per_frame=True, call=call, column=(r["cycles"] - call) / w,
                            by_category=cats))
        else:
            out.append(dict(desc=r["desc"], per_frame=False, call=r["cycles"], column=0.0,
                            by_category={c: float(r[c]) for c in CATEGORIES}))
    return out


def clock_hz(cycles, hop_s):
    """Lowest clock that fits `cycles` into one hop."""
    return math.ceil(cycles) / hop_s
