"""Independent FE quiet-score evaluation; validation-fitted, test-frozen.

Energy support is a weak label, not a manually annotated speech/VAD target.
The evaluation measures quiet/activity separation, not semantic voice detection.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
import soundfile as sf

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
from scripts.research.kws_silence_fe import extract, sha

CANDIDATES = ("a8_mean", "a8_p90", "mel_log2_total")
GAINS = (1.0, 0.25, 0.0625)
NOISE_RMS = (8, 32, 128)


def read_pcm(row, expected_hash):
    path = ROOT / row["local_path"]
    if sha(path) != expected_hash:
        raise ValueError("copied source SHA mismatch: " + str(path))
    x, rate = sf.read(path, dtype="int16")
    if x.ndim != 1 or rate != 16000:
        raise ValueError("expected mono PCM16 at 16 kHz")
    return x


def auc(positive, negative):
    """Pairwise ROC AUC, with half credit for ties and no scipy dependency."""
    positive, negative = np.asarray(positive), np.asarray(negative)
    if not len(positive) or not len(negative):
        return None
    neg = np.sort(negative)
    lo = np.searchsorted(neg, positive, side="left")
    hi = np.searchsorted(neg, positive, side="right")
    return float(np.sum(lo + (hi - lo) / 2) / (len(positive) * len(negative)))


def collect_speech(manifest, split):
    rows = [r for r in manifest["speech"] if r["split"] == split]
    items = []
    for i, row in enumerate(rows):
        source = read_pcm(row, row["copied_sha256"])
        # Explicitly padded PCM stimulus, not a synthetic reflected FE tail.
        dry = np.zeros(16000, np.int16)
        dry[:min(len(source), 16000)] = source[:16000]
        full = extract(dry)
        rms = full["scores"]["pcm_rms"]
        support = (rms > 3) & (rms > float(rms.max(initial=0)) / 20)
        for gain in GAINS:
            pcm = np.clip(np.rint(dry.astype(np.float64) * gain), -32768, 32767).astype(np.int16)
            result = full if gain == 1 else extract(pcm)
            items.append(dict(path=row["local_path"], word=row["word"], label=row["label"],
                              speaker=row["speaker"], gain=gain, support=support,
                              scores={k:result["scores"][k] for k in CANDIDATES},
                              pcm_sha256=result["input_pcm_sha256"]))
        if (i + 1) % 20 == 0 or i + 1 == len(rows):
            print(f"FE_SPEECH {split} {i+1}/{len(rows)}", flush=True)
    return items


def collect_noise(manifest, split, seconds):
    items = []
    for row in manifest["noise"]:
        if row["split"] != split:
            continue
        source = read_pcm(row, row["sha256"])
        if len(source) < seconds * 16000:
            raise ValueError("noise source shorter than predeclared duration")
        source = source[:seconds * 16000]
        original_rms = np.sqrt(np.mean(source.astype(np.float64) ** 2))
        for target in NOISE_RMS:
            pcm = np.clip(np.rint(source.astype(np.float64) * (target / original_rms)), -32768, 32767).astype(np.int16)
            result = extract(pcm)
            items.append(dict(path=row["local_path"], target_rms=target,
                              actual_rms=float(np.sqrt(np.mean(pcm.astype(np.float64)**2))),
                              pcm_sha256=result["input_pcm_sha256"],
                              scores={k:result["scores"][k] for k in CANDIDATES}))
        print(f"FE_NOISE {split} {Path(row['local_path']).name}", flush=True)
    return items


def distribution(x):
    x = np.asarray(x)
    return dict(count=len(x), quantiles=dict(zip(("min", "q01", "q10", "median", "q90", "q99", "max"),
                     (float(v) for v in np.quantile(x, [0,.01,.1,.5,.9,.99,1])))))


def summarize(speech, noise, thresholds):
    report = {}
    for candidate in CANDIDATES:
        threshold = thresholds[candidate]
        speech_by_gain, noise_by_rms, auc_matrix = {}, {}, {}
        for gain in GAINS:
            items = [x for x in speech if x["gain"] == gain]
            positives = np.concatenate([x["scores"][candidate][x["support"]] for x in items])
            eligible = [x for x in items if x["support"].any()]
            missed = sum(not np.any(x["scores"][candidate][x["support"]] >= threshold) for x in eligible)
            speech_by_gain[str(gain)] = dict(distribution=distribution(positives),
                support_frames=len(positives), missed_support_frames=int(np.sum(positives < threshold)),
                missed_support_fraction=float(np.mean(positives < threshold)),
                utterances=len(eligible), fully_unawakened_utterances=missed,
                all_frame_active_fraction=float(np.mean(np.concatenate([x["scores"][candidate] for x in items]) >= threshold)))
            for target in NOISE_RMS:
                negative = np.concatenate([x["scores"][candidate] for x in noise if x["target_rms"] == target])
                auc_matrix[f"speech_gain={gain},noise_rms={target}"] = auc(positives, negative)
        for target in NOISE_RMS:
            negative = np.concatenate([x["scores"][candidate] for x in noise if x["target_rms"] == target])
            noise_by_rms[str(target)] = dict(distribution=distribution(negative),
                active_frames=int(np.sum(negative >= threshold)),
                active_fraction=float(np.mean(negative >= threshold)))
        positives = np.concatenate([x["scores"][candidate][x["support"]] for x in speech])
        negative = np.concatenate([x["scores"][candidate] for x in noise])
        report[candidate] = dict(on_threshold=threshold, speech_by_gain=speech_by_gain,
                                background_by_rms=noise_by_rms, auc_by_condition=auc_matrix,
                                pooled_auc=auc(positives, negative))
    return report


def write_frames(out, split, speech, noise):
    arrays = {}
    metadata = []
    for kind, items in (("speech", speech), ("noise", noise)):
        for i, item in enumerate(items):
            prefix = f"{kind}_{i}"
            for key, value in item["scores"].items():
                arrays[f"{prefix}_{key}"] = value
            if kind == "speech":
                arrays[f"{prefix}_support"] = item["support"]
            metadata.append({"array_prefix":prefix, "kind":kind,
                             **{k:v for k,v in item.items() if k not in ("scores", "support")}})
    np.savez_compressed(out/f"{split}_frames.npz", **arrays)
    (out/f"{split}_frames.json").write_text(json.dumps(metadata,indent=2)+'\n',encoding='utf-8')


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--manifest",type=Path,default=ROOT/"build/silence_gate_r1_20261111/data/selection_r1/manifest.json")
    ap.add_argument("--output",type=Path,default=ROOT/"build/silence_gate_r1_20261111/fe_discrimination")
    ap.add_argument("--noise-seconds",type=int,default=30)
    args=ap.parse_args()
    args.output.mkdir(parents=True,exist_ok=False)
    manifest=json.loads(args.manifest.read_text(encoding='utf-8'))
    assert manifest['cross_split_speaker_overlap']==0
    assert manifest['cross_split_pcm_overlap']==0
    assert manifest['noise_source_file_disjoint']
    started=time.perf_counter()
    valid_speech=collect_speech(manifest,'valid')
    valid_noise=collect_noise(manifest,'valid',args.noise_seconds)
    thresholds={k:float(np.quantile(np.concatenate([x['scores'][k][x['support']] for x in valid_speech]),.01,method='lower')) for k in CANDIDATES}
    frozen=dict(format='kws_silence_fe_thresholds_v1', fit_split='valid',
                fit_rule='pooled validation speech support 1st percentile; gains 1,.25,.0625; no test read before save',
                support_rule='original pre-gain per-frame PCM RMS > max(3, clip max frame RMS / 20); weak energy support, not human VAD label',
                thresholds=thresholds,
                configs={k:dict(on=v,off=v-(1 if k.startswith('mel_') else 2)) for k,v in thresholds.items()},
                source_manifest_sha256=sha(args.manifest),gains=GAINS,noise_rms=NOISE_RMS,noise_seconds=args.noise_seconds)
    threshold_path=args.output/'thresholds.json'
    threshold_path.write_text(json.dumps(frozen,indent=2)+'\n',encoding='utf-8')
    print('FROZEN_THRESHOLDS '+json.dumps(thresholds),flush=True)
    write_frames(args.output,'valid',valid_speech,valid_noise)
    # Test collection only starts after on-disk threshold freeze.
    test_speech=collect_speech(manifest,'test')
    test_noise=collect_noise(manifest,'test',args.noise_seconds)
    write_frames(args.output,'test',test_speech,test_noise)
    report=dict(format='kws_silence_fe_discrimination_v1',status='COMPLETE',
                elapsed_seconds=time.perf_counter()-started,
                source_manifest_sha256=sha(args.manifest),thresholds_sha256=sha(threshold_path),
                extractor_sha256=sha(ROOT/'scripts/research/kws_silence_fe.py'),script_sha256=sha(__file__),
                valid=summarize(valid_speech,valid_noise,thresholds),test=summarize(test_speech,test_noise,thresholds),
                limitations=[
                    'Speech positives are high-energy support in speech clips, not manual speech/phoneme boundaries.',
                    'Background sources are official GSC exercise bike/pink noise (valid), running tap/white noise (test), not new quiet-room recordings.',
                    'Metrics characterize energy activity, not semantic human-vs-nonhuman voice discrimination.',
                    'Standalone clips diagnose FE separability only; continuous gated NN evaluation must regenerate FE from concatenated PCM.',
                    'Read/write energy, hardware area, board effects and power are not measured.',
                    'Validation/test data are mutually source/speaker disjoint, but historical checkpoint training independence is unproven.',
                    'All FE threshold decisions here are per-frame without entry hangover; main gate study evaluates temporal logic.'])
    (args.output/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print('COMPLETE '+str(args.output/'report.json'),flush=True)


if __name__=='__main__':
    main()
