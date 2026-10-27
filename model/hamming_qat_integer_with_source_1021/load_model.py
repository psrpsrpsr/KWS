"""Portable definition and QAT checkpoint loader; no dataset or GPU required."""
import os,sys
from pathlib import Path
from types import MethodType
import torch
from torch import nn

ROOT=Path(__file__).resolve().parent
SOURCE=ROOT/'model_source'
os.environ['BCRESNET_SOURCE_ROOT']=str(SOURCE)
sys.path.insert(0,str(SOURCE))
from combined_causal_model import build_candidate

class STE(torch.autograd.Function):
    @staticmethod
    def forward(ctx,x,s):
        z=x/s;ctx.save_for_backward((z>=-127)&(z<=127))
        return z.round().clamp(-127,127)*s
    @staticmethod
    def backward(ctx,g):
        mask,=ctx.saved_tensors
        return g*mask,None

def conv_qat(module,x,w,b):
    s=w.detach().abs().amax((1,2,3)).clamp_min(1e-12)[:,None,None,None]/127
    return nn.Conv2d._conv_forward(module,x,STE.apply(w,s),b)

class QATModel(nn.Module):
    def __init__(self,state,scales):
        super().__init__()
        self.inner=build_candidate('align8_bn_relu')
        self.inner.load_state_dict(state,strict=True)
        self.scales=dict(scales)
        entries={}
        for name,m in self.inner.named_modules():
            block=m.__class__.__name__ in ('BCResBlock','ExplicitTransitionBlock')
            if isinstance(m,nn.Conv2d) or block:entries[name+':in']=(m,'in')
            if block or name.endswith('.f2') or name=='classifier.3':entries[name+':out']=(m,'out')
        assert len(entries)==81 and set(entries)==set(scales)
        for key,(m,kind) in entries.items():
            def pre(m,args,k=key):return (STE.apply(args[0],self.scales[k]),)+args[1:]
            def post(m,args,y,k=key):return STE.apply(y,self.scales[k])
            if kind=='in':m.register_forward_pre_hook(pre)
            else:m.register_forward_hook(post)
        for m in self.inner.modules():
            if isinstance(m,nn.Conv2d):m._conv_forward=MethodType(conv_qat,m)
    def forward(self,x):return self.inner(x)

def load_model():
    # Trusted checkpoint distributed in this package; includes float master weights.
    cp=torch.load(ROOT/'evidence/qat/best.pth',map_location='cpu',weights_only=False)
    return QATModel(cp['model'],cp['activation_scales']).eval()

if __name__=='__main__':
    import json,numpy as np
    torch.set_num_threads(4)
    m=load_model()
    assert sum(p.numel() for p in m.parameters())==6380
    assert sum(x.__class__.__name__=='CausalConv2d' for x in m.modules())==14
    assert not any(isinstance(x,nn.SiLU) or x.__class__.__name__=='SubSpectralNorm' for x in m.modules())
    with np.load(ROOT/'golden_io.npz') as data:x=torch.from_numpy(data['input_int8'].copy()).float()
    scale=json.loads((ROOT/'network.json').read_text())['input_feature_scale']
    with torch.no_grad():y=m(x*scale)
    assert y.shape==(8,12) and torch.isfinite(y).all()
    print(json.dumps(dict(result='PASS',parameters=6380,causal_convolutions=14,activation='ReLU',spatial_norm='BN',logits_shape=list(y.shape))))
