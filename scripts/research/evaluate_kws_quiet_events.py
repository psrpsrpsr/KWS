"""Select causal readout operating points on development, then apply one immutable lock."""
import argparse
from collections import Counter, defaultdict
import csv
import hashlib
import json
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research import kws_quiet_event_decoders as dec
from scripts.research import kws_quiet_event_scoring as sc


DATA = ROOT / "build/kws_quiet_r5_data_20261124"
REPLAY = ROOT / "build/kws_quiet_r5_eval_20261124"
FRESH = ROOT / "build/kws_quiet_event_fresh_20261129"
PROTOCOL = ROOT / "docs/verification/kws_quiet_events_r1_20261129/protocol.md"
MODELS = {
    "vq01": "c81c8decb9983364ef1d70c817dc068f4fe4d989061c252073ec94c8e5407cb7",
    "paired_s97_240": "2af8e6b3a68503c986d394ccd96b90ad9bed829e12905c9b4940a2ffe9789150",
    "unpaired_s97_240": "6d58614cf9654841a084230d9d14363d71b43699c6d5bd31baa2cf0407732b2b",
}
REFERENCE = {"immediate": 0, "three": 4, "sum": 4}
RCA = {6: 7, 7: 6}


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def dump(path, obj):
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2, allow_nan=False)+"\n", encoding="utf-8")


def write_csv(path, rows, empty_fields=()):
    fields = list(dict.fromkeys(k for row in rows for k in row)) or list(empty_fields)
    with path.open("w", newline="", encoding="utf-8-sig") as stream:
        writer = csv.DictWriter(stream, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)


def code_hashes():
    paths = (PROTOCOL, Path(__file__), Path(dec.__file__), Path(sc.__file__))
    return {str(p.relative_to(ROOT).as_posix()): digest(p) for p in paths}


def load_scores(split, name):
    if split == "fresh":
        manifest = FRESH / "data/holdout_manifest.json"
        folder = FRESH / "scores"
    else:
        manifest = DATA / ("dev_manifest.json" if split == "dev" else "holdout_manifest.json")
        folder = REPLAY / "dev" / name if split == "dev" else REPLAY / "blind"
    meta = read(manifest)
    rows = meta["cases"]
    rec = read(folder / "report.json")
    score = folder / (name+".npz")
    model = rec["models"][name]
    sha = digest(score)
    if (rec["status"] != "PASS" or model["identity"]["binding"]["image_sha256"] != MODELS[name]
            or model["scores_sha256"] != sha or rec["fold_manifest_sha256"] != digest(manifest)
            or rec["fold_sha256"] != meta["archive"]["sha256"]):
        raise ValueError(f"Changed data or model binding for {split}/{name}")
    if split != "fresh":
        archived = read(folder / (name+".json"))
        if [s["id"] for s in archived] != [r["id"] for r in rows]:
            raise ValueError("Archive session ordering mismatch")
    with np.load(score, allow_pickle=False) as archive:
        z = {k: archive[k] for k in ("logits","valid","lengths","times")}
    n, classes, frames = z["logits"].shape
    lengths = np.array([r["frames"] for r in rows])
    if (n != len(rows) or classes != 12 or z["logits"].dtype != np.int8 or
            z["valid"].shape != (n,frames) or z["valid"].dtype != bool or
            z["times"].shape != (frames,) or not np.array_equal(z["lengths"], lengths)
            or np.any(lengths > frames)):
        raise ValueError("Bad score shape or lengths")
    coords = hashlib.sha256(z["valid"].tobytes()+z["lengths"].tobytes()+z["times"].tobytes()).hexdigest()
    return rows, z, dict(score=sha, manifest=digest(manifest), image=MODELS[name],
                         fold=rec["fold_sha256"], coordinates=coords)


