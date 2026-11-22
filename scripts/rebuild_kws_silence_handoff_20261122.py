"""Rebuild the delivered ZIP after a Git checkout without newline drift.

Old release metadata remains immutable. Twelve original text byte snapshots
live in the new handoff release because their historical Git text filters differ
from the byte identities recorded in this handoff. All staging is isolated.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
VERSION = 'kws-silence-handoff-r1-20261122'
RELEASE = ROOT / 'releases' / VERSION


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1024*1024), b''):
            h.update(block)
    return h.hexdigest()


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--stage-dir', type=Path, default=ROOT / 'build/kws_silence_handoff_git_rebuild_20261122')
    p.add_argument('--output', type=Path, default=ROOT / 'output/delivery' / (VERSION+'-rebuilt.zip'))
    args = p.parse_args()
    manifest = json.loads((RELEASE / 'payload_manifest.json').read_text(encoding='utf-8'))
    overrides = json.loads((RELEASE / 'git_source_byte_overrides.json').read_text(encoding='utf-8'))['files']
    mapping = {r['source']: r['snapshot'] for r in overrides}
    stage = args.stage_dir.resolve()
    if stage == ROOT or stage.exists() or args.output.exists():
        raise ValueError('Use new stage and output paths; existing files are never removed or overwritten')
    stage.mkdir(parents=True, exist_ok=False)
    for record in manifest['files']:
        name = record['source']
        source = ROOT / mapping.get(name, name)
        if digest(source) != record['sha256']:
            raise ValueError(f'Frozen source differs: {name}')
        target = stage / name
        target.parent.mkdir(parents=True, exist_ok=True)
        if not target.exists():
            shutil.copyfile(source, target)
    target = stage / 'releases' / VERSION / 'payload_manifest.json'
    shutil.copyfile(RELEASE / 'payload_manifest.json', target)
    subprocess.run([sys.executable, '-B', str(stage / 'scripts/package_kws_silence_handoff_20261122.py'),
                    'build', '--output', str(args.output.resolve())], cwd=stage, check=True)


if __name__ == '__main__':
    main()
