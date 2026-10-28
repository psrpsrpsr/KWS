"""Reproducible V3 schema, integration and host checks (no EDA PASS implied)."""
import argparse,hashlib,json,subprocess,sys,time
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--out',type=Path,required=True)
 p.add_argument('--gcc',default='gcc');a=p.parse_args();a.out.mkdir(parents=True,exist_ok=False)
 py=[sys.executable,'-X','utf8','-B']
 commands=[py+['tools/gen_kws_macro_profiles.py','--check'],py+['tools/gen_kws_soc_abi.py','--check'],
  py+['tools/build_kws_soc_manifests.py','--check'],
  py+['-m','unittest','tools.test_lower_kws_w8a8','tools.test_compile_kws_w8a8',
   'tools.test_export_kws_w8a8_rtl_fixture','tools.test_kws_stream_schedule',
   'tools.test_kws_stream_causal','scripts.test_kws_runner_lifecycle'],
  py+['tools/str1_ram_ledger.py','--output',str(a.out/'ram.json')],
  [a.gcc,'-std=c11','-Wall','-Wextra','-Werror','-Isw/include','tests/v3_model_loader_test.c',
   'sw/kws_soc_driver.c','-o',str(a.out/'model_loader.exe')],
  [str((a.out/'model_loader.exe').resolve())],
  [a.gcc,'-std=c11','-Wall','-Wextra','-Werror','-Isw/include','tests/str1_driver_test.c',
   'sw/kws_stream_host.c','sw/kws_soc_driver.c','-o',str(a.out/'host.exe')],
  [str((a.out/'host.exe').resolve())]]
 runs=[]
 for i,c in enumerate(commands):
  t=time.monotonic();r=subprocess.run(c,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
  log=a.out/f'{i+1:02d}.log';log.write_bytes(r.stdout)
  runs.append(dict(command=c,returncode=r.returncode,seconds=time.monotonic()-t,
   log=log.name,sha256=hashlib.sha256(r.stdout).hexdigest()))
  print('PASS' if r.returncode==0 else 'FAIL',c[0],c[1:4],flush=True)
  if r.returncode:break
 sources={}
 for base in ('rtl/v1','rtl/kws','generated','spec','sw','tools','scripts','tests'):
  for f in (ROOT/base).rglob('*'):
   if f.is_file() and f.suffix in ('.sv','.svh','.f','.py','.c','.h','.json'):
    sources[f.relative_to(ROOT).as_posix()]=hashlib.sha256(f.read_bytes()).hexdigest()
 passed=len(runs)==len(commands) and all(x['returncode']==0 for x in runs)
 (a.out/'report.json').write_text(json.dumps(dict(passed=passed,runs=runs,source_sha256=sources),indent=2)+'\n')
 return 0 if passed else 1
if __name__=='__main__':raise SystemExit(main())
