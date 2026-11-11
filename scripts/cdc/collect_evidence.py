"""Collect CDC investigation, including failed attempts; assert final dynamic evidence."""
import argparse, hashlib, json, zipfile
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--root',type=Path,required=True);p.add_argument('--out',type=Path,required=True);a=p.parse_args()
R=a.root.resolve();out=a.out.resolve();out.mkdir(parents=True,exist_ok=False)
files={};summaries={}
def add(f):
 if f.is_file():files[str(f.relative_to(R))]=f
for name in ['fifo_stress_r4_20261111','cdc_dynamic_smoke_r2_20261111','cdc_consumer_dynamic_r1_20261111']:
 d=R/'build'/name;j=json.loads((d/'report.json').read_text());assert j['passed'],name
 if 'validation_inputs_unchanged' in j:assert j['validation_inputs_unchanged'],name
 summaries[name]=j
 for f,sha in j['source_sha256'].items():
  source=(d/'sources'/f) if (d/'sources'/f).is_file() else R/f
  assert hashlib.sha256(source.read_bytes()).hexdigest()==sha,f
  add(source)
for d in (R/'build').iterdir():
 if not d.is_dir() or not d.name.endswith('_20261111') or not d.name.startswith(('fifo_stress_','cdc_')):continue
 for f in d.rglob('*'):
  rel=f.relative_to(d)
  if 'work' in rel.parts:continue
  if rel.parts[0] in ['sources','originals','validation_inputs'] or (
     len(rel.parts)==1 and f.suffix in ['.json','.log','.tcl','.sgdc','.sv','.h','.elf','.srec','.dis']
     ) or f.name in ['moresimple.rpt','CDC-report.rpt','elab_summary.rpt']:add(f)
 if (d/'report.json').exists():summaries[d.name]=json.loads((d/'report.json').read_text())
for f in (R/'build').glob('cdc_*_20261111*'):
 if f.is_file():add(f)
for sub in ['scripts/cdc','scripts/fullsoc','sw/fullsoc','generated','build/fullsoc_real_vb31_20261108']:
 for f in (R/sub).rglob('*'):
  if '__pycache__' not in f.parts:add(f)
for name in ['tb/v1/soc/kws_fifo_cdc_stress_tb.sv','tb/v1/soc/fullsoc/stream_monitors.svh','sw/include/kws_stream_soc_v1.h']:add(R/name)
for pattern in ['fifo_stress_lsf*.log','static_cdc_lsf*.log','static_negative_lsf.log',
                'static_soc_discovery_lsf*.log','consumer_negative_lsf.log',
                'run_fifo_stress*.csh','run_static*.csh','run_soc_discovery*.csh','run_consumer_negative.csh']:
 for f in R.parent.glob(pattern):
  if f.is_file():files['site_jobs/'+f.name]=f
manifest={}
with zipfile.ZipFile(out/'evidence.zip','w',zipfile.ZIP_DEFLATED) as z:
 for name,f in sorted(files.items()):
  data=f.read_bytes();z.writestr(name,data);manifest[name]={'bytes':len(data),'sha256':hashlib.sha256(data).hexdigest()}
(out/'manifest.json').write_text(json.dumps({'files':manifest},indent=2)+'\n')
(out/'summary.json').write_text(json.dumps(summaries,indent=2)+'\n')
print(len(files),hashlib.sha256((out/'evidence.zip').read_bytes()).hexdigest())
