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
    expected=json.loads((setup/'hardware_screening/candidate_costs.json').read_text(encoding='utf-8'))['candidates']
    for previous in expected:
        current=analyze(previous['config'])
        for field in ['trainable_params','conv_mac','conv_kernel_elements','weight_storage_rows_16B','parameter_allocated_records','memory','mapping_errors']:
            assert current[field]==previous[field],(previous['config']['name'],field)
    print('PASS: all 19 hardware candidate statistics reproduced')
    from hardware_candidate_model import build_candidate,CONFIGS
    from screen_hardware_candidates import build
    with torch.no_grad():
        for name,cfg in CONFIGS.items():
            model=build_candidate(name).eval()
            config=dict(name=name,widths=cfg['stage_channels'])
            if name=='bn_all':config['bn_stages']=[0,1,2,3]
            screened,_=build(config);screened.load_state_dict(model.state_dict(),strict=True)
            x=torch.randn(2,1,40,65)
            torch.testing.assert_close(model(x),screened(x),rtol=0,atol=0)
            def features(z):
                z=model.cnn_head(z)
                for stage in model.BCBlocks:
                    for block in stage:z=block(z)
                return model.classifier[:4](z)
            changed=x.clone();changed[...,33:]=torch.randn_like(changed[...,33:])
            torch.testing.assert_close(features(x)[...,:33],features(changed)[...,:33],rtol=0,atol=0)
    print('PASS: both training graphs match screening and pass causal perturbation checks')
