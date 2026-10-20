"""One frozen, paired software-reference evaluation; no training or RTL changes."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import sys
import time
import numpy as np
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
sys.path.insert(0,str(ROOT/'tools'))
from kws_independent_audit import LABELS,sha,pcm,canonical,digest
from kws_clean_training import state_hash
from kws_teacher_evaluation import wilson

def dump(p,obj): p.write_text(json.dumps(obj,indent=2,ensure_ascii=False)+'\n',encoding='utf-8')

def metrics(rows,scores):
    y=np.array([r['label'] for r in rows]); pred=scores.argmax(1); good=y==pred
    confusion=np.zeros((12,12),dtype=np.int64); np.add.at(confusion,(y,pred),1)
    groups={}
    for r,g in zip(rows,good):
        v=groups.setdefault(r['speaker'],[0,0]); v[0]+=int(g); v[1]+=1
    counts=np.array(list(groups.values())); rng=np.random.default_rng(240925); ratios=[]
    for _ in range(2000):
        c,n=counts[rng.integers(len(counts),size=len(counts))].sum(0); ratios.append(100*c/n)
    per={name:{'samples':int((y==label).sum()),'correct':int(good[y==label].sum()),
              'recall_percent':float(100*good[y==label].mean()) if np.any(y==label) else None}
         for name,label in LABELS.items()}
    return {'samples':len(rows),'correct':int(good.sum()),'accuracy_percent':float(100*good.mean()),
      'keyword_accuracy_percent':float(100*good[y>=2].mean()),
      'macro_recall_present_classes_percent':float(np.mean([x['recall_percent'] for x in per.values() if x['samples']])),
      'speaker_cluster_bootstrap95_percent':np.quantile(ratios,[.025,.975]).tolist(),
      'wilson95_iid_reference_percent':wilson(int(good.sum()),len(rows)),
      'per_class':per,'confusion_matrix':confusion.tolist(),'silence_recall':None}

def main():
    ap=argparse.ArgumentParser(); ap.add_argument('--run',type=Path,required=True)
    ap.add_argument('--training-root',type=Path,default=Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main'))
    args=ap.parse_args(); run=args.run.resolve(); tr=args.training_root.resolve(); audit=run/'audit_complete_v2'
    report=json.loads((audit/'audit_report.json').read_text()); manifest=json.loads((audit/'manifest.json').read_text())
    if not report['passed'] or not manifest['passed'] or sha(audit/'manifest.json')!=report['manifest_sha256']:
        raise ValueError('audit gate failed')
    if not json.loads((run/'download_report.json').read_text())['passed']: raise ValueError('download gate failed')
    for name,key in [('protocol.json','protocol_sha256'),('reference_inventory.json','reference_inventory_sha256')]:
        if sha(audit/name)!=manifest[key]: raise ValueError('audit provenance drift')
    rows=manifest['rows']
    if any(r['reasons'] for r in rows) or len({r['pcm_sha256'] for r in rows})!=len(rows): raise ValueError('bad selection')
    references=json.loads((audit/'reference_inventory.json').read_text())
    ref_paths={str(Path(r['path']).resolve()).lower():r for r in references}
    clean_manifest=ROOT/'build/kws-clean-data-20260924-173015/manifest.json'
    if sha(clean_manifest)!='e965110818eae43a97fcefb3fa687346c759021a9d77988b773483c0daab9698':
        raise ValueError('clean training manifest drift')
    clean=json.loads(clean_manifest.read_text())
    for r in clean['samples']:
        ref=ref_paths.get(str(Path(r['path']).resolve()).lower())
        if ref is None or ref['source_sha256']!=r['source_sha256']: raise ValueError('new teacher source not covered by exclusion audit')
    known_pcm={r['pcm_sha256'] for r in references}; known_speakers={r['speaker'] for r in references if r['speaker']}
    if any(r['pcm_sha256'] in known_pcm or r['speaker'] in known_speakers for r in rows): raise ValueError('independent isolation recheck failed')
    models=[('old_npu_w8a8',tr/'checkpoints/hw_qat_w8a8/best.pth','4fbe339b46c17815acb9961d6fb51ac7ec4264a19a908e2034814907230106dd','float_logmel'),
      ('old_fixed_w8a8',tr/'checkpoints/hw_qat_e2e_w8a8/deploy_best.pth','815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2','fixed_logmel'),
      ('new_teacher_fp32',ROOT/'build/kws-silence-diversity-20260925-125215/best.pth','b50d3871347900b5f21d2e13085729ae43ae65fc950714d7e671a4cc15e39294','float_logmel')]
    source=tr/'bcresnet_v1_tau1.0_best_1118.pth'
    if sha(source)!='a11238ba0a6250195b1aa5cbb12169b72f6fd155a7f50b4219fc9b0a7bb28a77': raise ValueError('source checkpoint drift')
    for name,p,h,frontend in models:
        if sha(p)!=h: raise ValueError('checkpoint drift: '+name)
    teacher_report=ROOT/'build/kws-silence-diversity-20260925-125215/report.json'
    if sha(teacher_report)!='d816d3b9da768339c7f2d45827641cfeb6310cb2662cd81b2d03896f24a4d679':
        raise ValueError('new teacher training report drift')
    teacher_evidence=json.loads(teacher_report.read_text())
    if not teacher_evidence['passed'] or teacher_evidence['test_audio_reads']!=0:
        raise ValueError('new teacher training qualification failed')
    for p,h in teacher_evidence['provenance']['source_sha256'].items():
        if sha(p)!=h: raise ValueError('new teacher training source drift: '+p)
    out=run/'evaluation'; out.mkdir(exist_ok=False)
    import torch
    torch.set_num_threads(2); torch.use_deterministic_algorithms(True)
    sys.path.insert(0,str(tr))
    import bcresnet
    from hw_qat.data import LogMelFrontend
    from hw_qat.integer_frontend import FixedPointLogMelFrontend
    from hw_qat.evaluate_integer import load_and_compile_integer
    watched=[Path(__file__),ROOT/'tools/kws_independent_audit.py',ROOT/'tools/kws_clean_training.py',
             ROOT/'tools/kws_teacher_evaluation.py',*sorted((tr/'hw_qat').glob('*.py')),*sorted(tr.glob('*.py')),source]
    hashes={str(p):sha(p) for p in watched}
    freeze={'created':datetime.now().isoformat(),'manifest_sha256':sha(audit/'manifest.json'),
      'models':[{'name':n,'path':str(p),'sha256':h,'frontend':f} for n,p,h,f in models],
      'source_hashes':hashes,'torch':str(torch.__version__),'numpy':np.__version__,'labels':LABELS,
      'new_teacher_training_manifest_sha256':sha(clean_manifest),'new_teacher_source_exclusion_verified':True,
      'new_teacher_training_report_sha256':sha(teacher_report),
      'batch_size':16,'threads':2,'selection':'predeclared checkpoints; no model-dependent sample selection',
      'scope':'12-way predictions on independent speech only, not full 12-class benchmark or RTL simulation'}
    with (run/'independent_evaluation_claim.json').open('x',encoding='utf-8') as f: json.dump(freeze,f,indent=2)
    dump(out/'freeze.json',freeze)
    result={'passed':False,'models':{},'scope':freeze['scope']}; all_scores={}
    try:
        for name,path,expected,kind in models:
            started=time.time(); print('MODEL',name,flush=True)
            if name=='new_teacher_fp32':
                model=bcresnet.BCResNets(8,num_classes=12)
                model.load_state_dict(torch.load(path,map_location='cpu',weights_only=True)['model_state_dict'],strict=True)
                model.eval(); frontend=LogMelFrontend().eval(); compiled=None
            else:
                compiled,model=load_and_compile_integer(path,source)
                frontend=(FixedPointLogMelFrontend(float(compiled.input_quant.scale)) if kind=='fixed_logmel' else LogMelFrontend()).eval()
            before=state_hash(model); front_before=state_hash(frontend); outputs=[]
            with torch.inference_mode(), (out/(name+'_predictions.jsonl')).open('x',encoding='utf-8') as stream:
                for start in range(0,len(rows),16):
                    batch=rows[start:start+16]; waves=[]
                    for r in batch:
                        if sha(r['path'])!=r['source_sha256']: raise ValueError('test source drift')
                        y=canonical(pcm(r['path']))
                        if digest(y)!=r['pcm_sha256']: raise ValueError('test PCM drift')
                        waves.append(y)
                    wave=torch.from_numpy(np.stack(waves)).unsqueeze(1)
                    if kind=='fixed_logmel': features=frontend(wave)
                    else: features=frontend(wave.float()/32768.0)
                    if compiled is not None:
                        q=features if kind=='fixed_logmel' else compiled.quantize_input(features)
                        logits=compiled.run_int8(q)
                        if logits.dtype!=torch.int8: raise ValueError('non-integer deployed result')
                    else: logits=model(features)
                    scores=logits.cpu().numpy()
                    if scores.shape!=(len(batch),12) or not np.isfinite(scores).all(): raise ValueError('invalid logits')
                    outputs.append(scores)
                    for r,values in zip(batch,scores):
                        stream.write(json.dumps({'relative_path':r['relative_path'],'label':r['label'],
                          'prediction':int(values.argmax()),'logits':values.tolist()})+'\n')
                    stream.flush()
                    if start%160==0: print(name,start+len(batch),'/',len(rows),'seconds',round(time.time()-started,1),flush=True)
            if before!=state_hash(model) or front_before!=state_hash(frontend): raise ValueError('state changed during test')
            scores=np.concatenate(outputs); np.save(out/(name+'_logits.npy'),scores); all_scores[name]=scores
            result['models'][name]={**metrics(rows,scores),'seconds':time.time()-started,'state_unchanged':True,
                'checkpoint_sha256':expected,'logits_sha256':sha(out/(name+'_logits.npy'))}
            dump(out/'result.json',result); print('RESULT',name,result['models'][name]['accuracy_percent'],flush=True)
        y=np.array([r['label'] for r in rows]); old=all_scores['old_npu_w8a8'].argmax(1)==y; new=all_scores['new_teacher_fp32'].argmax(1)==y
        result['paired_old_npu_vs_new_teacher']={'both_correct':int((old&new).sum()),'old_only_correct':int((old&~new).sum()),
          'new_only_correct':int((~old&new).sum()),'both_wrong':int((~old&~new).sum())}
        if any(sha(p)!=h for p,h in hashes.items()): raise ValueError('source drift during evaluation')
        if any(sha(p)!=h for _,p,h,_ in models): raise ValueError('checkpoint drift during evaluation')
        result['passed']=True
    except Exception as exc: result['error']=repr(exc); raise
    finally: dump(out/'result.json',result)
    print('EVALUATION_PASS',flush=True)

if __name__=='__main__': main()
