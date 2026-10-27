"""Verify checksums and integer-only golden inference from this package."""
import hashlib,json
from pathlib import Path
import numpy as np
import torch
from torch.utils._python_dispatch import TorchDispatchMode
from integer_reference import IntegerNetwork,rne_shift

class Audit(TorchDispatchMode):
    def __init__(self):super().__init__();self.calls=0
    def __torch_dispatch__(self,func,types,args=(),kwargs=None):
        def check(x):
            if isinstance(x,torch.Tensor):assert not x.is_floating_point(),str(func)
            elif isinstance(x,(tuple,list)):
                for y in x:check(y)
            elif isinstance(x,dict):
                for y in x.values():check(y)
        check(args);check(kwargs or {})
        result=func(*args,**(kwargs or {}));check(result);self.calls+=1
        return result

if __name__=='__main__':
    root=Path(__file__).resolve().parent
    hashes=json.loads((root/'SHA256SUMS.json').read_text())
    for name,digest in hashes.items():
        assert hashlib.sha256((root/name).read_bytes()).hexdigest()==digest,name
    torch.set_num_threads(4)
    network=IntegerNetwork(root)
    with np.load(root/'golden_io.npz',allow_pickle=False) as sample:
        x=torch.from_numpy(sample['input_int8'].copy())
        expected=torch.from_numpy(sample['output_logits_q20'].copy())
    audit=Audit()
    with audit:actual=network(x)
    assert torch.equal(actual,expected)
    assert rne_shift(torch.tensor([-7,-5,-3,-1,1,3,5,7]),1).tolist()==[-4,-2,-2,0,0,2,2,4]
    print(json.dumps(dict(result='PASS',files=len(hashes),samples=len(x),golden_bit_exact=True,integer_calls=audit.calls)))
