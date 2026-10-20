"""Pinned clean-pilot continuation to epoch 20; no arbitrary checkpoint input."""
import argparse
from datetime import datetime
import json
import math
from pathlib import Path
import sys
import time
import traceback

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from tools.kws_clean_dataset import file_sha
from tools.kws_clean_training import TrainingData, evaluate, seed_all, state_hash, train_epoch
from scripts.audit_kws_teacher_pilot import audit, audit_checkpoints


def learning_rate(epoch):
    if not 3<=epoch<=20: raise ValueError('schedule is frozen to epochs 3..20')
    if epoch<=8: return 0.001
    return 0.00001+0.5*(0.001-0.00001)*(1+math.cos(math.pi*(epoch-8)/12))


def load_parent(directory,expected_report_sha):
    if file_sha(directory/'report.json')!=expected_report_sha: raise ValueError('parent report hash mismatch')
    audit(directory)
    r=json.loads((directory/'report.json').read_text(encoding='utf-8'))
    audit_checkpoints(directory,r)
    p=r['provenance']
    if p['epochs']!=2 or p['batch_size']!=64 or p['seed']!=240925 or not p['augmentation']:
        raise ValueError('requires approved two-epoch full-data pilot recipe')
    if p['learning_rate']!=0.001 or p['optimizer']!='AdamW' or p['device']!='cpu':
        raise ValueError('parent optimizer/device mismatch')
    return r,torch.load(directory/'last.pth',map_location='cpu',weights_only=True)


def check_reads(data,nt,nv,epochs):
    cursor=0
    for split,n in [('train',nt),('valid',nv)]*epochs+[('valid',nv)]*3:
        chunk=data.reads[cursor:cursor+n]; cursor+=n
        if len(chunk)!=n or any(x['split']!=split for x in chunk): raise ValueError('read phase mismatch')
        if sorted(x['index'] for x in chunk)!=list(range(n)): raise ValueError('missing/duplicate sample')
        if any(x['augment']!=(split=='train') for x in chunk): raise ValueError('augmentation mismatch')
    if cursor!=len(data.reads): raise ValueError('unaccounted reads')


