"""Recheck immutable inputs and exact config/preflight DUT and selftest logs."""
import argparse
import json
from pathlib import Path
from audit_abi2_d10 import check_report
from run_abi2_uvm import evaluate_uvm, expected_rejection, sha256_file
from run_abi2_uvm_commit_reject import evidence as commit_evidence
from run_abi2_uvm_preflight import evidence as preflight_evidence
from run_abi2_uvm_preflight_selftest import evidence as self_evidence, CASES

def main():
    p=argparse.ArgumentParser(description=__doc__)
    for key in ('commit','preflight','selftest','output'): p.add_argument('--'+key,required=True)
    a=p.parse_args(); result={'passed':False,'reports':[],'errors':[]}
    try:
        for kind,fn in [('commit',commit_evidence),('preflight',preflight_evidence),('selftest',self_evidence)]:
            path=Path(getattr(a,kind)); report,n=check_report(path); runs=report['runs']
            assert len(runs)==(12 if kind=='selftest' else 1)
            assert {r['case'] for r in runs}==(set(CASES) if kind=='selftest' else {'commitreject' if kind=='commit' else 'preflight'})
            for r in runs:
                s=r['stage']; log=Path(s['log']).read_text(errors='replace')
                v=evaluate_uvm(log,s['exit_code'],r['suite'],s['timeout'])
                if kind=='selftest' and r['case']!='positive':
                    checker='PREF_ACTUAL' if r['case'] in ('detail','index','axi') else 'PREF_BIND'
                    assert expected_rejection(log,v,checker,s['timeout'])
                else: assert v['passed']
                assert r['passed'] and fn(log,r['case'])
            result['reports'].append({'kind':kind,'path':str(path.resolve()),'sha256':sha256_file(path),'runs':len(runs),'inputs':n})
        result['passed']=True
    except Exception as exc: result['errors'].append(f'{type(exc).__name__}: {exc}')
    Path(a.output).write_text(json.dumps(result,indent=2)+'\n'); print(json.dumps(result,indent=2))
    return 0 if result['passed'] else 1

if __name__=='__main__': raise SystemExit(main())
