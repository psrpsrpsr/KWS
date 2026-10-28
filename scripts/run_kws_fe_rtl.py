"""Isolated FE local-RTL regression, XSim 2021.1, independent of ABI2 UVM."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import shutil
import sys
from run_abi2_uvm import ROOT,DEFAULT_BIN,run_stage,sha256_file,SIM_ERROR_RE

def main():
    ap=argparse.ArgumentParser();ap.add_argument('--fixture',type=Path,required=True)
    ap.add_argument('--suite',choices=['all','arithmetic','frame','memory'],default='all')
    ap.add_argument('--seeds',nargs='+',type=int,default=[1,7]);args=ap.parse_args()
    fixture=args.fixture.resolve(); fr=json.loads((fixture/'report.json').read_text())
    if not fr['passed'] or any(sha256_file(fixture/n)!=h for n,h in fr['files'].items()): raise ValueError('fixture drift')
    work=ROOT/'build'/('kws-fe-rtl-'+datetime.now().strftime('%Y%m%d-%H%M%S'));work.mkdir(exist_ok=False)
    for n,h in fr['files'].items():
        shutil.copyfile(fixture/n,work/n)
        if sha256_file(work/n)!=h: raise ValueError('fixture copy mismatch')
    files=sorted((p for directory in ('rtl/v1/frontend','rtl/kws/frontend') for p in (ROOT/directory).glob('*.sv')))
    benches={'arithmetic':'kws_fe_arithmetic_tb','memory':'kws_fe_memory_tb','frame':'kws_fe_frame_win_tb'}
    suites=list(benches) if args.suite=='all' else [args.suite]
    files += [ROOT/'tb/v1/frontend'/(benches[s]+'.sv') for s in suites]
    watched=files+[ROOT/'rtl/kws/frontend/kws_fe_hamming_table.svh',Path(__file__),ROOT/'scripts/run_abi2_uvm.py',fixture/'report.json']
    # Protect production paths, including pre-existing user modifications.
    protected=[p for folder in ('rtl/v1/abi2','rtl/v1/abi2_axi','tb/v1/abi2_uvm') for p in (ROOT/folder).rglob('*') if p.is_file()]
    report={'passed':False,'scope':'local synthesizable FE RTL; not UVM, FFT, AXI, full frontend or STA',
      'started_utc':datetime.now(timezone.utc).isoformat(),'fixture':str(fixture),'fixture_report_sha256':sha256_file(fixture/'report.json'),
      'source_sha256':{str(p):sha256_file(p) for p in watched},'protected_sha256':{str(p):sha256_file(p) for p in protected},
      'stages':[],'runs':[]}
    def save(): (work/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    def stage(name,cmd,version=False):
        item,log=run_stage(cmd,work,name,900);report['stages'].append(item);save()
        if item['timeout'] or item['exit_code'] not in ((0,1) if version else (0,)) or SIM_ERROR_RE.search(log) or 'cannot be opened for reading' in log:
            raise RuntimeError(name+': '+log[-3500:])
        if version and 'v2021.1' not in log: raise ValueError('tool version mismatch')
        return log
    print('OUTPUT='+str(work),flush=True)
    try:
        for t in ('xvlog','xelab','xsim'): stage('version_'+t,[str(DEFAULT_BIN/(t+'.bat')),'--version'],True)
        stage('compile',[str(DEFAULT_BIN/'xvlog.bat'),'--sv','--include',str(ROOT),*[str(p) for p in files]])
        for suite in suites:
            top=benches[suite];stage('elab_'+suite,[str(DEFAULT_BIN/'xelab.bat'),top,'--snapshot',suite,'--timescale','1ns/1ps','--mt','off'])
            for seed in args.seeds:
                cmd=[str(DEFAULT_BIN/'xsim.bat'),suite,'--R','--onerror','quit','--onfinish','quit','--nosignalhandlers',
                     '--sv_seed',str(seed),'--testplusarg',f'"SEED={seed}"']
                log=stage(f'{suite}_{seed}',cmd)
                if suite=='arithmetic':
                    marker=f"FE_ARITH_PASS mul={3*fr['mul_vectors']} rne={3*fr['rne_vectors']} flush=1 reset=1 pending=0"
                    passed=log.count(marker)==1
                elif suite=='memory':
                    passed=log.count('FE_MEMORY_PASS checks=18 flush=1 reset=1 pending=0')==1
                else:
                    matches=re.findall(r'FE_FRAME_PASS frames=1235 abort=9 flush=9 errors=5 readbacks=18944 reads=(\d+) writes=(\d+) acks=(\d+) pending=0',log)
                    passed=len(matches)==1 and all(int(v)>0 for v in matches[0])
                if not passed: raise ValueError('missing/nonconserving PASS: '+log[-2000:])
                report['runs'].append({'suite':suite,'seed':seed,'passed':True,'log':str(work/(f'{suite}_{seed}.log'))});save()
        report['changed_sources']=[p for p,h in report['source_sha256'].items() if sha256_file(Path(p))!=h]
        report['changed_production']=[p for p,h in report['protected_sha256'].items() if sha256_file(Path(p))!=h]
        report['passed']=not report['changed_sources'] and not report['changed_production']
    except Exception as exc: report['failure']=repr(exc);print(exc,flush=True)
    report['finished_utc']=datetime.now(timezone.utc).isoformat();save()
    print(('PASS ' if report['passed'] else 'FAIL ')+str(work/'report.json'),flush=True)
    return 0 if report['passed'] else 1
if __name__=='__main__': sys.exit(main())
