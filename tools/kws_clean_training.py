"""Fresh FP32 training infrastructure; never opens a legacy checkpoint."""
import hashlib
import json
from pathlib import Path
import random

import numpy as np
import torch
from tools.kws_clean_dataset import ManifestDataset, canonical_pcm, file_sha


def seed_all(seed):
    random.seed(seed); np.random.seed(seed); torch.manual_seed(seed)
    torch.use_deterministic_algorithms(True)
    torch.set_num_threads(2)


def state_hash(model):
    h=hashlib.sha256()
    for name,tensor in sorted(model.state_dict().items()):
        a=tensor.detach().cpu().contiguous()
        h.update(name.encode()); h.update(str(a.dtype).encode()); h.update(str(tuple(a.shape)).encode())
        h.update(a.numpy().tobytes())
    return h.hexdigest()


class TrainingData:
    """No test waveform API. Manifest metadata validation may inspect all splits."""
    def __init__(self, manifest, expected_sha):
        self.train=ManifestDataset(manifest,'train',expected_sha)
        self.valid=ManifestDataset(manifest,'valid',expected_sha)
        self.reads=[]
        m=json.loads(Path(manifest).read_text(encoding='utf-8'))
        sources=m['noise_sources']
        if len(sources)!=6 or len({n['sha256'] for n in sources})!=6 or len({n['path'] for n in sources})!=6:
            raise ValueError('noise source ownership is not unique')
        for split in ('train','valid','test'):
            if sum(n['split']==split for n in sources)!=2: raise ValueError('expected two noise sources per split')
        owners={n['path']:n for n in sources}
        for r in m['samples']:
            if r['kind']=='noise_crop':
                n=owners.get(r['path'])
                if n is None or n['split']!=r['split'] or n['sha256']!=r['source_sha256']:
                    raise ValueError('silence source ownership mismatch')
        self.noise=[]; self.noise_sha=[]
        for n in sources:
            if n['split']!='train': continue
            if file_sha(n['path'])!=n['sha256']: raise ValueError('training noise source drift')
            pcm=canonical_pcm(n['path'])
            if len(pcm)<16000: raise ValueError('training noise too short')
            self.noise.append(torch.from_numpy(pcm.copy()).float()/32768)
            self.noise_sha.append(n['sha256'])

    def batch(self, split, indices, *, augment=False):
        if split not in ('train','valid') or (augment and split!='train'):
            raise ValueError('test access/evaluation augmentation prohibited')
        ds=self.train if split=='train' else self.valid
        items=[]; labels=[]
        for index in indices:
            x,y=ds[int(index)]
            self.reads.append({'split':split,'index':int(index),'pcm_sha256':ds.rows[int(index)]['pcm_sha256'],
                               'label':y,'augment':augment})
            if augment: x=self.augment(x,y)
            items.append(x); labels.append(y)
        return torch.stack(items),torch.tensor(labels,dtype=torch.long)

    def augment(self,x,label):
        """Train-only zero-filled +/-100ms shift and 80% additive noise.

        Silence keeps its frozen crop/gain distribution. No evaluation randomness.
        Final waveform is clipped and RNE-quantized back to PCM16 grid.
        """
        x=x.clone()
        if label!=0:
            shift=int(torch.randint(-1600,1601,()))
            shifted=torch.zeros_like(x)
            if shift>0: shifted[:,shift:]=x[:,:-shift]
            elif shift<0: shifted[:,:shift]=x[:,-shift:]
            else: shifted=x
            x=shifted
            if float(torch.rand(()))<0.8:
                n=self.noise[int(torch.randint(len(self.noise),()))]
                start=int(torch.randint(len(n)-16000+1,()))
                gain=float(torch.rand(()))*0.1
                x=x+gain*n[start:start+16000].unsqueeze(0)
        return torch.round(x*32768).clamp(-32768,32767)/32768


def balanced_indices(dataset, per_class=2):
    selected=[]
    for label in range(12):
        ids=[i for i,r in enumerate(dataset.rows) if r['label']==label][:per_class]
        if len(ids)!=per_class: raise ValueError('insufficient smoke class samples')
        selected.extend(ids)
    return selected


def evaluate(model, frontend, data, indices, batch_size):
    model.eval(); frontend.eval(); confusion=torch.zeros((12,12),dtype=torch.int64)
    logits=[]; total_loss=0.0; before=state_hash(model)
    with torch.inference_mode():
        for start in range(0,len(indices),batch_size):
            x,y=data.batch('valid',indices[start:start+batch_size])
            out=model(frontend(x)); logits.append(out.clone())
            if not torch.isfinite(out).all(): raise ValueError('nonfinite validation logits')
            total_loss+=float(torch.nn.functional.cross_entropy(out,y,reduction='sum'))
            for a,b in zip(y.tolist(),out.argmax(1).tolist()): confusion[a,b]+=1
    if state_hash(model)!=before: raise ValueError('validation mutated model/BN state')
    return {'samples':len(indices),'loss':total_loss/len(indices),
            'correct':int(confusion.diag().sum()),'confusion':confusion.tolist()},torch.cat(logits)


def train_epoch(model, frontend, data, optimizer, indices, batch_size, augment):
    model.train(); frontend.eval(); losses=[]; examples=0; grad_max=0.0
    for start in range(0,len(indices),batch_size):
        x,y=data.batch('train',indices[start:start+batch_size],augment=augment)
        optimizer.zero_grad(set_to_none=True)
        with torch.no_grad(): features=frontend(x)
        logits=model(features)
        loss=torch.nn.functional.cross_entropy(logits,y)
        if not torch.isfinite(loss): raise ValueError('nonfinite training loss')
        loss.backward()
        grads=[p.grad for p in model.parameters() if p.requires_grad]
        if any(g is None or not torch.isfinite(g).all() for g in grads):
            raise ValueError('missing/nonfinite gradient')
        magnitude=max(float(g.abs().max()) for g in grads)
        if magnitude==0: raise ValueError('zero gradient batch')
        grad_max=max(grad_max,magnitude)
        torch.nn.utils.clip_grad_norm_(model.parameters(),5.0,error_if_nonfinite=True)
        optimizer.step(); losses.append(float(loss.detach())); examples+=len(y)
        if len(losses)%100==0:
            print(f'train progress: {examples}/{len(indices)} samples, loss={losses[-1]:.5f}',flush=True)
    return {'steps':len(losses),'examples':examples,'batch_losses':losses,'gradient_abs_max':grad_max}
