"""Unknown-word negative streams using the already frozen research policy.

Software-only exploratory supplement: no threshold/event-rule tuning, training,
production-model changes, or hardware evaluation. No new blind-test claim.
"""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import sys
import time
import numpy as np
import torch

ROOT=Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:sys.path.insert(0,str(ROOT))
from scripts.research.kws_silence_experiment import DATA,RATE,dump,events,gate,pcm,sha
from scripts.research.kws_silence_fe import extract
from tools.kws_silence_stream import SilenceStreamEvaluator

STRATEGIES=('baseline','freeze','reset','template')


def aggregate(rows):
    answer={}
    for split in ('valid','test','all'):
        selected=[x for x in rows if split=='all' or x['split']==split]
        if not selected:continue
        answer[split]={}
        for strategy in STRATEGIES:
            stat=[x['strategies'][strategy] for x in selected]
            total=sum(x['frames'] for x in selected)
            updates=sum(s['processed_frames'] for s in stat)
            restores=sum(s['template_restores'] for s in stat)
            baseline_false=[x['strategies']['baseline']['false_keyword_events']>0 for x in selected]
            false=[s['false_keyword_events']>0 for s in stat]
            answer[split][strategy]=dict(utterances=len(selected),
                utterances_with_false_keyword_event=sum(false),
                false_keyword_events=sum(s['false_keyword_events'] for s in stat),
                baseline_clean_became_false=sum(not a and b for a,b in zip(baseline_false,false)),
                baseline_false_became_clean=sum(a and not b for a,b in zip(baseline_false,false)),
                total_frames=total,processed_frames=updates,
                real_nn_update_reduction_percent=100*(1-updates/total),
                template_restores=restores,naive_template_prefill_frames=217*restores,
                naive_prefill_inclusive_reduction_percent=100*(1-(updates+217*restores)/total))
    return answer


