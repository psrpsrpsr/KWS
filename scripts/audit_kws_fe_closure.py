"""Assemble FE suite closure only when every report used IDENTICAL FE RTL.

Each report is first independently audited. Different benches may run in
different immutable directories, but production FE sources/includes cannot be
mixed. Counts are unique suite/seed pairs, never the sum of repeated runs.
This is functional snapshot evidence, not UVM coverage or STA signoff.
"""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path

from audit_kws_fe_regression import audit, NEGATIVES, frozen_negative_cases, frozen_capability_policy
from run_kws_fe_regression import ROOT, SUITES, sha, require, validate_invocation_matrix, workspace_abort_cases, CAPABILITY_POLICY

SHARED_PRODUCTION = {'rtl/v1/abi2_axi/abi2_axil_adapter.sv'}


def production_sources(root):
    root = Path(root).resolve()
    sources = {p.relative_to(root).as_posix(): sha(p)
               for folder in ('rtl/v1/frontend', 'rtl/kws/frontend')
               for p in (root / folder).glob('*') if p.suffix in ('.sv', '.svh')}
    adapter = ('rtl/kws/control/abi2_axil_adapter.sv'
               if (root/'rtl/kws/control/abi2_axil_adapter.sv').is_file()
               else 'rtl/v1/abi2_axi/abi2_axil_adapter.sv')
    sources[adapter] = sha(root / adapter)
    return sources


def bind_closure_policy(records, source_bytes, historical=False):
    digest = hashlib.sha256(source_bytes).hexdigest()
    require(any({p.replace('\\', '/'): h for p, h in record['source_sha256'].items()}
                .get('scripts/run_kws_fe_regression.py') == digest for record in records),
            'closure policy was not captured by any audited run')
    source = source_bytes.decode('utf-8')
    capabilities = frozen_capability_policy(source)
    require(historical or capabilities == CAPABILITY_POLICY, 'current closure requires current capability policy')
    return frozen_negative_cases(source), capabilities, digest


