"""FE CSR unit and AXI-Lite-controlled PCM chain, standalone SV XSim 2021.1."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import shutil
import sys
import threading
from run_abi2_uvm import ROOT, DEFAULT_BIN, run_stage, sha256_file, SIM_ERROR_RE, source_inventory


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--fixture', type=Path, required=True)
    ap.add_argument('--seeds', nargs='+', type=int, default=[1, 7])
    ap.add_argument('--negative', action='store_true')
    ap.add_argument('--suite', choices=['csr', 'transport', 'chain'], default='csr')
    args = ap.parse_args()
    if len(args.seeds) != len(set(args.seeds)) or not args.seeds:
        raise ValueError('seeds must be distinct and nonempty')
    fixture = args.fixture.resolve()
    fr = json.loads((fixture / 'report.json').read_text(encoding='utf-8'))
    if not fr['passed'] or fr['packed_checks'] != 648 or fr['checkpoint_sha256'] != '815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2':
        raise ValueError('wrong selected checkpoint fixture')
    for name, digest in fr['assets'].items():
        if sha256_file(fixture / 'assets' / name) != digest: raise ValueError('asset drift: ' + name)
    for name, digest in fr['generated'].items():
        if sha256_file(fixture / name) != digest: raise ValueError('generated image/golden drift: ' + name)
    for path, digest in fr['sources'].items():
        if sha256_file(Path(path)) != digest: raise ValueError('source oracle drift: ' + path)
    if sha256_file(fixture / 'packed_verify.json') != fr['packed_report_sha256']: raise ValueError('packed report drift')
    work = ROOT / 'build' / ('kws-fe-control-' + datetime.now().strftime('%Y%m%d-%H%M%S'))
    work.mkdir(exist_ok=False)
    for name in fr['assets']: shutil.copyfile(fixture / 'assets' / name, work / name)
    filelist = ROOT / 'rtl/v1/abi2_axi/files.f'
    sources = [ROOT / p.strip() for p in filelist.read_text().splitlines() if p.strip() and not p.startswith('#')]
    sources += sorted((p for directory in ('rtl/v1/frontend','rtl/kws/frontend') for p in (ROOT/directory).glob('*.sv')))
    sources += [ROOT / 'tb/v1/models/abi2_cim_macro_model.sv', ROOT / 'tb/v1/frontend/kws_fe_csr_tb.sv', ROOT / 'tb/v1/frontend/kws_fe_control_transport_tb.sv', ROOT / 'tb/v1/frontend/kws_fe_control_chain_tb.sv']
    inventory = source_inventory(sources, [ROOT])
    watched = [Path(p['path']) for p in inventory] + [Path(__file__), ROOT / 'scripts/run_abi2_uvm.py', filelist, fixture / 'report.json']
    baseline_path = ROOT / 'build/kws-pcm-chain-20261003-230335/report.json'
    baseline = json.loads(baseline_path.read_text(encoding='utf-8'))
    protected = [Path(p) for p in baseline['protected']]
    for p in protected:
        if sha256_file(p) != baseline['protected'][str(p)]: raise ValueError('historical production source drift: ' + str(p))
    report = dict(passed=False, scope=__doc__, started_utc=datetime.now(timezone.utc).isoformat(),
                  suite=args.suite, baseline_report=str(baseline_path), fixture=str(fixture), checkpoint_sha256=fr['checkpoint_sha256'], image_sha256=fr['image_sha256'],
                  sources={str(p): sha256_file(p) for p in watched},
                  protected={str(p): sha256_file(p) for p in protected}, stages=[], runs=[], negatives=[])
    report_lock = threading.Lock()
    def save():
        (work / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    def stage(name, command, cwd=work, version=False, expected=None):
        item, log = run_stage(command, cwd, name, 1800)
        with report_lock:
            report['stages'].append(item); save()
        if expected:
            if item['timeout'] or item['exit_code'] != 0 or log.count('Fatal:') != 1 or expected not in log or ('FE_CONTROL_CHAIN_PASS' in log or 'FE_CSR_PASS' in log) or re.search(r'^(?:ERROR:|WARNING:)', log, re.M):
                raise ValueError('negative rejection mismatch: ' + log[-3500:])
        elif item['timeout'] or item['exit_code'] not in ((0, 1) if version else (0,)) or SIM_ERROR_RE.search(log) or 'cannot be opened' in log or re.search(r'^WARNING:', log, re.M):
            raise ValueError(name + ': ' + log[-3500:])
        if version and 'v2021.1' not in log: raise ValueError('wrong simulator version')
        return log
    def command(seed=1):
        return [str(DEFAULT_BIN / 'xsim.bat'), args.suite, '--R', '--onerror', 'quit', '--onfinish', 'quit',
                '--nosignalhandlers', '--sv_seed', str(seed), '--testplusarg', f'"SEED={seed}"']
    print('OUTPUT=' + str(work), flush=True)
    try:
        for tool in ('xvlog', 'xelab', 'xsim'):
            stage('version_' + tool, [str(DEFAULT_BIN / (tool + '.bat')), '--version'], version=True)
        stage('compile', [str(DEFAULT_BIN / 'xvlog.bat'), '--sv', '--include', str(ROOT), *map(str, sources)])
        top = dict(csr='kws_fe_csr_tb', transport='kws_fe_control_transport_tb', chain='kws_fe_control_chain_tb')[args.suite]
        stage('elab', [str(DEFAULT_BIN / 'xelab.bat'), top, '--snapshot', args.suite, '--timescale', '1ns/1ps', '--mt', 'off'])
        def directory_for(name):
            directory = work / name; directory.mkdir()
            shutil.copytree(work / 'xsim.dir', directory / 'xsim.dir')
            for n in fr['assets']: shutil.copyfile(fixture / 'assets' / n, directory / n)
            return directory
        def positive(seed):
            directory = directory_for('seed_' + str(seed))
            log = stage('run', command(seed), cwd=directory)
            if args.suite == 'csr':
                matches = re.findall(r'^FE_CSR_PASS checks=([1-9][0-9]*) requests=([1-9][0-9]*) boot=15 jobs=6 results=5 flush_cancel=1 pending=0$', log, re.M)
                if len(matches) != 1 or int(matches[0][0]) < 140 or int(matches[0][1]) < 100: raise ValueError('missing CSR conservation')
                marker = next(s for s in log.splitlines() if s.startswith('FE_CSR_PASS '))
            elif args.suite == 'transport':
                marker = 'FE_CONTROL_TRANSPORT_PASS preflights=4 aborts=2 poison=1 flushes=2 AR=4 R=5 results=7 pending=0'
                if log.splitlines().count(marker) != 1: raise ValueError('transport conservation')
            else:
                marker = 'FE_CONTROL_CHAIN_PASS jobs=2 frames=202 feature_bytes=8080 logits_bytes=24 padding_bytes=8 completions=2 macro=33334 pending=0'
                if log.splitlines().count(marker) != 1 or len(re.findall(r'^CHAIN_JOB sample=[01] matched=1 ', log, re.M)) != 2:
                    raise ValueError('missing/nonconserving chain pass: ' + log[-2500:])
                if len(re.findall(r'^CHAIN_STALL master=[01] AR=[1-9][0-9]* AW=[1-9][0-9]* W=[1-9][0-9]* R=[1-9][0-9]* last_B=64$', log, re.M)) != 2:
                    raise ValueError('missing backpressure evidence')
                if len(re.findall(r'^FE_CONTROL_TRAFFIC reads=([1-9][0-9]*) writes=([1-9][0-9]*) R=([1-9][0-9]*) B=([1-9][0-9]*) pending=0$', log, re.M)) != 1:
                    raise ValueError('missing FE control traffic')
            with report_lock:
                report['runs'].append(dict(seed=seed, passed=True, marker=marker,
                                           observations=[s for s in log.splitlines() if s.startswith(('CHAIN_', 'FE_CONTROL_'))], log=str(directory / 'run.log')))
                print(marker, flush=True); save()
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(positive, args.seeds))
        if args.negative and args.suite != 'transport':
            def negative(case):
                name, plusarg, expected = case
                directory = directory_for('negative_' + name)
                stage('negative', command() + ['--testplusarg', f'"{plusarg}=1"'], cwd=directory, expected=expected)
                with report_lock:
                    report['negatives'].append(dict(case=name, passed=True, expected=expected, directory=str(directory))); save()
            cases = ([('bad_expect', 'BAD_EXPECT', 'CSR read mismatch')] if args.suite == 'csr' else
                     [('handoff', 'CORRUPT_HANDOFF', 'NPU input differs from committed FE feature'),
                      ('logit', 'CORRUPT_LOGIT', 'network logits mismatch')])
            with ThreadPoolExecutor(max_workers=2) as pool:
                list(pool.map(negative, cases))
        report['changed_sources'] = [p for p, h in report['sources'].items() if sha256_file(Path(p)) != h]
        report['changed_protected'] = [p for p, h in report['protected'].items() if sha256_file(Path(p)) != h]
        report['passed'] = bool(report['runs']) and not report['changed_sources'] and not report['changed_protected']
    except Exception as exc:
        report['failure'] = repr(exc); print(exc, flush=True)
    report['finished_utc'] = datetime.now(timezone.utc).isoformat(); save()
    print(('PASS ' if report['passed'] else 'FAIL ') + str(work / 'report.json'), flush=True)
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    sys.exit(main())



