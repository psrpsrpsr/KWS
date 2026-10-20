"""Evidence for clean-manifest preparation and FE host contract, not RTL signoff."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import traceback

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from tools import kws_clean_dataset as data
from tools import kws_fe_contract as fe


def audit_dataset(manifest_path):
    import numpy as np
    m = json.loads(manifest_path.read_text(encoding='utf-8'))
    report = json.loads((manifest_path.parent/'report.json').read_text(encoding='utf-8'))
    if data.file_sha(manifest_path) != report['manifest_sha256']:
        raise ValueError('manifest/report mismatch')
    for file,key in (('source_inventory.json','source_inventory_sha256'),('quarantine.json','quarantine_sha256')):
        if data.file_sha(manifest_path.parent/file) != report[key]:
            raise ValueError('audit inventory hash mismatch')
    inventory=json.loads((manifest_path.parent/'source_inventory.json').read_text(encoding='utf-8'))
    quarantine=json.loads((manifest_path.parent/'quarantine.json').read_text(encoding='utf-8'))
    clean, expected_q=data.isolate(inventory)
    if expected_q != quarantine: raise ValueError('quarantine replay mismatch')
    if data.isolate(list(reversed(inventory))) != (clean,quarantine):
        raise ValueError('selection depends on traversal order')
    # Independently inspect identity sets and official assignment, not just counts.
    source_root=Path(m['source_root'])
    for name,h in m['official_lists'].items():
        if data.file_sha(source_root/name) != h: raise ValueError('split list drift')
    valid=set((source_root/'validation_list.txt').read_text().splitlines())
    test=set((source_root/'testing_list.txt').read_text().splitlines())
    if valid & test: raise ValueError('official split overlap')
    by_path={r['relative_path']:r for r in clean}
    pcm_sets={s:set() for s in data.SPLITS}; speaker_sets={s:set() for s in data.SPLITS}
    counts={s:Counter() for s in data.SPLITS}; noise_cache={}
    for n in m['noise_sources']:
        if data.file_sha(n['path']) != n['sha256']: raise ValueError('noise source drift')
        noise_cache[n['path']] = data.canonical_pcm(n['path'])
    for r in m['samples']:
        s=r['split']; counts[s][str(r['label'])]+=1
        if r['pcm_sha256'] in pcm_sets[s]: raise ValueError('same-split PCM duplicate')
        pcm_sets[s].add(r['pcm_sha256'])
        if r['kind']=='speech':
            path=r['relative_path']
            expected='valid' if path in valid else 'test' if path in test else 'train'
            if r != by_path[path] or expected != s: raise ValueError('official split/row mismatch')
            speaker_sets[s].add(r['speaker'])
    for a,b in (('train','valid'),('train','test'),('valid','test')):
        if pcm_sets[a]&pcm_sets[b] or speaker_sets[a]&speaker_sets[b]:
            raise ValueError('independent content/speaker overlap')
    if counts != m['counts']: raise ValueError('independent count mismatch')
    for split in data.SPLITS:
        keywords=[r for r in clean if r['split']==split and r['label']>=2]
        budget=(len(keywords)+9)//10
        unknown=sorted((r for r in clean if r['split']==split and r['label']==1),
                       key=lambda r:sha256(('unknown-v1:'+r['relative_path']).encode()).hexdigest())[:budget]
        expected={r['relative_path'] for r in keywords+unknown}
        actual={r['relative_path'] for r in m['samples'] if r['split']==split and r['kind']=='speech'}
        if expected != actual: raise ValueError('selection replay mismatch')
    def check(r):
        if r['kind']=='speech':
            # Read actual asset; recompute both WAV identity and effective PCM.
            data.load_record(r)
        else:
            owners=[n for n in m['noise_sources'] if n['path']==r['path'] and n['sha256']==r['source_sha256']]
            if len(owners)!=1 or owners[0]['split']!=r['split']: raise ValueError('noise owner mismatch')
            x=noise_cache[r['path']][r['offset_samples']:r['offset_samples']+16000]
            if len(x)!=16000 or not 328<=r['gain_q15']<=3277: raise ValueError('bad crop')
            # Independent RNE via exact float64 dyadic product (<2^53).
            expected=np.rint(x.astype(np.float64)*r['gain_q15']/32768).astype('<i2')
            if data.digest(expected.tobytes()) != r['pcm_sha256']: raise ValueError('noise PCM mismatch')
        return 1
    with ThreadPoolExecutor(max_workers=8) as pool:
        checked=sum(pool.map(check,m['samples']))
    data.verify_rows(m['samples'])
    # Exercise actual training-facing adapter with every class of every split.
    smoke=0
    for split in data.SPLITS:
        ds=data.ManifestDataset(manifest_path,split,report['manifest_sha256'])
        for label in range(12):
            index=next(i for i,r in enumerate(ds.rows) if r['label']==label)
            x,y=ds[index]
            if tuple(x.shape)!=(1,16000) or y!=label: raise ValueError('dataset adapter mismatch')
            smoke+=1
    return {'manifest':str(manifest_path),'manifest_sha256':report['manifest_sha256'],
            'source_inventory_records':len(inventory),'selected_pcm_rechecked':checked,
            'quarantine_count':len(quarantine),'quarantine_reasons':dict(Counter(r['reason'] for r in quarantine)),
            'counts':counts,'adapter_smoke_items':smoke,'speaker_and_pcm_cross_split_overlap':0,
            'order_independent_replay':True,'passed':True,'new_model_trained':False}


def audit_numerics(training_root, output):
    sys.path.insert(0,str(training_root))
    import torch
    torch.set_num_threads(2)
    from hw_qat.integer_frontend import FixedPointLogMelFrontend
    tables,hashes=fe.load_tables(training_root/'artifacts/bcresnet_e2e_w8a8_v1/frontend')
    proof=fe.range_proof(tables['coeff.hamming_q15'],tables['coeff.twiddle_real_q15'],
                       tables['coeff.twiddle_imag_q15'],tables['coeff.mel_q15'],tables['coeff.log_mantissa_lut_q20'])
    model=FixedPointLogMelFrontend(tables['metadata.network_input_scale'][0])
    for key,attr in (('coeff.hamming_q15','hamming_q15'),('coeff.twiddle_real_q15','twiddle_real_q15'),
                     ('coeff.twiddle_imag_q15','twiddle_imag_q15'),('coeff.mel_q15','mel_q15'),
                     ('coeff.log_mantissa_lut_q20','log_mantissa_lut_q20'),
                     ('constant.epsilon_mel_q45','epsilon_mel_q45'),('constant.ln2_q20','ln2_q20'),
                     ('constant.mel_log_denominator_q20','mel_log_denominator_q20'),
                     ('requant.output_multiplier','output_multiplier'),('requant.output_shift','output_shift')):
        if getattr(model,attr).reshape(-1).tolist()!=tables[key]: raise ValueError('golden/serialized ROM mismatch')
    waves=torch.zeros((8,16000),dtype=torch.int16)
    waves[1].fill_(32767); waves[2].fill_(-32768)
    waves[3,::2]=32767; waves[3,1::2]=-32768
    waves[4,0]=-32768; waves[5,-1]=32767
    waves[6]=torch.randint(-32768,32768,(16000,),generator=torch.Generator().manual_seed(240924),dtype=torch.int16)
    waves[7,::2]=1; waves[7,1::2]=-1
    with torch.inference_mode(): c=model.forward_with_intermediates(waves)
    if int(c['power_int64'].sum(dim=-1).max())>proof['whole_fft_power_sum_max']: raise ValueError('power bound')
    if int(c['mel_acc_q15_int64'].max())>proof['mel_max']: raise ValueError('Mel bound')
    if int(c['log_mel_q20'].abs().max())>proof['log_abs_max']: raise ValueError('log bound')
    sparse=[[(m,tables['coeff.mel_q15'][k*40+m]) for m in range(40) if tables['coeff.mel_q15'][k*40+m]] for k in range(257)]
    if sum(map(len,sparse))!=493 or max(map(len,sparse))!=2: raise ValueError('sparse profile mismatch')
    # Independent scalar full-precision accumulation/requant for all 808 frames.
    checked=0
    for n in range(8):
        for t in range(101):
            accum=[0]*40
            for k,p in enumerate(c['power_int64'][n,t].tolist()):
                for m,coef in sparse[k]:
                    term=(p&0xffffffff)*coef+(((p>>32)*coef)<<32)
                    if term!=p*coef: raise ValueError('limb recombination')
                    accum[m]+=term
            if accum!=c['mel_acc_q15_int64'][n,t].tolist(): raise ValueError('scalar Mel mismatch')
            for m,acc in enumerate(accum):
                v=acc+35184372; e=v.bit_length()-1
                idx=(v>>(e-12) if e>=12 else v<<(12-e))-4096
                q=e*726817+tables['coeff.log_mantissa_lut_q20'][idx]-32706787
                code=max(-128,min(127,fe.rne(q*1233805362,47)))
                if code!=int(c['network_input_int8'][n,0,m,t]): raise ValueError('scalar log/requant mismatch')
                checked+=1
    (output/'descriptor_schema.json').write_text(json.dumps(fe.schema(),indent=2)+'\n',encoding='utf-8')
    program=b''.join(d.encode() for d in fe.canonical_program())
    (output/'fe_program.bin').write_bytes(program)
    fe.preflight(program,pcm_addr=0x100000,feature_addr=0x200000,multiplier=1233805362,shift=47)
    return {'passed':True,'rom_sha256':hashes,'range_proof':proof,
            'edge_cases':['zero','positive_fullscale','negative_fullscale','alternating_fullscale',
                          'first_impulse','last_impulse','seed240924_random','alternating_one_lsb'],
            'frames':808,'scalar_mel_log_requant_codes_checked':checked,
            'note':'FFT edge vectors use existing golden; no claim of independent FFT or RTL equivalence',
            'descriptor_program_sha256':sha256(program).hexdigest(),
            'golden_source_sha256':data.file_sha(training_root/'hw_qat/integer_frontend.py')}


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--training-root',type=Path,default=Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main'))
    args=parser.parse_args()
    output=ROOT/'build'/('kws-fe-preparation-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    output.mkdir(parents=True,exist_ok=False)
    print(f'OUTPUT={output}',flush=True)
    report={'passed':False,'scope':'G0 data candidate + G1 host draft, NOT RTL/UVM/model qualification',
            'python':sys.version,'manifest_input':str(args.manifest.resolve()),
            'source_sha256':{str(p.relative_to(ROOT)):data.file_sha(p) for p in
                (Path(__file__),ROOT/'tools/kws_clean_dataset.py',ROOT/'tools/kws_fe_contract.py',
                 ROOT/'scripts/test_kws_fe_preparation.py',ROOT/'spec/frontend/kws_fe_contract_v0_1.md')}}
    try:
        run=subprocess.run([sys.executable,'-B',str(ROOT/'scripts/test_kws_fe_preparation.py')],
                           cwd=ROOT,capture_output=True,text=True,timeout=120)
        (output/'unit_tests.log').write_text(run.stdout+run.stderr,encoding='utf-8')
        report['unit_tests_exit_code']=run.returncode
        if run.returncode: raise RuntimeError('preparation unit tests failed')
        report['numerics']=audit_numerics(args.training_root,output)
        print('FE numeric checks completed; auditing every selected PCM...',flush=True)
        report['dataset']=audit_dataset(args.manifest.resolve())
        report['passed']=True
    except Exception as exc:
        report['error']=repr(exc); traceback.print_exc()
    (output/'report.json').write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps(report,ensure_ascii=False,indent=2),flush=True)
    return 0 if report['passed'] else 1


if __name__=='__main__':
    raise SystemExit(main())
