"""Frozen hardware fixtures, independent tensor golden; no training/evaluation."""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import sys
import numpy as np
ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
from tools.kws_fe_contract import load_tables, rne

TRAIN=Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main')
MODEL_SHA='815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2'
def sha(p): return hashlib.sha256(Path(p).read_bytes()).hexdigest()
def emit(p,values,width):
    mask=(1<<width)-1
    p.write_text(''.join(f'{int(v)&mask:0{(width+3)//4}x}\n' for v in values),encoding='ascii')
def main():
    ap=argparse.ArgumentParser(); ap.add_argument('--rom-patch',action='store_true'); ap.add_argument('--output',type=Path)
    args=ap.parse_args(); tables,hashes=load_tables(TRAIN/'artifacts/bcresnet_e2e_w8a8_v1/frontend')
    h=tables['coeff.hamming_q15']
    if args.rom_patch:
        body='// Fixed serialized Hamming Q15 profile; do not regenerate with a floating window.\n'
        body+='localparam logic [15:0] HAMMING_Q15 [0:479] = \'{\n'
        body+=',\n'.join('  '+', '.join("16'h%04x"%v for v in h[i:i+8]) for i in range(0,480,8))+'\n};\n'
        print('*** Begin Patch\n*** Add File: rtl/kws/frontend/kws_fe_hamming_table.svh\n'+''.join('+'+line+'\n' for line in body.splitlines())+'*** End Patch')
        return
    import torch
    sys.path.insert(0,str(TRAIN))
    from hw_qat.integer_frontend import FixedPointLogMelFrontend
    from hw_qat.export_hw import load_bundle
    torch.set_num_threads(2)
    checkpoint=TRAIN/'checkpoints/hw_qat_e2e_w8a8/deploy_best.pth'
    if sha(checkpoint)!=MODEL_SHA: raise ValueError('selected model drift')
    out=args.output or ROOT/'build'/('kws-fe-rtl-fixture-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    out=out.resolve(); out.relative_to((ROOT/'build').resolve()); out.mkdir(parents=True,exist_ok=False)
    golden=FixedPointLogMelFrontend(float(tables['metadata.network_input_scale'][0])).eval()
    if golden.hamming_q15.reshape(-1).tolist()!=h: raise ValueError('ROM mismatch')
    b=load_bundle(TRAIN/'artifacts/bcresnet_e2e_w8a8_v1/golden',verify_hashes=True)
    real=b.tensors['raw.pcm16'].reshape(-1,16000).numpy()[:4].copy()
    edge=np.zeros((8,16000),dtype=np.int16)
    edge[1].fill(32767); edge[2].fill(-32768)
    edge[3,::2]=32767; edge[3,1::2]=-32768; edge[4,0]=-32768; edge[5,-1]=32767
    edge[6]=np.random.default_rng(240926).integers(-32768,32768,16000,dtype=np.int16)
    edge[7,::2]=1; edge[7,1::2]=-1
    waves=np.concatenate([edge,real]); expected=[]; frames=[]
    for x in waves:
        with torch.inference_mode(): captures=golden.forward_with_intermediates(torch.from_numpy(x.copy())[None,:])
        win=captures['windowed_pcm16'][0].numpy()
        if win.shape!=(101,512): raise ValueError('unexpected window golden shape')
        expected.extend(int(v)&0xffffffff for v in win.flatten())
    for t in range(101):
        for k in range(480):
            j=t*160+k-256; frames.append(-j if j<0 else 31998-j if j>=16000 else j)
    emit(out/'pcm.mem',waves.flatten(),16); emit(out/'window.mem',expected,64)
    emit(out/'reflect.mem',frames,16); emit(out/'hamming.mem',h,16)
    rng=np.random.default_rng(240926); mul=[]; mul_y=[]; rv=[]; ry=[]
    special=[0,1,0x7fffffff,0x80000000,0xffffffff,0x10000,0xffff]
    pairs=[(a,c,s) for s in (0,1) for a in special for c in special]
    pairs += [(int(rng.integers(0,1<<32)),int(rng.integers(0,1<<32)),i%2) for i in range(1500)]
    for a,c,s in pairs:
        mul.append((s<<64)|(a<<32)|c)
        aa=a-(1<<32) if s and a>>31 else a; cc=c-(1<<32) if s and c>>31 else c
        mul_y.append(aa*cc)
    for shift in range(64):
        candidates=[-(1<<63),(1<<63)-1,-1,0,1,32767,-32768,2147483647,-2147483648]
        if shift: candidates += [v for q in (0,1,2,127) for sign in (-1,1)
                                 for delta in (-1,0,1) if -(1<<63)<=(v:=sign*((q<<shift)+(1<<(shift-1))+delta))<(1<<63)]
        for width,bits in enumerate((8,16,32,32)):
            for v in candidates:
                rounded=rne(v,shift); clipped=max(-(1<<(bits-1)),min((1<<(bits-1))-1,rounded))
                error=width==3; sat=not error and clipped!=rounded; result=0 if error else clipped
                rv.append((width<<70)|(shift<<64)|(v&((1<<64)-1)))
                ry.append((int(error)<<33)|(int(sat)<<32)|(result&0xffffffff))
    emit(out/'mul_in.mem',mul,128); emit(out/'mul_out.mem',mul_y,64)
    emit(out/'rne_in.mem',rv,128); emit(out/'rne_out.mem',ry,36)
    emit(out/'counts.mem',[len(waves),len(mul),len(rv)],32)
    report={'passed':True,'checkpoint':str(checkpoint),'checkpoint_sha256':MODEL_SHA,
      'scope':'RTL bring-up vectors, not a new classification accuracy test','samples':len(waves),'frames':len(waves)*101,
      'workspace_writes':len(waves)*101*512,'sample_reads':len(waves)*101*480,
      'mul_vectors':len(mul),'rne_vectors':len(rv),'rom_bundle':hashes,
      'sources':{str(p):sha(p) for p in (Path(__file__),ROOT/'tools/kws_fe_contract.py',TRAIN/'hw_qat/integer_frontend.py')},
      'files':{p.name:sha(p) for p in sorted(out.glob('*.mem'))}}
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    print(str(out),flush=True)
if __name__=='__main__': main()
