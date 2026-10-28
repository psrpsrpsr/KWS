"""Characterize late-RLAST RID handling; not an approved recovery acceptance test."""
import json
import re
from pathlib import Path
from datetime import datetime, timezone
import sys
import uuid
from run_abi2_uvm import ROOT, DEFAULT_BIN, run_stage, sha256_file, SIM_ERROR_RE


def main():
    work = ROOT / 'build' / ('abi2-dma-late-id-' + datetime.now().strftime('%Y%m%d-%H%M%S') + '-' + uuid.uuid4().hex[:8])
    work.mkdir(parents=True)
    sources = [ROOT / p for p in ('generated/abi2/kws_npu_abi2_pkg.sv', 'rtl/kws/compute/abi2_runtime_pkg.sv', 'rtl/v1/abi2_axi/abi2_axi_dma.sv', 'tb/v1/abi2_axi/abi2_axi_dma_late_id_probe_tb.sv')]
    baseline = ROOT / 'docs/verification/abi2_verification_baseline_d07.json'
    tools = {n: DEFAULT_BIN / (n + '.bat') for n in ('xvlog', 'xelab', 'xsim')}
    inputs = sources + [Path(__file__).resolve(), ROOT/'scripts/run_abi2_uvm.py', baseline] + list(tools.values())
    report = dict(passed=False, scope='UNAPPROVED CHARACTERIZATION: late RID ownership; DMA-only, mocked core, no UVM or full inference', started_utc=datetime.now(timezone.utc).isoformat(), stages=[], runs=[], sources=[dict(path=str(p), sha256=sha256_file(p)) for p in inputs])
    def save():
        (work/'report.json').write_text(json.dumps(report, indent=2)+'\n', encoding='utf-8')
    def stage(name, cmd, version=False):
        item, log = run_stage(cmd, work, name, 180)
        report['stages'].append(item)
        save()
        if item['timeout'] or item['exit_code'] not in ((0,1) if version else (0,)) or SIM_ERROR_RE.search(log):
            raise RuntimeError(name + ': ' + log[-3000:])
        if version and 'v2021.1' not in log:
            raise RuntimeError('unexpected tool version')
        return log
    print(work, flush=True)
    try:
        entries=json.loads(baseline.read_text())['files']
        assert all(sha256_file(ROOT/e['path'])==e['sha256'] for e in entries), 'D07 baseline mismatch'
        for name, path in tools.items():
            stage('version_'+name, [str(path),'--version'], True)
        stage('compile', [str(tools['xvlog']),'--sv','--include',str(ROOT),*[str(p) for p in sources]])
        stage('elaborate', [str(tools['xelab']),'abi2_axi_dma_late_id_probe_tb','--snapshot','late_id_probe','--timescale','1ns/1ps','--mt','off'])
        for rid in (0,1):
            for first in (0,1):
                log=stage(f'run_{rid}_{first}', [str(tools['xsim']),'late_id_probe','--R','--onerror','quit','--onfinish','quit','--nosignalhandlers','--sv_seed','1','--testplusarg',f'"LATE_ID={rid}"','--testplusarg',f'"FIRST_RESP={first}"'])
                markers=[f'LATE_ID_HOLD rid={rid} first_resp={first} busy=1 owner=1 ready=0 terminal=1',f'LATE_ID_RELEASE rid={rid} first_resp={first} busy=0 owner=0 ready=1 terminal=1',f'LATE_ID_NEXT rid={rid} first_resp={first} accepted=1 data_forwarded=1']
                matches=re.findall(rf'LATE_ID_CHARACTERIZATION_PASS rid={rid} first_resp={first} checks=(\d+) terminal=1',log)
                ok=all(log.count(m)==1 for m in markers) and len(matches)==1 and int(matches[0])>0
                report['runs'].append(dict(rid=rid, first_resp=first, passed=ok, checks=int(matches[0]) if matches else 0))
                save()
        report['changed_inputs']=[e['path'] for e in report['sources'] if sha256_file(Path(e['path']))!=e['sha256']]
        report['passed']=len(report['runs'])==4 and all(r['passed'] for r in report['runs']) and not report['changed_inputs']
    except Exception as exc:
        report['failure']=str(exc)
        print(exc, flush=True)
    report['finished_utc']=datetime.now(timezone.utc).isoformat()
    save()
    print(json.dumps(report['runs']), flush=True)
    print(('PASS' if report['passed'] else 'FAIL') + ' characterization: ' + str(work/'report.json'), flush=True)
    return 0 if report['passed'] else 1


if __name__=='__main__':
    sys.exit(main())
