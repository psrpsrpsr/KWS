"""Export fixed-point reference package from frozen full-causal MSE PTQ artifacts."""
import os,sys,json,hashlib,math,shutil
from pathlib import Path
sys.path.insert(0,os.environ['BCRESNET_SOURCE_ROOT'])
import numpy as np
import torch
from torch import nn
from causal_bcresnet import build_model,CausalConv2d

HERE=Path(__file__).parent
OUT=HERE/'exports/v2_full_integer_seed0'
ROOT=Path('E:/bcresnet_runtime')


def main():
    if OUT.exists() and any(OUT.iterdir()):raise FileExistsError(OUT)
    OUT.mkdir(parents=True,exist_ok=True)
    source=ROOT/'runs/gscv2_causal_full_seed0/best.pth'
    cp=torch.load(source,map_location='cpu',weights_only=False)
    quant_path=HERE/'v2_full_mse_diagnosis/int8_weights_scales.pth'
    quant=torch.load(quant_path,map_location='cpu',weights_only=False)
    scales=quant['activation_scales']
    model=build_model(5).eval();model.load_state_dict(cp['model'],strict=True)
    arrays={}
    def coefficients(prefix,values):
        v=np.asarray(values,dtype=np.float64)
        shifts=np.clip(29-np.floor(np.log2(np.maximum(np.abs(v),1e-30))),0,40).astype(np.int64)
        multipliers=np.rint(v*np.exp2(shifts)).astype(np.int64)
        assert np.max(np.abs(multipliers))<2**31
        arrays[prefix+'_m']=multipliers;arrays[prefix+'_s']=shifts
    for key,s in scales.items():
        coefficients(key+'_inv',1/(s*(1<<20)))
        coefficients(key+'_scale',s*(1<<20))
    ops={}
    def atomic(name,m):
        if isinstance(m,nn.Conv2d):
            q=quant['weights'][name]['q']
            s=quant['weights'][name]['scale']
            expected=m.weight.detach().abs().amax((1,2,3)).clamp_min(1e-12)/127
            torch.testing.assert_close(s,expected,rtol=1e-6,atol=1e-12)
            assert torch.all((q.float()*s[:,None,None,None]-m.weight.detach()).abs()<=s[:,None,None,None]*.501)
            fan=m.weight[0].numel()
            assert fan*127*127<2**31
            arrays[name+'_w']=q.numpy()
            coefficients(name+'_acc',(s.double()*scales[name+':in']*(1<<20)).numpy().reshape(1,-1,1,1))
            bias=torch.zeros(m.out_channels) if m.bias is None else m.bias.detach()
            arrays[name+'_bias']=np.rint(bias.double().numpy()*(1<<20)).astype(np.int64).reshape(1,-1,1,1)
            return dict(type='conv',kernel=list(m.kernel_size),stride=list(m.stride),padding=list(m.padding),
                        dilation=list(m.dilation),groups=m.groups,causal=isinstance(m,CausalConv2d),
                        accumulator_abs_bound=fan*127*127)
        if m.__class__.__name__=='SubSpectralNorm' or isinstance(m,nn.BatchNorm2d):
            ssn=m.__class__.__name__=='SubSpectralNorm'
            bn=m.ssnorm if ssn else m
            a=bn.weight.detach().double()/torch.sqrt(bn.running_var.double()+bn.eps)
            b=bn.bias.detach().double()-a*bn.running_mean.double()
            shape=(1,-1,5,1,1) if ssn else (1,-1,1,1)
            coefficients(name,a.numpy().reshape(shape))
            arrays[name+'_offset']=np.rint(b.numpy().reshape(shape)*(1<<20)).astype(np.int64)
            return dict(type='ssn' if ssn else 'bn')
        if isinstance(m,nn.ReLU):return dict(type='relu')
        if isinstance(m,nn.SiLU):return dict(type='silu')
        if isinstance(m,(nn.Dropout2d,nn.Identity)):return dict(type='identity')
        return None
    def sequence(name,m):
        op=atomic(name,m)
        if op is not None:
            ops[name]=op;return [name]
        result=[]
        for child,part in m.named_children():result+=sequence(name+'.'+child,part)
        return result
    head=sequence('cnn_head',model.cnn_head)
    blocks=[]
    for stage,parts in enumerate(model.BCBlocks):
        for idx,b in enumerate(parts):
            name=f'BCBlocks.{stage}.{idx}'
            blocks.append(dict(name=name,transition=b.transition_block,
                               frequency=sequence(name+'.f2',b.f2),temporal=sequence(name+'.f1',b.f1)))
    classifier=[]
    for idx in range(4):classifier+=sequence(f'classifier.{idx}',model.classifier[idx])
    sequence('classifier.5',model.classifier[5])
    values=np.arange(-32768,32769,dtype=np.float64)/1024
    arrays['silu_lut']=np.rint(values/(1+np.exp(-values))*(1<<20)).astype(np.int64)
    np.savez(OUT/'tensors.npz',**arrays)
    manifest=dict(format='NebulaCore-independent integer reference v1',variant='full_causal',
        head=head,blocks=blocks,classifier=classifier,ops=ops,input_dtype='int8',
        input_feature_scale=scales['cnn_head.0:in'],input_zero_point=0,
        logit_dtype='int32',logit_scale_power_of_two=-20,
        arithmetic='signed RNE ties-even, symmetric clamp [-127,127], INT32 conv accum, checked INT64 fixed-point products',
        silu='integer LUT [-32,32], step 1/1024, Q20 values; outside use zero/identity',
        tensor_sha256=hashlib.sha256((OUT/'tensors.npz').read_bytes()).hexdigest(),
        source_checkpoint_sha256=hashlib.sha256(source.read_bytes()).hexdigest(),
        source_quantized_artifact_sha256=hashlib.sha256(quant_path.read_bytes()).hexdigest(),
        frontend='external float LogMel 40x101 then round/clip using input_feature_scale; integer core starts at INT8 features',
        limitation='software integer reference; not ABI2 deployment image; temporary fixed-point tensors are not the earlier INT8 streaming-cache implementation')
    (OUT/'network.json').write_text(json.dumps(manifest,indent=2),encoding='utf-8')
    shutil.copyfile(HERE/'integer_reference.py',OUT/'integer_reference.py')
    (OUT/'README.md').write_text('# Integer reference network\n\nLoad IntegerNetwork from integer_reference.py, pass a batch of INT8 log-Mel features. Output INT32 logits have scale 2^-20. No floating point neural operators or checkpoint required at runtime. Audio preprocessing remains external. This is a software reference, not a NebulaCore ABI2 image.\n',encoding='utf-8')
    print(str(OUT))


if __name__=='__main__':main()
