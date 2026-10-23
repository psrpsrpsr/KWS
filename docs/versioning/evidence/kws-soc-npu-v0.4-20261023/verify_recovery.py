import hashlib,json,subprocess,sys
from pathlib import Path
root=Path(sys.argv[1]).resolve()
log=[]
def run(args):
    r=subprocess.run(args,cwd=root,capture_output=True,text=True,encoding='utf-8',errors='replace')
    log.append(dict(command=args,exit_code=r.returncode,output=r.stdout+r.stderr))
    print(r.stdout+r.stderr,flush=True)
    if r.returncode:raise RuntimeError(args)
parts=sorted((root/'releases/kws-soc-npu-v0.4-20261023').glob('part-*'))
for p in parts:
    run([sys.executable,'-B','tools/kws_revision_archive.py','restore','--archive-dir',str(p)])
    run([sys.executable,'-B','tools/kws_revision_archive.py','verify','--archive-dir',str(p),'--check-worktree'])
reports=[]
for path in sorted((root/'build').glob('kws-stream-rtl-20261023-*/report.json')):
    report=json.loads(path.read_text())
    for field,folder in [('source_hashes','source'),('fixture_hashes','fixture')]:
        for rel,digest in report.get(field,{}).items():
            p=path.parent/folder/rel
            assert p.is_file() and hashlib.sha256(p.read_bytes()).hexdigest()==digest,(path,field,rel)
    reports.append(dict(run=path.parent.name,status=report.get('status'),passed=report.get('passed')))
final=json.loads((root/'build/kws-stream-rtl-20261023-174526-97bae2db/report.json').read_text())
production=0
for rel,digest in final['source_hashes'].items():
    if rel.startswith(('rtl/','generated/')):
        assert hashlib.sha256((root/rel).read_bytes()).hexdigest()==digest,('Git production differs from final simulation',rel)
        production+=1
run([sys.executable,'-B','tools/gen_kws_soc_abi.py','--check'])
run([sys.executable,'-B','-m','unittest','-v','scripts.test_kws_runner_lifecycle.RunnerLifecycleTests.test_stream_include_directory_freezes_nested_headers'])
run(['E:/wenxian/mingw64/bin/gcc.exe','-std=c11','-Wall','-Wextra','-Werror','-fsyntax-only','sw/kws_soc_driver.c'])
run(['git','rev-parse','HEAD'])
result=dict(checkout=str(root),parts=len(parts),production_sources_matched=production,reports=reports,checks=log,all_passed=True,
    scope='Independent restore, original report source/fixture hashes, schema, nested include unit test and C syntax; no EDA rerun')
Path(sys.argv[2]).write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
print('RECOVERY PASS',len(reports),'reports',flush=True)
