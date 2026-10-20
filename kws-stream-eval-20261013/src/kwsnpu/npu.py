"""Analytical cycle / utilization model of a weight-stationary INT8 NPU. See docs/spec.md section 4.

Resolved spec gaps and options (rationale in docs/design/depthwise_mapping.md):

- SRAM size: ``sram_kb`` is KiB, i.e. ``sram_kb * 1024`` bytes.
- Per-layer footprint = (weights + bias) + input activations + output activations,
  every element ``dtype_bytes`` (INT8 -> 1 byte, bias stored at the same width).
- ``mem_cycles = ceil(max(0, footprint - sram_bytes) / ext_bw_bytes_per_cycle)``:
  only the excess over SRAM moves over the external interface, once per layer.
- Pooling: 0 MAC, ``compute_cycles = ceil(input elements / C)``.
- FC: a pointwise layer on a 1x1 output with reduction ``Hin * Win * Cin``.
- Depthwise: ``dw_mapping`` in DW_MAPPINGS. "packed" and "scatter" run on the unmodified
  row-broadcast array; "auto" (default) picks the cheaper of the two per layer;
  "channel_parallel" assumes a modified array (private input per column); "naive" is the
  reference (upper bound on cycles).
- Weight loading: ``weight_load`` in WEIGHT_LOADS. "hidden" (default) is the spec
  formula, compute = tiles * vectors. "double_buffered": each weight tile costs
  max(vectors streamed through it, R) (R cycles = one array row loaded per cycle).
- ``psum_updates`` = 32-bit partial-sum read-modify-writes: one per column output whose
  address is inside the output map, per streamed vector (row pass x output for packed and
  conv; shifted footprint writes for scatter). Reported, not charged in energy.
- Energy constants are placeholders (config ``assumed``, copied into model totals).
  ``energy_uj`` (lower bound) counts each layer's footprint once; ``energy_tiled_uj``
  counts nonzero weight bytes loaded into PEs + bias + input bytes streamed into the
  array (no feeder reuse) + output bytes. ext bytes = excess over SRAM in both.
  32-bit partial-sum updates are reported as ``psum_updates`` but not charged (AGENTS.md).
- ``fill_cycles`` = tiles * (R + C - 1): pipeline fill/drain if it never overlaps between
  tiles; reported as a sensitivity, not included in ``cycles``.
"""
import json
import math
from dataclasses import dataclass, field
from functools import lru_cache
from pathlib import Path

from .model import infer_shapes, layer_macs, layer_params
from .utils import ceil_div, same_pad_total

DW_MAPPINGS = ("naive", "packed", "scatter", "channel_parallel", "auto")
DEFAULT_DW_MAPPING = "auto"
WEIGHT_LOADS = ("hidden", "double_buffered")
DEFAULT_WEIGHT_LOAD = "hidden"


@dataclass
class NPUConfig:
    name: str
    pe_rows: int
    pe_cols: int
    freq_mhz: float
    sram_kb: float
    ext_bw_bytes_per_cycle: float
    dtype_bytes: int
    energy_pj: dict
    assumed: list = field(default_factory=list)


def load_npu(path) -> NPUConfig:
    raw = json.loads(Path(path).read_text(encoding="utf-8"))
    fields = NPUConfig.__dataclass_fields__
    return NPUConfig(**{k: v for k, v in raw.items() if k in fields})


def sram_bytes(cfg: NPUConfig) -> int:
    """SRAM capacity in bytes; ``sram_kb`` is interpreted as KiB (1024 B)."""
    return int(cfg.sram_kb * 1024)


def layer_footprint_bytes(layer, in_shape, out_shape, cfg: NPUConfig) -> int:
    """Bytes a layer needs resident: (weights + bias) + input + output activations."""
    elems = (layer_params(layer, in_shape, out_shape, with_bias=True)
             + math.prod(in_shape) + math.prod(out_shape))
    return elems * cfg.dtype_bytes


def mem_traffic(layer, in_shape, out_shape, cfg: NPUConfig) -> dict:
    """Required per-layer traffic: {'footprint', 'ext_bytes', 'sram_bytes', 'mem_cycles'}."""
    footprint = layer_footprint_bytes(layer, in_shape, out_shape, cfg)
    ext = max(0, footprint - sram_bytes(cfg))
    return {
        "footprint": footprint,
        "ext_bytes": ext,
        "sram_bytes": footprint - ext,
        "mem_cycles": math.ceil(ext / cfg.ext_bw_bytes_per_cycle) if ext else 0,
    }


