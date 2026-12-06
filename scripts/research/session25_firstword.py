"""25-epoch comparison of cropped and continuous training with the deployed gate."""
import argparse
from pathlib import Path
import sys
import shutil
import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research import epoch20_firstword as old
from scripts.research.firstword_r6 import ev, f, fixed_mask, tr
r = old.r
OUT = ROOT / "build/firstword_session25"
DOC = ROOT / "docs/verification/firstword_session25"


def prepare():
    rows = ev.read(r.DOC / "training_sources.json")
    inventory = {v["relative_path"]: v for v in ev.read(f.CACHE / "inventory.json")["rows"]}
    rng = np.random.default_rng(r.SEED)
    full, masks, ends, onsets = [], [], [], []
    for i, row in enumerate(rows):
        clip = f.data.clip_second(f.data.checked_pcm(r.OUT / "training_sources", inventory[row["source"]]))
        activity = f.data.activity(clip)
        level = (512, 1024, 1536)[i % 3]
        # Preserve the central waveform/noise draws of the cropped experiment.
        central = np.pad(clip.astype(float) * level / max(activity["rms"], 1), (8000, 11200))
        if i % 3:
            central += rng.normal(0, level / 10 ** ((24 if i % 3 == 1 else 36) / 20), len(central))
        pcm = np.pad(central, (40000, 8000))
        x = f.data.extract(np.clip(np.rint(pcm), -32768, 32767).astype(np.int16))["features"]
        full.append(x)
        masks.append(fixed_mask(x.sum(0, dtype=np.int16), -2200, -2240))
        support = np.flatnonzero(activity["support"])
        onsets.append(300 + int(support[0]))
        ends.append(301 + int(support[-1]))
    np.savez_compressed(OUT / "sessions.npz", x=full, active=masks, onset=onsets, end=ends)


def forward_sessions(model, x, masks):
    batch, _, width = x.shape
    scores = torch.zeros(batch, 12, width, dtype=torch.float64)
    valid = torch.zeros(batch, width, dtype=torch.bool)
    for restore in (False, True):
        runs = [(i, a, b) for i, m in enumerate(masks) for a, b in tr.active_runs(m)
                if (a > 0) == restore and (restore or b-a > 100)]
        if not runs:
            continue
        size = max(b-a for _, a, b in runs)
        segments = np.zeros((len(runs), 40, size), dtype=np.int8)
        for j, (i, a, b) in enumerate(runs):
            segments[j, :, :b-a] = x[i, :, a:b]
        q = model(torch.from_numpy(segments), restore=restore)
        for j, (i, a, b) in enumerate(runs):
            start = a if restore else a+100
            scores[i, :, start:b] = q[j, :, :b-start]
            valid[i, start:b] = True
    return scores, valid


def session_loss(model, x, masks, labels, onset, end):
    q, valid = forward_sessions(model, x, masks)
    raw = q.transpose(1, 2)
    mean = raw.unfold(1, 10, 1).mean(-1)
    def probs(z, margin):
        top, idx = z.topk(2, dim=-1)
        other = torch.where(torch.arange(12) == idx[:, :, :1], top[:, :, 1:2], top[:, :, :1])
        return torch.softmax(z/3, dim=-1) * torch.sigmoid((z-other-margin+.5)/2)
    can = valid.unfold(1,10,1).all(-1)
    cue = probs(raw[:, :mean.shape[1]], 3)[:, :, 2:].sum(-1) * can
    commits = probs(mean, 6)[:, :, 2:]
    wanted = commits.gather(2, (labels-2).clamp_min(0)[:,None,None].expand(-1, mean.shape[1], 1)).squeeze(-1)
    pos = torch.arange(mean.shape[1]) + 9
    wanted = wanted * (pos >= onset[:,None]) * (pos < end[:,None]+100)
    accept = commits.sum(-1)
    # Columns with no valid start have identity transitions; maintain real frame spacing.
    starts, accepts, wins = cue.unbind(1), accept.unbind(1), wanted.unbind(1)
    available = torch.ones(len(labels), dtype=q.dtype)
    success = torch.zeros_like(available)
    failed = [torch.zeros_like(available)] * 10
    for t, p in enumerate(starts):
        available = available + failed[t%10]
        start = available * p
        success = success + start*wins[t]
        failed[t%10] = start*(1-accepts[t])
        available = available-start
    last = torch.where(can & (pos < end[:,None]), pos-9, -1).amax(1)
    use = last>=0
    ce = F.cross_entropy(mean[use,last[use]]/10, labels[use]) if use.any() else q.sum()*0
    return -success[labels>=2].clamp_min(1e-8).log().mean() + .25*ce


