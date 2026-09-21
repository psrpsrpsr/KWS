"""Re-evaluate D08 logs and current source hashes without modifying evidence."""
import json
from pathlib import Path
import sys
from run_abi2_uvm import sha256_file,SIM_ERROR_RE,evaluate_uvm
from run_abi2_uvm_config_flush import evidence
from run_abi2_uvm_d08_selftest import expected_rejection
from run_abi2_uvm_d08_metadata_guard import evidence as guard_evidence
from run_abi2_uvm_dual_fault import evidence as dual_evidence

def check_stages(report):
    for s in report['stages']:
        log=Path(s['log']).read_text(errors='replace')
        assert not s['timeout'] and s['exit_code'] in ((0,1) if s['stage']=='version_xsim' else (0,))
        assert not SIM_ERROR_RE.search(log)
        if s['stage'].startswith('version_'): assert 'v2021.1' in log

def main():
    p=Path(sys.argv[1]).resolve(); r=json.loads(p.read_text())
    assert r['passed'] and not r['changed_inputs']
    entries=r['sources']+r['installed_inputs']
    assert all(sha256_file(Path(e['path']))==e['sha256'] for e in entries)
    for s in r['stages']:
        log=Path(s['log']).read_text(errors='replace')
        assert not s['timeout'] and s['exit_code'] in ((0,1) if s['stage']=='version_xsim' else (0,))
        assert not SIM_ERROR_RE.search(log)
        if s['stage'].startswith('version_'): assert 'v2021.1' in log
    assert len(r['runs'])==4 and {v['case'] for v in r['runs']}=={'pre','post','visible','metadata'}
    results=[]
    for v in r['runs']:
        s=v['stage']; log=Path(s['log']).read_text(errors='replace')
        verdict=evaluate_uvm(log,s['exit_code'],'d08',s['timeout'])
        assert v['passed'] and verdict['passed'] and evidence(log,v['case'])
        results.append({'case':v['case'],'counts':verdict['counts'],'uvm':verdict['uvm']})
    output={'passed':True,'report':str(p),'unchanged_inputs':len(entries),'runs':results}
    if len(sys.argv)>2:
        path=Path(sys.argv[2]).resolve(); unit=json.loads(path.read_text())
        assert unit['passed'] and not unit['changed_inputs']
        check_stages(unit)
        inputs=unit['sources']+unit['installed_inputs']
        assert all(sha256_file(Path(e['path']))==e['sha256'] for e in inputs)
        assert len(unit['runs'])==2 and {v['negative'] for v in unit['runs']}=={None,'wrong_target'}
        for v in unit['runs']:
            s=v['stage']; log=Path(s['log']).read_text(errors='replace')
            verdict=evaluate_uvm(log,s['exit_code'],'d08self',s['timeout'])
            assert v['harness_passed']
            assert expected_rejection(log,verdict,'D08_TARGET',s['timeout']) if v['negative'] else verdict['passed']
            assert log.count('ABI2_D08_SELFTEST cases=4 cancelled=4 duplicate_commit=0')==1
        output['selftest']={'report':str(path),'unchanged_inputs':len(inputs),'positive_scenarios':4,'negative_runs':1}
    for arg,key,suite,predicate in zip(sys.argv[3:],('metadata_guard','unapproved_characterization'),('d08','dualfault'),(guard_evidence,dual_evidence)):
        path=Path(arg).resolve(); extra=json.loads(path.read_text())
        assert extra['passed'] and not extra['changed_inputs'] and len(extra['runs'])==1
        check_stages(extra)
        inputs=extra['sources']+extra['installed_inputs']
        assert all(sha256_file(Path(e['path']))==e['sha256'] for e in inputs)
        run=extra['runs'][0]; s=run['stage']; log=Path(s['log']).read_text(errors='replace')
        verdict=evaluate_uvm(log,s['exit_code'],suite,s['timeout'])
        assert run['passed'] and verdict['passed'] and predicate(log,run['case'])
        output[key]={'report':str(path),'unchanged_inputs':len(inputs),'verdict':verdict}
    print(json.dumps(output,indent=2))

if __name__=='__main__': main()