def _check_options(dw_mapping, weight_load):
    if dw_mapping not in DW_MAPPINGS:
        raise ValueError(f"unknown dw_mapping {dw_mapping!r}; expected one of {DW_MAPPINGS}")
    if weight_load not in WEIGHT_LOADS:
        raise ValueError(f"unknown weight_load {weight_load!r}; expected one of {WEIGHT_LOADS}")


def _tile_cost(tiles: int, vectors: int, R: int, weight_load: str) -> int:
    return tiles * (max(vectors, R) if weight_load == "double_buffered" else vectors)


# ---------------------------------------------------------------- depthwise tilings

@lru_cache(maxsize=None)
def _packed_search(kh, kw, sh, sw, oh, ow, oc, R, C, weight_load):
    best = None
    for g in range(1, min(C, oc) + 1):
        for ph in range(1, min(C // g, oh) + 1):
            for pw in range(1, min(C // (g * ph), ow) + 1):
                patch = ((ph - 1) * sh + kh) * ((pw - 1) * sw + kw)
                passes = ceil_div(g * patch, R)
                tiles = passes * ceil_div(oc, g)
                vectors = ceil_div(oh, ph) * ceil_div(ow, pw)
                cycles = _tile_cost(tiles, vectors, R, weight_load)
                if best is None or cycles < best["cycles"]:
                    best = {"mapping": "packed", "g": g, "ph": ph, "pw": pw, "patch": patch,
                            "row_passes": passes, "tiles": tiles, "vectors": vectors,
                            "cols": g * ph * pw, "cycles": cycles,
                            "weights_loaded": oc * kh * kw * ph * pw,  # Toeplitz replicas
                            "in_stream": oc * patch * vectors,
                            # every output pixel of every channel is written once per pass
                            "psum_updates": passes * oc * oh * ow}
    return best


def dw_packed_tiling(layer, out_shape, R: int, C: int,
                     weight_load: str = DEFAULT_WEIGHT_LOAD) -> dict:
    """Best block-Toeplitz ("packed") tiling for a depthwise layer on a row-broadcast WS array.

    A tile packs g channels x (Ph x Pw) output pixels per channel. Rows hold the g
    input patches, each (Ph-1)*sh+Kh by (Pw-1)*sw+Kw (SAME padding included); column
    (j, p) holds channel j's kernel placed at output pixel p inside its patch, zeros
    elsewhere. Constraint g*Ph*Pw <= C. Rows beyond R fold into ceil(g*patch/R) passes.

        tiles   = ceil(g*patch/R) * ceil(Cout/g)
        vectors = ceil(Hout/Ph) * ceil(Wout/Pw)
        cycles  = tiles * vectors                  (weight_load="hidden")
                = tiles * max(vectors, R)          (weight_load="double_buffered")

    Minimises the cost of the chosen weight_load model. g = Ph = Pw = 1 is the naive
    mapping, so packed <= naive. Ties go to the first (g, Ph, Pw) in ascending order.
    """
    _check_options("packed", weight_load)
    oh, ow, oc = out_shape
    return dict(_packed_search(*layer.kernel, *layer.stride, oh, ow, oc, R, C, weight_load))


def _scatter_axis(a, n_in, k, n_out, pad0):
    """(footprint columns, nonzero taps, valid footprint outputs summed over blocks) along one
    axis for an input block of length a (stride 1)."""
    if a < n_in:
        f = a + k - 1  # translation-invariant footprint; every tap lands inside
        valid = 0
        for i in range(ceil_div(n_in, a)):
            o0 = i * a - (k - 1 - pad0)
            valid += max(0, min(o0 + f, n_out) - max(o0, 0))
        return f, a * k, valid
    nnz = sum(1 for y in range(n_in) for o in range(n_out) if 0 <= y - o + pad0 < k)
    return n_out, nnz, n_out


@lru_cache(maxsize=None)
def _scatter_search(kh, kw, hin, win, oh, ow, oc, padding, R, C, weight_load):
    ph0 = same_pad_total(hin, kh, 1) // 2 if padding == "same" else 0
    pw0 = same_pad_total(win, kw, 1) // 2 if padding == "same" else 0
    best = None
    for a in range(1, hin + 1):
        fh, nh, vh = _scatter_axis(a, hin, kh, oh, ph0)
        for b in range(1, win + 1):
            fw, nw, vw = _scatter_axis(b, win, kw, ow, pw0)
            for g in range(1, min(C // (fh * fw), oc) + 1):
                passes = ceil_div(g * a * b, R)
                tiles = passes * ceil_div(oc, g)
                vectors = ceil_div(hin, a) * ceil_div(win, b)
                cycles = _tile_cost(tiles, vectors, R, weight_load)
                if best is None or cycles < best["cycles"]:
                    best = {"mapping": "scatter", "g": g, "a": a, "b": b, "fh": fh, "fw": fw,
                            "row_passes": passes, "tiles": tiles, "vectors": vectors,
                            "cols": g * fh * fw, "cycles": cycles,
                            "weights_loaded": oc * nh * nw,
                            "in_stream": oc * a * b * vectors,
                            # one RMW per footprint output inside the map, per pass
                            "psum_updates": passes * oc * vh * vw}
    return best


def dw_scatter_tiling(layer, in_shape, out_shape, R: int, C: int,
                      weight_load: str = DEFAULT_WEIGHT_LOAD):
    """Best input-block ("scatter") tiling for a stride-1 depthwise layer, or None if no tile fits.

    Rows hold an a x b block of real input pixels (padding is never fed) of g channels;
    columns hold every output pixel the block touches: fh x fw per channel with
    fh = a+Kh-1 (or Hout when a >= Hin, a single block), likewise fw. The weight tile is
    the same for every block, so it stays stationary; partial sums are accumulated into
    the output buffer at the block's output addresses (read-modify-write of up to
    g*fh*fw psums per cycle, hazards between consecutive blocks: a hardware assumption).
    Constraint g*fh*fw <= C.

        tiles   = ceil(g*a*b/R) * ceil(Cout/g)
        vectors = ceil(Hin/a) * ceil(Win/b)
        cycles  = tiles * vectors  (or tiles * max(vectors, R) with double_buffered)

    Only stride 1 is modelled; other strides raise ValueError.
    """
    _check_options("scatter", weight_load)
    if tuple(layer.stride) != (1, 1):
        raise ValueError("scatter mapping is only modelled for stride 1")
    hin, win, _ = in_shape
    oh, ow, oc = out_shape
    best = _scatter_search(*layer.kernel, hin, win, oh, ow, oc, layer.padding, R, C, weight_load)
    return dict(best) if best else None


def dw_tiling(layer, in_shape, out_shape, R: int, C: int, mapping: str = DEFAULT_DW_MAPPING,
              weight_load: str = DEFAULT_WEIGHT_LOAD) -> dict:
    """Tiling actually used for a depthwise layer: mapping, tiles, vectors, cols, cycles,
    weights_loaded, in_stream (+ mapping-specific parameters)."""
    _check_options(mapping, weight_load)
    oh, ow, oc = out_shape
    kh, kw = layer.kernel
    k2 = kh * kw
    if mapping in ("naive", "channel_parallel"):
        if mapping == "naive":
            # each channel is a Cin=1, Cout=1 conv: red = Kh*Kw on rows, one column
            tiles, cols = oc * ceil_div(k2, R), 1
        else:
            # channel c on column c with its own input stream; taps on rows
            tiles, cols = ceil_div(k2, R) * ceil_div(oc, C), min(oc, C)
        vectors = oh * ow
        return {"mapping": mapping, "tiles": tiles, "vectors": vectors, "cols": cols,
                "cycles": _tile_cost(tiles, vectors, R, weight_load),
                "weights_loaded": oc * k2, "in_stream": oc * k2 * oh * ow,
                "psum_updates": ceil_div(k2, R) * oc * oh * ow}
    if mapping == "packed":
        return dw_packed_tiling(layer, out_shape, R, C, weight_load)
    if mapping == "scatter":
        t = dw_scatter_tiling(layer, in_shape, out_shape, R, C, weight_load)
        if t is None:
            raise ValueError(f"no scatter tile fits a {R}x{C} array for this layer")
        return t
    # auto: cheaper of the two mappings that need no array change. Key: cycles, then
    # weights loaded + input streamed (tiled traffic); a full tie keeps packed.
    def key(t):
        return (t["cycles"], t["weights_loaded"] + t["in_stream"])

    best = dw_packed_tiling(layer, out_shape, R, C, weight_load)
    if tuple(layer.stride) == (1, 1):
        s = dw_scatter_tiling(layer, in_shape, out_shape, R, C, weight_load)
        if s is not None and key(s) < key(best):
            best = s
    return best


def dw_compute_cycles(layer, out_shape, R: int, C: int, mapping: str = DEFAULT_DW_MAPPING,
                      weight_load: str = DEFAULT_WEIGHT_LOAD, in_shape=None) -> int:
    """Depthwise compute cycles. ``in_shape`` defaults to out_shape (stride 1, SAME)."""
    return dw_tiling(layer, in_shape or out_shape, out_shape, R, C, mapping, weight_load)["cycles"]


# ---------------------------------------------------------------- per-layer model

def _layer_tiling(layer, in_shape, out_shape, cfg, dw_mapping, weight_load) -> dict:
    """tiles, vectors, cols (summed over column tiles), weights_loaded, in_stream (elements)."""
    R, C = cfg.pe_rows, cfg.pe_cols
    hin, win, cin = in_shape
    oh, ow, oc = out_shape
    kh, kw = layer.kernel
    if layer.kind in ("conv", "pwconv", "fc"):
        if layer.kind == "conv":
            red, positions = cin * kh * kw, oh * ow
        elif layer.kind == "pwconv":
            red, positions = cin, oh * ow
        else:
            red, positions = hin * win * cin, 1
        col_tiles = ceil_div(oc, C)
        return {"mapping": None, "tiles": ceil_div(red, R) * col_tiles, "vectors": positions,
                "psum_updates": ceil_div(red, R) * oc * positions,
                "weights_loaded": layer_params(layer, in_shape, out_shape, with_bias=False),
                "in_stream": red * positions * col_tiles}
    if layer.kind == "dwconv":
        return dw_tiling(layer, in_shape, out_shape, R, C, dw_mapping, weight_load)
    if layer.kind == "avgpool":
        return {"mapping": None, "tiles": 0, "vectors": 0, "psum_updates": 0,
                "weights_loaded": 0, "in_stream": hin * win * cin}
    raise ValueError(f"unknown layer kind {layer.kind!r}")


def weight_tiles(layer, in_shape, out_shape, cfg: NPUConfig,
                 dw_mapping: str = DEFAULT_DW_MAPPING, weight_load: str = DEFAULT_WEIGHT_LOAD):
    """(weight tiles, input vectors streamed per tile); (0, 0) for avgpool."""
    _check_options(dw_mapping, weight_load)
    t = _layer_tiling(layer, in_shape, out_shape, cfg, dw_mapping, weight_load)
    return t["tiles"], t["vectors"]


def tiled_traffic_bytes(layer, in_shape, out_shape, cfg: NPUConfig,
                        dw_mapping: str = DEFAULT_DW_MAPPING,
                        weight_load: str = DEFAULT_WEIGHT_LOAD) -> int:
    """Array-dependent SRAM traffic: weights loaded + bias + input streamed + output written."""
    _check_options(dw_mapping, weight_load)
    t = _layer_tiling(layer, in_shape, out_shape, cfg, dw_mapping, weight_load)
    bias = (layer_params(layer, in_shape, out_shape, with_bias=True)
            - layer_params(layer, in_shape, out_shape, with_bias=False))
    return (t["weights_loaded"] + bias + t["in_stream"] + math.prod(out_shape)) * cfg.dtype_bytes


def estimate_layer(layer, in_shape, out_shape, cfg: NPUConfig,
                   dw_mapping: str = DEFAULT_DW_MAPPING,
                   weight_load: str = DEFAULT_WEIGHT_LOAD) -> dict:
    """Return {'compute_cycles', 'mem_cycles', 'cycles', 'utilization'} per spec section 4."""
    _check_options(dw_mapping, weight_load)
    R, C = cfg.pe_rows, cfg.pe_cols
    if layer.kind == "avgpool":
        compute = ceil_div(math.prod(in_shape), C)
    else:
        t = _layer_tiling(layer, in_shape, out_shape, cfg, dw_mapping, weight_load)
        compute = _tile_cost(t["tiles"], t["vectors"], R, weight_load)
    mem = mem_traffic(layer, in_shape, out_shape, cfg)["mem_cycles"]
    cycles = max(compute, mem)
    macs = layer_macs(layer, in_shape, out_shape)
    return {
        "compute_cycles": compute,
        "mem_cycles": mem,
        "cycles": cycles,
        "utilization": macs / (cycles * R * C) if cycles else 0.0,
    }


def estimate_model(input_shape, layers, cfg: NPUConfig,
                   dw_mapping: str = DEFAULT_DW_MAPPING,
                   weight_load: str = DEFAULT_WEIGHT_LOAD) -> dict:
    """Per-layer estimates plus totals.

    Returns {"layers": [...], "totals": {...}}. Each layer row: name, kind, in_shape,
    out_shape, macs, the estimate_layer keys, dw_choice (mapping used, dw layers only),
    tiles, vectors, fill_cycles, psum_updates, footprint, sram_bytes, ext_bytes, energy_pj,
    sram_bytes_tiled, energy_tiled_pj. Totals: macs, cycles, latency_us, utilization,
    energy_uj (lower bound), energy_tiled_uj, sram_bytes, sram_bytes_tiled, ext_bytes,
    fill_cycles, psum_updates, dw_mapping, weight_load, assumed (energy caveat).
    """
    _check_options(dw_mapping, weight_load)
    e = cfg.energy_pj
    R, C = cfg.pe_rows, cfg.pe_cols
    rows = []
    for layer, in_shape, out_shape in infer_shapes(input_shape, layers):
        est = estimate_layer(layer, in_shape, out_shape, cfg, dw_mapping, weight_load)
        t = _layer_tiling(layer, in_shape, out_shape, cfg, dw_mapping, weight_load)
        traffic = mem_traffic(layer, in_shape, out_shape, cfg)
        macs = layer_macs(layer, in_shape, out_shape)
        tiled = max(0, tiled_traffic_bytes(layer, in_shape, out_shape, cfg, dw_mapping, weight_load)
                    - traffic["ext_bytes"])
        ext_pj = traffic["ext_bytes"] * e["ext_byte"]
        rows.append({
            "name": layer.name, "kind": layer.kind,
            "in_shape": tuple(in_shape), "out_shape": tuple(out_shape),
            "macs": macs, **est,
            "dw_choice": t["mapping"], "tiles": t["tiles"], "vectors": t["vectors"],
            "fill_cycles": t["tiles"] * (R + C - 1), "psum_updates": t["psum_updates"],
            "footprint": traffic["footprint"], "sram_bytes": traffic["sram_bytes"],
            "ext_bytes": traffic["ext_bytes"],
            "energy_pj": macs * e["mac_int8"] + traffic["sram_bytes"] * e["sram_byte"] + ext_pj,
            "sram_bytes_tiled": tiled,
            "energy_tiled_pj": macs * e["mac_int8"] + tiled * e["sram_byte"] + ext_pj,
        })
    cycles = sum(r["cycles"] for r in rows)
    macs = sum(r["macs"] for r in rows)
    totals = {
        "macs": macs,
        "cycles": cycles,
        "latency_us": cycles / cfg.freq_mhz,
        "utilization": macs / (cycles * R * C) if cycles else 0.0,
        "energy_uj": sum(r["energy_pj"] for r in rows) / 1e6,
        "energy_tiled_uj": sum(r["energy_tiled_pj"] for r in rows) / 1e6,
        "sram_bytes": sum(r["sram_bytes"] for r in rows),
        "sram_bytes_tiled": sum(r["sram_bytes_tiled"] for r in rows),
        "ext_bytes": sum(r["ext_bytes"] for r in rows),
        "fill_cycles": sum(r["fill_cycles"] for r in rows),
        "psum_updates": sum(r["psum_updates"] for r in rows),
        "dw_mapping": dw_mapping,
        "weight_load": weight_load,
        "assumed": list(cfg.assumed),
    }
    return {"layers": rows, "totals": totals}
