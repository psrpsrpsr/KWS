"""Read-only source and log re-evaluation for write-abort / missing-last runs."""
import json
from pathlib import Path
import sys
from run_abi2_uvm import sha256_file, SIM_ERROR_RE, evaluate_uvm
from abi2_write_abort_evidence import evidence as write_evidence
from run_abi2_uvm_missing_last import evidence as missing_evidence
from run_abi2_uvm_read_error import evidence as read_evidence
from run_abi2_uvm_write_error import evidence as write_error_evidence
from run_abi2_uvm_missing_flush import evidence as flush_evidence
from run_abi2_uvm_write_actual import NEGATIVES, expected_rejection

def main():
    summaries=[]
    for arg in sys.argv[1:]:
        path=Path(arg).resolve(); report=json.loads(path.read_text())
        assert report['passed'] and not report.get('changed_inputs'), 'failed/changed report'
        inputs=report['sources']+report['installed_inputs']
        assert all(sha256_file(Path(e['path']))==e['sha256'] for e in inputs), 'input drift'
        for stage in report['stages']:
            log=Path(stage['log']).read_text(errors='replace')
            allowed=(0,1) if stage['stage']=='version_xsim' else (0,)
            assert not stage['timeout'] and stage['exit_code'] in allowed and not SIM_ERROR_RE.search(log)
            if stage['stage'].startswith('version_'): assert 'v2021.1' in log
        if report.get('suite')=='writeactual':
            positives=[r for r in report['runs'] if r['negative'] is None]
            negatives=[r for r in report['runs'] if r['negative'] is not None]
            assert len(positives)==6 and len(negatives)==10
            assert {r['negative'] for r in negatives}==set(NEGATIVES)
            assert {r['scenario'] for r in positives}=={'irq_before_csr','aw','split','aw_csr','split_csr','csr_before_irq'}
            for run in report['runs']:
                stage=run['stage']; log=Path(stage['log']).read_text(errors='replace')
                verdict=evaluate_uvm(log,stage['exit_code'],'writeactual',stage['timeout'])
                ok=expected_rejection(log,verdict,NEGATIVES[run['negative']],stage['timeout']) if run['negative'] else verdict['passed']
                assert ok and run['harness_passed']
            summaries.append({'report':str(path),'unchanged_inputs':len(inputs),'positive':6,'precisely_rejected_negative':10})
            continue
        cases=[r['case'] for r in report['runs']]
        assert sorted(cases) in (['aw','split','w'],['missinglast'],['readerror'],['writeerror'],['missingflush']), 'incomplete scenarios'
        runs=[]
        for run in report['runs']:
            stage=run['stage']; log=Path(stage['log']).read_text(errors='replace')
            verdict=evaluate_uvm(log,stage['exit_code'],run['suite'],stage['timeout'])
            predicate={'missinglast':missing_evidence,'readerror':read_evidence,
                       'writeerror':write_error_evidence,'missingflush':flush_evidence}.get(run['case'],write_evidence)
            assert run['passed'] and verdict['passed'] and predicate(log,run['case'])
            runs.append({'case':run['case'],'counts':verdict['counts'],'uvm':verdict['uvm']})
        summaries.append({'report':str(path),'unchanged_inputs':len(inputs),'runs':runs})
    assert summaries, 'no reports'
    print(json.dumps({'passed':True,'reports':summaries},indent=2))

if __name__=='__main__': main()
