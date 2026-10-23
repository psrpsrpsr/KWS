"""Bind final STR1 acceptance claims to frozen reports and source bytes."""
from pathlib import Path
import hashlib
import json
import re
import sys

ROOT = Path(__file__).resolve().parents[4]
UNIT = 'build/kws-stream-rtl-20261024-015802-6cc45995/report.json'
SYSTEM = 'build/kws-stream-rtl-20261024-020212-2b633336/report.json'
DRIVER = 'build/str1-driver-20261024-014134-842959/report.json'
RAM = 'build/str1-ram-ledger-20261024-015344-901046.json'


def read(name):
    return json.loads((ROOT/name).read_text(encoding='utf-8'))


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    full = Path(sys.argv[1]).as_posix()
    reports = [UNIT, SYSTEM, full]
    matched = set()
    for name in reports:
        r = read(name)
        if name == full:
            assert r['status'] in ('elaborated', 'failed') and r.get('completed_groups') == 58, name
        else:
            assert r['status'] == 'passed', name
        for rel, digest in r['source_hashes'].items():
            assert sha((ROOT/name).parent/'source'/rel) == digest, (name, rel)
            if rel.startswith(('rtl/', 'generated/', 'soc/')) and '__pycache__' not in Path(rel).parts:
                assert sha(ROOT/rel) == digest, ('Current source differs', name, rel)
                matched.add(rel)
    assert len(read(UNIT)['runs']) == len(read(SYSTEM)['runs']) == 7
    assert read(DRIVER)['passed']
    log = (ROOT/SYSTEM).parent.joinpath('09-xsim.log').read_text()
    assert all(x in log for x in ['MIXED_FINITE PASS seq=101', 'MIXED_FINITE PASS seq=102', 'checks=497'])
    first = re.search(r'first_pcm_cycle=(\d+) first_logit_cycle=(\d+)', log)
    intervals = [int(x) for x in re.findall(r'LOGIT_INTERVAL cycles=(\d+)', log)]
    assert first and len(intervals) == 27
    result = dict(
        schema='kws_soc_str1_acceptance_v1', date='2026-10-24',
        implementation_commit='e13d979fc9edd186c94fc5ed4ecc3e8e22a41b3b',
        final_source_reports=[UNIT, SYSTEM], source_identity_reports=reports,
        full_soc_report=full,
        report_sha256={name:sha(ROOT/name) for name in reports+[DRIVER, RAM]},
        current_production_sources_matched=len(matched),
        module_tops_passed=7, subsystem_scenarios_passed=7,
        long_scenario=dict(pcm_samples=20640, i2s_slots=41279, feature_bytes=5120,
                           frames=128, records=28, checks=497, finite_tasks=2),
        timing=dict(sys_hz=25000000, selected_pcm_hz=16000,
                    first_pcm_cycle=int(first[1]), first_logits_last_beat_cycle=int(first[2]),
                    first_logits_latency_cycles=int(first[2])-int(first[1]),
                    interval_min_cycles=min(intervals), interval_max_cycles=max(intervals),
                    scope='Observed test endpoints; no worst-case bound or model-load time.'),
        ram_array_bytes=read(RAM)['total_ram_array_bytes'],
        c_driver_report=DRIVER, c_host_mock_checks=67, python_tests=26,
        full_soc=dict(status=read(full)['status'], completed_groups=read(full)['completed_groups'],
                      elaborated=read(full)['status']=='elaborated', functional_execution=False,
                      failure=read(full).get('error'),
                      excluded_testbench_sources=read(full).get('excluded_testbench_sources'),
                      tool_defines=read(full).get('tool_defines'), assertion_signoff=False),
        limitations=[
            'Startup configuration/START writes arriving after reclaim freeze may safely isolate; arbitrary-cycle clean cancellation is not guaranteed.',
            'Default manager timeout 65535 is not a proven worst bound; subsystem test uses 1000000.',
            'CPU accesses, partial interconnect/APB transport, L2 and Macro are test models; no CPU boot or board execution.',
            '28 streaming records remain startup=1, window_end 100..127; full history begins at216.',
            'Platform audio format/clocks, CPU boot/toolchain and physical Macro deferred by user; no physical CDC/STA/power signoff.'
        ])
    target = ROOT/'build/kws_soc_str1_v1/acceptance.json'
    target.write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8')
    print('ACCEPTANCE', len(reports), 'reports;', len(matched), 'production sources;', target)


if __name__ == '__main__':
    main()
