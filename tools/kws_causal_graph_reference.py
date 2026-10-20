"""Independent NCHW integer graph oracle for the causal ABI characterization.

This module does not import the image compiler, packed reference, RTL schedule,
or their padding helpers. It executes canonical graph tensor records directly.
"""
from __future__ import annotations

from pathlib import Path
from typing import Mapping

import numpy as np

from tools.w8a8_bundle_reader import LoadedBundle, load_bundle


def rne(value, shift):
    """Signed round-to-nearest/ties-even, including negative ties and shift 0."""
    value, shift = np.broadcast_arrays(np.asarray(value), np.asarray(shift))
    if np.any(shift < 0) or np.any(shift > 63):
        raise ValueError("RNE shift outside [0,63]")
    # Object integers make the oracle independent of machine-width overflow.
    value = value.astype(object)
    divisor = np.frompyfunc(lambda s: 1 << int(s), 1, 1)(shift)
    quotient = value // divisor
    remainder = value - quotient * divisor
    increment = (2 * remainder > divisor) | (
        (2 * remainder == divisor) & (quotient % 2 != 0)
    )
    rounded = quotient + increment.astype(object)
    if np.any(rounded < -(1 << 63)) or np.any(rounded >= (1 << 63)):
        raise OverflowError("Oracle result exceeds signed INT64")
    return rounded.astype(np.int64)


def sat8(value, *, relu=False):
    return np.clip(value, 0 if relu else -128, 127).astype(np.int8)


def convolution(x, weight, spec):
    """Direct grouped convolution with explicit left-only causal padding."""
    x, weight = np.asarray(x, np.int64), np.asarray(weight, np.int64)
    sh, sw = spec["stride"]
    dh, dw = spec["dilation"]
    ph, pw = spec["padding"]
    oc, ic_group, kh, kw = weight.shape
    causal = spec.get("causal_w", False)
    if type(causal) is not bool or (causal and (kw <= 1 or sw != 1)):
        raise ValueError("Illegal causal convolution")
    left, right = (dw * (kw - 1), 0) if causal else (pw, pw)
    padded = np.pad(x, ((0, 0), (0, 0), (ph, ph), (left, right)))
    oh = (padded.shape[2] - dh * (kh - 1) - 1) // sh + 1
    ow = (padded.shape[3] - dw * (kw - 1) - 1) // sw + 1
    groups = spec["groups"]
    if x.shape[1] != groups * ic_group or oc % groups:
        raise ValueError("Grouped convolution shape mismatch")
    out = np.zeros((x.shape[0], oc, oh, ow), dtype=np.int64)
    for o in range(oc):
        base = (o // (oc // groups)) * ic_group
        for i in range(ic_group):
            for h in range(kh):
                for w in range(kw):
                    coeff = int(weight[o, i, h, w])
                    if coeff:
                        out[:, o] += coeff * padded[
                            :, base + i,
                            h * dh:h * dh + oh * sh:sh,
                            w * dw:w * dw + ow * sw:sw,
                        ]
    return out


class CausalGraphReference:
    def __init__(self, bundle: str | Path | LoadedBundle):
        self.bundle = load_bundle(bundle) if not isinstance(bundle, LoadedBundle) else bundle
        self.nodes = self.bundle.manifest["graph"]["nodes"]
        self.arrays = {
            record.name: np.frombuffer(
                self.bundle.read_bytes(record.name), dtype=record.dtype
            ).reshape(record.shape)
            for record in self.bundle.records
        }

    def ref(self, reference: Mapping):
        return self.arrays[reference["tensor"]]

    def run(self, inputs, *, stop_after=None):
        inputs = np.asarray(inputs)
        if inputs.dtype != np.int8 or inputs.ndim != 4 or inputs.shape[1:3] != (1, 40):
            raise ValueError("Expected signed INT8 [N,1,40,T] input")
        if stop_after is not None and stop_after not in {n["name"] for n in self.nodes}:
            raise ValueError(f"Unknown stop_after node: {stop_after}")
        if stop_after is None and inputs.shape[3] != 101:
            raise ValueError("Finite classification requires 101 frames; use stop_after for arbitrary-width features")
        values = {"input": inputs.copy()}
        captures = {}
        for node in self.nodes:
            spec = node["spec"]
            args = [values[name] for name in node["inputs"]]
            kind = node["op"]
            if kind in ("conv2d", "ssn_conv2d"):
                acc = convolution(args[0], self.ref(spec["weight"]), spec)
                acc += self.ref(spec["bias"]).astype(np.int64)[None, :, None, None]
                if np.any(acc < -(1 << 31)) or np.any(acc >= (1 << 31)):
                    raise OverflowError(f"{node['name']}: INT32 accumulator")
                if kind == "ssn_conv2d":
                    bands = spec["frequency_groups"]
                    if acc.shape[2] % bands:
                        raise ValueError("SSN frequency dimension not divisible by group count")
                    group = np.arange(acc.shape[2]) // (acc.shape[2] // bands)
                    mult = self.ref(spec["multiplier"])[:, group][None, :, :, None]
                    offset = self.ref(spec["offset"])[:, group][None, :, :, None]
                    shift = self.ref(spec["shift"])[:, group][None, :, :, None]
                    value = rne(acc.astype(object) * mult + offset, shift)
                else:
                    q = spec["requant"]
                    mult = self.ref(q["multiplier"])[None, :, None, None]
                    shift = self.ref(q["shift"])[None, :, None, None]
                    value = rne(acc.astype(object) * mult, shift)
                out = sat8(value, relu=spec["relu"])
            elif kind == "avg_pool2d":
                x = args[0].astype(np.int64)
                kh, kw = spec["kernel_size"]
                sh, sw = spec["stride"]
                if spec["padding"] != [0, 0]:
                    raise ValueError("Pooling padding is not supported")
                oh, ow = (x.shape[2] - kh) // sh + 1, (x.shape[3] - kw) // sw + 1
                acc = np.zeros((x.shape[0], x.shape[1], oh, ow), np.int64)
                for h in range(kh):
                    for w in range(kw):
                        acc += x[:, :, h:h + oh * sh:sh, w:w + ow * sw:sw]
                q = spec["requant"]
                out = sat8(rne(acc.astype(object) * self.ref(q["multiplier"]), self.ref(q["shift"])))
            elif kind == "lut":
                out = self.ref(spec["table"])[args[0].astype(np.int64) + 128]
            elif kind == "add":
                shifts = [int(self.ref(q["shift"])) for q in spec["requants"]]
                common = max(shifts)
                total = 0
                for x, q, shift in zip(args, spec["requants"], shifts):
                    total = total + x.astype(object) * (
                        int(self.ref(q["multiplier"])) << (common - shift)
                    )
                out = sat8(rne(total, common), relu=spec["relu"])
            else:
                raise ValueError(f"Unsupported graph op {kind}")
            values[node["name"]] = captures[node["name"]] = out
            if stop_after == node["name"]:
                return out, captures
        return values["logits"].reshape(inputs.shape[0], 12), captures
