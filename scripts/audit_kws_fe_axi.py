"""Current-source/fixture/trace audit for the FE AXI milestone."""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def need(value, why):
    if not value:
        raise ValueError(why)


def audit(paths):
    seen, negatives, records = set(), set(), []
    baseline = None
    for p in paths:
        p = Path(p).resolve()
        r = json.loads(p.read_text(encoding='utf-8'))
        need(r['passed'] and not r.get('failure'), 'failed run ' + str(p))
        for group in ('source_sha256', 'protected_sha256'):
            for source, digest in r[group].items():
                need(sha(source) == digest, 'source drift: ' + source)
        if baseline is None:
            baseline = r['protected_sha256']
        need(baseline == r['protected_sha256'], 'incompatible production baselines')
        fixture = Path(r['fixture'])
        fr = json.loads((fixture / 'report.json').read_text(encoding='utf-8'))
        need(fr['passed'], 'fixture failure')
        for name, digest in fr['files'].items():
            need(sha(fixture / name) == digest and sha(p.parent / name) == digest, 'fixture drift')
        for source, digest in fr['sources'].items():
            need(sha(source) == digest, 'golden source drift')
        logs = []
        for item in r['stages']:
            log = Path(item['log']).read_text(encoding='utf-8', errors='replace')
            need(not item['timeout'], 'timeout')
            if item['stage'].startswith('version_'):
                need('v2021.1' in log, 'wrong simulator')
            elif item['stage'] != 'negative':
                need(item['exit_code'] == 0 and not re.search(r'^(?:WARNING:|ERROR:|Error:|Fatal:)', log, re.M), 'positive diagnostic')
            logs.append(dict(path=item['log'], sha256=sha(item['log'])))
        for run in r['runs']:
            key = run['suite'], run['seed']
            need(key not in seen and run['passed'], 'duplicate/failed simulation')
            seen.add(key)
            prefix = ('REAL=0 jobs=2 checks=36 mutations=0 aborts=10 faults=13 poisons=3 flushes=4' if key[0] == 'transport' else
                      'REAL=1 jobs=2 checks=655 mutations=640 aborts=1 faults=0 poisons=1 flushes=0')
            pattern = r'^FE_AXI_PASS ' + prefix + r' ar_stalls=[1-9][0-9]* aw_stalls=[1-9][0-9]* w_stalls=[1-9][0-9]* r_stalls=[1-9][0-9]* final_b_holds=2 pending=0$'
            log = Path(run['log']).read_text(encoding='utf-8')
            need(len(re.findall(pattern, log, re.M)) == 1, 'count mismatch')
        for negative in r['negative_checks']:
            log = (Path(negative['directory']) / 'negative.log').read_text(encoding='utf-8')
            need(negative['passed'] and log.count('Fatal:') == 1 and negative['expected_error'] in log
                 and '_PASS' not in log and not re.search(r'^ERROR:', log, re.M), 'negative checker failed')
            negatives.add(negative['case'])
        records.append(dict(path=str(p), sha256=sha(p), runs=r['runs'], logs=logs))
    need(seen == {(s, k) for s in ('transport', 'full') for k in (1, 7)}, 'incomplete suite/seed matrix')
    need(negatives == {'bad_feature', 'zero_counts'}, 'incomplete negative matrix')
    historical = []
    for name in ('kws-fe-rtl-20260925-231513', 'kws-fe-fft-20260925-233855', 'kws-fe-energy-20260925-235805',
                 'kws-fe-log-20260926-002117', 'kws-fe-job-20260926-005327', 'kws-fe-job-20260926-005843', 'kws-fe-job-20260926-005854'):
        p = ROOT / 'build' / name / 'report.json'
        r = json.loads(p.read_text(encoding='utf-8'))
        need(r['passed'], 'failed historical evidence')
        for source, digest in r['source_sha256'].items():
            need(sha(source) == digest, 'historical source drift: ' + source)
        historical.append(dict(path=str(p), sha256=sha(p), unchanged_sources=len(r['source_sha256'])))
    return dict(passed=True, scope='evidence audit only; no additional simulation/coverage', records=records,
                historical=historical, protected_files=len(baseline), negative_cases=sorted(negatives), audit_sha256=sha(__file__))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--reports', nargs='+', type=Path, required=True)
    args = ap.parse_args()
    result = audit(args.reports)
    out = ROOT / 'build' / ('kws-fe-axi-audit-' + datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(exist_ok=False)
    (out / 'report.json').write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print('PASS ' + str(out / 'report.json'))


if __name__ == '__main__':
    main()
