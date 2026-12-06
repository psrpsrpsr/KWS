"""Regenerate the later 1,000-target blind audit scores using only frozen VQ03."""
import hashlib,json,sys
from pathlib import Path
import numpy as np
import torch
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research.readout_one_second import fixed_mask
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator

def main():
    torch.set_num_threads(1)
    root=ROOT/'build/firstword_r6/blind'
    assets=json.loads((ROOT/'docs/verification/vq03_phase35/blind_inputs.json').read_text())['files']
    for name in ('holdout.npz','holdout_manifest.json'):
        path=root/name
        assert hashlib.sha256(path.read_bytes()).hexdigest()==next(x['sha256'] for x in assets if x['path']==path.relative_to(ROOT).as_posix())
    model=CandidateSilenceEvaluator(ROOT/'build/str220/candidate',expected_image_sha256='14d0ad0877019a1a10379bf2bf1e9d1f525011049a81f14587bbfd3702d4bd38')
    quiet=np.array(model.template['fe_quiet_feature'],np.int8)
    z=np.load(root/'holdout.npz');xs=z['features'];ns=z['lengths'];times=z['times']
    scores=np.zeros((len(ns),len(times),12),np.int8);valid=np.zeros(scores.shape[:2],bool)
    for i,n in enumerate(ns):
        x=xs[i,:,:n]
        y=model.evaluate(x,fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240),strategy='template',template_feature=quiet)
        scores[i,:n]=y['logits'].T;valid[i,:n]=y['valid']
        if i%100==0:print(i,flush=True)
    np.savez_compressed(ROOT/'build/vq03_phase35/blind_scores.npz',scores=scores,valid=valid,times=times,lengths=ns)

if __name__=='__main__':main()
