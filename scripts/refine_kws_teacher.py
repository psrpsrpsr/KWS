"""Validation-only low-LR branch from the audited clean teacher's best checkpoint."""
import argparse
from datetime import datetime
import json
import math
from pathlib import Path
import sys
import time
import traceback
from types import SimpleNamespace

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from tools.kws_clean_dataset import file_sha
from tools.kws_clean_training import TrainingData,evaluate,seed_all,state_hash,train_epoch
from tools.kws_teacher_evaluation import verify_read_phases
from scripts.evaluate_kws_teacher_holdout import verify_training

ROUNDS=12
PARENT_SHA='f1b04915c6fc874d61cbc29afa50572b7945fc4ee25ffc4786109d441ac04673'


def rate(round_number):
    if type(round_number) is not int or not 1<=round_number<=ROUNDS:
        raise ValueError('refinement is fixed to rounds 1..12')
    return 1e-5+0.5*(3e-4-1e-5)*(1+math.cos(math.pi*(round_number-1)/(ROUNDS-1)))


def checkpoint_steps(saved,expected):
    steps=[int(v['step']) for v in saved['optimizer_state_dict']['state'].values()]
    if not steps or any(s!=expected for s in steps): raise ValueError('optimizer step mismatch')


def verify_reads(logs,rows,rounds):
    valid=[r for r in rows if r['split']=='valid']; n=len(valid)
    baseline=logs[:n]
    if len(baseline)!=n: raise ValueError('missing baseline reads')
    for i,(read,row) in enumerate(zip(baseline,valid)):
        if read!={'split':'valid','index':i,'pcm_sha256':row['pcm_sha256'],'label':row['label'],'augment':False}:
            raise ValueError('baseline identity/order mismatch')
    return verify_read_phases(logs[n:],rows,rounds)


def save_checkpoint(path,value):
    pending=path.with_suffix('.pending.pth'); torch.save(value,pending); pending.replace(path)


