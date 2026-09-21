"""Audit D12 source binding, exact unit matrix and full UVM recovery evidence."""
import argparse
import json
from pathlib import Path
from run_abi2_uvm import ROOT, sha256_file, evaluate_uvm
from audit_abi2_d10 import check_report
from run_abi2_uvm_d12 import evidence
from run_abi2_uvm_d12_regression import evidence as regression_evidence

def main():
    p=argparse.ArgumentParser(description=__doc__)
    for name in ('unit','read','uvm','regression','output'): p.add_argument('--'+name,required=True)
    a=p.parse_args(); result={'passed':False,'reports':[],'errors':[]}
    try:
        baseline=json.loads((ROOT/'docs/verification/abi2_verification_baseline_d12.json').read_text())
        assert all(sha256_file(ROOT/e['path'])==e['sha256'] for e in baseline['files'])
        for kind in ('unit','read','uvm','regression'):
            path=Path(getattr(a,kind)); report,n=check_report(path); runs=report['runs']
            assert len(runs)=={'unit':36,'read':10,'uvm':2,'regression':3}[kind],kind
            if kind=='unit':
                expected={(s,r,w,f) for s in (0,1) for r in (0,2) for w in range(5) for f in (0,1) if w!=4 or r==0}
                assert {(x['split'],x['late_resp'],x['window'],x['first']) for x in runs}==expected
                for x in runs:
                    s,r,w,f=x['split'],x['late_resp'],x['window'],x['first']
                    checks=([93,91,91,94,91][w] if not s else [90,88,88,91,88][w])+f*(3 if not s else 2)
                    log=(path.parent/f'run_{s}_{r}_{w}_{f}.log').read_text(errors='replace')
                    assert x['passed'] and x['checks']==checks
                    assert log.count(f'D12_UNIT_PASS split={s} late_resp={r} window={w} first={f} checks={checks} terminal=2')==1
            elif kind=='read':
                assert {(x['mode'],x['first_resp']) for x in runs}=={(m,f) for m in range(6) for f in (0,1) if not(m<2 and f)}
                for x in runs:
                    m,f=x['mode'],x['first_resp']; checks=38+([0,3,15][m//2])*(1 if f else 4)
                    log=(path.parent/f'run_{m}_{f}.log').read_text(errors='replace')
                    assert x['passed'] and x['checks']==checks
                    assert log.count(f'D11_UNIT_PASS mode={m} first={f} checks={checks} terminal=1')==1
            else:
                assert {x['case'] for x in runs}==({'late','flush'} if kind=='uvm' else {'writeerror','d11fault','d11flush'})
                for x in runs:
                    stage=x['stage']; log=Path(stage['log']).read_text(errors='replace')
                    assert x['passed'] and evaluate_uvm(log,stage['exit_code'],x['suite'],stage['timeout'])['passed']
                    assert (evidence if kind=='uvm' else regression_evidence)(log,x['case'])
            result['reports'].append({'kind':kind,'path':str(path.resolve()),'sha256':sha256_file(path),'runs':len(runs),'inputs':n,'checks':sum(x.get('checks',0) for x in runs)})
        result['passed']=True
    except Exception as exc:
        result['errors'].append(f'{type(exc).__name__}: {exc}')
    Path(a.output).write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(result,indent=2)); return 0 if result['passed'] else 1

if __name__=='__main__': raise SystemExit(main())
