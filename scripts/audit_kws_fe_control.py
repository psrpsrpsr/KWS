"""Independent G3-C evidence audit: CSR, real transport, AXIL PCM chain."""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re
import sys
from audit_kws_pcm_chain import verify_positive as verify_chain_data

ROOT = Path(__file__).resolve().parents[1]
DIAGNOSTIC = re.compile(r'^(?:WARNING:|ERROR:|Error:|Fatal:)', re.M)
CSR = 'FE_CSR_PASS checks=220 requests=144 boot=15 jobs=6 results=5 flush_cancel=1 pending=0'
TRANSPORT = 'FE_CONTROL_TRANSPORT_PASS preflights=4 aborts=2 poison=1 flushes=2 AR=4 R=5 results=7 pending=0'
CHAIN = 'FE_CONTROL_CHAIN_PASS jobs=2 frames=202 feature_bytes=8080 logits_bytes=24 padding_bytes=8 completions=2 macro=33334 pending=0'
TRAFFIC = 'FE_CONTROL_TRAFFIC reads=41 writes=33 R=41 B=33 pending=0'


def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def need(ok, why):
    if not ok: raise ValueError(why)


def check_log(suite, log):
    need(not DIAGNOSTIC.search(log), 'positive diagnostic')
    marker = dict(csr=CSR, transport=TRANSPORT, chain=CHAIN)[suite]
    need(log.splitlines().count(marker) == 1, 'missing/duplicate/nonconserving marker')
    if suite == 'chain':
        # Reuse G3-B DATA checks only; FE control traffic has its own exact check.
        verify_chain_data(log.replace('FE_CONTROL_CHAIN_PASS ', 'PCM_CHAIN_PASS '))
        need(log.splitlines().count(TRAFFIC) == 1, 'control request/response count')