def main():
    p=argparse.ArgumentParser()
    p.add_argument('--parent',type=Path,default=ROOT/'build/kws-teacher-epoch20-20260925-014637')
    p.add_argument('--training-root',type=Path,default=Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main'))
    args=p.parse_args(); parent=args.parent.resolve()
    out=ROOT/'build'/('kws-teacher-refine-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(parents=True,exist_ok=False); print('OUTPUT='+str(out),flush=True)
    started=time.perf_counter()
    report={'passed':False,'teacher_qualified':False,'new_test_evaluation':False,'test_audio_reads':0}
    try:
        old,manifest,saved=verify_training(parent,PARENT_SHA)
        if saved['epoch']!=9: raise ValueError('expected audited epoch-9 branch')
        checkpoint_steps(saved,9*345)
        sys.path.insert(0,str(args.training_root))
        import bcresnet,hw_qat.data
        from hw_qat.migrate_checkpoint import build_deploy_model
        for module in (bcresnet,hw_qat.data):
            path=str(Path(module.__file__).resolve())
            if old['provenance']['source_sha256'].get(path)!=file_sha(path): raise ValueError('unbound model import')
        seed_all(240925); data=TrainingData(old['provenance']['manifest_path'],old['provenance']['manifest_sha256'])
        model=bcresnet.BCResNets(8,num_classes=12); model.load_state_dict(saved['model_state_dict'],strict=True)
        frontend=hw_qat.data.LogMelFrontend().eval()
        optimizer=torch.optim.AdamW(model.parameters(),lr=3e-4,weight_decay=0.0001)
        optimizer.load_state_dict(saved['optimizer_state_dict'])
        initial_state=state_hash(model)
        if initial_state!=old['selected_state_sha256']: raise ValueError('initial teacher mismatch')
        provenance={'format':'kws_teacher_valid_only_refinement_v1','parent_path':str(parent),
            'parent_report_sha256':PARENT_SHA,'parent_best_sha256':file_sha(parent/'best.pth'),
            'parent_epoch':9,'parent_optimizer_steps':3105,'rounds':ROUNDS,
            'manifest_path':old['provenance']['manifest_path'],'manifest_sha256':old['provenance']['manifest_sha256'],
            'seed':240925,'batch_size':64,'device':'cpu','threads':2,'torch':str(torch.__version__),
            'schedule':{str(i):rate(i) for i in range(1,ROUNDS+1)},
            'changes':'only LR schedule; same model, train augmentation, optimizer state, data and batch size',
            'selection':'max valid correct including baseline, earliest tie',
            'test_policy':'prior test result is public; this run does not evaluate test and makes no new blind-test claim',
            'source_sha256':{**old['provenance']['source_sha256'],
                str(Path(__file__).resolve()):file_sha(Path(__file__)),
                str((ROOT/'scripts/evaluate_kws_teacher_holdout.py').resolve()):file_sha(ROOT/'scripts/evaluate_kws_teacher_holdout.py'),
                str((ROOT/'tools/kws_teacher_evaluation.py').resolve()):file_sha(ROOT/'tools/kws_teacher_evaluation.py')}}
        (out/'plan.json').write_text(json.dumps(provenance,indent=2)+'\n',encoding='utf-8')
        nt,nv=len(data.train),len(data.valid)
        baseline,_=evaluate(model,frontend,data,list(range(nv)),64)
        if baseline!=old['selected_valid']: raise ValueError('baseline valid replay mismatch')
        # Restore after all initialization and baseline evaluation.
        torch.set_rng_state(saved['rng_state'])
        initial={**saved,'round':0,'provenance':provenance}
        save_checkpoint(out/'initial.pth',initial); save_checkpoint(out/'best.pth',initial)
        history=[]; best=baseline['correct']
        print(f'baseline valid={best}/{nv}; starting 12 fixed low-LR rounds',flush=True)
        for iteration in range(1,ROUNDS+1):
            tick=time.perf_counter()
            for group in optimizer.param_groups: group['lr']=rate(iteration)
            train=train_epoch(model,frontend,data,optimizer,torch.randperm(nt).tolist(),64,True)
            metrics,_=evaluate(model,frontend,data,list(range(nv)),64)
            history.append({'round':iteration,'learning_rate':rate(iteration),'train':train,'valid':metrics,
                            'seconds':time.perf_counter()-tick})
            ckpt={'model_state_dict':model.state_dict(),'optimizer_state_dict':optimizer.state_dict(),
                  'rng_state':torch.get_rng_state(),'epoch':9+iteration,'round':iteration,
                  'valid_metrics':metrics,'provenance':provenance}
            save_checkpoint(out/'last.pth',ckpt)
            if metrics['correct']>best:
                best=metrics['correct']; save_checkpoint(out/'best.pth',ckpt)
            (out/'history.json').write_text(json.dumps(history,indent=2)+'\n',encoding='utf-8')
            print(f'round {iteration}/12: valid={metrics["correct"]}/{nv} ({100*metrics["correct"]/nv:.2f}%), best={100*best/nv:.2f}%, seconds={history[-1]["seconds"]:.1f}',flush=True)
        selected_ckpt=torch.load(out/'best.pth',map_location='cpu',weights_only=True)
        selected=bcresnet.BCResNets(8,num_classes=12); selected.load_state_dict(selected_ckpt['model_state_dict'],strict=True)
        metrics,logits=evaluate(selected,frontend,data,list(range(nv)),64)
        again,replay=evaluate(selected,frontend,data,list(range(nv)),64)
        if metrics!=selected_ckpt['valid_metrics'] or metrics!=again or not torch.equal(logits,replay):
            raise ValueError('selected checkpoint replay mismatch')
        deploy=build_deploy_model(selected).eval()
        deploy_metrics,deploy_logits=evaluate(deploy,frontend,data,list(range(nv)),64)
        torch.testing.assert_close(deploy_logits,logits,rtol=1e-4,atol=1e-5)
        verify_reads(data.reads,manifest['samples'],ROUNDS)
        last=torch.load(out/'last.pth',map_location='cpu',weights_only=True); checkpoint_steps(last,7245)
        if state_hash(model)==initial_state: raise ValueError('no learned state update')
        for path,h in provenance['source_sha256'].items():
            if file_sha(path)!=h: raise ValueError('source drift during training')
        torch.save(logits,out/'selected_valid_logits.pth')
        torch.save({'format':'bcresnet_deploy_float_v1','model_state_dict':deploy.state_dict(),
                    'model_config':{'base_c':8,'num_classes':12,'input_shape':[1,40,101]},
                    'provenance':{**provenance,'selected_best_sha256':file_sha(out/'best.pth')}},out/'deploy_candidate.pth')
        (out/'read_audit.json').write_text(json.dumps(data.reads,separators=(',',':'))+'\n',encoding='utf-8')
        report.update(passed=True,provenance=provenance,baseline_valid=baseline,history=history,
            selected_valid=metrics,best_round=selected_ckpt['round'],improved=metrics['correct']>baseline['correct'],
            initial_state_sha256=initial_state,selected_state_sha256=state_hash(selected),final_state_sha256=state_hash(model),
            checkpoint_replay_exact=True,migration_max_abs_error=float((deploy_logits-logits).abs().max()),
            deploy_valid=deploy_metrics,new_optimizer_steps=4140,branch_optimizer_steps=7245,
            read_counts={s:sum(r['split']==s for r in data.reads) for s in ('train','valid','test')},
            artifacts_sha256={x.name:file_sha(x) for x in out.iterdir() if x.is_file()})
    except Exception as exc:
        report['error']=repr(exc); traceback.print_exc()
    report['elapsed_seconds']=time.perf_counter()-started
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print('passed='+str(report['passed']),flush=True)
    return 0 if report['passed'] else 1


if __name__=='__main__': raise SystemExit(main())
