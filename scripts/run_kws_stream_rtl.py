#!/usr/bin/env python3
"""Snapshot, compile and run stream RTL benches with XSim, one process at a time."""
from __future__ import annotations
import argparse, hashlib, json, re, shutil, subprocess, time, uuid
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]

def sha(path): return hashlib.sha256(path.read_bytes()).hexdigest()

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--filelist',default='rtl/v1/stream/files.f')
    p.add_argument('--top',action='append',required=True)
    p.add_argument('--fixture',default='build/kws_stream_v1')
    p.add_argument('--timeout',type=int,default=1800)
    p.add_argument('--seed',type=int,default=1)
    p.add_argument('--plusarg',action='append',default=[])
    p.add_argument('--xsim-bin',default='E:/vivado2021.1/Vivado/2021.1/bin')
    p.add_argument('--compile-only',action='store_true')
    args=p.parse_args()
    out=ROOT/'build'/('kws-stream-rtl-'+time.strftime('%Y%m%d-%H%M%S')+'-'+uuid.uuid4().hex[:8])
    snap=out/'source';snap.mkdir(parents=True)
    sources=[]
    def freeze(rel):
        rel=rel.replace('\\','/')
        path=(ROOT/rel).resolve();path.relative_to(ROOT)
        target=snap/rel
        if target.exists(): return
        target.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(path,target)
        for inc in re.findall(r'`include\s+"([^"]+)"',path.read_text(encoding='utf-8-sig')):
            found=ROOT/inc
            if not found.exists(): found=path.parent/inc
            freeze(found.relative_to(ROOT).as_posix())
    for line in (ROOT/args.filelist).read_text().splitlines():
        rel=line.strip()
        if not rel or rel.startswith(('#','//')):continue
        if rel not in sources:sources.append(rel);freeze(rel)
    fixture=(ROOT/args.fixture).resolve()
    if fixture.is_dir(): shutil.copytree(fixture,out/'fixture')
    commands=[];report={'source_hashes':{str(f.relative_to(snap)):sha(f) for f in snap.rglob('*') if f.is_file()},'seed':args.seed,'runs':[],'passed':False}
    def run(tool,opts,timeout):
        command=[str(Path(args.xsim_bin)/(tool+'.bat')),*opts]
        commands.append(command)
        result=subprocess.run(command,cwd=out,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,errors='replace',timeout=timeout)
        log=out/(str(len(commands)).zfill(2)+'-'+tool+'.log');log.write_text(result.stdout,encoding='utf-8')
        if result.returncode: raise RuntimeError(f'{tool} exit {result.returncode}: {log}\n'+result.stdout[-3000:])
        return result.stdout
    try:
        run('xvlog',['--sv','-i',str(snap),*[str(snap/s) for s in sources]],300)
        for top in args.top:
            run('xelab',[top,'-s',top+'_snapshot','--debug','typical','--timescale','1ns/1ps','--mt','2'],600)
            if args.compile_only:
                report['runs'].append({'top':top,'compiled':True,'executed':False});continue
            plusargs=['FIXTURE='+str(out/'fixture').replace('\\','/'),'FIXTURE_DIR='+str(out/'fixture').replace('\\','/'),'SEED='+str(args.seed),*args.plusarg]
            text=run('xsim',[top+'_snapshot','-runall','--onerror','quit','--onfinish','quit','--nosignalhandlers',*[v for a in plusargs for v in ('-testplusarg','"'+a+'"')]],args.timeout)
            marker=top+' PASS'
            if marker not in text or re.search(r'(?im)^\s*(fatal|error):|\$fatal',text):raise RuntimeError(f'{top}: missing PASS or simulator failure\n'+text[-3000:])
            report['runs'].append({'top':top,'compiled':True,'executed':True,'pass_marker':marker})
            print('[PASS]',top,flush=True)
        report['passed']=True
    except (OSError,RuntimeError,subprocess.TimeoutExpired) as exc:
        report['error']=str(exc);print('[FAIL]',exc,flush=True)
    report['commands']=commands
    report['fixture_hashes']={str(f.relative_to(out/'fixture')):sha(f) for f in (out/'fixture').rglob('*') if f.is_file()}
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print('REPORT',out/'report.json',flush=True)
    return 0 if report['passed'] else 1

if __name__=='__main__':raise SystemExit(main())
