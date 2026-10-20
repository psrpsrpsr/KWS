"""Check exported golden and the proposed sparse/serial arithmetic mapping."""
import hashlib
import json
from pathlib import Path
import sys
from datetime import datetime
ROOT=Path(__file__).resolve().parents[1]
TRAIN=Path(r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main")
OUT=ROOT/'build'/('frontend-structure-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
OUT.mkdir()
sys.path.insert(0,str(TRAIN))
import torch
torch.set_num_threads(2)
from hw_qat.export_hw import load_bundle
from hw_qat.evaluate_integer import load_and_compile_integer
from hw_qat.integer_frontend import FixedPointLogMelFrontend

def rne(v,s):
    a=abs(v); q,r=divmod(a,1<<s)
    if s and (r>(1<<(s-1)) or (r==(1<<(s-1)) and q&1)): q+=1
    return -q if v<0 else q

report={'passed':False,'script_sha256':hashlib.sha256(Path(__file__).read_bytes()).hexdigest()}
try:
    bundle=load_bundle(TRAIN/'artifacts/bcresnet_e2e_w8a8_v1/golden',verify_hashes=True)
    meta=bundle.manifest['metadata']; tensors=bundle.tensors
    compiled,_=load_and_compile_integer(TRAIN/'checkpoints/hw_qat_e2e_w8a8/deploy_best.pth',TRAIN/'bcresnet_v1_tau1.0_best_1118.pth')
    fe=FixedPointLogMelFrontend(float(compiled.input_quant.scale)).eval()
    pcm=tensors['raw.pcm16']
    with torch.inference_mode():
        captures=fe.forward_with_intermediates(pcm)
        for record in meta['frontend_captures']:
            assert torch.equal(captures[record['source_capture']],tensors[record['tensor']]),record
        logits,nodes=compiled.run_int8(captures['network_input_int8'],capture=True)
        for record in meta['network_node_captures']:
            assert torch.equal(nodes[record['node']],tensors[record['tensor']]),record
        assert torch.equal(logits,tensors['network.logits_int8'])
    report['golden_recomputed']={'samples':int(pcm.shape[0]),'frontend_boundaries':len(meta['frontend_captures']),'network_boundaries':len(meta['network_node_captures']),'logits_equal':True}
    twr=fe.twiddle_real_q15.tolist(); twi=fe.twiddle_imag_q15.tolist(); win=fe.hamming_q15.tolist()
    mel=fe.mel_q15.tolist(); lut=fe.log_mantissa_lut_q20.tolist()
    sparse=[[(m,c) for m,c in enumerate(row) if c] for row in mel]
    report['sparse_mel']={'terms_per_frame':sum(map(len,sparse)),'max_terms_per_bin':max(map(len,sparse))}
    checked=0
    # Independent scalar arithmetic and address schedule, with exported PCM inputs.
    for n in (0,1,7,19):
        samples=pcm[n].reshape(-1).tolist()
        for t in (0,50,100):
            x=[]
            for k in range(480):
                j=160*t+k-256
                addr=-j if j<0 else (31998-j if j>=16000 else j)
                x.append(max(-32768,min(32767,rne(samples[addr]*win[k],15))))
            x.extend([0]*32)
            real=[x[int(f'{i:09b}'[::-1],2)] for i in range(512)]; imag=[0]*512
            for stage in range(1,10):
                length=1<<stage; half=length//2
                for base in range(0,512,length):
                    for k in range(half):
                        a=base+k; b=a+half; j=k*(512//length)
                        rr=rne(real[b]*twr[j]-imag[b]*twi[j],15)
                        ri=rne(real[b]*twi[j]+imag[b]*twr[j],15)
                        ar,ai=real[a],imag[a]
                        real[a],real[b]=ar+rr,ar-rr
                        imag[a],imag[b]=ai+ri,ai-ri
            assert real[:257]==captures['fft_real_int32'][n,t].tolist()
            assert imag[:257]==captures['fft_imag_int32'][n,t].tolist()
            acc=[0]*40
            for k in range(257):
                power=real[k]**2+imag[k]**2
                for m,c in sparse[k]:
                    # Two unsigned 32-bit limb products, full precision before sum.
                    product=(power&0xffffffff)*c+((power>>32)*c<<32)
                    assert product==power*c
                    acc[m]+=product
            assert acc==captures['mel_acc_q15_int64'][n,t].tolist()
            codes=[]
            for value in acc:
                v=value+int(fe.epsilon_mel_q45); e=v.bit_length()-1
                normalized=v>>(e-12) if e>=12 else v<<(12-e)
                ln=e*int(fe.ln2_q20)+lut[normalized-4096]-int(fe.mel_log_denominator_q20)
                q=rne(ln*int(fe.output_multiplier),int(fe.output_shift))
                codes.append(max(-128,min(127,q)))
            assert codes==captures['network_input_int8'][n,0,:,t].tolist()
            checked+=1
    report['independent_scalar_mapping']={'frames':checked,'butterflies':checked*2304,'a8_values':checked*40,'passed':True}
    from hw_qat.data import DeterministicSpeechCommands
    from hw_qat.evaluate import default_split_root
    names={}
    for split in ('train','valid','test'):
        ds=DeterministicSpeechCommands(default_split_root(1,split),seed=0,version=1)
        # Keywords only: synthetic silence/unknown balancing is a separate audit issue.
        names[split]={(label,p.name) for p,label in zip(ds.paths,ds.labels) if label>=2}
    report['keyword_label_and_filename_overlap']={a+'_'+b:len(names[a]&names[b]) for a,b in (('train','valid'),('train','test'),('valid','test'))}
    report['passed']=True
except Exception as exc:
    report['error']=repr(exc)
    import traceback; traceback.print_exc()
(OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
print(OUT/'report.json');print(json.dumps(report,indent=2))
sys.exit(0 if report['passed'] else 1)
