"""Recompute functional closure from raw passing logs; verify all source/DB hashes."""
import argparse,json
from pathlib import Path
import run_abi2_uvm_coverage  # installs the additional current-source cases
from run_abi2_uvm_exception import CASES,evidence
from run_abi2_uvm import evaluate_uvm,sha256_file
from tools.abi2_functional_coverage import parse,aggregate
from tools.abi2_coverage_provenance import validate_seed

def audit(path):
    r=json.loads(path.read_text())
    assert r['passed'], 'campaign did not pass'
    planned=[(x['case'],x['seed']) for x in r.get('selected_runs',[]) ]
    actual=[(x['case'],x['seed']) for x in r['runs']]
    if planned:
        assert len(set(planned))==len(planned) and sorted(planned)==sorted(actual), 'missing/duplicate case/seed'
    else:
        assert sorted(r['selected_cases'])==sorted(x['case'] for x in r['runs']), 'missing/duplicate case'
    assert len(set(r['selected_cases']))==len(r['selected_cases'])
    for e in r['sources']+r['installed_inputs']:
        assert sha256_file(Path(e['path']))==e['sha256'], 'changed source: '+e['path']
    for snapshot in r.get('compiled_snapshots',[]):
        assert snapshot['files'], 'missing snapshot inventory'
        for e in snapshot['files']:
            assert e['bytes']>0 and sha256_file(Path(e['path']))==e['sha256'], 'changed compiled snapshot: '+e['path']
    for row in r['runs']:
        assert row['case'] in CASES
        s=row['stage'];log=Path(s['log']).read_text(errors='replace')
        v=evaluate_uvm(log,s['exit_code'],row['suite'],s['timeout'])
        assert v==row['verdict'] and v['passed'] and evidence(log,row['case'])
        assert parse(log)==row['functional_coverage']
        validate_seed(s['command'],row['seed'],log,row['case'].startswith('covbp_'))
        if r.get('required_named_groups'):
            assert row['functional_coverage']['named_groups_status']=='native_verified', 'missing required native groups'
        assert len(row['coverage_databases'])==(1 if r.get('coverage_mode')=='functional' else 2)
        for e in row['coverage_databases']:
            assert e['bytes']>0 and sha256_file(Path(e['path']))==e['sha256'], 'coverage DB changed'
    result=aggregate(r['runs'])
    assert result==r['functional_coverage']
    return dict(passed=True,report=str(path.resolve()),report_sha256=sha256_file(path),
                tests=len(r['runs']),functional_hit=result['hit'],functional_total=result['total'],
                native_code_percent=None,missing=result['missing'])

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('report',type=Path)
    a=p.parse_args();result=audit(a.report)
    out=a.report.with_name('functional_audit.json');out.write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({k:v for k,v in result.items() if k!='missing'},indent=2))
if __name__=='__main__':main()
