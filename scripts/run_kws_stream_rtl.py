#!/usr/bin/env python3
"""Snapshot, compile and run stream RTL benches with XSim, one process at a time."""
from __future__ import annotations
import argparse, hashlib, json, re, shutil, subprocess, time, uuid
from pathlib import Path

try:
    from scripts.kws_subprocess import run_logged, freeze_files, tree_hashes
except ModuleNotFoundError:
    from kws_subprocess import run_logged, freeze_files, tree_hashes
ROOT=Path(__file__).resolve().parents[1]
CAF1_ROM = 'generated/stream/kws_stream_caf1_schedule.svh'
VB31_ROM = 'generated/stream/kws_stream_vb31_schedule.svh'
QUIET_TEMPLATE_ROM = 'generated/stream/kws_quiet_template_selected.svh'
QUIET_TEMPLATE_MANIFEST = 'generated/stream/kws_quiet_template_selected.manifest.json'


def default_fixture(*, pcm=False, legacy=False):
    if legacy:
        return Path('build/kws_stream_v1')
    return Path('build/kws_v3/stream_pcm_r2' if pcm else 'build/kws_v3/stream_r1')

def sha(path): return hashlib.sha256(path.read_bytes()).hexdigest()


def validate_schedule_selection(fixture, selected_include, *, legacy=False):
    """Bind the selected ROM to the same schedule/model used by the testbench."""
    import sys
    if str(ROOT) not in sys.path:
        sys.path.insert(0, str(ROOT))
    from tools.compile_kws_stream_schedule import _validate_rtl_schedule, schedule_rom_text
    from tools.kws_stream_common import read_json, require, PROFILE, CAUSAL_PROFILE
    require(not (legacy and selected_include is not None),
            'legacy profile and explicit ROM are mutually exclusive')
    schedule_path = fixture/'stream_schedule.json'
    if not schedule_path.exists():
        require(selected_include is None, "selected RTL schedule requires a fixture stream_schedule.json")
        return None
    schedule = read_json(schedule_path)
    _validate_rtl_schedule(schedule)
    explicit = selected_include is not None
    if not explicit:
        if legacy:
            require(schedule['profile'] == PROFILE, 'legacy profile requires noncausal fixture')
            selected_include = ROOT/'generated/stream/kws_stream_schedule.svh'
        else:
            require(schedule['profile'] == CAUSAL_PROFILE and
                    schedule['source']['model_id'] == 0x56423331 and
                    schedule['source']['program_id'] == 0x56503331,
                    'default is VB31/VP31; use --schedule-include for explicit CAF1 numerical reference')
            selected_include = ROOT/VB31_ROM
    text = selected_include.read_text(encoding='ascii')
    if explicit or not legacy:
        require(text == schedule_rom_text(schedule), "selected ROM differs from regenerated fixture schedule")
    else:
        require(sha(selected_include) == "f4959a58f4a3ba5fd8eecf714dbdd06c20191834133ec62a99146542414cdcc3",
                "legacy ROM changed; use an explicit generated schedule selection")
    require(f"// Schedule SHA256: {schedule['schedule_sha256']}" in text,
            "selected ROM differs from fixture schedule")
    require(f"256'h{schedule['source']['image_sha256']}" in text,
            "selected ROM differs from fixture model image")
    if (fixture/'model/model_manifest.json').exists():
        model = read_json(fixture/'model/model_manifest.json')
        require(model["image_sha256"] == schedule["source"]["image_sha256"] and
                model["image_manifest_sha256"] == schedule["source"]["image_manifest_sha256"],
                "fixture model banks differ from selected schedule image")
    return dict(profile=schedule["profile"], schedule_sha256=schedule["schedule_sha256"],
                image_sha256=schedule["source"]["image_sha256"], include_sha256=sha(selected_include))


