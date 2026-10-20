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
if '--stats' in sys.argv:
    setup=root/'project/t/a/rtl/v1/research/bcresnet_setup'
    os.environ['BCRESNET_SOURCE_ROOT']=str(setup.parent/'qualcomm_bcresnet')
    sys.path.insert(0,str(setup))
    subprocess.run([sys.executable,'-B',str(setup/'test_hardware_screening.py')],check=True)
    import torch
    torch.set_num_threads(1)
    from screen_hardware_candidates import analyze
    expected=json.loads((setup/'optimization_decision/hardware_costs.json').read_text(encoding='utf-8'))['candidates']
    for name,old in expected.items():
        new=analyze(old['config'])
        for field in ['trainable_params','conv_mac','conv_kernel_elements','weight_storage_rows_16B','parameter_allocated_records','memory']:
            assert new[field]==old[field],(name,field)
    print('PASS: all 7 models hardware statistics reproduced')
