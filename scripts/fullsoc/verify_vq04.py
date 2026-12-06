"""Stage selected VQ04 whole-SoC regressions and their independent reference events."""
import json
import hashlib
import tarfile
from pathlib import Path
import sys
import numpy as np
import torch
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.fullsoc.prepare_vq03_fullsoc import prepare
from scripts.research import firstword_r6 as r
from scripts.research.verify_kws_220_firmware import verify
OUT=ROOT/'build/str_e24'
DOC=ROOT/'docs/verification/kws_e24_rtl'
FRESH=ROOT/'build/firstword_session25/blind'
OLD=ROOT/'build/firstword_epoch20/blind'

def read(p):
    return json.loads(p.read_bytes())

def save(p,data):
    p.write_text(json.dumps(data,indent=2)+'\n')

def source_cases(name):
    return {w['source']:w for w in read(ROOT/f'docs/verification/firstword_session25/blind_{name}_cases.json')}

def prepare_system():
    if (OUT/'system').exists():
        raise FileExistsError('Stage whole-SoC projects into a fresh system directory')
    parent=source_cases('220'); new=source_cases('full')
    flips={}
    for name,gain in [('gain',True),('loss',False)]:
        flips[name]=next(w['id'] for k,w in new.items() if (w['status']=='first_correct_ontime')==gain and (parent[k]['status']=='first_correct_ontime')!=gain)
    model=r.engine(OUT/'candidate')
    quiet=np.array(model.template['fe_quiet_feature'],np.int8)
    refs={}
    for name in ('on','off','acceptance','wrong','missing','gain','loss'):
        dest=OUT/'system'/name
        prepare(dest,OUT,'acceptance' if name=='acceptance' else 'live',OUT,'vq04')
        mode=name in ('wrong','missing','gain','loss')
        samples=55360
        if mode:
            directory=FRESH if name in flips else ROOT/'build/vq01_expanded_r5/data'
            rows=read(directory/'holdout_manifest.json')['cases']
            i=next(j for j,w in enumerate(rows) if w['id']==flips[name]) if name in flips else {'wrong':373,'missing':46}[name]
            with np.load(directory/'holdout.npz') as z:
                samples=rows[i]['pcm_samples'];pcm=z['pcm'][i,:samples];n=int(z['lengths'][i]);x=z['features'][i,:,:n]
            assert hashlib.sha256(pcm.astype('<i2').tobytes()).hexdigest()==rows[i]['pcm_sha256']
            y=model.evaluate(x,r.fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240),strategy='template',template_feature=quiet)
            events=r.r4.decode(y['logits'].T,y['valid'],np.arange(n),r.RULE)
            refs[name]=dict(case=rows[i]['id'],frames=np.flatnonzero(y['valid']).tolist(),n=n,events=[[int(j),int(k)] for j,k in events])
            (dest/'fixture/pcm_fixture/pcm.mem').write_text(''.join('%04x\n'%int(v) for v in pcm.view(np.uint16)),encoding='ascii')
        bench=dest/'scripts/fullsoc/build_testbench.py'
        s=(ROOT/'scripts/fullsoc/build_testbench.py').read_text().replace('55360',str(samples)).replace('55359',str(samples-1))
        if name!='acceptance':
            s=s.replace('serial_slots>=110720 && cpu_records>=229',f'serial_slots>={2*(samples+3200)}')
        bench.write_text(s,newline='\n')
        runner=dest/'scripts/fullsoc/run_questa.py'
        runner.write_text((ROOT/'scripts/fullsoc/run_questa.py').read_text().replace('args.samples != 55360','args.samples != '+str(samples)),newline='\n')
        trace=dest/'tb/v1/soc/fullsoc/vq03_cpu_trace.svh'
        body=(ROOT/'tb/v1/soc/fullsoc/vq03_cpu_trace.svh').read_text()
        if mode:
            body=body.replace('  `undef VNPU','  always @(posedge npu_soc_clk_o) if(npu_soc_rst_no && `VNPU.logits_valid && `VNPU.logits_ready && `VNPU.logits_last) $display("SCORE_FRAME %0d",`VNPU.logits_window);\n  `undef VNPU')
        if name in ('on','off'):
            body=body.replace('  `undef VNPU',(ROOT/'tb/v1/soc/fullsoc/vq03_bank_counts.svh').read_text()+'\n  `undef VNPU')
        trace.write_text(body,newline='\n')
        if name=='off':
            path=dest/'soc/pulp_npu_v2/sim.json'; groups=read(path)
            for group in groups: group['defines']=[v for v in group['defines'] if v[0]!='KWS_PULP_QUIET_ENABLE']
            save(path,groups)
        (dest/'samples').write_text(str(samples))
    save(DOC/'case_reference.json',refs)
    with tarfile.open(OUT/'system.tgz','w:gz') as tar:
        for folder in (OUT/'system').iterdir(): tar.add(folder,arcname=folder.name)

def quality():
    import subprocess
    exe=OUT/'replay.exe'
    subprocess.run(['gcc','-std=c99','-O2','-Wall','-Wextra','-Werror','-DKWS_MODEL_VQ04','-Isw/include','tests/firmware/kws_command_replay.c','sw/kws_stream_host.c','sw/kws_soc_driver.c','-o',str(exe)],check=True)
    model=r.engine(OUT/'candidate')
    quiet=np.array(model.template['fe_quiet_feature'],np.int8)
    out={}
    for name,folder,expected in [('fresh',FRESH,284),('prior',OLD,844)]:
        arrays,rows,_=r.f.frames.read_fold(folder,'holdout')
        cases=[];metrics=[]
        for i,row in enumerate(rows):
            n=arrays['lengths'][i];x=arrays['features'][i,:,:n];t=arrays['times'][:n]
            y=model.evaluate(x,r.fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240),strategy='template',template_feature=quiet)
            scores=y['logits'].T;valid=y['valid'];cases.append((scores,valid))
            events=r.r4.decode(scores,valid,t,r.RULE)
            metrics.append(r.ev.sc.score_prepared(r.ev.sc.prepare_session(row,t,1000),events))
        z=r.ev.sc.summarize(metrics)
        assert z['first_correct_ontime']==expected
        if name=='prior':assert z['oov_with_event']==385
        stats,_=verify(cases,exe)
        out[name]=dict(metrics=z,c_vs_python=stats);save(DOC/'quality.json',out)
    print(out)

if __name__=='__main__':
    torch.set_num_threads(1)
    {'stage':prepare_system,'quality':quality}[sys.argv[1]]()
