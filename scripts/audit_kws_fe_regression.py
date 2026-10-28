"""Re-read FE snapshot evidence; current UVM/FE working-tree edits are irrelevant.

Checks numeric fixture identity, exact simulation markers, logs, frozen HDL and
per-worker assets. This is evidence auditing, not another RTL simulation.
"""
import argparse
import ast
from datetime import datetime
import json
from pathlib import Path
import re
import runpy
import shlex
import sys
from run_kws_fe_regression import ROOT, CHECKPOINT, SUITES, DIAGNOSTIC, sha, require, check_positive, check_negative, source_inventory
from run_kws_fe_regression import (check_workspace_scope, invocation_directory, invocation_identity,
                                   planned_invocations, simulation_plusargs, validate_invocation_matrix, READ_POISON_MARKERS,
                                   CAPABILITY_POLICY)
from run_kws_fe_regression import COMPILE_SOURCE_FORMAT, parse_compile_response, check_stream_axi_negative, check_new_stream_negative


def frozen_role_paths(source_hashes):
    """Accept both directory layouts for role checks; verify actual bytes separately."""
    paths = {name.replace('\\', '/') for name in source_hashes}
    aliases = set()
    for name in paths:
        if name.startswith('rtl/kws/frontend/'):
            aliases.add(name.replace('rtl/kws/frontend/', 'rtl/v1/frontend/', 1))
        if name == 'rtl/kws/control/abi2_axil_adapter.sv':
            aliases.add('rtl/v1/abi2_axi/abi2_axil_adapter.sv')
    return paths | aliases

NEGATIVES = {
    ('stream_transport', 'BAD_EXPECT'): 'FE_AXI_STREAM_CHECKER_FAIL BAD_EXPECT case=1 sub=0 wave=8 byte=0',
    ('stream_tail', 'BAD_EXPECT'): 'FE_STREAM_TAIL_CHECKER_FAIL BAD_EXPECT',
    ('stream_axi', 'CORRUPT_FEATURE'): 'FE_AXI_STREAM_CHECKER_FAIL CORRUPT_FEATURE',
    ('stream_axi', 'BAD_LIFETIME'): 'FE_INPLACE lifetime oracle mismatch',
    ('stream_axi_abort', 'CORRUPT_FEATURE'): 'FE_AXI_STREAM_CHECKER_FAIL CORRUPT_FEATURE',
    ('local_stream_fault', 'BAD_EXPECT'): 'FE_LOCAL_STREAM_FAULT_CHECKER_FAIL BAD_EXPECT case=3 expected_status=1 actual_status=2',
    ('local_stream_fault', 'BAD_DRAIN'): 'FE_LOCAL_STREAM_FAULT_CHECKER_FAIL BAD_DRAIN case=3 frame=1 index=353 pcm=257',
    ('stream_control', 'BAD_EXPECT'): 'FE_STREAM_CONTROL_CHECKER_FAIL BAD_EXPECT address=900',
    ('local_stream', 'BAD_EXPECT'): 'FE_LOCAL_STREAM_CHECKER_FAIL BAD_EXPECT wave=8 frame=0 byte=0',
    ('pcm_ring', 'BAD_EXPECT'): 'FE_PCM_RING_CHECKER_FAIL BAD_EXPECT tag=45670000 pcm=f03c expected=f03d',
    ('pcm_ring', 'EARLY_OVERWRITE'): 'FE_PCM_RING_CHECKER_FAIL EARLY_OVERWRITE tag=45670400 pcm=307c expected=4c7c',
    ('workspace_inplace', 'BAD_EXPECT'): 'FE_WORKSPACE_INPLACE oracle mismatch',
    ('workspace_inplace', 'EARLY_OVERWRITE'): 'FE_WORKSPACE_INPLACE overwrite before last read',
    ('workspace_abort', 'BAD_LIFETIME'): 'FE_INPLACE lifetime oracle mismatch',
    ('workspace_abort', 'CORRUPT_FEATURE'): 'FE_WORKSPACE_ABORT oracle mismatch',
    ('butterfly', 'BAD_EXPECT'): 'BF oracle mismatch',
    ('log', 'BAD_EXPECT'): 'LOG oracle mismatch',
    ('workspace_alias', 'BAD_EXPECT'): 'FE_WORKSPACE_ALIAS oracle mismatch',
    ('agu', 'BAD_EXPECT'): 'FE_AGU address oracle mismatch',
    ('bank_route', 'BAD_EXPECT'): 'FE_BANK_ROUTE oracle mismatch',
    ('mel_ram', 'BAD_EXPECT'): 'MEL RAM oracle mismatch',
    ('csr', 'BAD_EXPECT'): 'CSR read mismatch',
    ('csr', 'BAD_ABORT_ORACLE'): 'FE_CSR_ABORT_ORACLE_FAIL BAD_ABORT_ORACLE state=idle vector=0 target=abort_cmd',
    ('tail', 'BAD_EXPECT'): 'tail feature oracle mismatch',
    ('shared_mul', 'BAD_EXPECT'): 'SHARED oracle mismatch',
    ('chain', 'CORRUPT_HANDOFF'): 'NPU input differs from committed FE feature',
    ('chain', 'CORRUPT_LOGIT'): 'network logits mismatch',
}


