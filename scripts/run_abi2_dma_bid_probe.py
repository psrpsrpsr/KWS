"""Unapproved wrong-BID recovery characterization, DMA-only with mocked core."""
import argparse
import json
import re
from pathlib import Path
from datetime import datetime, timezone
import sys
import uuid
from run_abi2_uvm import ROOT, DEFAULT_BIN, run_stage, sha256_file, SIM_ERROR_RE


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--baseline', default='docs/verification/abi2_verification_baseline_d11.json')
    parser.add_argument('--smoke', action='store_true')
    args=parser.parse_args()
    work = ROOT / 'build' / ('abi2-dma-bid-probe-' + datetime.now().strftime('%Y%m%d-%H%M%S') + '-' + uuid.uuid4().hex[:8])
    work.mkdir(parents=True)
    sources = [ROOT / p for p in ('generated/abi2/kws_npu_abi2_pkg.sv', 'rtl/kws/compute/abi2_runtime_pkg.sv', 'rtl/v1/abi2_axi/abi2_axi_dma.sv', 'tb/v1/abi2_axi/abi2_axi_dma_bid_probe_tb.sv')]
    baseline = ROOT / args.baseline
    tools = {n: DEFAULT_BIN / (n + '.bat') for n in ('xvlog', 'xelab', 'xsim')}
    inputs = sources + [Path(__file__).resolve(), ROOT/'scripts/run_abi2_uvm.py', baseline] + list(tools.values())
    report = dict(passed=False, scope='UNAPPROVED BID behavior: wrong response retires owner, delayed matching B can complete next job; INPUT_BYTES=24 mock core, not full inference', started_utc=datetime.now(timezone.utc).isoformat(), stages=[], runs=[], sources=[dict(path=str(p), sha256=sha256_file(p)) for p in inputs])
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
        assert all(sha256_file(ROOT/e['path'])==e['sha256'] for e in entries), 'baseline mismatch'
        for name, path in tools.items():
            stage('version_'+name, [str(path),'--version'], True)
        stage('compile', [str(tools['xvlog']),'--sv','--include',str(ROOT),*[str(p) for p in sources]])
        stage('elaborate', [str(tools['xelab']),'abi2_axi_dma_bid_probe_tb','--snapshot','bid_probe','--timescale','1ns/1ps','--mt','off'])
        cases=[(0,0,1)] if args.smoke else [(s,r,c) for s in (0,1) for r in (0,2) for c in (0,1) if not(s and c)]
        for split,resp,core in cases:
            log=stage(f'run_{split}_{resp}_{core}', [str(tools['xsim']),'bid_probe','--R','--onerror','quit','--onfinish','quit','--nosignalhandlers','--sv_seed','1','--testplusarg',f'"SPLIT={split}"','--testplusarg',f'"BRESP={resp}"','--testplusarg',f'"CORE_DONE={core}"'])
            marker=f'BID_RELEASE split={split} resp={resp} core_done={core} detail=24 owner=0 ready=1 terminal=1'
            matches=re.findall(rf'BID_CHARACTERIZATION_PASS split={split} resp={resp} core_done={core} checks=(\d+) stale_b_accepted=1 terminal=2',log)
            ok=log.count(marker)==1 and len(matches)==1 and int(matches[0])>0
            report['runs'].append(dict(split=split,bresp=resp,core_done=core,passed=ok,checks=int(matches[0]) if matches else 0))
            save()
        report['changed_inputs']=[e['path'] for e in report['sources'] if sha256_file(Path(e['path']))!=e['sha256']]
        report['passed']=len(report['runs'])==len(cases) and all(r['passed'] for r in report['runs']) and not report['changed_inputs']
    except Exception as exc:
        report['failure']=str(exc)
        print(exc, flush=True)
    report['finished_utc']=datetime.now(timezone.utc).isoformat()
    save()
    print(json.dumps(report['runs']), flush=True)
    print(('PASS' if report['passed'] else 'FAIL') + ' BID characterization: ' + str(work/'report.json'), flush=True)
    return 0 if report['passed'] else 1


if __name__=='__main__':
    sys.exit(main())
