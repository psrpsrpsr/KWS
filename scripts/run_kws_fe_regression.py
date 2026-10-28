"""Immutable-snapshot FE regression. Unrelated UVM working-tree edits are out of scope.

Frozen model/oracles stay authenticated; tested sources are copied before compile.
Workspace changes after capture are reported, never confused with snapshot drift.
No historical report is rewritten and no UVM test is claimed by this runner.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import sys
import threading
from run_abi2_uvm import ROOT, DEFAULT_BIN, run_stage, source_inventory

CHECKPOINT = '815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2'
COMPILE_SOURCE_FORMAT = 'quoted-posix-snapshot-v1'
FIXTURES = {
    'base': 'kws-fe-rtl-fixture-20260925-230718',
    'fft': 'kws-fe-fft-fixture-20260925-233345',
    'energy': 'kws-fe-energy-fixture-20260925-235404',
    'log': 'kws-fe-log-fixture-20260926-001741',
    'job': 'kws-fe-job-fixture-20260926-004157',
    'control': 'kws-pcm-chain-assets-20261003-222250',
}
SUITES = {
    'stream_transport': ('kws_fe_axi_stream_job_tb', 'job'),
    'stream_tail': ('kws_fe_stream_control_tail_tb', 'control'),
    'stream_axi': ('kws_fe_axi_stream_tb', 'job'),
    'stream_axi_abort': ('kws_fe_axi_stream_tb', 'job'),
    'local_stream_fault': ('kws_fe_local_stream_fault_tb', 'job'),
    'stream_control': ('kws_fe_stream_control_tb', 'base'),
    'local_stream': ('kws_fe_local_stream_tb', 'job'),
    'pcm_ring': ('kws_fe_pcm_ring_tb', 'base'),
    'workspace_inplace': ('kws_fe_workspace_inplace_tb', 'energy'),
    'workspace_abort': ('kws_fe_workspace_abort_tb', 'job'),
    'workspace_alias': ('kws_fe_workspace_alias_tb', 'energy'),
    'agu': ('kws_fe_frame_agu_tb', 'base'),
    'bank_route': ('kws_fe_bank_route_tb', 'base'),
    'mel_ram': ('kws_fe_mel_ram_tb', 'energy'),
    'shared_mul': ('kws_fe_shared_mul_tb', 'base'),
    'arithmetic': ('kws_fe_arithmetic_tb', 'base'),
    'memory': ('kws_fe_memory_tb', 'base'),
    'frame': ('kws_fe_frame_win_tb', 'base'),
    'butterfly': ('kws_fe_fft_butterfly_tb', 'fft'),
    'fft': ('kws_fe_fft512_tb', 'fft'),
    'energy': ('kws_fe_energy_mac_tb', 'energy'),
    'power_mel': ('kws_fe_power_mel_tb', 'energy'),
    'log': ('kws_fe_log_quant_tb', 'log'),
    'pcm_int8': ('kws_fe_pcm_int8_tb', 'log'),
    'sequencer': ('kws_fe_sequencer_tb', 'job'),
    'job': ('kws_fe_local_top_tb', 'job'),
    'axi_transport': ('kws_fe_axi_transport_tb', 'job'),
    'axi_full': ('kws_fe_axi_full_tb', 'job'),
    'csr': ('kws_fe_csr_tb', 'control'),
    'transport': ('kws_fe_control_transport_tb', 'control'),
    'tail': ('kws_fe_control_tail_tb', 'control'),
    'chain': ('kws_fe_control_chain_tb', 'control'),
}
# This literal is frozen with the runner and read with ast.literal_eval by the
# closure auditor. RTL identity alone cannot substitute for coverage identity.
CAPABILITY_POLICY = {
    'stream_transport': ['stream_transport_matrix_v1', 'stream_transport_pack_x_v2'],
    'stream_tail': ['stream_tail_final_b_v1'],
    'stream_axi': ['stream_axi_two_job_v1'],
    'stream_axi_abort': ['stream_axi_abort_recovery_v1'],
    'local_stream_fault': ['local_stream_fault_v1'],
    'stream_control': ['stream_control_early_exit_v1'],
    'local_stream': ['local_stream_pcm_v1'],
    'pcm_ring': ['pcm_ring_storage_v1'],
    'workspace_inplace': ['inplace_lifetime_v1'],
    'workspace_abort': ['workspace_scope_v1', 'inplace_lifetime_v1'],
    'workspace_alias': [], 'agu': [], 'bank_route': [],
    'mel_ram': ['mel_x_guard_v1'], 'shared_mul': [], 'arithmetic': [], 'memory': [],
    'frame': ['frame_next_cancel_v1', 'frame_next_details_v1'], 'butterfly': [],
    'fft': ['fft_next_cancel_v1', 'fft_read_poison_v1'], 'energy': [],
    'power_mel': ['power_mel_read_poison_v1', 'pm_index_cancel_v2'], 'log': [],
    'pcm_int8': ['log_read_poison_v1'], 'sequencer': [],
    'job': ['job_mul_conservation_v1'], 'axi_transport': [], 'axi_full': [],
    'csr': ['csr_abort_4state_v1'], 'transport': [], 'tail': [], 'chain': [],
}
DIAGNOSTIC = re.compile(r'^(?:WARNING:|ERROR:|Error:|Fatal:|FATAL_ERROR|ERROR\s+\[)', re.M)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def require(ok, why):
    if not ok:
        raise ValueError(why)


def compile_response_text(files, snapshot):
    snapshot = Path(snapshot).resolve()
    paths = [Path(p).resolve() for p in files]
    require(paths and len(paths) == len(set(paths)) and all(p.is_relative_to(snapshot)
            and p.suffix.lower() in ('.sv', '.v') for p in paths), 'invalid response source paths')
    require(all(not any(c in p.as_posix() for c in ('"', '\r', '\n')) for p in paths), 'unsafe response source path')
    return ''.join('"' + p.as_posix() + '"\n' for p in paths)


def parse_compile_response(data, snapshot):
    text = data.decode('utf-8')
    lines = text.splitlines()
    require(lines and all(re.fullmatch(r'"[^"\r\n]+"', line) for line in lines), 'response contains options or malformed lines')
    paths = [Path(line[1:-1]) for line in lines]
    require(all(p.is_absolute() for p in paths), 'response source is not absolute')
    require(text == compile_response_text(paths, snapshot), 'response source format/noncanonical path')
    return [p.resolve() for p in paths]


def fixture_record(profile):
    root = ROOT / 'build' / FIXTURES[profile]
    report_bytes = (root / 'report.json').read_bytes()
    r = json.loads(report_bytes)
    require(r['passed'] and r['checkpoint_sha256'] == CHECKPOINT, 'fixture/checkpoint mismatch')
    for p, digest in r['sources'].items():
        require(sha(p) == digest, 'oracle source drift: ' + p)
    if profile == 'control':
        files = {'assets/' + p: h for p, h in r['assets'].items()}
        for p, h in r['generated'].items():
            require(sha(root / p) == h, 'image/golden drift: ' + p)
        require(sha(root / 'packed_verify.json') == r['packed_report_sha256'], 'packed report drift')
        require(r['packed_checks'] == 648, 'packed checks')
    else:
        files = r['files']
    for p, h in files.items():
        require(sha(root / p) == h, 'fixture drift: ' + p)
    return root, r, files, report_bytes


def check_negative(log, expected):
    lines = [line for line in log.splitlines() if DIAGNOSTIC.match(line)]
    require(len(lines) == 1 and lines[0].startswith('Fatal:') and expected in lines[0]
            and log.count('Fatal:') == 1 and not re.search(r'^\w+_PASS ', log, re.M)
            and 'cannot be opened' not in log, 'negative rejection mismatch')
    if expected.startswith(('FE_PCM_RING_CHECKER_FAIL ', 'FE_LOCAL_STREAM_CHECKER_FAIL ',
                            'FE_LOCAL_STREAM_FAULT_CHECKER_FAIL ', 'FE_STREAM_CONTROL_CHECKER_FAIL ',
                            'FE_AXI_STREAM_CHECKER_FAIL ', 'FE_STREAM_TAIL_CHECKER_FAIL ', 'FE_CSR_ABORT_ORACLE_FAIL ')):
        require(lines[0] == 'Fatal: ' + expected, 'storage/stream negative target identity')
    if expected.startswith('FE_CSR_ABORT_ORACLE_FAIL '):
        require_stream_marker_prefixes(log, ())  # Injection is before the first state completion.


def workspace_abort_cases(case_id=None, bridge=False):
    require(type(bridge) is bool and (case_id is None or type(case_id) is int and 1 <= case_id <= 6)
            and not (bridge and case_id is not None), 'invalid workspace selector')
    return [3, 6] if bridge else ([case_id] if case_id is not None else list(range(1, 7)))


def workspace_abort_expectations(case_id=None, bridge=False):
    case_ids = workspace_abort_cases(case_id, bridge)
    prefixes, multipliers = (1, 515, 9730, 10736, 10777, 514), (1, 484, 9698, 11196, 11197, 484)
    n = len(case_ids)
    requests = 1096355*n + sum(prefixes[c-1] for c in case_ids)
    muls = 1134836*n + sum(multipliers[c-1] for c in case_ids)
    retired = 505*n + sum((2 if c == 6 else c)-1 for c in case_ids)
    mode = 'bridge' if bridge else ('case' if case_id is not None else 'continuous')
    lines = {
        'PASS': f'FE_WORKSPACE_ABORT_PASS cases={n} aborts={n} recoveries={n} full_feature_bytes={4040*n} aligned={n} aligned_write={sum(c != 6 for c in case_ids)} aligned_mul={int(6 in case_ids)} local_requests={requests} local_responses={requests} pending=0',
        'TRAFFIC': f'FE_WORKSPACE_ABORT_TRAFFIC starts={2*n} core_results={2*n} PCM={32000*n} AR={502*n} R={8000*n} AW={33*n} W={505*n} B={33*n} retired={retired} reset=0 flush=0',
        'MUL': f'FE_WORKSPACE_ABORT_MUL accepted={muls} responses={muls} peak=4 pending=0',
        'SCOPE': f'FE_WORKSPACE_ABORT_SCOPE mode={mode} initial_resets=1 case_ids={",".join(map(str, case_ids))} jobs_without_reset={2*n}',
        'LIFETIME': f'FE_INPLACE_LIFETIME jobs={2*n} successes={n} aborted={n} frames={101*n} fft_stages={909*n} fft_pairs={232704*n} frame_writes={51712*n} fft_reads={465408*n} fft_writes={465408*n} power_reads={25957*n} power_writes={25957*n} mel_reads={49793*n} mel_writes={4040*n} log_reads={4040*n} feature_writes={4040*n} accepted={requests} responses={requests} pending=0',
    }
    details = []
    for case in case_ids:
        op, kind = (2, 'mul') if case == 6 else (case, 'write')
        cw, rw = (8, 9) if case % 2 else (9, 8)
        details.append(f'FE_WORKSPACE_ABORT_CASE case={case} kind={kind} op={op} cancel_wave={cw} recovery_wave={rw} cancelled_requests={prefixes[case-1]} cancelled_retired={op-1} cancelled_mul={multipliers[case-1]} recovery_requests=1096355 recovery_retired=505 recovery_mul=1134836 bytes=4040')
    return lines, details


def check_workspace_scope(log, case_id=None, bridge=False):
    expected = workspace_abort_expectations(case_id, bridge)[0]['SCOPE']
    require(log.splitlines().count(expected) == 1
            and len(re.findall(r'^FE_WORKSPACE_ABORT_SCOPE ', log, re.M)) == 1, 'workspace abort scope identity')


def invocation_identity(run):
    suite, seed = run['suite'], run['seed']
    case_id, bridge = run.get('case_id'), run.get('bridge', False)
    workspace_abort_cases(case_id, bridge)
    require(suite == 'workspace_abort' or case_id is None and not bridge, 'selector on non-workspace suite')
    return suite, seed, case_id or 0, bridge


def planned_invocations(suites, seeds, workspace_mode='continuous'):
    require(workspace_mode in ('continuous', 'batched'), 'unknown workspace abort mode')
    result = []
    for suite in suites:
        for seed in seeds:
            selectors = [(c, False) for c in range(1, 7)] + [(None, True)] if suite == 'workspace_abort' and workspace_mode == 'batched' else [(None, False)]
            for case_id, bridge in selectors:
                result.append(dict(suite=suite, seed=seed, case_id=case_id, bridge=bridge))
    return result


def validate_invocation_matrix(runs, suites, seeds, workspace_mode='continuous'):
    keys = [invocation_identity(run) for run in runs]
    expected = {invocation_identity(run) for run in planned_invocations(suites, seeds, workspace_mode)}
    require(len(keys) == len(set(keys)) and set(keys) == expected, 'incomplete/duplicate invocation matrix')
    return sorted({(suite, seed) for suite, seed, _, _ in keys})


def invocation_directory(suite, seed, case_id=None, bridge=False):
    invocation_identity(dict(suite=suite, seed=seed, case_id=case_id, bridge=bridge))
    suffix = '_bridge' if bridge else (f'_case_{case_id}' if case_id is not None else '')
    return f'{suite}_{seed}{suffix}'


def simulation_plusargs(suite, seed, case_id=None, bridge=False, injection=None):
    invocation_identity(dict(suite=suite, seed=seed, case_id=case_id, bridge=bridge))
    return ([f'SEED={seed}'] + ([f'TEST_CASE={case_id}'] if case_id is not None else [])
            + (['BRIDGE=1'] if bridge else [])
            + ([f'MODE={int(suite == "stream_axi_abort")}'] if suite in ('stream_axi', 'stream_axi_abort') else [])
            + (['CASE_ID=0'] if suite == 'stream_transport' else [])
            + (['TEST_CASE=-1'] if suite == 'stream_tail' else [])
            + ([f'{injection}=1'] if injection else []))


def stream_transport_expectations(include_pack_x=True):
    """Independent transaction-count matrix, not data extracted from a PASS.

    Status4 is the TB's reset-observation sentinel; it is not an RTL status.
    foreignR/B and ownR/B count manually injected POISON drain packets only.
    The initial offending response is counted by r_faults/b_faults instead.
    """
    details = []
    success = {(1, 0), (2, 0), (3, 0), (16, 0), (17, 1), (29, 1), (30, 1)}
    cancel = {(c, 0) for c in (4, 5, 6, 7, 8, 21, 31, 39, 40, 42)} | {(21, 1)}
    for case in range(1, 43):
        sub_count = 8 if case == 41 else 3 if case == 23 else 2 if case in (17, 21, 22, 29, 30, 31, 35, 42) or (case == 38 and include_pack_x) else 1
        for sub in range(sub_count):
            key = case, sub
            status = 0 if key in success else 1 if key in cancel else 3 if case == 41 else 4 if key == (30, 0) else 2
            why, address = (1 if case == 41 else 0), 0
            if status == 2:
                why = 0x30
                if key in ((18, 0), (42, 1)):why, address = 0x13, 0x2878
                elif case == 19:why, address = 0x11, 0x2800
                elif case == 20:why, address = 0x12, 0x2878
                elif case in range(23, 29) or key == (29, 0):why, address = 0x12, 0x2278
                elif case in (32, 36):why, address = 0x25, 0x12000
                elif case in (33, 37):why, address = 0x24, 0x12000
                elif case in (35, 38):why, address = 0x31, (15 if sub else 8) if case == 38 else 0
            record = dict(case=case, sub=sub, status=status, detail=f'{why:02x}', address=f'{address:016x}',
                wave=9 if key in ((2, 0), (30, 1)) else 8, begins=int(case != 41), starts=1, terminals=1,
                certificates=1, AR=250, R=4000, PCM=16000, discard=0, AW=0, W=0, B=0,
                features=0, bytes=0, zeroW=0, reports=1, acks=1, r_faults=0, b_faults=0,
                f_faults=0, foreignR=0, ownR=0, foreignB=0, ownB=0, pending=0)
            if case in (4, 6, 7, 14, 41) or key == (17, 0):
                record.update(starts=0, terminals=0, certificates=0)
            if key == (30, 0):record.update(terminals=0, certificates=0, reports=0, acks=0)
            traffic = None
            if case in (2, 3):traffic = (251, 4000, 16000)
            elif case in (4, 41):traffic = (0, 0, 0)
            elif case == 5:traffic = (16, 256, 1024)
            elif case == 6:traffic = (1, 16, 0)
            elif case == 7:traffic = (1, 16, 1)
            elif case in (18, 20) or key == (42, 1):traffic = (17, 272, 1084)
            elif case == 19:traffic = (17, 257, 1024)
            elif case in range(23, 29) or key == (29, 0):traffic = (5, 80, 316)
            elif key == (30, 0):traffic = (17, 256, 1024)
            if traffic:record.update(zip(('AR', 'R', 'PCM'), traffic))
            if case == 7:record['discard'] = 1
            elif case in (9, 10, 11, 12, 13, 15, 21) or key == (42, 0):record['discard'] = 14976
            elif case == 14 or key == (17, 0):record['discard'] = 16000
            elif case in (18, 20) or key == (42, 1):record['discard'] = 60
            if key in success or case == 31:
                record.update(AW=33 if case in (2, 3) else 32, W=505, B=33 if case in (2, 3) else 32, features=4040, bytes=4040)
            elif case in (8, 35):record['features'] = 1
            elif case in (32, 33, 34, 36, 37):record.update(AW=1, W=16, B=1, features=128, bytes=128)
            elif case == 38:record.update(AW=1, W=16, B=1, features=16 if sub else 9, bytes=8, zeroW=15)
            elif case == 39:record.update(AW=1, W=16, B=1, features=8, bytes=8, zeroW=15)
            elif case == 40:record.update(AW=1, W=16, B=1, features=8, bytes=0, zeroW=16)
            if case in (18, 19, 20, 23, 24, 25, 26, 27, 28) or key in ((29, 0), (42, 1)):record['r_faults'] = 1
            if case in (32, 33, 34, 36, 37):record['b_faults'] = 1
            if case in (35, 38):record['f_faults'] = 1
            if case in (19, 20):record.update(foreignR=1, ownR=1)
            elif case in range(23, 29):record.update(foreignR=1 if case == 23 and sub else (2, 3, 1, 1, 3, 2)[case-23], ownR=1)
            elif key == (29, 0):record['foreignR'] = 1
            if case in (33, 34):record.update(foreignB=1, ownB=1)
            elif case == 37:record['ownB'] = 1
            details.append('FE_AXI_STREAM_CASE ' + ' '.join(f'{k}={v}' for k, v in record.items()))
    marker = f'FE_AXI_STREAM_PASS selected=0 cases=42 checks={60 if include_pack_x else 59} successes=7 cancels=11 errors={33 if include_pack_x else 32} bad_configs=8 flushes=2 resets=1 permutations=6 aligned_drains=2 pending=0'
    return marker, details


def stream_tail_expectations(seed):
    return {
        'SCOPE': f'FE_STREAM_TAIL_SCOPE seed={seed} test_case=-1 initial_resets=1 jobs_without_reset=3',
        'PASS': 'FE_STREAM_CONTROL_TAIL_PASS jobs=3 results=3 aborts=1 faults=1 successes=1 aligned=2 feature_bytes=12120 pending=0',
        'TRAFFIC': 'FE_STREAM_TAIL_TRAFFIC reads=38 writes=44 R=38 B=44 AR=38 AW=44 W=44 pending=0',
        'FLOW': rf'FE_STREAM_TAIL_FLOW seed={seed} test_case=-1 begins=3 early_starts=3 primed_257=3 releases=303 credit_checks=753 tail_reservations=753 local_requests=3289065 local_responses=3289065 mul_requests=3404508 mul_responses=3404508 feature_requests=12120 credit_stalls=[1-9][0-9]* read_compute_overlap=[1-9][0-9]* local_read_overlap=[1-9][0-9]* pending=0',
    }


def check_new_stream_negative(suite, log, seed=1):
    require(suite in ('stream_transport', 'stream_tail'), 'unknown stream checker scope')
    require_stream_marker_prefixes(log, () if suite == 'stream_transport' else ('FE_STREAM_TAIL_SCOPE ',))
    if suite == 'stream_transport':
        require(not re.search(r'^FE_AXI_STREAM_', log, re.M), 'mock negative passed case/group/completion boundary')
    else:
        scope = stream_tail_expectations(seed)['SCOPE']
        require(log.splitlines().count(scope) == 1 and len(re.findall(r'^FE_STREAM_TAIL_SCOPE ', log, re.M)) == 1,
                'tail negative seed/selection/reset scope')
        require(not re.search(r'^FE_STREAM_(?:TAIL_(?:JOB|TRAFFIC|STALL|FLOW)|CONTROL_TAIL_PASS) ', log, re.M),
                'tail negative passed first-job/completion boundary')


def require_stream_marker_prefixes(log, allowed):
    """Reject undeclared FE records, including indented duplicates/unknowns."""
    for line in log.splitlines():
        if re.match(r'[ \t]*FE_', line):
            require(any(line.startswith(prefix) for prefix in allowed), 'undeclared stream FE marker: ' + line)


def stream_axi_expectations(suite):
    require(suite in ('stream_axi', 'stream_axi_abort'), 'unknown stream AXI mode')
    mode = int(suite == 'stream_axi_abort')
    successes = 2 - mode
    ar, reads, pcm, aw, writes, retired, releases, local, mul = (
        (501, 8000, 32000, 65, 1010, 1010, 202, 2192710, 2269672) if mode == 0 else
        (256, 4081, 16260, 32, 505, 510, 102, 1107566, 1146428))
    lines = {
        'SCOPE': f'FE_AXI_STREAM_SCOPE mode={mode} initial_resets=1 starts=2 same_epoch=17767 waves=8,9 jobs_without_reset=2',
        'PASS': f'FE_AXI_STREAM_PASS mode={mode} jobs=2 successes={successes} aborts={mode} bytes={4040*successes} AR={ar} R={reads} PCM={pcm} AW={aw} W={writes} B={aw} retired={retired} releases={releases} local_requests={local} local_responses={local} mul_requests={mul} mul_responses={mul} pending=0',
        'LIFETIME': f'FE_AXI_STREAM_LIFETIME mode={mode} jobs=2 successes={successes} aborted={mode} frames={101*successes} fft_stages={909*successes} fft_pairs={232704*successes} frame_writes={51712*successes} fft_reads={465408*successes} fft_writes={465408*successes} power_reads={25957*successes} power_writes={25957*successes} mel_reads={49793*successes} mel_writes={4040*successes} log_reads={4040*successes} feature_writes={4040*successes} accepted={local} responses={local} pending=0',
        'FLOW': rf'FE_AXI_STREAM_FLOW mode={mode} seed={{seed}} early_starts=2 primed_257=2 credit_checks={ar} tail_reservations={501 if mode == 0 else 255} credit_stalls=[1-9][0-9]* read_compute_overlap=[1-9][0-9]* local_read_overlap=[1-9][0-9]* final_b_events={successes} final_b_holds={32*successes} sample_real={96960 if mode == 0 else 49316} sample_dummy={mode}',
    }
    jobs = [f'FE_AXI_STREAM_JOB mode={mode} index=1 wave=8 ' + (
        'kind=success AR=251 R=4000 PCM=16000 AW=33 W=505 B=33 bytes=4040 retired=505 releases=101 local=1096355 mul=1134836 sample_real=48480 sample_dummy=0' if mode == 0 else
        'kind=cancel AR=6 R=81 PCM=260 AW=0 W=0 B=0 bytes=0 retired=5 releases=1 local=11211 mul=11592 sample_real=836 sample_dummy=1'),
        f'FE_AXI_STREAM_JOB mode={mode} index=2 wave=9 kind=success AR=250 R=4000 PCM=16000 AW=32 W=505 B=32 bytes=4040 retired=505 releases=101 local=1096355 mul=1134836 sample_real=48480 sample_dummy=0']
    return lines, jobs


def check_stream_axi_scope(suite, log):
    expected = stream_axi_expectations(suite)[0]['SCOPE']
    require(log.splitlines().count(expected) == 1 and len(re.findall(r'^FE_AXI_STREAM_SCOPE ', log, re.M)) == 1,
            'stream AXI mode/reset/generation scope')


def check_stream_axi_negative(suite, log, injection):
    check_stream_axi_scope(suite, log)
    require(injection in (('CORRUPT_FEATURE', 'BAD_LIFETIME') if suite == 'stream_axi' else ('CORRUPT_FEATURE',)),
            'unsupported stream AXI negative')
    # In cancel mode the feature-byte negative belongs to the recovery, AFTER
    # the real canceled first job has published and drained. Other negatives
    # terminate in job1, before its normal per-job completion marker.
    expected = stream_axi_expectations(suite)[1][:1] if suite == 'stream_axi_abort' else []
    require(re.findall(r'^FE_AXI_STREAM_JOB .+$', log, re.M) == expected
            and len(re.findall(r'^FE_AXI_STREAM_JOB ', log, re.M)) == len(expected),
            'stream AXI negative job/recovery boundary')
    require(not re.search(r'^FE_AXI_STREAM_(?:FLOW|LIFETIME|PASS) ', log, re.M),
            'stream AXI negative passed completion boundary')


READ_POISON_MARKERS = {
    'fft': 'FE_FFT_READ_POISON responses=4 errors=2 bad_tags=2 wait_a=2 wait_b=2 new_issues=0 recoveries=4 pending=0',
    'power_mel': 'FE_PM_READ_POISON responses=4 errors=2 bad_tags=2 power=2 mel=2 new_issues=0 recoveries=4 pending=0',
    'pcm_int8': 'FE_LOG_READ_POISON responses=2 errors=1 bad_tags=1 new_issues=0 recoveries=2 pending=0',
}
CSR_ABORT_MARKER = 'FE_CSR_ABORT_EQ states=3 vectors=2688 legacy_cmd=2688 abort_out=2688 clock_edges=0 requests_added=0 jobs_added=0 results_added=0 scope=combinational_4state_classes pending=0'
CSR_ABORT_STATES = [f'FE_CSR_ABORT_EQ_STATE state={state} vectors=896 legacy_cmd=896 abort_out=896 clock_edges=0 requests_added=0 jobs_added=0 results_added=0'
                    for state in ('idle', 'active', 'canceled')]
PM_INDEX_MARKER = 'FE_PM_INDEX_CANCEL checks=2 recoveries=2 aligned=2 readbacks=514 new_requests=0 new_mac=0 pending=0'
PM_INDEX_CASES = [f'FE_PM_INDEX_CANCEL_CASE index={index} requests={requests} responses={requests} writes={writes} aligned=1 status=1 recovery_requests=514 recovery_responses=514 recovery_writes=257 readbacks=257 pending=0'
                  for index, requests, writes in ((255, 512, 256), (256, 514, 257))]


def check_positive(suite, log, r, chain_validator=None, require_job_mul=False, require_mel_x=False,
                   require_inplace_lifetime=False, workspace_case=None, workspace_bridge=False,
                   require_workspace_scope=False, require_fft_next=False, require_read_poison=False,
                   require_frame_next=False, expected_seed=None, require_stream_pack_x=True,
                   require_csr_abort=False, require_pm_index=False):
    require(not DIAGNOSTIC.search(log) and 'cannot be opened' not in log, 'simulation diagnostic')
    if suite in ('stream_transport', 'stream_tail'):
        require_stream_marker_prefixes(log,
            ('FE_AXI_STREAM_CASE ', 'FE_AXI_STREAM_GROUP ', 'FE_AXI_STREAM_BOUNDARY ',
             'FE_AXI_STREAM_COVER ', 'FE_AXI_STREAM_PASS ') if suite == 'stream_transport' else
            ('FE_STREAM_TAIL_SCOPE ', 'FE_STREAM_TAIL_JOB ', 'FE_STREAM_TAIL_TRAFFIC ',
             'FE_STREAM_TAIL_STALL ', 'FE_STREAM_TAIL_FLOW ', 'FE_STREAM_CONTROL_TAIL_PASS '))
        require(workspace_case is None and not workspace_bridge, 'selector on complete stream matrix')
        require(type(expected_seed) is int and expected_seed > 0, 'stream matrix invocation seed required')
        require(len(re.findall(r'^\w+_PASS ', log, re.M)) == 1, 'extra pass marker')
        if suite == 'stream_transport':
            marker, details = stream_transport_expectations(require_stream_pack_x)
            require(re.findall(r'^FE_AXI_STREAM_CASE .+$', log, re.M) == details
                    and len(re.findall(r'^FE_AXI_STREAM_CASE ', log, re.M)) == (60 if require_stream_pack_x else 59),
                    'stream controller full ordered matrix identity')
            require(re.findall(r'^FE_AXI_STREAM_GROUP .+$', log, re.M)
                    == [f'FE_AXI_STREAM_GROUP case={c} completed=1' for c in range(1, 43)]
                    and len(re.findall(r'^FE_AXI_STREAM_GROUP ', log, re.M)) == 42,
                    'stream controller complete ordered group identity')
            cover = rf'FE_AXI_STREAM_COVER seed={expected_seed}' + ''.join(
                f' {field}=[1-9][0-9]*' for field in ('begin_stalls', 'core_stalls', 'ar_stalls', 'pcm_stalls',
                    'aw_stalls', 'w_stalls', 'full_blocks', 'early_starts', 'discard_no_credit', 'final_b_holds')) + ' permutations=6 aligned_drains=2'
            require(len(re.findall('^' + cover + '$', log, re.M)) == 1
                    and len(re.findall(r'^FE_AXI_STREAM_COVER ', log, re.M)) == 1, 'stream controller seed/boundary coverage')
            require(log.splitlines().count(marker) == 1, 'stream controller aggregate identity')
            boundary = 'FE_AXI_STREAM_BOUNDARY pre_cancel_service=1 final_b_service=1 ack_tail=1 ack_tail_terminal=1'
            require(log.splitlines().count(boundary) == 1 and len(re.findall(r'^FE_AXI_STREAM_BOUNDARY ', log, re.M)) == 1,
                    'stream controller observed coincident-handshake boundaries')
            return marker
        expected = stream_tail_expectations(expected_seed)
        for label in ('SCOPE', 'PASS', 'TRAFFIC'):
            prefix = expected[label].split()[0]
            require(log.splitlines().count(expected[label]) == 1 and len(re.findall('^' + prefix + ' ', log, re.M)) == 1,
                    'stream tail ' + label.lower() + ' identity')
        jobs = re.findall(r'^FE_STREAM_TAIL_JOB .+$', log, re.M)
        require(len(jobs) == 3 and len(re.findall(r'^FE_STREAM_TAIL_JOB ', log, re.M)) == 3, 'stream tail job count')
        for case, result in enumerate(('00000001', '00002502', '00000000')):
            require(re.fullmatch(rf'FE_STREAM_TAIL_JOB case={case} sample={case%2} epoch={100+case} result={result} features=4040 frames=101 retired=505 AR=251 R=4000 AW=33 W=505 B=33 cycles=[1-9][0-9]* pending=0', jobs[case]),
                    'stream tail case order/epoch/result/traffic')
        require(len(re.findall('^' + expected['FLOW'] + '$', log, re.M)) == 1
                and len(re.findall(r'^FE_STREAM_TAIL_FLOW ', log, re.M)) == 1, 'stream tail lifecycle/seed/overlap')
        stall = re.findall(r'^FE_STREAM_TAIL_STALL AR=[1-9][0-9]* AW=[1-9][0-9]* W=[1-9][0-9]* R=[1-9][0-9]* tail_holds=([1-9][0-9]*)$', log, re.M)
        require(len(stall) == 1 and int(stall[0]) >= 96 and len(re.findall(r'^FE_STREAM_TAIL_STALL ', log, re.M)) == 1,
                'stream tail stall/final-B coverage')
        return expected['PASS']
    if suite in ('stream_axi', 'stream_axi_abort'):
        require(workspace_case is None and not workspace_bridge, 'selector on stream AXI suite')
        require(type(expected_seed) is int and expected_seed > 0, 'stream AXI invocation seed required')
        expected, jobs = stream_axi_expectations(suite)
        check_stream_axi_scope(suite, log)
        for label in ('PASS', 'LIFETIME'):
            require(log.splitlines().count(expected[label]) == 1
                    and len(re.findall('^FE_AXI_STREAM_' + label + ' ', log, re.M)) == 1,
                    'stream AXI ' + label.lower() + ' conservation')
        require(len(re.findall(r'^\w+_PASS ', log, re.M)) == 1, 'extra pass marker')
        require(re.findall(r'^FE_AXI_STREAM_JOB .+$', log, re.M) == jobs
                and len(re.findall(r'^FE_AXI_STREAM_JOB ', log, re.M)) == 2,
                'stream AXI job/mode/wave/order conservation')
        require(len(re.findall('^' + expected['FLOW'].format(seed=expected_seed) + '$', log, re.M)) == 1
                and len(re.findall(r'^FE_AXI_STREAM_FLOW ', log, re.M)) == 1,
                'stream AXI seed/credit/overlap coverage')
        return expected['PASS']
    if suite == 'workspace_abort':
        expected, details = workspace_abort_expectations(workspace_case, workspace_bridge)
        require(len(re.findall(r'^\w+_PASS ', log, re.M)) == 1, 'extra pass marker')
        for label in ('PASS', 'TRAFFIC', 'MUL'):
            require(log.splitlines().count(expected[label]) == 1
                    and len(re.findall('^FE_WORKSPACE_ABORT_' + label + ' ', log, re.M)) == 1,
                    'workspace abort ' + label.lower() + ' conservation')
        actual_details = re.findall(r'^FE_WORKSPACE_ABORT_CASE .+$', log, re.M)
        require(actual_details == details, 'workspace abort case identity/order')
        if require_inplace_lifetime or re.search(r'^FE_INPLACE_LIFETIME ', log, re.M):
            require(log.splitlines().count(expected['LIFETIME']) == 1
                    and len(re.findall(r'^FE_INPLACE_LIFETIME ', log, re.M)) == 1, 'real single scratch lifecycle')
        if require_workspace_scope or workspace_case is not None or workspace_bridge or re.search(r'^FE_WORKSPACE_ABORT_SCOPE ', log, re.M):
            check_workspace_scope(log, workspace_case, workspace_bridge)
        return expected['PASS']
    require(workspace_case is None and not workspace_bridge, 'selector on non-workspace suite')
    n = r.get('frames', 0)
    fft_next = require_fft_next or bool(re.search(r'^FE_FFT_NEXT_CANCEL ', log, re.M))
    frame_next = require_frame_next or bool(re.search(r'^FE_FRAME_NEXT_CANCEL ', log, re.M))
    patterns = {
        'local_stream_fault': 'FE_LOCAL_STREAM_FAULT_PASS cases=4 begins=4 starts=3 normal_loads=771 illegal_loads=3 local_req=22416 local_rsp=22416 mul_req=23178 mul_rsp=23178 sample_req=1669 sample_rsp=1669 dummy=2 releases=2 pending=0',
        'stream_control': 'FE_STREAM_CONTROL_PASS preflights=4 aborts=2 poison=1 flushes=2 AR=4 R=5 results=7 begins=5 core=0 pcm=0 pending=0',
        'local_stream': 'FE_LOCAL_STREAM_PASS jobs=4 frames=404 bytes=16160 begins=7 starts=8 abort=1 bad_config=1 flush=1 reset=1 local=4385420 mul=4539344 samples=193920 pcm=64000 pending=0',
        'pcm_ring': r'FE_PCM_RING_PASS profiles=2 begins=11 loads=35403 discard=14981 load_errors=5 reads=96987 real=96977 dummy=3 read_errors=7 acks=96985 flush_drops=2 releases=209 release_errors=9 release_ignored=4 full_stalls=3 future_waits=18 arbitration=9 begin_blocks=9 close_checks=3 reuse=6 flush=1 reset=1 pending=0 cycles=[1-9][0-9]*',
        'workspace_inplace': 'FE_WORKSPACE_INPLACE_PASS accepted=33009 completed=32985 cancelled=24 core=32898 transport=87 errors=48 pending=0',
        'workspace_alias': 'FE_WORKSPACE_ALIAS_PASS accepted=32814 completed=32800 cancelled=14 core=32715 transport=85 errors=28 pending=0',
        'agu': 'FE_FRAME_AGU_PASS sweep_frames=101 sweep_addresses=51712 invalid=27 turns=4 padding=101 last=101 good=105 abort=2 flush=2 recovery=4 reads=51714 read_acks=51713 writes=55105 write_acks=55104 cancelled_reads=1 cancelled_writes=1 pending=0',
        'bank_route': 'FE_BANK_ROUTE_PASS accepted=59 completed=49 cancelled=10 core=45 transport=4 errors=10 banks=5 flush=5 reset=5 live_bank=55 latency_checks=59 handoffs=8 pending=0',
        'mel_ram': 'FE_MEL_RAM_PASS starts=52 results=50 successes=30 aborts=8 errors=12 flushes=2 pending=0',
        'shared_mul': 'FE_SHARED_MUL_PASS accepted=213 checked=205 cancelled=8 clients=4 fft_bursts=1 flush=6 reset=4 diagnostics=2 max_pending=4 latency=4 pending=0',
        'arithmetic': f'FE_ARITH_PASS mul={3*r.get("mul_vectors",0)} rne={3*r.get("rne_vectors",0)} flush=1 reset=1 pending=0',
        'memory': 'FE_MEMORY_PASS checks=18 flush=1 reset=1 pending=0',
        'frame': rf'FE_FRAME_PASS frames={1239 if frame_next else 1235} abort={13 if frame_next else 9} flush=9 errors=5 readbacks=18944 reads=[1-9][0-9]* writes=[1-9][0-9]* acks=[1-9][0-9]* pending=0',
        'butterfly': rf'FE_BF_PASS checked={2*r.get("butterfly_vectors",0)+16} flush=8 reset=8 stalls=[1-9][0-9]* latency=15 pending=0',
        'fft': rf'FE_FFT_PASS frames={n+(40 if fft_next else 35)} abort={17 if fft_next else 12} flush=12 reset=2 errors=9 readbacks={(n+(40 if fft_next else 35))*512} req_stalls=[1-9][0-9]* rsp_stalls=[1-9][0-9]* cycles_min=[1-9][0-9]* cycles_max=[1-9][0-9]* pending=0',
        'energy': rf'FE_ENERGY_PASS checked={2*r.get("energy_vectors",0)+10} flush=5 reset=5 stalls=[1-9][0-9]* latency=10 pending=0',
        'power_mel': rf'FE_PM_PASS chain_frames={n} power_jobs={n+(9 if require_pm_index else 7)} mel_jobs={n+29} abort={13 if require_pm_index else 11} flush=11 reset=2 errors=12 readbacks={(n+(9 if require_pm_index else 7))*257+(n+29)*40} stalls=[1-9][0-9]* pending=0',
        'log': rf'FE_LOG_PASS checked={2*r.get("log_vectors",0)+30} flush=15 reset=15 stalls=[1-9][0-9]* lut=4096 exponents=38 latency=21 invalid_latency=2 pending=0',
        'pcm_int8': rf'FE_PCM_INT8_PASS chain_frames={n} log_jobs={n+23} abort=7 flush=7 reset=2 errors=7 byte_readbacks={(n+23)*40} layout_bytes=8080 stalls=[1-9][0-9]* pending=0',
        'sequencer': r'FE_SEQ_PASS full_jobs=19 mutations=640 checks=677 stalls=[1-9][0-9]* pending=0',
        'job': r'FE_JOB_PASS jobs=5 frames=505 bytes=20200 abort=5 flush=1 reset=1 errors=12 last_ack_holds=5 stalls=[1-9][0-9]* pending=0',
        'csr': 'FE_CSR_PASS checks=220 requests=144 boot=15 jobs=6 results=5 flush_cancel=1 pending=0',
        'transport': 'FE_CONTROL_TRANSPORT_PASS preflights=4 aborts=2 poison=1 flushes=2 AR=4 R=5 results=7 pending=0',
        'tail': 'FE_CONTROL_TAIL_PASS jobs=3 results=3 aborts=1 faults=1 successes=1 aligned=2 feature_bytes=12120 pending=0',
        'chain': 'FE_CONTROL_CHAIN_PASS jobs=2 frames=202 feature_bytes=8080 logits_bytes=24 padding_bytes=8 completions=2 macro=33334 pending=0',
    }
    for key, prefix in [('axi_transport', 'REAL=0 jobs=2 checks=36 mutations=0 aborts=10 faults=13 poisons=3 flushes=4'),
                        ('axi_full', 'REAL=1 jobs=2 checks=655 mutations=640 aborts=1 faults=0 poisons=1 flushes=0')]:
        patterns[key] = 'FE_AXI_PASS ' + prefix + r' ar_stalls=[1-9][0-9]* aw_stalls=[1-9][0-9]* w_stalls=[1-9][0-9]* r_stalls=[1-9][0-9]* final_b_holds=[1-9][0-9]* pending=0'
    require(suite in patterns, 'acceptance pattern not configured: ' + suite)
    matches = re.findall('^' + patterns[suite] + '$', log, re.M)
    require(len(matches) == 1, 'missing/nonconserving PASS: ' + suite)
    require(len(re.findall(r'^\w+_PASS ', log, re.M)) == 1, 'extra pass marker')
    if suite == 'csr' and require_csr_abort:
        require_stream_marker_prefixes(log, ('FE_CSR_PASS ', 'FE_CSR_ABORT_EQ ', 'FE_CSR_ABORT_EQ_STATE '))
        require(re.findall(r'^FE_CSR_ABORT_EQ_STATE .+$', log, re.M) == CSR_ABORT_STATES
                and len(re.findall(r'^FE_CSR_ABORT_EQ_STATE ', log, re.M)) == 3,
                'CSR ABORT natural-state ordered equivalence samples')
        require(log.splitlines().count(CSR_ABORT_MARKER) == 1 and len(re.findall(r'^FE_CSR_ABORT_EQ ', log, re.M)) == 1,
                'CSR ABORT combinational four-state scope/conservation')
    if suite == 'power_mel' and require_pm_index:
        require_stream_marker_prefixes(log, ('FE_PM_PASS ', 'FE_PM_READ_POISON ',
                                            'FE_PM_INDEX_CANCEL ', 'FE_PM_INDEX_CANCEL_CASE '))
        require(re.findall(r'^FE_PM_INDEX_CANCEL_CASE .+$', log, re.M) == PM_INDEX_CASES
                and len(re.findall(r'^FE_PM_INDEX_CANCEL_CASE ', log, re.M)) == 2,
                'PM final-index cancellation case identity')
        require(log.splitlines().count(PM_INDEX_MARKER) == 1 and len(re.findall(r'^FE_PM_INDEX_CANCEL ', log, re.M)) == 1,
                'PM final-index cancellation conservation')
    if suite == 'local_stream_fault':
        require(type(expected_seed) is int, 'local stream fault invocation seed required')
        details = [
            'FE_LOCAL_STREAM_FAULT_CASE id=1 prestart=1 illegal_load=1 synthetic_done=0',
            'FE_LOCAL_STREAM_FAULT_CASE id=2 start_race=1 status=2 samples=1 dummy=0 local=0 mul=0 retired=0 pending=0',
            'FE_LOCAL_STREAM_FAULT_CASE id=3 future_fault=1 status=2 local=11208 mul=11589 samples=834 dummy=1 retired=5 releases=1 pending=0',
            'FE_LOCAL_STREAM_FAULT_CASE id=4 recovery=1 status=1 local=11208 mul=11589 samples=834 dummy=1 retired=5 releases=1 pending=0',
        ]
        require(re.findall(r'^FE_LOCAL_STREAM_FAULT_CASE .+$', log, re.M) == details,
                'local stream fault case identity/order/conservation')
        cover = re.findall(r'^FE_LOCAL_STREAM_FAULT_COVER seed=(-?[0-9]+) request_stalls=([1-9][0-9]*) begin_blocks=([1-9][0-9]*) held_done=12$', log, re.M)
        require(len(cover) == 1 and len(re.findall(r'^FE_LOCAL_STREAM_FAULT_COVER ', log, re.M)) == 1
                and int(cover[0][0]) == expected_seed and int(cover[0][2]) >= 8,
                'local stream fault seed/hold coverage')
    if suite == 'stream_control':
        require(type(expected_seed) is int, 'stream control invocation seed required')
        cover = re.findall(r'^FE_STREAM_CONTROL_COVER seed=(-?[0-9]+) scope=axil_early_exit$', log, re.M)
        require(len(cover) == 1 and len(re.findall(r'^FE_STREAM_CONTROL_COVER ', log, re.M)) == 1
                and int(cover[0]) == expected_seed, 'stream control seed/scope coverage')
    if suite == 'local_stream':
        require(type(expected_seed) is int, 'local stream invocation seed required')
        details = {
            'TOTAL': 'FE_LOCAL_STREAM_TOTAL pcm=64771 local_req=4407837 local_rsp=4407836 reset_drops=1 mul_req=4562523 mul_rsp=4562523 sample_req=195588 sample_rsp=195588 dummy=1 releases=406 pending=0',
            'CANCEL': 'FE_LOCAL_STREAM_CANCEL local=11208 mul=11589 samples=834 dummy=1 retired=5 released=1 same_epoch_rebegin=1 pending=0',
        }
        for label, detail in details.items():
            require(log.splitlines().count(detail) == 1
                    and len(re.findall('^FE_LOCAL_STREAM_' + label + ' ', log, re.M)) == 1,
                    'local stream ' + label.lower() + ' conservation')
        jobs = [f'FE_LOCAL_STREAM_JOB job={job} wave={wave} epoch=4567 frames=101 pcm=16000 samples=48480 local=1096355 mul=1134836 power=25957 mel=4040 features=4040 releases=101 pending=0'
                for job, wave in enumerate((8, 9, 8, 9), 1)]
        require(re.findall(r'^FE_LOCAL_STREAM_JOB .+$', log, re.M) == jobs
                and len(re.findall(r'^FE_LOCAL_STREAM_JOB ', log, re.M)) == 4,
                'local stream job identity/order/conservation')
        cover = re.findall(r'^FE_LOCAL_STREAM_COVER seed=(-?[0-9]+) local_stalls=[1-9][0-9]* full_stalls=[1-9][0-9]* pcm_busy=[1-9][0-9]* future_stalls=[1-9][0-9]* future_targets=3 begin_stalls=[1-9][0-9]* producer_delays=[1-9][0-9]* last_ack_holds=4$', log, re.M)
        require(len(cover) == 1 and len(re.findall(r'^FE_LOCAL_STREAM_COVER ', log, re.M)) == 1
                and int(cover[0]) == expected_seed, 'local stream seed/bounded backpressure coverage')
    if suite == 'pcm_ring':
        require(type(expected_seed) is int, 'PCM ring invocation seed required')
        profiles = [f'FE_PCM_RING_PROFILE generation={generation} epoch=4567 loads=16000 frame_reads=48480 reuse_reads=1 releases=101'
                    for generation in (0, 1)]
        require(re.findall(r'^FE_PCM_RING_PROFILE .+$', log, re.M) == profiles
                and len(re.findall(r'^FE_PCM_RING_PROFILE ', log, re.M)) == 2,
                'PCM ring generation/profile conservation')
        coverage = re.findall(r'^FE_PCM_RING_COVER seed=(-?[0-9]+) random_holds=([1-9][0-9]*) random_hold_cycles=([1-9][0-9]*) release_no_bypass=1 release_loaded_no_bypass=1 scope=standalone_storage_service$', log, re.M)
        require(len(coverage) == 1 and len(re.findall(r'^FE_PCM_RING_COVER ', log, re.M)) == 1,
                'PCM ring coverage identity')
        seed, holds, hold_cycles = map(int, coverage[0])
        require(seed == expected_seed and 1 <= holds <= 96960 and holds <= hold_cycles <= 3 * holds,
                'PCM ring seed/bounded stall coverage')
        require(int(matches[0].rsplit('cycles=', 1)[1]) <= 2000000, 'PCM ring progress bound')
    if suite == 'fft' and fft_next:
        require(log.splitlines().count('FE_FFT_NEXT_CANCEL checks=5 recoveries=5 pending=0') == 1
                and len(re.findall(r'^FE_FFT_NEXT_CANCEL ', log, re.M)) == 1, 'FFT NEXT cancellation coverage')
    if suite == 'frame' and frame_next:
        require(log.splitlines().count('FE_FRAME_NEXT_CANCEL checks=4 recoveries=4 pending=0') == 1
                and len(re.findall(r'^FE_FRAME_NEXT_CANCEL ', log, re.M)) == 1, 'FRAME NEXT cancellation coverage')
        expected_details = [f'FE_FRAME_NEXT_CANCEL_CASE index={index} reads=480 writes={writes} acks={writes} recovery_frame=0 recovery_reads=480 recovery_writes=512 recovery_acks=512'
                            for index, writes in ((479, 480), (480, 481), (510, 511), (511, 512))]
        require(re.findall(r'^FE_FRAME_NEXT_CANCEL_CASE .+$', log, re.M) == expected_details,
                'FRAME NEXT boundary details')
    poison = READ_POISON_MARKERS.get(suite)
    if poison and (require_read_poison or re.search('^' + poison.split()[0] + ' ', log, re.M)):
        require(log.splitlines().count(poison) == 1
                and len(re.findall('^' + poison.split()[0] + ' ', log, re.M)) == 1,
                'read response poison coverage: ' + suite)
    if suite == 'job' and (require_job_mul or re.search(r'^FE_JOB_MUL ', log, re.M)):
        for job in range(1, 6):
            require(log.splitlines().count(f'FE_JOB_MUL job={job} requests=1134836 responses=1134836 pending=0') == 1,
                    'shared job multiply conservation')
        require(len(re.findall(r'^FE_JOB_MUL ', log, re.M)) == 5, 'extra shared job marker')
    if suite == 'shared_mul':
        require(len(re.findall(r'^FE_SHARED_MUL_COVER request_stalls=[1-9][0-9]* response_stalls=[1-9][0-9]* simultaneous=[1-9][0-9]*$', log, re.M)) == 1, 'shared multiplier missing coverage')
    if suite == 'agu':
        require(len(re.findall(r'^FE_FRAME_AGU_COVER sample_stalls=[1-9][0-9]* write_stalls=[1-9][0-9]* scope=zero_pcm_real_arithmetic_mock_endpoints$', log, re.M)) == 1, 'AGU stall coverage')
    if suite == 'bank_route':
        cover = re.findall(r'^FE_BANK_ROUTE_COVER response_stalls=([1-9][0-9]*) scope=mock_core_transport_real_ram_router$', log, re.M)
        require(len(cover) == 1 and int(cover[0]) >= 147, 'bank route stall coverage')
    if suite == 'workspace_alias':
        require(log.splitlines().count('FE_WORKSPACE_ALIAS_COUNTS logical_banks=5 physical_banks=3 aliases=2 lifecycle_frames=3 phase_reads=16234 invalid_writes=17 recoveries=14 flush=7 reset=7 latency_checks=32814 handoffs=170 live_bank=65444') == 1, 'workspace alias conservation')
        require(len(re.findall(r'^FE_WORKSPACE_ALIAS_COVER response_stalls=[1-9][0-9]* alias_busy=[1-9][0-9]* scope=mock_core_transport_real_shared_ram_router$', log, re.M)) == 1, 'workspace alias coverage')
    if suite == 'workspace_inplace':
        require(log.splitlines().count('FE_WORKSPACE_INPLACE_COUNTS logical_banks=5 physical_banks=2 scratch_banks=1 alias_checks=16 lifecycle_frames=3 phase_reads=16234 invalid_writes=25 recoveries=24 flush=12 reset=12 latency_checks=33009 handoffs=174 queued_aliases=4') == 1, 'single scratch conservation')
        require(log.splitlines().count('FE_WORKSPACE_INPLACE_LIFETIME fft_stages=27 fft_reads=13824 fft_overwrites=13824 power_reads=771 power_overwrites=771 mel_reads=1479 mel_overwrites=120 log_reads=120 window_writes=1536 feature_writes=120') == 1, 'single scratch lifecycle')
        require(len(re.findall(r'^FE_WORKSPACE_INPLACE_COVER response_stalls=[1-9][0-9]* request_stalls=[1-9][0-9]* alias_busy=[1-9][0-9]* live_bank=[1-9][0-9]* scope=mock_core_transport_real_single_scratch_lifetime$', log, re.M)) == 1, 'single scratch coverage')
        for label in ('COUNTS', 'LIFETIME', 'COVER'):
            require(len(re.findall('^FE_WORKSPACE_INPLACE_' + label + ' ', log, re.M)) == 1, 'extra single scratch marker')
    if suite == 'mel_ram':
        if require_mel_x or re.search(r'^FE_MEL_RAM_X_GUARD ', log, re.M):
            require(log.splitlines().count('FE_MEL_RAM_X_GUARD probes=56') == 1, 'Mel RAM X-safe gating')
        require(log.splitlines().count('FE_MEL_RAM_COUNTS requests=27316 responses=27316 reads=25636 writes=1680 ram_reads=27316 ram_writes=27714 clears=2080 commits=25634 last_commits=50 pending=0') == 1, 'Mel RAM conservation')
        require(len(re.findall(r'^FE_MEL_RAM_BOUNDARIES tail=4 write=12 ack=12 aligned_faults=6 first_prefetch=48 next_prefetch=1632 last_ack=36 zero=40 readbacks=1200 req_stalls=[1-9][0-9]* rsp_stalls=[1-9][0-9]*$', log, re.M)) == 1, 'Mel RAM boundary coverage')
    if suite == 'chain':
        require(chain_validator is not None, 'chain validator must come from frozen snapshot')
        chain_validator(log.replace('FE_CONTROL_CHAIN_PASS ', 'PCM_CHAIN_PASS '))
        require(log.splitlines().count('FE_CONTROL_TRAFFIC reads=41 writes=33 R=41 B=33 pending=0') == 1, 'AXIL conservation')
    if suite == 'tail':
        require(log.splitlines().count('FE_TAIL_TRAFFIC reads=38 writes=44 R=38 B=44 AR=38 AW=44 W=44 pending=0') == 1, 'tail AXIL conservation')
        for case, result in enumerate(('00000001', '00002502', '00000000')):
            pattern = rf'^FE_TAIL_JOB case={case} sample={case%2} epoch={100+case} result={result} features=4040 frames=101 retired=505 AR=251 R=4000 AW=33 W=505 B=33 cycles=[1-9][0-9]* pending=0$'
            require(len(re.findall(pattern, log, re.M)) == 1, 'tail case missing')
        require(len(re.findall(r'^FE_TAIL_JOB ', log, re.M)) == 3, 'tail extra job')
        require(len(re.findall(r'^FE_TAIL_STALL AR=[1-9][0-9]* AW=[1-9][0-9]* W=[1-9][0-9]* R=[1-9][0-9]* tail_holds=[1-9][0-9]*$', log, re.M)) == 1, 'tail stalls missing')
    return matches[0]


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--suites', nargs='+', choices=SUITES, required=True)
    ap.add_argument('--seeds', nargs='+', type=int, default=[1, 7])
    ap.add_argument('--workers', type=int, choices=[1, 2], default=1,
                    help='Default serial: long XSim jobs can consume several GiB each; coordinate other agents before increasing.')
    ap.add_argument('--negative', action='store_true')
    ap.add_argument('--workspace-abort-mode', choices=('continuous', 'batched'), default='batched',
                    help='Batched uses six independent cases plus a case 3->6 no-reset bridge per seed.')
    args = ap.parse_args()
    require(len(set(args.suites)) == len(args.suites) and len(set(args.seeds)) == len(args.seeds), 'duplicate suite/seed')
    plan = planned_invocations(args.suites, args.seeds, args.workspace_abort_mode)
    fixture_data = {p: fixture_record(p) for p in {SUITES[s][1] for s in args.suites}}
    rtl = sorted((p for directory in ('rtl/v1/frontend','rtl/kws/frontend') for p in (ROOT/directory).glob('*.sv')))
    tb = [ROOT / 'tb/v1/frontend' / (('kws_fe_axi_tb' if s.startswith('axi_') else SUITES[s][0]) + '.sv') for s in args.suites]
    filelist = ROOT / 'rtl/v1/abi2_axi/files.f'
    if 'chain' in args.suites:
        rtl = [ROOT / line.strip() for line in filelist.read_text().splitlines() if line.strip() and not line.startswith('#')] + rtl
        tb += [ROOT / 'tb/v1/models/abi2_cim_macro_model.sv']
    else:
        rtl = [ROOT / 'rtl/kws/control/abi2_axil_adapter.sv'] + rtl
    compile_files = list(dict.fromkeys(rtl + tb))
    inventory = source_inventory(compile_files, [ROOT])
    watched = [Path(v['path']) for v in inventory] + [Path(__file__).resolve(), ROOT / 'scripts/run_abi2_uvm.py']
    if 'chain' in args.suites:
        watched += [filelist, ROOT / 'scripts/audit_kws_pcm_chain.py']
    payloads = {str(p.relative_to(ROOT)): p.read_bytes() for p in watched}
    require(all((ROOT / p).read_bytes() == data for p, data in payloads.items()), 'snapshot capture race')
    work = ROOT / 'build' / ('kws-fe-regression-' + datetime.now().strftime('%Y%m%d-%H%M%S-%f'))
    work.mkdir(exist_ok=False)
    snapshot = work / 'snapshot'
    hashes = {}
    for p, data in payloads.items():
        destination = snapshot / p
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(data)
        hashes[p] = hashlib.sha256(data).hexdigest()
    frozen_compile_files = [snapshot / p.relative_to(ROOT) for p in compile_files]
    response_path = work / 'compile_sources.f'
    response_path.write_bytes(compile_response_text(frozen_compile_files, snapshot).encode('utf-8'))
    compile_response = dict(format=COMPILE_SOURCE_FORMAT, path=str(response_path), sha256=sha(response_path),
                            sources=[p.as_posix() for p in frozen_compile_files])
    # Authenticate and COPY assets once, then workers use only the frozen copy.
    fixtures = {}
    for profile, (root, r, files, report_bytes) in fixture_data.items():
        dest = work / 'fixtures' / profile
        dest.mkdir(parents=True)
        frozen = {}
        for p, h in files.items():
            name = Path(p).name
            require(name not in frozen, 'fixture basename collision')
            shutil.copyfile(root / p, dest / name)
            require(sha(dest / name) == h, 'fixture capture race')
            frozen[name] = h
        (dest / 'report.json').write_bytes(report_bytes)
        fixtures[profile] = dict(original_root=str(root), report_sha256=sha(dest / 'report.json'), assets=frozen)
    report = dict(passed=False, scope='standalone FE SV snapshot regression, not UVM/STA/accuracy',
                  started_utc=datetime.now(timezone.utc).isoformat(), checkpoint_sha256=CHECKPOINT,
                  snapshot=str(snapshot), source_sha256=hashes, fixtures=fixtures,
                  compile_response=compile_response,
                  suites=args.suites, seeds=args.seeds, stages=[], runs=[], negatives=[], negative_requested=args.negative,
                  workspace_abort_mode=args.workspace_abort_mode,
                  planned_positive_invocations=len(plan))
    lock = threading.Lock()
    chain_validator = (runpy.run_path(str(snapshot / 'scripts/audit_kws_pcm_chain.py'))['verify_positive']
                       if 'chain' in args.suites else None)

    def save():
        (work / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')

    def stage(name, command, cwd=work, version=False, expected=None):
        item, log = run_stage(command, cwd, name, 2400)
        item['sha256'] = sha(item['log'])
        with lock:
            report['stages'].append(item)
            save()
        require(not item['timeout'] and item['exit_code'] in ((0, 1) if version else (0,)), name + ' exit/timeout')
        if expected:
            check_negative(log, expected)
        else:
            require(not DIAGNOSTIC.search(log) and 'cannot be opened' not in log, name + ' diagnostic: ' + log[-2000:])
        if version:
            require('v2021.1' in log, 'tool mismatch')
        return log

    def directory_for(name, profile):
        directory = work / name
        directory.mkdir()
        shutil.copytree(work / 'xsim.dir', directory / 'xsim.dir')
        for p in fixtures[profile]['assets']:
            shutil.copyfile(work / 'fixtures' / profile / p, directory / p)
        return directory

    def command(suite, seed, case_id=None, bridge=False, injection=None):
        cmd = [str(DEFAULT_BIN / 'xsim.bat'), suite, '--R', '--onerror', 'quit', '--onfinish', 'quit',
               '--nosignalhandlers', '--sv_seed', str(seed)]
        for value in simulation_plusargs(suite, seed, case_id, bridge, injection):
            cmd += ['--testplusarg', f'"{value}"']
        return cmd

    def positive(case):
        suite, seed, case_id, bridge = case['suite'], case['seed'], case['case_id'], case['bridge']
        profile = SUITES[suite][1]
        directory = directory_for(invocation_directory(suite, seed, case_id, bridge), profile)
        log = stage('run', command(suite, seed, case_id, bridge), cwd=directory)
        marker = check_positive(suite, log, fixture_data[profile][1], chain_validator,
                                require_job_mul=(suite == 'job'), require_mel_x=(suite == 'mel_ram'),
                                require_inplace_lifetime=(suite == 'workspace_abort'),
                                workspace_case=case_id, workspace_bridge=bridge,
                                require_workspace_scope=(suite == 'workspace_abort'), require_fft_next=(suite == 'fft'),
                                require_read_poison=(suite in READ_POISON_MARKERS), require_frame_next=(suite == 'frame'),
                                expected_seed=seed, require_csr_abort=(suite == 'csr'), require_pm_index=(suite == 'power_mel'))
        require(all(sha(directory / p) == h for p, h in fixtures[profile]['assets'].items()), 'worker fixture drift')
        with lock:
            report['runs'].append(dict(**case, passed=True, marker=marker, log=str(directory / 'run.log')))
            print(marker, flush=True)
            save()

    print('OUTPUT=' + str(work), flush=True)
    try:
        for tool in ('xvlog', 'xelab', 'xsim'):
            stage('version_' + tool, [str(DEFAULT_BIN / (tool + '.bat')), '--version'], version=True)
        require(sha(response_path) == compile_response['sha256'], 'compile response drift before compile')
        stage('compile', [str(DEFAULT_BIN / 'xvlog.bat'), '--sv', '--include', str(snapshot), '--file', str(response_path)])
        for suite in args.suites:
            stage('elab_' + suite, [str(DEFAULT_BIN / 'xelab.bat'), SUITES[suite][0], '--snapshot', suite, '--timescale', '1ns/1ps', '--mt', 'off'])
        with ThreadPoolExecutor(max_workers=args.workers) as pool:
            list(pool.map(positive, plan))
        if args.negative:
            cases = [('csr', 'BAD_EXPECT', 'CSR read mismatch'),
                     ('csr', 'BAD_ABORT_ORACLE', 'FE_CSR_ABORT_ORACLE_FAIL BAD_ABORT_ORACLE state=idle vector=0 target=abort_cmd'),
                     ('chain', 'CORRUPT_HANDOFF', 'NPU input differs from committed FE feature'),
                     ('chain', 'CORRUPT_LOGIT', 'network logits mismatch'), ('tail', 'BAD_EXPECT', 'tail feature oracle mismatch'),
                     ('shared_mul', 'BAD_EXPECT', 'SHARED oracle mismatch'), ('mel_ram', 'BAD_EXPECT', 'MEL RAM oracle mismatch'),
                     ('bank_route', 'BAD_EXPECT', 'FE_BANK_ROUTE oracle mismatch'), ('agu', 'BAD_EXPECT', 'FE_AGU address oracle mismatch'),
                     ('workspace_alias', 'BAD_EXPECT', 'FE_WORKSPACE_ALIAS oracle mismatch'),
                     ('butterfly', 'BAD_EXPECT', 'BF oracle mismatch'), ('log', 'BAD_EXPECT', 'LOG oracle mismatch'),
                     ('workspace_abort', 'CORRUPT_FEATURE', 'FE_WORKSPACE_ABORT oracle mismatch'),
                     ('workspace_abort', 'BAD_LIFETIME', 'FE_INPLACE lifetime oracle mismatch'),
                     ('workspace_inplace', 'BAD_EXPECT', 'FE_WORKSPACE_INPLACE oracle mismatch'),
                     ('workspace_inplace', 'EARLY_OVERWRITE', 'FE_WORKSPACE_INPLACE overwrite before last read'),
                     ('pcm_ring', 'BAD_EXPECT', 'FE_PCM_RING_CHECKER_FAIL BAD_EXPECT tag=45670000 pcm=f03c expected=f03d'),
                     ('pcm_ring', 'EARLY_OVERWRITE', 'FE_PCM_RING_CHECKER_FAIL EARLY_OVERWRITE tag=45670400 pcm=307c expected=4c7c'),
                     ('local_stream', 'BAD_EXPECT', 'FE_LOCAL_STREAM_CHECKER_FAIL BAD_EXPECT wave=8 frame=0 byte=0'),
                     ('local_stream_fault', 'BAD_EXPECT', 'FE_LOCAL_STREAM_FAULT_CHECKER_FAIL BAD_EXPECT case=3 expected_status=1 actual_status=2'),
                     ('local_stream_fault', 'BAD_DRAIN', 'FE_LOCAL_STREAM_FAULT_CHECKER_FAIL BAD_DRAIN case=3 frame=1 index=353 pcm=257'),
                     ('stream_control', 'BAD_EXPECT', 'FE_STREAM_CONTROL_CHECKER_FAIL BAD_EXPECT address=900'),
                     ('stream_axi', 'CORRUPT_FEATURE', 'FE_AXI_STREAM_CHECKER_FAIL CORRUPT_FEATURE'),
                     ('stream_axi', 'BAD_LIFETIME', 'FE_INPLACE lifetime oracle mismatch'),
                     ('stream_axi_abort', 'CORRUPT_FEATURE', 'FE_AXI_STREAM_CHECKER_FAIL CORRUPT_FEATURE'),
                     ('stream_transport', 'BAD_EXPECT', 'FE_AXI_STREAM_CHECKER_FAIL BAD_EXPECT case=1 sub=0 wave=8 byte=0'),
                     ('stream_tail', 'BAD_EXPECT', 'FE_STREAM_TAIL_CHECKER_FAIL BAD_EXPECT')]
            eligible = [c for c in cases if c[0] in args.suites]
            require(eligible, 'no negative configured for selected suites')
            for suite, plusarg, expected in eligible:
                profile = SUITES[suite][1]
                case_id = 1 if suite == 'workspace_abort' else None
                suffix = '_case_1' if case_id is not None else ''
                directory = directory_for('negative_' + suite + '_' + plusarg.lower() + suffix, profile)
                log = stage('negative', command(suite, 1, case_id=case_id, injection=plusarg), cwd=directory, expected=expected)
                if suite == 'workspace_abort':
                    check_workspace_scope(log, case_id)
                if suite in ('stream_axi', 'stream_axi_abort'):
                    check_stream_axi_negative(suite, log, plusarg)
                if suite in ('stream_transport', 'stream_tail'):
                    check_new_stream_negative(suite, log)
                require(all(sha(directory / p) == h for p, h in fixtures[profile]['assets'].items()), 'negative worker fixture drift')
                report['negatives'].append(dict(suite=suite, injection=plusarg, expected=expected, passed=True,
                                               case_id=case_id, bridge=False, directory=str(directory)))
        validate_invocation_matrix(report['runs'], args.suites, args.seeds, args.workspace_abort_mode)
        report['positive_invocations'] = len(report['runs'])
        report['negative_invocations'] = len(report['negatives'])
        report['workspace_abort_positive_invocations'] = sum(run['suite'] == 'workspace_abort' for run in report['runs'])
        report['workspace_abort_positive_initial_resets'] = report['workspace_abort_positive_invocations']
        report['workspace_abort_negative_invocations'] = sum(run['suite'] == 'workspace_abort' for run in report['negatives'])
        report['workspace_abort_negative_initial_resets'] = report['workspace_abort_negative_invocations']
        require(all(sha(snapshot / p) == h for p, h in hashes.items()), 'immutable source snapshot drift')
        require(sha(response_path) == compile_response['sha256'], 'compile response drift')
        for profile, record in fixtures.items():
            require(sha(work / 'fixtures' / profile / 'report.json') == record['report_sha256'], 'frozen report drift')
            require(all(sha(work / 'fixtures' / profile / p) == h for p, h in record['assets'].items()), 'frozen fixture drift')
        report['passed'] = True
    except Exception as exc:
        report['failure'] = repr(exc)
        print(exc, flush=True)
    report['workspace_changed_after_capture'] = [p for p, h in hashes.items() if not (ROOT / p).is_file() or sha(ROOT / p) != h]
    report['finished_utc'] = datetime.now(timezone.utc).isoformat()
    save()
    print(('PASS ' if report['passed'] else 'FAIL ') + str(work / 'report.json'), flush=True)
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    sys.exit(main())