def train(arm):
    folder = OUT / arm
    folder.mkdir(exist_ok=True)
    rows = ev.read(r.DOC / "training_sources.json")
    lab = np.array([v["label"] for v in rows])
    torch.manual_seed(6301)
    torch.set_num_threads(3)
    rng = np.random.default_rng(6301)
    model = r.network()
    opt = torch.optim.Adam([dict(params=[p for p in model.parameters() if p.requires_grad and p is not model.quiet_delta], lr=.0008), dict(params=[model.quiet_delta], lr=.006)])
    resume = folder / "resume.pt"
    if arm=="crop" and not resume.exists():
        shutil.copyfile(old.OUT / "resume.pt", resume)
    first = 1
    if resume.exists():
        ck = torch.load(resume, weights_only=False)
        model.load_state_dict(ck["model"]); opt.load_state_dict(ck["opt"])
        rng.bit_generator.state = ck["rng"]; first = ck["epoch"]+1
        # A stopped evaluator can leave a complete checkpoint without its dev result.
        original = r.DOC
        try:
            r.DOC = DOC
            for i in range(21 if arm=="crop" else 1, first):
                name = f"{arm}{i:02}"
                if not (DOC/f"balanced_{name}.json").exists():
                    r.assess(folder/f"e{i:02}"/"candidate","balanced",name)
        finally:
            r.DOC = original
    arrays = np.load(OUT/"sessions.npz" if arm=="full" else r.OUT/"training.npz")
    x = arrays["x"]
    if arm=="full":
        mask, onset, end = (arrays[k] for k in ("active","onset","end"))
        if first==1:
            ref = r.engine(r.PARENT)
            with torch.no_grad():
                actual,valid = forward_sessions(model,x[:6],mask[:6])
            for i in range(6):
                expected = ref.evaluate(x[i],mask[i],strategy="template",template_feature=model.quiet_template_codes())
                assert np.array_equal(valid[i].numpy(),expected["valid"])
                assert np.array_equal(actual[i].numpy(),expected["logits"])
    else:
        onset,end,length = (np.array([v[k] for v in rows]) for k in ("onset","end","length"))
    for epoch in range(first,26):
        total = 0.
        for ids in np.array_split(rng.permutation(np.flatnonzero(lab>=2)),100):
            ix = np.r_[ids,rng.choice(np.flatnonzero(lab==1),3,replace=False)]
            labels = torch.from_numpy(lab[ix])
            if arm=="full":
                loss = session_loss(model,x[ix],mask[ix],labels,torch.tensor(onset[ix]),torch.tensor(end[ix]))
            else:
                q = model(torch.from_numpy(x[ix]),restore=True)
                last = np.clip(end[ix]-10,0,length[ix]-10)
                loss = old.objective(q,labels,torch.tensor(length[ix]),torch.tensor(onset[ix])) + .25*F.cross_entropy(q.unfold(2,10,1).mean(-1)[torch.arange(len(ix)),:,last]/10,labels)
            loss = loss+.003*model.quiet_delta.square().mean()
            opt.zero_grad(set_to_none=True);loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(),5,error_if_nonfinite=True)
            opt.step(); total+=float(loss.detach())
        dest = folder / f"e{epoch:02}"
        dest.mkdir(exist_ok=True)
        np.savez(dest/"overrides.npz", **model.tensor_overrides())
        np.save(dest/"quiet.npy",model.quiet_template_codes())
        r.export_candidate(dest/"overrides.npz",dest/"candidate",baseline_dir=r.prev.BASE,quiet_feature_path=dest/"quiet.npy",provenance=dict(parent=r.SHA,epoch=epoch,arm=arm,loss=total/100))
        tmp = folder/"resume.tmp"
        torch.save(dict(epoch=epoch,model=model.state_dict(),opt=opt.state_dict(),rng=rng.bit_generator.state),tmp)
        tmp.replace(resume)
        print(arm,epoch,total/100,flush=True)
        original = r.DOC
        r.DOC = DOC
        r.assess(dest/"candidate","balanced",f"{arm}{epoch:02}")
        r.DOC = original


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("action",choices=["prepare","full","crop"])
    action=parser.parse_args().action
    OUT.mkdir(exist_ok=True); DOC.mkdir(exist_ok=True)
    if action=="prepare": prepare()
    else: train(action)