def validate_quiet_template_selection(fixture, include, manifest):
    """Bind the chosen hardware template to the same authenticated schedule."""
    from tools.kws_stream_common import read_json, require, CAUSAL_PROFILE

    schedule = read_json(fixture / 'stream_schedule.json')
    receipt = read_json(manifest)
    binding = receipt['binding']
    source = schedule['source']
    require(schedule['profile'] == CAUSAL_PROFILE and receipt['status'] == 'PASS',
            'quiet template requires a passed receipt and a causal schedule')
    require(binding['schedule_sha256'] == schedule['schedule_sha256'] and
            all(binding[key] == source[key] for key in
                ('image_sha256', 'image_manifest_sha256', 'canonical_bundle_sha256',
                 'canonical_manifest_sha256', 'model_id', 'program_id')),
            'quiet template differs from the fixture image or schedule')
    model = schedule['model']
    constants = dict(QUIET_TEMPLATE_NEXT_FRAME=model['first_full_context_input_frame'] + 1,
                     QUIET_TEMPLATE_STATE_WORDS=schedule['allocation']['entries_per_bank'],
                     QUIET_TEMPLATE_GAP_WORDS=model['pool_channels'],
                     QUIET_TEMPLATE_POINTERS=len(schedule['tensors']))
    require(receipt['next_frame'] == constants['QUIET_TEMPLATE_NEXT_FRAME'] and
            receipt['state_bytes'] == 4*constants['QUIET_TEMPLATE_STATE_WORDS'] and
            receipt['gap_bytes'] == 4*constants['QUIET_TEMPLATE_GAP_WORDS'] and
            receipt['next_pointer_words'] == constants['QUIET_TEMPLATE_POINTERS'],
            'quiet template does not match the schedule state geometry')
    include_sha = sha(include)
    require(receipt['files_sha256']['kws_quiet_template.svh'] == include_sha,
            'quiet template include digest differs from the template receipt')
    contents = include.read_text(encoding='ascii')
    for key, value in (('IMAGE', source['image_sha256']), ('SCHEDULE', schedule['schedule_sha256'])):
        require(f"localparam logic [255:0] QUIET_TEMPLATE_{key}_SHA256 = 256'h{value};" in contents,
                f'quiet template ROM {key} identity differs from the fixture')
    require(all(f'localparam int {name} = {value};' in contents for name, value in constants.items()),
            'quiet template ROM constants differ from the fixture')
    return dict(schedule_sha256=binding['schedule_sha256'], image_sha256=binding['image_sha256'],
                include_sha256=include_sha, manifest_sha256=sha(manifest), next_frame=receipt['next_frame'])


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--filelist',default='rtl/kws/stream/files.f')
    p.add_argument('--top',action='append',required=True)
    p.add_argument('--fixture',type=Path,
                   help='Default: V3 stream_r1')
    profile=p.add_mutually_exclusive_group()
    profile.add_argument('--schedule-include',type=Path,
                         help='Override the default VB31 generated ROM')
    profile.add_argument('--legacy-profile',action='store_true',
                         help='Explicit noncausal regression ROM and default fixture')
    p.add_argument('--quiet-template-include',type=Path,
                   help='Explicit quiet state ROM with adjacent template manifest.json')
    p.add_argument('--timeout',type=int,default=1800)
    p.add_argument('--out',type=Path,
                   help='New output directory; a short path avoids Windows snapshot path limits')
    p.add_argument('--seed',type=int,default=1)
    p.add_argument('--macro-profile',choices=('n64_m8','n32_m4'),default='n32_m4')
    p.add_argument('--plusarg',action='append',default=[])
    p.add_argument('--scenarios',type=Path,
                   help='JSON list of {name, plusargs}; compile each top once, then run each reset-isolated scenario')
    p.add_argument('--xsim-bin',default='E:/vivado2021.1/Vivado/2021.1/bin')
    p.add_argument('--compile-only',action='store_true')
    p.add_argument('--include-dir',action='append',default=[],
                   help='Repository-relative include directory; frozen with referenced headers')
    p.add_argument('--define',action='append',default=[],help='Explicit simulator define, recorded in commands')
    args=p.parse_args()
    scenarios=json.loads((ROOT/args.scenarios).read_text()) if args.scenarios else [{'name':'default','plusargs':[]}]
    if not isinstance(scenarios,list) or not scenarios or any(
            not isinstance(x,dict) or not isinstance(x.get('name'),str) or
            not isinstance(x.get('plusargs'),list) or any(not isinstance(v,str) for v in x['plusargs']) for x in scenarios):
        raise ValueError('invalid scenario list')
    fixture=(ROOT/(args.fixture or default_fixture(
        pcm='kws_pcm_stream_tb' in args.top, legacy=args.legacy_profile))).resolve()
    selected=(ROOT/args.schedule_include).resolve() if args.schedule_include else None
    selection=validate_schedule_selection(fixture,selected,legacy=args.legacy_profile)
    quiet_rom=(ROOT/args.quiet_template_include).resolve() if args.quiet_template_include else None
    quiet_manifest=quiet_rom.with_name('manifest.json') if quiet_rom is not None else None
    if any(flag.split('=', 1)[0] == 'KWS_QUIET_TEMPLATE_SELECTED' for flag in args.define):
        p.error('use --quiet-template-include to select and authenticate a quiet template')
    if any(flag.split('=', 1)[0] in ('KWS_STREAM_PROFILE_VQ01','KWS_STREAM_PROFILE_VQ03','KWS_STREAM_PROFILE_VQ04') for flag in args.define):
        p.error('use --schedule-include to select and authenticate the VQ01 schedule')
    quiet_selection=None
    if quiet_rom is not None:
        if selection is None or args.legacy_profile:
            p.error('--quiet-template-include requires a causal fixture schedule')
        quiet_selection=validate_quiet_template_selection(fixture,quiet_rom,quiet_manifest)
    soc_schema=ROOT/'spec/soc/kws_stream_soc_v1.json'
    soc_schema_bytes=None
    candidate_profile=None
    if selected is not None and soc_schema.is_file():
        soc_schema_bytes=soc_schema.read_bytes()
        profiles=json.loads(soc_schema_bytes).get('model_profiles',{})
        profile_key=next((k for k in ('vq01','vq03','vq04') if profiles.get(k,{}).get('MODEL_IMAGE_SHA256')==selection['image_sha256']),None)
        candidate_profile=profiles.get(profile_key)
    select_candidate=(candidate_profile is not None and
                      selection['image_sha256']==candidate_profile['MODEL_IMAGE_SHA256'] and
                      selection['schedule_sha256']==candidate_profile['MODEL_SCHEDULE_SHA256'])
    hardware_schema=ROOT/'spec/hw/kws_macro_profiles.json'
    hardware=None
    if hardware_schema.is_file():
        hardware=json.loads(hardware_schema.read_text())['profiles'][args.macro_profile]
        if selection:
            from tools.kws_abi2_reference import abi
            schedule=json.loads((fixture/'stream_schedule.json').read_text())
            for step in schedule['steps']:
                d=step['descriptor']
                if step['engine']=='CIM' and d['cin']*abi.KERNEL_SIZE_BY_CODE[d['kernel_h_code']]*abi.KERNEL_SIZE_BY_CODE[d['kernel_w_code']]>hardware['n']:
                    raise ValueError('Schedule K exceeds selected Macro at descriptor '+str(step['descriptor_id']))
    out=((ROOT/args.out).resolve() if args.out else
         ROOT/'build'/('kws-stream-rtl-'+time.strftime('%Y%m%d-%H%M%S')+'-'+uuid.uuid4().hex[:8]))
    if out.exists():raise ValueError('output directory already exists: '+str(out))
    snap=out/'source';snap.mkdir(parents=True)
    # Isolated engine/store benches may never include the profile selector.
    # Still freeze the explicitly authenticated ROM before revalidating inputs.
    if selected is not None:
        chosen=snap/'generated/stream/kws_stream_selected_schedule.svh'
        chosen.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(selected,chosen)
    if quiet_rom is not None:
        (snap/QUIET_TEMPLATE_ROM).parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(quiet_rom,snap/QUIET_TEMPLATE_ROM)
        shutil.copy2(quiet_manifest,snap/QUIET_TEMPLATE_MANIFEST)
    sources=[]
    include_dirs=[]
    for rel in args.include_dir:
        path=(ROOT/rel).resolve();path.relative_to(ROOT)
        if not path.is_dir():raise ValueError(f'missing include directory: {rel}')
        include_dirs.append(path)
    def freeze(rel):
        rel=rel.replace('\\','/')
        path=(ROOT/rel).resolve();path.relative_to(ROOT)
        target=snap/rel
        if target.exists(): return
        target.parent.mkdir(parents=True,exist_ok=True)
        try:shutil.copy2(path,target)
        except OSError as exc:
            raise OSError('Cannot freeze source '+str(path)+' to '+str(target)+': '+str(exc)) from exc
        for inc in re.findall(r'`include\s+"([^"]+)"',path.read_text(encoding='utf-8-sig')):
            if inc == QUIET_TEMPLATE_ROM:
                # Conditional include has already been frozen when selected.
                continue
            if inc == 'generated/stream/kws_stream_selected_schedule.svh':
                # Conditional include exists only in an explicit profile build.
                if selected is not None:
                    chosen=snap/inc;chosen.parent.mkdir(parents=True,exist_ok=True)
                    shutil.copy2(selected,chosen)
                continue
            found=ROOT/inc
            if not found.exists(): found=path.parent/inc
            if not found.exists():
                found=next((d/inc for d in include_dirs if (d/inc).is_file()),found)
            freeze(found.relative_to(ROOT).as_posix())
    for line in (ROOT/args.filelist).read_text().splitlines():
        rel=line.strip()
        if not rel or rel.startswith(('#','//')):continue
        if rel not in sources:sources.append(rel);freeze(rel)
    freeze_files(ROOT,snap,[
        'scripts/run_kws_stream_rtl.py','scripts/kws_subprocess.py',
        'scripts/run_kws_stream_validation.py',(ROOT/args.filelist).resolve().relative_to(ROOT).as_posix()])
    if select_candidate:
        schema_rel=soc_schema.relative_to(ROOT).as_posix()
        freeze_files(ROOT,snap,[schema_rel])
        if (snap/schema_rel).read_bytes()!=soc_schema_bytes:
            raise ValueError('VQ01 profile selection changed while freezing inputs')
    if args.scenarios:freeze_files(ROOT,snap,[(ROOT/args.scenarios).resolve().relative_to(ROOT).as_posix()])
    if fixture.is_dir(): shutil.copytree(fixture,out/'fixture')
    if selection != validate_schedule_selection(
            out/'fixture',snap/'generated/stream/kws_stream_selected_schedule.svh' if selected else None,
            legacy=args.legacy_profile):
        raise ValueError('schedule selection changed while freezing inputs')
    if quiet_selection is not None and quiet_selection != validate_quiet_template_selection(
            out/'fixture',snap/QUIET_TEMPLATE_ROM,snap/QUIET_TEMPLATE_MANIFEST):
        raise ValueError('quiet template selection changed while freezing inputs')
    commands=[];report={'source_hashes':tree_hashes(snap),
        'fixture_hashes':tree_hashes(out/'fixture'),
        'schedule_selection':selection,'quiet_template_selection':quiet_selection,
        'macro_profile':args.macro_profile,'macro_configuration':hardware,
        'macro_schema_sha256':sha(hardware_schema) if hardware else None,'seed':args.seed,'runs':[],'passed':False,
        'status':'running'}
    report_path=out/'report.json'
    def save_report():
        report_path.write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    save_report()
    def run(tool,opts,timeout):
        command=[str(Path(args.xsim_bin)/(tool+'.bat')),*opts]
        commands.append(command)
        log=out/(str(len(commands)).zfill(2)+'-'+tool+'.log')
        result=run_logged(command,out,timeout,log)
        if result.returncode: raise RuntimeError(f'{tool} exit {result.returncode}: {log}\n'+result.stdout[-3000:])
        return result.stdout
    try:
        defines=['-d','KWS_STREAM_PROFILE_SELECTED'] if selected is not None else []
        if args.legacy_profile:
            defines=['-d','KWS_STREAM_PROFILE_LEGACY']
        if selection and selection['image_sha256']=='471da8c85136cfe378605ca193ec355638417b87976414cd76b085f0c76af41f':
            defines+=['-d','KWS_STREAM_PROFILE_CAF1']
        if select_candidate:
            defines+=['-d','KWS_STREAM_PROFILE_'+profile_key.upper()]
        defines += ['-d','KWS_MACRO_PROFILE_'+args.macro_profile.upper()]
        if quiet_selection is not None:
            defines+=['-d','KWS_QUIET_TEMPLATE_SELECTED']
        defines += [v for name in args.define for v in ('-d',name)]
        include_opts=[v for d in include_dirs for v in ('-i',str(snap/d.relative_to(ROOT)))]
        # Keep the source list out of Windows' 8191-character .bat command limit.
        project=out/'sources.prj'
        project.write_text(''.join(f'sv work "{(snap/s).as_posix()}"\n' for s in sources),encoding='utf-8',newline='\n')
        run('xvlog',['--sv',*defines,'-i',str(snap),*include_opts,'-prj',str(project)],300)
        for top in args.top:
            run('xelab',[top,'-s',top+'_snapshot','--debug','typical','--timescale','1ns/1ps','--mt','2'],600)
            if args.compile_only:
                report['runs'].append({'top':top,'compiled':True,'executed':False});continue
            for scenario in scenarios:
                plusargs=['FIXTURE='+str(out/'fixture').replace('\\','/'),'FIXTURE_DIR='+str(out/'fixture').replace('\\','/'),'SEED='+str(args.seed),*args.plusarg,*scenario['plusargs']]
                text=run('xsim',[top+'_snapshot','-runall','--onerror','quit','--onfinish','quit','--nosignalhandlers',*[v for a in plusargs for v in ('-testplusarg','"'+a+'"')]],args.timeout)
                marker=top+' PASS'
                if marker not in text or re.search(r'(?im)^\s*(fatal|error):|\$fatal',text):raise RuntimeError(f'{top}/{scenario["name"]}: missing PASS or simulator failure\n'+text[-3000:])
                report['runs'].append({'top':top,'scenario':scenario['name'],'plusargs':scenario['plusargs'],'compiled':True,'executed':True,'pass_marker':marker})
                save_report()
                print('[PASS]',top,scenario['name'],flush=True)
        report['passed']=True
        report['status']='compiled' if args.compile_only else 'passed'
        if args.compile_only: report['passed']=False
    except KeyboardInterrupt:
        report['status']='interrupted';report['error']='KeyboardInterrupt'
    except (OSError,ValueError,RuntimeError,subprocess.TimeoutExpired) as exc:
        report['status']='failed';report['error']=str(exc);print('[FAIL]',exc,flush=True)
    finally:
        report['commands']=commands
        report['processes']=[json.loads(path.read_text(encoding='utf-8'))
                             for path in sorted(out.glob('*.command.json'))]
        try:
            if tree_hashes(snap) != report['source_hashes'] or tree_hashes(out/'fixture') != report['fixture_hashes']:
                raise ValueError('frozen source/model/fixture changed during run')
        except OSError as exc:
            report['error']=str(exc);report['status']='failed'
        except ValueError as exc:
            report['error']=str(exc);report['status']='failed'
        if report['status'] not in ('passed','compiled'): report['passed']=False
        save_report()
        print('REPORT',report_path,flush=True)
    return 130 if report['status']=='interrupted' else 0 if report['status'] in ('passed','compiled') else 1

if __name__=='__main__':raise SystemExit(main())
