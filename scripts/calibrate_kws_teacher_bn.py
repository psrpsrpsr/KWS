"""One fixed train-only BN diagnostic on refinement last, never test."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import sys
import traceback

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from tools.kws_clean_dataset import file_sha
from tools.kws_clean_training import TrainingData,evaluate,seed_all,state_hash
from tools.kws_bn_calibration import recalibrate
from scripts.audit_kws_teacher_refinement import audit


def main():
    p=argparse.ArgumentParser(); p.add_argument('--run',type=Path,required=True); p.add_argument('--report-sha256',required=True)
    args=p.parse_args(); run=args.run.resolve()
    out=ROOT/'build'/('kws-teacher-bn-diagnostic-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(parents=True,exist_ok=False); print('OUTPUT='+str(out),flush=True)
    report={'passed':False,'test_audio_reads':0,'new_test_evaluation':False,'teacher_qualified':False}
    try:
        if file_sha(run/'report.json')!=args.report_sha256: raise ValueError('parent report pin mismatch')
        audit(run)
        parent=json.loads((run/'report.json').read_text(encoding='utf-8')); config=parent['provenance']
        paths=[p for p in config['source_sha256'] if Path(p).name=='bcresnet.py']
        if len(paths)!=1: raise ValueError('ambiguous model import root')
        sys.path.insert(0,str(Path(paths[0]).parent))
        from bcresnet import BCResNets
        from hw_qat.data import LogMelFrontend
        from hw_qat.migrate_checkpoint import build_deploy_model
        seed_all(240925); data=TrainingData(config['manifest_path'],config['manifest_sha256'])
        saved=torch.load(run/'last.pth',map_location='cpu',weights_only=True)
        model=BCResNets(8,num_classes=12); model.load_state_dict(saved['model_state_dict'],strict=True)
        frontend=LogMelFrontend().eval(); initial_state=state_hash(model)
        if initial_state!=parent['final_state_sha256']: raise ValueError('last checkpoint mismatch')
        plan={'format':'kws_teacher_bn_diagnostic_v1','parent_run':str(run),'parent_report_sha256':args.report_sha256,
            'parent_checkpoint_sha256':file_sha(run/'last.pth'),'manifest_path':config['manifest_path'],
            'manifest_sha256':config['manifest_sha256'],'candidate':'fixed refinement last, not selected using test',
            'calibration':'one complete train-only pass without augmentation; BN only train mode, dropout off; momentum=None',
            'selection':'compare calibrated valid against original best valid; no test inference',
            'seed':240925,'batch_size':64,'torch':str(torch.__version__),
            'source_sha256':{**config['source_sha256'],str(Path(__file__).resolve()):file_sha(Path(__file__)),
                 str((ROOT/'tools/kws_bn_calibration.py').resolve()):file_sha(ROOT/'tools/kws_bn_calibration.py'),
                 str((ROOT/'scripts/audit_kws_teacher_refinement.py').resolve()):file_sha(ROOT/'scripts/audit_kws_teacher_refinement.py')}}
        (out/'plan.json').write_text(json.dumps(plan,indent=2)+'\n',encoding='utf-8')
        nv,nt=len(data.valid),len(data.train)
        baseline,_=evaluate(model,frontend,data,list(range(nv)),64)
        if baseline!=saved['valid_metrics']: raise ValueError('raw last validation replay mismatch')
        order=torch.randperm(nt,generator=torch.Generator().manual_seed(240925)).tolist()
        def features():
            for start in range(0,nt,64):
                x,_=data.batch('train',order[start:start+64],augment=False)
                yield frontend(x)
        calibration=recalibrate(model,features())
        selected_state=state_hash(model)
        metrics,logits=evaluate(model,frontend,data,list(range(nv)),64)
        torch.save({'format':'bcresnet_bn_calibrated_teacher_v1','model_state_dict':model.state_dict(),
                    'provenance':plan,'valid_metrics':metrics},out/'candidate.pth')
        reloaded=BCResNets(8,num_classes=12)
        reloaded.load_state_dict(torch.load(out/'candidate.pth',map_location='cpu',weights_only=True)['model_state_dict'],strict=True)
        again,replay=evaluate(reloaded,frontend,data,list(range(nv)),64)
        if metrics!=again or not torch.equal(logits,replay): raise ValueError('calibrated replay mismatch')
        deploy=build_deploy_model(model).eval()
        deploy_metrics,deploy_logits=evaluate(deploy,frontend,data,list(range(nv)),64)
        torch.testing.assert_close(deploy_logits,logits,rtol=1e-4,atol=1e-5)
        rows={s:getattr(data,s).rows for s in ('train','valid')}; cursor=0
        for split,count in [('valid',nv),('train',nt),('valid',nv),('valid',nv),('valid',nv)]:
            chunk=data.reads[cursor:cursor+count]; cursor+=count
            if len(chunk)!=count or sorted(r['index'] for r in chunk)!=list(range(count)):
                raise ValueError('missing/duplicate calibration read')
            for r in chunk:
                row=rows[split][r['index']]
                if r['split']!=split or r['augment'] or r['pcm_sha256']!=row['pcm_sha256'] or r['label']!=row['label']:
                    raise ValueError('calibration data boundary violation')
        if cursor!=len(data.reads): raise ValueError('unexpected reads')
        for path,h in plan['source_sha256'].items():
            if file_sha(path)!=h: raise ValueError('source drift')
        torch.save(logits,out/'valid_logits.pth')
        torch.save({'format':'bcresnet_deploy_float_v1','model_state_dict':deploy.state_dict(),
            'model_config':{'base_c':8,'num_classes':12,'input_shape':[1,40,101]},
            'provenance':{**plan,'candidate_sha256':file_sha(out/'candidate.pth')}},out/'deploy_candidate.pth')
        (out/'read_audit.json').write_text(json.dumps(data.reads,separators=(',',':'))+'\n',encoding='utf-8')
        report.update(passed=True,provenance=plan,raw_last_valid=baseline,calibrated_valid=metrics,
            retained_best_valid=parent['selected_valid'],improved_over_raw=metrics['correct']>baseline['correct'],
            improved_over_retained_best=metrics['correct']>parent['selected_valid']['correct'],
            calibration=calibration,initial_state_sha256=initial_state,calibrated_state_sha256=selected_state,
            checkpoint_replay_exact=True,migration_max_abs_error=float((deploy_logits-logits).abs().max()),
            deploy_valid=deploy_metrics,read_counts={s:sum(r['split']==s for r in data.reads) for s in ('train','valid','test')},
            artifacts_sha256={x.name:file_sha(x) for x in out.iterdir() if x.is_file()})
    except Exception as exc:
        report['error']=repr(exc); traceback.print_exc()
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print(json.dumps({k:v for k,v in report.items() if k in ('passed','error','improved_over_raw','improved_over_retained_best')},indent=2),flush=True)
    return 0 if report['passed'] else 1


if __name__=='__main__': raise SystemExit(main())