def merge_records(records, suites, seeds, negative_cases=None, capability_policy=CAPABILITY_POLICY, historical=False):
    require(records and suites and seeds, 'empty closure')
    reference = None
    observed, negatives = set(), set()
    physical_runs, physical_negatives = {}, {}
    workspace_modes = set()
    observed_capabilities = {}
    for record in records:
        require(record['passed'], 'failed audited report')
        normalized = {p.replace('\\', '/'): h for p, h in record['source_sha256'].items()}
        require(len(normalized) == len(record['source_sha256']), 'colliding source paths')
        sources = {p: h for p, h in normalized.items()
                   if (p.startswith(('rtl/v1/frontend/', 'rtl/kws/frontend/')) and p.endswith(('.sv', '.svh'))) or p in SHARED_PRODUCTION or p == 'rtl/kws/control/abi2_axil_adapter.sv'}
        require(sources, 'missing FE source identity')
        if reference is None:
            reference = sources
        require(sources == reference, 'mixed FE RTL revisions or dependency sets')
        observed.update(tuple(x) for x in record['runs'])
        negatives.update(tuple(x) for x in record['negatives'])
        capability_pairs = set()
        for item in record.get('verified_capabilities', []):
            pair = item['suite'], item['seed']
            capabilities = item['capabilities']
            require(pair in {tuple(x) for x in record['runs']} and pair not in capability_pairs,
                    'duplicate/unclaimed verified capability pair')
            require(len(capabilities) == len(set(capabilities))
                    and set(capabilities) <= set(CAPABILITY_POLICY[item['suite']]), 'unknown verified capability')
            capability_pairs.add(pair)
            observed_capabilities.setdefault(pair, set()).update(capabilities)
        if 'invocations' in record:
            pairs = {tuple(x) for x in record['runs']}
            checked_pairs = validate_invocation_matrix(record['invocations'],
                sorted({s for s, _ in pairs}), sorted({k for _, k in pairs}),
                record.get('workspace_abort_mode', 'continuous'))
            require(set(checked_pairs) == pairs, 'unqualified suite/seed coverage')
            for item in record['invocations']:
                key = str(Path(item['log']).resolve())
                require(key not in physical_runs or physical_runs[key] == item, 'conflicting invocation provenance')
                physical_runs[key] = item
                if item['suite'] == 'workspace_abort':
                    require(item['initial_resets'] == 1, 'workspace initial reset count')
                    workspace_modes.add((item['seed'], record.get('workspace_abort_mode', 'continuous')))
            for item in record.get('negative_invocation_records', []):
                key = str(Path(item['log']).resolve())
                require(key not in physical_negatives or physical_negatives[key] == item, 'conflicting negative provenance')
                physical_negatives[key] = item
        else:
            require(not any(s == 'workspace_abort' for s, _ in record['runs']),
                    'workspace coverage lacks physical invocation proof')
    required = {(suite, seed) for suite in suites for seed in seeds}
    configured_negatives = NEGATIVES if negative_cases is None else negative_cases
    require(all(NEGATIVES.get(key) == expected for key, expected in configured_negatives.items()), 'unknown closure negative policy')
    required_negatives = {key for key in configured_negatives if key[0] in suites}
    require(observed == required, 'incomplete or unexpected suite/seed matrix')
    require(negatives == required_negatives, 'incomplete or unexpected checker-negative matrix')
    require(historical or capability_policy == CAPABILITY_POLICY, 'current closure capability policy downgraded')
    if capability_policy is not None:
        for suite, seed in required:
            require(suite in capability_policy
                    and set(capability_policy[suite]) <= observed_capabilities.get((suite, seed), set()),
                    f'missing verified capabilities for {suite}/{seed}: {capability_policy.get(suite)}')
    fingerprint = hashlib.sha256(json.dumps(reference, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
    workspace_runs = [item for item in physical_runs.values() if item['suite'] == 'workspace_abort']
    workspace_negatives = [item for item in physical_negatives.values() if item['suite'] == 'workspace_abort']
    return dict(fe_source_sha256=reference, fe_rtl_fingerprint=fingerprint,
                closure_scope='historical' if historical else 'current',
                capability_policy_present=capability_policy is not None,
                required_capabilities=None if capability_policy is None else {s: capability_policy[s] for s in suites},
                verified_capabilities=[dict(suite=s, seed=k, capabilities=sorted(observed_capabilities.get((s, k), set())))
                                       for s, k in sorted(required)],
                full_current_validation_matrix=(not historical and capability_policy == CAPABILITY_POLICY
                    and set(suites) == set(SUITES) and set(seeds) == {1, 7}
                    and configured_negatives == NEGATIVES),
                runs=sorted(observed), negatives=sorted(negatives),
                unique_positive_runs=len(observed), unique_negative_cases=len(negatives),
                physical_positive_invocations=len(physical_runs), physical_negative_invocations=len(physical_negatives),
                workspace_abort_seed_modes=sorted(workspace_modes),
                workspace_abort_positive_invocations=len(workspace_runs),
                workspace_abort_positive_initial_resets=sum(item['initial_resets'] for item in workspace_runs),
                workspace_abort_negative_invocations=len(workspace_negatives),
                workspace_abort_negative_initial_resets=sum(item['initial_resets'] for item in workspace_negatives),
                workspace_abort_case_seed_coverage=sorted({(case, item['seed']) for item in workspace_runs
                    for case in workspace_abort_cases(item.get('case_id'), item.get('bridge', False))}),
                workspace_abort_bridge_seeds=sorted({item['seed'] for item in workspace_runs if item.get('bridge', False)}),
                execution_scope='Suite/seed coverage counts are distinct from physical invocations; each workspace invocation begins with one initial reset. Only jobs inside each invocation share reset-free state.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reports', nargs='+', type=Path, required=True)
    parser.add_argument('--suites', nargs='+', choices=SUITES, default=list(SUITES))
    parser.add_argument('--seeds', nargs='+', type=int, default=[1, 7])
    parser.add_argument('--production-root', type=Path,
                        help='Default current workspace. Explicit immutable snapshot root may close a historical revision, never silently the current one.')
    args = parser.parse_args()
    require(len(set(args.suites)) == len(args.suites) and len(set(args.seeds)) == len(args.seeds), 'duplicate closure selection')
    require(len({p.resolve() for p in args.reports}) == len(args.reports), 'duplicate report')
    records = [audit(p) for p in args.reports]
    historical = args.production_root is not None and args.production_root.resolve() != ROOT.resolve()
    selected_root = args.production_root or ROOT
    policy_source = selected_root / 'scripts/run_kws_fe_regression.py'
    configured_negatives, capability_policy, policy_hash = bind_closure_policy(records, policy_source.read_bytes(), historical)
    merged = merge_records(records, args.suites, args.seeds, configured_negatives, capability_policy, historical)
    current = production_sources(ROOT)
    selected = production_sources(selected_root)
    require(selected == merged['fe_source_sha256'], 'selected FE production root differs from tested closure')
    directory = ROOT / 'build' / ('kws-fe-closure-' + datetime.now().strftime('%Y%m%d-%H%M%S-%f'))
    directory.mkdir(exist_ok=False)
    result = dict(passed=True, scope=__doc__, suites=args.suites, seeds=args.seeds,
                  production_root=str(selected_root.resolve()),
                  production_matches_current_workspace=current == merged['fe_source_sha256'],
                  negative_policy_source=str(policy_source.resolve()),
                  negative_policy_source_sha256=policy_hash,
                  capability_policy_source=str(policy_source.resolve()), capability_policy_source_sha256=policy_hash,
                  full_current_negative_matrix=not historical and {key for key in configured_negatives if key[0] in args.suites}
                    == {key for key in NEGATIVES if key[0] in args.suites},
                  full_current_suite_set=not historical and set(args.suites) == set(SUITES), **merged, records=records,
                  validator_sources={str(p): sha(p) for p in [Path(__file__).resolve(),
                    ROOT / 'scripts/audit_kws_fe_regression.py', ROOT / 'scripts/run_kws_fe_regression.py']})
    (directory / 'report.json').write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print('PASS ' + str(directory / 'report.json'))


if __name__ == '__main__':
    main()
