"""DS-CNN layer description, shape inference, and per-layer workload counts."""
import json
from dataclasses import dataclass
from pathlib import Path

from .utils import conv_out_dim, tensor_bytes


@dataclass
class Layer:
    name: str
    kind: str  # conv | dwconv | pwconv | avgpool | fc
    kernel: tuple = (1, 1)
    stride: tuple = (1, 1)
    cout: int | None = None
    padding: str = "same"


def load_model(path):
    spec = json.loads(Path(path).read_text(encoding="utf-8"))
    layers = []
    for entry in spec["layers"]:
        layers.append(Layer(
            name=entry["name"],
            kind=entry["kind"],
            kernel=tuple(entry.get("kernel", (1, 1))),
            stride=tuple(entry.get("stride", (1, 1))),
            cout=entry.get("cout"),
            padding=entry.get("padding", "same"),
        ))
    return tuple(spec["input"]), layers


def output_shape(layer: Layer, in_shape):
    """(H, W, C) after the layer."""
    h, w, c = in_shape
    if layer.kind in ("conv", "dwconv"):
        oh = conv_out_dim(h, layer.kernel[0], layer.stride[0], layer.padding)
        ow = conv_out_dim(w, layer.kernel[1], layer.stride[1], layer.padding)
        return (oh, ow, layer.cout if layer.kind == "conv" else c)
    if layer.kind == "pwconv":
        return (h, w, layer.cout)
    if layer.kind == "avgpool":
        return (1, 1, c)
    if layer.kind == "fc":
        return (1, 1, layer.cout)
    raise ValueError(f"unknown layer kind {layer.kind!r}")


def infer_shapes(input_shape, layers):
    """List of (layer, in_shape, out_shape)."""
    shapes, current = [], tuple(input_shape)
    for layer in layers:
        out = output_shape(layer, current)
        shapes.append((layer, current, out))
        current = out
    return shapes


def layer_macs(layer: Layer, in_shape, out_shape) -> int:
    oh, ow, oc = out_shape
    ic = in_shape[2]
    if layer.kind == "conv":
        return oh * ow * oc * layer.kernel[0] * layer.kernel[1] * ic
    if layer.kind == "fc":
        return in_shape[0] * in_shape[1] * ic * oc
    if layer.kind == "avgpool":
        return 0
    if layer.kind == "dwconv":
        # depth multiplier 1: each output channel only reduces over its own
        # Kh x Kw window (no cross-channel accumulation).
        return oh * ow * oc * layer.kernel[0] * layer.kernel[1]
    if layer.kind == "pwconv":
        # 1x1 conv: full channel reduction, no spatial kernel.
        return oh * ow * ic * oc
    raise NotImplementedError(f"MAC count for {layer.kind}")


def layer_params(layer: Layer, in_shape, out_shape, with_bias: bool = True) -> int:
    ic, oc = in_shape[2], out_shape[2]
    bias = oc if with_bias else 0
    if layer.kind == "conv":
        return layer.kernel[0] * layer.kernel[1] * ic * oc + bias
    if layer.kind == "fc":
        return in_shape[0] * in_shape[1] * ic * oc + bias
    if layer.kind == "avgpool":
        return 0
    if layer.kind == "dwconv":
        # one Kh x Kw filter per channel (depth multiplier 1); BN folded in,
        # no separate BN params; bias is one scalar per channel.
        return layer.kernel[0] * layer.kernel[1] * oc + bias
    if layer.kind == "pwconv":
        return ic * oc + bias
    raise NotImplementedError(f"parameter count for {layer.kind}")


def summarize(input_shape, layers):
    """Per-layer workload table and totals for a DS-CNN-style model.

    Returns a dict with two keys:

    - "rows": a list of dicts, one per layer, with keys:
        - name: layer name
        - kind: layer kind (conv | dwconv | pwconv | avgpool | fc)
        - in_shape, out_shape: (H, W, C) tuples
        - macs: multiply-accumulate count for the layer
        - weights: weight-only parameter count (no bias)
        - params: weights + bias parameter count (BN assumed folded, no
          separate BN params)
        - in_act_bytes, out_act_bytes: INT8 (1 byte/element) activation
          storage for the input/output tensors of the layer
    - "totals": a dict with keys:
        - macs: sum of all layers' macs
        - weights: sum of all layers' weight-only params
        - params: sum of all layers' weights + bias params
        - peak_act_bytes: max over layers of (in_act_bytes + out_act_bytes),
          i.e. the largest simultaneous in+out activation footprint of any
          single layer
    """
    rows = []
    for layer, in_shape, out_shape in infer_shapes(input_shape, layers):
        in_bytes = tensor_bytes(in_shape)
        out_bytes = tensor_bytes(out_shape)
        rows.append({
            "name": layer.name,
            "kind": layer.kind,
            "in_shape": in_shape,
            "out_shape": out_shape,
            "macs": layer_macs(layer, in_shape, out_shape),
            "weights": layer_params(layer, in_shape, out_shape, with_bias=False),
            "params": layer_params(layer, in_shape, out_shape, with_bias=True),
            "in_act_bytes": in_bytes,
            "out_act_bytes": out_bytes,
        })
    totals = {
        "macs": sum(r["macs"] for r in rows),
        "weights": sum(r["weights"] for r in rows),
        "params": sum(r["params"] for r in rows),
        "peak_act_bytes": max((r["in_act_bytes"] + r["out_act_bytes"] for r in rows), default=0),
    }
    return {"rows": rows, "totals": totals}
