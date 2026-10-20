"""Full 101-frame local-job reference fixtures for the frozen deployment."""
import argparse,json,shutil,sys
from datetime import datetime
from pathlib import Path
import numpy as np
from prepare_kws_fe_rtl import ROOT,TRAIN,MODEL_SHA,sha,emit
sys.path.insert(0,str(ROOT))
from tools.kws_fe_contract import canonical_program,load_tables

def main():
    ap=argparse.ArgumentParser();ap.add_argument('--base',type=Path,required=True);args=ap.parse_args()
    base=args.base.resolve();br=json.loads((base/'report.json').read_text())
    assert br['passed'] and all(sha(base/n)==h for n,h in br['files'].items())
    assert sha(TRAIN/'checkpoints/hw_qat_e2e_w8a8/deploy_best.pth')==MODEL_SHA
    t,h=load_tables(TRAIN/'artifacts/bcresnet_e2e_w8a8_v1/frontend')
    import torch
    sys.path.insert(0,str(TRAIN))
    from hw_qat.integer_frontend import FixedPointLogMelFrontend
    torch.set_num_threads(2);golden=FixedPointLogMelFrontend(float(t['metadata.network_input_scale'][0])).eval()
    for name in ['hamming_q15','twiddle_real_q15','twiddle_imag_q15','mel_q15','log_mantissa_lut_q20']:
        assert getattr(golden,name).flatten().tolist()==t['coeff.'+name]
    assert int(golden.output_multiplier)==1233805362 and int(golden.output_shift)==47
    pcm=np.array([int(s,16) for s in (base/'pcm.mem').read_text().split()],dtype=np.uint16).view(np.int16).reshape(12,16000)
    powers=[];mel=[];logs=[];codes=[]
    for wave in pcm:
        with torch.inference_mode():c=golden.forward_with_intermediates(torch.from_numpy(wave.copy())[None,:])
        powers.extend(c['power_int64'].flatten().tolist());mel.extend(c['mel_acc_q15_int64'].flatten().tolist());logs.extend(c['log_mel_q20'].flatten().tolist())
        codes.extend(c['network_input_int8'][0,0].T.contiguous().flatten().tolist())
    out=ROOT/'build'/('kws-fe-job-fixture-'+datetime.now().strftime('%Y%m%d-%H%M%S'));out.mkdir(exist_ok=False)
    shutil.copyfile(base/'pcm.mem',out/'pcm.mem')
    emit(out/'job_power.mem',powers,64);emit(out/'job_mel.mem',mel,64);emit(out/'job_log.mem',logs,32);emit(out/'job_features.mem',codes,8)
    emit(out/'program.mem',[int.from_bytes(d.encode(),'little') for d in canonical_program()],128)
    emit(out/'job_counts.mem',[12,101,4040],32)
    report={'passed':True,'scope':'full-frame frozen tensor oracle, no classifier evaluation','checkpoint_sha256':MODEL_SHA,
      'waves':12,'frames_per_job':101,'feature_bytes_per_job':4040,'base_report_sha256':sha(base/'report.json'),'tables':h,
      'sources':{**br['sources'],str(Path(__file__)):sha(__file__)},'files':{p.name:sha(p) for p in sorted(out.glob('*.mem'))}}
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n');print(out,flush=True)
if __name__=='__main__':main()