def within(row, budget):
    wrong_max = row["targets"] * (0.01 if budget == "primary" else 0.05)
    neg_max = (row["negative_seconds"] / 86400 if budget == "primary"
               else row["negative_sessions"] * 0.05)
    return max(0., row["first_wrong"]-wrong_max), max(0., row["negative_events"]-neg_max)


def rank(row, budget):
    wrong, neg = within(row, budget)
    p95 = row["latency_p95_ms"]
    return (int(neg>0)+int(wrong>0)+int(row["first_correct_ontime"]==0),
            neg, wrong, -row["first_correct_ontime"], row["negative_events"], row["first_wrong"],
            row["extra_target_events"], p95 if p95 is not None else float("inf"), row["margin"])


def qualified(row, budget):
    return not any(within(row, budget)) and row["first_correct_ontime"] > 0


def run_model(split, name, rules, details):
    rows, z, identity = load_scores(split, name)
    sessions = defaultdict(list)
    opposite, target_details = [], []
    for index, (row, n) in enumerate(zip(rows, z["lengths"], strict=True)):
        times = z["times"][:n]
        scores, valid = z["logits"][index,:,:n].T, z["valid"][index,:n]
        prepared = sc.prepare_session(row, times)
        for rule, events in dec.decode_many(scores, valid, rules, times).items():
            session = sc.score_prepared(prepared, events)
            sessions[rule].append(session)
            if not details:
                continue
            context = dict(split=split, model=name, family=rule.family, margin=rule.margin)
            for t in session["targets"]:
                target_details.append(dict(**context, id=row["id"], **t))
                if rule.family != "immediate" and RCA.get(t["label"], -1) == t["first_label"]:
                    detail = sc.opposite_diagnostic(row, t, times, scores, valid, events)
                    window = 3 if rule.family == "three" else rule.window
                    q = scores[t["first_frame"]-window+1:t["first_frame"]+1].astype(np.int32)
                    winner = t["first_label"]
                    rival = np.max(np.delete(q, winner, axis=1), axis=1)
                    sums = q.sum(axis=0)
                    detail["confirmation_lead"] = int(min(q[:,winner]-rival) if rule.family=="three"
                        else sums[winner]-max(np.delete(sums,winner)))
                    detail["confirmation_min_required"] = rule.margin*(rule.window if rule.family=="sum" else 1)
                    opposite.append(dict(**context, **detail))
    metrics = []
    for rule, observed in sessions.items():
        stat = sc.summarize(observed)
        stat["first_correct_then_wrong"] = sum(t["first_label"]==t["label"] and t["wrong_events"]>0
                                              for s in observed for t in s["targets"])
        stat["on_to_off"] = sum(t["label"]==7 and t["first_label"]==6 for s in observed for t in s["targets"])
        stat["off_to_on"] = sum(t["label"]==6 and t["first_label"]==7 for s in observed for t in s["targets"])
        if stat["targets"] != sum(stat[k] for k in ("first_correct_ontime","first_correct_late","first_wrong","no_event")):
            raise AssertionError("First-action counts do not partition all intended commands")
        metrics.append(dict(split=split, model=name, family=rule.family, margin=rule.margin, **stat))
    return metrics, opposite, target_details, identity


def develop(out):
    grid, ident, choices = [], {}, {}
    for model in MODELS:
        measures, _, _, ident[model] = run_model("dev", model, dec.candidate_rules(), False)
        grid.extend(measures)
    if len({r["coordinates"] for r in ident.values()}) != 1:
        raise ValueError("Development valid masks or timing differ")
    for budget in ("primary", "relaxed"):
        choices[budget] = []
        for model in MODELS:
            for family in dec.FAMILIES:
                selected = min((r for r in grid if r["model"]==model and r["family"]==family),
                               key=lambda r:rank(r,budget))
                choices[budget].append({**selected, "dev_qualified": qualified(selected,budget)})
    write_csv(out/"development_grid.csv",grid)
    lock = dict(code=code_hashes(), identities=ident, choices=choices, grid_sha256=digest(out/"development_grid.csv"))
    dump(out/"lock.json",lock)
    print("development lock",digest(out/"lock.json"),flush=True)


