"""Restore v0.5 in a separate checkout and verify evidence/source identity."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1]).resolve()
output = Path(sys.argv[2]).resolve()
version = 'kws-soc-str1-v0.5-20261024'
checks = []


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(args):
    process = subprocess.run(args, cwd=root, capture_output=True, text=True,
                             encoding='utf-8', errors='replace')
    checks.append(dict(command=args, exit_code=process.returncode, output=process.stdout+process.stderr))
    print(process.stdout+process.stderr, end='', flush=True)
    if process.returncode:
        raise RuntimeError(args)


parts = sorted((root/'releases'/version).glob('part-*'))
assert parts, 'No release parts found'
for part in parts:
    run([sys.executable, '-B', 'tools/kws_revision_archive.py', 'restore', '--archive-dir', str(part)])
    run([sys.executable, '-B', 'tools/kws_revision_archive.py', 'verify', '--archive-dir', str(part), '--check-worktree'])

reports = []
for pattern in ('kws-stream-rtl-20261024-*/report.json', 'kws-soc-compile-20261024-*/report.json'):
    for path in sorted((root/'build').glob(pattern)):
        report = json.loads(path.read_text())
        for field, folder in [('source_hashes', 'source'), ('fixture_hashes', 'fixture')]:
            for rel, digest in report.get(field, {}).items():
                assert sha(path.parent/folder/rel) == digest, (path, field, rel)
        reports.append(dict(run=path.parent.name, status=report.get('status'), passed=report.get('passed')))

acceptance = json.loads((root/'build/kws_soc_str1_v1/acceptance.json').read_text())
matched = set()
for name in acceptance.get('source_identity_reports', acceptance['final_source_reports']):
    path = root/name
    report = json.loads(path.read_text())
    if name in acceptance['final_source_reports']:
        assert report['status'] in ('passed', 'elaborated'), name
    else:
        assert name == acceptance['full_soc_report'] and report['status'] == acceptance['full_soc']['status'], name
    for rel, digest in report.get('source_hashes', {}).items():
        if rel.startswith(('rtl/', 'generated/', 'soc/')) and '__pycache__' not in Path(rel).parts:
            assert (root/rel).is_file(), ('Missing production source', name, rel)
            assert sha(root/rel) == digest, ('Final Git source differs', name, rel)
            matched.add(rel)

for path in sorted((root/'build').glob('str1-driver-20261024-*/report.json')):
    report = json.loads(path.read_text())
    for entry in report['sources']:
        assert sha(path.parent/'source'/entry['path']) == entry['sha256'], (path, entry['path'])

run([sys.executable, '-B', 'tools/gen_kws_soc_abi.py', '--check'])
run([sys.executable, '-B', 'tools/build_kws_soc_manifests.py', '--check'])
run([sys.executable, '-B', 'tools/str1_driver_check.py'])
run(['git', 'rev-parse', 'HEAD'])
result = dict(checkout=str(root), parts=len(parts), production_sources_matched=len(matched),
              reports=reports, checks=checks, all_passed=True,
              scope='Independent asset restore and hash verification, current production source identity, schema/manifests and C host mock. No EDA rerun.')
output.parent.mkdir(parents=True, exist_ok=True)
output.write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8')
print('RECOVERY PASS', len(reports), 'reports;', len(matched), 'production sources', flush=True)
