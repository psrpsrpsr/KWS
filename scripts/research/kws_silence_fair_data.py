"""Predeclared activity-RMS-calibrated paired PCM streams for software study.

Reuse R1's local source-disjoint validation/test subset. These are development
data already studied in R1, not a new blind holdout. No NN execution or training.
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
sys.path.insert(0, str(ROOT))
from scripts.research.kws_silence_fe import extract

RATE, HOP, LEFT, WINDOW = 16000, 160, 256, 480
R1_DATA = ROOT / "build/silence_gate_r1_20261111/data/selection_r1/manifest.json"
CONDITIONS = (("zero_gap1", 1., None), ("zero_gap3", 3., None),
              ("noise_SNR20_gap3", 3., 20.), ("noise_SNR10_gap3", 3., 10.),
              ("noise_SNR5_gap3", 3., 5.))


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def raw_sha(raw):
    return hashlib.sha256(raw).hexdigest()


def dump(path, obj):
    Path(path).write_text(json.dumps(obj, indent=2, ensure_ascii=False, allow_nan=False) + "\n", encoding="utf-8")


def read(row):
    path = ROOT / row["local_path"]
    expected = row.get("source_sha256", row.get("sha256"))
    if sha(path) != expected:
        raise ValueError("Source SHA drift: " + str(path))
    pcm, sr = sf.read(path, dtype="int16")
    if sr != RATE or pcm.ndim != 1:
        raise ValueError("Unexpected PCM geometry")
    return pcm


def clip_second(pcm):
    result = np.zeros(RATE, np.int16)
    result[:min(len(pcm), RATE)] = pcm[:RATE]
    return result


def activity(pcm):
    """100 clean 480-sample frames around centers 0..990 ms, zero outside clip.

    SNR RMS is computed over all samples in supported frames, including overlap
    multiplicity. This is an explicit energy-support convention, not VAD truth.
    """
    padded = np.pad(pcm.astype(np.float64), (LEFT, WINDOW-LEFT))
    idx = np.arange(100)[:, None] * HOP + np.arange(WINDOW)[None]
    frames = padded[idx]
    rms = np.sqrt(np.mean(frames ** 2, axis=1))
    threshold = max(3., float(rms.max(initial=0)) / 20.)
    support = rms > threshold
    if not support.any():
        raise ValueError("Speech source has no energy-support frames")
    return dict(support=support, threshold=threshold,
                rms=float(np.sqrt(np.mean(frames[support] ** 2))),
                clip_rms=float(np.sqrt(np.mean(pcm.astype(np.float64) ** 2))))


def corresponding_rms(wave, start, support):
    idx = start + np.arange(100)[:, None] * HOP - LEFT + np.arange(WINDOW)[None]
    return float(np.sqrt(np.mean(wave[idx][support].astype(np.float64) ** 2)))


def make(a, b, a_activity, b_activity, original_noise, index, condition, target_rms=1024.):
    name, gap, snr = condition
    start_a, start_b = int(2.4 * RATE), int((3.4 + gap) * RATE)
    length = start_b + RATE + int(1.5 * RATE)
    a_gain, b_gain = target_rms/a_activity["rms"], target_rms/b_activity["rms"]
    clean = np.zeros(length, np.float64)
    clean[start_a:start_a+RATE] = a.astype(np.float64)*a_gain
    clean[start_b:start_b+RATE] = b.astype(np.float64)*b_gain
    offset = (index * 7193) % (len(original_noise) - length + 1)
    noise_raw = original_noise[offset:offset+length]
    if snr is None:
        scale, noise = 0., np.zeros(length, np.float64)
    else:
        original_rms = corresponding_rms(noise_raw, start_b, b_activity["support"])
        if original_rms == 0:
            raise ValueError("Zero background RMS in selected contiguous crop")
        scale = target_rms / (10 ** (snr / 20.) * original_rms)
        noise = noise_raw.astype(np.float64)*scale
    unscaled_peak = float(np.abs(clean+noise).max(initial=0))
    global_gain = min(1., 30000./max(unscaled_peak,1.))
    clean = np.rint(clean*global_gain).astype(np.int32)
    noise = np.rint(noise*global_gain).astype(np.int32)
    combined = clean.astype(np.int64) + noise.astype(np.int64)
    clipped = int(np.count_nonzero((combined < -32768) | (combined > 32767)))
    wave = np.clip(combined, -32768, 32767).astype(np.int16)
    a_noise = corresponding_rms(noise, start_a, a_activity["support"])
    b_noise = corresponding_rms(noise, start_b, b_activity["support"])
    a_signal = corresponding_rms(clean, start_a, a_activity["support"])
    b_signal = corresponding_rms(clean, start_b, b_activity["support"])
    return wave, dict(name=name, gap_seconds=gap, target_snr_db=snr,
        target_activity_rms_counts=target_rms,
        a_source_gain=a_gain, b_source_gain=b_gain,
        a_speech_gain=a_gain*global_gain, b_speech_gain=b_gain*global_gain,
        global_peak_gain=global_gain, unscaled_mixed_peak=unscaled_peak,
        final_mixed_peak=int(np.abs(wave.astype(np.int32)).max(initial=0)),
        noise_scale=scale, actual_noise_scale=scale*global_gain,
        noise_offset_samples=offset,
        a_original_activity_rms_counts=a_activity["rms"], b_original_activity_rms_counts=b_activity["rms"],
        a_activity_rms_counts=a_signal, b_activity_rms_counts=b_signal,
        a_noise_rms_on_support_counts=a_noise, b_noise_rms_on_support_counts=b_noise,
        a_actual_snr_db=(20*float(np.log10(a_signal/a_noise)) if a_noise else None),
        b_actual_snr_db=(20*float(np.log10(b_signal/b_noise)) if b_noise else None),
        a_support_threshold_counts=a_activity["threshold"], b_support_threshold_counts=b_activity["threshold"],
        a_support_frames=int(a_activity["support"].sum()), b_support_frames=int(b_activity["support"].sum()),
        mixed_pcm_clipped_samples=clipped, mixed_pcm_clipped_fraction=clipped/length,
        a_start_seconds=start_a/RATE, a_end_seconds=start_a/RATE+1,
        b_start_seconds=start_b/RATE, b_end_seconds=start_b/RATE+1)


def run(args):
    out = args.output
    out.mkdir(parents=True, exist_ok=False)
    (out / "traces").mkdir()
    data = json.loads(R1_DATA.read_text(encoding="utf-8"))
    protocol = dict(format="kws_silence_fair_data_protocol_v2", date="2026-11-16",
        source_manifest=R1_DATA.relative_to(ROOT).as_posix(), source_manifest_sha256=sha(R1_DATA),
        source_sha256={Path(__file__).relative_to(ROOT).as_posix():sha(__file__),
                       "scripts/research/kws_silence_fe.py":sha(ROOT/"scripts/research/kws_silence_fe.py")},
        conditions=[dict(name=n,gap_seconds=g,target_snr_db=s) for n,g,s in CONDITIONS],
        target_clean_activity_rms_counts=args.activity_rms,
        speech_calibration="Each A/B independently scaled to activity RMS1024 counts; unchanged FE and model; not SPL calibration",
        peak_protection="If floating mixed peak exceeds30000, one shared gain applies to complete speech and noise components before RNE quantization",
        lead_seconds=2.4, a_clip_seconds=1., b_clip_seconds=1., tail_seconds=1.5,
        snr_rule="B dry activity-frame weighted RMS / same supported-window background RMS; scale background only",
        support_rule="480 samples/hop160, centers0..990ms with zeros outside clean one-second clip; RMS > max(3,peak_frame_RMS/20)",
        snr_measurement="actual SNR after speech/background shared peak gain and rounding; overlap-weighted supported windows; clipped count separately checked",
        predecessor="different-label A, candidates[(B_index*17)%len(candidates)]; same A/noise source for B's five conditions",
        noise_rule="split-specific sources rotate by B_index; contiguous crop offset=(B_index*7193)%(source_samples-stream_samples+1)",
        splits=["valid","test"], planned_unique_b={"valid":60,"test":200}, planned_cases=1300,
        software_only=True, no_nn_execution=True, no_training=True,
        caveats=["Activity RMS1024 digital PCM counts is a controlled reference, not calibrated SPL or guaranteed microphone loudness.",
                 "R1 sources and test have already been studied; developmental paired research, not a blind holdout.",
                 "Energy support is a weak annotation, not phonetic speech ground truth.",
                 "Historical checkpoint training overlap remains unresolved."])
    dump(out/"protocol.json", protocol)  # Freeze before generating any PCM or reading speech samples.
    rows = []
    started = time.monotonic()
    for split in ("valid", "test"):
        speech = [r for r in data["speech"] if r["split"]==split and r["label"]>=2]
        backgrounds = [r for r in data["noise"] if r["split"]==split]
        noise_values = [read(r) for r in backgrounds]
        clip_cache = {r["relative_path"]:clip_second(read(r)) for r in speech}
        stats_cache = {name:activity(value) for name,value in clip_cache.items()}
        split_rows = []
        for index,b in enumerate(speech):
            candidates = [r for r in speech if r["label"]!=b["label"]]
            a = candidates[(index*17)%len(candidates)]
            noise_row = backgrounds[index%len(backgrounds)]
            noise = noise_values[index%len(backgrounds)]
            group = f'{split}_{index:04d}'
            for condition in CONDITIONS:
                wave, meta = make(clip_cache[a["relative_path"]], clip_cache[b["relative_path"]],
                                  stats_cache[a["relative_path"]], stats_cache[b["relative_path"]],
                                  noise, index, condition, args.activity_rms)
                fe = extract(wave)
                cid = group + "_" + condition[0]
                path = out/"traces"/(cid+".npz")
                np.savez_compressed(path, pcm=wave, features=fe["features"],
                    times=fe["available_sample"]/RATE, score_a8_mean=fe["scores"]["a8_mean"],
                    a8_mean=fe["scores"]["a8_mean"], available_sample=fe["available_sample"],
                    a_clean_support=stats_cache[a["relative_path"]]["support"],
                    b_clean_support=stats_cache[b["relative_path"]]["support"])
                record = dict(id=cid,split=split,group_id=group,b_label=b["label"],a_label=a["label"],
                    b_word=b["word"],a_word=a["word"],a_source=a["relative_path"],b_source=b["relative_path"],
                    a_speaker=a["speaker"],b_speaker=b["speaker"],a_source_sha256=a["source_sha256"],
                    b_source_sha256=b["source_sha256"],a_pcm_sha256=a["pcm_sha256"],b_pcm_sha256=b["pcm_sha256"],
                    background_source=(noise_row["local_path"] if condition[2] is not None else None),
                    background_source_sha256=(noise_row["sha256"] if condition[2] is not None else None),
                    condition=meta, feature_path=path.relative_to(ROOT).as_posix(),feature_sha256=sha(path),
                    pcm_sha256=fe["input_pcm_sha256"],pcm_samples=len(wave),frames=fe["features"].shape[1],
                    fe_manifest_sha256=fe["fe_manifest_sha256"],
                    **{key:meta[key] for key in ("a_start_seconds","a_end_seconds","b_start_seconds","b_end_seconds")})
                rows.append(record);split_rows.append(record)
                with (out/"cases.jsonl").open("a",encoding="utf-8") as f:
                    f.write(json.dumps(record,ensure_ascii=False,allow_nan=False)+"\n")
            if index==0 or (index+1)%10==0:
                print(split,"B",index+1,"/",len(speech),"cases",len(split_rows),"seconds",round(time.monotonic()-started,1),flush=True)
        dump(out/(split+"_manifest.json"),dict(format="kws_silence_fair_data_v2",status="PASS",split=split,
            protocol_sha256=sha(out/"protocol.json"),cases=split_rows))
    if sha(__file__)!=protocol["source_sha256"][Path(__file__).relative_to(ROOT).as_posix()]:
        raise ValueError("Data generation script drifted during execution")
    if sha(ROOT/"scripts/research/kws_silence_fe.py")!=protocol["source_sha256"]["scripts/research/kws_silence_fe.py"]:
        raise ValueError("FE script drifted during execution")
    if len(rows)!=1300:
        raise ValueError("Unexpected case count")
    dump(out/"manifest.json",dict(format="kws_silence_fair_data_v2",status="PASS",protocol=protocol,
        protocol_sha256=sha(out/"protocol.json"),cases=rows,elapsed_seconds=time.monotonic()-started,
        cross_split_speaker_overlap=data["cross_split_speaker_overlap"],
        cross_split_pcm_overlap=data["cross_split_pcm_overlap"],noise_source_file_disjoint=data["noise_source_file_disjoint"]))
    print("COMPLETE",len(rows),"cases",sha(out/"manifest.json"),flush=True)


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output",type=Path,default=ROOT/"build/silence_gate_fair_r2_20261116/data_r2")
    parser.add_argument("--activity-rms",type=float,default=1024.)
    run(parser.parse_args())
