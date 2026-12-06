"""Check VQ04 release, actual RTL rows, SoC events, timing and SRAM bank accesses."""
from pathlib import Path
import json,hashlib,re,sys
import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[2]))
from scripts.fullsoc.verify_vq04 import ROOT,OUT,DOC,read,save
from scripts.fullsoc.measure_vq03_cpu import analyze
from scripts.fullsoc.report_vq03_phase35 import KEYS
from scripts.research.verify_kws_220_firmware import rtl_trace,verify
from scripts.run_kws_stream_rtl import validate_quiet_template_selection

def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()

def assets():
    checks={}
    for name in ('candidate','fixture'):
        def tree(folder):return {p.relative_to(folder).as_posix():sha(p) for p in folder.rglob('*') if p.is_file()}
        original=tree(OUT/name); rebuilt=tree(OUT/'reexport'/name)
        assert original==rebuilt
        checks[name]=len(original)
    old=ROOT/'build/str220/candidate/stream/quiet_template'
    try:
        validate_quiet_template_selection(OUT/'fixture',old/'kws_quiet_template.svh',old/'manifest.json')
    except ValueError as e:
        checks['rejected_vq03_template']=str(e)
    else:raise AssertionError('old template accepted')
    checks['binding']=read(OUT/'candidate/candidate.json')['binding']
    save(DOC/'assets.json',checks)

def axi():
    folder=OUT/'axi_release'
    case,pubs,notified,notices=rtl_trace(folder/'03-xsim.log')
    expected=OUT/'fixture'
    def codes(file):return [int(v,16) for v in (expected/file).read_text().split()]
    frames=np.flatnonzero(case[1])
    assert list(frames)==codes('quiet_pcm_windows.mem')
    assert case[0][frames].tobytes()==bytes(codes('quiet_pcm_logits.mem'))
    wake=read(expected/'quiet_pcm_manifest.json')['first_wake_frame']
    batches=np.unique(notified,return_counts=True)[1].tolist()
    result, events=verify([case],OUT/'replay.exe',[batches])
    assert [(frame,k) for _,frame,k in events]==[(v['frame'],v['label']) for v in read(OUT/'reference.json')['events']]
    save(DOC/'axi.json',dict(scores=int(frames.size*12),from_wake_scores=int((frames>=wake).sum()*12),wake=wake,wake_scores=case[0][wake].tolist(),mismatches=0,events=events,batch_sizes=batches,c_vs_python=result,log_sha256=sha(folder/'03-xsim.log')))

def system():
    sums={}; hashes={}; checks={}
    ref=read(OUT/'reference.json')
    for name in ('on','off','acceptance','wrong','missing','gain','loss'):
        folder=OUT/'logs_r2'/name
        report=read(folder/'report.json')
        raw=folder/'run.log'
        assert report['passed'] and sha(raw)==report['artifact_sha256']['run.log']
        assert report['execution_input_sha256']['firmware.srec']==sha(OUT/('firmware' if name=='acceptance' else 'live')/'firmware.srec')
        assert report['fixture_sha256']['pcm_fixture/pcm.mem']==sha(OUT/'system'/name/'fixture/pcm_fixture/pcm.mem')
        assert (report['irq_batch'],report['irq_timeout'],report['ring_slots'])==(10,1228800,32)
        hashes[name]=dict(log=sha(raw),compile=report['compile_identity']['fingerprint'])
        if name in ('on','acceptance'):
            save(DOC/f'timing_{name}.json',analyze(folder,ref))
        text=raw.read_text(errors='replace')
        if name in ('on','off'):
            rows=[tuple(map(int,m.split())) for m in re.findall(r'^# BANK (.*)$',text,re.M)]
            rows=[row for row in rows if row[0]<345]
            assert [row[0] for row in rows]==[j for j in range(345) if name=='off' or not 267<=j<283]
            data=np.array(rows)
            sums[name]=dict(zip(KEYS,(int(v) for v in data[:,1:].sum(0))))
            if name=='on':assert data[data[:,0]==283,3].item()==9676
        else:
            if name=='acceptance':continue
            target=read(DOC/'case_reference.json')[name]
            frames=[int(v) for v in re.findall(r'^# SCORE_FRAME (\d+)',text,re.M) if int(v)<target['n']]
            events=[[int(f),int(k)] for k,f in re.findall(r'^# SEG CMD \d+ (\d+) (\d+)',text,re.M) if int(f)<target['n']]
            assert frames==target['frames'] and events==target['events'],name
            checks[name]=dict(case=target['case'],events=events,frames=len(frames))
    diff={k:sums['off'][k]-sums['on'][k] for k in KEYS}
    assert sums['on']['restore_write8']==9676 and sums['off']['restore_write8']==0
    save(DOC/'system.json',dict(hashes=hashes,cases=checks,bank_ops=sums,saved=diff,net_saved=sum(diff[k] for k in KEYS[:6])))

if __name__=='__main__':
    {'assets':assets,'axi':axi,'system':system}[sys.argv[1]]()
