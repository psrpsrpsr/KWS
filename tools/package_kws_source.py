"""Export the complete committed project as ZIP, with per-file SHA verification.

Creation requires Git. Verification uses only the Python standard library and
works from an unpacked delivery without a .git directory. Existing ZIPs are
never overwritten. No simulator or hardware validation is performed.
"""
import argparse
from datetime import date
import hashlib
import json
from pathlib import Path, PurePosixPath
import subprocess
import tarfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def sha_file(path):
    h = hashlib.sha256()
    with path.open('rb') as src:
        for block in iter(lambda: src.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def safe_name(name):
    p = PurePosixPath(name)
    if p.is_absolute() or '..' in p.parts or '\\' in name or ':' in name:
        raise ValueError('Unsafe archive path: ' + name)
    return name


def verify(path):
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        assert len(names) == len(set(n.casefold() for n in names)), 'Duplicate ZIP paths'
        for name in names:
            safe_name(name)
        manifests = [n for n in names if n.endswith('/PACKAGE_MANIFEST.json')]
        assert len(manifests) == 1, 'Expected one root package manifest'
        manifest = json.loads(archive.read(manifests[0]))
        prefix = manifest['root_directory'] + '/'
        expected = {prefix + r['path'] for r in manifest['files']} | {manifests[0]}
        assert set(names) == expected, 'Manifest and ZIP entries differ'
        for row in manifest['files']:
            with archive.open(prefix + row['path']) as src:
                h, size = hashlib.sha256(), 0
                for block in iter(lambda: src.read(1024 * 1024), b''):
                    h.update(block)
                    size += len(block)
            assert size == row['bytes'] and h.hexdigest() == row['sha256'], row['path']
    return dict(passed=True, source_commit=manifest['source_commit'],
                files=len(manifest['files']), payload_bytes=sum(r['bytes'] for r in manifest['files']),
                archive_bytes=path.stat().st_size, archive_sha256=sha_file(path),
                scope='ZIP entry set, safe unique paths, CRC while reading, and every payload size/SHA-256; no RTL simulation rerun.')


def create(output, label, stamp):
    safe_name(label)
    assert '/' not in label and label, 'Use a single root directory name'
    day = date.fromisoformat(stamp)
    dirty = subprocess.check_output(['git', 'status', '--porcelain', '--untracked-files=no'], cwd=ROOT)
    if dirty:
        raise RuntimeError('Commit tracked changes before freezing a delivery')
    commit = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        raise FileExistsError(output)
    process = subprocess.Popen(['git', 'archive', '--format=tar', commit], cwd=ROOT,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    rows = []
    try:
        with zipfile.ZipFile(output, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
            with tarfile.open(fileobj=process.stdout, mode='r|') as source:
                for member in source:
                    if member.isdir():
                        continue
                    if not member.isfile():
                        raise ValueError('Non-regular Git entry: ' + member.name)
                    name = safe_name(member.name)
                    if name == 'PACKAGE_MANIFEST.json':
                        raise ValueError('Reserved generated manifest name')
                    raw = source.extractfile(member).read()
                    info = zipfile.ZipInfo(label + '/' + name, (day.year, day.month, day.day, 0, 0, 0))
                    info.external_attr = (0o100000 | member.mode) << 16
                    info.compress_type = zipfile.ZIP_STORED if name.endswith(('.zip', '.pdf')) else zipfile.ZIP_DEFLATED
                    archive.writestr(info, raw)
                    rows.append(dict(path=name, bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest()))
            stderr = process.stderr.read().decode('utf-8', errors='replace')
            if process.wait() != 0:
                raise RuntimeError(stderr)
            manifest = dict(format='kws_complete_source_delivery_v1', date=stamp,
                            source_commit=commit, root_directory=label,
                            selection='Complete committed Git tree, exact Git blob bytes. Includes tracked historical releases/documents. Excludes .git, untracked drafts, ignored live build trees and external tools/datasets.',
                            hardware_validation='Previously recorded STR1 v0.5 evidence; packaging does not rerun RTL.',
                            files=rows)
            info = zipfile.ZipInfo(label + '/PACKAGE_MANIFEST.json', (day.year, day.month, day.day, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, json.dumps(manifest, ensure_ascii=False, indent=2)+'\n')
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        process.stdout.close()
        process.stderr.close()
    print('CREATED', output, 'files=', len(rows), flush=True)
    result = verify(output)
    output.with_suffix('.verification.json').write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8')
    output.with_suffix('.sha256').write_text(result['archive_sha256']+'  '+output.name+'\n', encoding='ascii')
    print(json.dumps(result, indent=2), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify', type=Path, help='Read-only verification; does not require Git')
    parser.add_argument('--output', type=Path)
    parser.add_argument('--label', default='kws_caf1_str1_soc_20261026')
    parser.add_argument('--date', default='2026-10-26')
    args = parser.parse_args()
    if args.verify:
        print(json.dumps(verify(args.verify), indent=2))
    else:
        if args.output is None:
            parser.error('--output or --verify is required')
        create(args.output.resolve(), args.label, args.date)


if __name__ == '__main__':
    main()
