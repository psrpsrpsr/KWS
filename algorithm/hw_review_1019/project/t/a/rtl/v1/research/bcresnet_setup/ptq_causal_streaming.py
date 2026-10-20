"""W8A8 PTQ simulation plus real INT8 streaming tensor storage.

Convolution computation, BN/SSN and SiLU remain floating point; not integer deployment.
Only training data calibrates ranges. Persistent histories/residuals are actual INT8.
"""
import os
import sys
from pathlib import Path
sys.path.insert(0,os.environ['BCRESNET_SOURCE_ROOT'])
import json
import hashlib
from collections import deque
import torch
from torch import nn
import torch.nn.functional as F
from torch.utils.data import DataLoader, Subset
from causal_bcresnet import build_model
from train_fp32 import IndexedSpeech, evaluate, seed_all
from ptq_int8 import balanced_indices
from performance_preprocess import CachedNoisePreprocess
from verify_streaming_state import StreamConv, StreamLayer, StreamBlock, StreamingModel

ROOT=Path('E:/bcresnet_runtime')
OUT=ROOT/'runs/gscv2_ptq_streaming_seed0'


def write(path,obj):
    tmp=path.with_suffix('.tmp')
    tmp.write_text(json.dumps(obj,indent=2),encoding='utf-8')
    tmp.replace(path)


def pack(x,scale):
    return (x/scale).round().clamp(-127,127).to(torch.int8)


def qdq(x,scale):
    return pack(x,scale).to(x.dtype)*scale


class QuantConv(StreamConv):
    def __init__(self,conv,scale):
        super().__init__(conv)
        self.scale=scale

    def push(self,x):
        if self.template is None:
            self.template=tuple(x.shape)
            self.history.extend(torch.zeros_like(x,dtype=torch.int8) for _ in range(self.left))
        self.history.append(pack(x,self.scale))
        if len(self.history)<self.span+1:
            return None
        window=torch.cat(list(self.history),dim=-1).float()*self.scale
        y=F.conv2d(window,self.conv.weight,self.conv.bias,self.conv.stride,
                   (self.conv.padding[0],0),self.conv.dilation,self.conv.groups)
        self.history.popleft()
        return y


class QuantBlock(StreamBlock):
    def __init__(self,block,scales,name):
        super().__init__(block)
        self.input_scale=scales[name+':in']
        self.aux_scale=scales[name+'.f2:out']
        self.output_scale=scales[name+':out']
        self.conv=QuantConv(block.f1[0].block[0],scales[name+'.f1.0.block.0:in'])

    def push(self,x):
        x=qdq(x,self.input_scale)
        aux=self.block.f2(x)
        self.aux.append(pack(aux,self.aux_scale))
        if not self.block.transition_block:
            self.identity.append(pack(x,self.input_scale))
        y=self.conv.push(self.block.avg_gpool(aux))
        return None if y is None else self.complete(y)

    def complete(self,y):
        b=self.block
        y=b.f1[0].block[1:](y)
        y=b.f1[1:](y)
        y=y+self.aux.popleft().float()*self.aux_scale
        if not b.transition_block:
            y=y+self.identity.popleft().float()*self.input_scale
        return qdq(F.relu(y),self.output_scale)


class QuantStream(StreamingModel):
    def __init__(self,model,scales,on_output=None):
        super().__init__(model,on_output)
        self.nodes[0].conv=QuantConv(model.cnn_head[0],scales['cnn_head.0:in'])
        index=1
        for stage,blocks in enumerate(model.BCBlocks):
            for blockid,block in enumerate(blocks):
                self.nodes[index]=QuantBlock(block,scales,f'BCBlocks.{stage}.{blockid}')
                index+=1
        self.nodes[-1].conv=QuantConv(model.classifier[0],scales['classifier.0:in'])
        self.pool_scale=scales['classifier.3:out']
        self.total=torch.zeros(1,32,1,1,dtype=torch.int32)
        self.scales_tensor=torch.tensor(list(scales.values()),dtype=torch.float32)

    def feed(self,x,start=0):
        for node in self.nodes[start:]:
            x=node.push(x)
            if x is None:
                self.measure()
                return
        self.total.add_(pack(x,self.pool_scale).to(torch.int32))
        self.count.add_(1)
        if self.on_output is not None:
            self.on_output(x)
        self.measure()

    def finish(self):
        for i,node in enumerate(self.nodes):
            for x in node.finish():
                self.feed(x,i+1)
        return self.model.classifier[5](self.total.float()*self.pool_scale/self.count).flatten(1)


def boundaries(model):
    entries={}
    for name,module in model.named_modules():
        if isinstance(module,nn.Conv2d) or module.__class__.__name__=='BCResBlock':
            entries[name+':in']=(module,'in')
        if module.__class__.__name__=='BCResBlock' or name.endswith('.f2') or name=='classifier.3':
            entries[name+':out']=(module,'out')
    return entries


