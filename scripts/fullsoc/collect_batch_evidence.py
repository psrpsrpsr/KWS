"""Archive explicit batch-IRQ runs and their hashed inputs, excluding simulator libraries."""
import argparse, hashlib, json, zipfile
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--root',type=Path,required=True);p.add_argument('--out',type=Path,required=True);a=p.parse_args()
R=a.root.resolve();o=a.out.resolve();o.mkdir(parents=True,exist_ok=False)
names=['batch_smoke_r1_20261110','batch_long10_r1_20261110','batch_long1_r1_20261110','batch_recovery_r1_20261110']
files={};summaries={}
def add(f):
 if f.is_file():files[str(f.relative_to(R))]=f
for name in names:
 d=R/'build'/name;j=json.loads((d/'report.json').read_text());assert j['passed'] and j['validation_inputs_unchanged'],name
 summaries[name]=j
 for path,sha in j['source_sha256'].items():
  f=R/path;assert hashlib.sha256(f.read_bytes()).hexdigest()==sha,path;add(f)
 for path,sha in j['validation_input_sha256'].items():
  f=d/'validation_inputs'/path;assert hashlib.sha256(f.read_bytes()).hexdigest()==sha,path;add(f)
 for f in d.iterdir():
  if f.suffix in ('.json','.log','.sv','.srec','.elf','.dis','.h'):add(f)
 add(R/'build'/(name+'_submission.json'));add(R/'build'/(name+'_lsf.log'))
for name in ['batch_units_r2_20261110','batch_units_r3_20261110','batch_units_r4_20261110','batch_units_r5_20261110','cdc_sweep_r1_20261110']:
 d=R/'build'/name
 for f in d.rglob('*'):
  if 'work' not in f.relative_to(d).parts and f.suffix in ('.json','.log','.sv','.v'):add(f)
for name in ['static_fifo_cdc_r1_20261110','static_fifo_cdc_r2_20261110']:
 for f in (R/'build'/name).rglob('*'):
  if f.suffix in ('.log','.rpt','.prj','.sgdc','.tcl'):add(f)
for f in (R/'build').glob('*_20261110_lsf.log'):
 if f.name.startswith(('batch_','cdc_sweep','static_fifo')):add(f)
for f in (R/'build/fullsoc_real_vb31_20261108').rglob('*'):add(f)
for f in (R/'scripts/fullsoc').glob('*.py'):add(f)
for f in (R/'generated').rglob('*'):add(f)
add(R/'spec/soc/kws_stream_soc_v1.json')
for f in (R/'sw/fullsoc').glob('*'):add(f)
for f in (R/'build/fifo_boundary_r1_20261110').glob('transcript'):add(f)
add(R/'build/fifo_boundary_r1_20261110_lsf.log')
add(R/'tb/v1/soc/kws_fifo_cdc_boundary_tb.sv')
add(R/'run_fifo_boundary.csh')
for name in ['batch_fifo_cdc.sgdc','batch_fifo_cdc.tcl','run_static_cdc.csh']:add(R/name)
manifest={}
with zipfile.ZipFile(o/'evidence.zip','w',zipfile.ZIP_DEFLATED) as z:
 for name,f in sorted(files.items()):
  data=f.read_bytes();z.writestr(name,data);manifest[name]={'bytes':len(data),'sha256':hashlib.sha256(data).hexdigest()}
(o/'manifest.json').write_text(json.dumps({'files':manifest},indent=2))
(o/'summary.json').write_text(json.dumps(summaries,indent=2))
print(len(manifest),hashlib.sha256((o/'evidence.zip').read_bytes()).hexdigest())