def audit(paths):
    records, matrix, negatives, sample_logs = [], set(), set(), {}
    sources, protected, fixture_path = None, None, None
    protection_drift = {}
    for path in paths:
        path = Path(path).resolve()
        r = json.loads(path.read_text(encoding='utf-8'))
        # Still fail the OVERALL gate on unrelated concurrent edits, but retain
        # separately auditable simulation results. Never allow compiled-source
        # drift or rewrite the original runner's failed verdict/baseline.
        need(not r.get('failure') and not r['changed_sources'], 'failed runner/source drift')
        need(r['passed'] == (not r['changed_protected']), 'unexpected runner verdict')
        if sources is None:
            sources, protected, fixture_path = r['sources'], r['protected'], r['fixture']
        need(sources == r['sources'] and protected == r['protected'] and fixture_path == r['fixture'], 'incompatible source/fixture snapshots')
        for p, h in r['sources'].items(): need(sha(p) == h, 'compiled/tool source drift: ' + p)
        for p, h in r['protected'].items():
            current = sha(p)
            if current != h or p in r['changed_protected']:
                need(Path(p).is_relative_to(ROOT / 'tb/v1/abi2_uvm') and p not in r['sources'], 'in-scope protection drift: ' + p)
                protection_drift[p] = dict(baseline_sha256=h, current_sha256=current)
        need(all(p in protection_drift for p in r['changed_protected']), 'unknown protected drift')
        need(len(protected) == 304, 'incomplete protected inventory')
        old = json.loads(Path(r['baseline_report']).read_text(encoding='utf-8'))
        need(old['passed'] and old['protected'] == protected, 'G3-B production mismatch')
        for p, h in old['sources'].items(): need(sha(p) == h, 'G3-B source drift: ' + p)
        fr = json.loads((Path(fixture_path) / 'report.json').read_text(encoding='utf-8'))
        need(fr['passed'] and fr['packed_checks'] == 648 and fr['checkpoint_sha256'] == r['checkpoint_sha256'] ==
             '815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2', 'checkpoint binding')
        need(fr['image_sha256'] == r['image_sha256'] == sha(Path(fixture_path) / 'program/model_image.bin'), 'image binding')
        need(fr['model_id'] == 0x4b574645 and fr['program_id'] == 0x4b574669, 'image identities')
        for p, h in fr['sources'].items(): need(sha(p) == h, 'oracle drift')
        for p, h in fr['generated'].items(): need(sha(Path(fixture_path) / p) == h, 'fixture image/projection drift')
        need(sha(Path(fixture_path) / 'packed_verify.json') == fr['packed_report_sha256'], 'packed evidence drift')
        packed = json.loads((Path(fixture_path) / 'packed_verify.json').read_text(encoding='utf-8'))
        need(packed['status'] == 'PASS' and packed['comparison_count'] == 648, 'packed comparison failed')
        manifest = Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main/artifacts/bcresnet_e2e_w8a8_v1/golden/manifest.json')
        source_samples = json.loads(manifest.read_text(encoding='utf-8'))['metadata']['samples'][:2]
        need([s['index'] for s in source_samples] == [0, 1] and [s['label'] for s in source_samples] == [5, 0], 'sample identity')
        for sample in source_samples: need(sha(sample['path']) == sample['sha256'], 'source WAV drift')
        logs = []
        for item in r['stages']:
            log = Path(item['log']).read_text(encoding='utf-8')
            need(not item['timeout'], 'timeout')
            if item['stage'].startswith('version_'):
                need('v2021.1' in log and item['exit_code'] in (0, 1), 'tool mismatch')
            elif item['stage'] != 'negative':
                need(item['exit_code'] == 0 and not DIAGNOSTIC.search(log), 'positive stage diagnostic')
            else:
                need(item['exit_code'] == 0, 'unexpected negative exit')
            logs.append(dict(path=item['log'], sha256=sha(item['log'])))
        need(len(r['runs']) == 2, 'seed count')
        for run in r['runs']:
            key = r['suite'], run['seed']
            need(key not in matrix and run['passed'], 'duplicate/failed run')
            matrix.add(key)
            log = Path(run['log']).read_text(encoding='utf-8')
            check_log(r['suite'], log)
            sample_logs[r['suite']] = log
            for name, h in fr['assets'].items():
                need(sha(Path(fixture_path) / 'assets' / name) == h and sha(Path(run['log']).parent / name) == h, 'worker fixture drift')
        for n in r['negatives']:
            directory = Path(n['directory'])
            expected = dict(bad_expect='CSR read mismatch', handoff='NPU input differs from committed FE feature', logit='network logits mismatch')[n['case']]
            need(n['passed'] and n['expected'] == expected and n['case'] not in negatives, 'negative identity')
            negatives.add(n['case'])
            log = (directory / 'negative.log').read_text(encoding='utf-8')
            need(log.count('Fatal:') == 1 and expected in log and not re.search(r'^\w+_PASS ', log, re.M) and
                 not re.search(r'^(?:WARNING:|ERROR:)', log, re.M), 'negative checker mismatch')
            if n['case'] != 'bad_expect':
                need('CHAIN_FEATURE sample=0 bytes=4040 frames=101 descriptors=505 ' in log and 'CHAIN_JOB ' not in log, 'negative skipped actual FE')
            for name, h in fr['assets'].items(): need(sha(directory / name) == h, 'negative fixture drift')
        records.append(dict(path=str(path), sha256=sha(path), suite=r['suite'], runner_passed=r['passed'],
                            runner_changed_protected=r['changed_protected'], logs=logs, runs=r['runs']))
    need(matrix == {(s, k) for s in ('csr', 'transport', 'chain') for k in (1, 7)}, 'incomplete matrix')
    need(negatives == {'bad_expect', 'handoff', 'logit'}, 'negative matrix')
    old_image = ROOT / 'build/w8a8_program/model_image.bin'
    need(sha(old_image) == '0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f', 'old model overwritten')
    mutations = 0
    for suite, log in sample_logs.items():
        marker = dict(csr=CSR, transport=TRANSPORT, chain=CHAIN)[suite]
        variants = [log.replace('pending=0', 'pending=1'), log + '\n' + marker, log + '\nFatal: suppressed error']
        if suite == 'chain': variants += [log.replace(TRAFFIC, TRAFFIC.replace('writes=33', 'writes=32')), log.replace('NPU_R=505', 'NPU_R=504')]
        for variant in variants:
            try: check_log(suite, variant)
            except ValueError: mutations += 1
            else: raise ValueError('audit accepted mutation')
    return dict(passed=not protection_drift, functional_evidence_passed=True, protection_passed=not protection_drift,
                protection_drift=protection_drift, records=records, protected_files=len(protected), sources=sources,
                matrix=sorted(matrix), negative_cases=sorted(negatives), audit_mutations_rejected=mutations,
                complete_chain_jobs=4, distinct_pcm_samples=2, frames=404, feature_bytes=16160, logits_bytes=48, padding_bytes=16,
                source_samples=source_samples, checkpoint_sha256=fr['checkpoint_sha256'], image_sha256=fr['image_sha256'], packed_checks=648,
                scope='standalone SV; independent FE AXIL control, host sequencing, behavioral physical CIM; not UVM/unified scheduler/STA',
                audit_sources={str(Path(__file__).resolve()): sha(__file__), str(ROOT / 'scripts/audit_kws_pcm_chain.py'): sha(ROOT / 'scripts/audit_kws_pcm_chain.py')})


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--reports', type=Path, nargs='+', required=True)
    args = ap.parse_args()
    result = audit(args.reports)
    output = ROOT / 'build' / ('kws-fe-control-audit-' + datetime.now().strftime('%Y%m%d-%H%M%S'))
    output.mkdir(exist_ok=False)
    (output / 'report.json').write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print(('PASS ' if result['passed'] else 'FUNCTIONAL_PASS PROTECTION_DRIFT ') + str(output / 'report.json'))
    return 0 if result['passed'] else 2


if __name__ == '__main__':
    sys.exit(main())

