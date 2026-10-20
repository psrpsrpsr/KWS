"""Independent, fail-closed audit of G3-B numerical/transport evidence."""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
PASS = 'PCM_CHAIN_PASS jobs=2 frames=202 feature_bytes=8080 logits_bytes=24 padding_bytes=8 completions=2 macro=33334 pending=0'
DIAGNOSTIC = re.compile(r'^(?:WARNING:|ERROR:|Error:|Fatal:)', re.M)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def need(value, why):
    if not value: raise ValueError(why)


def verify_positive(log):
    need(not DIAGNOSTIC.search(log), 'diagnostic in positive log')
    need(log.splitlines().count(PASS) == 1, 'missing/duplicate/nonconserving PASS')
    need(len(re.findall(r'^CHAIN_LOADED selected_checkpoint=815afd99 model=4b574645 program=4b574669$', log, re.M)) == 1, 'wrong model binding')
    for i in range(2):
        need(len(re.findall(rf'^CHAIN_FEATURE sample={i} bytes=4040 frames=101 descriptors=505 cycles=[1-9][0-9]*$', log, re.M)) == 1, 'feature count')
        need(len(re.findall(rf'^CHAIN_JOB sample={i} matched=1 FE_R=4000 FE_W=505 NPU_R=505 NPU_W=2 retired=69 cim=19 nfu=50 barriers=44 swaps=20 total_cycles=[1-9][0-9]*$', log, re.M)) == 1, 'job count')
        need(len(re.findall(rf'^CHAIN_STALL master={i} AR=[1-9][0-9]* AW=[1-9][0-9]* W=[1-9][0-9]* R=[1-9][0-9]* last_B=64$', log, re.M)) == 1, 'backpressure count')
    need(len(re.findall(r'^CHAIN_JOB ', log, re.M)) == 2 and len(re.findall(r'^CHAIN_FEATURE ', log, re.M)) == 2, 'extra jobs')


