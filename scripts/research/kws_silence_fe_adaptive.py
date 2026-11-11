"""Exploratory background-relative gate; no NN execution or hardware changes.

Uses a known speech-free 2.4 s prefix, not a general online noise estimator.
R1 test sources have already been examined: repeated test here is exploratory.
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

ROOT=Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:sys.path.insert(0,str(ROOT))
from scripts.research.kws_silence_fe import extract,sha

GAINS=(1.,.25,.0625)
RMS=(8,32,128)
DELTAS=(0,2,4,8)
PREFIX=38400
SPEECH=16000
SUFFIX=9600
TOTAL=PREFIX+SPEECH+SUFFIX
CALIBRATION=217


def read_pcm(row):
    p=ROOT/row['local_path']
    if sha(p)!=row.get('copied_sha256',row.get('sha256')):raise ValueError('source changed')
    x,sr=sf.read(p,dtype='int16')
    if x.ndim!=1 or sr!=16000:raise ValueError('bad audio')
    return x


def gate(scores,floor,delta):
    """Prefix calibration active, then two-threshold/20-low-frame hysteresis."""
    on=floor+delta;off=on-1
    result=np.ones(len(scores),dtype=bool)
    active=True;low=0
    for i in range(CALIBRATION,len(scores)):
        if active:
            low=low+1 if scores[i]<off else 0
            if low>=20:active=False
        elif scores[i]>=on:
            active=True;low=0
        result[i]=active
    return result


def collect(manifest,split,out):
    count=2 if split=='valid' else 5
    selected=[]
    for label in range(1,12):
        selected.extend([r for r in manifest['speech'] if r['split']==split and r['label']==label][:count])
    noises=[(r,read_pcm(r)) for r in manifest['noise'] if r['split']==split]
    records=[];arrays={}
    for i,row in enumerate(selected):
        source=read_pcm(row)
        speech=np.zeros(SPEECH,np.int16);speech[:min(len(source),SPEECH)]=source[:SPEECH]
        dry=np.zeros(TOTAL,np.int16);dry[PREFIX:PREFIX+SPEECH]=speech
        dry_result=extract(dry)
        clean_rms=dry_result['scores']['pcm_rms']
        support=(clean_rms>3)&(clean_rms>clean_rms.max(initial=0)/20)
        centers=dry_result['center_sample'];available=dry_result['available_sample']
        pure_background=(available<=PREFIX)|((centers-256)>=PREFIX+SPEECH)
        post_calibration=np.arange(len(centers))>=CALIBRATION
        for nr,noise in noises:
            key=row['relative_path']+':'+Path(nr['local_path']).name
            offset=int(hashlib.sha256(key.encode()).hexdigest(),16)%(len(noise)-TOTAL+1)
            raw=noise[offset:offset+TOTAL].astype(np.float64)
            raw_rms=np.sqrt(np.mean(raw**2))
            for target in RMS:
                background=raw*(target/raw_rms)
                for gain in GAINS:
                    mixed=background.copy();mixed[PREFIX:PREFIX+SPEECH]+=speech.astype(np.float64)*gain
                    pcm=np.clip(np.rint(mixed),-32768,32767).astype(np.int16)
                    result=extract(pcm)
                    scores=result['scores']['a8_mean']
                    floor=float(np.quantile(scores[:CALIBRATION],.99))
                    identity=len(records)
                    arrays[f'score_{identity}']=scores
                    arrays[f'support_{identity}']=support
                    arrays[f'background_{identity}']=pure_background
                    candidates={}
                    for delta in DELTAS:
                        active=gate(scores,floor,delta)
                        support_count=int(support.sum())
                        bg=pure_background
                        bg_post=bg&post_calibration
                        candidates[str(delta)]=dict(
                            support_frames=support_count,retained_support_frames=int((active&support).sum()),
                            fully_unawakened=not bool(np.any(active&support)),
                            background_frames=int(bg.sum()),active_background_frames=int((active&bg).sum()),
                            post_calibration_background_frames=int(bg_post.sum()),
                            active_post_calibration_background_frames=int((active&bg_post).sum()),
                            active_total_frames=int(active.sum()),total_frames=len(active))
                    records.append(dict(id=identity,speech=row['local_path'],word=row['word'],label=row['label'],
                        speaker=row['speaker'],noise=nr['local_path'],noise_offset_samples=offset,
                        noise_target_rms=target,speech_gain=gain,noise_floor=floor,
                        pcm_sha256=result['input_pcm_sha256'],candidates=candidates))
        print(f'ADAPTIVE {split} {i+1}/{len(selected)}',flush=True)
    np.savez_compressed(out/f'{split}_frames.npz',**arrays)
    (out/f'{split}_records.json').write_text(json.dumps(records,indent=2)+'\n',encoding='utf-8')
    return records


def summary(records,delta):
    items=[x['candidates'][str(delta)] for x in records]
    total=lambda k:sum(x[k] for x in items)
    return dict(condition_streams=len(items),unawakened_streams=total('fully_unawakened'),
        utterance_awake_fraction=1-total('fully_unawakened')/len(items),
        support_retained_fraction=total('retained_support_frames')/total('support_frames'),
        background_active_fraction=total('active_background_frames')/total('background_frames'),
        post_calibration_background_active_fraction=total('active_post_calibration_background_frames')/total('post_calibration_background_frames'),
        nn_active_frame_proxy_fraction=total('active_total_frames')/total('total_frames'),
        support_frames=total('support_frames'),retained_support_frames=total('retained_support_frames'))


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--manifest',type=Path,default=ROOT/'build/silence_gate_r1_20261111/data/selection_r1/manifest.json')
    ap.add_argument('--output',type=Path,default=ROOT/'build/silence_gate_r1_20261111/fe_adaptive_r1')
    args=ap.parse_args();args.output.mkdir(parents=True,exist_ok=False)
    m=json.loads(args.manifest.read_text(encoding='utf-8'));start=time.perf_counter()
    valid=collect(m,'valid',args.output)
    val={str(d):summary(valid,d) for d in DELTAS}
    passing=[d for d in DELTAS if val[str(d)]['utterance_awake_fraction']>=.99]
    chosen=min(passing,key=lambda d:(val[str(d)]['post_calibration_background_active_fraction'],d)) if passing else 0
    frozen=dict(format='kws_silence_adaptive_freeze_v1',selected_delta=chosen,
        valid_wake_constraint_pass=bool(passing),fit_split='valid',
        rule='Among >=99% utterance-awake candidates, minimize post-calibration background-active fraction; otherwise delta0 conservative fallback',
        deltas=DELTAS,calibration_frames=CALIBRATION,floor_quantile=.99,off_below_on=1,low_frames_to_sleep=20,
        prefix_assumption='First 2.4 seconds speech-free, initial217frames forced active',
        exploration='Existing r1 test already examined; this repeat is exploratory, not a new blind test',
        source_manifest_sha256=sha(args.manifest),valid=val)
    freeze_path=args.output/'freeze.json';freeze_path.write_text(json.dumps(frozen,indent=2)+'\n',encoding='utf-8')
    print('FROZEN_ADAPTIVE '+json.dumps(dict(delta=chosen,passed=bool(passing))),flush=True)
    test=collect(m,'test',args.output)
    selected=summary(test,chosen)
    strata={}
    for gain in GAINS:
        for target in RMS:
            subset=[x for x in test if x['speech_gain']==gain and x['noise_target_rms']==target]
            strata[f'gain={gain},noise_rms={target}']=summary(subset,chosen)
    r=dict(format='kws_silence_adaptive_exploratory_v1',status='COMPLETE',
        elapsed_seconds=time.perf_counter()-start,selected_delta=chosen,valid_wake_constraint_pass=bool(passing),
        validation=val,test_selected=selected,test_by_condition=strata,
        script_sha256=sha(__file__),extractor_sha256=sha(ROOT/'scripts/research/kws_silence_fe.py'),
        source_manifest_sha256=sha(args.manifest),freeze_sha256=sha(freeze_path),
        limitations=[
            'Exploratory repeated test, not untouched holdout; a new source-disjoint dataset is required for confirmation.',
            'Assumes known speech-free 2.4s startup and a frozen per-stream noise-floor estimate; not a general online speech/noise detector.',
            'Energy support weak labels from original speech frame RMS, not human VAD ground truth.',
            'Condition streams reuse only22validation/55test source utterances and2noise recordings per split; counts are not independent samples.',
            'A8 mean thresholds detect background-relative activity; no proof of semantic human-vs-nonhuman discrimination.',
            'No NN executed. No keyword accuracy, SRAM energy, power or hardware benefit established.'])
    (args.output/'report.json').write_text(json.dumps(r,indent=2)+'\n',encoding='utf-8')
    print('COMPLETE '+str(args.output/'report.json'),flush=True)


if __name__=='__main__':main()
