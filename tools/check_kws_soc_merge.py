"""Audit preserved V3 contracts and reproducible merged SoC build membership.

This is a source/binding audit. It does not replace HDL simulation or CDC/STA.
"""
from pathlib import Path
import argparse
from collections import Counter
import hashlib
import json
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    base = json.loads((ROOT / 'spec/integration/kws_soc_manifest_base_r1/protected_sha256.json').read_text())
    errors, checked = [], []
    for name, expected in base['protected_sha256'].items():
        path = ROOT / name
        if not path.is_file() or digest(path) != expected:
            errors.append('Protected V3 source changed: ' + name)
        else:
            checked.append(name)
    commands = []
    for script in ['tools/gen_kws_soc_abi.py', 'tools/build_kws_soc_manifests.py']:
        result = subprocess.run([sys.executable, str(ROOT / script), '--check'],
                                cwd=ROOT, capture_output=True, text=True)
        commands.append(dict(script=script, returncode=result.returncode,
                             output=result.stdout + result.stderr))
        if result.returncode:
            errors.append('Generated content mismatch: ' + script)
    manifests = {}
    soc = ROOT / 'soc/pulp_npu_v2'
    for kind in ['rtl', 'sim']:
        groups = json.loads((soc / (kind + '.json')).read_text())
        files = [f for group in groups for f in group['files']]
        missing = [f for f in files if not (soc / f).is_file()]
        missing_includes = sorted({p for g in groups for p in g['incdirs']
                                   if not (soc / p).is_dir()})
        removed = [f for f in files if any('/' + ip + '/' in f for ip in
                   ['udma_camera', 'udma_sdio', 'udma_hyper', 'udma_filter'])]
        tops = [f for f in files if f.endswith('/abi2_kws_axi_top.sv')]
        if missing or missing_includes or removed or tops != ['../../rtl/kws/soc/abi2_kws_axi_top.sv']:
            errors.append('Invalid production manifest: ' + kind)
        manifests[kind] = dict(groups=len(groups), sources=len(files), missing=missing,
                               missing_includes=missing_includes, pruned_references=removed,
                               npu_tops=tops,
                               existing_duplicate_sources={f: n for f, n in Counter(files).items() if n > 1})
    top = (ROOT / 'rtl/kws/soc/abi2_kws_axi_top.sv').read_text(encoding='utf-8')
    session = (ROOT / 'rtl/kws/soc/kws_soc_stream_session.sv').read_text(encoding='utf-8')
    for name in ['stream_result_published_i', 'stream_session_start_i',
                 'stream_session_end_i', 'stream_result_pressure_i']:
        if top.count('.' + name + '(') != 1:
            errors.append('Missing or duplicated batch IRQ connection: ' + name)
    if '.result_pressure_o' not in top or '.result_pressure_o' not in session:
        errors.append('Result pressure chain missing')
    schema = json.loads((ROOT / 'spec/soc/kws_stream_soc_v1.json').read_text())
    if schema['revision'] != 6 or schema['constants']['CSR_IRQ_BATCH'] != 0x78 or schema['constants']['CSR_IRQ_TIMEOUT'] != 0x7c:
        errors.append('Existing batch ABI changed')
    report = dict(passed=not errors, scope='Static preservation, generated bindings and build membership only',
                  base_commit=base['source_commit'], protected_files=checked,
                  manifests=manifests, checks=commands, errors=errors)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print('SOC_MERGE_AUDIT_' + ('PASS' if not errors else 'FAIL'), 'protected=', len(checked))
    for error in errors:
        print(error)
    return int(bool(errors))


if __name__ == '__main__':
    raise SystemExit(main())
