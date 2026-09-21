"""Read-only D10 unit/UVM evidence audit against current captured inputs."""
import json
from pathlib import Path
import re
import sys
from run_abi2_uvm import sha256_file, SIM_ERROR_RE, evaluate_uvm
from run_abi2_uvm_d10 import evidence


def check_report(path):
    report=json.loads(Path(path).read_text())
    assert report['passed'] and not report['changed_inputs']
    inputs=report['sources']+report.get('installed_inputs',[])
    assert all(sha256_file(Path(e['path']))==e['sha256'] for e in inputs)
    for stage in report['stages']:
        log=Path(stage['log']).read_text(errors='replace')
        assert not stage['timeout'] and stage['exit_code'] in ((0,1) if stage['stage']=='version_xsim' else (0,))
        assert not SIM_ERROR_RE.search(log)
        if stage['stage'].startswith('version_'): assert 'v2021.1' in log
    return report,len(inputs)


def main():
    unit,nu=check_report(sys.argv[1]); uvm,nv=check_report(sys.argv[2])
    expected={(w,f,r) for w in (0,1,2) for f in (0,1) for r in (0,2)}
    assert len(unit['runs'])==12 and {(x['window'],x['first_resp'],x['late_resp']) for x in unit['runs']}==expected
    stages={s['stage']:s for s in unit['stages']}
    for run in unit['runs']:
        w,f,r=run['window'],run['first_resp'],run['late_resp']
        log=Path(stages[f'run_{w}_{f}_{r}']['log']).read_text(errors='replace')
        checks=(108 if w==0 else 106)-(45 if f else 0)
        assert run['passed'] and run['checks']==checks
        assert log.count(f'D10_RETAIN window={w} first={f} late_resp={r} wrong_beats=2 owner=1 ready=0')==1
        assert log.count(f'D10_UNIT_PASS window={w} first={f} late_resp={r} checks={checks} terminal=1')==1
    assert len(uvm['runs'])==3 and {x['case'] for x in uvm['runs']}=={'d10fault','missinglast','dualfault'}
    results=[]
    for run in uvm['runs']:
        s=run['stage']; log=Path(s['log']).read_text(errors='replace')
        verdict=evaluate_uvm(log,s['exit_code'],run['case'],s['timeout'])
        assert run['passed'] and verdict['passed'] and evidence(log,run['case'])
        results.append(dict(case=run['case'],counts=verdict['counts'],uvm=verdict['uvm']))
    print(json.dumps(dict(passed=True,unit_runs=12,unit_checks=sum(x['checks'] for x in unit['runs']),unit_inputs=nu,uvm_inputs=nv,uvm_runs=results),indent=2))


if __name__=='__main__': main()
