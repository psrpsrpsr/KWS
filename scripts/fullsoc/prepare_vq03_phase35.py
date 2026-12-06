"""Stage verification-only SoC stimulus/monitors against the frozen R2 live image."""
import argparse, hashlib, json, shutil, sys, tarfile
from pathlib import Path
import numpy as np
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.fullsoc.prepare_vq03_fullsoc import prepare


def stage(out):
    archive=ROOT/'build/vq01_expanded_r5/data'
    manifest=json.loads((archive/'holdout_manifest.json').read_text())['cases']
    original=ROOT/'build/str220/fixture'
    selected={'wrong':373,'missing':46,'on':None,'off':None}
    with np.load(archive/'holdout.npz') as z:
        waves=z['pcm']
    frozen=ROOT/'build/vq03_fullsoc2/r2_fw'
    for name,i in selected.items():
        p=out/name
        prepare(p,ROOT/'build/str220','live',frozen)
        if i is None:
            samples=55360
        else:
            row=manifest[i];samples=row['pcm_samples'];pcm=waves[i,:samples]
            assert hashlib.sha256(pcm.astype('<i2').tobytes()).hexdigest()==row['pcm_sha256']
            (p/'fixture/pcm_fixture/pcm.mem').write_text(''.join('%04x\n'%int(x) for x in pcm.view(np.uint16)),encoding='ascii')
        bench=p/'scripts/fullsoc/build_testbench.py'
        s=bench.read_text().replace('55360',str(samples)).replace('55359',str(samples-1))
        s=s.replace('serial_slots>=110720 && cpu_records>=229',f'serial_slots>={2*(samples+3200)}')
        bench.write_text(s)
        runner=p/'scripts/fullsoc/run_questa.py'
        runner.write_text(runner.read_text().replace('args.samples != 55360','args.samples != '+str(samples)))
        trace=p/'tb/v1/soc/fullsoc/vq03_cpu_trace.svh'
        s=trace.read_text().replace('  `undef VNPU','''  always @(posedge npu_soc_clk_o)
    if(npu_soc_rst_no && `VNPU.logits_valid && `VNPU.logits_ready && `VNPU.logits_last)
      $display("SCORE_FRAME %0d",`VNPU.logits_window);
  `undef VNPU''')
        if i is None:
            s=s.replace('  `undef VNPU',(ROOT/'tb/v1/soc/fullsoc/vq03_bank_counts.svh').read_text()+'\n  `undef VNPU')
        trace.write_text(s)
        if name=='off':
            f=p/'soc/pulp_npu_v2/sim.json';groups=json.loads(f.read_text())
            for g in groups:g['defines']=[x for x in g['defines'] if x[0]!='KWS_PULP_QUIET_ENABLE']
            f.write_text(json.dumps(groups))
        assert hashlib.sha256((p/'fixture/firmware.srec').read_bytes()).hexdigest()==json.loads((frozen/'live/firmware.json').read_text())['srec_sha256']
        (p/'samples').write_text(str(samples))
    with tarfile.open(out/'inputs.tgz','w:gz') as t:
        for name in selected:t.add(out/name,arcname=name)

if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('out',type=Path);stage(parser.parse_args().out.resolve())
