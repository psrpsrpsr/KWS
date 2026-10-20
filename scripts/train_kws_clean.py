"""Clean-manifest FP32 entry. Defaults to smoke, no resume/legacy weights option."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import sys
import traceback
import time

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from tools.kws_clean_dataset import file_sha
from tools.kws_clean_training import (TrainingData, balanced_indices, evaluate, seed_all, state_hash, train_epoch)
import torch


def parser():
    p=argparse.ArgumentParser()
    p.add_argument('--manifest',type=Path,required=True)
    p.add_argument('--manifest-sha256',required=True)
    p.add_argument('--training-root',type=Path,default=Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main'))
    p.add_argument('--mode',choices=('smoke','train'),default='smoke')
    p.add_argument('--epochs',type=int,default=2)
    p.add_argument('--batch-size',type=int,default=12)
    p.add_argument('--seed',type=int,default=240925)
    p.add_argument('--learning-rate',type=float,default=0.001)
    p.add_argument('--no-augment',action='store_true')
    p.add_argument('--output',type=Path)
    return p


def main(args):
    if args.epochs<1 or args.batch_size<2 or not 0<args.learning_rate<=1:
        raise ValueError('invalid training configuration')
    if args.mode=='smoke' and args.epochs!=2: raise ValueError('smoke contract requires two epochs')
    output=(args.output or ROOT/'build'/('kws-clean-'+args.mode+'-'+datetime.now().strftime('%Y%m%d-%H%M%S'))).resolve()
    if not output.is_relative_to(ROOT/'build'): raise ValueError('training outputs must stay under workspace build')
    output.mkdir(parents=True,exist_ok=False)
    print('OUTPUT='+str(output),flush=True)
    report={'passed':False,'mode':args.mode,'model_qualified':False,'test_waveforms_accessed':0}
    started=time.perf_counter()
    try:
        sys.path.insert(0,str(args.training_root))
        from bcresnet import BCResNets
        from hw_qat.data import LogMelFrontend
        from hw_qat.migrate_checkpoint import build_deploy_model
        seed_all(args.seed)
        data=TrainingData(args.manifest,args.manifest_sha256)
        source_paths=[Path(__file__),ROOT/'tools/kws_clean_training.py',ROOT/'tools/kws_clean_dataset.py']
        source_paths += [args.training_root/p for p in ('bcresnet.py','subspectralnorm.py','hw_qat/data.py',
                         'hw_qat/migrate_checkpoint.py','hw_qat/bcresnet_deploy.py')]
        provenance={'format':'kws_clean_fp32_training_v1','manifest_sha256':args.manifest_sha256,
            'manifest_path':str(args.manifest.resolve()),'initialization':'random_from_scratch',
            'parent_checkpoint_sha256':None,'legacy_weights_loaded':False,'torch':str(torch.__version__),
            'seed':args.seed,'device':'cpu','num_threads':2,'base_c':8,'num_classes':12,
            'frontend':'FP32 LogMelFrontend, 16k/480/160/512/40/101',
            'optimizer':'AdamW','learning_rate':args.learning_rate,'weight_decay':0.0001,'gradient_clip':5.0,
            'epochs':args.epochs,'batch_size':args.batch_size,'augmentation':not args.no_augment,
            'augmentation_policy':'zero-fill +/-1600, p=0.8 noise gain [0,0.1); silence frozen; PCM16 grid',
            'augmentation_noise_sha256':data.noise_sha,
            'checkpoint_selection':'validation accuracy only, earliest wins ties; test not opened',
            'qualification':'smoke_only_not_teacher' if args.mode=='smoke' else 'unqualified_fresh_training_candidate',
            'source_sha256':{str(p.resolve()):file_sha(p) for p in source_paths}}
        model=BCResNets(8,num_classes=12); frontend=LogMelFrontend().eval()
        initial=state_hash(model); provenance['initial_state_sha256']=initial
        torch.save({'model_state_dict':model.state_dict(),'provenance':provenance},output/'initial.pth')
        train_ids=balanced_indices(data.train) if args.mode=='smoke' else list(range(len(data.train)))
        valid_ids=balanced_indices(data.valid) if args.mode=='smoke' else list(range(len(data.valid)))
        optimizer=torch.optim.AdamW(model.parameters(),lr=args.learning_rate,weight_decay=0.0001)
        history=[]; best=-1
        for epoch in range(args.epochs):
            epoch_started=time.perf_counter()
            order=torch.randperm(len(train_ids)).tolist()
            train=train_epoch(model,frontend,data,optimizer,[train_ids[i] for i in order],args.batch_size,not args.no_augment)
            train_seconds=time.perf_counter()-epoch_started
            metrics,_=evaluate(model,frontend,data,valid_ids,args.batch_size)
            history.append({'epoch':epoch+1,'train':train,'valid':metrics})
            torch.save({'model_state_dict':model.state_dict(),'optimizer_state_dict':optimizer.state_dict(),
                'rng_state':torch.get_rng_state(),'epoch':epoch+1,'provenance':provenance,
                'valid_metrics':metrics},output/'last.pth')
            (output/'history.json').write_text(json.dumps(history,indent=2)+'\n',encoding='utf-8')
            print(f'epoch timing: train={train_seconds:.1f}s, train+valid={time.perf_counter()-epoch_started:.1f}s',flush=True)
            if metrics['correct']>best:
                best=metrics['correct']
                torch.save({'model_state_dict':model.state_dict(),'optimizer_state_dict':optimizer.state_dict(),
                    'rng_state':torch.get_rng_state(),'epoch':epoch+1,'provenance':provenance,
                    'valid_metrics':metrics},output/'best.pth')
            print(f'epoch {epoch+1}/{args.epochs}: steps={train["steps"]}, valid={metrics["correct"]}/{metrics["samples"]}',flush=True)
        final=state_hash(model)
        if final==initial: raise ValueError('training did not change state')
        # Load only this run's own generated checkpoint; never accepts arbitrary resume.
        saved=torch.load(output/'best.pth',map_location='cpu',weights_only=True)
        restored=BCResNets(8,num_classes=12); restored.load_state_dict(saved['model_state_dict'],strict=True)
        before,logits=evaluate(restored,frontend,data,valid_ids,args.batch_size)
        replay=BCResNets(8,num_classes=12); replay.load_state_dict(saved['model_state_dict'],strict=True)
        after,replay_logits=evaluate(replay,frontend,data,valid_ids,args.batch_size)
        if before!=after or not torch.equal(logits,replay_logits): raise ValueError('checkpoint eval replay mismatch')
        deploy=build_deploy_model(restored).eval()
        migrated,migrated_logits=evaluate(deploy,frontend,data,valid_ids,args.batch_size)
        torch.testing.assert_close(migrated_logits,logits,rtol=1e-4,atol=1e-5)
        torch.save({'format':'bcresnet_deploy_float_v1','model_state_dict':deploy.state_dict(),
                    'model_config':{'base_c':8,'num_classes':12,'input_shape':[1,40,101]},
                    'provenance':{**provenance,'parent_checkpoint_sha256':file_sha(output/'best.pth')}},output/'deploy_candidate.pth')
        if any(r['split']=='test' for r in data.reads): raise ValueError('test leakage')
        if any(r['split']=='valid' and r['augment'] for r in data.reads): raise ValueError('eval augmentation')
        (output/'read_audit.json').write_text(json.dumps(data.reads,indent=2)+'\n',encoding='utf-8')
        report.update(passed=True,provenance=provenance,history=history,initial_state_sha256=initial,
            final_state_sha256=final,best_state_sha256=state_hash(restored),checkpoint_replay_exact=True,
            migration_max_abs_error=float((migrated_logits-logits).abs().max()),migration_valid=migrated,
            optimizer_steps=sum(h['train']['steps'] for h in history),
            audio_reads={s:sum(r['split']==s for r in data.reads) for s in ('train','valid','test')},
            artifacts_sha256={p.name:file_sha(p) for p in output.iterdir() if p.is_file()})
    except Exception as exc:
        report['error']=repr(exc); traceback.print_exc()
    report['elapsed_seconds']=time.perf_counter()-started
    (output/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print('passed='+str(report['passed']),flush=True)
    return 0 if report['passed'] else 1


if __name__=='__main__':
    raise SystemExit(main(parser().parse_args()))