@torch.no_grad()
def main():
    if OUT.exists():
        raise FileExistsError(OUT)
    OUT.mkdir(parents=True)
    torch.set_num_threads(4)
    torch.backends.cudnn.benchmark=False
    torch.backends.cudnn.deterministic=True
    torch.backends.cuda.matmul.allow_tf32=False
    torch.backends.cudnn.allow_tf32=False
    seed_all(0)
    device=torch.device('cuda:0')
    data=ROOT/'data'
    index=data/'indexes_v2_seed0'
    train=IndexedSpeech(index/'train.json',data)
    test=IndexedSpeech(index/'official_test.json',data)
    ids=balanced_indices(train,80,0)
    calibration=DataLoader(Subset(train,ids),batch_size=100,shuffle=False)
    frontend=CachedNoisePreprocess(str(data/'speech_commands_v0.02/_background_noise_'),device,specaug=False)
    summary=[]
    try:
        for level,tag in [(0,'baseline'),(5,'full')]:
            write(OUT/'status.json',dict(state='calibrating',variant=tag))
            run=ROOT/'runs'/('gscv2_tau1_seed0' if level==0 else 'gscv2_causal_full_seed0')
            checkpoint_path=run/'best.pth'
            checkpoint=torch.load(checkpoint_path,map_location='cpu',weights_only=False)
            model=build_model(level).eval().to(device)
            model.load_state_dict(checkpoint['model'],strict=True)
            for split in ['train','official_test']:
                assert hashlib.sha256((index/f'{split}.json').read_bytes()).hexdigest()==checkpoint['config']['data_index_sha256'][split]
            entries=boundaries(model)
            maxima={key:0. for key in entries}
            handles=[]
            for key,(module,kind) in entries.items():
                def obs_pre(m,args,k=key):
                    maxima[k]=max(maxima[k],float(args[0].abs().max()))
                def obs_post(m,args,y,k=key):
                    maxima[k]=max(maxima[k],float(y.abs().max()))
                handles.append(module.register_forward_pre_hook(obs_pre) if kind=='in' else module.register_forward_hook(obs_post))
            features_for_stream=[]
            for wave,labels in calibration:
                features=frontend(wave.to(device),labels.to(device),augment=False,is_train=False)
                model(features)
                if not features_for_stream:
                    features_for_stream=[v.unsqueeze(0).cpu() for v in features[:3]]
            for handle in handles:
                handle.remove()
            scales={key:max(value/127,1e-12) for key,value in maxima.items()}
            weights={}
            for name,module in model.named_modules():
                if isinstance(module,nn.Conv2d):
                    s=module.weight.abs().amax((1,2,3)).clamp_min(1e-12)/127
                    q=pack(module.weight,s[:,None,None,None])
                    module.weight.copy_(q.float()*s[:,None,None,None])
                    weights[name]=dict(int8=q.cpu(),scales=s.cpu())
            for key,(module,kind) in entries.items():
                def pre(m,args,k=key):
                    return (qdq(args[0],scales[k]),)+args[1:]
                def post(m,args,y,k=key):
                    return qdq(y,scales[k])
                if kind=='in': module.register_forward_pre_hook(pre)
                else: module.register_forward_hook(post)
            variant=OUT/tag
            variant.mkdir()
            torch.save(dict(weights=weights,activation_scales=scales,
                            source_checkpoint_sha256=hashlib.sha256(checkpoint_path.read_bytes()).hexdigest()),variant/'quantized_weights_scales.pth')
            write(variant/'calibration.json',dict(method='training-only absmax',seed=0,per_class=80,
                indices=ids,train_index_sha256=checkpoint['config']['data_index_sha256']['train'],activation_scales=scales))
            write(OUT/'status.json',dict(state='test_evaluation',variant=tag))
            result=evaluate(model,test,frontend,device,100,False,20000)
            write(variant/'test_report.json',result)
            # CPU verification: actual INT8 cache tensors, not a byte-size conversion.
            write(OUT/'status.json',dict(state='streaming_verification',variant=tag))
            model=model.cpu()
            torch.set_num_threads(1)
            cases=[]
            for features in features_for_stream:
                expected=model(features)
                y=model.cnn_head(features)
                for stage in model.BCBlocks:
                    for block in stage:y=block(y)
                expected_features=model.classifier[:4](y)
                outputs=[]
                stream=QuantStream(model,scales,lambda v:outputs.append(v.clone()))
                for frame in range(features.shape[-1]):stream.feed(features[...,frame:frame+1])
                actual=stream.finish()
                actual_features=torch.cat(outputs,dim=-1)
                torch.testing.assert_close(actual_features,expected_features,rtol=2e-4,atol=2e-4)
                torch.testing.assert_close(actual,expected,rtol=2e-4,atol=2e-4)
                for node in stream.nodes:
                    assert all(t.dtype==torch.int8 for t in node.tensors())
                cases.append(dict(state_bytes=stream.peak_bytes,ledger=stream.peak_ledger,
                    max_logit_error=float((actual-expected).abs().max()),
                    max_feature_error=float((actual_features-expected_features).abs().max())))
            # Long random input checks steady-state capacity even with 58-frame front lookahead.
            stream=QuantStream(model,scales)
            for frame in range(181):stream.feed(torch.randn(1,1,40,1))
            stream.finish()
            report=dict(variant=tag,level=level,test=result,streaming_result='PASS',cases=cases,
                persistent_state_bytes=max([c['state_bytes'] for c in cases]+[stream.peak_bytes]),
                steady_state_ledger=stream.peak_ledger,
                activation_scale_metadata_bytes=len(scales)*4,
                scope='actual INT8 conv/residual caches + INT32 pool sum + INT64 count; scales separately reported; excludes weights, frontend, temporary workspace, Python objects',
                limitation='Q/DQ floating convolution and BN/SSN/SiLU; not a full integer engine; absmax first PTQ trial, not QAT',
                source_checkpoint_sha256=hashlib.sha256(checkpoint_path.read_bytes()).hexdigest())
            write(variant/'report.json',report)
            summary.append(report)
            write(OUT/'summary.json',summary)
            torch.set_num_threads(4)
        write(OUT/'status.json',dict(state='complete',variants=['baseline','full']))
    except Exception:
        import traceback
        write(OUT/'status.json',dict(state='failed',error=traceback.format_exc()))
        raise


if __name__=='__main__':main()
