"""Always-on (AON) KWS subsystem model: an NPU on the SoC bus that listens continuously and raises
an interrupt to the host CPU on a keyword.

Everything here is a first-order architecture model. Workload counts (MAC, bytes) are exact for the
given model config; energies and leakage depend on constants passed in by the caller (see
configs/aon_npu.json, where each constant carries `source` / `assumed`). Rationale and derivations:
docs/design/always_on_npu.md.

Conventions: 1 MAC = one multiply-accumulate; activations/weights INT8 (1 byte); power in uW, energy
in pJ unless the name says otherwise. "Frame" = one feature hop (20 ms for DS-CNN-S).
"""
import math

from .model import infer_shapes, layer_macs, summarize
from .npu import estimate_layer, tiled_traffic_bytes

CONV_KINDS = ("conv", "dwconv", "pwconv")


# ---------------------------------------------------------------- workload per frame

def time_strides(input_shape, layers):
    """Cumulative time-axis (H) stride at each layer's output, in input frames per output row."""
    out, s = [], 1
    for layer, _, _ in infer_shapes(input_shape, layers):
        if layer.kind in ("conv", "dwconv"):
            s *= layer.stride[0]
        out.append(s)
    return out


def streaming_rows(input_shape, layers):
    """Per conv-type layer: (layer, row_in_shape, row_out_shape, rows_per_frame).

    In steady-state streaming a layer produces one new output row per `cumulative time stride`
    input frames, and each new row needs `kh` input rows (causal model: kh-1 of them come from
    a state buffer). Global average pooling becomes a running sum; FC runs once per decision.
    """
    rows = []
    for (layer, i, o), s in zip(infer_shapes(input_shape, layers), time_strides(input_shape, layers)):
        if layer.kind not in CONV_KINDS:
            continue
        kh = layer.kernel[0] if layer.kind in ("conv", "dwconv") else 1
        rows.append((layer, (kh, i[1], i[2]), (1, o[1], o[2]), 1.0 / s))
    return rows


def streaming_macs_per_frame(input_shape, layers):
    """Conv/dw/pw MACs per input frame in steady-state streaming (excludes FC and pooling)."""
    return sum(layer_macs(L, i, o) * r for L, i, o, r in streaming_rows(input_shape, layers))


def per_decision_macs(input_shape, layers):
    """MACs that run once per decision in streaming mode (FC; pooling is a running sum)."""
    return sum(layer_macs(L, i, o) for L, i, o in infer_shapes(input_shape, layers) if L.kind == "fc")


def full_macs(input_shape, layers):
    return summarize(input_shape, layers)["totals"]["macs"]


def streaming_state_bytes(input_shape, layers, act_bytes=1, acc_bytes=4):
    """State kept between frames by a causal streaming model: kh-1 past input rows per spatial
    layer (INT8) plus, for the global average pool, the per-row channel sums of the whole pooling
    window (H rows x C, int32). Keeping the H row sums is what makes a moving window equal to the
    1-s model; a cumulative sum alone would never forget old rows."""
    total = 0
    for layer, i, o in infer_shapes(input_shape, layers):
        if layer.kind in ("conv", "dwconv"):
            total += (layer.kernel[0] - 1) * i[1] * i[2] * act_bytes
        elif layer.kind == "avgpool":
            total += i[0] * i[2] * acc_bytes
    return total


def stream_decision_interval_frames(input_shape, layers):
    """Frames between two distinct outputs of the streaming model = total time stride (a new
    pooled output appears only when a new last-layer row is produced)."""
    return max(time_strides(input_shape, layers))


# ---------------------------------------------------------------- feature extraction

