"""Score the frozen C decoder with actual batch boundaries modeled on the R2 CPU clock."""
from collections import Counter, defaultdict
import csv
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import numpy as np

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research.verify_kws_220_firmware import verify
from scripts.fullsoc.measure_vq03_cpu import read_trace

DOC=ROOT/'docs/verification/vq03_phase35'
WORDS=['silence','unknown','down','go','left','no','off','on','right','stop','up','yes']
STATUS=('correct','wrong','late','absent')

def schedule(pubs,timeout=.1):
    ends=[]; sizes=[]; i=0
    while i<len(pubs):
        expiry=pubs[i]+timeout
        j=min(i+10,np.searchsorted(pubs,expiry,side='right'),len(pubs))
        ends.append(float(pubs[j-1] if j-i==10 else expiry))
        sizes.append(int(j-i));i=j
    return ends,sizes

def calibration():
    folder=ROOT/'build/vq03_fullsoc2/r2_live'
    raw=(folder/'run.log').read_bytes()
    assert hashlib.sha256(raw).hexdigest()==json.loads((folder/'report.json').read_text())['artifact_sha256']['run.log']
    log=raw.decode();trace=read_trace(log)
    samp=dict(trace['SAMPLE']);step=(samp[55360]-samp[160])/(55200*1e12);zero=samp[160]*1e-12-160*step
    frames=json.loads((ROOT/'docs/verification/vq03_fullsoc_cpu_r2/reference.json').read_text())['windows']
    pubs=np.array([x[1]*1e-12-zero for x in trace['PUB'][:len(frames)]])
    offset=pubs-(224+160*np.array(frames))*step
    base=float(np.median(offset));wake=float(offset[frames.index(283)])
    # Use R2 IRQ-to-record timings at the corresponding position within a batch.
    irq=np.array(trace['IRQ'])[:,0]*1e-12;times=defaultdict(list)
    for sid,stamp in re.findall(r'CPU_RECORD (\d+) t=(\d+)ns',log):
        t=int(stamp)*1e-9;g=np.searchsorted(irq,t)-1
        if g>=0:times[g].append(t-irq[g])
    cpu=[float(np.median([v[k] for v in times.values() if len(v)>k])) for k in range(10)]
    # A committed keyword takes longer than an ordinary record. Measure the
    # additional commit cost at its actual position within each R2 IRQ batch.
    extras=[]
    for _,_,frame,stamp in trace['CMD']:
        pub=trace['PUB'][frames.index(frame)][0]
        g=np.searchsorted(irq,stamp*1e-12)-1
        slot=pub-sum(len(times[k]) for k in range(g))
        extras.append(stamp*1e-12-irq[g]-cpu[slot])
    return step,base,wake,cpu,float(np.median(extras))

