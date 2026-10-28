"""Isolated FE AXI64 transport and real PCM-to-feature regression (XSim 2021.1)."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import shutil
import sys
from run_abi2_uvm import ROOT, DEFAULT_BIN, run_stage, sha256_file, SIM_ERROR_RE


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--fixture', type=Path, required=True)
    ap.add_argument('--suite', choices=['all', 'transport', 'full'], default='all')
    ap.add_argument('--seeds', nargs='+', type=int, default=[1, 7])
    ap.add_argument('--audit', action='store_true')
    args = ap.parse_args()
    fixture = args.fixture.resolve()
    fr = json.loads((fixture / 'report.json').read_text(encoding='utf-8'))
    if not fr['passed'] or any(sha256_file(fixture / n) != h for n, h in fr['files'].items()):
        raise ValueError('fixture drift')
    for p, h in fr['sources'].items():
        if sha256_file(Path(p)) != h:
            raise ValueError('golden source drift: ' + p)
    work = ROOT / 'build' / ('kws-fe-axi-' + datetime.now().strftime('%Y%m%d-%H%M%S'))
    work.mkdir(exist_ok=False)
    for n in fr['files']:
        shutil.copyfile(fixture / n, work / n)
    suites = ['transport', 'full'] if args.suite == 'all' else [args.suite]
    sources = sorted((p for directory in ('rtl/v1/frontend','rtl/kws/frontend') for p in (ROOT/directory).glob('*.sv'))) + [ROOT / 'tb/v1/frontend/kws_fe_axi_tb.sv']
    watched = sources + list((p for directory in ('rtl/v1/frontend','rtl/kws/frontend') for p in (ROOT/directory).glob('*.svh'))) + [Path(__file__), ROOT / 'scripts/run_abi2_uvm.py', fixture / 'report.json']
    protected = [p for folder in ('rtl/v1/abi2', 'rtl/v1/abi2_axi', 'tb/v1/abi2_uvm') for p in (ROOT / folder).rglob('*') if p.is_file()]
    report = dict(passed=False, scope='standalone SV FE AXI64, transport mock and real numerical core separately identified; not UVM/classifier/STA',
                  started_utc=datetime.now(timezone.utc).isoformat(), fixture=str(fixture),
                  source_sha256={str(p): sha256_file(p) for p in watched},
                  protected_sha256={str(p): sha256_file(p) for p in protected}, stages=[], runs=[], negative_checks=[])

    def save():
        (work / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')

    def stage(name, command, cwd=work, version=False, expected=None):
        item, log = run_stage(command, cwd, name, 900)
        report['stages'].append(item)
        save()
        if expected:
            if item['timeout'] or log.count('Fatal:') != 1 or expected not in log or '_PASS' in log or re.search(r'^ERROR:', log, re.M):
                raise ValueError('negative did not reject precisely: ' + log[-2500:])
        elif item['timeout'] or item['exit_code'] not in ((0, 1) if version else (0,)) or SIM_ERROR_RE.search(log) or 'cannot be opened' in log:
            raise ValueError(name + ': ' + log[-3500:])
        if version and 'v2021.1' not in log:
            raise ValueError('tool version mismatch')
        return log

    def command(suite, seed=1):
        return [str(DEFAULT_BIN / 'xsim.bat'), suite, '--R', '--onerror', 'quit', '--onfinish', 'quit', '--nosignalhandlers',
                '--sv_seed', str(seed), '--testplusarg', f'"SEED={seed}"']

    print('OUTPUT=' + str(work), flush=True)
    try:
        for tool in ('xvlog', 'xelab', 'xsim'):
            stage('version_' + tool, [str(DEFAULT_BIN / (tool + '.bat')), '--version'], version=True)
        stage('compile', [str(DEFAULT_BIN / 'xvlog.bat'), '--sv', '--include', str(ROOT), *map(str, sources)])
        for suite in suites:
            stage('elab_' + suite, [str(DEFAULT_BIN / 'xelab.bat'), 'kws_fe_axi_' + suite + '_tb', '--snapshot', suite, '--timescale', '1ns/1ps', '--mt', 'off'])
            for seed in args.seeds:
                log = stage(suite + '_' + str(seed), command(suite, seed))
                prefix = ('REAL=0 jobs=2 checks=36 mutations=0 aborts=10 faults=13 poisons=3 flushes=4' if suite == 'transport' else
                          'REAL=1 jobs=2 checks=655 mutations=640 aborts=1 faults=0 poisons=1 flushes=0')
                pattern = r'^FE_AXI_PASS ' + prefix + r' ar_stalls=([1-9][0-9]*) aw_stalls=([1-9][0-9]*) w_stalls=([1-9][0-9]*) r_stalls=([1-9][0-9]*) final_b_holds=([1-9][0-9]*) pending=0$'
                if len(re.findall(pattern, log, re.M)) != 1:
                    raise ValueError('missing/nonconserving PASS: ' + log[-2500:])
                marker = next(line for line in log.splitlines() if line.startswith('FE_AXI_PASS '))
                report['runs'].append(dict(suite=suite, seed=seed, passed=True, marker=marker, log=str(work / (suite + '_' + str(seed) + '.log'))))
                print(marker, flush=True)
                save()
        if args.audit and 'transport' in suites:
            for name, expected in [('bad_feature', 'AXI feature oracle mismatch'), ('zero_counts', 'invalid AXI counts')]:
                directory = work / ('negative_' + name)
                directory.mkdir()
                shutil.copytree(work / 'xsim.dir', directory / 'xsim.dir')
                for n in fr['files']:
                    shutil.copyfile(fixture / n, directory / n)
                cmd = command('transport')
                if name == 'bad_feature':
                    cmd += ['--testplusarg', '"CORRUPT_FEATURE=1"']
                else:
                    lines = (directory / 'job_counts.mem').read_text().splitlines()
                    lines[0] = '00000000'
                    (directory / 'job_counts.mem').write_text('\n'.join(lines) + '\n')
                stage('negative', cmd, cwd=directory, expected=expected)
                report['negative_checks'].append(dict(case=name, passed=True, expected_error=expected, directory=str(directory)))
        report['changed_sources'] = [p for p, h in report['source_sha256'].items() if sha256_file(Path(p)) != h]
        report['changed_production'] = [p for p, h in report['protected_sha256'].items() if sha256_file(Path(p)) != h]
        report['passed'] = not report['changed_sources'] and not report['changed_production']
    except Exception as exc:
        report['failure'] = repr(exc)
        print(exc, flush=True)
    report['finished_utc'] = datetime.now(timezone.utc).isoformat()
    save()
    print(('PASS ' if report['passed'] else 'FAIL ') + str(work / 'report.json'), flush=True)
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    sys.exit(main())
