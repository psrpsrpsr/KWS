"""Audit completed FE regression and prove checkers reject damaged fixtures."""
from datetime import datetime
import argparse
import json
from pathlib import Path
import re
import shutil
import sys
from run_abi2_uvm import ROOT,DEFAULT_BIN,run_stage,sha256_file

def main():
    ap=argparse.ArgumentParser();ap.add_argument('--run',type=Path,required=True);args=ap.parse_args()
    run=args.run.resolve();r=json.loads((run/'report.json').read_text())
    if not r['passed'] or len(r['runs'])!=6 or {(x['suite'],x['seed']) for x in r['runs']}!={(s,k) for s in ('arithmetic','memory','frame') for k in (1,7)}:
        raise ValueError('incomplete positive regression')
    for group in ('source_sha256','protected_sha256'):
        if any(sha256_file(Path(p))!=h for p,h in r[group].items()): raise ValueError('source baseline drift')
    fixture=Path(r['fixture']);fr=json.loads((fixture/'report.json').read_text())
    for name,h in fr['files'].items():
        if sha256_file(run/name)!=h or sha256_file(fixture/name)!=h: raise ValueError('positive fixture drift')
    positive=[]
    for item in r['runs']:
        log=Path(item['log']).read_text(errors='replace')
        if re.search(r'^(Fatal:|ERROR:|Error:)',log,re.M) or 'cannot be opened' in log: raise ValueError('positive log error')
        lines=re.findall(r'^FE_(?:ARITH|MEMORY|FRAME)_PASS .+$',log,re.M)
        if len(lines)!=1 or 'pending=0' not in lines[0]: raise ValueError('missing/duplicate result')
        positive.append({'suite':item['suite'],'seed':item['seed'],'marker':lines[0],'log_sha256':sha256_file(Path(item['log']))})
    out=ROOT/'build'/('kws-fe-checker-audit-'+datetime.now().strftime('%Y%m%d-%H%M%S'));out.mkdir(exist_ok=False)
    report={'passed':False,'positive_report_sha256':sha256_file(run/'report.json'),
      'scope':'local SV checker/evidence self-test, not UVM or RTL numerical rerun qualification',
      'sources':{str(Path(__file__)):sha256_file(Path(__file__)),str(ROOT/'scripts/run_abi2_uvm.py'):sha256_file(ROOT/'scripts/run_abi2_uvm.py')},
      'positive_runs':positive,'negative_runs':[]}
    print('OUTPUT='+str(out),flush=True)
    try:
        cases=[('mul_oracle','arithmetic','mul_out.mem',0,'MUL oracle mismatch'),
               ('rne_oracle','arithmetic','rne_out.mem',0,'RNE oracle mismatch'),
               ('window_oracle','frame','window.mem',0,'window oracle mismatch'),
               ('zero_count','arithmetic','counts.mem',1,'invalid/unloaded vector counts')]
        for name,snapshot,filename,index,expected in cases:
            work=out/name;work.mkdir()
            shutil.copytree(run/'xsim.dir',work/'xsim.dir')
            for p in fixture.glob('*.mem'): shutil.copyfile(p,work/p.name)
            target=work/filename;lines=target.read_text().splitlines()
            lines[index]=('0'*len(lines[index])) if name=='zero_count' else f'{int(lines[index],16)^1:0{len(lines[index])}x}'
            target.write_text('\n'.join(lines)+'\n')
            item,log=run_stage([str(DEFAULT_BIN/'xsim.bat'),snapshot,'--R','--onerror','quit','--onfinish','quit',
                               '--nosignalhandlers','--sv_seed','1'],work,'negative',180)
            messages=re.findall(r'^Fatal:\s*(.+)$',log,re.M)
            passed=(not item['timeout'] and len(messages)==1 and expected in messages[0]
                    and not re.search(r'^FE_.*_PASS',log,re.M) and not re.search(r'^(ERROR:|Error:)',log,re.M))
            report['negative_runs'].append({'case':name,'expected':expected,'passed':passed,'fatal_messages':messages,**item})
            if not passed: raise ValueError('negative checker did not reject as expected: '+log[-2500:])
        report['passed']=True
    except Exception as exc: report['failure']=repr(exc);print(exc,flush=True)
    finally: (out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    print(('PASS ' if report['passed'] else 'FAIL ')+str(out/'report.json'),flush=True)
    return 0 if report['passed'] else 1
if __name__=='__main__': sys.exit(main())
