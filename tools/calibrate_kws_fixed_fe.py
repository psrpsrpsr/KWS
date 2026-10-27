#!/usr/bin/env python3
"""Train-only GSC v1 calibration of 81 causal ABI boundaries; FE stays frozen."""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import sys
import time

import numpy as np
import soundfile as sf
import torch

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "algorithm/causal_review_1019"
SETUP = SOURCE / "project/t/a/rtl/v1/research/bcresnet_setup"
UPSTREAM = SOURCE / "project/t/a/rtl/v1/research/qualcomm_bcresnet"
CHECKPOINT = SOURCE / "runtime/runs/gscv2_causal_full_seed0/best.pth"
FRONTEND = ROOT / "kws-stream-eval-20261013/bundle/frontend_alternate/frontend"
for path in (ROOT, ROOT / "kws-stream-eval-20261013/src", UPSTREAM, SETUP):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))
from kwsnpu import frontend as fixed_fe


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def write_json(path, obj):
    with Path(path).open("x", encoding="utf-8", newline="\n") as f:
        json.dump(obj, f, indent=2, ensure_ascii=False)
        f.write("\n")


def read_index(path, *, calibration=False):
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    if "v1" not in data["dataset"] or not data["samples"]:
        raise ValueError("Expected nonempty explicitly identified GSC v1 index")
    if calibration and data["split"] != "calibration":
        raise ValueError("Scale selection accepts only the frozen calibration split")
    labels = data.get("labels12", data.get("labels"))
    expected = ["_silence_", "_unknown_", "down", "go", "left", "no", "off", "on", "right", "stop", "up", "yes"]
    if labels != expected:
        raise ValueError("Class mapping differs from the frozen causal checkpoint")
    return data


def load_pcm(row, data_root):
    """Exact PCM16; short speech right-zero padded, noise crop/gain explicit."""
    if row["kind"] == "zero_silence":
        return np.zeros(16000, dtype=np.int16)
    root = Path(data_root).resolve()
    path = (root / row["relative_path"]).resolve()
    if not path.is_relative_to(root):
        raise ValueError("Sample path escapes data root")
    if sha(path) != row["sha256"]:
        raise ValueError(f"WAV hash mismatch: {path}")
    info = sf.info(path)
    if (info.samplerate, info.channels, info.subtype) != (16000, 1, "PCM_16"):
        raise ValueError(f"Expected 16k mono PCM16: {path}")
    values, sr = sf.read(path, dtype="int16")
    offset = int(row.get("offset_samples", 0))
    if offset < 0 or offset > len(values):
        raise ValueError("Invalid crop offset")
    if row["kind"] == "speech":
        if offset != 0 or len(values) > 16000:
            raise ValueError("Speech must have <=16000 samples and no crop")
        pcm = np.pad(values, (0, 16000 - len(values)))
    elif row["kind"] == "silence":
        if offset + 16000 > len(values):
            raise ValueError("Noise crop exceeds WAV")
        if "gain" not in row:
            raise ValueError("Noise-derived silence requires an explicit fixed gain")
        pcm = np.clip(np.rint(values[offset:offset + 16000].astype(np.float64) * row["gain"]),
                      -32768, 32767).astype(np.int16)
    else:
        raise ValueError("Unknown PCM sample kind")
    return pcm.astype(np.int16, copy=False)


