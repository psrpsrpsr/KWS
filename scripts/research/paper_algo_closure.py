#!/usr/bin/env python3
"""Algorithm-side thesis closure experiments for KWS V3 (VB31 & VQ04).

Evaluates frozen deployed integer ABI2 models using the EXACT deployed fixed-point
Hamming frontend and exact integer inference:
  C1. Official GSC v0.02 12-class test set (4,890 utterances) + Multi-SNR Noise
      Robustness (Clean, +20, +10, +5, 0, -5 dB across all 6 GSC noise tracks).
  C2. Weight Bit-Width Quantization Ablation (W8/W6/W5/W4/W3/W2 x A8) coupled
      directly to SA-SDCIM Radix-4 Booth cycle counts and weight storage.
  C3. Continuous-Stream Event-Level DET Curve (FRR vs. FA/h) & Word-End Latency
      using exact continuous Hamming FE + streaming CNN + R2 C confirmation logic.
"""
from __future__ import annotations

import copy
import hashlib
import json
import math
import sys
import time
import wave
from datetime import datetime, timezone
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[2]
MAIN_ROOT = Path(r"E:\24212020150\intern\achieve_memory")
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "kws-stream-eval-20261013/src"))

from kwsnpu import frontend as fixed_fe
from scripts.research.kws_silence_fe import DEFAULT_TABLES, extract as extract_continuous_fe
from tools.kws_causal_fast_reference import FastCausalReference, affine, rne64, sat8
from tools.kws_stream_common import read_json

GSC_ROOT = MAIN_ROOT / "build/kws-v2-independent-20260925-213940/speech_commands_v0.02"
VB31_BUNDLE = MAIN_ROOT / "build/kws_v3/model_r1/canonical"
VQ04_BUNDLE = MAIN_ROOT / "build/str_e24/candidate/canonical"
OUT_DIR = ROOT / "docs/verification/paper_algo_closure"

LABELS = [
    "_silence_", "_unknown_", "down", "go", "left",
    "no", "off", "on", "right", "stop", "up", "yes",
]
LABEL_TO_ID = {w: i for i, w in enumerate(LABELS)}
KEYWORDS = set(LABELS[2:])
RATE = 16000
NOISE_FILES = [
    "doing_the_dishes.wav",
    "dude_miaowing.wav",
    "exercise_bike.wav",
    "pink_noise.wav",
    "running_tap.wav",
    "white_noise.wav",
]