def compare_targets(rows, primary):
    base = {(r["model"],r["family"],r["margin"]) for r in primary}
    grouped = defaultdict(dict)
    for t in rows:
        combo = (t["model"], t["family"], t["margin"])
        if combo in base:
            grouped[combo][(t["id"],t["side"])] = (t["speaker"], int(t["status"]=="first_correct_ontime"))
    result = []
    for i,old in enumerate(sorted(grouped)):
        for new in sorted(grouped)[i+1:]:
            a,b = grouped[old],grouped[new]
            assert a.keys() == b.keys()
            speakers = defaultdict(lambda: [0,0])
            transitions = Counter()
            for key,(sp,old_hit) in a.items():
                assert sp == b[key][0]
                hit = b[key][1]
                transitions[old_hit,hit] += 1
                speakers[sp][0] += hit-old_hit
                speakers[sp][1] += 1
            values = np.array(list(speakers.values()))
            rng = np.random.default_rng(20261129)
            boot = values[rng.integers(len(values),size=(2000,len(values)))].sum(axis=1)
            lo,hi = np.percentile(100*boot[:,0]/boot[:,1], [2.5,97.5])
            result.append(dict(old="/".join(map(str,old)),new="/".join(map(str,new)),targets=len(a),
                gained=transitions[0,1],lost=transitions[1,0],delta_pp=100*(transitions[0,1]-transitions[1,0])/len(a),
                cluster_lower_pp=float(lo),cluster_upper_pp=float(hi)))
    return result


def evaluate(out, split):
    lock = read(out/"lock.json")
    if lock["code"] != code_hashes() or lock["grid_sha256"] != digest(out/"development_grid.csv"):
        raise ValueError("Protocol, code or development scores changed after lock")
    all_scores, all_opp, all_targets, ident = [], [], [], {}
    for model in MODELS:
        points = defaultdict(list)
        for budget, selections in lock["choices"].items():
            for r in selections:
                if r["model"] == model:
                    points[dec.Rule(r["family"],r["margin"])].append(budget)
        for fam,margin in REFERENCE.items():
            points[dec.Rule(fam,margin)].append("reference")
        metrics, diag, targets, ident[model] = run_model(split,model,tuple(points),True)
        for batch in (metrics,diag,targets):
            for r in batch:
                r["operating_points"] = "+".join(points[dec.Rule(r["family"],r["margin"])])
        for r in metrics:
            r["primary_empirical_pass"] = qualified(r,"primary")
            r["relaxed_empirical_pass"] = qualified(r,"relaxed")
        all_scores.extend(metrics)
        all_opp.extend(diag)
        all_targets.extend(targets)
    if len({r["coordinates"] for r in ident.values()}) != 1:
        raise ValueError("Holdout valid masks or timing differ")
    folder = out/split
    folder.mkdir(exist_ok=True)
    write_csv(folder/"metrics.csv",all_scores)
    write_csv(folder/"on_off_cases.csv",all_opp, ("split","model","family","id","side","signature"))
    write_csv(folder/"target_cases.csv",all_targets)
    write_csv(folder/"paired_changes.csv",compare_targets(all_targets,lock["choices"]["primary"]))
    dump(folder/"summary.json",dict(lock_sha256=digest(out/"lock.json"),inputs=ident,metrics=all_scores))
    print(split, "checked", len(all_scores), "distinct frozen points,",len(all_opp),"opposite records",flush=True)


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase",choices=("dev","historical","fresh"))
    parser.add_argument("--output",type=Path,default=ROOT/"build/kws_quiet_events_r1_20261129")
    args=parser.parse_args()
    args.output.mkdir(parents=True,exist_ok=True)
    if args.phase=="dev":
        develop(args.output)
    else:
        evaluate(args.output,args.phase)