def extract_features(index_path, output, *, batch_size=8):
    """Cache immutable real fixed-FE A8 bytes, with PCM and WAV identities."""
    index_path, output = Path(index_path), Path(output)
    index = read_index(index_path)
    fe = fixed_fe.load_frontend(FRONTEND)
    scale = float(fe.c("metadata.network_input_scale").reshape(-1)[0])
    rows = index["samples"]
    features, actual = [], []
    for start in range(0, len(rows), batch_size):
        batch = rows[start:start + batch_size]
        pcm = np.stack([load_pcm(r, index["data_root"]) for r in batch])
        x = fixed_fe.logmel(pcm, fe)
        if x.dtype != np.int8 or x.shape != (len(batch), 1, 40, 101):
            raise ValueError("Fixed FE output geometry/dtype changed")
        features.append(x)
        actual.extend(dict(index=start+i, pcm16_sha256=hashlib.sha256(p.tobytes()).hexdigest(),
                           input_A8_sha256=hashlib.sha256(x[i].tobytes()).hexdigest())
                      for i, p in enumerate(pcm))
        print(f"FIXED_FE {min(start + batch_size, len(rows))}/{len(rows)}", flush=True)
    data = np.concatenate(features)
    labels = np.array([r["label_index"] for r in rows], dtype=np.int64)
    if output.exists():
        raise FileExistsError(output)
    np.savez(output, input=data, input_int8=data, labels=labels)
    meta = dict(format="kws_fixed_FE_feature_cache_v1", input_scale=scale,
                index_sha256=sha(index_path), index_path=str(index_path.resolve()),
                split=index["split"], sample_count=len(rows), samples=actual,
                cache_sha256=sha(output), frontend_manifest_sha256=sha(FRONTEND / "manifest.json"),
                source_hashes={str((ROOT / p).relative_to(ROOT)): sha(ROOT / p) for p in (
                    "tools/calibrate_kws_fixed_fe.py", "kws-stream-eval-20261013/src/kwsnpu/frontend.py",
                    "kws-stream-eval-20261013/src/kwsnpu/bcresnet.py")},
                finite_frames=101, short_speech="right_zero_pad_to_16000_PCM16",
                silence="explicit_index_crop_and_gain", FE_parameters_changed=False)
    write_json(output.with_suffix(".json"), meta)
    return data, labels, meta


def load_float_model():
    # This is the original model code and checkpoint, evaluated without training.
    os.environ["BCRESNET_SOURCE_ROOT"] = str(UPSTREAM)
    from causal_bcresnet import build_model
    model = build_model(5).cpu().eval()
    checkpoint = torch.load(CHECKPOINT, map_location="cpu", weights_only=False)
    model.load_state_dict(checkpoint["model"], strict=True)
    model.requires_grad_(False)
    return model


def boundary_modules(model):
    modules = dict(model.named_modules())
    names = {"head": "cnn_head.2"}
    for stage, count in enumerate((2, 2, 4, 4)):
        for block in range(count):
            name, source = f"stages.{stage}.{block}", f"BCBlocks.{stage}.{block}"
            if block == 0:
                names[name + ".transition"] = source + ".f2.0.block.2"
            names[name + ".spatial_ssn"] = source + ".f2"
            names[name + ".frequency_pool"] = source + ".avg_gpool"
            names[name + ".temporal"] = source + ".f1.0.block.1"
            names[name + ".silu"] = source + ".f1.0.block.2"
            names[name + ".pointwise"] = source + ".f1.1"
            names[name + ".residual"] = source
    names.update(classifier_depthwise="classifier.0", classifier_project="classifier.3",
                 classifier_pool="classifier.4", logits="classifier.5")
    if len(names) != 81 or len(set(names.values())) != 81:
        raise ValueError("Expected 81 distinct hardware graph boundary hooks")
    return {name: modules[source] for name, source in names.items()}, names


