"""Independent full-epoch accounting audit; never evaluates test audio."""
import argparse
from collections import Counter
from datetime import datetime
import json
import math
from pathlib import Path
import sys

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from tools.kws_clean_dataset import file_sha


def audit_checkpoints(directory,r):
    import torch
    from types import SimpleNamespace
    from tools.kws_clean_training import state_hash
    last=torch.load(directory/'last.pth',map_location='cpu',weights_only=True)
    best=torch.load(directory/'best.pth',map_location='cpu',weights_only=True)
    for ckpt,key in ((last,'final_state_sha256'),(best,'best_state_sha256')):
        actual=state_hash(SimpleNamespace(state_dict=lambda:ckpt['model_state_dict']))
        if actual!=r[key]: raise ValueError('checkpoint tensor state hash mismatch')
        if ckpt['provenance']!=r['provenance']: raise ValueError('checkpoint provenance mismatch')
    if last['epoch']!=r['provenance']['epochs']: raise ValueError('last checkpoint epoch mismatch')
    expected_best=max(r['history'],key=lambda h:h['valid']['correct'])
    if best['epoch']!=expected_best['epoch'] or best['valid_metrics']!=expected_best['valid']:
        raise ValueError('validation-only best selection mismatch')
    steps=[int(v['step']) for v in last['optimizer_state_dict']['state'].values()]
    if not steps or any(s!=r['optimizer_steps'] for s in steps):
        raise ValueError('optimizer saved step mismatch')
    return {'last_and_best_tensor_hashes_match':True,'optimizer_parameter_states':len(steps),
            'saved_step_per_parameter':steps[0],'best_epoch':best['epoch']}


def audit(directory):
    r=json.loads((directory/'report.json').read_text(encoding='utf-8'))
    if not r['passed'] or r['mode']!='train' or r['model_qualified']:
        raise ValueError('expected successful unqualified full training run')
    p=r['provenance']; path=Path(p['manifest_path'])
    if file_sha(path)!=p['manifest_sha256']: raise ValueError('manifest drift')
    m=json.loads(path.read_text(encoding='utf-8'))
    rows={s:[x for x in m['samples'] if x['split']==s] for s in ('train','valid')}
    for source,h in p['source_sha256'].items():
        if file_sha(source)!=h: raise ValueError('source drift')
    for name,h in r['artifacts_sha256'].items():
        if file_sha(directory/name)!=h: raise ValueError('artifact drift')
    if p['initialization']!='random_from_scratch' or p['parent_checkpoint_sha256'] is not None or p['legacy_weights_loaded']:
        raise ValueError('legacy initialization')
    logs=json.loads((directory/'read_audit.json').read_text(encoding='utf-8'))
    for item in logs:
        if item['split'] not in rows: raise ValueError('test audio accessed')
        row=rows[item['split']][item['index']]
        if item['pcm_sha256']!=row['pcm_sha256'] or item['label']!=row['label']:
            raise ValueError('read identity mismatch')
        if item['augment']!=(p['augmentation'] and item['split']=='train'):
            raise ValueError('augmentation boundary mismatch')
    epochs=p['epochs']; batch=p['batch_size']; nt=len(rows['train']); nv=len(rows['valid'])
    cursor=0
    def consume(split,n):
        nonlocal cursor
        chunk=logs[cursor:cursor+n]; cursor+=n
        if len(chunk)!=n or any(x['split']!=split for x in chunk): raise ValueError('read phase/order mismatch')
        if sorted(x['index'] for x in chunk)!=list(range(n)): raise ValueError('missing/duplicate epoch sample')
    summaries=[]
    for i,h in enumerate(r['history']):
        consume('train',nt); consume('valid',nv)
        if h['epoch']!=i+1 or h['train']['examples']!=nt or h['train']['steps']!=math.ceil(nt/batch):
            raise ValueError('training epoch accounting')
        losses=h['train']['batch_losses']
        if len(losses)!=math.ceil(nt/batch) or not all(math.isfinite(v) for v in losses):
            raise ValueError('loss history incomplete')
        v=h['valid']; c=v['confusion']
        label_counts=Counter(x['label'] for x in rows['valid'])
        if len(c)!=12 or any(len(row)!=12 for row in c): raise ValueError('confusion shape')
        if any(sum(row)!=label_counts[k] for k,row in enumerate(c)): raise ValueError('confusion counts')
        if v['samples']!=nv or sum(c[k][k] for k in range(12))!=v['correct']: raise ValueError('accuracy accounting')
        summaries.append({'epoch':i+1,'valid_correct':v['correct'],'valid_samples':nv,
            'valid_accuracy_percent':100*v['correct']/nv,'valid_loss':v['loss'],
            'per_class_recall_percent':{str(k):100*c[k][k]/sum(c[k]) for k in range(12)},
            'train_mean_batch_loss':sum(losses)/len(losses),'gradient_abs_max':h['train']['gradient_abs_max']})
    if len(summaries)!=epochs: raise ValueError('missing epoch')
    # checkpoint reload, repeat replay, and deploy migration each consume full valid.
    for _ in range(3): consume('valid',nv)
    if cursor!=len(logs) or r['audio_reads']!={'train':epochs*nt,'valid':(epochs+3)*nv,'test':0}:
        raise ValueError('unexpected leftover reads')
    if r['optimizer_steps']!=epochs*math.ceil(nt/batch) or not r['checkpoint_replay_exact']:
        raise ValueError('optimizer/checkpoint gate')
    return {'passed':True,'run_report_sha256':file_sha(directory/'report.json'),
        'manifest_sha256':p['manifest_sha256'],'epochs':epochs,'train_samples_per_epoch':nt,
        'valid_samples_per_evaluation':nv,'optimizer_steps':r['optimizer_steps'],
        'read_counts':r['audio_reads'],'exactly_once_each_training_epoch':True,
        'complete_valid_each_evaluation':True,'summaries':summaries,
        'elapsed_seconds':r['elapsed_seconds'],'migration_max_abs_error':r['migration_max_abs_error'],
        'teacher_qualified':False,'note':'full-data pilot, not converged teacher or independent test accuracy'}


if __name__=='__main__':
    p=argparse.ArgumentParser(); p.add_argument('run',type=Path); args=p.parse_args()
    out=ROOT/'build'/('kws-teacher-pilot-audit-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(parents=True,exist_ok=False)
    try:
        result=audit(args.run)
        raw=json.loads((args.run/'report.json').read_text(encoding='utf-8'))
        result['checkpoint_audit']=audit_checkpoints(args.run,raw)
    except Exception as exc: result={'passed':False,'error':repr(exc)}
    result['audit_script_sha256']=file_sha(Path(__file__))
    (out/'report.json').write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    print(out); print(json.dumps(result,indent=2))
    raise SystemExit(0 if result['passed'] else 1)
