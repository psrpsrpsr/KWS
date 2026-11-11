"""Software-only silence-gating evaluator for the frozen VB31 deployment.

The accelerated graph uses float64 solely as an exact integer convolution
carrier, with the existing range proof and INT64 RNE/saturation post-ops.
It is checked against PackedStream; it is not new RTL or timing evidence.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.kws_causal_fast_reference import FastCausalReference, affine, magnitude, rne64, sat8
from tools.kws_stream_reference import PackedStream
from tools.kws_stream_common import read_json

IMAGE = ROOT / "build/kws_v3/compile_r2/image/model_image.bin"
MANIFEST = IMAGE.with_name("manifest.json")
BUNDLE = ROOT / "build/kws_v3/model_r1/canonical"
SCHEDULE = ROOT / "build/kws_v3/stream_r1/stream_schedule.json"
EXPECTED_IMAGE_SHA256 = "855328fb6ecd5e43c7ed2d75d1f4e83b9f477aa84a031dbe6796af72f3b08f22"


class SilenceStreamEvaluator(FastCausalReference):
    """Exact all-hop integer CNN evaluation with explicit wall-clock mapping."""

    def __init__(self, bundle=BUNDLE, image=IMAGE, manifest=MANIFEST, schedule=SCHEDULE):
        super().__init__(bundle)
        self.image_bytes, self.manifest_bytes = Path(image).read_bytes(), Path(manifest).read_bytes()
        self.schedule = read_json(schedule)
        # Authenticate the ABI image, sidecar, schema and schedule together.
        packed = PackedStream(self.image_bytes, self.manifest_bytes, self.schedule)
        digest = hashlib.sha256(self.image_bytes).hexdigest()
        if digest != EXPECTED_IMAGE_SHA256:
            raise ValueError("Research baseline must be the frozen VB31 image")
        source = self.schedule["source"]
        if (self.bundle.manifest["bundle_sha256"] != source["canonical_bundle_sha256"] or
            hashlib.sha256((Path(bundle)/"manifest.json").read_bytes()).hexdigest() != source["canonical_manifest_sha256"]):
            raise ValueError("Canonical graph does not match packed image")
        if (source["model_id"], source["program_id"]) != (0x56423331, 0x56503331):
            raise ValueError("Expected VB31/VP31")
        if any(t["lag"] != 0 for t in self.schedule["tensors"]):
            raise ValueError("Only zero-lookahead VB31 graph is supported")
        self.window = packed.model["window_frames"]
        self.context = packed.model["first_full_context_input_frame"]
        self.binding = dict(image_sha256=digest,
            image_manifest_sha256=hashlib.sha256(self.manifest_bytes).hexdigest(),
            canonical_bundle_sha256=self.bundle.manifest["bundle_sha256"],
            schedule_sha256=self.schedule["schedule_sha256"],
            model_id=source["model_id"], program_id=source["program_id"])

    @torch.inference_mode()
    def sequence(self, features, *, capture=False):
        """Return all decisions, where column zero corresponds to input n=100.

        Startup missing intermediate columns are zero exactly as PackedStream.
        The classifier's nominal stride-101 pool becomes a sliding sum, while
        its multiplier, RNE, saturation and FC remain unchanged.
        """
        features = np.asarray(features)
        if features.dtype != np.int8 or features.ndim != 2 or features.shape[0] != 40:
            raise ValueError("Expected INT8 [40,T]")
        frames = features.shape[1]
        if frames < self.window:
            return np.empty((12, 0), np.int8), {}
        values = {"input": features[None, None]}
        captures = {}
        for node in self.nodes:
            spec, kind = node["spec"], node["op"]
            args = [values[name] for name in node["inputs"]]
            if kind in ("conv2d", "ssn_conv2d"):
                if kind == "ssn_conv2d":
                    raise ValueError("Frozen BN/ReLU model must not contain SSN")
                weight = self.weights[node["name"]]
                ph, pw = spec["padding"]
                dw = spec["dilation"][1]
                left, right = ((dw*(weight.shape[-1]-1), 0)
                               if spec.get("causal_w", False) else (pw, pw))
                a = F.pad(torch.from_numpy(args[0].astype(np.float64)), (left, right, ph, ph))
                acc = F.conv2d(a, weight, stride=spec["stride"],
                    dilation=spec["dilation"], groups=spec["groups"]).numpy().astype(np.int64)
                acc += self.ref(spec["bias"]).astype(np.int64)[None, :, None, None]
                if np.any(acc < -(1 << 31)) or np.any(acc >= (1 << 31)):
                    raise OverflowError(node["name"]+": INT32 accumulator")
                q = spec["requant"]
                quant = rne64(affine(acc, self.ref(q["multiplier"])[None, :, None, None]),
                              self.ref(q["shift"])[None, :, None, None])
                relu = spec["relu"]
            elif kind == "avg_pool2d":
                kh, kw = spec["kernel_size"]
                sh, sw = spec["stride"]
                if spec["padding"] != [0, 0]:
                    raise ValueError("Unsupported pool padding")
                a = args[0].astype(np.int64)
                if node["name"] == "classifier_pool":
                    if (kh, kw, sh, sw) != (1, self.window, 1, self.window):
                        raise ValueError("Unexpected classifier window")
                    prefix = np.pad(np.cumsum(a, axis=3), ((0,0),(0,0),(0,0),(1,0)))
                    acc = prefix[:, :, :, self.window:]-prefix[:, :, :, :-self.window]
                else:
                    oh, ow = (a.shape[2]-kh)//sh+1, (a.shape[3]-kw)//sw+1
                    acc = np.zeros((1, a.shape[1], oh, ow), np.int64)
                    for h in range(kh):
                        for w in range(kw):
                            acc += a[:, :, h:h+oh*sh:sh, w:w+ow*sw:sw]
                q = spec["requant"]
                quant = rne64(affine(acc, self.ref(q["multiplier"])), self.ref(q["shift"]))
                relu = False
            elif kind == "add":
                shifts = [int(self.ref(q["shift"])) for q in spec["requants"]]
                common = max(shifts)
                coefficients = [int(self.ref(q["multiplier"])) << (common-shift)
                                for q, shift in zip(spec["requants"], shifts)]
                if sum(magnitude(a)*abs(c) for a,c in zip(args,coefficients)) > (1 << 63)-1:
                    raise OverflowError("Residual INT64 range")
                quant = rne64(sum(a.astype(np.int64)*c for a,c in zip(args,coefficients)), common)
                relu = spec["relu"]
            else:
                raise ValueError("Unsupported VB31 op: "+kind)
            out = sat8(quant, relu)
            values[node["name"]] = out
            if capture:
                captures[node["name"]] = out
        return values["logits"][0, :, 0], captures

    def evaluate(self, features, active=None, *, strategy="baseline", template_feature=None):
        """Evaluate a supplied gate without looking at future labels or audio.

        Invalid/sleep columns contain zero but MUST be masked with valid.
        freeze: NN time is the compressed list of active frames.
        reset: every active run starts a legal fresh session (100-frame wait).
        template: every wake starts from an idealized constant-feature history;
                  the synthetic prefill is a state initialization, not counted
                  as real processed frames or claimed free hardware work.
        """
        features = np.asarray(features)
        if features.dtype != np.int8 or features.ndim != 2 or features.shape[0] != 40:
            raise ValueError("Expected INT8 [40,T]")
        frames = features.shape[1]
        if active is None:
            active = np.ones(frames, bool)
        active = np.asarray(active)
        if active.dtype != np.bool_ or active.shape != (frames,):
            raise ValueError("Expected bool active[T]")
        if strategy not in ("baseline", "freeze", "reset", "template"):
            raise ValueError("Unknown state strategy")
        if strategy == "baseline":
            active = np.ones(frames, bool)
        logits = np.zeros((12, frames), np.int8)
        valid = np.zeros(frames, bool)
        startup = np.zeros(frames, bool)
        nn_frame = np.full(frames, -1, np.int64)
        initialized = 0
        if strategy in ("baseline", "freeze"):
            positions = np.flatnonzero(active)
            result, _ = self.sequence(features[:, positions])
            nn_frame[positions] = np.arange(len(positions))
            ready = positions[self.window-1:]
            logits[:, ready] = result
            valid[ready] = True
            startup[ready] = np.arange(self.window-1, len(positions)) < self.context
        else:
            edges = np.diff(np.r_[False, active, False].astype(np.int8))
            starts, ends = np.flatnonzero(edges == 1), np.flatnonzero(edges == -1)
            if strategy == "template":
                if template_feature is None:
                    raise ValueError("template requires an explicit INT8 silent feature vector")
                template_feature = np.asarray(template_feature)
                if template_feature.dtype != np.int8 or template_feature.shape != (40,):
                    raise ValueError("Expected INT8 template_feature[40]")
            for start, end in zip(starts, ends):
                segment = features[:, start:end]
                prefix = 0
                # Initial start is a normal cold start. Only actual wakeups use
                # the template; a stream that starts sleeping wakes from it.
                if strategy == "template" and start > 0:
                    prefix = self.context+1
                    segment = np.concatenate((np.repeat(template_feature[:, None], prefix, axis=1), segment), axis=1)
                    initialized += 1
                result, _ = self.sequence(segment)
                first = max(0, self.window-1-prefix)
                if end-start > first:
                    offset = prefix+first-(self.window-1)
                    logits[:, start+first:end] = result[:, offset:]
                    valid[start+first:end] = True
                    startup[start+first:end] = np.arange(prefix+first, prefix+end-start) < self.context
                nn_frame[start:end] = np.arange(prefix, prefix+end-start)
        return dict(logits=logits, valid=valid, startup=startup, nn_frame=nn_frame,
            processed_frames=int(active.sum()), total_frames=frames,
            active=active, template_restores=initialized, strategy=strategy)


def verify(out_dir):
    """Check all-hop decisions and every pre-pool layer against packed image."""
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=False)
    torch.set_num_threads(2)
    started = time.monotonic()
    engine = SilenceStreamEvaluator()
    rng = np.random.default_rng(1111)
    features = rng.integers(-100, 51, size=(40, 246), dtype=np.int8)
    features[:, :110] = -70
    active = np.ones(246, bool)
    active[120:149] = False
    reports = {}
    for strategy in ("baseline", "freeze", "reset"):
        t = time.monotonic()
        actual = engine.evaluate(features, active, strategy=strategy)
        accelerated_seconds = time.monotonic()-t
        packed = PackedStream(engine.image_bytes, engine.manifest_bytes, engine.schedule)
        packed.start()
        expected = np.zeros((12, features.shape[1]), np.int8)
        valid = np.zeros(features.shape[1], bool)
        t = time.monotonic()
        reset_pending = False
        for wall in range(features.shape[1]):
            if strategy != "baseline" and not active[wall]:
                reset_pending = True
                continue
            if strategy == "reset" and reset_pending:
                packed.stop(); packed.start()
            reset_pending = False
            record = packed.push(features[:, wall])
            if record.decision_valid:
                expected[:, wall] = record.logits
                valid[wall] = True
        packed.stop()
        np.testing.assert_array_equal(actual["valid"], valid)
        np.testing.assert_array_equal(actual["logits"], expected)
        reports[strategy] = dict(accelerated_seconds=accelerated_seconds,
            packed_seconds=time.monotonic()-t, decisions=int(valid.sum()), differences=0)
    # A complete per-frame descriptor check also verifies the intermediate
    # causal padding semantics, not only the final classifier.
    _, captures = engine.sequence(features, capture=True)
    packed = PackedStream(engine.image_bytes, engine.manifest_bytes, engine.schedule)
    packed.start()
    compared = 0
    for frame in range(features.shape[1]):
        record = packed.push(features[:, frame], capture=True)
        for descriptor, column in record.columns.items():
            if descriptor >= 67:
                continue
            name = engine.schedule["tensors"][descriptor+1]["name"]
            expected = captures[name][0, :, :, frame]
            np.testing.assert_array_equal(column, expected, err_msg=f"frame={frame} descriptor={descriptor}")
            compared += column.size
    packed.stop()
    report = dict(status="PASS", binding=engine.binding, per_strategy=reports,
        intermediate_values_compared=compared, differences=0,
        elapsed_seconds=time.monotonic()-started,
        source_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
        scope="Software integer reference equivalence; no RTL, power or accuracy claim")
    (out_dir/"report.json").write_text(json.dumps(report, indent=2)+"\n", encoding="utf-8")
    print(json.dumps(report, indent=2), flush=True)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify", type=Path, required=True)
    verify(parser.parse_args().verify)
