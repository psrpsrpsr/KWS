"""Batch evaluation accelerator, checked against the independent integer oracle.

CPU float64 is only an exact carrier for integer convolution. A worst-case
absolute-sum bound below 2**53 proves every multiply/add is exactly represented;
post-ops use checked INT64 arithmetic. This is not an independent RTL oracle.
"""
from __future__ import annotations

import numpy as np
import torch
import torch.nn.functional as F

from tools.kws_causal_graph_reference import CausalGraphReference


def magnitude(values):
    a = np.asarray(values)
    return max(abs(int(a.min())), abs(int(a.max())))


def affine(acc, multiplier, offset=0):
    """Prove no signed overflow before using native multiplication/addition."""
    bound = magnitude(acc) * magnitude(multiplier) + magnitude(offset)
    if bound > (1 << 63) - 1:
        raise OverflowError("Fast evaluator cannot prove INT64 affine range")
    return (np.asarray(acc, dtype=np.int64) *
            np.asarray(multiplier, dtype=np.int64) + np.asarray(offset, dtype=np.int64))


def rne64(value, shift):
    a, s = np.broadcast_arrays(np.asarray(value, np.int64), np.asarray(shift, np.int64))
    if np.any(s < 0) or np.any(s > 63):
        raise ValueError("RNE shift outside [0,63]")
    divisor = np.left_shift(np.uint64(1), s.astype(np.uint64))
    remainder = a.astype(np.uint64) & (divisor - np.uint64(1))
    half = divisor >> np.uint64(1)
    quotient = a >> s
    increment = (s > 0) & ((remainder > half) |
                           ((remainder == half) & ((quotient & 1) != 0)))
    return quotient + increment.astype(np.int64)


def sat8(value, relu=False):
    return np.clip(value, 0 if relu else -128, 127).astype(np.int8)


class FastCausalReference(CausalGraphReference):
    def __init__(self, bundle):
        super().__init__(bundle)
        self.weights = {}
        for node in self.nodes:
            if node["op"] in ("conv2d", "ssn_conv2d"):
                weight = self.ref(node["spec"]["weight"])
                bound = max(sum(abs(int(w)) for w in row.flat) for row in weight) * 128
                if bound >= 1 << 53:
                    raise OverflowError("Integer convolution exceeds exact float64 range")
                self.weights[node["name"]] = torch.from_numpy(weight.astype(np.float64))

    @torch.inference_mode()
    def run(self, inputs, *, capture=False):
        x = np.asarray(inputs)
        if x.dtype != np.int8 or x.ndim != 4 or x.shape[1:] != (1, 40, 101) or len(x) == 0:
            raise ValueError("Expected nonempty INT8 [N,1,40,101]")
        values = {"input": x}
        captures, statistics = {}, {}
        # This is an evaluation executor, not a schedule or ring implementation.
        for node in self.nodes:
            spec, kind = node["spec"], node["op"]
            args = [values[name] for name in node["inputs"]]
            if kind in ("conv2d", "ssn_conv2d"):
                weight = self.weights[node["name"]]
                ph, pw = spec["padding"]
                dw = spec["dilation"][1]
                left, right = ((dw * (weight.shape[-1] - 1), 0)
                               if spec.get("causal_w", False) else (pw, pw))
                a = F.pad(torch.from_numpy(args[0].astype(np.float64)),
                          (left, right, ph, ph))
                conv = F.conv2d(a, weight, stride=spec["stride"],
                               dilation=spec["dilation"], groups=spec["groups"])
                acc = conv.numpy().astype(np.int64)
                acc += self.ref(spec["bias"]).astype(np.int64)[None, :, None, None]
                if np.any(acc < -(1 << 31)) or np.any(acc >= 1 << 31):
                    raise OverflowError(node["name"] + ": INT32 accumulator")
                if kind == "ssn_conv2d":
                    bands = spec["frequency_groups"]
                    if acc.shape[2] % bands:
                        raise ValueError("Invalid SSN frequency groups")
                    group = np.arange(acc.shape[2]) // (acc.shape[2] // bands)
                    mult = self.ref(spec["multiplier"])[:, group][None, :, :, None]
                    off = self.ref(spec["offset"])[:, group][None, :, :, None]
                    shift = self.ref(spec["shift"])[:, group][None, :, :, None]
                    quant = rne64(affine(acc, mult, off), shift)
                else:
                    q = spec["requant"]
                    mult = self.ref(q["multiplier"])[None, :, None, None]
                    shift = self.ref(q["shift"])[None, :, None, None]
                    quant = rne64(affine(acc, mult), shift)
                relu = spec["relu"]
            elif kind == "avg_pool2d":
                kh, kw = spec["kernel_size"]
                sh, sw = spec["stride"]
                if spec["padding"] != [0, 0]:
                    raise ValueError("Unsupported pool padding")
                a = args[0].astype(np.int64)
                oh, ow = (a.shape[2]-kh)//sh+1, (a.shape[3]-kw)//sw+1
                acc = np.zeros((len(x), a.shape[1], oh, ow), np.int64)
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
                if sum(magnitude(a)*abs(c) for a, c in zip(args, coefficients)) > (1 << 63)-1:
                    raise OverflowError("Fast evaluator cannot prove residual INT64 range")
                total = sum(a.astype(np.int64)*c for a, c in zip(args, coefficients))
                quant = rne64(total, common)
                relu = spec["relu"]
            elif kind == "lut":
                out = self.ref(spec["table"])[args[0].astype(np.int64)+128]
                quant = None
            else:
                raise ValueError("Unsupported op: "+kind)
            if quant is not None:
                out = sat8(quant, relu)
                statistics[node["name"]] = {
                    "values": int(out.size),
                    # Intentional ReLU removal is not counted as A8 clipping.
                    "clipped": int(np.count_nonzero((quant > 127) |
                                    ((quant < -128) if not relu else False))),
                    "rails": int(np.count_nonzero((out == -128) | (out == 127))),
                }
            values[node["name"]] = out
            if capture:
                captures[node["name"]] = out
        return values["logits"].reshape(len(x), 12), captures, statistics
