"""Freeze small full-SoC artifacts without simulator libraries or waveforms."""
import argparse
import hashlib
import json
import subprocess
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
p = argparse.ArgumentParser()
p.add_argument('--out', required=True)
p.add_argument('--delivery-zip', required=True)
a = p.parse_args()
out = Path(a.out)
out.mkdir(parents=True, exist_ok=False)

def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()

files = {}
for pattern in ['fullsoc_*', 'guard_run*']:
    for entry in (ROOT / 'build').glob(pattern):
        candidates = entry.iterdir() if entry.is_dir() else [entry]
        for f in candidates:
            if f.is_file() and f.suffix in ('.json', '.log', '.sv', '.srec', '.txt', '.ini'):
                files[str(f.relative_to(ROOT))] = f
for directory in ['scripts/fullsoc', 'tb/v1/soc/fullsoc',
                  'build/kws_v3/stream_pcm_r2']:
    for f in (ROOT / directory).rglob('*'):
        if f.is_file() and '__pycache__' not in f.parts:
            files[str(f.relative_to(ROOT))] = f
for relative in [
    'soc/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/autonomy/soc_access_guard.v',
    'soc/pulp_npu_v2/rtl/udma_core/rtl/core/udma_rx_channels.sv',
    'soc/pulp_npu_v2/sim.json', 'soc/pulp_npu_v2/rtl.json',
    'sw/include/kws_stream_soc_v1.h',
]:
    f = ROOT / relative
    if f.is_file():
        files[relative] = f

# Only this task's own known job IDs; do not collect other users' jobs.
jobs = ['943461', '943462', '943463', '943464', '943466',
        '943467', '943468', '943469', '943470']
for tool in ['bjobs', 'bhist']:
    try:
        r = subprocess.run([tool, '-l'] + jobs, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, timeout=30)
        f = out / (tool + '.txt')
        f.write_bytes(r.stdout)
        files['scheduler/' + f.name] = f
    except (OSError, subprocess.TimeoutExpired) as exc:
        (out / (tool + '_error.txt')).write_text(str(exc))
try:
    r = subprocess.run(['bhosts', '-w', 'admin', 'asicskl33'],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30)
    f = out / 'bhosts.txt'
    f.write_bytes(r.stdout)
    files['scheduler/' + f.name] = f
except (OSError, subprocess.TimeoutExpired) as exc:
    (out / 'bhosts_error.txt').write_text(str(exc))

manifest = {
    'scope': 'Full SoC CPU streaming tests, including failed/interrupted attempts',
    'delivery_zip': str(Path(a.delivery_zip).resolve()),
    'delivery_sha256': digest(Path(a.delivery_zip)),
    'excluded': ['compiled work libraries', 'waveforms', 'instruction traces'],
    'files': {k: {'bytes': f.stat().st_size, 'sha256': digest(f)}
              for k, f in sorted(files.items())},
}
# Bind headers as well as explicit manifest entries. This is a collection-time
# snapshot; per-run reports retain their original source identities unchanged.
dependencies = set()
base = ROOT / 'soc/pulp_npu_v2'
for group in json.loads((base / 'sim.json').read_text()):
    dependencies.update((base / name).resolve() for name in group['files'])
    for directory in group['incdirs']:
        for suffix in ('*.svh', '*.vh', '*.h'):
            dependencies.update((base / directory).resolve().rglob(suffix))
manifest['collection_time_dependency_sha256'] = {
    str(f.relative_to(ROOT)): digest(f) for f in sorted(dependencies) if f.is_file()
}
archive = out / 'assets.zip'
with zipfile.ZipFile(str(archive), 'w', zipfile.ZIP_DEFLATED) as z:
    for name, f in sorted(files.items()):
        z.write(str(f), name)
manifest['archive_sha256'] = digest(archive)
(out / 'assets_manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
print(json.dumps({'files': len(files), 'archive_bytes': archive.stat().st_size,
                  'sha256': manifest['archive_sha256']}, indent=2))
