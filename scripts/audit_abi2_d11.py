"""Recheck D11 report gates, exact evidence and immutable captured inputs."""
import argparse
import json
from pathlib import Path
from run_abi2_uvm import ROOT, sha256_file, evaluate_uvm, SIM_ERROR_RE
from run_abi2_uvm_d11_fault import evidence as new_evidence
from run_abi2_uvm_d11_regression import evidence as old_evidence
from audit_abi2_d10 import check_report

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--unit', required=True)
    p.add_argument('--drain', required=True)
    p.add_argument('--early', required=True)
    p.add_argument('--uvm', required=True)
    p.add_argument('--regression', required=True)
    p.add_argument('--output', required=True)
    a=p.parse_args()
    audit={'passed':False,'reports':[],'errors':[]}
    try:
        baseline=json.loads((ROOT/'docs/verification/abi2_verification_baseline_d11.json').read_text())
        assert all(sha256_file(ROOT/e['path'])==e['sha256'] for e in baseline['files'])
        for kind,filename in [('unit',a.unit),('drain',a.drain),('early',a.early),('uvm',a.uvm),('regression',a.regression)]:
            path=Path(filename); report,_=check_report(path)
            assert report['passed'] and not report['changed_inputs'], kind
            entries=report['sources']+report.get('installed_inputs',[])
            assert all(sha256_file(Path(e['path']))==e['sha256'] for e in entries), kind+' changed inputs'
            runs=report['runs']
            assert len(runs)=={'unit':10,'drain':12,'early':2,'uvm':1,'regression':3}[kind]
            if kind=='early':
                assert {(r['mode'],r['first_resp']) for r in runs}=={(0,0),(0,1)}
                for run in runs:
                    f=run['first_resp']; expected=36 if f else 45
                    log=(path.parent/f'run_0_{f}.log').read_text(errors='replace')
                    assert run['passed'] and run['checks']==expected
                    assert log.count(f'READ_ID_CHARACTERIZATION_PASS mode=0 first={f} checks={expected} next_input_forwarded=1')==1
            if kind=='unit':
                assert {(r['mode'],r['first_resp']) for r in runs}=={(m,f) for m in range(6) for f in (0,1) if not(m<2 and f)}
                for run in runs:
                    m,f=run['mode'],run['first_resp']
                    expected=38+([0,3,15][m//2])*(1 if f else 4)
                    log=(path.parent/f'run_{m}_{f}.log').read_text(errors='replace')
                    assert run['passed'] and run['checks']==expected
                    assert log.count(f'D11_UNIT_PASS mode={m} first={f} checks={expected} terminal=1')==1
            if kind=='drain':
                assert {(r['window'],r['first_resp'],r['late_resp']) for r in runs}=={(w,f,r) for w in (0,1,2) for f in (0,1) for r in (0,2)}
                for run in runs:
                    w,f,r=run['window'],run['first_resp'],run['late_resp']
                    expected=(108 if w==0 else 106)-(45 if f else 0)
                    log=(path.parent/f'run_{w}_{f}_{r}.log').read_text(errors='replace')
                    assert run['passed'] and run['checks']==expected
                    assert log.count(f'D10_UNIT_PASS window={w} first={f} late_resp={r} checks={expected} terminal=1')==1
            if kind in ('uvm','regression'):
                assert {r['case'] for r in runs}==({'d11fault'} if kind=='uvm' else {'d10fault','missinglast','dualfault'})
                for run in runs:
                    stage=run['stage']
                    log=(path.parent/f"run_{run['seed']}_{run['case']}.log").read_text(errors='replace')
                    assert evaluate_uvm(log,stage['exit_code'],run['suite'],stage['timeout'])['passed']
                    assert (new_evidence if kind=='uvm' else old_evidence)(log,run['case'])
                    assert not SIM_ERROR_RE.search(log)
            audit['reports'].append({'kind':kind,'path':str(path.resolve()),'sha256':sha256_file(path),'runs':len(runs),'inputs':len(entries)})
        audit['passed']=True
    except Exception as exc:
        audit['errors'].append(f'{type(exc).__name__}: {exc}')
    Path(a.output).write_text(json.dumps(audit,indent=2)+'\n')
    print(json.dumps(audit,indent=2))
    return 0 if audit['passed'] else 1

if __name__=='__main__': raise SystemExit(main())
