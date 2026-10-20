"""Independent validation-only refinement artifact and selection audit; no audio reads."""
import argparse
import json
from pathlib import Path
import sys
from types import SimpleNamespace

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from tools.kws_clean_dataset import file_sha
from tools.kws_clean_training import state_hash
from scripts.refine_kws_teacher import PARENT_SHA,ROUNDS,rate,checkpoint_steps,verify_reads


def tensor_hash(checkpoint):
    return state_hash(SimpleNamespace(state_dict=lambda:checkpoint['model_state_dict']))


def audit(run):
    r=json.loads((run/'report.json').read_text(encoding='utf-8'))
    if not r['passed'] or r['teacher_qualified'] or r['new_test_evaluation'] or r['test_audio_reads']!=0:
        raise ValueError('training/test gates failed')
    p=r['provenance']; parent=Path(p['parent_path'])
    if file_sha(parent/'report.json')!=PARENT_SHA or p['parent_report_sha256']!=PARENT_SHA:
        raise ValueError('parent report drift')
    if file_sha(parent/'best.pth')!=p['parent_best_sha256']: raise ValueError('parent checkpoint drift')
    old=json.loads((parent/'report.json').read_text(encoding='utf-8'))
    if r['baseline_valid']!=old['selected_valid']: raise ValueError('baseline mismatch')
    for path,h in p['source_sha256'].items():
        if file_sha(path)!=h: raise ValueError('source drift')
    for name,h in r['artifacts_sha256'].items():
        if file_sha(run/name)!=h: raise ValueError('artifact drift')
    if p['rounds']!=ROUNDS or p['schedule']!={str(i):rate(i) for i in range(1,13)}:
        raise ValueError('fixed schedule mismatch')
    if file_sha(p['manifest_path'])!=p['manifest_sha256']: raise ValueError('manifest drift')
    m=json.loads(Path(p['manifest_path']).read_text(encoding='utf-8'))
    logs=json.loads((run/'read_audit.json').read_text(encoding='utf-8'))
    verify_reads(logs,m['samples'],12)
    counts={s:sum(x['split']==s for x in logs) for s in ('train','valid','test')}
    if counts!=r['read_counts'] or counts!={'train':264672,'valid':49280,'test':0}:
        raise ValueError('read count mismatch')
    h=r['history']
    if [e['round'] for e in h]!=list(range(1,13)): raise ValueError('missing rounds')
    valid_counts=torch.tensor([sum(x['split']=='valid' and x['label']==i for x in m['samples']) for i in range(12)])
    for e in h:
        if e['learning_rate']!=rate(e['round']) or e['train']['steps']!=345 or e['train']['examples']!=22056:
            raise ValueError('epoch accounting mismatch')
        confusion=torch.tensor(e['valid']['confusion'])
        if confusion.shape!=(12,12) or not torch.equal(confusion.sum(1),valid_counts):
            raise ValueError('valid class count mismatch')
        if int(confusion.diag().sum())!=e['valid']['correct'] or e['valid']['samples']!=3080:
            raise ValueError('valid score mismatch')
    candidates=[{'round':0,'valid':r['baseline_valid']}]+h
    chosen=max(candidates,key=lambda e:e['valid']['correct'])
    if chosen['round']!=r['best_round'] or chosen['valid']!=r['selected_valid']:
        raise ValueError('validation selection mismatch')
    if r['improved']!=(chosen['valid']['correct']>r['baseline_valid']['correct']):
        raise ValueError('improvement flag mismatch')
    for name,key in (('initial','initial_state_sha256'),('best','selected_state_sha256'),('last','final_state_sha256')):
        c=torch.load(run/(name+'.pth'),map_location='cpu',weights_only=True)
        if tensor_hash(c)!=r[key]: raise ValueError('checkpoint tensor mismatch')
        if c['epoch']!=9+c['round']: raise ValueError('branch epoch mismatch')
        checkpoint_steps(c,(9+c['round'])*345)
        if name=='initial' and (c['round']!=0 or r[key]!=old['selected_state_sha256']):
            raise ValueError('initial state provenance mismatch')
        if name=='best' and (c['round']!=chosen['round'] or c['valid_metrics']!=chosen['valid']):
            raise ValueError('best checkpoint mismatch')
        if name=='last' and c['round']!=12: raise ValueError('incomplete training')
    if r['new_optimizer_steps']!=4140 or r['branch_optimizer_steps']!=7245:
        raise ValueError('branch steps mismatch')
    logits=torch.load(run/'selected_valid_logits.pth',map_location='cpu',weights_only=True)
    if logits.shape!=(3080,12) or not torch.isfinite(logits).all(): raise ValueError('bad saved logits')
    labels=torch.tensor([x['label'] for x in m['samples'] if x['split']=='valid'])
    confusion=torch.bincount(labels*12+logits.argmax(1),minlength=144).reshape(12,12)
    if not torch.equal(confusion,torch.tensor(r['selected_valid']['confusion'])):
        raise ValueError('independent saved prediction recount mismatch')
    return {'passed':True,'report_sha256':file_sha(run/'report.json'),
        'best_round':r['best_round'],'valid_correct':int(confusion.diag().sum()),'valid_samples':3080,
        'valid_accuracy_percent':100*int(confusion.diag().sum())/3080,'improved':r['improved'],
        'read_counts':counts,'no_audio_read_or_inference_rerun':True,'test_not_evaluated':True,
        'audit_source_sha256':file_sha(Path(__file__))}


if __name__=='__main__':
    p=argparse.ArgumentParser(); p.add_argument('run',type=Path); args=p.parse_args()
    try: result=audit(args.run)
    except Exception as exc: result={'passed':False,'error':repr(exc)}
    with (args.run/'independent_audit.json').open('x',encoding='utf-8') as f:
        json.dump(result,f,indent=2)
    print(json.dumps(result,indent=2)); raise SystemExit(0 if result['passed'] else 1)
