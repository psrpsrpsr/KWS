"""Compile the real observer and test recovery plus generation bookkeeping only."""
import ctypes
import argparse
import json
import os
import re
from datetime import datetime
from pathlib import Path
from run_abi2_uvm import ROOT, TB, DEFAULT_BIN, run_stage, source_inventory


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--stage-timeout',type=int,default=600)
    parser.add_argument('--resume-work-dir',type=Path,
                        help='Recheck a prior probe directory only after its processes have finished.')
    args=parser.parse_args()
    if args.stage_timeout<=0: parser.error('stage timeout must be positive')
    if args.resume_work_dir:
        work=args.resume_work_dir.resolve()
        if (not work.is_relative_to((ROOT/'build').resolve()) or
                not work.name.startswith('abi2-functional-recovery-probe-') or
                not (work/'compile.log').is_file()):
            parser.error('resume requires an existing functional probe directory under build')
    else:
        work=ROOT/'build'/('abi2-functional-recovery-probe-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
        work.mkdir(exist_ok=False)
    if os.name=='nt':
        ctypes.windll.kernel32.SetErrorMode(3)
    uvm=DEFAULT_BIN.parent/'data/system_verilog/uvm_1.2'
    inc=[ROOT,TB,TB/'pkg',TB/'agents/memory',TB/'tests/memory',uvm]
    manifest=TB/'w3/files.f'
    sources=[ROOT/line for line in manifest.read_text().splitlines()
             if line and not line.startswith('#') and not line.endswith('/abi2_uvm_w3_top.sv')]
    sources.append(TB/'probe/abi2_functional_recovery_probe.sv')
    report=dict(scope='observer unit only; synthetic events must not enter DUT coverage',passed=False,stages=[])
    report['rechecked_existing_work_dir']=bool(args.resume_work_dir)
    report['sources']=source_inventory(sources+[manifest,Path(__file__)],inc)
    compile_command=[str(DEFAULT_BIN/'xvlog.bat'),'--sv','--uvm_version','1.2','-L','uvm']
    for directory in inc:
        compile_command+=['--include',str(directory)]
    compile_command+=[str(source) for source in sources]
    commands=[('compile',compile_command),
              ('elaborate',[str(DEFAULT_BIN/'xelab.bat'),'abi2_functional_recovery_probe','--snapshot','probe',
                            '--timescale','1ns/1ps','--uvm_version','1.2','-L','uvm','--mt','off']),
              ('simulate',[str(DEFAULT_BIN/'xsim.bat'),'probe','--runall','--onfinish','quit','--nosignalhandlers'])]
    for name,command in commands:
        label=name+'_recheck' if args.resume_work_dir else name
        stage,log=run_stage(command,work,label,args.stage_timeout)
        report['stages'].append(stage)
        if stage['exit_code']!=0 or stage['timeout']:
            break
        if name=='simulate':
            report['passed']=bool(re.search(r'^ABI2_FUNCTIONAL_RECOVERY_PROBE_PASS checks=24 scope=observer_unit_not_DUT_coverage$',log,re.M))
    report['source_hashes_unchanged']=source_inventory(sources+[manifest,Path(__file__)],inc)==report['sources']
    report['passed'] &= report['source_hashes_unchanged']
    (work/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    print(work/'report.json')
    return 0 if report['passed'] else 1


if __name__=='__main__':
    raise SystemExit(main())
