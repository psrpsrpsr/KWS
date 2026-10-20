"""Compare exported integer core with Q/DQ model; audit actual executed tensor types."""
import os,sys,json,importlib.util
from pathlib import Path
sys.path.insert(0,os.environ['BCRESNET_SOURCE_ROOT'])
import numpy as np
import torch
from torch import nn
from torch.utils._python_dispatch import TorchDispatchMode
from causal_bcresnet import build_model
from ptq_causal_streaming import boundaries,qdq

HERE=Path(__file__).parent
PACKAGE=HERE/'exports/v2_full_integer_seed0'


class Audit(TorchDispatchMode):
    def __init__(self):super().__init__();self.calls=0
    def __torch_dispatch__(self,func,types,args=(),kwargs=None):
        def check(obj):
            if isinstance(obj,torch.Tensor):
                assert not obj.is_floating_point(), f'Floating tensor executed in {func}'
            elif isinstance(obj,(list,tuple)):
                for value in obj:check(value)
            elif isinstance(obj,dict):
                for value in obj.values():check(value)
        check(args);check(kwargs or {})
        result=func(*args,**(kwargs or {}));check(result);self.calls+=1
        return result


@torch.no_grad()
def main():
    torch.set_num_threads(1)
    spec=importlib.util.spec_from_file_location('exported_integer_core',PACKAGE/'integer_reference.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    network=module.IntegerNetwork(PACKAGE)
    sample=np.load(PACKAGE/'golden_io.npz',allow_pickle=False)
    x=torch.from_numpy(sample['input_int8'])
    audit=Audit()
    with audit:actual=network(x)
    assert torch.equal(actual,torch.from_numpy(sample['output_logits_q20']))
    # Known integer MAC and tie-rounding checks independent of float reference.
    a=torch.tensor([[[[2,-3],[4,5]]]],dtype=torch.int32)
    w=torch.tensor([[[[7,-2],[1,3]]]],dtype=torch.int32)
    assert int(torch.nn.functional.conv2d(a,w))==39
    assert module.rne_shift(torch.tensor([-7,-5,-3,-1,1,3,5,7]),1).tolist()==[-4,-2,-2,0,0,2,2,4]
    artifact=torch.load(HERE/'v2_full_mse_diagnosis/int8_weights_scales.pth',map_location='cpu',weights_only=False)
    cp=torch.load('E:/bcresnet_runtime/runs/gscv2_causal_full_seed0/best.pth',map_location='cpu',weights_only=False)
    model=build_model(5).eval();model.load_state_dict(cp['model'])
    for name,m in model.named_modules():
        if isinstance(m,nn.Conv2d):
            value=artifact['weights'][name]
            m.weight.copy_(value['q'].float()*value['scale'][:,None,None,None])
    scales=artifact['activation_scales']
    reference_trace={}
    for key,(m,kind) in boundaries(model).items():
        def pre(m,args,k=key):return (qdq(args[0],scales[k]),)+args[1:]
        def post(m,args,y,k=key):return qdq(y,scales[k])
        if kind=='in':m.register_forward_pre_hook(pre)
        else:m.register_forward_hook(post)
    for name,m in model.named_modules():
        if name in network.ops:
            def save(m,args,y,key=name):reference_trace[key]=y.detach().clone()
            m.register_forward_hook(save)
    expected=model(x.float()*network.manifest['input_feature_scale'])
    network.trace={};actual2=network(x)
    errors={name:float((value.double()/(1<<20)-reference_trace[name].double()).abs().max())
            for name,value in network.trace.items()}
    result=dict(result='PASS',integer_tensor_dispatch_calls=audit.calls,
                no_floating_tensor_ops_executed=True,known_integer_mac_and_signed_rne='PASS',
                golden_reload_bit_exact=True,samples=len(x),
                prediction_agreement=int((actual.argmax(1)==expected.argmax(1)).sum()),
                max_logit_abs_error=float((actual.double()/(1<<20)-expected.double()).abs().max()),
                per_operator_abs_error=errors,
                note='Q/DQ agreement is measured, not assumed bit-exact; fixed-point affine and LUT introduce differences')
    (PACKAGE/'integer_verification.json').write_text(json.dumps(result,indent=2),encoding='utf-8')
    print(json.dumps({k:v for k,v in result.items() if k!='per_operator_abs_error'},indent=2))


if __name__=='__main__':main()
