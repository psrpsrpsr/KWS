"""Verify the path-only RTL migration against its immutable Git baseline."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    layout = json.loads((ROOT/'docs/architecture/kws_rtl_layout_r1.json').read_bytes())
    moves = {m['old']: m['new'] for m in layout['moves']}
    base = layout['base_commit']
    def git(*items):
        return subprocess.check_output(['git', *items], cwd=ROOT)
    def normalize(data):
        text = data.decode('utf-8').replace('\r\n', '\n')
        for old, new in moves.items():
            text = text.replace(old, new)
        return text
    errors, verified, hashes = [], [], {}
    # The baseline has the standalone root layout even when this tool runs
    # below targets/nc_a0_single_macro in NebulaCore. Never apply cwd prefixes.
    paths = git('ls-tree', '--full-tree', '-r', '--name-only', base,
                'rtl', 'generated', 'spec').decode().splitlines()
    if not paths:
        raise RuntimeError('empty baseline inventory; cannot establish relocation equivalence')
    for old in paths:
        new = moves.get(old, old)
        path = ROOT/new
        if not path.is_file():
            errors.append('missing '+new)
            continue
        hashes[new] = hashlib.sha256(path.read_bytes()).hexdigest()
        if path.suffix in ('.sv', '.svh', '.vh') or old.startswith(('generated/', 'spec/')):
            if normalize(git('show', base+':'+old)) != normalize(path.read_bytes()):
                errors.append('non-path content change '+new)
            else:
                verified.append(new)
    filelists = []
    for folder in ('rtl', 'tb'):
        for path in (ROOT/folder).rglob('*.f'):
            filelists.append(path.relative_to(ROOT).as_posix())
            for line in path.read_text().splitlines():
                line = line.strip()
                if not line or line.startswith(('#', '//', '+', '-')):
                    continue
                if not (ROOT/line).is_file():
                    errors.append(f'{path.relative_to(ROOT)} missing {line}')
    production = (ROOT/'rtl/kws/soc/files.f').read_text().splitlines()
    original = normalize(git('show', base+':rtl/v1/soc/files.f')).splitlines()
    if production != original or len(production) != len(set(production)):
        errors.append('production membership/order changed or duplicate sources')
    for source in production:
        if not source.startswith(('rtl/kws/', 'generated/')):
            errors.append('non-production source '+source)
        for name in re.findall(r'`include\s+"([^"]+)"', (ROOT/source).read_text()):
            if not (ROOT/name).is_file():
                errors.append('missing include '+name)
    for old in moves:
        if (ROOT/old).exists():
            errors.append('duplicate old path '+old)
    report = dict(passed=not errors, baseline=base, moved_files=len(moves),
                  identical_after_path_and_eol_normalization=verified,
                  checked_filelists=filelists, production_sources=production,
                  current_sha256=hashes, errors=errors)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2)+'\n')
    print(('PASS' if not errors else 'FAIL'), len(verified), 'unchanged HDL/schema/generated files;',
          len(filelists), 'filelists;', len(moves), 'moves')
    for error in errors:
        print(error)
    return int(bool(errors))


if __name__ == '__main__':
    raise SystemExit(main())