def fex_ops_per_frame(window, n_fft, n_mel, n_mfcc):
    """MAC-equivalent operations for one MFCC frame, computed with the textbook algorithm:
    window multiply (window); real FFT of n_fft points as an n_fft/2-point complex radix-2 FFT
    (4 real mult per butterfly, (M/2)*log2(M) butterflies) plus the real-split post-pass (2*n_fft);
    power spectrum (2 per bin); triangular mel filters (each bin feeds at most 2 filters);
    DCT (n_mel * n_mfcc). The log (n_mel values) is a LUT and counted as 0 MAC."""
    m = n_fft // 2
    bins = n_fft // 2 + 1
    parts = {
        "window": window,
        "fft": 4 * (m // 2) * int(math.log2(m)) + 2 * n_fft,
        "power": 2 * bins,
        "mel": 2 * bins,
        "dct": n_mel * n_mfcc,
    }
    parts["total"] = sum(parts.values())
    return parts


def fex_sram_bytes_per_frame(window, n_fft, n_mel, n_mfcc, sample_bytes=2, word_bytes=4):
    """SRAM data traffic of one MFCC frame when the FFT works in place in SRAM (twiddles and the
    DCT basis assumed in ROM/registers are not counted; the DCT basis read is counted once).
    Complex value = 2 words. window: read samples + write the zero-padded n_fft buffer;
    fft: each radix-2 butterfly reads and writes 2 complex values; post: the real-split pass reads
    and writes the n_fft/2 complex values; power: read a complex bin, write one word; mel: each bin
    read by <= 2 filters, write n_mel words; dct: read the n_mel x n_mfcc basis, write n_mfcc words."""
    m = n_fft // 2
    bins = n_fft // 2 + 1
    cplx = 2 * word_bytes
    parts = {
        "window": window * sample_bytes + n_fft * word_bytes,
        "fft": (m // 2) * int(math.log2(m)) * 4 * cplx,
        "post": 2 * m * cplx,
        "power": bins * (cplx + word_bytes),
        "mel": 2 * bins * word_bytes + n_mel * word_bytes,
        "dct": n_mel * n_mfcc * word_bytes + n_mfcc * word_bytes,
    }
    parts["total"] = sum(parts.values())
    return parts


def fex_buffer_bytes(window, n_fft, sample_bytes=2, fft_word_bytes=4):
    """Sample window + FFT work buffer (n_fft words)."""
    return window * sample_bytes + n_fft * fft_word_bytes


# ---------------------------------------------------------------- NPU cycles / traffic

def streaming_npu_per_frame(input_shape, layers, cfg, dw_mapping="packed", weight_load="double_buffered"):
    """Cycles and tiled SRAM bytes per input frame for streaming on the project's R x C array
    (src/kwsnpu/npu.py dataflow), evaluated one output row at a time. `packed` is used for dw
    because scatter's tiling depends on the full input height."""
    cycles = sram = macs = 0.0
    for L, i, o, r in streaming_rows(input_shape, layers):
        est = estimate_layer(L, i, o, cfg, dw_mapping, weight_load)
        cycles += est["cycles"] * r
        sram += tiled_traffic_bytes(L, i, o, cfg, dw_mapping, weight_load) * r
        macs += layer_macs(L, i, o) * r
    return {"cycles": cycles, "sram_bytes": sram, "macs": macs,
            "utilization": macs / (cycles * cfg.pe_rows * cfg.pe_cols) if cycles else 0.0}


# ---------------------------------------------------------------- memory and power

def power_uw(current_ua, voltage_v):
    """Supply power from a datasheet current: uA x V = uW."""
    return current_ua * voltage_v


def anchor_power_uw(anchor):
    """Power of one literature anchor stored in any of the config forms: current+voltage,
    power_uw (optionally divide_by), or Kim-style components (block power x shares)."""
    if "current_ua" in anchor:
        p = power_uw(anchor["current_ua"], anchor["voltage_v"])
    elif "components" in anchor:
        c = anchor["components"]
        p = c["accelerator_uw"] * c["leakage_share"] * c["sram_share_of_leakage"]
    else:
        p = anchor["power_uw"]
    return p / anchor.get("divide_by", 1)


def sram_pj_per_byte(size_kb, cache_pj_per_64bit):
    """SRAM access energy per byte at `size_kb`, log-log interpolated between the (size_kb ->
    pJ per 64-bit access) points (Horowitz 45 nm cache rows), clamped to the table ends; / 8 B.
    Same method as configs/energy_horowitz45.json (256 KB -> ~6.6 pJ/B)."""
    pts = sorted((float(k), float(v)) for k, v in cache_pj_per_64bit.items())
    if size_kb <= pts[0][0]:
        return pts[0][1] / 8
    if size_kb >= pts[-1][0]:
        return pts[-1][1] / 8
    for (s0, e0), (s1, e1) in zip(pts, pts[1:]):
        if s0 <= size_kb <= s1:
            slope = math.log(e1 / e0) / math.log(s1 / s0)
            return e0 * (size_kb / s0) ** slope / 8


def uw_per_kb(power_uw, kbytes):
    """Leakage density from a reported (power, capacity) pair."""
    return power_uw / kbytes


def leakage_uw(nbytes, leak_uw_per_kb):
    return nbytes / 1024 * leak_uw_per_kb


def dynamic_uw(ops_per_s, pj_per_op, bytes_per_s=0.0, pj_per_byte=0.0):
    """pJ/s -> uW (1 uW = 1e6 pJ/s)."""
    return (ops_per_s * pj_per_op + bytes_per_s * pj_per_byte) / 1e6


def retain_vs_reload(weight_bytes, leak_uw_per_kb, load_pj_per_byte, loads_per_s):
    """Keep weights in retained AON SRAM, or power it down and reload them for every decision.
    Returns retain/reload power (uW) and the break-even load rate (loads/s): reloading is cheaper
    below it. Reload power excludes waking the source memory/bus domain (not modelled)."""
    retain = leakage_uw(weight_bytes, leak_uw_per_kb)
    reload = weight_bytes * load_pj_per_byte * loads_per_s / 1e6
    breakeven = (leak_uw_per_kb / 1024) * 1e6 / load_pj_per_byte  # loads/s at which they match
    return {"retain_uw": retain, "reload_uw": reload, "breakeven_loads_per_s": breakeven}


def wake_overhead_uw(events_per_hour, energy_per_event_uj):
    """Average power of host wake-ups (true + false accepts): uJ/h -> uW."""
    return events_per_hour * energy_per_event_uj / 3600.0


def host_wake_energy_uj(active_mw, active_ms, wake_us=0.0, wake_mw=None):
    """One host wake: transition (wake_us at wake_mw, default active_mw) + active_ms of work."""
    wake_mw = active_mw if wake_mw is None else wake_mw
    return active_mw * active_ms + wake_mw * wake_us / 1000.0


def min_clock_mhz(cycles_per_frame, hop_ms):
    """Lowest clock that finishes one frame's work within one hop."""
    return cycles_per_frame / (hop_ms * 1e3)


def detection_latency_ms(hop_ms, interval_frames, compute_ms, smoothing_frames=0, irq_us=0.0):
    """Upper bound from the end of the keyword to the interrupt: the last frame must fill (one hop),
    then wait for the next decision slot (interval_frames - 1 hops, where interval_frames is the
    number of frames between two distinct decisions), compute, posterior smoothing over
    `smoothing_frames` hops, then the interrupt/wake latency."""
    return hop_ms * (1 + (interval_frames - 1) + smoothing_frames) + compute_ms + irq_us / 1000.0


def frame_cycle_budget(clock_mhz, hop_ms, nn_cycles, fex_ops, fex_ops_per_cycle=1.0):
    """Cycles available per hop at `clock_mhz` vs NN + front-end cycles (front end on its own engine
    at `fex_ops_per_cycle`, serialized with the NN in the worst case)."""
    avail = clock_mhz * 1e3 * hop_ms
    need = nn_cycles + fex_ops / fex_ops_per_cycle
    return {"available": avail, "needed": need, "duty": need / avail if avail else float("inf"),
            "fits": need <= avail}
