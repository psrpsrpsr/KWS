"""Freeze and compile the official grouped SoC RTL manifest with XSim.

This is a language/elaboration check, never functional or physical signoff.
Each group retains its own defines/includes, plus the existing XSIM assertion
compatibility guards selected by this XSim-only runner. Failed evidence is retained.
"""
from pathlib import Path
import argparse
import json
import shutil
import time
import uuid
from kws_subprocess import run_logged, tree_hashes
from fullsoc.fpnew_xsim_overlay import apply_overlay, sha

ROOT = Path(__file__).resolve().parents[1]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--manifest', default='soc/pulp_npu_v2/rtl.json')
    p.add_argument('--top', default='pulpissimo')
    p.add_argument('--exclude-unused-tbtools', action='store_true',
                   help='Exclude only tbtools DPI test drivers, which pulpissimo RTL does not instantiate')
    p.add_argument('--xsim-bin', type=Path, default=Path('E:/vivado2021.1/Vivado/2021.1/bin'))
    p.add_argument('--fpnew-compat-overlay', action='store_true',
                   help='Apply audited four-function fpnew lookup rewrite only to the isolated analysis snapshot')
    args = p.parse_args()
    manifest = ROOT/args.manifest
    groups = json.loads(manifest.read_text())
    out = ROOT/'build'/('kws-soc-compile-'+time.strftime('%Y%m%d-%H%M%S')+'-'+uuid.uuid4().hex[:8])
    snap = out/'source'
    snap.mkdir(parents=True)
    socrel = manifest.parent.relative_to(ROOT)
    ignore_cache = shutil.ignore_patterns('__pycache__', '*.pyc')
    shutil.copytree(manifest.parent, snap/socrel, ignore=ignore_cache)
    for rel in ['rtl/v1', 'rtl/kws', 'generated/abi2', 'generated/stream', 'generated/soc', 'generated/hw']:
        shutil.copytree(ROOT/rel, snap/rel, ignore=ignore_cache)
    for rel in ['scripts/run_kws_soc_compile.py', 'scripts/kws_subprocess.py',
                'scripts/fullsoc/fpnew_xsim_overlay.py']:
        dst = snap/rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT/rel, dst)
    hashes = tree_hashes(snap)
    fpnew_rel = socrel/'rtl/fpnew/src/fpnew_pkg.sv'
    production_fpnew_hash = sha((ROOT/fpnew_rel).read_bytes())
    report = {'status': 'running', 'passed': False, 'functional_execution': False,
              'manifest': args.manifest, 'source_hashes': hashes, 'commands': [],
              'tool_defines': ['XSIM'],
              'compatibility_mode': 'fpnew-analysis-overlay' if args.fpnew_compat_overlay else 'native',
              'xsim_bin': str(args.xsim_bin.resolve()),
              'native_fpnew_sha256': production_fpnew_hash,
              'assertion_scope': 'Existing XSIM guards omit unsupported concurrent assertions; no assertion signoff.'}
    rp = out/'report.json'
    def save():
        rp.write_text(json.dumps(report, indent=2)+'\n')
    def run(tool, opts, timeout=300):
        cmd = [str(args.xsim_bin/(tool+'.bat')), *opts]
        report['commands'].append(cmd)
        log = out/f'{len(report["commands"]):02d}-{tool}.log'
        result = run_logged(cmd, out, timeout, log)
        if result.returncode:
            raise RuntimeError(f'{tool} failed; {log}\n{result.stdout[-4000:]}')
    save()
    try:
        if args.fpnew_compat_overlay:
            report['fpnew_compat_overlay'] = apply_overlay(snap, fpnew_rel, out/'fpnew_overlay')
            hashes = tree_hashes(snap)
            report['source_hashes'] = hashes
            save()
        for index, group in enumerate(groups):
            base = snap/socrel
            selected_files = group['files']
            if args.exclude_unused_tbtools:
                omitted = [f for f in selected_files if f.startswith('rtl/tbtools/')]
                report.setdefault('excluded_testbench_sources', []).extend(omitted)
                selected_files = [f for f in selected_files if f not in omitted]
            if not selected_files:
                continue
            files = [str((base/f).resolve()) for f in selected_files]
            if group['file_type'] == 'vhdl':
                run('xvhdl', ['--2008', *files])
            else:
                opts = ['--sv', '-d', 'XSIM']
                for key, val in group['defines']:
                    opts += ['-d', key if val is None else f'{key}={val}']
                for path in group['incdirs']:
                    opts += ['-i', str((base/path).resolve())]
                # Windows .bat commands have an 8191-character ceiling.
                # Keep source paths in a project file rather than the shell line.
                project = out/f'group-{index+1:02d}.prj'
                project.write_text(''.join(f'sv work "{f.replace(chr(92), chr(47))}"\n' for f in files))
                run('xvlog', [*opts, '-prj', str(project)])
            report['completed_groups'] = index+1
            save()
            print('COMPILED_GROUP', index+1, '/', len(groups), flush=True)
        run('xelab', [args.top, '-s', 'kws_soc_compile', '--debug', 'typical',
                      '--timescale', '1ns/1ps', '-dup_entity_as_module', '--mt', '2'], 600)
        report['status'] = 'elaborated'
        report['elaboration_passed'] = True
    except (RuntimeError, OSError, ValueError) as exc:
        report['status'] = 'failed'
        report['error'] = str(exc)
        print(str(exc), flush=True)
    finally:
        report['immutable_source_verified'] = tree_hashes(snap) == hashes
        report['production_fpnew_unchanged'] = sha((ROOT/fpnew_rel).read_bytes()) == production_fpnew_hash
        save()
        print('REPORT', rp, flush=True)
    return 0 if report['status'] == 'elaborated' else 1


if __name__ == '__main__':
    raise SystemExit(main())
