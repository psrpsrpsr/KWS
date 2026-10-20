"""Recount frozen test predictions without rerunning inference or training."""
import argparse
import json
from pathlib import Path
import sys

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import numpy as np
from tools.kws_clean_dataset import file_sha


def audit(output,run):
    r=json.loads((output/'report.json').read_text(encoding='utf-8'))
    if not r['passed'] or not r['model_state_unchanged'] or not r['no_test_augmentation']:
        raise ValueError('evaluation gates failed')
    f=r['freeze']; train=json.loads((run/'report.json').read_text(encoding='utf-8'))
    if file_sha(run/'report.json')!=f['training_report_sha256'] or file_sha(run/'best.pth')!=f['checkpoint_sha256']:
        raise ValueError('frozen teacher identity mismatch')
    claim=json.loads((run/'holdout_evaluation_claim.json').read_text(encoding='utf-8'))
    if Path(claim.pop('output')).resolve()!=output.resolve() or claim!=f:
        raise ValueError('exclusive evaluation claim mismatch')
    for name,h in r['artifacts_sha256'].items():
        if file_sha(output/name)!=h: raise ValueError('evaluation artifact drift')
    if file_sha(ROOT/'scripts/evaluate_kws_teacher_holdout.py')!=f['evaluator_sha256']:
        raise ValueError('evaluator code drift')
    if file_sha(ROOT/'tools/kws_teacher_evaluation.py')!=f['metric_source_sha256']:
        raise ValueError('metric code drift')
    manifest=Path(train['provenance']['manifest_path'])
    if file_sha(manifest)!=f['manifest_sha256']: raise ValueError('test manifest drift')
    m=json.loads(manifest.read_text(encoding='utf-8')); rows=[x for x in m['samples'] if x['split']=='test']
    pred=json.loads((output/'predictions.json').read_text(encoding='utf-8'))
    logits=np.load(output/'logits.npy',allow_pickle=False)
    if logits.shape!=(len(rows),12) or len(pred)!=len(rows) or not np.isfinite(logits).all():
        raise ValueError('incomplete/nonfinite predictions')
    labels=np.asarray([x['label'] for x in rows]); predictions=np.argmax(logits,axis=1)
    for index,(expected,actual) in enumerate(zip(rows,pred)):
        if actual['index']!=index or actual['label']!=expected['label'] or actual['pcm_sha256']!=expected['pcm_sha256']:
            raise ValueError('sample identity/order mismatch')
        if actual['source_sha256']!=expected['source_sha256'] or actual['prediction']!=int(predictions[index]):
            raise ValueError('source/prediction mismatch')
        if not np.array_equal(np.asarray(actual['logits'],dtype=np.float32),logits[index]):
            raise ValueError('JSON/binary logits mismatch')
    confusion=np.bincount(labels*12+predictions,minlength=144).reshape(12,12)
    metrics=r['metrics']; correct=int(np.trace(confusion)); accuracy=100*correct/len(rows)
    if not np.array_equal(confusion,np.asarray(metrics['confusion_matrix'])) or correct!=metrics['correct']:
        raise ValueError('independent confusion recount mismatch')
    if accuracy!=metrics['accuracy_percent'] or metrics['samples']!=len(rows):
        raise ValueError('independent accuracy mismatch')
    return {'passed':True,'report_sha256':file_sha(output/'report.json'),'samples':len(rows),
        'correct':correct,'accuracy_percent':accuracy,'independent_predictions_recounted':len(pred),
        'test_inference_rerun':False,'checkpoint_sha256':f['checkpoint_sha256'],
        'audit_script_sha256':file_sha(Path(__file__))}


if __name__=='__main__':
    p=argparse.ArgumentParser(); p.add_argument('--output',type=Path,required=True); p.add_argument('--run',type=Path,required=True)
    args=p.parse_args()
    try: result=audit(args.output,args.run)
    except Exception as exc: result={'passed':False,'error':repr(exc)}
    # Separate new file; does not rewrite the frozen evaluation report.
    target=args.output/'independent_audit.json'
    with target.open('x',encoding='utf-8') as f: json.dump(result,f,indent=2)
    print(json.dumps(result,indent=2)); raise SystemExit(0 if result['passed'] else 1)