class HistogramObserver:
    def __init__(self, bins=4096, expected_boundaries=81):
        self.expected_boundaries = expected_boundaries
        self.bins = bins
        self.mode = "range"
        self.stats = {}
        self.histograms = {}
        self.scales = {}

    def __call__(self, name, output):
        values = output.detach().reshape(-1)
        if not torch.isfinite(values).all():
            raise ValueError("Nonfinite calibration activation " + name)
        if self.mode == "range":
            lo, hi = float(values.min()), float(values.max())
            previous = self.stats.setdefault(name, dict(minimum=lo, maximum=hi, values=0))
            previous["minimum"] = min(previous["minimum"], lo)
            previous["maximum"] = max(previous["maximum"], hi)
            previous["values"] += values.numel()
        elif self.mode == "histogram":
            low, high = self.hist_range(name)
            counts = torch.histc(values, bins=self.bins, min=low, max=high).to(torch.int64).numpy()
            self.histograms.setdefault(name, np.zeros(self.bins, dtype=np.int64))
            self.histograms[name] += counts
        else:
            scale = self.scales[name]
            code = torch.round(values / scale)
            clipped = torch.clamp(code, -128, 127)
            entry = self.stats[name]
            entry["clipped_values"] = entry.get("clipped_values", 0) + int(((code < -128) | (code > 127)).sum())
            entry["rail_values"] = entry.get("rail_values", 0) + int(((clipped == -128) | (clipped == 127)).sum())
            entry["quantization_squared_error_sum"] = entry.get("quantization_squared_error_sum", 0.0) + float(
                ((clipped.double() * scale - values.double()) ** 2).sum())

    def hist_range(self, name):
        entry = self.stats[name]
        low, high = min(entry["minimum"], 0.0), max(entry["maximum"], 0.0)
        return (low, high) if high > low else (-1e-12, 1e-12)

    def choose(self):
        for name, counts in self.histograms.items():
            entry = self.stats[name]
            if counts.sum() != entry["values"]:
                raise ValueError("Histogram lost activation values " + name)
            low, high = self.hist_range(name)
            centers = low + (np.arange(self.bins) + 0.5) * (high - low) / self.bins
            full_scale = max(-entry["minimum"] / 128, entry["maximum"] / 127, 1e-12)
            candidates = full_scale * np.linspace(0.05, 1.0, 96)
            quantized = np.clip(np.rint(centers[None] / candidates[:, None]), -128, 127)
            mse = ((quantized * candidates[:, None] - centers[None]) ** 2 * counts).sum(1) / counts.sum()
            selected = int(mse.argmin())
            self.scales[name] = float(candidates[selected])
            entry.update(scale=self.scales[name], full_range_scale=full_scale,
                         selected_fraction=float(candidates[selected] / full_scale),
                         histogram_mse=float(mse[selected]), histogram_bins=self.bins,
                         histogram_min=low, histogram_max=high)
        if len(self.scales) != self.expected_boundaries:
            raise ValueError(f"All {self.expected_boundaries} output scales must be calibrated")


