"""Read supplied SoC manifests and produce a source-bound NPU replacement audit."""
import argparse
import hashlib
import json
from pathlib import Path

def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--soc',type=Path,default=Path('soc/pulp_npu_v2'))
    p.add_argument('--output',type=Path,default=Path('build/kws_soc_v1/soc_audit'))
    a=p.parse_args();a.output.mkdir(parents=True,exist_ok=True)
    report={}
    for kind in ['rtl','sim']:
        path=a.soc/(kind+'.json');groups=json.loads(path.read_text())
        files=[f for g in groups for f in g['files']]
        text=(a.soc/(kind+'.sources.txt')).read_text().splitlines()
        missing=[f for f in files if not(a.soc/f).is_file()]
        report[kind]={'groups':len(groups),'files':len(files),'unique_files':len(set(files)),
          'missing':missing,'text_order_matches':text==files,
          'defines':sorted({str(d) for g in groups for d in g['defines']}),
          'include_dirs':sorted({d for g in groups for d in g['incdirs']}),
          'manifest_sha256':sha(path),'source_hashes':{f:sha(a.soc/f) for f in files if (a.soc/f).is_file()}}
        # Preserve surrounding sources/order and support both the original
        # legacy input and the now-active canonical CAF1 manifest.
        root_files=Path('rtl/v1/soc/files.f').read_text().splitlines()
        overlay=[];inserted=any(f.endswith('../../rtl/v1/soc/abi2_kws_axi_top.sv') for f in files)
        report[kind]['canonical_caf1_selected']=inserted
        for f in files:
            old='pulpissimo/working_dir/npu_v1/' in f
            if old and not inserted:
                overlay+=root_files;inserted=True
            if not old or f.endswith('/abi2_kws_pulp_adapter.sv'):
                overlay.append((a.soc/f).resolve().relative_to(Path.cwd()).as_posix())
        (a.output/(kind+'_caf1.sources.txt')).write_text('\n'.join(overlay)+'\n',newline='\n')
        report[kind]['replacement_file_count']=len(overlay)
    report['limitations']=['This audit checks manifest selection and file identity, not execution.',
       'A source file can exist while an instantiated child is omitted; elaboration is a separate check.',
       'CPU boot, board clocks, physical Macro and physical implementation are separate platform gates.']
    (a.output/'audit.json').write_text(json.dumps(report,indent=2)+'\n',newline='\n')
    print(json.dumps({k:{n:v for n,v in r.items() if n!='source_hashes'} for k,r in report.items() if k in ['rtl','sim']},indent=2))

if __name__=='__main__':main()