def frozen_negative_cases(source):
    # Read the actual tested runner's literal matrix; adding a new checker
    # today must not invent an unrequested negative test in an older snapshot.
    candidates = [node.value for node in ast.walk(ast.parse(source))
                  if isinstance(node, ast.Assign)
                  and any(isinstance(t, ast.Name) and t.id == 'cases' for t in node.targets)]
    require(len(candidates) == 1, 'ambiguous frozen negative configuration')
    cases = ast.literal_eval(candidates[0])
    require(all(isinstance(c, tuple) and len(c) == 3 for c in cases), 'invalid frozen negatives')
    result = {(suite, injection): expected for suite, injection, expected in cases}
    require(len(result) == len(cases) and all(NEGATIVES.get(k) == v for k, v in result.items()),
            'unknown frozen negative identity')
    return result


def frozen_capability_policy(source):
    candidates = [node.value for node in ast.walk(ast.parse(source))
                  if isinstance(node, ast.Assign)
                  and any(isinstance(t, ast.Name) and t.id == 'CAPABILITY_POLICY' for t in node.targets)]
    require(len(candidates) <= 1, 'ambiguous frozen capability policy')
    if not candidates:
        return None  # Explicit historical scope only; never a current-policy fallback.
    policy = ast.literal_eval(candidates[0])
    require(isinstance(policy, dict) and policy and set(policy) <= set(SUITES), 'invalid capability suites')
    for suite, capabilities in policy.items():
        require(isinstance(capabilities, list) and all(isinstance(c, str) for c in capabilities)
                and len(capabilities) == len(set(capabilities))
                and set(capabilities) <= set(CAPABILITY_POLICY[suite]), 'unknown/duplicate capability policy')
    return policy


def check_xsim_identity(stage, log, suite, seed, injection=None, case_id=None, bridge=False):
    """Bind report labels to both the invocation and XSim's own startup echo."""
    plusargs = simulation_plusargs(suite, seed, case_id, bridge, injection)
    command = stage['command']
    expected = [suite, '--R', '--onerror', 'quit', '--onfinish', 'quit',
                '--nosignalhandlers', '--sv_seed', str(seed)]
    for value in plusargs:
        expected += ['--testplusarg', f'"{value}"']
    require(command and Path(command[0]).name.lower() == 'xsim.bat'
            and command[1:] == expected, 'xsim command identity')
    lines = re.findall(r'^# (xsim .+)$', log, re.M)
    require(len(lines) == 1, 'missing/duplicate xsim startup')
    tokens = [token.strip('"') for token in shlex.split(lines[0], posix=False)]
    require(len(tokens) > 1, 'invalid xsim startup')
    tokens[1] = tokens[1].strip('{}')
    expected_log = ['xsim', suite]
    for value in plusargs:
        expected_log += ['-testplusarg', value]
    expected_log += ['-autoloadwcfg', '-runall', '-onfinish', 'quit', '-onerror',
                     'quit', '-nosignalhandlers', '-sv_seed', str(seed)]
    require(tokens == expected_log, 'xsim startup identity')


def checked_stages(r, root, snapshot):
    """Authenticate unique, locally owned logs before associating test results."""
    require(r['suites'] and r['seeds'] and len(set(r['suites'])) == len(r['suites'])
            and len(set(r['seeds'])) == len(r['seeds']), 'duplicate/empty suite/seed selection')
    versions = {'version_' + tool for tool in ('xvlog', 'xelab', 'xsim')}
    single = versions | {'compile'} | {'elab_' + suite for suite in r['suites']}
    allowed = single | {'run', 'negative'}
    stage_logs = {}
    for s in r['stages']:
        name = s['stage']
        require(name in allowed, 'unexpected stage')
        directory, logfile = Path(s['cwd']).resolve(), Path(s['log']).resolve()
        require(directory.is_relative_to(root) and logfile == directory / (name + '.log'),
                'stage log/cwd ownership')
        require(logfile not in stage_logs, 'duplicate stage log')
        require(name not in single or directory == root, 'build/version cwd identity')
        log = logfile.read_text(encoding='utf-8')
        require(sha(logfile) == s['sha256'] and not s['timeout'], 'log drift/timeout')
        if name in versions:
            tool = name.removeprefix('version_')
            require(s['command'] and Path(s['command'][0]).name.lower() == tool + '.bat'
                    and s['command'][1:] == ['--version'], 'version command identity')
            require(s['exit_code'] in (0, 1) and 'v2021.1' in log, 'tool identity')
        else:
            require(s['exit_code'] == 0, 'failed process')
            if name != 'negative':
                require(not DIAGNOSTIC.search(log) and 'cannot be opened' not in log, 'unexpected diagnostic')
        command = s['command']
        if name == 'compile':
            require(len(command) > 4 and Path(command[0]).name.lower() == 'xvlog.bat'
                    and command[1:3] == ['--sv', '--include']
                    and Path(command[3]).resolve() == snapshot, 'compile command identity')
            response = r.get('compile_response')
            if response is not None:
                require(len(command) == 6 and command[4] in ('--file', '-f'), 'response compile command identity')
                response_path = Path(command[5])
                response_path = (directory / response_path).resolve()
                require(response_path == root / 'compile_sources.f'
                        and Path(response['path']).is_absolute()
                        and Path(response['path']).resolve() == response_path, 'compile response path identity')
                require(response['format'] == COMPILE_SOURCE_FORMAT
                        and sha(response_path) == response['sha256'], 'compile response manifest/hash')
                files = parse_compile_response(response_path.read_bytes(), snapshot)
                require(response['sources'] == [p.as_posix() for p in files], 'compile response source list')
            else:
                require(command[4] not in ('--file', '-f'), 'compile response manifest missing')
                files = [Path(p).resolve() for p in command[4:]]
            expected = {(snapshot / p).resolve() for p in r['source_sha256']
                        if Path(p).suffix.lower() in ('.sv', '.v')}
            require(len(files) == len(set(files)) and set(files) == expected, 'compile source identity')
            # A top-level compile list alone cannot authenticate included ROM
            # tables or TB helpers. Re-walk the frozen include graph using the
            # same search roots as compilation, never the current workspace.
            try:
                inventory = source_inventory(files, [snapshot])
            except (OSError, ValueError) as exc:
                raise ValueError('snapshot include closure: ' + str(exc)) from exc
            require(all(Path(item['path']).is_relative_to(snapshot) for item in inventory),
                    'include dependency escaped snapshot')
            hdl_manifest = [(name, digest) for name, digest in r['source_sha256'].items()
                            if Path(name).suffix.lower() in ('.sv', '.svh', '.v', '.vh')]
            expected_inventory = {(snapshot / name).resolve(): digest for name, digest in hdl_manifest}
            actual_inventory = {Path(item['path']): item['sha256'] for item in inventory}
            require(len(expected_inventory) == len(hdl_manifest)
                    and actual_inventory == expected_inventory, 'snapshot HDL/include manifest mismatch')
            analyzed = [Path(p).resolve() for p in re.findall(
                r'Analyzing (?:SystemVerilog|Verilog) file "([^"]+)"', log)]
            require(len(analyzed) == len(files) and set(analyzed) == expected, 'compile log source identity')
            if response is not None:
                require(analyzed == files, 'compile response/log source order')
        elif name.startswith('elab_'):
            suite = name.removeprefix('elab_')
            expected = [SUITES[suite][0], '--snapshot', suite, '--timescale', '1ns/1ps', '--mt', 'off']
            require(command and Path(command[0]).name.lower() == 'xelab.bat'
                    and command[1:] == expected, 'elaboration command identity')
            require(len(re.findall(r'^Built simulation snapshot ' + re.escape(suite) + r'\s*$', log, re.M)) == 1
                    and len(re.findall(r'^Running: .*[/\\]xelab\.exe ' + re.escape(' '.join(expected))
                                       + r'\s*$', log, re.M)) == 1, 'elaboration log identity')
        stage_logs[logfile] = (s, log)
    require(all(sum(s['stage'] == name for s in r['stages']) == 1 for name in single),
            'missing/duplicate build/version stage')
    return stage_logs


