"""Research-only exact continuous fixed FE and causal quiet-score extraction.

This reuses the deployed FE coefficient bundle and vectorized integer arithmetic.
It emits only frames supported by arrived PCM, with session-left reflection and
no reflected STOP tail. Scores are analysis candidates, not a deployed VAD.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "kws-stream-eval-20261013/src"))
from kwsnpu import frontend as fixed_fe
from tools.kws_continuous_fe_reference import complete_frame_count, required_samples

DEFAULT_TABLES = ROOT / "kws-stream-eval-20261013/bundle/frontend_alternate/frontend"
_FE_CACHE = {}


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def extract(pcm, *, tables=DEFAULT_TABLES, chunk_frames=500):
    """Return features int8[40,T], timestamps and reusable FE quiet scores.

    `pcm` is one continuous mono signed PCM16 session. No utterance-specific
    normalization is applied. `available_sample` is exclusive, and is the time
    at which a frame may be computed, not its nominal center timestamp.
    Floating log2 scores below summarize exact Mel integers for analysis only.
    They do not alter the FE or constitute hardware cost estimates.
    """
    pcm = np.asarray(pcm)
    if pcm.ndim != 1 or pcm.dtype != np.int16:
        raise ValueError("expected one-dimensional signed int16 PCM")
    if chunk_frames < 1:
        raise ValueError("chunk_frames must be positive")
    key = str(Path(tables).resolve())
    if key not in _FE_CACHE:
        _FE_CACHE[key] = fixed_fe.load_frontend(tables)
    fe = _FE_CACHE[key]
    left, _, hop, window, _, _ = fe.framing
    if (left, hop, window) != (256, 160, 480):
        raise ValueError("not the deployed continuous FE geometry")
    count = complete_frame_count(len(pcm))
    codes = np.empty((40, count), np.int8)
    scores = {name: np.empty(count, np.float64) for name in (
        "a8_mean", "a8_max", "a8_p90", "a8_std", "a8_delta_l1",
        "mel_sum", "mel_log2_total", "mel_log2_max", "pcm_rms")}
    previous = None
    for begin in range(0, count, chunk_frames):
        end = min(count, begin + chunk_frames)
        ids = np.arange(begin, end, dtype=np.int64)
        idx = np.abs(ids[:, None] * hop - left + np.arange(window)[None, :])
        frames = pcm[idx].astype(np.int64)
        captures = {}
        x = fixed_fe._logmel_frames(frames[None], fe, captures)[0, 0]
        codes[:, begin:end] = x
        xi = x.T.astype(np.float64)
        mel = captures["frontend.06.mel_q45_int64"][0].astype(np.float64)
        scores["a8_mean"][begin:end] = xi.mean(axis=1)
        scores["a8_max"][begin:end] = xi.max(axis=1)
        scores["a8_p90"][begin:end] = np.quantile(xi, 0.9, axis=1)
        scores["a8_std"][begin:end] = xi.std(axis=1)
        # Only previous/current frames; no future information enters a score.
        predecessor = xi[:1] if previous is None else previous[None]
        scores["a8_delta_l1"][begin:end] = np.abs(np.diff(np.vstack((predecessor, xi)), axis=0)).mean(axis=1)
        previous = xi[-1].copy()
        epsilon = fe.scalar("constant.epsilon_mel_q45")
        scores["mel_sum"][begin:end] = mel.sum(axis=1)
        scores["mel_log2_total"][begin:end] = np.log2(mel.sum(axis=1) + 40 * epsilon)
        scores["mel_log2_max"][begin:end] = np.log2(mel.max(axis=1) + epsilon)
        scores["pcm_rms"][begin:end] = np.sqrt((frames.astype(np.float64) ** 2).mean(axis=1))
    return dict(features=codes, frame_id=np.arange(count, dtype=np.int64),
                center_sample=np.arange(count, dtype=np.int64) * hop,
                available_sample=np.array([required_samples(i) for i in range(count)], dtype=np.int64),
                scores=scores, fe_manifest_sha256=sha(Path(tables) / "manifest.json"),
                input_pcm_sha256=hashlib.sha256(pcm.astype("<i2", copy=False).tobytes()).hexdigest())


def self_check(output, tables=DEFAULT_TABLES):
    """Check all frames/intermediate Mel against independent scalar oracle."""
    from tools.kws_continuous_fe_reference import ContinuousFrontend
    from tools.kws_fe_contract import load_tables
    output = Path(output)
    output.mkdir(parents=True, exist_ok=False)
    scalar_tables, _ = load_tables(tables)
    oracle = ContinuousFrontend(scalar_tables)
    rng = np.random.default_rng(20261111)
    cases = dict(zero=np.zeros(3501, np.int16),
                 low=rng.integers(-4, 5, 3501, dtype=np.int16),
                 full=rng.integers(-32768, 32768, 3501, dtype=np.int16))
    results = []
    for name, pcm in cases.items():
        started = time.perf_counter()
        fast = extract(pcm, tables=tables, chunk_frames=7)
        for i in range(fast["features"].shape[1]):
            expected = oracle.frame(pcm, i, capture=True)
            if not np.array_equal(fast["features"][:, i], expected["codes"]):
                raise AssertionError(f"A8 mismatch {name} frame {i}")
            mel_score = np.log2(sum(expected["mel"]) + 40 * 35184372)
            if not np.isclose(fast["scores"]["mel_log2_total"][i], mel_score, atol=1e-12, rtol=0):
                raise AssertionError(f"Mel total mismatch {name} frame {i}")
        whole = extract(pcm, tables=tables, chunk_frames=500)
        assert np.array_equal(fast["features"], whole["features"])
        for score in fast["scores"]:
            assert np.array_equal(fast["scores"][score], whole["scores"][score]), score
        results.append(dict(case=name, frames=fast["features"].shape[1],
                            elapsed_seconds=time.perf_counter() - started,
                            features_sha256=hashlib.sha256(fast["features"].tobytes()).hexdigest()))
    report = dict(format="kws_silence_fe_exact_check_v1", status="PASS",
                  description="Exact A8 and Mel total against scalar continuous integer FE; chunk invariant",
                  fe_manifest_sha256=sha(Path(tables) / "manifest.json"),
                  script_sha256=sha(__file__), cases=results)
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--self-check", type=Path)
    ap.add_argument("--tables", type=Path, default=DEFAULT_TABLES)
    args = ap.parse_args()
    if args.self_check is None:
        ap.error("provide --self-check OUTPUT")
    self_check(args.self_check, args.tables)
