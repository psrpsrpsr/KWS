"""Lock one checkpoint per arm, then evaluate on unused Google Speech Commands recordings."""
import argparse
from collections import Counter, defaultdict
from pathlib import Path
import sys
import numpy as np
import torch
sys.path.insert(0,str(Path(__file__).resolve().parents[2]))
from scripts.research.session25_firstword import OUT,DOC,old,r,ev,f,ROOT


def data():
    blocked, forbid, _ = f.r5.old_sources()
    inventory = f.r5.inventory(f.ARCHIVE,f.CACHE,blocked,forbid)
    lookup = {v["relative_path"]:v for v in inventory["rows"]}
    prior = [(f.R5DATA,s) for s in ("train","dev","holdout")]
    prior.extend((directory,"holdout") for directory in (
        f.OUTPUT/"data",r.sw.OUT/"data",r.old.OUT/"data",r.prev.OUT/"data",r.r3.OUT/"data",
        r.r4.OUT/"data",r.r5.OUT/"data",r.OUT/"balanced",r.OUT/"blind",old.OUT/"blind"))
    for directory,split in prior:
        for row in ev.read(directory/f"{split}_manifest.json")["cases"]:
            for side in ("a","b"):
                if row.get(side+"_source"):
                    forbid.update(f.source_ids(lookup[row[side+"_source"]]))
                    if split in ("train","dev") or directory==r.OUT/"balanced":
                        blocked.add(row[side+"_speaker"])
    for directory in (r.DOC,r.r5.DOC):
        for row in ev.read(directory/"training_sources.json"):
            blocked.add(row["speaker"])
            forbid.add(row["pcm"])
    seen=set(forbid); groups=defaultdict(list)
    for row in sorted(lookup.values(),key=lambda v:f.data.hashed_order("session25",v["relative_path"])):
        if "speaker_id" in row and row["speaker_id"] not in blocked and seen.isdisjoint(f.source_ids(row)):
            seen.update(f.source_ids(row));groups[row["source_word"]].append(row)
    words = list(f.r5.WORDS)
    count = min(100,min(len(groups[w]) for w in words))
    assert count >= 2
    selected = [row for w in words for row in groups[w][:count]]
    rng=np.random.default_rng(2512);rng.shuffle(selected)
    neg=[row for w in f.r5.OOV for row in groups[w]]
    rng.shuffle(neg)
    pairs=[]
    for row in selected:
        if len(neg)>80:
            pairs.append(("keywords",neg.pop(),row))
        else:
            pairs.append(("keywords",None,row))
    remaining=[b for _,a,b in pairs if a is None]
    pairs=[p for p in pairs if p[1] is not None]
    if len(remaining)%2:
        assert neg
        pairs.append(("keywords",neg.pop(),remaining.pop()))
    pairs.extend(("keywords",a,b) for a,b in zip(remaining[::2],remaining[1::2]))
    pairs.extend(("unknown",neg.pop(),neg.pop()) for _ in range(min(130,len(neg)//2)))
    pairs.extend([("background_only",None,None)]*20)
    rng.shuffle(pairs)
    plan=[("holdout",f"s25-{i:04d}",k,a,b,f.r5.GAPS[(i+i//10)%5],f.r5.SNRS[(i+i//7)%5]) for i,(k,a,b) in enumerate(pairs)]
    chosen=[row for _,a,b in pairs for row in (a,b) if row]
    assert len({v["pcm_sha256"] for v in chosen})==len(chosen)
    folder=OUT/"blind_sources"; f.r5.materialize(f.ARCHIVE,folder,{v["relative_path"] for v in chosen})
    noise=f.seeded_noise(folder);lookup[noise["relative_path"]]=noise
    args=argparse.Namespace(output=OUT/"blind",seed="session25",index=f.data.INDEX,clean=f.data.CLEAN,r1=f.data.R1,r2=f.data.R2)
    f.data.write_dataset(args,folder,lookup,forbid,set(),plan,{"holdout":dict(Counter(k for k,_,_ in pairs))},{"holdout":(f.NOISE,)},f.r5.GAPS,f.r5.SNRS,protocol_updates={"source":f.r5.URL,"seed":"session25"},annotate_activity=True,label_frames=f.frame_labels,post_clip_seconds=1.05)
    ev.dump(DOC/"dataset.json",dict(per_word=count,speakers=len({v["speaker_id"] for v in chosen}),sessions=len(plan),recordings=len(chosen)))


def dev(arm,i):
    if arm=="crop" and i<=20:
        return ev.read(old.DOC/f"balanced_e{i:02}.json")
    return ev.read(DOC/f"balanced_{arm}{i:02}.json")


def report():
    best={arm:min(range(1,26),key=lambda i:(-dev(arm,i)["first_correct_ontime"],dev(arm,i)["latency_p95_ms"],i)) for arm in ("full","crop")}
    ev.dump(DOC/"lock.json",best)
    models={"220":r.PARENT,"60":r.r5.PARENT}
    for arm,i in best.items():
        base=old.OUT if arm=="crop" and i<=20 else OUT/arm
        models[arm]=base/f"e{i:02}"/"candidate"
    r.DOC,r.OUT=DOC,OUT
    torch.set_num_threads(1)
    for name,folder in models.items():
        if not (DOC/f"blind_{name}.json").exists():
            r.assess(folder,"blind",name)
    lines=["# 连续会话与裁剪训练的 25 轮对照","","|Epoch|连续会话按时首次认对 / 200|裁剪按时首次认对 / 200|","|---:|---:|---:|"]
    for i in range(1,26):
        hits=[dev(arm,i)["first_correct_ontime"] for arm in ("full","crop")]
        lines.append(f"|{i}|{hits[0]}（{hits[0]/200:.1%}）|{hits[1]}（{hits[1]/200:.1%}）|")
    lines+=["",f"开发集选中连续第 {best['full']} 轮、裁剪第 {best['crop']} 轮。","","|模型|独立集首次认对|首报错词|无报|词表外触发|词尾 P95 ms|","|---|---:|---:|---:|---:|---:|"]
    for k in models:
        z=ev.read(DOC/f"blind_{k}.json")
        oov=f"{z['oov_with_event']}/{z['oov_utterances']}" if z["oov_utterances"] else "无样本"
        lines.append(f"|{k}|{z['first_correct_ontime']}/{z['targets']}|{z['first_wrong']}|{z['no_event']}|{oov}|{z['latency_p95_ms']:.1f}|")
    def cases(k):
        return {w["source"]:w for w in ev.read(DOC/f"blind_{k}_cases.json")}
    new=cases("full")
    for k in ("220","crop","60"):
        prior=cases(k);assert prior.keys()==new.keys()
        d=np.array([int(new[s]["status"]=="first_correct_ontime")-int(prior[s]["status"]=="first_correct_ontime") for s in new])
        _,ids=np.unique([w["speaker"] for w in new.values()],return_inverse=True)
        n=np.bincount(ids);sums=np.bincount(ids,weights=d)
        samples=np.random.default_rng(25).integers(len(n),size=(5000,len(n)))
        lo,hi=np.percentile(100*sums[samples].sum(1)/n[samples].sum(1),[2.5,97.5])
        lines.append(f"\n相对 {k}，连续会话挽回 {sum(d>0)} 条，损失 {sum(d<0)} 条。说话人配对 95% 差值区间 [{lo:.2f}, {hi:.2f}] 个百分点。")
    crop=cases("crop")
    base=cases("220")
    lines.extend(["","|目标词|样本|220 步首次认对|裁剪首次认对|连续首次认对|","|---|---:|---:|---:|---:|"])
    for word in f.r5.WORDS:
        keys=[s for s in new if s.split("/")[0]==word]
        counts=[sum(v[s]["status"]=="first_correct_ontime" for s in keys) for v in (base,crop,new)]
        lines.append(f"|{word}|{len(keys)}|{counts[0]}|{counts[1]}|{counts[2]}|")
    lines.extend(["","旧验证集的 1,006 条词表外录音用作补充回归，对应整段含词表外录音时发生关键词上报的数量。"])
    r.OUT=old.OUT
    for k,folder in models.items():
        if k in ("220","60"):
            z=ev.read(old.DOC/f"blind_{k}.json")
        else:
            if not (DOC/f"blind_prior_{k}.json").exists():
                r.assess(folder,"blind",f"prior_{k}")
            z=ev.read(DOC/f"blind_prior_{k}.json")
        lines.append(f"\n{k}：{z['oov_with_event']}/{z['oov_utterances']}，目标命令首次认对 {z['first_correct_ontime']}/{z['targets']}。")
    (DOC/"README.md").write_text("\n".join(lines)+"\n",encoding="utf8")

if __name__=="__main__":
    {"data":data,"report":report}[sys.argv[1]]()