def audit(path):
    path = Path(path).resolve()
    report = json.loads(path.read_text(encoding='utf-8'))
    need(report['passed'] and not report.get('failure'), 'failed runner')
    need(not report['changed_sources'] and not report['changed_protected'], 'source changes')
    for group in ('sources', 'protected'):
        for p, h in report[group].items(): need(sha(p) == h, 'source drift: ' + p)
    fixture = Path(report['fixture'])
    fr = json.loads((fixture / 'report.json').read_text(encoding='utf-8'))
    need(fr['passed'] and fr['packed_checks'] == 648 and fr['checkpoint_sha256'] == report['checkpoint_sha256'] ==
         '815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2', 'checkpoint binding')
    need(fr['image_sha256'] == report['image_sha256'] == sha(fixture / 'program/model_image.bin'), 'image binding')
    need(fr['model_id'] == 0x4b574645 and fr['program_id'] == 0x4b574669, 'image identities')
    for p, h in fr['sources'].items(): need(sha(p) == h, 'oracle source drift')
    for p, h in fr['generated'].items(): need(sha(fixture / p) == h, 'generated image/projection drift')
    need(sha(fixture / 'packed_verify.json') == fr['packed_report_sha256'], 'packed evidence drift')
    packed = json.loads((fixture / 'packed_verify.json').read_text(encoding='utf-8'))
    need(packed['status'] == 'PASS' and packed['comparison_count'] == 648, 'packed comparison failed')
    source_manifest = Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main/artifacts/bcresnet_e2e_w8a8_v1/golden/manifest.json')
    source_samples = json.loads(source_manifest.read_text(encoding='utf-8'))['metadata']['samples'][:2]
    need([s['index'] for s in source_samples] == [0, 1] and [s['label'] for s in source_samples] == [5, 0], 'sample identity')
    for sample in source_samples: need(sha(sample['path']) == sample['sha256'], 'source WAV drift')
    for p, h in fr['assets'].items():
        need(sha(fixture / 'assets' / p) == h and sha(path.parent / p) == h, 'simulation asset drift')
    records = []
    for item in report['stages']:
        log = Path(item['log']).read_text(encoding='utf-8', errors='replace')
        need(not item['timeout'], 'timed-out stage')
        if item['stage'].startswith('version_'):
            need('v2021.1' in log and item['exit_code'] in (0, 1), 'tool version')
        elif item['stage'] != 'negative':
            need(item['exit_code'] == 0 and not DIAGNOSTIC.search(log), 'positive stage diagnostics')
        records.append(dict(path=item['log'], sha256=sha(item['log'])))
    need(len(report['runs']) == 2 and {r['seed'] for r in report['runs']} == {1, 7}, 'seed matrix')
    for run in report['runs']:
        need(run['passed'], 'failed run')
        verify_positive(Path(run['log']).read_text(encoding='utf-8'))
        for p, h in fr['assets'].items(): need(sha(Path(run['log']).parent / p) == h, 'worker fixture drift')
    expected = {'handoff': 'NPU input differs from committed FE feature', 'logit': 'network logits mismatch'}
    need(len(report['negatives']) == 2 and {n['case'] for n in report['negatives']} == set(expected), 'negative matrix')
    for case in report['negatives']:
        directory = Path(case['directory'])
        log = (directory / 'negative.log').read_text(encoding='utf-8')
        need(case['passed'] and case['expected'] == expected[case['case']] and log.count('Fatal:') == 1 and
             expected[case['case']] in log and 'PCM_CHAIN_PASS' not in log and not re.search(r'^(?:ERROR:|WARNING:)', log, re.M), 'negative mismatch')
        need('CHAIN_FEATURE sample=0 bytes=4040 frames=101 descriptors=505 ' in log and 'CHAIN_JOB ' not in log, 'negative did not exercise actual handoff')
        for p, h in fr['assets'].items(): need(sha(directory / p) == h, 'negative fixture changed unexpectedly')
    old_image = ROOT / 'build/w8a8_program/model_image.bin'
    need(sha(old_image) == '0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f', 'old NPU image changed')
    historical = []
    for name in ('kws-fe-axi-20261003-215429', 'kws-fe-axi-20261003-215540'):
        p = ROOT / 'build' / name / 'report.json'
        old = json.loads(p.read_text(encoding='utf-8'))
        need(old['passed'], 'historical failure')
        for group in ('source_sha256', 'protected_sha256'):
            for source, h in old[group].items(): need(sha(source) == h, 'historical code changed: ' + source)
        historical.append(dict(path=str(p), sha256=sha(p), protected=len(old['protected_sha256'])))
    return dict(passed=True, scope='evidence/source audit, no extra simulation or accuracy claim',
                run=str(path), run_sha256=sha(path), fixture=str(fixture),
                image_sha256=fr['image_sha256'], checkpoint_sha256=fr['checkpoint_sha256'],
                packed_checks=648, seeds=[1, 7], distinct_audio=2, source_samples=source_samples, successful_jobs=4, frames=404,
                feature_bytes=16160, logits_bytes=48, padding_bytes=16, protected_files=len(report['protected']),
                historical=historical, logs=records, negative_cases=sorted(expected), audit_sha256=sha(__file__))


def self_test(log):
    verify_positive(log)
    bad = [log.replace('pending=0', 'pending=1'), log.replace('jobs=2', 'jobs=0'),
           log.replace('NPU_R=505', 'NPU_R=504'), log.replace('master=1', 'master=0'),
           log + '\n' + PASS, log + '\nFatal: hidden failure',
           log.replace('selected_checkpoint=815afd99', 'selected_checkpoint=4fbe339b'),
           log.replace('sample=1', 'sample=0')]
    for index, value in enumerate(bad):
        try: verify_positive(value)
        except ValueError: continue
        raise ValueError('audit accepted mutation ' + str(index))
    return len(bad)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--report', type=Path, required=True)
    args = ap.parse_args()
    result = audit(args.report)
    run = json.loads(args.report.read_text(encoding='utf-8'))['runs'][0]
    result['audit_negative_mutations'] = self_test(Path(run['log']).read_text(encoding='utf-8'))
    out = ROOT / 'build' / ('kws-pcm-chain-audit-' + datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(exist_ok=False)
    (out / 'report.json').write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print('PASS ' + str(out / 'report.json'))


if __name__ == '__main__':
    main()

