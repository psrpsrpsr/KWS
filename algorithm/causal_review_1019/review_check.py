import hashlib,json,os,sys,subprocess
from pathlib import Path
root=Path(__file__).resolve().parent
manifest=json.loads((root/'SHA256SUMS.json').read_text(encoding='utf-8'))
for name,digest in manifest.items():
    assert hashlib.sha256((root/name).read_bytes()).hexdigest()==digest,name
print('PASS: all packaged file hashes',len(manifest))
checked=0
def visit(value):
    global checked
    if isinstance(value,dict):
        if all(k in value for k in ['samples','correct','accuracy_pct']):
            n,c=value['samples'],value['correct']
            assert n>0 and abs(100*c/n-value['accuracy_pct'])<1e-7
            if 'confusion_matrix' in value:
                cm=value['confusion_matrix'];assert sum(map(sum,cm))==n
                assert sum(cm[i][i] for i in range(len(cm)))==c
            checked+=1
        for v in value.values():visit(v)
    elif isinstance(value,list):
        for v in value:visit(v)
for p in root.rglob('*.json'):
    if p.name not in ['SHA256SUMS.json','PROVENANCE.json']:
        visit(json.loads(p.read_text(encoding='utf-8-sig')))
print('PASS: reported counts/accuracy/confusion matrices',checked)
import statistics,math
setup=root/'project/t/a/rtl/v1/research/bcresnet_setup'
data=json.loads((root/'stage_results.json').read_text(encoding='utf-8'))
shared=None
for stage in data:
    seeds=range(3) if stage['variant']=='full' else [0]
    values=[]
    for seed in seeds:
        name='gscv2_tau1_seed0' if stage['variant']=='baseline' else 'gscv2_causal_'+stage['variant']+'_seed'+str(seed)
        run=root/'runtime/runs'/name
        cfg=json.loads((run/'config.json').read_text(encoding='utf-8'))
        if shared is None:shared=cfg['data_index_sha256']
        assert cfg['data_index_sha256']==shared
        rows=[json.loads(line) for line in (run/'metrics.jsonl').read_text().splitlines()]
        assert [r['epoch'] for r in rows]==list(range(1,201))
        best=json.loads((run/'final_test.json').read_text(encoding='utf-8'))['best']
        assert best['epoch']==max(rows,key=lambda r:r['validation']['accuracy_pct'])['epoch']
        assert hashlib.sha256((run/'best.pth').read_bytes()).hexdigest()==best['checkpoint_sha256']
        values.append(best['test']['accuracy_pct'])
        assert abs(values[-1]-stage['seed'+str(seed)+'_accuracy_pct'])<1e-9
    assert abs(statistics.mean(values)-stage['mean_accuracy_pct'])<1e-9
    if len(values)==3:assert abs(statistics.stdev(values)/math.sqrt(3)-stage['standard_error_pp'])<1e-9
    else:assert stage['standard_error_pp'] is None
print('PASS: all 8 training runs, best selection, hashes, fixed indexes, stage values and SE coverage')
if '--integer' in sys.argv:
    import numpy as np,torch,importlib.util
    from torch.utils._python_dispatch import TorchDispatchMode
    package=setup/'exports/v2_full_integer_seed0'
    spec=importlib.util.spec_from_file_location('delivered_integer_reference',package/'integer_reference.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    torch.set_num_threads(1)
    golden=np.load(package/'golden_io.npz',allow_pickle=False)
    class Audit(TorchDispatchMode):
        def __init__(self):super().__init__();self.calls=0
        def __torch_dispatch__(self,func,types,args=(),kwargs=None):
            def check(x):
                if isinstance(x,torch.Tensor):assert not x.is_floating_point(),str(func)
                elif isinstance(x,(list,tuple)):
                    for item in x:check(item)
                elif isinstance(x,dict):
                    for item in x.values():check(item)
            check(args);check(kwargs or {});out=func(*args,**(kwargs or {}));check(out);self.calls+=1;return out
    network=module.IntegerNetwork(package)
    audit=Audit()
    with audit:actual=network(torch.from_numpy(golden['input_int8']))
    assert torch.equal(actual,torch.from_numpy(golden['output_logits_q20']))
    assert module.rne_shift(torch.tensor([-7,-5,-3,-1,1,3,5,7]),1).tolist()==[-4,-2,-2,0,0,2,2,4]
    with np.load(package/'tensors.npz',allow_pickle=False) as tensors:
        assert all(np.issubdtype(tensors[k].dtype,np.integer) for k in tensors.files)
    print('PASS: standalone integer golden bit equality, signed RNE, integer-only tensor archive and',audit.calls,'executed operations without floating tensors')