def audit(path):
    path = Path(path).resolve()
    r = json.loads(path.read_text(encoding='utf-8'))
    require(r['passed'] and not r.get('failure') and r['checkpoint_sha256'] == CHECKPOINT, 'failed runner')
    root = path.parent
    snapshot = Path(r['snapshot'])
    require(snapshot == root / 'snapshot', 'unexpected source root')
    for name, digest in r['source_sha256'].items():
        p = (snapshot / name).resolve()
        require(p.is_relative_to(snapshot) and sha(p) == digest, 'snapshot drift: ' + name)
    require(not any('abi2_uvm/' in p.replace('\\', '/') for p in r['source_sha256']), 'unexpected UVM dependency')
    frozen_runner = (snapshot / 'scripts/run_kws_fe_regression.py').read_text(encoding='utf-8')
    require(('COMPILE_SOURCE_FORMAT = ' in frozen_runner) == ('compile_response' in r),
            'compile response/frozen runner identity')
    capability_policy = frozen_capability_policy(frozen_runner)
    new_workspace_format = '--workspace-abort-mode' in frozen_runner
    require(new_workspace_format == ('workspace_abort_mode' in r), 'workspace mode/frozen runner identity')
    workspace_mode = r.get('workspace_abort_mode', 'continuous')
    plan = planned_invocations(r['suites'], r['seeds'], workspace_mode)
    manifests = {}
    for profile, record in r['fixtures'].items():
        directory = root / 'fixtures' / profile
        require(sha(directory / 'report.json') == record['report_sha256'], 'fixture report drift')
        fr = json.loads((directory / 'report.json').read_text())
        require(fr['passed'] and fr['checkpoint_sha256'] == CHECKPOINT, 'oracle identity')
        expected_assets = fr['assets'] if profile == 'control' else fr['files']
        require(record['assets'] == {Path(p).name: h for p, h in expected_assets.items()}, 'fixture manifest inconsistent')
        for p, h in fr['sources'].items():
            require(sha(p) == h, 'frozen model/oracle source changed: ' + p)
        for p, h in record['assets'].items():
            require(sha(directory / p) == h, 'frozen asset drift')
        manifests[profile] = fr
    stage_logs = checked_stages(r, root, snapshot)
    # Windows runner manifests use native backslashes. Match role identities
    # in the same normalized form used by the existing frozen-path checks.
    frozen_paths = frozen_role_paths(r['source_sha256'])
    csr_abort_required = bool(capability_policy and 'csr_abort_4state_v1' in capability_policy.get('csr', []))
    pm_index_required = bool(capability_policy and 'pm_index_cancel_v2' in capability_policy.get('power_mel', []))
    if 'csr' in r['suites'] and csr_abort_required:
        require({'rtl/v1/frontend/kws_fe_csr.sv', 'tb/v1/frontend/kws_fe_csr_tb.sv'} <= frozen_paths,
                'CSR ABORT frozen RTL/TB identity')
        source = (snapshot / 'tb/v1/frontend/kws_fe_csr_tb.sv').read_text(encoding='utf-8')
        require(all(part in source for part in ('FE_CSR_ABORT_EQ ', 'FE_CSR_ABORT_EQ_STATE ',
                    'clock_run=0', 'clock_run=1', 'if(clock_run) clk=~clk',
                    'legacy_cmd=(qv&&qr)&&qw&&!dut.error_c&&(qa==12\'h904)&&(masked==32\'d2);',
                    'dut.abort_cmd!==legacy_cmd||ab!==legacy_ab',
                    'abort_probe("idle",0,0)', 'abort_probe("active",1,0)', 'abort_probe("canceled",1,1)',
                    NEGATIVES['csr', 'BAD_ABORT_ORACLE']))
                and re.search(r'\bkws_fe_csr\s+dut\s*\(', source), 'CSR ABORT clock-paused legacy oracle source contract')
        require(frozen_negative_cases(frozen_runner).get(('csr', 'BAD_ABORT_ORACLE')) == NEGATIVES['csr', 'BAD_ABORT_ORACLE'],
                'CSR ABORT frozen oracle negative policy')
    if 'power_mel' in r['suites'] and pm_index_required:
        require({'rtl/v1/frontend/kws_fe_power_mel.sv', 'tb/v1/frontend/kws_fe_power_mel_tb.sv'} <= frozen_paths,
                'PM final-index frozen RTL/TB identity')
        source = (snapshot / 'tb/v1/frontend/kws_fe_power_mel_tb.sv').read_text(encoding='utf-8')
        require('FE_PM_INDEX_CANCEL ' in source and 'FE_PM_INDEX_CANCEL_CASE ' in source,
                'PM final-index source contract')
    for suite in ('stream_transport', 'stream_tail'):
        if suite not in r['suites']:
            continue
        frozen_paths = frozen_role_paths(r['source_sha256'])
        tb_path = 'tb/v1/frontend/' + SUITES[suite][0] + '.sv'
        required = {'rtl/v1/frontend/kws_fe_axi_stream_job.sv', tb_path}
        if suite == 'stream_tail':
            required |= {'rtl/v1/frontend/kws_fe_axil_stream_top.sv', 'rtl/v1/frontend/kws_fe_axi_stream_top.sv',
                         'rtl/v1/frontend/kws_fe_csr.sv', 'rtl/v1/abi2_axi/abi2_axil_adapter.sv',
                         'rtl/v1/frontend/kws_fe_local_top.sv', 'rtl/v1/frontend/kws_fe_pcm_ring.sv',
                         'rtl/v1/frontend/kws_fe_shared_mul.sv', 'rtl/v1/frontend/kws_fe_sram_sp.sv',
                         'rtl/v1/frontend/kws_fe_hamming_table.svh'}
        require(required <= frozen_paths, suite + ' frozen controller/wrapper/TB identity')
        source = (snapshot / tb_path).read_text(encoding='utf-8')
        controller = (snapshot / 'rtl/v1/frontend/kws_fe_axi_stream_job.sv').read_text(encoding='utf-8')
        require('module kws_fe_axi_stream_job' in controller, suite + ' controller source role')
        accepted_policy = (['stream_transport_matrix_v1'], CAPABILITY_POLICY[suite]) if suite == 'stream_transport' else (CAPABILITY_POLICY[suite],)
        require(capability_policy is not None and capability_policy.get(suite) in accepted_policy,
                suite + ' frozen capability policy missing')
        configured = frozen_negative_cases(frozen_runner)
        require(configured.get((suite, 'BAD_EXPECT')) == NEGATIVES[suite, 'BAD_EXPECT'],
                suite + ' frozen checker negative policy missing')
        require(NEGATIVES[suite, 'BAD_EXPECT'] in source, suite + ' source checker identity')
        if suite == 'stream_transport':
            require(all('FE_AXI_STREAM_' + label + ' ' in source for label in ('CASE', 'GROUP', 'BOUNDARY', 'COVER', 'PASS'))
                    and re.search(r'\bkws_fe_axi_stream_job\s+dut\s*\(', source)
                    and '$value$plusargs("CASE_ID=%d"' in source,
                    'stream controller mock/selection/coverage source role')
            if 'stream_transport_pack_x_v2' in capability_policy[suite]:
                require("fd<=(f_mode!=0&&feature_saved==f_fault_byte)?8'hxx:" in source
                        and "if(fd!==8'hxx)" in source
                        and "if(m_axi_wvalid&&(m_axi_wstrb===8'h00)&&(m_axi_wdata!==64'd0))" in source
                        and 'f_fault_byte=mode==0?8:15;' in source,
                        'stream controller first/last-lane X poison and zero-WDATA source contract')
            require({'program.mem', 'pcm.mem', 'job_counts.mem', 'job_features.mem'}
                    <= set(r['fixtures'].get('job', {}).get('assets', {}))
                    and manifests.get('job', {}).get('waves') == 12
                    and manifests['job'].get('frames_per_job') == 101
                    and manifests['job'].get('feature_bytes_per_job') == 4040,
                    'stream controller job fixture identity')
        else:
            require(all('FE_STREAM_TAIL_' + label + ' ' in source for label in ('SCOPE', 'JOB', 'TRAFFIC', 'STALL', 'FLOW'))
                    and 'FE_STREAM_CONTROL_TAIL_PASS ' in source
                    and re.search(r'\bkws_fe_axil_stream_top\s+dut\s*\(', source)
                    and '$value$plusargs("TEST_CASE=%d"' in source,
                    'stream tail real wrapper/selection/coverage source role')
            axil = (snapshot / 'rtl/v1/frontend/kws_fe_axil_stream_top.sv').read_text(encoding='utf-8')
            axi = (snapshot / 'rtl/v1/frontend/kws_fe_axi_stream_top.sv').read_text(encoding='utf-8')
            local = (snapshot / 'rtl/v1/frontend/kws_fe_local_top.sv').read_text(encoding='utf-8')
            require(all(name in axil for name in ('abi2_axil_adapter', 'kws_fe_csr', 'kws_fe_axi_stream_top'))
                    and all(name in axi for name in ('kws_fe_axi_stream_job', 'kws_fe_local_top'))
                    and re.search(r"\.STREAM_PCM\s*\(\s*1'b1\s*\)", axi)
                    and all(re.search(r'parameter\s+bit\s+' + name + r'\s*=\s*1\b', axi)
                            for name in ('SHARE_WORKSPACE', 'SINGLE_SCRATCH'))
                    and 'STREAM_PCM' in local and 'kws_fe_pcm_ring' in local,
                    'stream tail real streaming single-scratch integration role')
            require({'pcm_0.mem', 'pcm_1.mem', 'features_0.mem', 'features_1.mem'}
                    <= set(r['fixtures'].get('control', {}).get('assets', {}))
                    and manifests.get('control', {}).get('packed_checks') == 648,
                    'stream tail control PCM/feature fixture identity')
    for suite in ('stream_axi', 'stream_axi_abort'):
        if suite not in r['suites']:
            continue
        frozen_paths = frozen_role_paths(r['source_sha256'])
        required = {'rtl/v1/frontend/kws_fe_axi_stream_top.sv', 'rtl/v1/frontend/kws_fe_axi_stream_job.sv',
                    'rtl/v1/frontend/kws_fe_local_top.sv', 'rtl/v1/frontend/kws_fe_pcm_ring.sv',
                    'rtl/v1/frontend/kws_fe_shared_mul.sv', 'rtl/v1/frontend/kws_fe_sram_sp.sv',
                    'rtl/v1/frontend/kws_fe_hamming_table.svh', 'tb/v1/frontend/kws_fe_axi_stream_tb.sv',
                    'tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh'}
        require(required <= frozen_paths, 'stream AXI frozen RTL/TB/helper identity')
        source = (snapshot / 'tb/v1/frontend/kws_fe_axi_stream_tb.sv').read_text(encoding='utf-8')
        top = (snapshot / 'rtl/v1/frontend/kws_fe_axi_stream_top.sv').read_text(encoding='utf-8')
        local = (snapshot / 'rtl/v1/frontend/kws_fe_local_top.sv').read_text(encoding='utf-8')
        helper = (snapshot / 'tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh').read_text(encoding='utf-8')
        require(all(prefix in source for prefix in ('FE_AXI_STREAM_PASS ', 'FE_AXI_STREAM_SCOPE ',
                'FE_AXI_STREAM_JOB ', 'FE_AXI_STREAM_FLOW ', 'FE_AXI_STREAM_LIFETIME ',
                'FE_AXI_STREAM_CHECKER_FAIL CORRUPT_FEATURE'))
                and re.search(r'\bkws_fe_axi_stream_top\s+dut\s*\(', source)
                and re.search(r'`include\s+"tb/v1/frontend/kws_fe_inplace_lifetime_checker\.svh"', source)
                and re.search(r'\bkws_fe_inplace_lifetime_checker\s+lifetime\s*\(', source)
                and 'module kws_fe_inplace_lifetime_checker' in helper
                and 'FE_INPLACE lifetime oracle mismatch' in helper,
                'stream AXI real TB/lifetime helper role')
        require(all(re.search(r'parameter\s+bit\s+' + name + r'\s*=\s*1\b', top)
                    for name in ('SHARE_WORKSPACE', 'SINGLE_SCRATCH'))
                and 'kws_fe_axi_stream_job' in top and 'kws_fe_local_top' in top
                and re.search(r"\.STREAM_PCM\s*\(\s*1'b1\s*\)", top)
                and 'STREAM_PCM' in local and 'kws_fe_pcm_ring' in local,
                'stream AXI default single-scratch/controller/ring role')
        require(capability_policy is not None and capability_policy.get(suite) == CAPABILITY_POLICY[suite],
                'stream AXI frozen capability policy missing')
        configured = frozen_negative_cases(frozen_runner)
        require(all(configured.get(key) == expected for key, expected in NEGATIVES.items() if key[0] == suite),
                'stream AXI frozen negative policy incomplete')
        require({'program.mem', 'pcm.mem', 'job_counts.mem', 'job_features.mem'}
                <= set(r['fixtures'].get('job', {}).get('assets', {}))
                and manifests.get('job', {}).get('waves') == 12
                and manifests['job'].get('frames_per_job') == 101
                and manifests['job'].get('feature_bytes_per_job') == 4040,
                'stream AXI job fixture identity')
    for suite in ('local_stream_fault', 'stream_control'):
        if suite not in r['suites']:
            continue
        frozen_paths = frozen_role_paths(r['source_sha256'])
        required = {'rtl/v1/frontend/kws_fe_local_top.sv', 'rtl/v1/frontend/kws_fe_pcm_ring.sv',
                    'rtl/v1/frontend/kws_fe_shared_mul.sv', 'rtl/v1/frontend/kws_fe_sram_sp.sv',
                    'rtl/v1/frontend/kws_fe_hamming_table.svh',
                    'tb/v1/frontend/' + SUITES[suite][0] + '.sv'}
        if suite == 'stream_control':
            required |= {'rtl/v1/frontend/kws_fe_axil_stream_top.sv', 'rtl/v1/frontend/kws_fe_axi_stream_top.sv',
                         'rtl/v1/frontend/kws_fe_axi_stream_job.sv', 'rtl/v1/frontend/kws_fe_csr.sv',
                         'rtl/v1/abi2_axi/abi2_axil_adapter.sv'}
        require(required <= frozen_paths, suite + ' frozen RTL/TB/ROM identity')
        source = (snapshot / 'tb/v1/frontend' / (SUITES[suite][0] + '.sv')).read_text(encoding='utf-8')
        prefix = 'FE_LOCAL_STREAM_FAULT_' if suite == 'local_stream_fault' else 'FE_STREAM_CONTROL_'
        markers = [prefix + 'PASS ', prefix + 'COVER ']
        if suite == 'local_stream_fault':
            markers += [prefix + 'CASE id=' + str(n) + ' ' for n in range(1, 5)]
        markers += [expected for (s, _), expected in NEGATIVES.items() if s == suite]
        require(all(marker in source for marker in markers), suite + ' frozen coverage contract')
        require(capability_policy is not None and capability_policy.get(suite) == CAPABILITY_POLICY[suite],
                suite + ' frozen capability policy missing')
        configured = frozen_negative_cases(frozen_runner)
        require(all(configured.get(key) == expected for key, expected in NEGATIVES.items() if key[0] == suite),
                suite + ' frozen negative policy incomplete')
        if suite == 'local_stream_fault':
            require('program.mem' in r['fixtures'].get('job', {}).get('assets', {}), suite + ' program fixture missing')
        local_source = (snapshot / 'rtl/v1/frontend/kws_fe_local_top.sv').read_text(encoding='utf-8')
        require('STREAM_PCM' in local_source and 'kws_fe_pcm_ring' in local_source,
                suite + ' local ring role missing')
        if suite == 'local_stream_fault':
            require(re.search(r"\.STREAM_PCM\s*\(\s*1'b1\s*\)", source)
                    and 'kws_fe_local_top' in source and 'kws_fe_sram_sp' in source,
                    'local stream fault real local/SRAM mode missing')
        else:
            axil_source = (snapshot / 'rtl/v1/frontend/kws_fe_axil_stream_top.sv').read_text(encoding='utf-8')
            axi_source = (snapshot / 'rtl/v1/frontend/kws_fe_axi_stream_top.sv').read_text(encoding='utf-8')
            require(re.search(r'\bkws_fe_axil_stream_top\s+dut\s*\(', source)
                    and all(name in axil_source for name in ('abi2_axil_adapter', 'kws_fe_csr', 'kws_fe_axi_stream_top'))
                    and all(name in axi_source for name in ('kws_fe_axi_stream_job', 'kws_fe_local_top'))
                    and re.search(r"\.STREAM_PCM\s*\(\s*1'b1\s*\)", axi_source),
                    'stream control real streaming wrapper role missing')
    if 'local_stream' in r['suites']:
        frozen_paths = frozen_role_paths(r['source_sha256'])
        require({'rtl/v1/frontend/kws_fe_local_top.sv', 'rtl/v1/frontend/kws_fe_pcm_ring.sv',
                 'rtl/v1/frontend/kws_fe_hamming_table.svh', 'tb/v1/frontend/kws_fe_local_stream_tb.sv'} <= frozen_paths,
                'local stream frozen RTL/TB/ROM identity')
        stream_source = (snapshot / 'tb/v1/frontend/kws_fe_local_stream_tb.sv').read_text(encoding='utf-8')
        local_source = (snapshot / 'rtl/v1/frontend/kws_fe_local_top.sv').read_text(encoding='utf-8')
        require(all(marker in stream_source for marker in ('FE_LOCAL_STREAM_PASS ', 'FE_LOCAL_STREAM_TOTAL ',
                    'FE_LOCAL_STREAM_CANCEL ', 'FE_LOCAL_STREAM_JOB ', 'FE_LOCAL_STREAM_COVER ',
                    'FE_LOCAL_STREAM_CHECKER_FAIL BAD_EXPECT wave=8 frame=0 byte=0'))
                and re.search(r"\.STREAM_PCM\s*\(\s*1'b1\s*\)", stream_source)
                and 'STREAM_PCM' in local_source and 'kws_fe_pcm_ring' in local_source,
                'local stream frozen coverage/mode contract')
        require(capability_policy is not None
                and capability_policy.get('local_stream') == ['local_stream_pcm_v1'],
                'local stream frozen capability policy missing')
        require({'program.mem', 'pcm.mem', 'job_counts.mem', 'job_power.mem', 'job_mel.mem', 'job_features.mem'}
                <= set(r['fixtures'].get('job', {}).get('assets', {}))
                and manifests.get('job', {}).get('waves') == 12
                and manifests['job'].get('frames_per_job') == 101
                and manifests['job'].get('feature_bytes_per_job') == 4040,
                'local stream job fixture identity')
    if 'pcm_ring' in r['suites']:
        frozen_paths = frozen_role_paths(r['source_sha256'])
        require({'rtl/v1/frontend/kws_fe_pcm_ring.sv', 'rtl/v1/frontend/kws_fe_hamming_table.svh',
                 'tb/v1/frontend/kws_fe_pcm_ring_tb.sv'} <= frozen_paths,
                'PCM ring frozen RTL/TB/ROM identity')
        ring_source = (snapshot / 'tb/v1/frontend/kws_fe_pcm_ring_tb.sv').read_text(encoding='utf-8')
        require(all(marker in ring_source for marker in ('FE_PCM_RING_PASS ', 'FE_PCM_RING_PROFILE ',
                    'FE_PCM_RING_COVER ', 'release_no_bypass=1 release_loaded_no_bypass=1',
                    'FE_PCM_RING_CHECKER_FAIL BAD_EXPECT ', 'FE_PCM_RING_CHECKER_FAIL EARLY_OVERWRITE ')),
                'PCM ring frozen coverage contract')
        require('hamming.mem' in r['fixtures'].get('base', {}).get('assets', {}),
                'PCM ring Hamming fixture missing')
    chain_validator = (runpy.run_path(str(snapshot / 'scripts/audit_kws_pcm_chain.py'))['verify_positive']
                       if 'chain' in r['suites'] else None)
    observed_invocations, used_logs = set(), set()
    invocations = []
    pair_capabilities = {}
    pair_invocations = {}
    for run in r['runs']:
        suite, seed, case_number, bridge = invocation_identity(run)
        case_id = case_number or None
        key = suite, seed, case_number, bridge
        require(run['passed'] and key not in observed_invocations, 'duplicate/failed run')
        observed_invocations.add(key)
        logfile = Path(run['log']).resolve()
        require(logfile == root / invocation_directory(suite, seed, case_id, bridge) / 'run.log'
                and logfile in stage_logs and logfile not in used_logs, 'run log identity/reuse')
        stage, log = stage_logs[logfile]
        require(stage['stage'] == 'run', 'run/stage mismatch')
        used_logs.add(logfile)
        check_xsim_identity(stage, log, suite, seed, case_id=case_id, bridge=bridge)
        profile = SUITES[run['suite']][1]
        job_source = snapshot / 'tb/v1/frontend/kws_fe_local_top_tb.sv'
        require_job_mul = run['suite'] == 'job' and 'FE_JOB_MUL ' in job_source.read_text()
        mel_source = snapshot / 'tb/v1/frontend/kws_fe_mel_ram_tb.sv'
        require_mel_x = run['suite'] == 'mel_ram' and 'FE_MEL_RAM_X_GUARD ' in mel_source.read_text()
        fft_source = snapshot / 'tb/v1/frontend/kws_fe_fft512_tb.sv'
        require_fft_next = suite == 'fft' and 'FE_FFT_NEXT_CANCEL ' in fft_source.read_text()
        frame_source = snapshot / 'tb/v1/frontend/kws_fe_frame_win_tb.sv'
        require_frame_next = suite == 'frame' and 'FE_FRAME_NEXT_CANCEL ' in frame_source.read_text()
        poison = READ_POISON_MARKERS.get(suite)
        poison_source = snapshot / 'tb/v1/frontend' / (SUITES[suite][0] + '.sv')
        require_read_poison = bool(poison and poison.split()[0] + ' ' in poison_source.read_text())
        abort_source = snapshot / 'tb/v1/frontend/kws_fe_workspace_abort_tb.sv'
        require_inplace_lifetime = (run['suite'] == 'workspace_abort'
                                    and (new_workspace_format or 'kws_fe_inplace_lifetime_checker.svh' in abort_source.read_text()))
        require_workspace_scope = (suite == 'workspace_abort'
                                   and (new_workspace_format or 'FE_WORKSPACE_ABORT_SCOPE ' in abort_source.read_text()))
        if suite == 'workspace_abort' and new_workspace_format:
            require('kws_fe_inplace_lifetime_checker.svh' in abort_source.read_text()
                    and 'FE_WORKSPACE_ABORT_SCOPE ' in abort_source.read_text(), 'workspace helper/scope missing')
        marker = check_positive(run['suite'], log, manifests[profile], chain_validator,
                                require_job_mul=require_job_mul, require_mel_x=require_mel_x,
                                require_inplace_lifetime=require_inplace_lifetime,
                                workspace_case=case_id, workspace_bridge=bridge,
                                require_workspace_scope=require_workspace_scope, require_fft_next=require_fft_next,
                                require_read_poison=require_read_poison, require_frame_next=require_frame_next,
                                expected_seed=seed,
                                require_stream_pack_x=bool(capability_policy and
                                    'stream_transport_pack_x_v2' in capability_policy.get('stream_transport', [])),
                                require_csr_abort=csr_abort_required, require_pm_index=pm_index_required)
        require(run['marker'] == marker, 'marker summary mismatch')
        capabilities = set()
        if suite == 'csr' and csr_abort_required:capabilities.add('csr_abort_4state_v1')
        if suite == 'power_mel' and pm_index_required:capabilities.add('pm_index_cancel_v2')
        if suite == 'stream_transport':
            capabilities.update(capability_policy[suite])
        if suite in ('local_stream_fault', 'stream_control', 'stream_axi', 'stream_axi_abort', 'stream_tail'):
            capabilities.update(CAPABILITY_POLICY[suite])
        if suite == 'local_stream':
            capabilities.add('local_stream_pcm_v1')
        if suite == 'pcm_ring':
            capabilities.add('pcm_ring_storage_v1')
        for enabled, capability in ((require_job_mul, 'job_mul_conservation_v1'),
                (require_mel_x, 'mel_x_guard_v1'), (require_fft_next, 'fft_next_cancel_v1'),
                (require_frame_next, 'frame_next_cancel_v1'),
                (require_inplace_lifetime, 'inplace_lifetime_v1'),
                (require_workspace_scope, 'workspace_scope_v1')):
            if enabled:
                capabilities.add(capability)
        if require_frame_next and 'FE_FRAME_NEXT_CANCEL_CASE ' in frame_source.read_text():
            capabilities.add('frame_next_details_v1')
        if require_read_poison:
            capabilities.add({'fft': 'fft_read_poison_v1', 'power_mel': 'power_mel_read_poison_v1',
                              'pcm_int8': 'log_read_poison_v1'}[suite])
        if suite == 'workspace_inplace':
            inplace_source = snapshot / 'tb/v1/frontend/kws_fe_workspace_inplace_tb.sv'
            if 'FE_WORKSPACE_INPLACE_LIFETIME ' in inplace_source.read_text():
                capabilities.add('inplace_lifetime_v1')
        pair = suite, seed
        pair_capabilities[pair] = pair_capabilities.get(pair, capabilities) & capabilities
        pair_invocations[pair] = pair_invocations.get(pair, 0) + 1
        invocations.append(dict(suite=suite, seed=seed, case_id=case_id, bridge=bridge,
                                log=str(logfile), log_sha256=stage['sha256'],
                                capabilities=sorted(capabilities),
                                initial_resets=1 if suite == 'workspace_abort' else None))
        for p, h in r['fixtures'][profile]['assets'].items():
            require(sha(logfile.parent / p) == h, 'worker asset drift')
    observed = validate_invocation_matrix(r['runs'], r['suites'], r['seeds'], workspace_mode)
    if capability_policy is not None:
        for suite, seed in observed:
            require(suite in capability_policy and set(capability_policy[suite]) <= pair_capabilities[suite, seed],
                    f'frozen capability policy not satisfied: {suite}/{seed}')
    verified_capabilities = [dict(suite=suite, seed=seed, capabilities=sorted(pair_capabilities[suite, seed]),
                                  invocation_count=pair_invocations[suite, seed]) for suite, seed in observed]
    seen_negative = set()
    negative_invocations = []
    for n in r['negatives']:
        key = n['suite'], n['injection']
        require(key in NEGATIVES and key not in seen_negative and n['passed'] and n['expected'] == NEGATIVES[key], 'negative identity')
        seen_negative.add(key)
        directory = Path(n['directory']).resolve()
        logfile = directory / 'negative.log'
        # The first frozen runner omitted the suite in negative directory names.
        # Both layouts remain local and unique; command + startup echo bind suite.
        negative_case = 1 if new_workspace_format and n['suite'] == 'workspace_abort' else None
        require(n.get('case_id') == negative_case and n.get('bridge', False) is False, 'negative selector identity')
        suffix = '_case_1' if negative_case is not None else ''
        expected_directories = {root / ('negative_' + n['suite'] + '_' + n['injection'].lower() + suffix)}
        if not new_workspace_format:
            expected_directories.add(root / ('negative_' + n['injection'].lower()))
        require(directory in expected_directories
                and logfile in stage_logs and logfile not in used_logs, 'negative log identity/reuse')
        stage, log = stage_logs[logfile]
        require(stage['stage'] == 'negative', 'negative stage missing')
        used_logs.add(logfile)
        check_xsim_identity(stage, log, n['suite'], 1, n['injection'], case_id=negative_case)
        check_negative(log, NEGATIVES[key])
        if negative_case is not None:
            check_workspace_scope(log, negative_case)
        if n['suite'] in ('stream_axi', 'stream_axi_abort'):
            check_stream_axi_negative(n['suite'], log, n['injection'])
        if n['suite'] in ('stream_transport', 'stream_tail'):
            check_new_stream_negative(n['suite'], log)
        negative_invocations.append(dict(suite=n['suite'], injection=n['injection'], case_id=negative_case,
                                         log=str(logfile), log_sha256=stage['sha256'],
                                         initial_resets=1 if n['suite'] == 'workspace_abort' else None))
        for p, h in r['fixtures'][SUITES[n['suite']][1]]['assets'].items():
            require(sha(directory / p) == h, 'negative asset drift')
    require(sum(s['stage'] == 'run' for s in r['stages']) == len(observed_invocations), 'extra run stage')
    require(sum(s['stage'] == 'negative' for s in r['stages']) == len(seen_negative), 'extra negative stage')
    require(used_logs == {p for p, (s, _) in stage_logs.items() if s['stage'] in ('run', 'negative')},
            'unclaimed run/negative stage')
    if 'negative_requested' in r:
        configured = frozen_negative_cases(frozen_runner)
        expected_negative = {key for key in configured if key[0] in r['suites']} if r['negative_requested'] else set()
        require(seen_negative == expected_negative, 'incomplete negative matrix')
    workspace_positive_count = sum(item['suite'] == 'workspace_abort' for item in invocations)
    workspace_negative_count = sum(item['suite'] == 'workspace_abort' for item in negative_invocations)
    counts = dict(positive_invocations=len(invocations), negative_invocations=len(negative_invocations),
                  workspace_abort_positive_invocations=workspace_positive_count,
                  workspace_abort_positive_initial_resets=workspace_positive_count,
                  workspace_abort_negative_invocations=workspace_negative_count,
                  workspace_abort_negative_initial_resets=workspace_negative_count)
    if new_workspace_format:
        require(r.get('planned_positive_invocations') == len(plan)
                and all(r.get(key) == value for key, value in counts.items()), 'invocation/reset summary mismatch')
    return dict(passed=True, report=str(path), report_sha256=sha(path), runs=sorted(observed), negatives=sorted(seen_negative),
                workspace_abort_mode=workspace_mode, invocations=invocations,
                capability_policy=capability_policy, verified_capabilities=verified_capabilities,
                negative_invocation_records=negative_invocations, **counts,
                source_sha256=r['source_sha256'], fixture_reports={p: v['report_sha256'] for p, v in r['fixtures'].items()},
                note='Snapshot result only; different HDL snapshots are never silently merged as one revision.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reports', nargs='+', type=Path, required=True)
    args = parser.parse_args()
    records = [audit(p) for p in args.reports]
    directory = ROOT / 'build' / ('kws-fe-regression-audit-' + datetime.now().strftime('%Y%m%d-%H%M%S-%f'))
    directory.mkdir()
    result = dict(passed=True, scope=__doc__, records=records,
                  validator_sources={str(p): sha(p) for p in [Path(__file__).resolve(), ROOT / 'scripts/run_kws_fe_regression.py']})
    (directory / 'report.json').write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print('PASS ' + str(directory / 'report.json'))


if __name__ == '__main__':
    main()
