"""Audit paired training and the silence augmentation boundary without audio reads."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import sys
ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from tools.kws_clean_dataset import file_sha
from tools.kws_silence_training import POLICY,SILENCE_SEED
from scripts.audit_kws_teacher_refinement import audit as audit_training
from scripts.train_kws_silence_diversity import CONTROL_SHA


def audit_events(events,reads,manifest):
    expected=[x for x in reads if x['split']=='train' and x['label']==0]
    sources=[n['sha256'] for n in manifest['noise_sources'] if n['split']=='train']
    if len(sources)!=2 or len(events)!=len(expected): raise ValueError('silence event count/source mismatch')
    zeros=hashlib.sha256(bytes(16000*2)).hexdigest()
    for e,r in zip(events,expected):
        if e['index']!=r['index'] or e['input_pcm_sha256']!=r['pcm_sha256']:
            raise ValueError('silence input/order mismatch')
        if not re.fullmatch('[0-9a-f]{64}',e['output_pcm_sha256']): raise ValueError('bad output digest')
        mode=e['mode']
        if mode=='original':
            if e['output_pcm_sha256']!=e['input_pcm_sha256']: raise ValueError('original mode changed PCM')
        elif mode=='zero':
            if e['output_pcm_sha256']!=zeros: raise ValueError('zero mode not zero')
        elif mode in ('train_crop','procedural'):
            if not 1e-4<=e['target_rms']<=0.1: raise ValueError('RMS policy violation')
            if mode=='train_crop':
                i=e['train_noise_index']
                if type(i) is not int or i not in (0,1) or e['train_noise_sha256']!=sources[i]:
                    raise ValueError('non-train noise source')
                if type(e['offset']) is not int or e['offset']<0: raise ValueError('invalid crop offset')
            elif not -1<=e['psd_exponent']<=2: raise ValueError('spectral policy violation')
        else: raise ValueError('unknown silence mode')
    return dict(Counter(e['mode'] for e in events))


def audit(run):
    core=audit_training(run)
    r=json.loads((run/'report.json').read_text(encoding='utf-8')); p=r['provenance']; control=Path(p['control_path'])
    if p['augmentation_policy']!=POLICY or p['control_report_sha256']!=CONTROL_SHA:
        raise ValueError('paired policy/control mismatch')
    if file_sha(control/'report.json')!=CONTROL_SHA: raise ValueError('control drift')
    if file_sha(run/'read_audit.json')!=file_sha(control/'read_audit.json'):
        raise ValueError('unmatched data order')
    a=torch.load(run/'last.pth',map_location='cpu',weights_only=True)
    b=torch.load(control/'last.pth',map_location='cpu',weights_only=True)
    if not torch.equal(a['rng_state'],b['rng_state']): raise ValueError('unmatched main RNG')
    initial=torch.load(run/'initial.pth',map_location='cpu',weights_only=True)
    if not torch.equal(initial['silence_rng_state'],torch.Generator().manual_seed(SILENCE_SEED).get_state()):
        raise ValueError('wrong private RNG seed')
    m=json.loads(Path(p['manifest_path']).read_text(encoding='utf-8'))
    reads=json.loads((run/'read_audit.json').read_text(encoding='utf-8'))
    events=json.loads((run/'silence_events.json').read_text(encoding='utf-8'))
    counts=audit_events(events,reads,m)
    if len(events)!=22056 or counts!=r['silence_mode_counts']: raise ValueError('silence totals mismatch')
    for i,entry in enumerate(r['history']):
        counted=dict(Counter(e['mode'] for e in events[i*1838:(i+1)*1838]))
        if counted!=entry['silence_mode_counts'] or set(counted)!={'original','train_crop','procedural','zero'}:
            raise ValueError('per-round mode coverage mismatch')
    return {**core,'paired_sample_ledger_exact':True,'paired_main_rng_exact':True,
            'silence_events':len(events),'silence_mode_counts':counts,'noise_sources_train_only':True,
            'audit_source_sha256':file_sha(Path(__file__))}


if __name__=='__main__':
    p=argparse.ArgumentParser(); p.add_argument('run',type=Path); args=p.parse_args()
    try: result=audit(args.run)
    except Exception as exc: result={'passed':False,'error':repr(exc)}
    with (args.run/'independent_audit.json').open('x',encoding='utf-8') as f: json.dump(result,f,indent=2)
    print(json.dumps(result,indent=2)); raise SystemExit(0 if result['passed'] else 1)
