"""Measure installed XSim coverage capabilities; retained independent metric probes."""
import argparse
import json
from datetime import datetime
from pathlib import Path
from run_abi2_uvm import ROOT, TB, DEFAULT_BIN, run_stage, source_inventory

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--report',action='store_true',help='Explicitly retry xcrg; known access violation on this installation')
    args=parser.parse_args()
    work=ROOT/'build'/('abi2-codecov-probe-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    work.mkdir(parents=True, exist_ok=False)
    report={'scope':'tool capability probe only, not NPU coverage', 'metrics':{}, 'stages':[]}
    src=TB/'probe/abi2_code_coverage_probe.sv'
    report['sources']=source_inventory([src,Path(__file__)],[])
    def run(cmd,cwd,label):
        s,log=run_stage(cmd,cwd,label,120); report['stages'].append(s); return s,log
    for tool in ('xelab','xsim','xcrg'):
        run([str(DEFAULT_BIN/(tool+'.bat')),'-help'],work,tool+'_help')
    for metric,flag in [('statement','s'),('branch','b'),('toggle','t'),('fsm','f')]:
        cwd=work/metric; cwd.mkdir()
        row={'flag':flag,'status':'not_measured'};report['metrics'][metric]=row
        s,log=run([str(DEFAULT_BIN/'xvlog.bat'),'--sv',str(src)],cwd,'compile')
        if s['exit_code']: row['status']='compile_failed';continue
        s,log=run([str(DEFAULT_BIN/'xelab.bat'),'abi2_code_coverage_probe','--snapshot','probe',
                   '--mt','off','--cc_type',flag,'--cc_dir',str(cwd),'--cc_db','probe'],cwd,'elaborate')
        if s['exit_code']: row['status']='elaboration_rejected';row['diagnostic']=log[-3000:];continue
        if 'is invalid. Code Coverage is not enabled' in log:
            row['status']='unsupported';row['diagnostic']=log;continue
        tcl=cwd/'coverage.tcl'
        tcl.write_text('run all\nwrite_xsim_coverage -cov_db_dir {'+cwd.as_posix()+'} -cov_db_name probe\nquit\n')
        s,log=run([str(DEFAULT_BIN/'xsim.bat'),'probe','--tclbatch',tcl.as_posix(),'--onfinish','stop','--nosignalhandlers'],cwd,'simulate')
        row['simulation_passed']=s['exit_code']==0 and 'ABI2_CODE_COVERAGE_PROBE_PASS' in log
        if args.report:
            # This Python process and its children only; no OS-wide setting.
            import ctypes,os
            if os.name=='nt': ctypes.windll.kernel32.SetErrorMode(0x0001|0x0002)
            s,log=run([str(DEFAULT_BIN/'xcrg.bat'),'-cc_dir',cwd.as_posix(),'-cc_db','probe',
                       '-cc_report',(cwd/'html').as_posix()],cwd,'report')
            row['report_exit']=s['exit_code']
        row['databases']=source_inventory(list(cwd.glob('xsim.codeCov/*/xsim.CCInfo')),[])
        row['status']='database_collected' if row['simulation_passed'] and row['databases'] else 'collection_failed'
        row['percentage']=None
    (work/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    print(work/'report.json')
if __name__=='__main__': main()
