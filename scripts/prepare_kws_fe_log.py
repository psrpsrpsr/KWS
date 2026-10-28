"""Frozen log/requant and PCM-to-INT8 fixtures; no model retraining."""
import argparse,json,random,shutil,sys
from pathlib import Path
from datetime import datetime
import numpy as np
from prepare_kws_fe_rtl import ROOT,TRAIN,MODEL_SHA,sha,emit
sys.path.insert(0,str(ROOT))
from tools.kws_fe_contract import load_tables
from tools.kws_fe_deployment import MULTIPLIER,SHIFT
EPS=35184372;LN2=726817;DEN=32706787

def evaluate(mel,lut):
    x=mel+EPS
    if mel>=(1<<63) or x>=(1<<63):return 0,0,0,1
    e=x.bit_length()-1;idx=(x>>(e-12))-4096
    log=e*LN2+lut[idx]-DEN
    q,r=divmod(log*MULTIPLIER,1<<SHIFT)
    rounded=q+int(r>(1<<(SHIFT-1)) or (r==(1<<(SHIFT-1)) and q%2))
    code=max(-128,min(127,rounded))
    return log,code,int(code!=rounded),0

def main():
    ap=argparse.ArgumentParser();ap.add_argument('--base',type=Path);ap.add_argument('--rom-patch',action='store_true');args=ap.parse_args()
    tables,hashes=load_tables(TRAIN/'artifacts/bcresnet_e2e_w8a8_v1/frontend');lut=tables['coeff.log_mantissa_lut_q20']
    for k,v in [('constant.epsilon_mel_q45',EPS),('constant.ln2_q20',LN2),('constant.mel_log_denominator_q20',DEN),('requant.output_multiplier',MULTIPLIER),('requant.output_shift',SHIFT)]:
        assert tables[k]==[v],k
    if args.rom_patch:
        body='// Frozen serialized log mantissa LUT and integer exponent biases.\n'
        for name,values,bits in [('LOG_MANTISSA_Q20',lut,20),('LOG_EXP_BIAS_Q20',[e*LN2-DEN for e in range(64)],32)]:
            body+=f"localparam logic [{bits-1}:0] {name} [0:{len(values)-1}] = '{{\n"
            body+=',\n'.join('  '+', '.join(f"{bits}'h{v&((1<<bits)-1):0{bits//4}x}" for v in values[i:i+8]) for i in range(0,len(values),8))+'\n};\n'
        print('*** Begin Patch\n*** Add File: rtl/kws/frontend/kws_fe_log_table.svh\n'+''.join('+'+s+'\n' for s in body.splitlines())+'*** End Patch');return
    if args.base is None:ap.error('--base required')
    base=args.base.resolve();br=json.loads((base/'report.json').read_text())
    assert br['passed'] and all(sha(base/n)==h for n,h in br['files'].items())
    assert sha(TRAIN/'checkpoints/hw_qat_e2e_w8a8/deploy_best.pth')==MODEL_SHA
    out=ROOT/'build'/('kws-fe-log-fixture-'+datetime.now().strftime('%Y%m%d-%H%M%S'));out.mkdir(exist_ok=False)
    for n in br['files']:shutil.copyfile(base/n,out/n)
    import torch
    sys.path.insert(0,str(TRAIN))
    from hw_qat.integer_frontend import FixedPointLogMelFrontend
    torch.set_num_threads(2);golden=FixedPointLogMelFrontend(float(tables['metadata.network_input_scale'][0])).eval()
    assert golden.log_mantissa_lut_q20.tolist()==lut
    assert int(golden.output_multiplier)==MULTIPLIER and int(golden.output_shift)==SHIFT
    pcm=np.array([int(s,16) for s in (base/'pcm.mem').read_text().split()],dtype=np.uint16).view(np.int16).reshape(12,16000)
    cases=[int(s,16) for s in (base/'fft_cases.mem').read_text().split()]
    mel=[int(s,16) for s in (base/'mel.mem').read_text().split()]
    logs=[];codes=[];cache={}
    for c,case in enumerate(cases):
        wave,frame=case>>8,case&255
        if wave not in cache:
            with torch.inference_mode():cache[wave]=golden.forward_with_intermediates(torch.from_numpy(pcm[wave].copy())[None,:])
        vals=[evaluate(v,lut) for v in mel[c*40:(c+1)*40]]
        assert all(not error for l,q,s,error in vals)
        l=[v[0] for v in vals];q=[v[1] for v in vals]
        assert l==cache[wave]['log_mel_q20'][0,frame].tolist()
        assert q==cache[wave]['network_input_int8'][0,0,:,frame].tolist()
        logs.extend(l);codes.extend(q)
    # All 4096 mantissa cells and boundaries; every reachable exponent 25..62.
    vectors=[0,1,(1<<63)-1-EPS,(1<<63)-EPS,(1<<63)-1,1<<63,(1<<64)-1]
    vectors += [((4096+i)<<28)+d-EPS for i in range(4096) for d in (-1,0,1)]
    vectors += [(1<<e)+d-EPS for e in range(26,63) for d in (-1,0,1)]
    rng=random.Random(240928);vectors += [rng.randrange((1<<63)-EPS) for _ in range(512)]
    expected=[];indices=set();exponents=set();codes_seen=[]
    for v in vectors:
        log,code,sat,error=evaluate(v,lut)
        expected.append((log&0xffffffff)|((code&255)<<32)|(sat<<40)|(error<<41))
        if not error:
            e=(v+EPS).bit_length()-1;indices.add(((v+EPS)>>(e-12))-4096);exponents.add(e);codes_seen.append(code)
    assert len(indices)==4096 and exponents==set(range(25,63))
    emit(out/'log_input.mem',vectors,64);emit(out/'log_output.mem',expected,44)
    emit(out/'log_counts.mem',[len(cases),len(vectors)],32);emit(out/'log_frame.mem',logs,32);emit(out/'feature.mem',codes,8)
    report={'passed':True,'frames':len(cases),'log_vectors':len(vectors),'tensor_values_checked':len(logs)+len(codes),
      'lut_indices':len(indices),'exponents':sorted(exponents),'sampled_code_range':[min(codes_seen),max(codes_seen)],
      'checkpoint_sha256':MODEL_SHA,'base':str(base),'base_report_sha256':sha(base/'report.json'),'tables':hashes,
      'sources':{**br['sources'],str(Path(__file__)):sha(__file__),str(ROOT/'tools/kws_fe_deployment.py'):sha(ROOT/'tools/kws_fe_deployment.py')},
      'files':{p.name:sha(p) for p in sorted(out.glob('*.mem'))}}
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n');print(out,flush=True)
if __name__=='__main__':main()
