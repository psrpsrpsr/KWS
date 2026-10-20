"""Freeze a valid-selected clean teacher, then evaluate held-out test exactly once per run."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import sys
import traceback

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import numpy as np
import torch
from tools.kws_clean_dataset import file_sha,ManifestDataset,LABELS
from tools.kws_clean_training import state_hash
from tools.kws_teacher_evaluation import summarize,verify_read_phases
from scripts.continue_kws_teacher import load_parent,learning_rate


def verify_training(run,expected_sha):
    if file_sha(run/'report.json')!=expected_sha: raise ValueError('training report pin mismatch')
    r=json.loads((run/'report.json').read_text(encoding='utf-8'))
    if not r['passed'] or r['test_audio_reads']!=0 or not r['checkpoint_replay_exact']:
        raise ValueError('training gates failed')
    p=r['provenance']
    if (p['start_epoch'],p['end_epoch'])!=(3,20): raise ValueError('unexpected schedule')
    parent,_=load_parent(Path(p['parent_path']),p['parent_report_sha256'])
    if parent['provenance']['torch']!=str(torch.__version__): raise ValueError('PyTorch environment changed')
    if file_sha(Path(p['parent_path'])/'last.pth')!=p['parent_last_sha256']: raise ValueError('parent checkpoint drift')
    for path,h in p['source_sha256'].items():
        if file_sha(path)!=h: raise ValueError('training source drift')
    for name,h in r['artifacts_sha256'].items():
        if file_sha(run/name)!=h: raise ValueError('training artifact drift')
    if file_sha(p['manifest_path'])!=p['manifest_sha256']: raise ValueError('manifest drift')
    m=json.loads(Path(p['manifest_path']).read_text(encoding='utf-8'))
    logs=json.loads((run/'read_audit.json').read_text(encoding='utf-8'))
    counts=verify_read_phases(logs,m['samples'],18)
    if counts.get('test',0)!=0 or r['read_counts']!={**counts,'test':0}: raise ValueError('read count mismatch')
    h=r['history']
    if [e['epoch'] for e in h]!=list(range(3,21)): raise ValueError('missing epochs')
    expected_train=sum(row['split']=='train' for row in m['samples'])
    for entry in h:
        if entry['learning_rate']!=learning_rate(entry['epoch']): raise ValueError('schedule mismatch')
        if entry['train']['examples']!=expected_train or entry['train']['steps']!=(expected_train+63)//64:
            raise ValueError('epoch count mismatch')
    combined=parent['history']+h
    chosen=max(combined,key=lambda x:x['valid']['correct'])
    best=torch.load(run/'best.pth',map_location='cpu',weights_only=True)
    if best['epoch']!=chosen['epoch'] or best['valid_metrics']!=chosen['valid'] or r['selected_valid']!=chosen['valid']:
        raise ValueError('validation-only selection mismatch')
    last=torch.load(run/'last.pth',map_location='cpu',weights_only=True)
    from types import SimpleNamespace
    if state_hash(SimpleNamespace(state_dict=lambda:last['model_state_dict']))!=r['final_state_sha256']:
        raise ValueError('last state mismatch')
    if state_hash(SimpleNamespace(state_dict=lambda:best['model_state_dict']))!=r['selected_state_sha256']:
        raise ValueError('best state mismatch')
    steps=[int(v['step']) for v in last['optimizer_state_dict']['state'].values()]
    if not steps or any(s!=r['cumulative_optimizer_steps'] for s in steps) or r['cumulative_optimizer_steps']!=6900:
        raise ValueError('optimizer step mismatch')
    return r,m,best


def main():
    p=argparse.ArgumentParser(); p.add_argument('--run',type=Path,required=True)
    p.add_argument('--report-sha256',required=True)
    p.add_argument('--training-root',type=Path,default=Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main'))
    args=p.parse_args(); run=args.run.resolve()
    out=ROOT/'build'/('kws-teacher-holdout-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(parents=True,exist_ok=False); print('OUTPUT='+str(out),flush=True)
    result={'passed':False,'model_kind':'FP32 teacher + FP32 log-Mel, NOT W8A8 or RTL'}
    try:
        torch.set_num_threads(2); torch.use_deterministic_algorithms(True)
        r,m,best=verify_training(run,args.report_sha256)
        sys.path.insert(0,str(args.training_root))
        import bcresnet,hw_qat.data
        for module in (bcresnet,hw_qat.data):
            path=str(Path(module.__file__).resolve())
            if r['provenance']['source_sha256'].get(path)!=file_sha(path): raise ValueError('unbound model/frontend import')
        model=bcresnet.BCResNets(8,num_classes=12); model.load_state_dict(best['model_state_dict'],strict=True); model.eval()
        frontend=hw_qat.data.LogMelFrontend().eval()
        before=state_hash(model)
        freeze={'created':datetime.now().isoformat(),'checkpoint_sha256':file_sha(run/'best.pth'),
            'checkpoint_epoch':best['epoch'],'checkpoint_state_sha256':before,
            'training_report_sha256':args.report_sha256,'manifest_sha256':r['provenance']['manifest_sha256'],
            'selection':'max valid correct, earliest tie, frozen before opening test waveform',
            'model_kind':result['model_kind'],'labels':LABELS,
            'evaluator_sha256':file_sha(Path(__file__)),
            'metric_source_sha256':file_sha(ROOT/'tools/kws_teacher_evaluation.py'),
            'torch':str(torch.__version__),'numpy':np.__version__,
            'frontend_state_sha256':state_hash(frontend),'test_influenced_training':False}
        # Exclusive claim guards accidental repeated attempts; failure also leaves its receipt.
        with (run/'holdout_evaluation_claim.json').open('x',encoding='utf-8') as f:
            json.dump({'output':str(out),**freeze},f,indent=2)
        (out/'freeze.json').write_text(json.dumps(freeze,indent=2)+'\n',encoding='utf-8')
        torch.save(frontend.state_dict(),out/'frontend_state.pth')
        ds=ManifestDataset(r['provenance']['manifest_path'],'test',freeze['manifest_sha256'])
        predictions=[]; logits=[]
        with torch.inference_mode():
            for start in range(0,len(ds),64):
                items=[ds[i] for i in range(start,min(start+64,len(ds)))]
                x=torch.stack([a for a,_ in items]); scores=model(frontend(x)).cpu().numpy()
                if not np.isfinite(scores).all(): raise ValueError('nonfinite test logits')
                logits.append(scores)
                for offset,score in enumerate(scores):
                    index=start+offset; row=ds.rows[index]
                    predictions.append({'index':index,'label':row['label'],'prediction':int(score.argmax()),
                        'pcm_sha256':row['pcm_sha256'],'source_sha256':row['source_sha256'],
                        'relative_path':row.get('relative_path'),'speaker':row.get('speaker'),
                        'kind':row['kind'],'logits':score.tolist()})
        if state_hash(model)!=before: raise ValueError('test mutated model')
        logits=np.concatenate(logits)
        metrics=summarize(ds.rows,logits,LABELS)
        np.save(out/'logits.npy',logits,allow_pickle=False)
        (out/'predictions.json').write_text(json.dumps(predictions,indent=2)+'\n',encoding='utf-8')
        result.update(passed=True,freeze=freeze,metrics=metrics,
            validation_accuracy_percent=100*r['selected_valid']['correct']/r['selected_valid']['samples'],
            no_test_augmentation=True,model_state_unchanged=True,source_hash_check_each_test_item=True,
            benchmark=m['policy']['benchmark'],
            artifacts_sha256={x.name:file_sha(x) for x in out.iterdir() if x.is_file()})
    except Exception as exc:
        result['error']=repr(exc); traceback.print_exc()
    (out/'report.json').write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    print(json.dumps(result,indent=2),flush=True)
    return 0 if result['passed'] else 1


if __name__=='__main__': raise SystemExit(main())
