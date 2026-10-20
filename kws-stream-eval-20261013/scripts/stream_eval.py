"""Frontend check, isolated-clip accuracy and spliced-stream accuracy of the BC-ResNet-1 W8A8 network on the public
Speech Commands v0.02 test set.

    ~/miniforge3/envs/py312/bin/python -B scripts/stream_eval.py [--frontend DIR] [--network DIR] [--golden DIR]
        [--dataset .scratch/datasets/sc_test_v002] [--out results/stream] [--limit N] [--workers 2]

Run from the project root. Parts:
1. frontend   fixed-point log-mel frontend (src/kwsnpu/frontend.py, constants from the frontend bundle) against the
              eight captured stages of the golden clips: values compared and differing per stage
2. isolated   every clip (zero padded / cut to 16000 samples) through the frontend and the network: accuracy,
              per-class recall, confusion counts, ties at the top logit
3. stream     the clips spliced in a fixed random order (seed 20261007) into one stream, no gaps; frontend over the
              stream (reflect padding only at its two ends); the network run (a) as a window re-run: the exported
              101-frame graph (zero padding in time at the window edges) at window start = 100 * clip + offset,
              (b) as stream execution (src/kwsnpu/streamexec.py): frame-level tensors over the whole stream, the
              pool as a running 101-frame sum, one decision per 10 ms hop. Aligned-window accuracy, accuracy of the
              stream decision by offset of the window start from the clip start, the run of consecutive correct
              decisions per keyword clip and the fraction of keyword clips reached at every phase by one decision
              every H hops.

Classes (folder order): _silence_, _unknown_, then ten keywords. A prediction is the first index of the largest int8
logit. --limit N takes the first N clips of the permutation (isolated and stream parts alike; a smoke run). Features,
projections and logits are cached under .scratch/stream_eval/, keyed by the sha256 of the inputs and of the code; a
re-run of the report is then fast. --workers is at most 2 (about 2 GB each). Without the dataset directory the
script prints its URL and sha256 and exits with code 2; it never downloads. Outputs hold counts and statistics
only; inputs are identified by sha256.
"""
import argparse
import csv
import hashlib
import json
import multiprocessing
import sys
import time
import wave
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
from kwsnpu import bcresnet as bc  # noqa: E402
from kwsnpu import frontend as fl  # noqa: E402
from kwsnpu import streamexec as se  # noqa: E402

REF = ROOT / "bundle/frontend_alternate"
URL = "http://download.tensorflow.org/data/speech_commands_test_set_v0.02.tar.gz"
ARCHIVE_SHA256 = "cc2a00c1147c2254e9be3fa0f779d8c17421dc349b86366567a8edfa9acd51df"
NAMES = "_silence_ _unknown_ down go left no off on right stop up yes".split()
SEED = 20261007
CLIP = 16000
HOP_CLIP = 100                                   # frames per 1 s clip
OFFSETS_ACC = (-50, -40, -30, -20, -10, 0, 10, 20, 30, 40, 50)
OFFSETS_RERUN = (0, 25)
INTERVALS = (1, 5, 10, 20, 25, 32, 50)
KW = 2                                           # labels >= KW are keywords
_STATE = {}


# ---------------------------------------------------------------- pure analysis

def top_ties(logits):
    """Rows whose largest int8 logit occurs at least twice."""
    s = np.sort(np.asarray(logits, np.int64), axis=1)
    return int((s[:, -1] == s[:, -2]).sum())


def confusion(labels, pred, k=12):
    cm = np.zeros((k, k), np.int64)
    np.add.at(cm, (labels, pred), 1)
    return cm


def category_confusion(cm):
    """3 x 3 counts (silence, unknown, keyword) true x predicted from a 12 x 12 confusion matrix."""
    edges = [slice(0, 1), slice(1, 2), slice(2, None)]
    return np.array([[cm[r, c].sum() for c in edges] for r in edges], np.int64)