def main(blind=False):
    base=ROOT/'build/vq01_expanded_r5'
    prior=json.loads((base/'data/holdout_manifest.json').read_text())['cases']
    rows=json.loads((ROOT/'build/firstword_r6/blind/holdout_manifest.json').read_text())['cases'] if blind else prior
    doc=DOC/'blind' if blind else DOC
    assets=json.loads((ROOT/'releases/kws-220-cpu-r1-20261203/assets_manifest.json').read_text())['files']
    gold=next(x['sha256'] for x in assets if 'holdout_220.npz' in x['path'])
    scores_path=base/'holdout_220.npz'
    if blind:
        scores_path=ROOT/'build/vq03_phase35/blind_scores.npz'
        gold=hashlib.sha256(scores_path.read_bytes()).hexdigest()
        def recordings(records):
            return {r[s+'_pcm_sha256'] for r in records for s in 'ab' if r.get(s+'_pcm_sha256')}
        assert recordings(rows).isdisjoint(recordings(prior))
    else:
        assert hashlib.sha256(scores_path.read_bytes()).hexdigest()==gold
    training=json.loads((ROOT/'docs/verification/vq01_expanded_r5/training_sources.json').read_text())
    assert not {t['speaker'] for t in training} & {r[s+'_speaker'] for r in rows for s in 'ab' if r.get(s+'_speaker')}
    assert not {t['pcm'] for t in training} & {r[s+'_pcm_sha256'] for r in rows for s in 'ab' if r.get(s+'_pcm_sha256')}
    step,base_offset,wake,cpu,commit=calibration()
    z=np.load(scores_path); cases=[];batches=[];reported=[];sources=[]
    scores,valid,wall=z['scores'],z['valid'],z['times']
    for i,n in enumerate(z['lengths']):
        s=scores[i,:n];v=valid[i,:n];t=wall[:n]
        frames=np.flatnonzero(v)
        pubs=t[frames]*16000*step+base_offset
        # Use the measured restoration overhead on the first record after a sleep.
        if len(frames)>1:pubs[1:]+=np.where(np.diff(frames)>1,wake-base_offset,0.)
        irq,sizes=schedule(pubs,1228800*81.38e-9)
        reported.append(dict(zip(frames,[q+d for q,k in zip(irq,sizes) for d in cpu[:k]])))
        cases.append((s,v));batches.append(sizes);sources.append(t)
    exe=ROOT/'build/vq03_phase35'/('command_blind.exe' if blind else 'command.exe')
    subprocess.run(['gcc','-std=c99','-O2','-DKWS_MODEL_VQ03','-Isw/include','tests/firmware/kws_command_replay.c',
                    'sw/kws_stream_host.c','sw/kws_soc_driver.c','-o',str(exe)],cwd=ROOT,check=True)
    check,actual=verify(cases,exe,batches);events=defaultdict(list)
    for i,frame,label in actual:events[i].append((frame,label))
    detail=[];oov_total=oov_false=0
    for i,r in enumerate(rows):
        ends=r['pcm_samples']/16000
        utterances=sorted((r[s+'_active_start_seconds'],s) for s in 'ab' if r.get(s+'_source'))
        for j,(onset,s) in enumerate(utterances):
            end=r[s+'_active_end_seconds'];label=r[s+'_label']
            limit=utterances[j+1][0] if j+1<len(utterances) else ends
            hits=[(frame,l) for frame,l in events[i] if onset-1e-9<=sources[i][frame]<limit-1e-9]
            if label==1:
                oov_total+=1;oov_false+=bool(hits);continue
            if label<2:continue
            if limit+1e-9 < end+1.0:
                raise ValueError(f"truncated one-second observation: {r['id']} {s}")
            frame,pred=hits[0] if hits else (None,None)
            latency=(reported[i][frame]+commit-end*16000*step)*1000 if hits else None
            status='absent' if not hits else 'wrong' if pred!=label else 'late' if latency>1000 else 'correct'
            detail.append(dict(id=r['id'],side=s,word=WORDS[label],speaker=r[s+'_speaker'],source=r[s+'_source'],
                pcm=r[s+'_pcm_sha256'],status=status,first=None if pred is None else WORDS[pred],frame=frame,
                latency_ms=latency,events=len(hits),snr_db=r['target_snr_db'],gap=r['gap_seconds']))
    totals=Counter(x['status'] for x in detail);by_word={w:dict(Counter(x['status'] for x in detail if x['word']==w)) for w in WORDS[2:]}
    clusters=defaultdict(lambda:np.zeros(2,int))
    for x in detail:clusters[x['speaker']]+=[1,x['status']=='correct']
    matrix=np.stack(list(clusters.values()));rng=np.random.default_rng(3503)
    sums=matrix[rng.integers(len(matrix),size=(10000,len(matrix)))].sum(axis=1)
    lats=[x['latency_ms'] for x in detail if x['status']=='correct']
    result=dict(score_sha256=gold,sessions=len(rows),targets=len(detail),distinct_targets=len(set(x['pcm'] for x in detail)),
       speakers=len(clusters),counts={k:totals[k] for k in STATUS},by_word=by_word,observed_pct=100*totals['correct']/len(detail),
       speaker_bootstrap95=np.percentile(100*sums[:,1]/sums[:,0],[2.5,97.5]).tolist(),
       latency_ms=np.percentile(lats,[50,95,100]).tolist(),target_multiple=sum(x['events']>1 for x in detail),
       oov_segments=oov_total,oov_with_keyword=oov_false,C=check,
       calibration=dict(sample_period_s=step,score_after_frame_s=base_offset,first_after_sleep_s=wake,cpu_drain_s=cpu,event_commit_correction_s=commit))
    doc.mkdir(exist_ok=True,parents=True)
    (doc/'metrics.json').write_text(json.dumps(result,indent=2)+'\n')
    with (doc/'targets.csv').open('w',newline='',encoding='utf8') as f:
        w=csv.DictWriter(f,fieldnames=detail[0].keys());w.writeheader();w.writerows(detail)
    (doc/'events.json').write_text(json.dumps({r['id']:events[i] for i,r in enumerate(rows)},separators=(',',':')))
    print(json.dumps(result,ensure_ascii=False))

if __name__=='__main__':main('--blind' in sys.argv[1:])
