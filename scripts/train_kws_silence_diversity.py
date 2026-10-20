"""Paired 12-round silence-only augmentation experiment; no test inference."""
import json
from datetime import datetime
from pathlib import Path
import sys
import time
import traceback
from collections import Counter

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from tools.kws_clean_dataset import file_sha
from tools.kws_clean_training import evaluate,seed_all,state_hash,train_epoch
from tools.kws_silence_training import SilenceTrainingData,POLICY
from scripts.refine_kws_teacher import rate,checkpoint_steps,verify_reads,save_checkpoint,PARENT_SHA
from scripts.evaluate_kws_teacher_holdout import verify_training
from scripts.audit_kws_teacher_refinement import audit

CONTROL=ROOT/'build/kws-teacher-refine-20260925-024412'
CONTROL_SHA='015b3470119424ab65e202e36d5a78e5d2c897563df1fbc44c2b2aa459bba7ba'


def main():
    out=ROOT/'build'/('kws-silence-diversity-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(parents=True,exist_ok=False); print('OUTPUT='+str(out),flush=True)
    started=time.perf_counter()
    report={'passed':False,'teacher_qualified':False,'test_audio_reads':0,'new_test_evaluation':False}
    try:
        if file_sha(CONTROL/'report.json')!=CONTROL_SHA: raise ValueError('control report drift')
        audit(CONTROL)
        control=json.loads((CONTROL/'report.json').read_text(encoding='utf-8'))
        parent=Path(control['provenance']['parent_path'])
        old,manifest,saved=verify_training(parent,PARENT_SHA); checkpoint_steps(saved,3105)
        paths=[p for p in old['provenance']['source_sha256'] if Path(p).name=='bcresnet.py']
        if len(paths)!=1: raise ValueError('ambiguous model source')
        sys.path.insert(0,str(Path(paths[0]).parent))
        import bcresnet,hw_qat.data
        from hw_qat.migrate_checkpoint import build_deploy_model
        for module in (bcresnet,hw_qat.data):
            path=str(Path(module.__file__).resolve())
            if old['provenance']['source_sha256'].get(path)!=file_sha(path): raise ValueError('unbound model/frontend')
        seed_all(240925)
        data=SilenceTrainingData(old['provenance']['manifest_path'],old['provenance']['manifest_sha256'])
        model=bcresnet.BCResNets(8,num_classes=12); model.load_state_dict(saved['model_state_dict'],strict=True)
        frontend=hw_qat.data.LogMelFrontend().eval()
        optimizer=torch.optim.AdamW(model.parameters(),lr=3e-4,weight_decay=0.0001)
        optimizer.load_state_dict(saved['optimizer_state_dict'])
        initial_state=state_hash(model)
        if initial_state!=control['initial_state_sha256']: raise ValueError('unmatched initial model')
        provenance={**control['provenance'],'format':'kws_silence_diversity_v1','control_path':str(CONTROL),
            'control_report_sha256':CONTROL_SHA,'augmentation_policy':POLICY,
            'changes':'only train silence augmentation; private RNG; speech recipe and main RNG unchanged',
            'source_sha256':{**control['provenance']['source_sha256'],
                str(Path(__file__).resolve()):file_sha(Path(__file__)),
                str((ROOT/'tools/kws_silence_training.py').resolve()):file_sha(ROOT/'tools/kws_silence_training.py'),
                str((ROOT/'scripts/audit_kws_teacher_refinement.py').resolve()):file_sha(ROOT/'scripts/audit_kws_teacher_refinement.py')}}
        (out/'plan.json').write_text(json.dumps(provenance,indent=2)+'\n',encoding='utf-8')
        nt,nv=len(data.train),len(data.valid)
        baseline,_=evaluate(model,frontend,data,list(range(nv)),64)
        if baseline!=control['baseline_valid']: raise ValueError('baseline valid replay mismatch')
        torch.set_rng_state(saved['rng_state'])
        initial={**saved,'round':0,'provenance':provenance,'silence_rng_state':data.silence_generator.get_state()}
        save_checkpoint(out/'initial.pth',initial); save_checkpoint(out/'best.pth',initial)
        history=[]; best=baseline['correct']; n_silence=sum(r['label']==0 for r in data.train.rows)
        print(f'baseline={best}/{nv}; silence-only paired training starts',flush=True)
        for iteration in range(1,13):
            tick=time.perf_counter(); event_start=len(data.silence_events)
            for group in optimizer.param_groups: group['lr']=rate(iteration)
            train=train_epoch(model,frontend,data,optimizer,torch.randperm(nt).tolist(),64,True)
            events=data.silence_events[event_start:]
            if len(events)!=n_silence: raise ValueError('silence event count mismatch')
            metrics,_=evaluate(model,frontend,data,list(range(nv)),64)
            history.append({'round':iteration,'learning_rate':rate(iteration),'train':train,'valid':metrics,
                'silence_mode_counts':dict(Counter(e['mode'] for e in events)),'seconds':time.perf_counter()-tick})
            ckpt={'model_state_dict':model.state_dict(),'optimizer_state_dict':optimizer.state_dict(),
                'rng_state':torch.get_rng_state(),'silence_rng_state':data.silence_generator.get_state(),
                'epoch':9+iteration,'round':iteration,'valid_metrics':metrics,'provenance':provenance}
            save_checkpoint(out/'last.pth',ckpt)
            if metrics['correct']>best:
                best=metrics['correct']; save_checkpoint(out/'best.pth',ckpt)
            (out/'history.json').write_text(json.dumps(history,indent=2)+'\n',encoding='utf-8')
            print(f'round {iteration}/12: valid={metrics["correct"]}/{nv} ({100*metrics["correct"]/nv:.2f}%), silence={metrics["confusion"][0][0]}/257, best={100*best/nv:.2f}%',flush=True)
        best_ckpt=torch.load(out/'best.pth',map_location='cpu',weights_only=True)
        selected=bcresnet.BCResNets(8,num_classes=12); selected.load_state_dict(best_ckpt['model_state_dict'],strict=True)
        metrics,logits=evaluate(selected,frontend,data,list(range(nv)),64)
        again,replay=evaluate(selected,frontend,data,list(range(nv)),64)
        if metrics!=best_ckpt['valid_metrics'] or metrics!=again or not torch.equal(logits,replay):
            raise ValueError('checkpoint replay mismatch')
        deploy=build_deploy_model(selected).eval()
        deploy_metrics,deploy_logits=evaluate(deploy,frontend,data,list(range(nv)),64)
        torch.testing.assert_close(deploy_logits,logits,rtol=1e-4,atol=1e-5)
        verify_reads(data.reads,manifest['samples'],12)
        last=torch.load(out/'last.pth',map_location='cpu',weights_only=True); checkpoint_steps(last,7245)
        control_last=torch.load(CONTROL/'last.pth',map_location='cpu',weights_only=True)
        if not torch.equal(last['rng_state'],control_last['rng_state']): raise ValueError('unmatched main RNG')
        (out/'read_audit.json').write_text(json.dumps(data.reads,separators=(',',':'))+'\n',encoding='utf-8')
        if file_sha(out/'read_audit.json')!=file_sha(CONTROL/'read_audit.json'):
            raise ValueError('unmatched sample traversal versus control')
        for path,h in provenance['source_sha256'].items():
            if file_sha(path)!=h: raise ValueError('source drift')
        (out/'silence_events.json').write_text(json.dumps(data.silence_events,separators=(',',':'))+'\n',encoding='utf-8')
        torch.save(logits,out/'selected_valid_logits.pth')
        torch.save({'format':'bcresnet_deploy_float_v1','model_state_dict':deploy.state_dict(),
            'model_config':{'base_c':8,'num_classes':12,'input_shape':[1,40,101]},
            'provenance':{**provenance,'selected_best_sha256':file_sha(out/'best.pth')}},out/'deploy_candidate.pth')
        report.update(passed=True,provenance=provenance,history=history,baseline_valid=baseline,selected_valid=metrics,
            best_round=best_ckpt['round'],improved=metrics['correct']>baseline['correct'],
            initial_state_sha256=initial_state,selected_state_sha256=state_hash(selected),final_state_sha256=state_hash(model),
            checkpoint_replay_exact=True,migration_max_abs_error=float((deploy_logits-logits).abs().max()),deploy_valid=deploy_metrics,
            paired_main_rng_exact=True,paired_sample_ledger_exact=True,new_optimizer_steps=4140,branch_optimizer_steps=7245,
            silence_mode_counts=dict(Counter(e['mode'] for e in data.silence_events)),
            read_counts={s:sum(r['split']==s for r in data.reads) for s in ('train','valid','test')},
            artifacts_sha256={x.name:file_sha(x) for x in out.iterdir() if x.is_file()})
    except Exception as exc:
        report['error']=repr(exc); traceback.print_exc()
    report['elapsed_seconds']=time.perf_counter()-started
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print('passed='+str(report['passed']),flush=True)
    return 0 if report['passed'] else 1


if __name__=='__main__': raise SystemExit(main())
