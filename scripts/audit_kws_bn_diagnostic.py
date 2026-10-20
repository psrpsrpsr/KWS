"""Independently verify BN-only state changes and saved validation predictions."""
import argparse
import json
from pathlib import Path
import sys
from types import SimpleNamespace

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from tools.kws_clean_dataset import file_sha
from tools.kws_clean_training import state_hash


def audit(out):
    r=json.loads((out/'report.json').read_text(encoding='utf-8'))
    if not r['passed'] or r['new_test_evaluation'] or r['test_audio_reads'] or r['teacher_qualified']:
        raise ValueError('diagnostic gates failed')
    p=r['provenance']; parent=Path(p['parent_run'])
    if file_sha(parent/'report.json')!=p['parent_report_sha256'] or file_sha(parent/'last.pth')!=p['parent_checkpoint_sha256']:
        raise ValueError('parent changed')
    pr=json.loads((parent/'report.json').read_text(encoding='utf-8'))
    if r['raw_last_valid']!=pr['history'][-1]['valid'] or r['retained_best_valid']!=pr['selected_valid']:
        raise ValueError('comparison baseline mismatch')
    for path,h in p['source_sha256'].items():
        if file_sha(path)!=h: raise ValueError('source drift')
    for name,h in r['artifacts_sha256'].items():
        if file_sha(out/name)!=h: raise ValueError('artifact drift')
    before=torch.load(parent/'last.pth',map_location='cpu',weights_only=True)['model_state_dict']
    candidate=torch.load(out/'candidate.pth',map_location='cpu',weights_only=True); after=candidate['model_state_dict']
    if before.keys()!=after.keys(): raise ValueError('topology changed')
    changed=[k for k in before if not torch.equal(before[k],after[k])]
    allowed={k for k in before if k.endswith(('.running_mean','.running_var','.num_batches_tracked'))}
    if not set(changed)<=allowed or sorted(changed)!=sorted(r['calibration']['changed_keys']):
        raise ValueError('non-BN mutation or incorrect change list')
    for state,key in ((before,'initial_state_sha256'),(after,'calibrated_state_sha256')):
        if state_hash(SimpleNamespace(state_dict=lambda:state))!=r[key]: raise ValueError('state hash mismatch')
    counters=[v for k,v in after.items() if k.endswith('.num_batches_tracked')]
    if len(counters)!=r['calibration']['bn_layers'] or any(int(v)!=345 for v in counters):
        raise ValueError('incomplete BN pass')
    if file_sha(p['manifest_path'])!=p['manifest_sha256']: raise ValueError('manifest drift')
    m=json.loads(Path(p['manifest_path']).read_text(encoding='utf-8'))
    rows={s:[v for v in m['samples'] if v['split']==s] for s in ('train','valid')}
    logs=json.loads((out/'read_audit.json').read_text(encoding='utf-8')); cursor=0
    for split in ('valid','train','valid','valid','valid'):
        count=len(rows[split]); chunk=logs[cursor:cursor+count]; cursor+=count
        if len(chunk)!=count or sorted(x['index'] for x in chunk)!=list(range(count)):
            raise ValueError('missing or duplicate read')
        for x in chunk:
            original=rows[split][x['index']]
            if x['split']!=split or x['augment'] or x['label']!=original['label'] or x['pcm_sha256']!=original['pcm_sha256']:
                raise ValueError('read identity/boundary mismatch')
    if cursor!=len(logs) or r['read_counts']!={'train':22056,'valid':12320,'test':0}:
        raise ValueError('unexpected reads')
    logits=torch.load(out/'valid_logits.pth',map_location='cpu',weights_only=True)
    if logits.shape!=(3080,12) or not torch.isfinite(logits).all(): raise ValueError('bad logits')
    labels=torch.tensor([x['label'] for x in rows['valid']])
    confusion=torch.bincount(labels*12+logits.argmax(1),minlength=144).reshape(12,12)
    if not torch.equal(confusion,torch.tensor(r['calibrated_valid']['confusion'])):
        raise ValueError('saved prediction recount mismatch')
    correct=int(confusion.diag().sum())
    if correct!=r['calibrated_valid']['correct'] or candidate['valid_metrics']!=r['calibrated_valid']:
        raise ValueError('score mismatch')
    if r['improved_over_raw']!=(correct>r['raw_last_valid']['correct']) or r['improved_over_retained_best']!=(correct>r['retained_best_valid']['correct']):
        raise ValueError('improvement flag mismatch')
    return {'passed':True,'report_sha256':file_sha(out/'report.json'),'valid_correct':correct,'valid_samples':3080,
            'valid_accuracy_percent':100*correct/3080,'only_bn_buffers_changed':True,
            'bn_layers':len(counters),'test_not_evaluated':True,'no_audio_read_or_inference_rerun':True,
            'audit_source_sha256':file_sha(Path(__file__))}


if __name__=='__main__':
    p=argparse.ArgumentParser(); p.add_argument('output',type=Path); args=p.parse_args()
    try: result=audit(args.output)
    except Exception as exc: result={'passed':False,'error':repr(exc)}
    with (args.output/'independent_audit.json').open('x',encoding='utf-8') as f: json.dump(result,f,indent=2)
    print(json.dumps(result,indent=2)); raise SystemExit(0 if result['passed'] else 1)