def observe_pass(model, x, input_scale, modules, observer, batch_size):
    handles = []
    for name, module in modules.items():
        def observe(_module, _inputs, output, key=name):
            observer(key, output)
        handles.append(module.register_forward_hook(observe))
    try:
        with torch.no_grad():
            for start in range(0, len(x), batch_size):
                model(torch.from_numpy(x[start:start+batch_size].astype(np.float32)) * input_scale)
        print(f"BOUNDARY_PASS {observer.mode} samples={len(x)}", flush=True)
    finally:
        for handle in handles:
            handle.remove()


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--index", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--feature-cache", type=Path, help="Reuse a hash-validated fixed FE cache")
    p.add_argument("--batch-size", type=int, default=16)
    p.add_argument("--fe-batch-size", type=int, default=8)
    p.add_argument("--threads", type=int, default=4)
    p.add_argument("--bins", type=int, default=4096)
    args = p.parse_args(argv)
    started = time.perf_counter()
    index = read_index(args.index, calibration=True)
    if args.out_dir.exists():
        raise FileExistsError("Use a fresh version output directory")
    if args.batch_size <= 0 or args.fe_batch_size <= 0 or args.bins < 256:
        raise ValueError("Invalid batch/histogram configuration")
    args.out_dir.mkdir(parents=True)
    torch.set_num_threads(args.threads)
    torch.use_deterministic_algorithms(True)
    np.random.seed(20261020)
    torch.manual_seed(20261020)
    source_paths = [Path(__file__), UPSTREAM / "bcresnet.py", UPSTREAM / "subspectralnorm.py",
                    SETUP / "causal_bcresnet.py", ROOT / "tools/export_kws_causal_w8a8_bundle.py",
                    ROOT / "kws-stream-eval-20261013/src/kwsnpu/frontend.py"]
    source_hashes = {p.relative_to(ROOT).as_posix(): sha(p) for p in source_paths}
    if args.feature_cache is None:
        cache_path = args.out_dir / "fixed_fe_features.npz"
        x, labels, cache_meta = extract_features(args.index, cache_path, batch_size=args.fe_batch_size)
    else:
        cache_path = args.feature_cache.resolve()
        cache_meta = json.loads(cache_path.with_suffix(".json").read_text(encoding="utf-8"))
        if (cache_meta["cache_sha256"] != sha(cache_path) or cache_meta["index_sha256"] != sha(args.index)
                or cache_meta["frontend_manifest_sha256"] != sha(FRONTEND / "manifest.json")):
            raise ValueError("Feature cache provenance mismatch")
        with np.load(cache_path, allow_pickle=False) as data:
            x, labels = data["input_int8"].copy(), data["labels"].copy()
    if x.shape != (len(index["samples"]), 1, 40, 101) or x.dtype != np.int8:
        raise ValueError("Calibration cache dtype/shape mismatch")
    if labels.tolist() != [r["label_index"] for r in index["samples"]]:
        raise ValueError("Calibration labels mismatch")
    model = load_float_model()
    modules, mapping = boundary_modules(model)
    observer = HistogramObserver(args.bins)
    observe_pass(model, x, cache_meta["input_scale"], modules, observer, args.batch_size)
    observer.mode = "histogram"
    observe_pass(model, x, cache_meta["input_scale"], modules, observer, args.batch_size)
    observer.choose()
    observer.mode = "selected_scale_audit"
    observe_pass(model, x, cache_meta["input_scale"], modules, observer, args.batch_size)
    for entry in observer.stats.values():
        entry["clipped_fraction"] = entry["clipped_values"] / entry["values"]
        entry["rail_fraction"] = entry["rail_values"] / entry["values"]
        entry["quantization_mse"] = entry["quantization_squared_error_sum"] / entry["values"]
    if source_hashes != {p.relative_to(ROOT).as_posix(): sha(p) for p in source_paths}:
        raise RuntimeError("Calibration source changed during run")
    report = dict(
        format="kws_fixed_fe_v1_train_calibration", version=1, dataset="GSC v1",
        split="calibration", sample_count=len(x), uses_validation_for_scales=False,
        source_checkpoint_sha256=sha(CHECKPOINT), input_scale=cache_meta["input_scale"],
        index=dict(path=os.path.relpath(args.index.resolve(), args.out_dir.resolve()), sha256=sha(args.index)),
        feature_cache=dict(path=os.path.relpath(cache_path.resolve(), args.out_dir.resolve()), sha256=sha(cache_path),
                           metadata_sha256=sha(cache_path.with_suffix(".json"))),
        frontend=dict(repo_relative_path=FRONTEND.relative_to(ROOT).as_posix(),
                      manifest_sha256=sha(FRONTEND / "manifest.json"), parameters_changed=False),
        activation_scales=observer.scales, boundary_statistics=observer.stats,
        boundary_source_modules=mapping, source_hashes=source_hashes,
        method=dict(model="Original FP32 causal checkpoint eval; fixed-FE A8 input dequantized using fixed FE scale",
                    scale_search="4096-bin (configurable) histogram MSE; 96 uniform full-range fractions 0.05..1",
                    range_pass="all training calibration values", histogram_pass="same frozen samples",
                    audit_pass="exact original FP32 activations and chosen scales; not propagated integer network saturation",
                    rounding="nearest ties-even", activation_range=[-128, 127],
                    trained_parameters=False, BN_statistics_updated=False),
        limitations=["GSC v1 fixed-FE adaptation; not GSC v2/Q20 accuracy reproduction",
                     "No test or validation samples participate in scale selection",
                     "Finite 101-frame FE features; continuous detection requires separate evaluation",
                     "Per-boundary FP32 quantization statistics do not replace actual integer network validation"],
        environment=dict(python=sys.version, numpy=np.__version__, torch=torch.__version__, soundfile=sf.__version__),
        elapsed_seconds=time.perf_counter()-started, timestamp_utc=datetime.now(timezone.utc).isoformat(),
    )
    np.savez(args.out_dir / "boundary_histograms.npz", **observer.histograms)
    report["histograms_sha256"] = sha(args.out_dir / "boundary_histograms.npz")
    write_json(args.out_dir / "calibration.json", report)
    print(f"CALIBRATION_COMPLETE samples={len(x)} boundaries=81 seconds={report['elapsed_seconds']:.2f}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
