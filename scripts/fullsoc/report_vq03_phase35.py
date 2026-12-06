"""Validate the four full-SoC runs and aggregate accepted SRAM bank operations."""
from collections import Counter
import csv
import hashlib
import json
from pathlib import Path
import re
import numpy as np

ROOT=Path(__file__).resolve().parents[2]
WORK=ROOT/'build/vq03_phase35'
DOC=ROOT/'docs/verification/vq03_phase35'
KEYS=('state_read8','state_write8','restore_write8','weight_read8','parameter_read128','lut_read8','load_weight8','load_parameter128')


def accepted(name):
    folder=WORK/'logs'/name
    report=json.loads((folder/'report.json').read_text())
    raw=(folder/'run.log').read_bytes();sha=hashlib.sha256(raw).hexdigest()
    assert report['passed'] and sha==report['artifact_sha256']['run.log']
    assert (report['irq_batch'],report['irq_timeout'],report['ring_slots'])==(10,1228800,32)
    assert report['execution_input_sha256']['firmware.srec']==json.loads((ROOT/'build/vq03_fullsoc2/r2_fw/live/firmware.json').read_text())['srec_sha256']
    text=raw.decode()
    sample_hash=hashlib.sha256((WORK/name/'fixture/pcm_fixture/pcm.mem').read_bytes()).hexdigest()
    assert report['fixture_sha256']['pcm_fixture/pcm.mem']==sample_hash
    return text, dict(log_sha256=sha, firmware=report['execution_input_sha256']['firmware.srec'],
                     pcm_mem_sha256=sample_hash,compile=report['compile_identity']['fingerprint'])


def evidence_for_cases():
    z=np.load(ROOT/'build/vq01_expanded_r5/holdout_220.npz')
    rows=json.loads((ROOT/'build/vq01_expanded_r5/data/holdout_manifest.json').read_text())['cases']
    reference=json.loads((DOC/'events.json').read_text());output={}
    for name,i in [('wrong',373),('missing',46)]:
        text,info=accepted(name);case=rows[i];n=int(z['lengths'][i])
        frames=np.flatnonzero(z['valid'][i,:n]).tolist()
        observed=[int(x) for x in re.findall(r'^# SCORE_FRAME (\d+)',text,re.M) if int(x)<n]
        assert observed==frames,(name,len(observed),len(frames))
        cmds=[(int(f),int(k),int(t)) for _,k,f,t in re.findall(r'^# SEG CMD (\d+) (\d+) (\d+) (\d+)',text,re.M) if int(f)<n]
        assert [[f,k] for f,k,_ in cmds]==reference[case['id']]
        samples=dict((int(k),int(t)) for k,t in re.findall(r'^# SEG SAMPLE (\d+) (\d+)',text,re.M))
        word_end=samples[round(case['b_active_end_seconds']*16000)]
        info.update(case=case['id'],expected_frames=len(frames),frame_mismatch=0,events=cmds,
                    target=case['b_source'],end_sample=round(case['b_active_end_seconds']*16000),
                    latency_ms=[(t-word_end)/1e9 for _,_,t in cmds],
                    pass_line=next(l for l in text.splitlines() if l.startswith('# VQ03_LIVE_PASS')))
        output[name]=info
    (DOC/'fullsoc_failures.json').write_text(json.dumps(output,indent=2)+'\n')


def totals_sum(row):
    return sum(row[:6])


def profile():
    rawdir=ROOT/'build/str220/fixture'
    feat=np.asarray([int(x,16) for x in (rawdir/'quiet_pcm_features.mem').read_text().split()],np.uint8).view(np.int8).reshape(-1,40)
    bands=[];sleep=False;tail=0
    for i,s in enumerate(feat.sum(1)):
        if i<217:bands.append('warmup')
        elif sleep and s < -2200 or not sleep and s < -2240 and tail==50:
            bands.append('sleep');sleep=True
        elif s < -2240:
            bands.append('tail');tail+=1
        else:
            bands.append('wake_compute' if sleep else 'active');sleep=False;tail=0
    assert [i for i,b in enumerate(bands) if b=='sleep']==list(range(267,283))
    records={};meta={};phases={};frame_rows=[]
    for name in ('on','off'):
        text,meta[name]=accepted(name)
        allrows=[tuple(map(int,m.split())) for m in re.findall(r'^# BANK (.*)$',text,re.M)]
        a=[x for x in allrows if x[0]<len(bands)]
        expected=[i for i,b in enumerate(bands) if name=='off' or b!='sleep']
        assert [x[0] for x in a]==expected
        data=np.zeros((len(bands),len(KEYS)),np.int64)
        for t,*col in a:data[t]=col
        records[name]=data;phases[name]={}
        for b in ('warmup','active','tail','sleep','wake_compute'):
            selected=data[np.array(bands)==b].sum(0)
            phases[name][b]=dict(zip(KEYS,map(int,selected)))
        for i,row in enumerate(data):
            frame_rows.append(dict(gate=name,source_frame=i,phase=bands[i],**dict(zip(KEYS,map(int,row)))))
    on,off=records['on'],records['off']
    assert meta['on']['pcm_mem_sha256']==meta['off']['pcm_mem_sha256']
    assert on[283,2]==9676 and on[:,2].sum()==9676 and not off[:,2].any()
    assert np.array_equal(on[:267],off[:267])
    sleep_cost=off[267:283]
    assert np.all(sleep_cost==sleep_cost[0])
    cost=sleep_cost[0];diff=on[283:].sum(0)-off[283:].sum(0)
    net=lambda a:dict(zip(KEYS,map(int,a)))
    summary=dict(measurements=meta,keys=KEYS,phase_frames=Counter(bands),phases=phases,
        total_on=net(on.sum(0)),total_off=net(off.sum(0)),saved=net(off.sum(0)-on.sum(0)),
        per_skipped_frame=net(cost),additional_wake_and_after=net(diff),
        first_positive_skips=1+int(totals_sum(diff)//totals_sum(cost)),
        first_positive_state_writes=1+int((diff[1]+diff[2])//(cost[1]+cost[2])))
    assert sum((off-on)[:,:6].sum(0))==16*totals_sum(cost)-totals_sum(diff)
    (DOC/'sram.json').write_text(json.dumps(summary,indent=2)+'\n')
    with (DOC/'sram_frames.csv').open('w',newline='') as f:
        w=csv.DictWriter(f,fieldnames=frame_rows[0].keys());w.writeheader();w.writerows(frame_rows)
    print('per skip',net(cost),'wake delta',net(diff),'positive at',summary['first_positive_skips'])

if __name__=='__main__':
    import sys
    if '--cases' in sys.argv:evidence_for_cases()
    else:profile()