def main():
    p=argparse.ArgumentParser(); p.add_argument('--parent',type=Path,required=True)
    p.add_argument('--parent-report-sha256',required=True)
    p.add_argument('--training-root',type=Path,default=Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main'))
    args=p.parse_args()
    out=ROOT/'build'/('kws-teacher-epoch20-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(parents=True,exist_ok=False); print('OUTPUT='+str(out),flush=True)
    report={'passed':False,'teacher_qualified':False,'test_audio_reads':0}; started=time.perf_counter()
    try:
        parent,saved=load_parent(args.parent,args.parent_report_sha256)
        config=parent['provenance']
        sys.path.insert(0,str(args.training_root))
        from bcresnet import BCResNets
        from hw_qat.data import LogMelFrontend
        from hw_qat.migrate_checkpoint import build_deploy_model
        # Require exactly the parent's imported model/frontend source location.
        import bcresnet,hw_qat.data
        for module in (bcresnet,hw_qat.data):
            source=str(Path(module.__file__).resolve())
            if source not in config['source_sha256'] or file_sha(source)!=config['source_sha256'][source]:
                raise ValueError('imported training source not bound to parent')
        seed_all(config['seed']); data=TrainingData(config['manifest_path'],config['manifest_sha256'])
        model=BCResNets(8,num_classes=12); model.load_state_dict(saved['model_state_dict'],strict=True)
        frontend=LogMelFrontend().eval()
        optimizer=torch.optim.AdamW(model.parameters(),lr=0.001,weight_decay=0.0001)
        optimizer.load_state_dict(saved['optimizer_state_dict'])
        if state_hash(model)!=parent['final_state_sha256']: raise ValueError('restored parent state mismatch')
        torch.set_rng_state(saved['rng_state']) # Constructors/imports must precede RNG restore.
        provenance={'format':'kws_clean_teacher_continuation_v1','parent_report_sha256':args.parent_report_sha256,
            'parent_last_sha256':file_sha(args.parent/'last.pth'),'parent_path':str(args.parent.resolve()),
            'manifest_sha256':config['manifest_sha256'],'manifest_path':config['manifest_path'],
            'start_epoch':3,'end_epoch':20,'seed':config['seed'],'batch_size':64,'device':'cpu',
            'schedule':{str(e):learning_rate(e) for e in range(3,21)},
            'optimizer':'parent AdamW state restored; weight_decay=0.0001; clip5',
            'selection':'valid only; earliest wins ties including parent best; test sealed',
            'source_sha256':{**config['source_sha256'],str(Path(__file__).resolve()):file_sha(Path(__file__)),
                str((ROOT/'scripts/audit_kws_teacher_pilot.py').resolve()):file_sha(ROOT/'scripts/audit_kws_teacher_pilot.py')}}
        (out/'plan.json').write_text(json.dumps(provenance,indent=2)+'\n',encoding='utf-8')
        old_best=torch.load(args.parent/'best.pth',map_location='cpu',weights_only=True)
        best=old_best['valid_metrics']['correct']
        torch.save({**old_best,'provenance':provenance,'inherited_best':True},out/'best.pth')
        history=[]; nt=len(data.train); nv=len(data.valid)
        for epoch in range(3,21):
            tick=time.perf_counter(); lr=learning_rate(epoch)
            for group in optimizer.param_groups: group['lr']=lr
            order=torch.randperm(nt).tolist()
            train=train_epoch(model,frontend,data,optimizer,order,64,True)
            metrics,_=evaluate(model,frontend,data,list(range(nv)),64)
            entry={'epoch':epoch,'learning_rate':lr,'train':train,'valid':metrics,'seconds':time.perf_counter()-tick}
            history.append(entry)
            ckpt={'model_state_dict':model.state_dict(),'optimizer_state_dict':optimizer.state_dict(),
                'rng_state':torch.get_rng_state(),'epoch':epoch,'provenance':provenance,'valid_metrics':metrics}
            # Temporary file + replace prevents a partially written checkpoint on interruption.
            torch.save(ckpt,out/'last.pending.pth'); (out/'last.pending.pth').replace(out/'last.pth')
            if metrics['correct']>best:
                best=metrics['correct']; torch.save(ckpt,out/'best.pending.pth'); (out/'best.pending.pth').replace(out/'best.pth')
            (out/'history.json').write_text(json.dumps(history,indent=2)+'\n',encoding='utf-8')
            print(f'epoch {epoch}/20: valid={metrics["correct"]}/{nv} ({100*metrics["correct"]/nv:.2f}%), loss={metrics["loss"]:.5f}, lr={lr:.7f}, seconds={entry["seconds"]:.1f}',flush=True)
        best_ckpt=torch.load(out/'best.pth',map_location='cpu',weights_only=True)
        selected=BCResNets(8,num_classes=12); selected.load_state_dict(best_ckpt['model_state_dict'],strict=True)
        metrics,logits=evaluate(selected,frontend,data,list(range(nv)),64)
        again,replay=evaluate(selected,frontend,data,list(range(nv)),64)
        if metrics!=again or not torch.equal(logits,replay): raise ValueError('selected checkpoint replay mismatch')
        deploy=build_deploy_model(selected).eval()
        deploy_metrics,deploy_logits=evaluate(deploy,frontend,data,list(range(nv)),64)
        torch.testing.assert_close(deploy_logits,logits,rtol=1e-4,atol=1e-5)
        check_reads(data,nt,nv,18)
        torch.save({'format':'bcresnet_deploy_float_v1','model_state_dict':deploy.state_dict(),
            'model_config':{'base_c':8,'num_classes':12,'input_shape':[1,40,101]},
            'provenance':{**provenance,'selected_best_sha256':file_sha(out/'best.pth')}},out/'deploy_candidate.pth')
        (out/'read_audit.json').write_text(json.dumps(data.reads,separators=(',',':'))+'\n',encoding='utf-8')
        report.update(passed=True,provenance=provenance,history=history,best_epoch=best_ckpt['epoch'],
            selected_valid=metrics,selected_state_sha256=state_hash(selected),final_state_sha256=state_hash(model),
            checkpoint_replay_exact=True,migration_max_abs_error=float((deploy_logits-logits).abs().max()),
            deploy_valid=deploy_metrics,new_optimizer_steps=sum(x['train']['steps'] for x in history),
            cumulative_optimizer_steps=690+sum(x['train']['steps'] for x in history),
            read_counts={s:sum(r['split']==s for r in data.reads) for s in ('train','valid','test')},
            artifacts_sha256={x.name:file_sha(x) for x in out.iterdir() if x.is_file()})
    except Exception as exc:
        report['error']=repr(exc); traceback.print_exc()
    report['elapsed_seconds']=time.perf_counter()-started
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print('passed='+str(report['passed']),flush=True)
    return 0 if report['passed'] else 1


if __name__=='__main__': raise SystemExit(main())
