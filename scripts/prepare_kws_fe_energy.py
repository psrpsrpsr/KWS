"""Frozen POWER/Mel fixtures: dense integer reference, never DUT-derived."""
import argparse,json,random,shutil,sys
from datetime import datetime
from pathlib import Path
import numpy as np
from prepare_kws_fe_rtl import ROOT,TRAIN,MODEL_SHA,sha,emit
sys.path.insert(0,str(ROOT))
from tools.kws_fe_contract import load_tables,range_proof

def main():
    ap=argparse.ArgumentParser();ap.add_argument('--base',type=Path);ap.add_argument('--rom-patch',action='store_true');args=ap.parse_args()
    tables,hashes=load_tables(TRAIN/'artifacts/bcresnet_e2e_w8a8_v1/frontend');mel=tables['coeff.mel_q15']
    terms=[(k,b,mel[k*40+b]) for k in range(257) for b in range(40) if mel[k*40+b]]
    assert len(terms)==493 and max(sum(1 for k2,b,c in terms if k2==k) for k in range(257))==2
    if args.rom_patch:
        body='// Serialized fixed-profile Mel nonzero terms: bin9, band6, coeff15.\n'
        body+="localparam logic [29:0] MEL_TERMS [0:492] = '{\n"
        body+=',\n'.join("  30'h%08x"%((k<<21)|(b<<15)|c) for k,b,c in terms)+'\n};\n'
        print('*** Begin Patch\n*** Add File: rtl/kws/frontend/kws_fe_mel_table.svh\n'+''.join('+'+s+'\n' for s in body.splitlines())+'*** End Patch');return
    if args.base is None:ap.error('--base required')
    base=args.base.resolve();br=json.loads((base/'report.json').read_text())
    assert br['passed'] and all(sha(base/n)==h for n,h in br['files'].items())
    assert sha(TRAIN/'checkpoints/hw_qat_e2e_w8a8/deploy_best.pth')==MODEL_SHA
    out=ROOT/'build'/('kws-fe-energy-fixture-'+datetime.now().strftime('%Y%m%d-%H%M%S'));out.mkdir(exist_ok=False)
    for n in br['files']:shutil.copyfile(base/n,out/n)
    import torch
    sys.path.insert(0,str(TRAIN))
    from hw_qat.integer_frontend import FixedPointLogMelFrontend
    torch.set_num_threads(2);golden=FixedPointLogMelFrontend(float(tables['metadata.network_input_scale'][0])).eval()
    assert golden.mel_q15.flatten().tolist()==mel
    pcm=np.array([int(x,16) for x in (base/'pcm.mem').read_text().split()],dtype=np.uint16).view(np.int16).reshape(12,16000)
    cases=[int(s,16) for s in (base/'fft_cases.mem').read_text().split()]
    stages=[int(s,16) for s in (base/'fft_stages.mem').read_text().split()]
    powers=[];bands=[];cache={}
    for c,case in enumerate(cases):
        w=case>>8;t=case&255
        if w not in cache:
            with torch.inference_mode():cache[w]=golden.forward_with_intermediates(torch.from_numpy(pcm[w].copy())[None,:])
        fft=stages[c*4608+4096:c*4608+4096+257]
        def signed(x):return x-(1<<32) if x>>31 else x
        power=[signed(x&0xffffffff)**2+signed(x>>32)**2 for x in fft]
        # Dense per-band summation is independent of the sparse ROM schedule.
        energy=[sum(power[k]*mel[k*40+b] for k in range(257)) for b in range(40)]
        assert power==cache[w]['power_int64'][0,t].tolist()
        assert energy==cache[w]['mel_acc_q15_int64'][0,t].tolist()
        powers.extend(power);bands.extend(energy)
    vectors=[];answers=[];rng=random.Random(240927)
    special=[-2147483648,-2147483647,-65536,-1,0,1,65535,2147483646,2147483647]
    for a in special:
        for b in special:vectors.append((0,(a&0xffffffff)|((b&0xffffffff)<<32),0,0))
    for _ in range(600):vectors.append((0,rng.getrandbits(64),0,0))
    for d in [0,1,(1<<32)-1,1<<32,(1<<47)-1,(1<<63)-1,1<<63,(1<<64)-1]:
        for a in [0,1,(1<<63)-1,1<<63]:
            for coef in [0,1,2,32767]:vectors.append((1,d,a,coef))
    for _ in range(800):vectors.append((1,rng.getrandbits(rng.choice([32,40,48,63])),rng.getrandbits(rng.choice([0,40,63])),rng.randrange(32768)))
    packed=[]
    for op,d,a,c in vectors:
        if op:result=d*c+a;error=d>=(1<<63) or a>=(1<<63) or result>=(1<<63)
        else:
            r=(d&0xffffffff);i=d>>32;r=r-(1<<32) if r>>31 else r;i=i-(1<<32) if i>>31 else i
            result=r*r+i*i;error=result>=(1<<63)
        packed.append(d|(a<<64)|(c<<128)|(op<<143));answers.append((int(error)<<64)|(0 if error else result))
    emit(out/'energy_input.mem',packed,144);emit(out/'energy_output.mem',answers,65)
    emit(out/'energy_counts.mem',[len(cases),len(vectors)],32)
    emit(out/'power.mem',powers,64);emit(out/'mel.mem',bands,64)
    emit(out/'mel_terms.mem',[(k<<21)|(b<<15)|c for k,b,c in terms],32)
    proof=range_proof(tables['coeff.hamming_q15'],tables['coeff.twiddle_real_q15'],tables['coeff.twiddle_imag_q15'],mel,tables['coeff.log_mantissa_lut_q20'])
    report={'passed':True,'frames':len(cases),'energy_vectors':len(vectors),'tensor_values_checked':len(powers)+len(bands),
      'checkpoint_sha256':MODEL_SHA,'base':str(base),'base_report_sha256':sha(base/'report.json'),'range_proof':proof,'tables':hashes,
      'sources':{**br['sources'],str(Path(__file__)):sha(__file__)},'files':{p.name:sha(p) for p in sorted(out.glob('*.mem'))}}
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n');print(out,flush=True)
if __name__=='__main__':main()
