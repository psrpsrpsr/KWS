"""Standalone integer-only network core. No training code or FP model is loaded.

Input: INT8 log-Mel tensor. Output: INT32 logits, fixed real scale 2**-20.
Convolution INT8 operands/INT32 accumulation; other arithmetic uses checked INT64
products and Q20 intermediates. Audio feature extraction is outside this core.
"""
import hashlib
import json
from pathlib import Path
import numpy as np
import torch
import torch.nn.functional as F


def rne_shift(x, shift):
    shift=torch.as_tensor(shift,dtype=torch.int64,device=x.device)
    q=torch.bitwise_right_shift(x,shift)
    remainder=x-torch.bitwise_left_shift(q,shift)
    half=torch.bitwise_left_shift(torch.ones_like(shift),torch.clamp(shift-1,min=0))
    increment=(shift>0)&((remainder>half)|((remainder==half)&((q&1)!=0)))
    return q+increment.to(torch.int64)


def rne_divide(x, divisor):
    q=torch.div(x,divisor,rounding_mode='floor')
    remainder=x-q*divisor
    return q+((2*remainder>divisor)|((2*remainder==divisor)&((q&1)!=0))).to(torch.int64)


class IntegerNetwork:
    def __init__(self,directory):
        directory=Path(directory)
        self.manifest=json.loads((directory/'network.json').read_text(encoding='utf-8'))
        blob=(directory/'tensors.npz').read_bytes()
        assert hashlib.sha256(blob).hexdigest()==self.manifest['tensor_sha256']
        arrays=np.load(directory/'tensors.npz',allow_pickle=False)
        self.tensors={k:torch.from_numpy(arrays[k].copy()) for k in arrays.files}
        assert all(not t.is_floating_point() for t in self.tensors.values())
        self.ops=self.manifest['ops']
        self.lut=self.tensors['silu_lut']
        self.trace=None
        self.conv_weights={}
        for name,op in self.ops.items():
            if op['type']!='conv':continue
            w=self.tensors[name+'_w'].to(torch.int32)
            dh,dw=op['dilation']
            if (dh,dw)!=(1,1):
                expanded=torch.zeros(w.shape[0],w.shape[1],(w.shape[2]-1)*dh+1,(w.shape[3]-1)*dw+1,dtype=torch.int32)
                expanded[...,::dh,::dw]=w
                w=expanded
            self.conv_weights[name]=w

    def affine(self,x,prefix):
        m=self.tensors[prefix+'_m']
        s=self.tensors[prefix+'_s']
        # Enforced at runtime rather than silently overflowing int64.
        max_x=int(x.abs().max()) if x.numel() else 0
        max_m=int(m.abs().max())
        if max_m and max_x>(2**63-1)//max_m:
            raise OverflowError(f'INT64 multiplier overflow: {prefix}')
        return rne_shift(x*m,s)

    def quantize(self,x,key):
        return self.affine(x,key+'_inv').clamp(-127,127).to(torch.int8)

    def dequantize(self,q,key):
        return self.affine(q.to(torch.int64),key+'_scale')

    def boundary(self,x,key):
        return self.dequantize(self.quantize(x,key),key)

    def layer(self,name,x):
        op=self.ops[name]
        kind=op['type']
        if kind=='conv':
            q=self.quantize(x,name+':in').to(torch.int32)
            ph,pw=op['padding']
            left=op['dilation'][1]*(op['kernel'][1]-1) if op['causal'] else pw
            right=0 if op['causal'] else pw
            q=F.pad(q,(left,right,ph,ph))
            a=F.conv2d(q,self.conv_weights[name],None,
                       tuple(op['stride']),0,1,op['groups'])
            x=self.affine(a.to(torch.int64),name+'_acc')+self.tensors[name+'_bias']
        elif kind=='bn':
            x=self.affine(x,name)+self.tensors[name+'_offset']
        elif kind=='ssn':
            original=x.shape
            x=x.reshape(original[0],original[1],5,original[2]//5,original[3])
            x=self.affine(x,name)+self.tensors[name+'_offset']
            x=x.reshape(original)
        elif kind=='relu':x=x.clamp_min(0)
        elif kind=='silu':
            index=rne_shift(x,10).clamp(-32768,32768)+32768
            x=torch.where(x>32*(1<<20),x,torch.where(x<-32*(1<<20),0,self.lut[index]))
        elif kind=='identity':pass
        else:raise ValueError(kind)
        if self.trace is not None:self.trace[name]=x.clone()
        return x

    def sequence(self,names,x):
        for name in names:x=self.layer(name,x)
        return x

    @torch.no_grad()
    def __call__(self,input_int8):
        if input_int8.dtype!=torch.int8:raise TypeError('Network input must be INT8')
        x=self.dequantize(input_int8,'cnn_head.0:in')
        x=self.sequence(self.manifest['head'],x)
        for block in self.manifest['blocks']:
            name=block['name']
            x=self.boundary(x,name+':in')
            identity=x
            aux=self.sequence(block['frequency'],x)
            aux=self.boundary(aux,name+'.f2:out')
            temporal=rne_divide(aux.sum(2,keepdim=True),aux.shape[2])
            temporal=self.sequence(block['temporal'],temporal)
            x=temporal+aux
            if not block['transition']:x=x+identity
            x=self.boundary(x.clamp_min(0),name+':out')
        x=self.sequence(self.manifest['classifier'],x)
        x=self.boundary(x,'classifier.3:out')
        x=rne_divide(x.sum((2,3),keepdim=True),x.shape[2]*x.shape[3])
        x=self.layer('classifier.5',x).flatten(1)
        if int(x.abs().max())>2**31-1:raise OverflowError('Q20 logits exceed INT32')
        return x.to(torch.int32)
