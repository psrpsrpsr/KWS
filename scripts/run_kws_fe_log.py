"""Log/requant scalar and PCM-to-INT8 operator-chain RTL regression."""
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
    ap.add_argument('--suite',choices=['all','arithmetic','chain'],default='all')
    ap.add_argument('--seeds',nargs='+',type=int,default=[1,7]);ap.add_argument('--audit',action='store_true');args=ap.parse_args()
    fixture=args.fixture.resolve();fr=json.loads((fixture/'report.json').read_text())
    if not fr['passed'] or any(sha256_file(fixture/n)!=h for n,h in fr['files'].items()): raise ValueError('fixture drift')
    for path,digest in fr['sources'].items():
        if sha256_file(Path(path))!=digest: raise ValueError('fixture generator/golden drift '+path)
    work=ROOT/'build'/('kws-fe-log-'+datetime.now().strftime('%Y%m%d-%H%M%S'));work.mkdir(exist_ok=False)
    for n,h in fr['files'].items():
        shutil.copyfile(fixture/n,work/n)
        if sha256_file(work/n)!=h: raise ValueError('fixture copy mismatch')
    benches={'arithmetic':'kws_fe_log_quant_tb','chain':'kws_fe_pcm_int8_tb'}
    suites=list(benches) if args.suite=='all' else [args.suite]
    sources=sorted((p for directory in ('rtl/v1/frontend','rtl/kws/frontend') for p in (ROOT/directory).glob('*.sv')))+[ROOT/'tb/v1/frontend'/(benches[s]+'.sv') for s in suites]
    watched=sources+list((p for directory in ('rtl/v1/frontend','rtl/kws/frontend') for p in (ROOT/directory).glob('*.svh')))+[Path(__file__),ROOT/'scripts/run_abi2_uvm.py',fixture/'report.json']
    protected=[p for folder in ('rtl/v1/abi2','rtl/v1/abi2_axi','tb/v1/abi2_uvm') for p in (ROOT/folder).rglob('*') if p.is_file()]
    report={'passed':False,'scope':'local PCM-to-INT8 RTL operators, not UVM/AXI/descriptor sequencer/classifier/STA',
      'started_utc':datetime.now(timezone.utc).isoformat(),'fixture':str(fixture),
      'source_sha256':{str(p):sha256_file(p) for p in watched},'protected_sha256':{str(p):sha256_file(p) for p in protected},
      'stages':[],'runs':[],'negative_checks':[]}
    def save(): (work/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    def stage(name,cmd,version=False,cwd=work,expected_failure=None):
        item,log=run_stage(cmd,cwd,name,900);report['stages'].append(item);save()
        bad=item['timeout'] or item['exit_code'] not in ((0,1) if version else (0,))
        if expected_failure:
            if item['timeout'] or log.count('Fatal:')!=1 or expected_failure not in log or '_PASS' in log or re.search(r'^ERROR:',log,re.M):
                raise RuntimeError('negative checker did not reject as expected: '+log[-2000:])
        elif bad or SIM_ERROR_RE.search(log) or 'cannot be opened for reading' in log: raise RuntimeError(name+': '+log[-3500:])
        if version and 'v2021.1' not in log: raise ValueError('tool version mismatch')
        return log
    def command(suite,seed=1):
        return [str(DEFAULT_BIN/'xsim.bat'),suite,'--R','--onerror','quit','--onfinish','quit','--nosignalhandlers','--sv_seed',str(seed),'--testplusarg',f'"SEED={seed}"']
    print('OUTPUT='+str(work),flush=True)
    try:
        for t in ('xvlog','xelab','xsim'): stage('version_'+t,[str(DEFAULT_BIN/(t+'.bat')),'--version'],True)
        stage('compile',[str(DEFAULT_BIN/'xvlog.bat'),'--sv','--include',str(ROOT),*[str(p) for p in sources]])
        for suite in suites:
            stage('elab_'+suite,[str(DEFAULT_BIN/'xelab.bat'),benches[suite],'--snapshot',suite,'--timescale','1ns/1ps','--mt','off'])
            for seed in args.seeds:
                log=stage(f'{suite}_{seed}',command(suite,seed))
                if suite=='arithmetic':
                    pattern=rf'FE_LOG_PASS checked={2*fr["log_vectors"]+30} flush=15 reset=15 stalls=(\d+) lut=4096 exponents=38 latency=21 invalid_latency=2 pending=0'
                else:
                    frames=fr['frames']
                    pattern=rf'FE_PCM_INT8_PASS chain_frames={frames} log_jobs={frames+23} abort=7 flush=7 reset=2 errors=7 byte_readbacks={(frames+23)*40} layout_bytes=8080 stalls=(\d+) pending=0'
                hits=re.findall(pattern,log)
                values=hits[0] if hits and isinstance(hits[0],tuple) else hits
                if len(hits)!=1 or not all(int(v)>0 for v in values): raise ValueError('missing/nonconserving PASS: '+log[-2000:])
                marker=next(line for line in log.splitlines() if '_PASS ' in line)
                report['runs'].append({'suite':suite,'seed':seed,'passed':True,'marker':marker,'log':str(work/(f'{suite}_{seed}.log'))});save()
                print(marker,flush=True)
        if args.audit:
            cases=[('arithmetic','log_output.mem','LOG oracle mismatch'),('chain','log_frame.mem','FRAME LOG oracle mismatch'),('chain','feature.mem','FEATURE oracle mismatch'),('arithmetic','log_counts.mem','invalid LOG counts')]
            for index,(suite,filename,message) in enumerate(cases):
                if suite not in suites: continue
                directory=work/f'negative_{index}';directory.mkdir()
                shutil.copytree(work/'xsim.dir',directory/'xsim.dir')
                for n in fr['files']: shutil.copyfile(fixture/n,directory/n)
                lines=(directory/filename).read_text().splitlines()
                if filename=='log_counts.mem': lines[1]='00000000'
                else: lines[0]=f'{int(lines[0],16)^1:0{len(lines[0])}x}'
                (directory/filename).write_text('\n'.join(lines)+'\n')
                stage('negative',command(suite),cwd=directory,expected_failure=message)
                report['negative_checks'].append({'case':filename,'passed':True,'expected_error':message,'directory':str(directory)});save()
        report['changed_sources']=[p for p,h in report['source_sha256'].items() if sha256_file(Path(p))!=h]
        report['changed_production']=[p for p,h in report['protected_sha256'].items() if sha256_file(Path(p))!=h]
        report['passed']=not report['changed_sources'] and not report['changed_production']
    except Exception as exc:report['failure']=repr(exc);print(exc,flush=True)
    report['finished_utc']=datetime.now(timezone.utc).isoformat();save()
    print(('PASS ' if report['passed'] else 'FAIL ')+str(work/'report.json'),flush=True)
    return 0 if report['passed'] else 1
if __name__=='__main__':sys.exit(main())
