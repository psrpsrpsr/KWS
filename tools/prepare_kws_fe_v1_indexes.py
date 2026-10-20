#!/usr/bin/env python3
"""Freeze local GSC v1 adaptation splits and train-only FE calibration inputs.

Official speech split membership is preserved. Main silence follows the source
augment=False pure-zero protocol. Background diagnostics are partitioned
separately and never enter main accuracy denominators or calibration.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import hashlib
import io
import json
from pathlib import Path
import wave

ROOT = Path(__file__).resolve().parents[1]
LABELS = ["_silence_", "_unknown_", "down", "go", "left", "no", "off",
          "on", "right", "stop", "up", "yes"]
SPLITS = ("train", "validation", "official_test")
GAINS = (0.0625, 0.25, 0.5, 1.0)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def encode(value):
    return (json.dumps(value, sort_keys=True, ensure_ascii=True,
                       separators=(",", ":"), allow_nan=False)+"\n").encode()


def rank(value, salt):
    return digest((salt+"\n"+value).encode())


def speaker(relative_path):
    return Path(relative_path).stem.split("_nohash_")[0]


def official_splits(root, discovered):
    listed = {}
    for split, filename in (("validation", "validation_list.txt"),
                            ("official_test", "testing_list.txt")):
        entries = (root/filename).read_text(encoding="utf-8").splitlines()
        require(len(entries) == len(set(entries)), "duplicate official split entry")
        listed[split] = set(entries)
        require(listed[split] <= discovered, "official split audio is missing")
    require(not listed["validation"] & listed["official_test"], "official lists overlap")
    listed["train"] = discovered-listed["validation"]-listed["official_test"]
    people = {name: {speaker(path) for path in paths} for name, paths in listed.items()}
    for a in SPLITS:
        for b in SPLITS:
            if a < b:
                require(not people[a] & people[b], "speaker leakage: "+a+"/"+b)
    return listed, people


def inspect_wav(root, relative_path):
    data = (root/relative_path).read_bytes()
    with wave.open(io.BytesIO(data), "rb") as wav:
        require(wav.getnchannels() == 1 and wav.getsampwidth() == 2 and
                wav.getframerate() == 16000 and wav.getcomptype() == "NONE",
                "unsupported PCM format: "+relative_path)
        frames = wav.getnframes()
        pcm = wav.readframes(frames)
    require(len(pcm) == frames*2, "truncated PCM: "+relative_path)
    background = relative_path.startswith("_background_noise_/")
    require(frames >= 16000 if background else 0 < frames <= 16000,
            "unexpected WAV length: "+relative_path)
    return dict(relative_path=relative_path, sha256=digest(data), pcm_sha256=digest(pcm),
                bytes=len(data), sample_rate=16000, num_samples=frames, channels=1,
                sample_width_bytes=2, word=relative_path.split("/")[0],
                speaker_id=None if background else speaker(relative_path),
                kind="background_file" if background else "speech")


def diverse_select(samples, count, group_key, salt):
    """Round robin over deterministically ranked groups, then ranked members."""
    groups = defaultdict(list)
    for row in samples:
        groups[row[group_key]].append(row)
    for key in groups:
        groups[key].sort(key=lambda r: rank(r["sample_id"], salt+"/samples"))
    order = sorted(groups, key=lambda key: rank(str(key), salt+"/groups"))
    result, level = [], 0
    while len(result) < count:
        previous = len(result)
        for key in order:
            if level < len(groups[key]):
                result.append(groups[key][level])
                if len(result) == count:
                    break
        require(len(result) > previous, "insufficient samples for stratified selection")
        level += 1
    return result


def speech_row(item, split):
    label = item["word"] if item["word"] in LABELS[2:] else "_unknown_"
    return dict(sample_id=item["relative_path"], relative_path=item["relative_path"],
                sha256=item["sha256"], label=label, label_index=LABELS.index(label),
                source_word=item["word"], speaker_id=item["speaker_id"], kind="speech",
                sample_rate=16000, num_samples=item["num_samples"],
                offset_samples=0, length_samples=16000, gain=1.0, split=split)


def zero_silence_rows(split, count):
    result = []
    for i in range(count):
        result.append(dict(sample_id=f"{split}/zero/{i:05d}", relative_path=None,
                           sha256=None, label="_silence_", label_index=0, source_word="_silence_",
                           speaker_id=None, kind="zero_silence", sample_rate=16000,
                           num_samples=16000, offset_samples=0, length_samples=16000,
                           gain=0.0, split=split))
    return result


def background_rows(files, split, count, salt):
    require(files, "split has no background source")
    result = []
    seen = set()
    for i in range(count):
        item = files[i % len(files)]
        token = f"{salt}/{split}/noise/{i}"
        offset = int(rank(token, "offset"), 16) % (item["num_samples"]-16000+1)
        gain = GAINS[(i//len(files)) % len(GAINS)]
        # Different rows may overlap within one split; source WAVs never cross
        # splits. Offset/gain identity is unique inside the split.
        key = item["relative_path"], offset, gain
        while key in seen:
            offset = (offset+1) % (item["num_samples"]-16000+1)
            key = item["relative_path"], offset, gain
        seen.add(key)
        result.append(dict(sample_id=f"{split}/noise/{i:05d}",
                           relative_path=item["relative_path"], sha256=item["sha256"],
                           label="_silence_", label_index=0, source_word="_background_noise_",
                           speaker_id=None, kind="silence", sample_rate=16000,
                           num_samples=item["num_samples"], offset_samples=offset,
                           length_samples=16000, gain=gain, split=split))
    return result


def historical_overlap(current, old):
    old_paths = {"/".join(row["path"].replace("\\", "/").split("/")[-2:])
                 for row in old["samples"] if row["path"]}
    old_speakers = {speaker(path) for path in old_paths}
    overlap_paths = sorted(current & old_paths)
    overlap_people = sorted({speaker(path) for path in current} & old_speakers)
    return dict(relative_path_count=len(overlap_paths), speaker_count=len(overlap_people),
                samples_with_historical_speaker=sum(speaker(path) in old_speakers for path in current),
                relative_paths=overlap_paths, speaker_ids=overlap_people,
                byte_identity="unknown: original v2 WAVs are unavailable")


def build(args):
    root, output = args.data_root.resolve(), args.out_dir.resolve()
    require(not output.exists(), "refusing to overwrite frozen indexes")
    require(args.per_class >= 5, "calibration per-class size must be >=5")
    require(args.workers >= 1, "workers must be positive")
    source = json.loads(args.source_config.read_text(encoding="utf-8"))
    old = {}
    for key, name in (("train", "train"), ("validation", "valid"),
                      ("official_test", "official_test")):
        path = args.source_index_dir/(name+".json")
        raw = path.read_bytes()
        expected_key = "valid" if key == "validation" else key
        require(digest(raw) == source["data_index_sha256"][expected_key],
                "source checkpoint index identity differs: "+name)
        old[key] = json.loads(raw)
        require(old[key]["labels"] == LABELS, "source class mapping differs")
    wavs = sorted(path.relative_to(root).as_posix() for path in root.glob("*/*.wav"))
    discovered = {path for path in wavs if not path.startswith("_background_noise_/")}
    lists, speakers = official_splits(root, discovered)
    print(f"Official speech splits verified: { {k: len(lists[k]) for k in SPLITS} }", flush=True)
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        inventory = list(pool.map(lambda path: inspect_wav(root, path), wavs))
    by_path = {item["relative_path"]: item for item in inventory}
    noise = sorted((item for item in inventory if item["kind"] == "background_file"),
                   key=lambda row: rank(row["relative_path"], args.seed+"/noise-files"))
    require(len(noise) == 6, "this frozen protocol requires six GSC background files")
    backgrounds = dict(train=noise[:4], validation=noise[4:5], official_test=noise[5:])
    ownership = {path: split for split, paths in lists.items() for path in paths}
    ownership.update({item["relative_path"]: split for split, files in backgrounds.items()
                      for item in files})
    for item in inventory:
        item["split"] = ownership[item["relative_path"]]
    # Raw or decoded speech content duplicated across splits could evade a
    # speaker-name-only audit. Reject it before freezing calibration selections.
    for field in ("sha256", "pcm_sha256"):
        hashes = defaultdict(set)
        for item in inventory:
            if item["kind"] == "speech":
                hashes[item[field]].add(item["split"])
        require(not any(len(splits) > 1 for splits in hashes.values()),
                "cross-split duplicated speech "+field)
    samples = {}
    for split in SPLITS:
        speech = [speech_row(by_path[path], split) for path in sorted(lists[split])]
        wanted = [row for row in speech if row["label_index"] >= 2]
        unknown = [row for row in speech if row["label_index"] == 1]
        balanced_count = (len(wanted)+5)//10
        require(balanced_count >= args.per_class, "too few examples in a split")
        selected_unknown = diverse_select(unknown, balanced_count, "source_word",
                                           args.seed+"/"+split+"/unknown")
        samples[split] = wanted+selected_unknown+zero_silence_rows(split, balanced_count)
        samples[split].sort(key=lambda row: (row["label_index"], row["sample_id"]))
    training = samples["train"]
    calibration = []
    for label in range(12):
        candidates = [row for row in training if row["label_index"] == label]
        if label == 0:
            selected = sorted(candidates, key=lambda row: rank(row["sample_id"], args.seed))[
                :args.per_class]
        else:
            selected = diverse_select(candidates, args.per_class,
                                       "source_word" if label == 1 else "speaker_id",
                                       args.seed+"/calibration/"+str(label))
        require(len(selected) == args.per_class, "calibration class count differs")
        calibration.extend(copy_row | {"calibration_source_split": "train"}
                           for copy_row in selected)
    require(len(calibration) == args.per_class*12 and
            all(row["split"] == "train" for row in calibration), "calibration leakage")
    protocol = dict(version=1, seed=args.seed,
        speech_membership="official validation_list/testing_list; remaining speech is train",
        labels12=LABELS, unknown="round-robin source-word stratification within official split",
        silence="main indexes: pure-zero PCM16000, matching source augment=False",
        background_use="diagnostic indexes only; excluded from main calibration and accuracy denominators",
        background_split="source-file disjoint: deterministic SHA-ranked 4 train / 1 validation / 1 test",
        background_gain=GAINS, gain_numeric="INT16 * gain; signed ties-to-even; saturate INT16",
        background_offsets="deterministic SHA modulo valid offset; overlap allowed only within split",
        speech_pcm="original mono PCM16 16kHz; right-zero pad short WAV to16000; reject longer speech",
        calibration="train only; 80/class by default; keywords speaker-diverse, unknown word-diverse",
        test_usage="index/hash audit only; never calibration, threshold, checkpoint or hyperparameter selection",
        reporting="local GSC v1 adaptation protocol; not a GSC v2 score or continuous accuracy",
        silence_caveat="all silence entries have identical zero PCM; one independent waveform, no independent speakers")
    history = {split: {previous: historical_overlap(lists[split], old[previous])
                       for previous in SPLITS} for split in SPLITS}
    for split in ("validation", "official_test"):
        require(history[split]["train"]["speaker_count"] == 0 and
                history[split]["train"]["relative_path_count"] == 0,
                "official holdout overlaps source checkpoint training")
    summary = dict(format="kws_fe_v1_data_audit", version=1, dataset="GSC v1",
        data_root=root.as_posix(), protocol=protocol, status="PASS",
        inventory_files=len(inventory), speech_files=len(discovered),
        official_speech_counts={key: len(lists[key]) for key in SPLITS},
        official_speaker_counts={key: len(speakers[key]) for key in SPLITS},
        speaker_split_intersections=0, raw_or_pcm_speech_cross_split_duplicates=0,
        background_sources={key: [r["relative_path"] for r in rows]
                            for key, rows in backgrounds.items()},
        source_config_sha256=digest(args.source_config.read_bytes()),
        source_index_sha256=source["data_index_sha256"],
        source_tool_sha256=digest(Path(__file__).read_bytes()),
        official_lists_sha256={name: digest((root/name).read_bytes())
                               for name in ("validation_list.txt", "testing_list.txt")},
        historical_overlap=history,
        historical_background_exposure=(
            "Source checkpoint training used augmentation from all six v2 background file names. "
            "Original v2 background bytes are unavailable; new source-file split does not prove "
            "the checkpoint never saw validation/test background recordings."),
        historical_validation_exposure=(
            "Source checkpoint was selected on v2 validation. See the overlap matrix; "
            "v1 validation is not an independently unseen checkpoint-selection dataset."),
        indexes={})
    output.mkdir(parents=True)
    (output/"inventory.jsonl").write_bytes(b"".join(encode(row) for row in inventory))
    (output/"historical_overlap.json").write_bytes(encode(history))
    (output/"protocol.json").write_bytes(encode(protocol))
    samples["calibration"] = calibration
    for split in SPLITS:
        samples["background_"+split] = background_rows(
            backgrounds[split], split, args.per_class, args.seed)
    for split, entries in samples.items():
        payload = dict(format="kws_fe_audio_index", version=1, dataset="GSC v1", split=split,
                       data_root=root.as_posix(), labels12=LABELS, labels=LABELS,
                       protocol_sha256=digest(encode(protocol)), samples=entries)
        raw = encode(payload)
        (output/(split+".json")).write_bytes(raw)
        summary["indexes"][split] = dict(path=split+".json", sha256=digest(raw),
            samples=len(entries), classes=dict(Counter(row["label"] for row in entries)),
            silence_kinds=dict(Counter(row["kind"] for row in entries if row["label_index"] == 0)))
        if split in SPLITS or split == "calibration":
            summary["indexes"][split]["independent_silence_waveforms"] = 1
    summary["inventory_sha256"] = digest((output/"inventory.jsonl").read_bytes())
    # Full overlap details are separate to keep the summary concise.
    summary["historical_overlap"] = {
        split: {old_split: {k: v for k, v in item.items()
                           if k not in ("relative_paths", "speaker_ids")}
                for old_split, item in matrix.items()} for split, matrix in history.items()}
    (output/"audit.json").write_bytes(encode(summary))
    manifest = dict(format="kws_fe_v1_frozen_data_indexes", version=1,
                    files={p.name: dict(bytes=p.stat().st_size, sha256=digest(p.read_bytes()))
                           for p in sorted(output.iterdir()) if p.is_file()})
    (output/"manifest.json").write_bytes(encode(manifest))
    print("PASS "+str(output/"manifest.json"), flush=True)
    print(json.dumps(summary["indexes"], indent=2), flush=True)
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-root", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--source-index-dir", type=Path, default=ROOT/
                        "algorithm/causal_review_1019/runtime/data/indexes_v2_seed0")
    parser.add_argument("--source-config", type=Path, default=ROOT/
                        "algorithm/causal_review_1019/runtime/runs/gscv2_causal_full_seed0/config.json")
    parser.add_argument("--seed", default="kws-fe-v1-20261020-seed0")
    parser.add_argument("--per-class", type=int, default=80)
    parser.add_argument("--workers", type=int, default=4)
    build(parser.parse_args())


if __name__ == "__main__":
    main()