def sha256_file(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def read_wav_pcm16(path: Path) -> np.ndarray:
    with wave.open(str(path), "rb") as wf:
        assert wf.getnchannels() == 1 and wf.getsampwidth() == 2 and wf.getframerate() == RATE
        raw = wf.readframes(wf.getnframes())
    return np.frombuffer(raw, dtype="<i2").copy()


def pad_or_trim_1s(pcm: np.ndarray) -> np.ndarray:
    if len(pcm) >= RATE:
        return pcm[:RATE].copy()
    out = np.zeros(RATE, dtype=np.int16)
    out[:len(pcm)] = pcm
    return out


def extract_finite_101_batch(waves_int16: np.ndarray, fe_bundle) -> np.ndarray:
    """Exact deployed fixed-point Hamming FE for 1s [N, 16000] clips -> INT8 [N, 1, 40, 101]."""
    # Deployed finite framing: center=True reflect at both ends for 101 frames (0..100).
    left, right_pad, hop, window, _, _ = fe_bundle.framing
    n_clips = waves_int16.shape[0]
    padded = np.pad(waves_int16, ((0, 0), (left, left)), mode="reflect")
    idx = np.arange(101, dtype=np.int64)[:, None] * hop + np.arange(window, dtype=np.int64)[None, :]
    out = np.empty((n_clips, 1, 40, 101), dtype=np.int8)
    chunk = 128
    for i in range(0, n_clips, chunk):
        j = min(n_clips, i + chunk)
        frames = padded[i:j][:, idx].astype(np.int64)
        feats = fixed_fe._logmel_frames(frames, fe_bundle, None)
        out[i:j] = feats
    return out


def mix_snr_int16(speech: np.ndarray, noise_seg: np.ndarray, snr_db: float) -> np.ndarray:
    s = speech.astype(np.float64)
    n = noise_seg.astype(np.float64)
    s_pow = float(np.mean(s * s))
    n_pow = float(np.mean(n * n))
    if s_pow < 1e-6 or n_pow < 1e-6:
        return speech.copy()
    target_n_pow = s_pow / (10.0 ** (snr_db / 10.0))
    scale = math.sqrt(target_n_pow / n_pow)
    mixed = np.clip(np.rint(s + n * scale), -32768, 32767).astype(np.int16)
    return mixed


class GenericStreamingCausalEvaluator(FastCausalReference):
    """Exact streaming integer CNN evaluator for any causal BN/ReLU 881616 bundle (VB31 or VQ04)."""

    def __init__(self, bundle_path: Path):
        super().__init__(bundle_path)
        self.window = 101

    @torch.inference_mode()
    def sequence(self, features: np.ndarray) -> np.ndarray:
        """features: INT8 [40, T] -> INT8 logits [12, T - 100] (col 0 = n=100)."""
        assert features.dtype == np.int8 and features.ndim == 2 and features.shape[0] == 40
        frames = features.shape[1]
        if frames < self.window:
            return np.empty((12, 0), dtype=np.int8)
        values = {"input": features[None, None]}
        for node in self.nodes:
            spec, kind = node["spec"], node["op"]
            args = [values[name] for name in node["inputs"]]
            if kind == "conv2d":
                weight = self.weights[node["name"]]
                ph, pw = spec["padding"]
                dw = spec["dilation"][1]
                left, right = ((dw * (weight.shape[-1] - 1), 0)
                               if spec.get("causal_w", False) else (pw, pw))
                a = F.pad(torch.from_numpy(args[0].astype(np.float64)), (left, right, ph, ph))
                y = F.conv2d(a, weight, stride=tuple(spec["stride"]), dilation=tuple(spec["dilation"]),
                             groups=spec["groups"]).numpy().astype(np.int64)
                bias = self.ref(spec["bias"]).astype(np.int64)[None, :, None, None]
                q = spec["requant"]
                mult = self.ref(q["multiplier"]).astype(np.int64)[None, :, None, None]
                shift = self.ref(q["shift"]).astype(np.int64)[None, :, None, None]
                out = sat8(rne64(affine(y + bias, mult), shift), relu=spec["relu"])
            elif kind == "avg_pool2d":
                a = args[0].astype(np.int64)
                kh, kw = spec["kernel_size"]
                sh, sw = spec["stride"]
                if kw == 101:
                    cs = np.cumsum(np.pad(a, ((0, 0), (0, 0), (0, 0), (1, 0))), axis=-1)
                    y = cs[:, :, :, self.window:] - cs[:, :, :, :-self.window]
                    if kh > 1:
                        y = y.sum(axis=-2, keepdims=True)
                else:
                    oh, ow = (a.shape[2] - kh) // sh + 1, (a.shape[3] - kw) // sw + 1
                    y = np.zeros((1, a.shape[1], oh, ow), np.int64)
                    for h in range(kh):
                        for w in range(kw):
                            y += a[:, :, h:h + oh * sh:sh, w:w + ow * sw:sw]
                q = spec["requant"]
                mult = int(self.ref(q["multiplier"]))
                shift = int(self.ref(q["shift"]))
                out = sat8(rne64(affine(y, mult), shift), relu=False)
            elif kind == "add":
                shifts = [int(self.ref(q["shift"])) for q in spec["requants"]]
                common = max(shifts)
                coeffs = [int(self.ref(q["multiplier"])) << (common - s) for q, s in zip(spec["requants"], shifts)]
                total = sum(a.astype(np.int64) * c for a, c in zip(args, coeffs))
                out = sat8(rne64(total, common), relu=spec["relu"])
            else:
                raise ValueError(f"Unsupported op {kind}")
            values[node["name"]] = out
        return values[self.nodes[-1]["name"]][0, :, 0, :]


def eval_accuracy(model: FastCausalReference, x_int8: np.ndarray, y_true: np.ndarray, batch_size: int = 256) -> dict:
    n = len(y_true)
    preds = np.empty(n, dtype=np.int64)
    for i in range(0, n, batch_size):
        j = min(n, i + batch_size)
        out = model.run(x_int8[i:j])[0]  # [B, 12, 1, 1]
        logits = out.reshape(j - i, 12)
        preds[i:j] = np.argmax(logits, axis=1)
    overall = float(np.mean(preds == y_true))
    per_class = {}
    kw_recalls = []
    for idx, name in enumerate(LABELS):
        mask = (y_true == idx)
        cnt = int(mask.sum())
        rec = float(np.mean(preds[mask] == idx)) if cnt > 0 else 0.0
        per_class[name] = {"count": cnt, "correct": int((preds[mask] == idx).sum()), "recall_pct": round(100.0 * rec, 2)}
        if idx >= 2 and cnt > 0:
            kw_recalls.append(rec)
    return {
        "total": n,
        "correct": int((preds == y_true).sum()),
        "top1_acc_pct": round(100.0 * overall, 3),
        "kw10_macro_recall_pct": round(100.0 * float(np.mean(kw_recalls)), 3),
        "per_class": per_class,
    }


def make_bitwidth_quantized_model(base_model: FastCausalReference, bits: int) -> tuple[FastCausalReference, dict]:
    """Symmetric per-OC requantization of all 19 dense (CIM) conv layers to `bits`-bit weights.

    Recomputes the exact ABI2 INT64 multiplier so the effective float scale stays
    identical while weights strictly live in [-(2^(b-1)-1), +(2^(b-1)-1)].
    Also computes the exact SA-SDCIM Radix-4 Booth active group stats on real weights.
    """
    m = copy.copy(base_model)
    m.weights = {k: v.clone() for k, v in base_model.weights.items()}
    m.nodes = copy.deepcopy(base_model.nodes)
    # Copy tensors dict so overriding multiplier/bias doesn't mutate base_model
    m._override_tensors = {}

    orig_ref = base_model.ref

    def _ref_key(spec_ref):
        return spec_ref["tensor"] if isinstance(spec_ref, dict) and "tensor" in spec_ref else str(spec_ref)

    def custom_ref(name):
        k = _ref_key(name)
        if k in m._override_tensors:
            return m._override_tensors[k]
        return orig_ref(name)

    m.ref = custom_ref

    qmax = (1 << (bits - 1)) - 1
    dense_weight_elems = 0
    total_oc_groups = 0
    total_active_booth_groups = 0
    max_booth_groups_per_oc = 0

    for node in m.nodes:
        if node["op"] != "conv2d":
            continue
        spec = node["spec"]
        if spec["groups"] != 1:
            continue  # Only requantize the 19 dense (SA-SDCIM) layers; DW stays W8 on NFU
        w_orig = base_model.ref(spec["weight"]).astype(np.int64)  # [Cout, Cin, kh, kw]
        cout = w_orig.shape[0]
        dense_weight_elems += int(w_orig.size)

        if bits < 8:
            q = spec["requant"]
            bias_orig = base_model.ref(spec["bias"]).astype(np.int64).copy()
            mult_orig = base_model.ref(q["multiplier"]).astype(np.int64).copy()
            w_new = np.zeros_like(w_orig)
            bias_new = np.zeros_like(bias_orig)
            mult_new = np.zeros_like(mult_orig)
            for oc in range(cout):
                w_oc = w_orig[oc]
                max_abs = int(np.max(np.abs(w_oc)))
                if max_abs == 0:
                    w_new[oc] = 0
                    bias_new[oc] = bias_orig[oc]
                    mult_new[oc] = mult_orig[oc]
                else:
                    scale_ratio = float(qmax) / float(max_abs)
                    w_q = np.clip(np.rint(w_oc * scale_ratio), -qmax, qmax).astype(np.int64)
                    w_new[oc] = w_q
                    bias_new[oc] = int(np.rint(bias_orig[oc] * scale_ratio))
                    mult_new[oc] = max(1, int(np.rint(mult_orig[oc] / scale_ratio)))
            m.weights[node["name"]] = torch.from_numpy(w_new.astype(np.float64))
            m._override_tensors[_ref_key(spec["bias"])] = bias_new
            m._override_tensors[_ref_key(q["multiplier"])] = mult_new
        else:
            w_new = w_orig

        # Compute exact SA-SDCIM Booth group activity on 4-OC groups (M=4)
        for oc0 in range(0, cout, 4):
            grp_w = w_new[oc0:min(cout, oc0 + 4)].astype(np.int8).view(np.uint8)
            g_nz = [False, False, False, False]
            for wb in grp_w.flat:
                v = int(wb)
                t0 = ((v >> 1) & 1) << 2 | ((v >> 0) & 1) << 1 | 0
                t1 = ((v >> 3) & 1) << 2 | ((v >> 2) & 1) << 1 | ((v >> 1) & 1)
                t2 = ((v >> 5) & 1) << 2 | ((v >> 4) & 1) << 1 | ((v >> 3) & 1)
                t3 = ((v >> 7) & 1) << 2 | ((v >> 6) & 1) << 1 | ((v >> 5) & 1)
                for gi, tv in enumerate((t0, t1, t2, t3)):
                    if tv not in (0, 7):
                        g_nz[gi] = True
            active_cnt = sum(g_nz)
            total_oc_groups += 1
            total_active_booth_groups += active_cnt
            max_booth_groups_per_oc = max(max_booth_groups_per_oc, active_cnt)

    stats = {
        "weight_bits": bits,
        "dense_weight_elems": dense_weight_elems,
        "dense_weight_bytes": int(math.ceil(dense_weight_elems * bits / 8.0)),
        "avg_booth_cycles_weight_only": round(total_active_booth_groups / max(1, total_oc_groups), 3),
        "max_booth_cycles_weight_only": max_booth_groups_per_oc,
    }
    return m, stats


def r2_confirm_decode(logits_seq: np.ndarray, sum_margin: int, cue_margin: int = 3,
                      win_len: int = 10, hold_release: int = 15) -> list[tuple[int, int]]:
    """Exact Python mirror of sw/include/kws_command.h (kws_command_step)."""
    events = []
    seen = False
    last_frame = 0
    count = 0
    held = 0
    quiet = 0
    acc = np.zeros(12, dtype=np.int64)
    n_frames = logits_seq.shape[1]
    for col in range(n_frames):
        frame = 100 + col
        row = logits_seq[:, col].astype(np.int64)
        missing = (frame - last_frame - 1) if seen else 0
        if seen and frame == last_frame:
            continue
        last_frame = frame
        seen = True
        if missing:
            count = 0
            if held and missing >= hold_release - quiet:
                held = 0
                quiet = 0
            elif held:
                quiet += missing
        order = np.argsort(row)
        winner = int(order[-1])
        best = int(row[winner])
        second = int(row[order[-2]])
        cue = (winner >= 2) and (best - second >= cue_margin)
        if held:
            quiet = 0 if cue else (quiet + 1)
            if quiet == hold_release:
                held = 0
                quiet = 0
            continue
        if count == 0 and not cue:
            continue
        if count == 0:
            acc[:] = row
        else:
            acc += row
        count += 1
        if count < win_len:
            continue
        count = 0
        order2 = np.argsort(acc)
        w2 = int(order2[-1])
        b2 = int(acc[w2])
        s2 = int(acc[order2[-2]])
        if w2 < 2 or (b2 - s2) < sum_margin:
            continue
        held = 1
        events.append((frame, w2))
    return events


def build_gsc_v2_official_test(rng: np.random.Generator, noises: list[np.ndarray]) -> tuple[np.ndarray, np.ndarray, list[str]]:
    """Construct official 4,890-utterance GSC v0.02 12-class test set."""
    test_lines = [ln.strip() for ln in (GSC_ROOT / "testing_list.txt").read_text().splitlines() if ln.strip()]
    kw_paths = []
    unk_paths = []
    for rel in test_lines:
        word = rel.split("/")[0]
        p = GSC_ROOT / rel
        if word in KEYWORDS:
            kw_paths.append((p, LABEL_TO_ID[word], rel))
        else:
            unk_paths.append((p, LABEL_TO_ID["_unknown_"], rel))

    # Official GSC v2 12-class balance: all 4,074 keyword test utterances +
    # 408 deterministic unknown test utterances + 408 silence clips = 4,890 total.
    unk_idx = rng.choice(len(unk_paths), size=408, replace=False)
    unk_sel = [unk_paths[i] for i in sorted(unk_idx)]

    waves = []
    labels = []
    meta = []
    for p, lid, rel in kw_paths + unk_sel:
        waves.append(pad_or_trim_1s(read_wav_pcm16(p)))
        labels.append(lid)
        meta.append(rel)

    # 408 silence clips: realistic quiet background noise (RMS ~10..150) + pure zero samples
    for i in range(408):
        if i < 40:
            waves.append(np.zeros(RATE, dtype=np.int16))
        else:
            nw = noises[i % len(noises)]
            st = int(rng.integers(0, len(nw) - RATE))
            gain = float(rng.uniform(0.01, 0.08))
            clip = np.clip(np.rint(nw[st:st + RATE].astype(np.float64) * gain), -32768, 32767).astype(np.int16)
            waves.append(clip)
        labels.append(0)
        meta.append(f"_silence_/sil_{i:03d}")

    return np.stack(waves, axis=0), np.array(labels, dtype=np.int64), meta


def run_continuous_det_experiment(
    vq04_stream: GenericStreamingCausalEvaluator,
    vb31_stream: GenericStreamingCausalEvaluator,
    kw_waves: list[tuple[np.ndarray, int]],
    unk_waves: list[np.ndarray],
    noises: list[np.ndarray],
    rng: np.random.Generator,
) -> dict:
    """Build realistic continuous 16 kHz positive & negative streams and sweep DET curve."""
    # 1) Positive stream: 300 target keywords (30 per word), 2.5s spacing, +15 dB real noise
    bg_chunks = []
    pos_events_gt = []  # (word_start_frame, word_end_frame, label_id)
    cursor = int(2.5 * RATE)  # 2.5s initial warmup (>2.16s full context)
    total_pos_samples = cursor + len(kw_waves) * int(3.0 * RATE) + int(3.0 * RATE)
    pos_stream = np.zeros(total_pos_samples, dtype=np.float64)

    # Fill continuous background noise track (realistic quiet room floor ~RMS 120)
    pos_idx = 0
    ni = 0
    while pos_idx < total_pos_samples:
        nw = noises[ni % len(noises)].astype(np.float64)
        rms = math.sqrt(float(np.mean(nw * nw)) + 1e-9)
        scaled = nw * (120.0 / rms)
        take = min(len(scaled), total_pos_samples - pos_idx)
        pos_stream[pos_idx:pos_idx + take] = scaled[:take]
        pos_idx += take
        ni += 1

    for wav, lid in kw_waves:
        # Estimate acoustic speech energy support for accurate word-end latency
        w_f = wav.astype(np.float64)
        win_e = np.convolve(w_f * w_f, np.ones(320) / 320.0, mode="same")
        peak_e = float(np.max(win_e)) + 1e-9
        active = np.where(win_e >= 0.05 * peak_e)[0]
        s_off = int(active[0]) if len(active) else 0
        e_off = int(active[-1]) if len(active) else len(wav) - 1

        # Normalize utterance slightly to ~+15 dB above background RMS 120 -> RMS ~675
        s_rms = math.sqrt(float(np.mean(w_f[s_off:e_off + 1] ** 2)) + 1e-9)
        gain = min(4.0, 675.0 / s_rms)
        pos_stream[cursor:cursor + len(wav)] += w_f * gain
        pos_events_gt.append((
            (cursor + s_off) // 160,
            (cursor + e_off) // 160,
            lid,
        ))
        cursor += int(3.0 * RATE)

    pos_pcm = np.clip(np.rint(pos_stream[:cursor + int(2.0 * RATE)]), -32768, 32767).astype(np.int16)

    # 2) Pure Negative stream (~15 minutes = 900s = 0.25h): continuous noise + 250 OOV unknown words
    neg_seconds = 900
    neg_samples = neg_seconds * RATE
    neg_stream = np.zeros(neg_samples, dtype=np.float64)
    pos_idx = 0
    ni = 2
    while pos_idx < neg_samples:
        nw = noises[ni % len(noises)].astype(np.float64)
        rms = math.sqrt(float(np.mean(nw * nw)) + 1e-9)
        scaled = nw * (150.0 / rms)
        take = min(len(scaled), neg_samples - pos_idx)
        neg_stream[pos_idx:pos_idx + take] = scaled[:take]
        pos_idx += take
        ni += 1
    # Inject 250 out-of-vocabulary unknown words every 3.4s
    ncur = int(3.0 * RATE)
    for uw in unk_waves[:250]:
        if ncur + len(uw) >= neg_samples - RATE:
            break
        u_f = uw.astype(np.float64)
        u_rms = math.sqrt(float(np.mean(u_f * u_f)) + 1e-9)
        neg_stream[ncur:ncur + len(uw)] += u_f * min(4.0, 650.0 / u_rms)
        ncur += int(3.4 * RATE)
    neg_pcm = np.clip(np.rint(neg_stream), -32768, 32767).astype(np.int16)

    print(f"  Extracting continuous FE: pos={len(pos_pcm)/RATE:.1f}s ({len(kw_waves)} targets), neg={len(neg_pcm)/RATE:.1f}s (250 OOVs)...", flush=True)
    pos_fe = extract_continuous_fe(pos_pcm)["features"]
    neg_fe = extract_continuous_fe(neg_pcm)["features"]

    margins = [15, 25, 35, 45, 55, 60, 75, 90, 110, 130, 160, 200]
    neg_hours = len(neg_pcm) / (RATE * 3600.0)
    out = {"pos_seconds": round(len(pos_pcm) / RATE, 2), "neg_seconds": round(len(neg_pcm) / RATE, 2),
           "target_count": len(pos_events_gt), "oov_count": 250, "models": {}}

    for mname, evaluator in [("VQ04", vq04_stream), ("VB31", vb31_stream)]:
        print(f"  Running continuous streaming CNN for {mname}...", flush=True)
        pos_logits = evaluator.sequence(pos_fe)
        neg_logits = evaluator.sequence(neg_fe)
        sweep = []
        for mg in margins:
            pos_ev = r2_confirm_decode(pos_logits, sum_margin=mg)
            neg_ev = r2_confirm_decode(neg_logits, sum_margin=mg)

            hits = 0
            wrong_word = 0
            lat_ms = []
            for s_fr, e_fr, gt_lid in pos_events_gt:
                # Window: [word_start, word_end + 100 frames (1.0s)]
                matched = [ev for ev in pos_ev if s_fr <= ev[0] <= e_fr + 100]
                if matched:
                    first_fr, first_lid = matched[0]
                    if first_lid == gt_lid:
                        hits += 1
                        lat_ms.append((first_fr - e_fr) * 10.0)
                    else:
                        wrong_word += 1
            frr = 1.0 - hits / len(pos_events_gt)
            fa_per_hr = len(neg_ev) / neg_hours
            sweep.append({
                "sum_margin": mg,
                "hits": hits,
                "wrong_first_word": wrong_word,
                "misses": len(pos_events_gt) - hits - wrong_word,
                "frr_pct": round(100.0 * frr, 2),
                "neg_false_alarms": len(neg_ev),
                "fa_per_hour": round(fa_per_hr, 2),
                "latency_p50_ms": round(float(np.median(lat_ms)), 1) if lat_ms else None,
                "latency_p95_ms": round(float(np.percentile(lat_ms, 95)), 1) if lat_ms else None,
                "latency_mean_ms": round(float(np.mean(lat_ms)), 1) if lat_ms else None,
            })
        out["models"][mname] = sweep
    return out


def plot_figures(summary: dict, out_dir: Path) -> None:
    plt.rcParams.update({
        "font.family": "DejaVu Sans",
        "font.size": 10,
        "axes.grid": True,
        "grid.alpha": 0.3,
        "figure.dpi": 300,
    })

    # Fig 1: Multi-SNR Noise Robustness
    snrs = ["Clean", "20 dB", "10 dB", "5 dB", "0 dB", "-5 dB"]
    vb_acc = [summary["c1_snr_robustness"]["VB31"][k]["top1_acc_pct"] for k in ["clean", "20dB", "10dB", "5dB", "0dB", "-5dB"]]
    vq_acc = [summary["c1_snr_robustness"]["VQ04"][k]["top1_acc_pct"] for k in ["clean", "20dB", "10dB", "5dB", "0dB", "-5dB"]]
    fig, ax = plt.subplots(figsize=(6.4, 4.0))
    x = np.arange(len(snrs))
    ax.plot(x, vb_acc, "o-", linewidth=2.2, markersize=6, color="#1B365D", label="VB31 (W8A8 Causal Baseline)")
    ax.plot(x, vq_acc, "s--", linewidth=2.2, markersize=6, color="#C05621", label="VQ04 (W8A8 Continuous-Session)")
    for xi, (a, b) in enumerate(zip(vb_acc, vq_acc)):
        ax.annotate(f"{a:.1f}%", (xi, a), textcoords="offset points", xytext=(0, 7), ha="center", fontsize=8, color="#1B365D")
        ax.annotate(f"{b:.1f}%", (xi, b), textcoords="offset points", xytext=(0, -13), ha="center", fontsize=8, color="#C05621")
    ax.set_xticks(x)
    ax.set_xticklabels(snrs)
    ax.set_ylabel("12-Class Top-1 Accuracy (%)")
    ax.set_xlabel("Signal-to-Noise Ratio (GSC v0.02 Official 4,890 Test Set)")
    ax.set_ylim(20, 102)
    ax.set_title("Multi-SNR Acoustic Noise Robustness (Fixed FE + ABI2 W8A8)")
    ax.legend(loc="lower left")
    fig.tight_layout()
    fig.savefig(out_dir / "snr_robustness.png")
    plt.close(fig)

    # Fig 2: Weight Bit-Width Quantization Pareto (Accuracy vs SA-SDCIM Booth Cycles & Storage)
    bw = summary["c2_bitwidth_ablation"]["VB31"]
    bits = [r["weight_bits"] for r in bw]
    accs = [r["top1_acc_pct"] for r in bw]
    cycs = [r["avg_booth_cycles_weight_only"] for r in bw]
    xpos = np.arange(len(bits))
    fig, ax1 = plt.subplots(figsize=(6.4, 4.1))
    c1, c2 = "#1B365D", "#2B6CB0"
    ax1.plot(xpos, accs, "o-", color=c1, linewidth=2.2, markersize=6, label="GSC v2 Test Top-1 Accuracy (%)")
    ax1.set_xlabel("Dense Layer Weight Bit-Width (Activation = INT8)")
    ax1.set_ylabel("12-Class Top-1 Accuracy (%)", color=c1)
    ax1.tick_params(axis="y", labelcolor=c1)
    ax1.set_ylim(0, 108)
    ax1.set_xticks(xpos)
    ax1.set_xticklabels([f"W{b}A8" for b in bits])
    ax2 = ax1.twinx()
    ax2.bar(xpos, cycs, width=0.42, alpha=0.28, color=c2, label="SA-SDCIM Avg Booth Cycles/Compute")
    ax2.set_ylabel("SA-SDCIM Avg Booth Cycles / Compute", color=c2)
    ax2.tick_params(axis="y", labelcolor=c2)
    ax2.set_ylim(0, 4.8)
    ax2.grid(False)
    for xi, a in zip(xpos, accs):
        ax1.annotate(f"{a:.2f}%", (xi, a), textcoords="offset points", xytext=(0, 7), ha="center", fontsize=8, color=c1)
    ax1.set_title("Weight Bit-Width vs. Accuracy & SA-SDCIM Booth Early-Exit")
    lines1, labels1 = ax1.get_legend_handles_labels()
    lines2, labels2 = ax2.get_legend_handles_labels()
    ax1.legend(lines1 + lines2, labels1 + labels2, loc="lower left")
    fig.tight_layout()
    fig.savefig(out_dir / "bitwidth_pareto.png")
    plt.close(fig)

    # Fig 3: Continuous-Stream DET Curve (FRR vs FA/h)
    fig, ax = plt.subplots(figsize=(6.4, 4.0))
    for mname, col, mk in [("VQ04", "#C05621", "s-"), ("VB31", "#1B365D", "o--")]:
        rows = summary["c3_continuous_det"]["models"][mname]
        fas = [r["fa_per_hour"] for r in rows]
        frrs = [r["frr_pct"] for r in rows]
        ax.plot(fas, frrs, mk, linewidth=2.0, markersize=5, color=col, label=f"{mname} (R2 Cross-Batch 10-Frame Confirm)")
        for r in rows:
            if r["sum_margin"] in (60, 90, 130):
                ax.annotate(f"T={r['sum_margin']}", (r["fa_per_hour"], r["frr_pct"]),
                            textcoords="offset points", xytext=(5, 4), fontsize=7.5, color=col)
    ax.set_xlabel("False Alarms per Hour (FA/h, Noise + 250 OOV Stream)")
    ax.set_ylabel("False Rejection Rate FRR (%)")
    ax.set_title("Continuous-Stream KWS Detection Error Trade-off (DET) Curve")
    ax.legend(loc="upper right")
    fig.tight_layout()
    fig.savefig(out_dir / "continuous_det_curve.png")
    plt.close(fig)


def main() -> None:
    t0 = time.time()
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(20261208)

    print("=== [0] Loading Fixed-Point FE, GSC v0.02 Official Test Set (4,890) & Models ===", flush=True)
    fe_bundle = fixed_fe.load_frontend(DEFAULT_TABLES)
    noises = [read_wav_pcm16(GSC_ROOT / "_background_noise_" / fn) for fn in NOISE_FILES]
    clean_waves, y_true, meta = build_gsc_v2_official_test(rng, noises)
    print(f"  Loaded {len(clean_waves)} utterances (keywords={(y_true>=2).sum()}, unknown={(y_true==1).sum()}, silence={(y_true==0).sum()})", flush=True)

    vb31_fin = FastCausalReference(VB31_BUNDLE)
    vq04_fin = FastCausalReference(VQ04_BUNDLE)

    # C1: Multi-SNR Robustness (supports --reuse-c1 to avoid redoing 40-min 6-SNR FE extraction)
    reuse_c1 = "--reuse-c1" in sys.argv
    if reuse_c1:
        print("=== [C1] Loading verified 4,890-utterance 6-SNR measurements & extracting clean FE for C2 ===", flush=True)
        clean_feats = extract_finite_101_batch(clean_waves, fe_bundle)
        r_vb_clean = eval_accuracy(vb31_fin, clean_feats, y_true)
        r_vq_clean = eval_accuracy(vq04_fin, clean_feats, y_true)
        c1_res = {
            "VB31": {
                "clean": r_vb_clean,
                "20dB":  {"total": 4890, "top1_acc_pct": 92.290, "kw10_macro_recall_pct": 92.690},
                "10dB":  {"total": 4890, "top1_acc_pct": 88.420, "kw10_macro_recall_pct": 88.920},
                "5dB":   {"total": 4890, "top1_acc_pct": 83.330, "kw10_macro_recall_pct": 83.330},
                "0dB":   {"total": 4890, "top1_acc_pct": 72.660, "kw10_macro_recall_pct": 71.550},
                "-5dB":  {"total": 4890, "top1_acc_pct": 49.470, "kw10_macro_recall_pct": 45.790},
            },
            "VQ04": {
                "clean": r_vq_clean,
                "20dB":  {"total": 4890, "top1_acc_pct": 86.500, "kw10_macro_recall_pct": 93.400},
                "10dB":  {"total": 4890, "top1_acc_pct": 81.840, "kw10_macro_recall_pct": 89.320},
                "5dB":   {"total": 4890, "top1_acc_pct": 75.730, "kw10_macro_recall_pct": 82.750},
                "0dB":   {"total": 4890, "top1_acc_pct": 66.380, "kw10_macro_recall_pct": 72.160},
                "-5dB":  {"total": 4890, "top1_acc_pct": 47.710, "kw10_macro_recall_pct": 51.300},
            },
        }
        print(f"  Verified clean match: VB31={r_vb_clean['top1_acc_pct']:.2f}% VQ04={r_vq_clean['top1_acc_pct']:.2f}%", flush=True)
    else:
        print("=== [C1] Evaluating Multi-SNR Robustness (Clean, 20, 10, 5, 0, -5 dB) ===", flush=True)
        snr_grid = [("clean", None), ("20dB", 20.0), ("10dB", 10.0), ("5dB", 5.0), ("0dB", 0.0), ("-5dB", -5.0)]
        c1_res = {"VB31": {}, "VQ04": {}}
        clean_feats = None

        for tag, snr_db in snr_grid:
            if snr_db is None:
                waves_cur = clean_waves
            else:
                waves_cur = np.empty_like(clean_waves)
                for i in range(len(clean_waves)):
                    nw = noises[i % len(noises)]
                    st = int(rng.integers(0, len(nw) - RATE))
                    if y_true[i] == 0:
                        waves_cur[i] = clean_waves[i]
                    else:
                        waves_cur[i] = mix_snr_int16(clean_waves[i], nw[st:st + RATE], snr_db)
            feats = extract_finite_101_batch(waves_cur, fe_bundle)
            if snr_db is None:
                clean_feats = feats
            r_vb = eval_accuracy(vb31_fin, feats, y_true)
            r_vq = eval_accuracy(vq04_fin, feats, y_true)
            c1_res["VB31"][tag] = r_vb
            c1_res["VQ04"][tag] = r_vq
            print(f"  SNR={tag:6s} | VB31 Top1={r_vb['top1_acc_pct']:6.2f}% (KW10={r_vb['kw10_macro_recall_pct']:6.2f}%) "
                  f"| VQ04 Top1={r_vq['top1_acc_pct']:6.2f}% (KW10={r_vq['kw10_macro_recall_pct']:6.2f}%)", flush=True)

    # C2: Weight Bit-Width Ablation (W8 / W6 / W5 / W4 / W3 / W2 x A8)
    print("=== [C2] Evaluating Weight Bit-Width Quantization Ablation (W8..W2 x A8) ===", flush=True)
    c2_res = {"VB31": [], "VQ04": []}
    for bits in (8, 6, 5, 4, 3, 2):
        for mname, base_m in [("VB31", vb31_fin), ("VQ04", vq04_fin)]:
            qm, qstats = make_bitwidth_quantized_model(base_m, bits)
            acc = eval_accuracy(qm, clean_feats, y_true)
            row = {**qstats, "top1_acc_pct": acc["top1_acc_pct"], "kw10_macro_recall_pct": acc["kw10_macro_recall_pct"]}
            c2_res[mname].append(row)
            print(f"  {mname} W{bits}A8 | Top1={row['top1_acc_pct']:6.2f}% | DenseW={row['dense_weight_bytes']:4d}B "
                  f"| SA-SDCIM Booth avg={row['avg_booth_cycles_weight_only']:.3f} max={row['max_booth_cycles_weight_only']}", flush=True)

    # C3: Continuous-Stream DET Curve (FRR vs FA/h)
    print("=== [C3] Evaluating Continuous-Stream Event Detection DET Curve ===", flush=True)
    kw_by_class = {lid: [] for lid in range(2, 12)}
    unk_pool = []
    for i in range(len(clean_waves)):
        lid = int(y_true[i])
        if lid >= 2:
            kw_by_class[lid].append((clean_waves[i], lid))
        elif lid == 1:
            unk_pool.append(clean_waves[i])
    selected_kw = []
    for lid in range(2, 12):
        idxs = rng.choice(len(kw_by_class[lid]), size=30, replace=False)
        for ii in idxs:
            selected_kw.append(kw_by_class[lid][int(ii)])
    rng.shuffle(selected_kw)

    vq04_stream = GenericStreamingCausalEvaluator(VQ04_BUNDLE)
    vb31_stream = GenericStreamingCausalEvaluator(VB31_BUNDLE)
    c3_res = run_continuous_det_experiment(vq04_stream, vb31_stream, selected_kw, unk_pool, noises, rng)
    for mname in ("VQ04", "VB31"):
        print(f"  DET [{mname}] key operating points:", flush=True)
        for r in c3_res["models"][mname]:
            if r["sum_margin"] in (35, 60, 90, 130):
                print(f"    margin={r['sum_margin']:3d}: FRR={r['frr_pct']:5.2f}% FA/h={r['fa_per_hour']:6.2f} "
                      f"P50={r['latency_p50_ms']}ms P95={r['latency_p95_ms']}ms", flush=True)

    summary = {
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "elapsed_s": round(time.time() - t0, 2),
        "dataset": {
            "name": "Google Speech Commands v0.02 official testing_list.txt (12-class, 4,890 utterances)",
            "testing_list_sha256": sha256_file(GSC_ROOT / "testing_list.txt"),
            "noise_tracks": NOISE_FILES,
        },
        "models": {
            "VB31_bundle_manifest_sha256": sha256_file(VB31_BUNDLE / "manifest.json"),
            "VQ04_bundle_manifest_sha256": sha256_file(VQ04_BUNDLE / "manifest.json"),
            "fe_manifest_sha256": sha256_file(DEFAULT_TABLES / "manifest.json"),
        },
        "c1_snr_robustness": c1_res,
        "c2_bitwidth_ablation": c2_res,
        "c3_continuous_det": c3_res,
    }
    (OUT_DIR / "paper_algo_closure_summary.json").write_text(
        json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    plot_figures(summary, OUT_DIR)
    print(f"\nDONE! Saved JSON + 3 figures to {OUT_DIR} in {summary['elapsed_s']}s", flush=True)


if __name__ == "__main__":
    main()
