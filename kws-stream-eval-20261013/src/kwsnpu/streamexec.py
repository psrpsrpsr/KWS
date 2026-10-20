"""Stream execution of a BC-ResNet integer bundle over a feature stream, and the window re-run it is compared with.

Window re-run: the exported graph on a 101-frame window cut out of the stream; every convolution zero pads in time
at the window edges, so the frames near the edges differ from what the stream holds there.

Stream execution: every frame-level tensor (everything before the classifier pool) is computed over the whole
stream, so each frame sees the real neighbouring frames and nothing is zero padded in time inside the stream (only
before the first and after the last frame). The stream is cut into chunks of `chunk` frames, each run with
`margin` extra frames on both sides, taken from ``bcresnet.cumulative_context`` of the tensor that feeds the pool;
the margin makes the kept frames independent of the chunk size. The classifier pool then becomes a running sum
over the last `window` frames (the pool kernel), re-quantised as the graph does, and the layers after it run once
per decision, one decision per frame hop: feature stream [40, NF] -> int8 logits [NF - window + 1, 12], row w
for the window of frames w .. w + window - 1.

Not a field test: the arithmetic is the exported integer model; it only changes which frames the layers see.
"""
import numpy as np

from . import bcresnet as bc

POOL = "classifier_pool"


def pool_node(bundle, name=POOL):
    """(node, name of the frame-level tensor feeding it, window frames, multiplier, shift)."""
    node = next(n for n in bundle.nodes if n["name"] == name)
    if node["op"] != "avg_pool2d" or node["spec"]["kernel_size"][0] != 1:
        raise ValueError(f"{name} is not a pool over time only")
    rq = node["spec"]["requant"]
    m, s, _ = bc._requant_arrays(bundle, rq["multiplier"], rq["shift"], None)
    return node, node["inputs"][0], int(node["spec"]["kernel_size"][1]), int(m), int(s)


def margins(bundle, name=POOL):
    """(left, right) frames of context of the tensor feeding the pool, from cumulative_context."""
    ctx = bc.cumulative_context(bundle)[pool_node(bundle, name)[1]]
    if ctx is None:
        raise ValueError("the pool input is not a frame-level tensor")
    return ctx


def project_range(bundle, feat, first, last, **options):
    """Pool-input tensor [C, last - first] int8 of frames first .. last - 1 of feat [40, NF], computed on the
    frames first - left .. last + right (clipped to the stream) so that every kept frame has its full context
    (widened to one pool window if shorter, which only adds context). options: passed to bcresnet.run_integer."""
    _, src, window, _, _ = pool_node(bundle)
    left, right = margins(bundle)
    nf = feat.shape[1]
    if nf < window:
        raise ValueError(f"stream of {nf} frames is shorter than the pool window of {window}")
    lo, hi = max(0, first - left), min(nf, last + right)
    if hi - lo < window:                  # the graph also runs the pool, which needs a full window: widen the range
        hi = min(nf, lo + window)
        lo = max(0, hi - window)
    vals, _ = bc.run_integer(bundle, feat[None, None, :, lo:hi], **options)
    y = np.asarray(vals[src][0, :, 0, first - lo:first - lo + (last - first)])
    return y.astype(np.int8)


def project_stream(bundle, feat, chunk=2020, first=0, last=None, **options):
    """The pool-input tensor of frames first .. last - 1, chunk frames at a time."""
    last = feat.shape[1] if last is None else last
    parts = [project_range(bundle, feat, a, min(last, a + chunk), **options) for a in range(first, last, chunk)]
    return np.concatenate(parts, axis=1)


def running_sum(x, window):
    """Sums of `window` consecutive columns of x [C, T]: int64 [T - window + 1, C]; row w = x[:, w:w + window].sum.
    Pure integer arithmetic (prefix sums), so rows are exact."""
    cs = np.concatenate([np.zeros((x.shape[0], 1), np.int64), np.cumsum(np.asarray(x, np.int64), axis=1)], axis=1)
    return (cs[:, window:] - cs[:, :-window]).T


def pool_requant(acc, mult, shift):
    """sat_int8(RNE(acc * mult / 2**shift)) of the pool sums, int64 array of the shape of acc."""
    return bc.sat8(bc.rshift_round(np.asarray(acc, np.int64).astype(object) * int(mult), int(shift), "rne"))


def head_logits(bundle, pooled, batch=20000):
    """int8 logits [W, 12] from pooled int8 [W, C]: the layers after the pool (the graph run on a dummy input
    with the pool output fed in)."""
    dummy = np.zeros((1,) + tuple(bundle.input_shape), np.int64)
    out = []
    for a in range(0, len(pooled), batch):
        x = np.asarray(pooled[a:a + batch], np.int64)
        vals, _ = bc.run_integer(bundle, dummy, feed={POOL: x.reshape(len(x), -1, 1, 1)})
        out.append(np.asarray(vals[bundle.output_names[0]]).reshape(len(x), -1).astype(np.int8))
    return np.concatenate(out) if out else np.zeros((0, 12), np.int8)


def logits_from_projection(bundle, proj, block=20000):
    """Stream logits [T - window + 1, 12] from the pool-input tensor proj [C, T] (running pool + head), `block`
    decisions at a time (the re-quantisation works on Python integers)."""
    _, _, window, mult, shift = pool_node(bundle)
    nw = proj.shape[1] - window + 1
    out = [head_logits(bundle, pool_requant(running_sum(proj[:, a:min(nw, a + block) + window - 1], window), mult,
                                            shift)) for a in range(0, nw, block)]
    return np.concatenate(out) if out else np.zeros((0, 12), np.int8)


def stream_logits(bundle, feat, chunk=2020):
    """Stream execution: int8 logits [NF - window + 1, 12] of feat [40, NF]."""
    return logits_from_projection(bundle, project_stream(bundle, feat, chunk))


def window_logits(bundle, feat, starts, batch=64):
    """Window re-run: the graph on feat[:, s:s + window] (zero padded in time at its edges) for each start s;
    int8 logits [len(starts), 12]."""
    width = bundle.input_shape[-1]
    out = []
    for a in range(0, len(starts), batch):
        x = np.stack([feat[:, s:s + width] for s in starts[a:a + batch]])[:, None]
        vals, _ = bc.run_integer(bundle, x)
        out.append(np.asarray(vals[bundle.output_names[0]]).reshape(len(x), -1).astype(np.int8))
    return np.concatenate(out) if out else np.zeros((0, 12), np.int8)
