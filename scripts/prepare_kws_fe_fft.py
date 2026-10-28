"""FFT fixtures: independent Python integer stages, checked against tensor FE."""
import argparse
from datetime import datetime
import json
import random
from pathlib import Path
import sys
import numpy as np
from prepare_kws_fe_rtl import ROOT,TRAIN,MODEL_SHA,sha,emit
sys.path.insert(0,str(ROOT))
from tools.kws_fe_contract import load_tables

def round15(x):
    # Signed floor quotient/remainder, deliberately unlike RTL magnitude path.
    q,r=divmod(x,32768)
    return q+int(r>16384 or (r==16384 and q%2))

def sat32(x): return max(-2147483648,min(2147483647,x))
def butterfly(ar,ai,br,bi,wr,wi):
    rr=round15(br*wr-bi*wi); ri=round15(br*wi+bi*wr)
    return tuple(map(sat32,(ar+rr,ai+ri,ar-rr,ai-ri)))
def pack(r,i): return (int(r)&0xffffffff)|((int(i)&0xffffffff)<<32)

def main():
    ap=argparse.ArgumentParser();ap.add_argument('--base',type=Path);ap.add_argument('--rom-patch',action='store_true');args=ap.parse_args()
    tables,hashes=load_tables(TRAIN/'artifacts/bcresnet_e2e_w8a8_v1/frontend')
    wr=tables['coeff.twiddle_real_q15'];wi=tables['coeff.twiddle_imag_q15']
    if args.rom_patch:
        body='// Frozen serialized Q15 twiddles. Positive unity is 32767.\n'
        for name,values in [('REAL',wr),('IMAG',wi)]:
            body+=f"localparam logic [15:0] TWIDDLE_{name}_Q15 [0:255] = '{{\n"
            body+=',\n'.join('  '+', '.join("16'h%04x"%(int(v)&65535) for v in values[i:i+8]) for i in range(0,256,8))+'\n};\n'
        print('*** Begin Patch\n*** Add File: rtl/kws/frontend/kws_fe_twiddle_table.svh\n'+''.join('+'+line+'\n' for line in body.splitlines())+'*** End Patch');return
    if args.base is None: ap.error('--base required')
    base=args.base.resolve();report=json.loads((base/'report.json').read_text())
    if not report['passed'] or any(sha(base/n)!=h for n,h in report['files'].items()): raise ValueError('base fixture drift')
    if sha(TRAIN/'checkpoints/hw_qat_e2e_w8a8/deploy_best.pth')!=MODEL_SHA: raise ValueError('checkpoint drift')
    import torch
    sys.path.insert(0,str(TRAIN))
    from hw_qat.integer_frontend import FixedPointLogMelFrontend
    torch.set_num_threads(2)
    golden=FixedPointLogMelFrontend(float(tables['metadata.network_input_scale'][0])).eval()
    for key in ('hamming_q15','twiddle_real_q15','twiddle_imag_q15'):
        if getattr(golden,key).reshape(-1).tolist()!=tables['coeff.'+key]: raise ValueError('coefficient drift '+key)
    pcm=np.array([int(s,16) for s in (base/'pcm.mem').read_text().split()],dtype=np.uint16).view(np.int16).reshape(12,16000)
    out=ROOT/'build'/('kws-fe-fft-fixture-'+datetime.now().strftime('%Y%m%d-%H%M%S'));out.mkdir(exist_ok=False)
    cases=[];inputs=[];stages=[];tensor_checks=0
    reverse=[int(f'{k:09b}'[::-1],2) for k in range(512)]
    for wave in range(12):
        with torch.inference_mode(): cap=golden.forward_with_intermediates(torch.from_numpy(pcm[wave].copy())[None,:])
        selected=range(101) if wave in (6,8) else (0,50,100)
        for frame in selected:
            cases.append((wave<<8)|frame)
            window=cap['windowed_pcm16'][0,frame].tolist()
            r=[int(window[k]) for k in reverse];i=[0]*512
            inputs.extend(pack(a,b) for a,b in zip(r,i))
            for stage in range(1,10):
                half=1<<(stage-1);length=half*2;nr=[0]*512;ni=[0]*512
                for block in range(0,512,length):
                    for k in range(half):
                        a=block+k;b=a+half;t=k*(512//length)
                        nr[a],ni[a],nr[b],ni[b]=butterfly(r[a],i[a],r[b],i[b],wr[t],wi[t])
                r,i=nr,ni;stages.extend(pack(a,b) for a,b in zip(r,i))
            if r[:257]!=cap['fft_real_int32'][0,frame].tolist() or i[:257]!=cap['fft_imag_int32'][0,frame].tolist():
                raise ValueError(f'scalar/tensor FFT mismatch {wave}/{frame}')
            tensor_checks+=514
    rng=random.Random(240926);vectors=[]
    extreme=[-2147483648,-2147483647,-32768,-1,0,1,32767,2147483646,2147483647]
    for a in extreme:
        for b in extreme:
            for t in (0,1,64,127,128,192,255): vectors.append((a,b,b,a,wr[t],wi[t]))
    for q in range(-8,9):
        for delta in (-1,0,1):
            for sign in (-1,1): vectors.append((0,0,sign*(q*32768+16384+delta),0,1,0))
    # This detects wrongly saturating rr before adding even.
    vectors.append((-2147483648,0,2147483647,-2147483648,32767,32767))
    for _ in range(2400):
        values=[rng.randrange(-2147483648,2147483648) for _ in range(4)]
        t=rng.randrange(256);vectors.append((*values,wr[t],wi[t]))
    ins=[];outs=[]
    for ar,ai,br,bi,tr,ti in vectors:
        ins.append(pack(ar,ai)|(pack(br,bi)<<64)|((tr&65535)<<128)|((ti&65535)<<144))
        a,b,c,d=butterfly(ar,ai,br,bi,tr,ti);outs.append(pack(a,b)|(pack(c,d)<<64))
    emit(out/'fft_cases.mem',cases,32);emit(out/'fft_input.mem',inputs,64);emit(out/'fft_stages.mem',stages,64)
    emit(out/'bf_input.mem',ins,160);emit(out/'bf_output.mem',outs,128)
    emit(out/'fft_counts.mem',[len(cases),len(vectors)],32);emit(out/'pcm.mem',pcm.flatten(),16)
    result={'passed':True,'scope':'integer FFT numeric fixture, not classification accuracy',
        'checkpoint_sha256':MODEL_SHA,'base_fixture':str(base),'base_report_sha256':sha(base/'report.json'),
        'frames':len(cases),'butterfly_vectors':len(vectors),'tensor_values_checked':tensor_checks,
        'stage_complex_values':len(stages),'tables':hashes,
        'sources':{str(p):sha(p) for p in [Path(__file__),ROOT/'scripts/prepare_kws_fe_rtl.py',ROOT/'tools/kws_fe_contract.py',TRAIN/'hw_qat/integer_frontend.py']},
        'files':{p.name:sha(p) for p in sorted(out.glob('*.mem'))}}
    (out/'report.json').write_text(json.dumps(result,indent=2)+'\n');print(out,flush=True)
if __name__=='__main__': main()
