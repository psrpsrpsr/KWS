"""Package, verify, and restore the frozen software quiet-gating handoff.

Uses only the Python standard library for packaging and verification. It never
selects files by scanning an arbitrary working tree and never runs training.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = 'kws-silence-handoff-r2-20261122'
RELEASE = ROOT / 'releases' / VERSION
TOP = 'kws_silence_sw_to_rtl_handoff_20261122'


def digest(path):
    h = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for block in iter(lambda: stream.read(1024*1024), b''):
            h.update(block)
    return h.hexdigest()


def read(path):
    return json.loads(Path(path).read_text(encoding='utf-8'))


def checked_path(root, name):
    p = PurePosixPath(name)
    if p.is_absolute() or not p.parts or any(x in ('..', '.') for x in p.parts) or '\\' in name or ':' in name:
        raise ValueError(f'Unsafe package path: {name}')
    path = (root / Path(*p.parts)).resolve()
    if not path.is_relative_to(root.resolve()):
        raise ValueError('Path escaped package root')
    return path


def manifest_path():
    top = ROOT / 'MANIFEST.json'
    return top if top.exists() else RELEASE / 'payload_manifest.json'


def verify_extracted():
    manifest = read(manifest_path())
    for record in manifest['files']:
        path = checked_path(ROOT, record['path'])
        if not path.is_file() or path.stat().st_size != record['bytes'] or digest(path) != record['sha256']:
            raise ValueError(f'File differs: {record["path"]}')
    print(f'PASS {len(manifest["files"])} extracted package file hashes', flush=True)
    return manifest


def verify_archive(path, manifest):
    expected = {f'{TOP}/{r["path"]}': r for r in manifest['files']}
    expected[f'{TOP}/MANIFEST.json'] = None
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        if len(names) != len(expected) or set(names) != set(expected):
            raise ValueError('Archive path set differs from manifest')
        for name, record in expected.items():
            if record is None:
                if archive.read(name) != manifest_path().read_bytes():
                    raise ValueError('Archive manifest bytes differ')
                continue
            h, size = hashlib.sha256(), 0
            with archive.open(name) as stream:
                for block in iter(lambda: stream.read(1024*1024), b''):
                    h.update(block)
                    size += len(block)
            if size != record['bytes'] or h.hexdigest() != record['sha256']:
                raise ValueError(f'Archive bytes differ: {name}')
    return len(expected)


def build(output):
    manifest = read(manifest_path())
    records = manifest['files']
    # Validate every frozen source before creating any output archive.
    for record in records:
        path = checked_path(ROOT, record['source'])
        if not path.is_file() or path.stat().st_size != record['bytes'] or digest(path) != record['sha256']:
            raise ValueError(f'Frozen source differs: {record["source"]}')
    output.parent.mkdir(parents=True, exist_ok=True)
    members = [(r['path'], checked_path(ROOT, r['source'])) for r in records]
    members.append(('MANIFEST.json', manifest_path()))
    with zipfile.ZipFile(output, 'x', allowZip64=True) as archive:
        for index, (name, source) in enumerate(sorted(members)):
            info = zipfile.ZipInfo(f'{TOP}/{name}', date_time=(2026, 11, 22, 0, 0, 0))
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            info.compress_type = zipfile.ZIP_STORED if source.suffix == '.zip' else zipfile.ZIP_DEFLATED
            info._compresslevel = 6
            with source.open('rb') as src, archive.open(info, 'w', force_zip64=True) as dst:
                shutil.copyfileobj(src, dst, length=1024*1024)
            if index % 100 == 0:
                print(f'Packed {index+1}/{len(members)}', flush=True)
    count = verify_archive(output, manifest)
    receipt = dict(status='PASS', archive=output.as_posix(), files_in_zip=count,
                   bytes=output.stat().st_size, sha256=digest(output),
                   payload_manifest_sha256=digest(manifest_path()),
                   payload_bytes=sum(r['bytes'] for r in records), no_new_inference_or_training=True)
    output.with_suffix('.zip.sha256').write_text(receipt['sha256']+'  '+output.name+'\n', encoding='utf-8')
    output.with_suffix('.zip.receipt.json').write_text(json.dumps(receipt, indent=2)+'\n', encoding='utf-8')
    print(json.dumps(receipt, indent=2), flush=True)


def restore():
    verify_extracted()
    sys.path.insert(0, str(ROOT))
    from tools.kws_revision_archive import restore as restore_part
    total_created, total_identical = 0, 0
    parts = [ROOT / 'releases/kws-causal-fixed-fe-v0.2-20261020/model-assets', ROOT / 'releases/kws-v3-model-g1-20261028']
    for version in ('kws-silence-gate-sw-r1-20261111', 'kws-silence-gate-fair-r2-20261116'):
        parts.extend(sorted((ROOT / 'releases' / version).glob('part-*')))
    parts.append(RELEASE / 'runtime_fixture')
    for part in parts:
        created, identical = restore_part(ROOT, part)
        total_created += created
        total_identical += identical
        print(f'{part.relative_to(ROOT)}: created={created}, identical={identical}', flush=True)
    image = ROOT / 'build/kws_v3/compile_r2/image/model_image.bin'
    if digest(image) != '855328fb6ecd5e43c7ed2d75d1f4e83b9f477aa84a031dbe6796af72f3b08f22':
        raise ValueError('Restored model differs from VB31 research baseline')
    print(json.dumps(dict(status='PASS', created=total_created, identical=total_identical,
                          model_sha256=digest(image))), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['build', 'verify', 'restore'])
    parser.add_argument('--output', type=Path, default=ROOT / 'output/delivery' / (VERSION+'.zip'))
    args = parser.parse_args()
    if args.command == 'build':
        build(args.output.resolve())
    elif args.command == 'verify':
        verify_extracted()
    else:
        restore()


if __name__ == '__main__':
    main()
