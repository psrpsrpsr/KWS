"""Freeze the 2026-11-16 SRAM/constraint milestone, including preliminary runs."""
import argparse
import hashlib
import json
from pathlib import Path
import zipfile

p = argparse.ArgumentParser()
p.add_argument('--root', type=Path, required=True)
p.add_argument('--out', type=Path, required=True)
a = p.parse_args()
root = a.root.resolve()
out = a.out.resolve()
out.mkdir(parents=True, exist_ok=False)
names = ['cdc_sram_equivalence_r1_20261116', 'cdc_sram_equivalence_r2_20261116',
         'cdc_soc_sram_r1_20261116', 'cdc_soc_production_r1_20261116',
         'cdc_soc_optimized_r1_20261116', 'cdc_soc_optimized_base_r1_20261116',
         'cdc_soc_reset_domains_r1_20261116']
manifest = {}
summaries = {}
files = []
for name in names:
    d = root / 'build' / name
    report_file = d / 'report.json'
    if (d / 'attempt.json').exists():
        assert name in ['cdc_soc_sram_r1_20261116', 'cdc_soc_production_r1_20261116']
        report_file = d / 'attempt.json'
    j = json.loads(report_file.read_text(encoding='utf-8'))
    summaries[name] = j
    if 'equivalence' in name:
        assert j['passed'], name
    elif name in ['cdc_soc_optimized_r1_20261116', 'cdc_soc_optimized_base_r1_20261116', 'cdc_soc_reset_domains_r1_20261116']:
        assert j['returncode'] == 0, name  # completion only, not CDC acceptance
    for rel, sha in j.get('sources', j.get('source_sha256', {})).items():
        original = d / 'originals' / rel
        frozen = original if original.exists() else d / 'sources' / rel
        assert hashlib.sha256(frozen.read_bytes()).hexdigest() == sha, str(frozen)
    for f in d.rglob('*'):
        if not f.is_file() or 'work' in f.relative_to(d).parts:
            continue
        rel = f.relative_to(d)
        if rel.parts[0] in ['sources', 'originals'] or (len(rel.parts) == 1 and f.suffix in ['.json', '.log', '.sv', '.tcl', '.sgdc']) or f.name in ['moresimple.rpt', 'CDC-report.rpt', 'elab_summary.rpt']:
            files.append(f)
files.extend(f for f in (root / 'build').glob('cdc_stage_a*20261116*') if f.is_file())
files.extend(f for f in (root / 'scripts/cdc').glob('*.py'))
baseline = root / 'build/cdc_soc_discovery_r6_20261111'
files += [baseline / 'report.json', baseline / 'cdc/consolidated_reports/pulp_soc_cdc_cdc_verify_struct/moresimple.rpt']
old = json.loads((baseline / 'report.json').read_text(encoding='utf-8'))['source_sha256']
new = summaries['cdc_soc_reset_domains_r1_20261116']['source_sha256']
comparison = {'changed_existing_sources': [k for k in old if k in new and old[k] != new[k]],
              'removed_sources': [k for k in old if k not in new],
              'added_sources': [k for k in new if k not in old]}
assert not comparison['changed_existing_sources']
assert not comparison['removed_sources']
(out / 'source_comparison.json').write_text(json.dumps(comparison, indent=2)+'\n')
with zipfile.ZipFile(out / 'evidence.zip', 'w', zipfile.ZIP_DEFLATED) as z:
    for f in sorted(set(files)):
        rel = str(f.relative_to(root))
        data = f.read_bytes()
        z.writestr(rel, data)
        manifest[rel] = {'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest()}
(out / 'manifest.json').write_text(json.dumps(manifest, indent=2)+'\n')
(out / 'summary.json').write_text(json.dumps(summaries, indent=2)+'\n')
print(json.dumps({'files': len(manifest), 'zip_sha256': hashlib.sha256((out / 'evidence.zip').read_bytes()).hexdigest()}))
