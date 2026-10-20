"""Validate the completed G2-E evidence bundle against current source/fixtures."""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def audit(paths):
    observed = set()
    negatives = set()
    protected = None
    records = []
    for path in paths:
        path = Path(path).resolve()
        r = json.loads(path.read_text(encoding='utf-8'))
        require(r['passed'] and not r.get('failure'), 'failed report ' + str(path))
        for group in ('source_sha256', 'protected_sha256'):
            for source, sha in r[group].items():
                require(digest(source) == sha, 'source changed: ' + source)
        if protected is None:
            protected = r['protected_sha256']
        require(protected == r['protected_sha256'], 'production baseline differs')
        fixture = Path(r['fixture'])
        fr = json.loads((fixture / 'report.json').read_text(encoding='utf-8'))
        require(fr['passed'], 'invalid fixture report')
        for name, sha in fr['files'].items():
            require(digest(fixture / name) == sha and digest(path.parent / name) == sha,
                    'fixture changed: ' + name)
        for source, sha in fr['sources'].items():
            require(digest(source) == sha, 'oracle source changed: ' + source)
        for stage in r['stages']:
            require(not stage['timeout'], 'timed out stage')
            log = Path(stage['log']).read_text(encoding='utf-8', errors='replace')
            if stage['stage'].startswith('version_'):
                require('v2021.1' in log, 'wrong tool version')
            elif stage['stage'] != 'negative':
                require(stage['exit_code'] == 0 and not re.search(
                    r'^(?:Fatal:|ERROR:|Error:|WARNING:)', log, re.M), 'positive stage diagnostic')
        markers = []
        for run in r['runs']:
            key = (run['suite'], run['seed'])
            require(key not in observed and run['passed'], 'duplicate/failed run')
            observed.add(key)
            log = Path(run['log']).read_text(encoding='utf-8')
            pattern = (r'^FE_SEQ_PASS full_jobs=19 mutations=640 checks=677 stalls=([1-9][0-9]*) pending=0$'
                       if key[0] == 'sequencer' else
                       r'^FE_JOB_PASS jobs=5 frames=505 bytes=20200 abort=5 flush=1 reset=1 errors=12 last_ack_holds=5 stalls=([1-9][0-9]*) pending=0$')
            require(len(re.findall(pattern, log, re.M)) == 1, 'count/marker mismatch')
            markers.append({'suite': key[0], 'seed': key[1], 'marker': run['marker'],
                            'log_sha256': digest(run['log'])})
        for case in r['negative_checks']:
            require(case['passed'], 'failed negative audit')
            log = (Path(case['directory']) / 'negative.log').read_text(encoding='utf-8')
            fatals = re.findall(r'^Fatal: (.+)$', log, re.M)
            require(len(fatals) == 1 and case['expected_error'] in fatals[0]
                    and '_PASS' not in log and not re.search(r'^ERROR:', log, re.M),
                    'negative audit did not reject precisely')
            negatives.add(case['case'])
        records.append({'report': str(path), 'sha256': digest(path), 'runs': markers})
    require(observed == {(s, k) for s in ('sequencer', 'job') for k in (1, 7)},
            'need both suites and both seeds')
    require(negatives == {'job_features.mem', 'job_power.mem', 'job_counts.mem', 'program.mem'},
            'negative matrix incomplete')
    historical = []
    for name in ('kws-fe-rtl-20260925-231513', 'kws-fe-fft-20260925-233855',
                 'kws-fe-energy-20260925-235805', 'kws-fe-log-20260926-002117'):
        path = ROOT / 'build' / name / 'report.json'
        r = json.loads(path.read_text(encoding='utf-8'))
        require(r['passed'], 'historical baseline did not pass')
        for source, sha in r['source_sha256'].items():
            require(digest(source) == sha, 'historical source changed: ' + source)
        historical.append({'report': str(path), 'sha256': digest(path),
                           'unchanged_source_count': len(r['source_sha256'])})
    return {'passed': True, 'scope': 'evidence audit, not additional RTL/UVM simulations',
            'reports': records, 'historical_unchanged': historical,
            'protected_files': len(protected), 'negative_cases': sorted(negatives),
            'audit_source_sha256': digest(__file__)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--reports', nargs='+', type=Path, required=True)
    args = ap.parse_args()
    result = audit(args.reports)
    out = ROOT / 'build' / ('kws-fe-job-audit-' + datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(exist_ok=False)
    (out / 'report.json').write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print('PASS ' + str(out / 'report.json'))


if __name__ == '__main__':
    main()