def run(args):
    out=args.output;out.mkdir(parents=True,exist_ok=False);(out/'traces').mkdir()
    torch.set_num_threads(2)
    config=json.loads(args.config.read_text(encoding='utf-8'))
    manifest=json.loads(DATA.read_text(encoding='utf-8'))
    selected=[r for r in manifest['speech'] if r['label']==1 and r['split'] in ('valid','test')]
    if len(selected)!=40:raise ValueError('Expected all selected10valid/30test unknown clips')
    engine=SilenceStreamEvaluator()
    zero=extract(np.zeros(1600,np.int16))['features'][:,0]
    sources=[Path(__file__),ROOT/'scripts/research/kws_silence_experiment.py',
             ROOT/'scripts/research/kws_silence_fe.py',ROOT/'tools/kws_silence_stream.py']
    hashes={p.relative_to(ROOT).as_posix():sha(p) for p in sources}
    freeze=dict(format='kws_unknown_fixed_policy_freeze_v1',config=config,
        config_sha256=sha(args.config),data_manifest_sha256=sha(DATA),source_sha256=hashes,
        binding=engine.binding,protocol='2.4s zero lead +1s raw unknown PCM zero-padded/truncated +1.2s zero tail',
        event_rule=dict(margin=config['margin'],stable_frames=3,per_label_refractory_seconds=.5,
                        count_window_seconds=[2.4,3.9]),
        software_only=True,no_threshold_tuning=True,
        evaluation_scope='Exploratory supplementary unknown-word check; not a fresh blind test or product FAR acceptance')
    dump(out/'freeze.json',freeze)
    rows=[];started=time.monotonic()
    for i,row in enumerate(selected):
        if sha(ROOT/row['local_path'])!=row['copied_sha256']:raise ValueError('source SHA drift')
        original=pcm(row);speech=np.zeros(RATE,np.int16)
        speech[:min(len(original),RATE)]=original[:RATE]
        if hashlib.sha256(speech.astype('<i2').tobytes()).hexdigest()!=row['pcm_sha256']:
            raise ValueError('one-second PCM identity drift')
        wave=np.concatenate((np.zeros(38400,np.int16),speech,np.zeros(19200,np.int16)))
        fe=extract(wave);times=fe['available_sample']/RATE
        active=gate(fe['scores'][config['score']],config['threshold'],config['off_delta'],config['hold_frames'])
        results={'baseline':engine.evaluate(fe['features'])}
        for strategy in STRATEGIES[1:]:
            results[strategy]=engine.evaluate(fe['features'],active,strategy=strategy,template_feature=zero)
        stats={};arrays=dict(pcm=wave,features=fe['features'],times=times,fe_active=active,
                            nominal_center_sample=fe['center_sample'],available_sample=fe['available_sample'])
        for score,value in fe['scores'].items():arrays['score_'+score]=value
        for strategy,result in results.items():
            all_events=events(result,times,margin=config['margin'],stable=3,refractory=.5)
            target=[(t,k) for t,k in all_events if 2.4<=t<=3.9]
            stats[strategy]=dict(false_keyword_events=len(target),event_list=target,
                all_stream_event_list=all_events,processed_frames=result['processed_frames'],
                valid_outputs=int(result['valid'].sum()),template_restores=result['template_restores'])
            arrays[strategy+'_logits']=result['logits']
            arrays[strategy+'_valid']=result['valid']
            arrays[strategy+'_active']=result['active']
            arrays[strategy+'_startup']=result['startup']
        cid=f'{row["split"]}_{i:03d}_{row["word"]}'
        trace=out/'traces'/f'{cid}.npz';np.savez_compressed(trace,**arrays)
        case=dict(id=cid,split=row['split'],word=row['word'],expected_label=1,speaker=row['speaker'],
            source=row['local_path'],source_sha256=row['copied_sha256'],source_raw_pcm_sha256=row['raw_pcm_sha256'],
            pcm_sha256=fe['input_pcm_sha256'],feature_sha256=hashlib.sha256(fe['features'].tobytes()).hexdigest(),
            fe_manifest_sha256=fe['fe_manifest_sha256'],seconds=len(wave)/RATE,frames=len(times),
            active_fraction=float(active.mean()),strategies=stats,
            trace=trace.relative_to(ROOT).as_posix(),trace_sha256=sha(trace))
        dump(trace.with_suffix('.json'),case);rows.append(case)
        with (out/'cases.jsonl').open('a',encoding='utf-8') as f:f.write(json.dumps(case,ensure_ascii=False)+'\n')
        print(cid,'active',round(float(active.mean()),4),'false_events',
              {k:v['false_keyword_events'] for k,v in stats.items()},flush=True)
    if any(sha(ROOT/p)!=h for p,h in hashes.items()):raise ValueError('source changed during evaluation')
    report=dict(format='kws_unknown_fixed_policy_negative_v1',status='COMPLETE',freeze=freeze,
        elapsed_seconds=time.monotonic()-started,summary=aggregate(rows),
        limitations=[
            'Only10validation/30test unknown utterances, all under zero background; not natural continuous speech or far-field coverage.',
            'Known keywords absent by corpus word label; no new human phonetic annotation.',
            'Research events use the existing fixed margin4/stability3/refractory.5 policy, not an accepted product detector.',
            'Counts cover clip start through0.5s after its end, not long-duration FAR.',
            'Already selected experiment sources reused; supplementary exploratory check, not an untouched blind test.',
            'NN real updates exclude template prefill. Ideal template restore hardware cost is unmeasured; naive217-frame prefill proxy reported.',
            'No training, production-model/RTL changes, SRAM energy or physical power measurements.'])
    dump(out/'report.json',report);print(json.dumps(report['summary'],indent=2),flush=True)


if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--config',type=Path,default=ROOT/'build/silence_gate_r1_20261111/gate_config_r1.json')
    ap.add_argument('--output',type=Path,default=ROOT/'build/silence_gate_r1_20261111/unknown_r1')
    run(ap.parse_args())
