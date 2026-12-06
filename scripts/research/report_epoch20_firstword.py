"""Lock the development winner before comparing exported models on fresh recordings."""
import sys
from concurrent.futures import ThreadPoolExecutor
import subprocess
from pathlib import Path

import numpy as np
import torch

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from scripts.research.epoch20_firstword import DOC, OUT, r


def sources(directory):
    rows = r.ev.read(directory / "holdout_manifest.json")["cases"]
    return {(row[side + "_pcm_sha256"], row[side + "_speaker"])
            for row in rows for side in ("a", "b") if row.get(side + "_source")}


def score(item):
    name, folder = item
    r.OUT, r.DOC = OUT, DOC
    torch.set_num_threads(1)
    if not (DOC / f"blind_{name}.json").exists():
        r.assess(folder, "blind", name)


def main():
    names = [f"e{i:02}" for i in range(1, 21)]
    dev = {name: r.ev.read(DOC / f"balanced_{name}.json") for name in names}
    best = min(names, key=lambda n: (-dev[n]["first_correct_ontime"], dev[n]["latency_p95_ms"], n))
    lock = {"epoch": best, "binding": dev[best]["image"]}
    if (DOC / "lock.json").exists():
        assert r.ev.read(DOC / "lock.json") == lock
    r.ev.dump(DOC / "lock.json", lock)
    fresh = sources(OUT / "blind")
    training = r.ev.read(r.DOC / "training_sources.json")
    prior = sources(r.OUT / "balanced") | {(v["pcm"], v["speaker"]) for v in training}
    for field in (0, 1):
        assert {v[field] for v in fresh}.isdisjoint(v[field] for v in prior)
    assert {v[0] for v in fresh}.isdisjoint(v[0] for v in sources(r.OUT / "blind"))
    models = {"60": r.r5.PARENT, "220": r.PARENT, "B300": r.OUT / "B300/candidate",
              best: OUT / best / "candidate"}
    def score_in_process(item):
        name, folder = item
        subprocess.run([sys.executable, "-B", __file__, "score", name, str(folder)], check=True)
    with ThreadPoolExecutor(max_workers=2) as workers:
        list(workers.map(score_in_process, models.items()))
    data = {}
    cases = {}
    for name in models:
        path = DOC / f"blind_{name}.json"
        data[name] = r.ev.read(path)
        cases[name] = {v["source"]: v for v in r.ev.read(DOC / f"blind_{name}_cases.json")}
    lines = ["# 二十个 epoch 的按时首次认对率", "",
             "首次提交正确且不迟于词尾后 1 秒计成功。开发集固定为 200 条命令，逐轮使用量化导出模型与整数确认器。", "",
             "|Epoch|训练平均损失|首次认对|正确率|首报错词|无报|正确命令词尾 P95 ms|",
             "|---:|---:|---:|---:|---:|---:|---:|"]
    for name, result in dev.items():
        loss = r.ev.read(OUT / name / "candidate/candidate.json")["provenance"]["loss"]
        hits = result["first_correct_ontime"]
        lines.append(f"|{name[1:]}|{loss:.4f}|{hits}|{hits/result['targets']:.1%}|"
                     f"{result['first_wrong']}|{result['no_event']}|{result['latency_p95_ms']:.1f}|")
    lines.extend(["", f"开发集锁定 {best}。以下各模型评估同一批新录音。", "",
                  "|模型|按时首次认对|正确率|首报错词|无报|词表外触发|正确命令词尾 P95 ms|",
                  "|---|---:|---:|---:|---:|---:|---:|"])
    for name, result in data.items():
        hits = result["first_correct_ontime"]
        lines.append(f"|{name}|{hits}/{result['targets']}|{hits/result['targets']:.1%}|"
                     f"{result['first_wrong']}|{result['no_event']}|{result['oov_with_event']}/"
                     f"{result['oov_utterances']}|{result['latency_p95_ms']:.1f}|")
    for name in ("220", "60", "B300"):
        old, new = cases[name], cases[best]
        assert old.keys() == new.keys()
        changes = np.array([int(new[k]["status"] == "first_correct_ontime")
                            - int(old[k]["status"] == "first_correct_ontime") for k in old])
        speakers = np.array([row["speaker"] for row in old.values()])
        ids, inverse = np.unique(speakers, return_inverse=True)
        counts = np.bincount(inverse)
        differences = np.bincount(inverse, weights=changes)
        samples = np.random.default_rng(6301).integers(len(ids), size=(5000, len(ids)))
        ci = np.percentile(100 * differences[samples].sum(1) / counts[samples].sum(1), [2.5, 97.5])
        lines.append(f"\n相对 {name}，候选挽回 {sum(changes>0)} 条，损失 {sum(changes<0)} 条。"
                     f"按说话人配对重采样的净变化 95% 区间为 [{ci[0]:.2f}, {ci[1]:.2f}] 个百分点。")
    (DOC / "README.md").write_text("\n".join(lines) + "\n", encoding="utf8")


if __name__ == "__main__":
    if sys.argv[1:2] == ["score"]:
        score((sys.argv[2], Path(sys.argv[3])))
    else:
        main()
