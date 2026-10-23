"""Create immutable v0.5 evidence packages after the acceptance runs finish."""
from pathlib import Path
import hashlib
import json
import sys

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / 'tools'))
from kws_revision_archive import create

VERSION = 'kws-soc-str1-v0.5-20261024'


def main():
    selected = set()
    for pattern in ('kws-stream-rtl-20261024-*', 'kws-soc-compile-20261024-*',
                    'str1-driver-20261024-*'):
        for folder in (ROOT / 'build').glob(pattern):
            report = folder / 'report.json'
            if report.exists() and json.loads(report.read_text()).get('status') == 'running':
                raise RuntimeError('Run is still active: ' + str(folder))
            for f in folder.rglob('*'):
                if not f.is_file():
                    continue
                rel = f.relative_to(folder)
                if rel.parts[0] in ('source', 'fixture') or (
                    len(rel.parts) == 1 and f.suffix in ('.json', '.log', '.txt', '.prj')
                ):
                    selected.add(f.relative_to(ROOT).as_posix())
    for folder in ('build/kws_soc_str1_v1', 'build/kws_soc_v1/fixture'):
        selected.update(f.relative_to(ROOT).as_posix() for f in (ROOT / folder).rglob('*') if f.is_file())
    selected.update(f.relative_to(ROOT).as_posix() for f in (ROOT / 'build').glob('str1-ram-ledger-20261024-*.json'))
    dest = ROOT / 'releases' / VERSION
    if dest.exists():
        raise RuntimeError('Release already exists; never overwrite immutable packages')
    dest.mkdir(parents=True)
    batches, batch, size = [], [], 0
    for name in sorted(selected):
        nbytes = (ROOT / name).stat().st_size
        if batch and size + nbytes > 64 * 1024 * 1024:
            batches.append(batch)
            batch, size = [], 0
        batch.append(name)
        size += nbytes
    if batch:
        batches.append(batch)
    parts = []
    for index, names in enumerate(batches, 1):
        part = dest / f'part-{index:02d}'
        part.mkdir()
        selection = part / 'asset_selection.json'
        selection.write_text(json.dumps(names, indent=2) + '\n', encoding='utf-8')
        manifest = create(ROOT, selection, part, VERSION)
        parts.append(dict(name=part.name, files=len(names),
                          original_bytes=sum(x['bytes'] for x in manifest['files']),
                          archive_bytes=(part/'assets.zip').stat().st_size,
                          archive_sha256=manifest['archive_sha256']))
        print('ARCHIVED', part.name, len(names), flush=True)
    result = dict(version=VERSION, parts=parts, files=sum(p['files'] for p in parts),
                  original_bytes=sum(p['original_bytes'] for p in parts),
                  archive_bytes=sum(p['archive_bytes'] for p in parts))
    (dest/'parts.json').write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8')
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
