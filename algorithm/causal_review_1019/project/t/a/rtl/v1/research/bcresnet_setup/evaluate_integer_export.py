"""Load exported package, evaluate official test; integer core receives INT8 only."""
import os,sys,json,time,hashlib,importlib.util
from pathlib import Path
sys.path.insert(0,os.environ['BCRESNET_SOURCE_ROOT'])
import torch
from torch.utils.data import DataLoader
from train_fp32 import IndexedSpeech,seed_all
from performance_preprocess import CachedNoisePreprocess

HERE=Path(__file__).parent
PACKAGE=HERE/'exports/v2_full_integer_seed0'


def write(path,obj):
    tmp=path.with_suffix('.tmp');tmp.write_text(json.dumps(obj,indent=2),encoding='utf-8');tmp.replace(path)


@torch.no_grad()
def main():
    import argparse
    parser=argparse.ArgumentParser();parser.add_argument('--smoke',action='store_true');args=parser.parse_args()
    seed_all(0);torch.set_num_threads(4)
    spec=importlib.util.spec_from_file_location('standalone_integer_reference',PACKAGE/'integer_reference.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    network=module.IntegerNetwork(PACKAGE)
    # Independent scalar checks for signed tie-to-even rounding.
    x=torch.tensor([-7,-5,-3,-1,1,3,5,7],dtype=torch.int64)
    assert module.rne_shift(x,1).tolist()==[-4,-2,-2,0,0,2,2,4]
    root=Path('E:/bcresnet_runtime/data')
    dataset=IndexedSpeech(root/'indexes_v2_seed0/official_test.json',root)
    frontend=CachedNoisePreprocess(str(root/'speech_commands_v0.02/_background_noise_'),'cuda:0',specaug=False)
    count=correct=0;confusion=torch.zeros(12,12,dtype=torch.int64);start=time.perf_counter()
    preds=[];golden=None
    for step,(wave,labels) in enumerate(DataLoader(dataset,batch_size=8,shuffle=False)):
        features=frontend(wave.cuda(),labels.cuda(),augment=False,is_train=False)
        q=(features/network.manifest['input_feature_scale']).round().clamp(-127,127).to(torch.int8).cpu()
        logits=network(q)
        if golden is None:
            import numpy as np
            np.savez(PACKAGE/'golden_io.npz',input_int8=q.numpy(),output_logits_q20=logits.numpy())
            golden=True
        prediction=logits.argmax(1)
        correct+=int((prediction==labels).sum());count+=len(labels)
        confusion+=torch.bincount(labels*12+prediction,minlength=144).reshape(12,12)
        preds.extend(prediction.tolist())
        if step%20==0:
            write(PACKAGE/'evaluation_status.json',dict(state='evaluating',samples=count,correct=correct,
                  accuracy_pct=100*correct/count,seconds=time.perf_counter()-start))
        if args.smoke:break
    report=dict(state='smoke_complete' if args.smoke else 'complete',samples=count,correct=correct,
                accuracy_pct=100*correct/count,confusion_matrix=confusion.tolist(),seconds=time.perf_counter()-start,
                test_index_sha256=hashlib.sha256((root/'indexes_v2_seed0/official_test.json').read_bytes()).hexdigest(),
                input='INT8 log-Mel; external float audio frontend',network_arithmetic='integer only, no FP checkpoint loaded',
                tensor_sha256=network.manifest['tensor_sha256'])
    write(PACKAGE/('smoke_report.json' if args.smoke else 'integer_test_report.json'),report)
    if not args.smoke:
        assert count==4890
        write(PACKAGE/'test_predictions.json',preds)
        write(PACKAGE/'evaluation_status.json',dict(state='complete',samples=count,accuracy_pct=report['accuracy_pct']))
    print(json.dumps(report,indent=2))


if __name__=='__main__':main()
