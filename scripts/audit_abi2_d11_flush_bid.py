"""D11 common-flush acceptance and separately labelled BID characterization."""
import argparse
import json
from pathlib import Path
from audit_abi2_d10 import check_report
from run_abi2_uvm import ROOT,sha256_file,evaluate_uvm
from run_abi2_uvm_d11_flush import evidence

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--flush',required=True)
    p.add_argument('--bid-probe',required=True)
    p.add_argument('--output',required=True)
    a=p.parse_args()
    out={'passed':False,'scope':'D11 flush acceptance; BID observations are not approved recovery semantics','errors':[]}
    try:
        baseline=json.loads((ROOT/'docs/verification/abi2_verification_baseline_d11.json').read_text())
        assert all(sha256_file(ROOT/e['path'])==e['sha256'] for e in baseline['files'])
        flush,nf=check_report(a.flush); bid,nb=check_report(a.bid_probe)
        assert len(flush['runs'])==1
        run=flush['runs'][0]; s=run['stage']; log=Path(s['log']).read_text(errors='replace')
        verdict=evaluate_uvm(log,s['exit_code'],'d11flush',s['timeout'])
        assert run['case']=='d11flush' and run['passed'] and verdict['passed'] and evidence(log,'d11flush')
        assert 'UNAPPROVED BID' in bid['scope']
        assert len(bid['runs'])==6 and {(r['split'],r['bresp'],r['core_done']) for r in bid['runs']}=={(sp,r,c) for sp in (0,1) for r in (0,2) for c in (0,1) if not(sp and c)}
        stages={s['stage']:s for s in bid['stages']}
        for r in bid['runs']:
            sp,resp,c=r['split'],r['bresp'],r['core_done']
            log=Path(stages[f'run_{sp}_{resp}_{c}']['log']).read_text(errors='replace')
            assert r['passed'] and r['checks']>0
            assert log.count(f'BID_RELEASE split={sp} resp={resp} core_done={c} detail=24 owner=0 ready=1 terminal=1')==1
            assert log.count(f"BID_CHARACTERIZATION_PASS split={sp} resp={resp} core_done={c} checks={r['checks']} stale_b_accepted=1 terminal=2")==1
        out.update(passed=True,baseline_files=len(baseline['files']),flush_inputs=nf,flush_verdict=verdict,bid_inputs=nb,bid_probe_runs=6,bid_probe_checks=sum(r['checks'] for r in bid['runs']),reports=[dict(path=str(Path(p).resolve()),sha256=sha256_file(Path(p))) for p in (a.flush,a.bid_probe)])
    except Exception as e: out['errors'].append(f'{type(e).__name__}: {e}')
    Path(a.output).write_text(json.dumps(out,indent=2)+'\n')
    print(json.dumps(out,indent=2))
    return 0 if out['passed'] else 1

if __name__=='__main__': raise SystemExit(main())
