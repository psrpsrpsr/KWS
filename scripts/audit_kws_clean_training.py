"""Audit two independently run smoke directories, including exact state replay."""
import argparse
from datetime import datetime
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from tools.kws_clean_dataset import file_sha


def main():
    p=argparse.ArgumentParser(); p.add_argument('runs',type=Path,nargs=2); args=p.parse_args()
    out=ROOT/'build'/('kws-clean-training-audit-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(parents=True,exist_ok=False)
    report={'passed':False,'source_sha256':file_sha(Path(__file__))}
    try:
        scratch=(out/'temporary').resolve(); scratch.mkdir()
        if not scratch.is_relative_to(ROOT/'build'): raise ValueError('temporary path escapes build')
        env={**os.environ,'TMP':str(scratch),'TEMP':str(scratch)}
        unit=subprocess.run([sys.executable,'-B',str(ROOT/'scripts/test_kws_clean_execution.py')],
                            cwd=ROOT,capture_output=True,text=True,timeout=120,env=env)
        (out/'unit_tests.log').write_text(unit.stdout+unit.stderr,encoding='utf-8')
        if unit.returncode: raise ValueError('execution-layer unit tests failed')
        prep=subprocess.run([sys.executable,'-B',str(ROOT/'scripts/test_kws_fe_preparation.py')],
                            cwd=ROOT,capture_output=True,text=True,timeout=120,env=env)
        (out/'preparation_tests.log').write_text(prep.stdout+prep.stderr,encoding='utf-8')
        if prep.returncode: raise ValueError('preparation regression failed')
        runs=[]
        for directory in args.runs:
            r=json.loads((directory/'report.json').read_text(encoding='utf-8'))
            if not r['passed'] or r['mode']!='smoke' or r['model_qualified']:
                raise ValueError('not a successful unqualified smoke')
            if r['audio_reads']['test']!=0 or r['provenance']['parent_checkpoint_sha256'] is not None:
                raise ValueError('test or checkpoint contamination')
            for path,h in r['provenance']['source_sha256'].items():
                if file_sha(path)!=h: raise ValueError('source drift after smoke')
            for name,h in r['artifacts_sha256'].items():
                if file_sha(directory/name)!=h: raise ValueError('smoke artifact drift')
            if not r['checkpoint_replay_exact'] or r['optimizer_steps']!=4:
                raise ValueError('smoke optimizer/reload contract failed')
            runs.append(r)
        for key in ('initial_state_sha256','final_state_sha256','best_state_sha256','history'):
            if runs[0][key]!=runs[1][key]: raise ValueError('deterministic replay mismatch: '+key)
        report.update(passed=True,runs=[str(x.resolve()) for x in args.runs],
            run_report_sha256=[file_sha(x/'report.json') for x in args.runs],
            execution_test_source_sha256=file_sha(ROOT/'scripts/test_kws_clean_execution.py'),
            exact_repeated_initial_final_best_states=True,exact_repeated_history=True,
            test_audio_reads=0,qualification='training infrastructure smoke only; not trained teacher approval')
    except Exception as exc:
        report['error']=repr(exc)
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print(out); print(json.dumps(report,indent=2))
    return 0 if report['passed'] else 1


if __name__=='__main__': raise SystemExit(main())