def run_widths(pred, labels, span=50, hop_clip=HOP_CLIP):
    """Per keyword clip (not the first or last clip of the stream), the length in hops of the run of consecutive
    correct stream decisions around its aligned window (decision 100 * j). If the aligned decision is wrong, the
    nearest correct decision within +-span hops is used (the lowest one on a tie); 0 if there is none. Returns
    (widths, clip indices)."""
    n = len(labels)
    nw = len(pred)
    clips = np.where((labels >= KW) & (np.arange(n) > 0) & (np.arange(n) < n - 1))[0]
    widths = []
    for j in clips:
        c = hop_clip * j
        if pred[c] != labels[j]:
            seg = np.where(pred[c - span:c + span + 1] == labels[j])[0]
            if len(seg) == 0:
                widths.append(0)
                continue
            c = c - span + seg[np.argmin(np.abs(seg - span))]
        a = c
        while a > 0 and pred[a - 1] == labels[j]:
            a -= 1
        z = c
        while z < nw - 1 and pred[z + 1] == labels[j]:
            z += 1
        widths.append(z - a + 1)
    return np.array(widths, np.int64), clips


# ---------------------------------------------------------------- inputs and cache

def sha_file(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def sha_str(*parts):
    return hashlib.sha256("\n".join(map(str, parts)).encode()).hexdigest()


def list_clips(dataset):
    return [(p, k) for k, n in enumerate(NAMES) for p in sorted((dataset / n).glob("*.wav"))]


def read_clips(files, order):
    """int16 [N, 16000] in the order given (zero padded / cut), labels, and counts of clip lengths."""
    pcm = np.zeros((len(order), CLIP), np.int16)
    lengths = np.zeros(len(order), np.int64)
    for j, i in enumerate(order):
        with wave.open(str(files[i][0])) as w:
            if (w.getframerate(), w.getnchannels(), w.getsampwidth()) != (16000, 1, 2):
                raise ValueError("clip is not 16 kHz mono 16-bit PCM")
            x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2")
        lengths[j] = len(x)
        pcm[j, :min(len(x), CLIP)] = x[:CLIP]
    return pcm, np.array([files[i][1] for i in order]), lengths


class Cache:
    def __init__(self, root, salt):
        self.root, self.salt = Path(root), salt
        self.root.mkdir(parents=True, exist_ok=True)

    def get(self, name, *key, build):
        path = self.root / f"{name}_{sha_str(self.salt, name, *key)[:20]}.npz"
        if path.exists():
            print(f"[cache] {name}: hit", flush=True)
            return dict(np.load(path))
        t0 = time.time()
        out = build()
        np.savez(path, **out)
        print(f"[cache] {name}: built in {time.time() - t0:.0f} s", flush=True)
        return out


# ---------------------------------------------------------------- parallel tasks (state is inherited by fork)

def _t_iso(a, e):
    x = fl.logmel(_STATE["pcm"][a:e], _STATE["fe"])
    vals, _ = bc.run_integer(_STATE["bundle"], x)
    return np.asarray(vals[_STATE["bundle"].output_names[0]]).reshape(len(x), -1).astype(np.int8)


def _t_feat(a, e):
    return fl.logmel_stream(_STATE["stream"], _STATE["fe"], a, e)


def _t_proj(a, e):
    return se.project_range(_STATE["bundle"], _STATE["feat"], a, e)


def _t_win(starts):
    return se.window_logits(_STATE["bundle"], _STATE["feat"], starts)


_TASKS = {"iso": _t_iso, "feat": _t_feat, "proj": _t_proj, "win": _t_win}


def _call(task):
    return _TASKS[task[0]](*task[1:])


def pmap(kind, args, workers, label):
    """Ordered results of the tasks; workers > 1 uses a fork pool (globals set before the call are inherited)."""
    tasks = [(kind,) + tuple(a) for a in args]
    out, t0 = [], time.time()
    if workers <= 1:
        it = map(_call, tasks)
        pool = None
    else:
        pool = multiprocessing.get_context("fork").Pool(workers)
        it = pool.imap(_call, tasks)
    step = max(1, len(tasks) // 10)
    for i, r in enumerate(it):
        out.append(r)
        if (i + 1) % step == 0:
            print(f"  {label}: {i + 1}/{len(tasks)} tasks, {time.time() - t0:.0f} s", flush=True)
    if pool is not None:
        pool.close()
        pool.join()
    return out


def ranges(total, size):
    return [(a, min(total, a + size)) for a in range(0, total, size)]


# ---------------------------------------------------------------- parts

def part_frontend(fe, golden):
    rows = []
    stages = {}
    fl.logmel(golden["frontend.00.pcm16"], fe, stages)
    for name in fl.STAGES:
        want = golden[name].astype(np.int64)
        got = np.asarray(stages[name]).astype(np.int64)
        if got.shape != want.shape:
            raise ValueError(f"{name}: shape {got.shape} != golden {want.shape}")
        rows.append({"stage": name, "values": int(want.size), "differing": int((got != want).sum())})
    clips = int(golden["frontend.00.pcm16"].shape[0])
    return {"clips": clips, "stages": rows}


def part_isolated(labels, logits):
    pred = logits.astype(np.int64).argmax(1)
    ok = pred == labels
    cm = confusion(labels, pred)
    kw = labels >= KW
    cat = category_confusion(cm)
    per_class = [{"class": NAMES[k], "clips": int((labels == k).sum()), "correct": int(ok[labels == k].sum()),
                  "recall": float(ok[labels == k].mean()) if (labels == k).any() else None} for k in range(12)]
    return {
        "clips": int(len(labels)), "correct": int(ok.sum()), "accuracy": float(ok.mean()),
        "keywords": {"clips": int(kw.sum()), "correct": int(ok[kw].sum())},
        "unknown": {"clips": int((labels == 1).sum()), "correct": int(ok[labels == 1].sum())},
        "silence": {"clips": int((labels == 0).sum()), "correct": int(ok[labels == 0].sum())},
        "per_class": per_class, "ties_at_top_logit": top_ties(logits),
        "median_top1_minus_top2": int(np.median(np.diff(np.sort(logits.astype(np.int64), axis=1)[:, -2:], axis=1))),
        "confusion_12x12": cm.tolist(), "confusion_categories": cat.tolist(),
        "silence_clips_predicted_keyword": int(cm[0, KW:].sum()),
        "unknown_clips_predicted_keyword": int(cm[1, KW:].sum()),
        "keyword_clips_predicted_unknown": int(cm[KW:, 1].sum()),
        "keyword_clips_predicted_silence": int(cm[KW:, 0].sum()),
        "keyword_clips_predicted_other_keyword": int(cm[KW:, KW:].sum() - np.trace(cm[KW:, KW:])),
    }


def part_stream(labels, iso_pred, stream_logits, rerun):
    """rerun: {offset: (starts, logits)}."""
    n = len(labels)
    pred = stream_logits.astype(np.int64).argmax(1)
    nw = len(pred)
    res = {"clips": n, "decisions": int(nw)}
    aligned = {}
    for off in OFFSETS_RERUN:
        starts, lg = rerun[off]
        j = (starts - off) // HOP_CLIP
        rows = {"windows": int(len(j)),
                "isolated": int((iso_pred[j] == labels[j]).sum()),
                "window_rerun": int((lg.astype(np.int64).argmax(1) == labels[j]).sum()),
                "stream_execution": int((pred[starts] == labels[j]).sum()),
                "logits_identical_rerun_vs_stream": int((lg.astype(np.int64) == stream_logits[starts]).all(1).sum())}
        aligned[str(off)] = rows
    res["aligned"] = aligned
    idx = np.arange(1, n - 1)
    by_off = []
    for off in OFFSETS_ACC:
        p, lab = pred[HOP_CLIP * idx + off], labels[idx]
        ok = p == lab
        by_off.append({"offset": off, "decisions": int(len(idx)), "correct": int(ok.sum()),
                       "accuracy_all": float(ok.mean()), "keyword_decisions": int((lab >= KW).sum()),
                       "keyword_correct": int(ok[lab >= KW].sum()),
                       "accuracy_keywords": float(ok[lab >= KW].mean()) if (lab >= KW).any() else None})
    res["by_offset"] = by_off
    widths, clips = run_widths(pred, labels)
    res["keyword_clips"] = int(len(clips))
    res["never_right_within_50"] = int((widths == 0).sum())
    res["run_percentiles"] = {str(q): int(np.percentile(widths, q)) for q in (1, 5, 25, 50, 75)}
    res["run_width_counts"] = {str(w): int(c) for w, c in zip(*np.unique(widths, return_counts=True))}
    res["reach"] = [{"interval_hops": h, "clips": int((widths >= h).sum()), "of": int(len(widths)),
                     "fraction": float((widths >= h).mean())} for h in INTERVALS]
    offs = np.arange(-25, 26)
    res["nonkeyword_clips"] = {}
    for c, nm in ((0, "silence"), (1, "unknown")):
        j = np.where((labels == c) & (np.arange(n) > 0) & (np.arange(n) < n - 1))[0]
        p = pred[(HOP_CLIP * j)[:, None] + offs[None]]
        res["nonkeyword_clips"][nm] = {"clips": int(len(j)), "decisions": int(p.size),
                                       "decisions_keyword_on_top": int((p >= KW).sum()),
                                       "clips_with_at_least_one": int((p >= KW).any(1).sum())}
    return res


# ---------------------------------------------------------------- reports

def write_csv(path, header, rows):
    with open(path, "w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(header)
        w.writerows(rows)


def write_outputs(out, R, cmd):
    out.mkdir(parents=True, exist_ok=True)
    (out / "stream_eval.json").write_text(json.dumps(R, indent=1, sort_keys=True) + "\n")
    fr, iso, st = R["frontend"], R["isolated"], R["stream"]
    write_csv(out / "frontend_golden.csv", ["stage", "values", "differing"],
              [[r["stage"], r["values"], r["differing"]] for r in fr["stages"]])
    write_csv(out / "isolated_per_class.csv", ["class", "clips", "correct", "recall"],
              [[r["class"], r["clips"], r["correct"], "" if r["recall"] is None else f"{r['recall']:.4f}"]
               for r in iso["per_class"]])
    write_csv(out / "isolated_confusion.csv", ["true \\ predicted"] + NAMES,
              [[NAMES[i]] + row for i, row in enumerate(iso["confusion_12x12"])])
    cats = ["silence", "unknown", "keyword"]
    write_csv(out / "isolated_categories.csv", ["true \\ predicted"] + cats,
              [[cats[i]] + row for i, row in enumerate(iso["confusion_categories"])])
    write_csv(out / "aligned_accuracy.csv", ["offset_hops", "windows", "isolated", "window_rerun", "stream_execution"],
              [[o, a["windows"], a["isolated"], a["window_rerun"], a["stream_execution"]]
               for o, a in st["aligned"].items()])
    write_csv(out / "accuracy_by_offset.csv", ["offset_hops", "decisions", "correct", "accuracy_all",
                                               "keyword_decisions", "keyword_correct", "accuracy_keywords"],
              [[r["offset"], r["decisions"], r["correct"], f"{r['accuracy_all']:.4f}", r["keyword_decisions"],
                r["keyword_correct"], "" if r["accuracy_keywords"] is None else f"{r['accuracy_keywords']:.4f}"]
               for r in st["by_offset"]])
    write_csv(out / "run_width_counts.csv", ["run_hops", "keyword_clips"],
              [[w, c] for w, c in sorted(st["run_width_counts"].items(), key=lambda t: int(t[0]))])
    write_csv(out / "reach_by_interval.csv", ["interval_hops", "clips_reached", "keyword_clips", "fraction"],
              [[r["interval_hops"], r["clips"], r["of"], f"{r['fraction']:.4f}"] for r in st["reach"]])

    def pct(a, b):
        return f"{100 * a / b:.2f} %" if b else "n/a"

    L = ["# BC-ResNet-1 W8A8: frontend check, isolated clips and spliced stream", "",
         f"Generated by `{cmd}`. Do not edit.", ""]
    inp = R["inputs"]
    L += [f"- Clips: {inp['clips_used']} of {inp['clips_total']} (limit {inp['limit']}), permutation seed {SEED}; "
          f"dataset file list sha256 `{inp['dataset_files_sha256']}`; archive (not verified here, the directory is "
          f"already unpacked) {URL}, sha256 `{ARCHIVE_SHA256}`.",
          f"- Clip lengths: {inp['length_16000']} of 16000 samples, {inp['length_shorter']} shorter (zero padded), "
          f"{inp['length_longer']} longer (cut).",
          f"- Frontend bundle manifest sha256 `{inp['frontend_manifest_sha256']}`, network `"
          f"{inp['network_manifest_sha256']}`, golden `{inp['golden_manifest_sha256']}`.", ""]
    L += ["## 1. Frontend against the golden captures", "",
          f"{fr['clips']} golden clips; every stage compared value by value.", "",
          "| Stage | Values compared | Differing |", "|---|---:|---:|"]
    L += [f"| {r['stage']} | {r['values']:,} | {r['differing']:,} |" for r in fr["stages"]]
    L += ["", "## 2. Isolated clips", "",
          f"Correct {iso['correct']:,} of {iso['clips']:,} ({pct(iso['correct'], iso['clips'])}); keywords "
          f"{iso['keywords']['correct']:,} of {iso['keywords']['clips']:,}, unknown {iso['unknown']['correct']:,} of "
          f"{iso['unknown']['clips']:,}, silence {iso['silence']['correct']:,} of {iso['silence']['clips']:,}. "
          f"Ties at the top int8 logit: {iso['ties_at_top_logit']} (the prediction is the first index); median "
          f"top-1 minus top-2 logit: {iso['median_top1_minus_top2']}.", "",
          "| Class | Clips | Correct | Recall |", "|---|---:|---:|---:|"]
    L += [f"| {r['class']} | {r['clips']:,} | {r['correct']:,} | "
          f"{'n/a' if r['recall'] is None else format(r['recall'], '.4f')} |" for r in iso["per_class"]]
    L += ["", "Confusion by category (rows true, columns predicted; full 12 x 12 in `isolated_confusion.csv`):", "",
          "| true \\ predicted | silence | unknown | keyword |", "|---|---:|---:|---:|"]
    L += [f"| {c} | " + " | ".join(f"{v:,}" for v in row) + " |" for c, row in zip(cats, iso["confusion_categories"])]
    L += ["", f"Silence clips predicted as a keyword {iso['silence_clips_predicted_keyword']}, unknown clips predicted "
          f"as a keyword {iso['unknown_clips_predicted_keyword']}; keyword clips predicted unknown "
          f"{iso['keyword_clips_predicted_unknown']}, silence {iso['keyword_clips_predicted_silence']}, as another "
          f"keyword {iso['keyword_clips_predicted_other_keyword']}.", "",
          "## 3. Spliced stream", "",
          f"{st['clips']:,} clips back to back in the permutation order, {st['decisions']:,} decisions (one per 10 ms "
          "hop). Window re-run: the exported 101-frame graph on the stream features at window start = 100 x clip + "
          "offset (zero padded in time at its edges). Stream execution: frame-level tensors over the whole stream, "
          "the classifier pool as a running 101-frame sum.", "",
          "### Aligned windows and offset +25", "",
          "| Offset (hops) | Windows | Isolated clip | Window re-run on the stream | Stream execution |",
          "|---:|---:|---:|---:|---:|"]
    L += [f"| {int(o):+d} | {a['windows']:,} | {a['isolated']:,} | {a['window_rerun']:,} | "
          f"{a['stream_execution']:,} |" for o, a in st["aligned"].items()]
    L += ["", "Correct predictions out of the windows of that row; the isolated column counts the same clips run "
          "alone (it does not depend on the offset).", "",
          "### Stream decision by offset of the window start from the clip start", "",
          "| Offset (hops) | Correct / decisions | Accuracy, all clips | Accuracy, keyword clips |",
          "|---:|---:|---:|---:|"]
    L += [f"| {r['offset']:+d} | {r['correct']:,} / {r['decisions']:,} | {r['accuracy_all']:.4f} | "
          f"{'n/a' if r['accuracy_keywords'] is None else format(r['accuracy_keywords'], '.4f')} |"
          for r in st["by_offset"]]
    pc = st["run_percentiles"]
    L += ["", "### Run of consecutive correct decisions per keyword clip", "",
          f"{st['keyword_clips']:,} keyword clips (not the first or last of the stream). The run is counted around "
          "the aligned decision, or around the nearest correct decision within +-50 hops if the aligned one is "
          f"wrong; {st['never_right_within_50']} clips are never right within +-50 hops (run 0). Percentiles 1 / 5 / "
          f"25 / 50 / 75 of the run, in hops: {pc['1']} / {pc['5']} / {pc['25']} / {pc['50']} / {pc['75']}. "
          "Counts per run length in `run_width_counts.csv`.", "",
          "A decision every H hops reaches a clip at every phase if the run is at least H hops:", "",
          "| H (hops) | Clips reached | Of | Fraction |", "|---:|---:|---:|---:|"]
    L += [f"| {r['interval_hops']} | {r['clips']:,} | {r['of']:,} | {r['fraction']:.4f} |" for r in st["reach"]]
    L += ["", "Non-keyword clips (decisions at window offsets -25 .. +25 around the aligned window):", "",
          "| Clip class | Clips | Decisions | Keyword on top | Clips with at least one |", "|---|---:|---:|---:|---:|"]
    L += [f"| {k} | {v['clips']:,} | {v['decisions']:,} | {v['decisions_keyword_on_top']:,} | "
          f"{v['clips_with_at_least_one']:,} |" for k, v in st["nonkeyword_clips"].items()]
    L += ["", "## What this does and does not show", "",
          "- Shown: the fixed-point frontend written from the bundle's manifest equals the golden captures at all "
          "eight stages on the golden clips; accuracy of the exported integer network on 1 s test clips, alone and "
          "spliced.",
          "- Not shown: behaviour on real continuous audio. The stream is isolated 1 s clips joined without gaps or "
          "silence between them, so a clip boundary is a hard splice and a window straddling two clips mixes them. "
          "The accuracy at an offset counts a decision as right if it names the label of the clip the offset is "
          "measured from (window start = 100 x clip + offset), even when the window lies mostly in a neighbour.",
          "- Stream execution changes only which frames each layer sees; it is the same integer arithmetic as the "
          "exported graph. It is not a hardware result and says nothing about latency or energy.", ""]
    (out / "stream_eval.md").write_text("\n".join(L))


# ---------------------------------------------------------------- main

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--frontend", type=Path, default=REF / "frontend")
    ap.add_argument("--network", type=Path, default=REF / "network")
    ap.add_argument("--golden", type=Path, default=REF / "golden20")
    ap.add_argument("--dataset", type=Path, default=ROOT / ".scratch/datasets/sc_test_v002")
    ap.add_argument("--out", type=Path, default=ROOT / "results/stream")
    ap.add_argument("--cache", type=Path, default=ROOT / ".scratch/stream_eval")
    ap.add_argument("--limit", type=int, default=None, help="first N clips of the permutation")
    ap.add_argument("--workers", type=int, default=2, help="1 or 2 (about 2 GB each)")
    a = ap.parse_args(argv)
    if a.workers not in (1, 2):
        ap.error("--workers must be 1 or 2")
    if a.limit is not None and a.limit < 3:
        ap.error("--limit must be at least 3")
    if not all((a.dataset / n).is_dir() for n in NAMES):
        print(f"dataset directory {a.dataset} is missing or lacks class folders; download {URL} "
              f"(sha256 {ARCHIVE_SHA256}), unpack it there, and run again", file=sys.stderr)
        return 2
    t_all = time.time()
    files = list_clips(a.dataset)
    order = np.random.default_rng(SEED).permutation(len(files))
    if a.limit is not None:
        order = order[:a.limit]
    n = len(order)
    ds_sha = sha_str(*[f"{p.parent.name}/{p.name}:{sha_file(p)}" for p, _ in files])
    man = {k: sha_file(getattr(a, k) / "manifest.json") for k in ("frontend", "network", "golden")}
    code = sha_str(*[sha_file(ROOT / "src/kwsnpu" / f) for f in ("bcresnet.py", "frontend.py", "streamexec.py")])
    cache = Cache(a.cache, sha_str(man["frontend"], man["network"], ds_sha, SEED, a.limit, code))

    fe = fl.load_frontend(a.frontend)
    bundle = bc.load_bundle(a.network)
    _, golden = fl.load_tensors(a.golden)
    pcm, labels, lengths = read_clips(files, order)
    stream = pcm.reshape(-1)
    _STATE.update(fe=fe, bundle=bundle, pcm=pcm, stream=stream)
    R = {"inputs": {"clips_total": len(files), "clips_used": int(n), "limit": a.limit, "seed": SEED,
                    "dataset_files_sha256": ds_sha, "archive_sha256_expected": ARCHIVE_SHA256, "archive_url": URL,
                    "frontend_manifest_sha256": man["frontend"], "network_manifest_sha256": man["network"],
                    "golden_manifest_sha256": man["golden"],
                    "length_16000": int((lengths == CLIP).sum()), "length_shorter": int((lengths < CLIP).sum()),
                    "length_longer": int((lengths > CLIP).sum())}}

    print("part 1: frontend vs golden", flush=True)
    R["frontend"] = part_frontend(fe, golden)

    print("part 2: isolated clips", flush=True)
    iso = cache.get("isolated", build=lambda: {"logits": np.concatenate(
        pmap("iso", ranges(n, 64), a.workers, "isolated"))})["logits"]
    R["isolated"] = part_isolated(labels, iso)
    iso_pred = iso.astype(np.int64).argmax(1)

    print("part 3: spliced stream", flush=True)
    nf = fl.stream_frame_count(len(stream), fe)
    feat = cache.get("stream_features", build=lambda: {"feat": np.concatenate(
        pmap("feat", ranges(nf, 5000), a.workers, "frontend"), axis=1)})["feat"]
    _STATE["feat"] = feat
    if feat.shape != (40, nf):
        raise ValueError("stream feature shape")

    def build_proj():
        if nf >= 800:      # chunking must not change the kept frames
            ok = np.array_equal(se.project_range(bundle, feat, 0, 600)[:, 150:450],
                                se.project_range(bundle, feat, 150, 450))
            if not ok:
                raise RuntimeError("chunking changes interior frames")
            print("  chunk invariance check ok", flush=True)
        return {"proj": np.concatenate(pmap("proj", ranges(nf, 2020), a.workers, "stream execution"), axis=1)}

    proj = cache.get("stream_projection", build=build_proj)["proj"]
    slog = cache.get("stream_logits", build=lambda: {"logits": se.logits_from_projection(bundle, proj)})["logits"]
    rerun = {}
    for off in OFFSETS_RERUN:
        starts = HOP_CLIP * np.arange(n) + off
        starts = starts[(starts >= 0) & (starts + bundle.input_shape[-1] <= nf)]
        lg = cache.get(f"window_rerun_{off}", build=lambda: {"logits": np.concatenate(
            pmap("win", [(starts[i:i + 64],) for i in range(0, len(starts), 64)], a.workers, f"window {off:+d}"))}
        )["logits"]
        rerun[off] = (starts, lg)
    R["stream"] = part_stream(labels, iso_pred, slog, rerun)

    cmd = "~/miniforge3/envs/py312/bin/python -B scripts/stream_eval.py" + (f" --limit {a.limit}" if a.limit else "")
    write_outputs(a.out, R, cmd)
    bad = sum(r["differing"] for r in R["frontend"]["stages"])
    print(f"wrote {a.out}; {time.time() - t_all:.0f} s")
    if bad:
        print(f"frontend differs from golden in {bad} values", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
