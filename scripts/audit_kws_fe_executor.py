"""Compare all nine FE boundaries against the separate tensor golden."""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import sys
import traceback

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
import numpy as np
import torch
from tools.kws_clean_dataset import file_sha, load_record
from tools.kws_fe_contract import canonical_program, load_tables
from tools.kws_fe_executor import FrontendExecutor


def main():
    p=argparse.ArgumentParser()
    p.add_argument('--training-root',type=Path,default=Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main'))
    p.add_argument('--manifest',type=Path,default=ROOT/'build/kws-clean-data-20260924-173015/manifest.json')
    p.add_argument('--manifest-sha256',default='e965110818eae43a97fcefb3fa687346c759021a9d77988b773483c0daab9698')
    args=p.parse_args()
    output=ROOT/'build'/('kws-fe-executor-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    output.mkdir(parents=True,exist_ok=False)
    print('OUTPUT='+str(output),flush=True)
    report={'passed':False,'scope':'functional software micro-ops, not cycle-accurate RTL or AXI',
        'source_sha256':{str(x):file_sha(x) for x in (Path(__file__),ROOT/'tools/kws_fe_executor.py',ROOT/'tools/kws_fe_contract.py')}}
    try:
        sys.path.insert(0,str(args.training_root))
        from hw_qat.integer_frontend import FixedPointLogMelFrontend
        from hw_qat.export_hw import load_bundle
        torch.set_num_threads(2)
        tables,hashes=load_tables(args.training_root/'artifacts/bcresnet_e2e_w8a8_v1/frontend')
        executor=FrontendExecutor(tables)
        golden=FixedPointLogMelFrontend(tables['metadata.network_input_scale'][0]).eval()
        for name,values in tables.items():
            attr=name.split('.')[-1]
            if hasattr(golden,attr) and getattr(golden,attr).reshape(-1).tolist()!=values:
                raise ValueError('serialized/golden table mismatch')
        bundle=load_bundle(args.training_root/'artifacts/bcresnet_e2e_w8a8_v1/golden',verify_hashes=True)
        original=bundle.tensors['raw.pcm16'].reshape(-1,16000).numpy()
        waves=[('exported_'+str(i),x.copy()) for i,x in enumerate(original)]
        edge=np.zeros((8,16000),dtype=np.int16)
        edge[1].fill(32767); edge[2].fill(-32768); edge[3,::2]=32767; edge[3,1::2]=-32768
        edge[4,0]=-32768; edge[5,-1]=32767
        edge[6]=np.random.default_rng(240925).integers(-32768,32768,16000,dtype=np.int16)
        edge[7,::2]=1; edge[7,1::2]=-1
        waves.extend(('edge_'+str(i),x) for i,x in enumerate(edge))
        if file_sha(args.manifest)!=args.manifest_sha256: raise ValueError('clean manifest drift')
        manifest=json.loads(args.manifest.read_text(encoding='utf-8'))
        for label in range(12):
            row=next(r for r in manifest['samples'] if r['split']=='valid' and r['label']==label)
            waves.append(('clean_valid_class_'+str(label),load_record(row)))
        program=b''.join(d.encode() for d in canonical_program())
        job=dict(multiplier=int(golden.output_multiplier),shift=int(golden.output_shift),epoch=1)
        checks=[]; total_values=0
        for name,pcm in waves:
            with torch.inference_mode(): expected=golden.forward_with_intermediates(torch.from_numpy(pcm.copy())[None,:])
            actual=executor.run(program,pcm,**job)
            if actual['micro_ops']!=360974 or actual['multiplies']!=1134836 or len(actual['retired'])!=505:
                raise ValueError('operation conservation')
            if actual['committed_results']!=actual['micro_ops']: raise ValueError('pending results')
            boundaries={}
            for key,value in actual['capture'].items():
                ref=expected[key][0].numpy()
                np.testing.assert_array_equal(value,ref,err_msg=name+':'+key)
                total_values+=value.size
                boundaries[key]={'values':int(value.size),'sha256':hashlib.sha256(value.tobytes()).hexdigest()}
            expected_wire=expected['network_input_int8'][0,0].T.contiguous().numpy().tobytes()
            if actual['feature_bytes']!=expected_wire or len(expected_wire)!=4040: raise ValueError('WHC wire layout')
            checks.append({'name':name,'input_pcm_sha256':hashlib.sha256(pcm.tobytes()).hexdigest(),
                'boundaries':boundaries,'feature_sha256':hashlib.sha256(expected_wire).hexdigest(),
                'micro_ops':actual['micro_ops'],'multiplies':actual['multiplies'],
                'tag_sha256':actual['tag_sha256'],'op_counts':actual['op_counts']})
            print(f'{name}: 9 boundaries + 4040-byte pack PASS',flush=True)
        # Same object, repeat job, changed epoch, bounded logical pause slots.
        baseline=executor.run(program,edge[6],**job)
        paused=executor.run(program,edge[6],stall_seed=240925,**job)
        if baseline['feature_bytes']!=paused['feature_bytes'] or baseline['tag_sha256']!=paused['tag_sha256']:
            raise ValueError('logical pause changed ordering/data')
        aborts=[]
        for point in (0,1,479,480,481,2784,3041,3534,3573,360973):
            aborted=executor.run(program,edge[6],abort_after=point,**job)
            if aborted['status']!='aborted' or aborted['feature_bytes'] is not None or aborted['micro_ops']!=point:
                raise ValueError('abort published partial result')
            aborts.append(point)
        recovered=executor.run(program,edge[6],**{**job,'epoch':2})
        if recovered['feature_bytes']!=baseline['feature_bytes'] or recovered['first_tag'][0]!=2 or recovered['last_tag'][0]!=2:
            raise ValueError('post-abort job contamination')
        rejected=0
        for bit in range(640):
            changed=bytearray(program); changed[bit//8]^=1 << (bit%8)
            try: executor.run(bytes(changed),edge[0],**job)
            except ValueError: rejected+=1
        if rejected!=640: raise ValueError('malformed descriptor accepted')
        (output/'sample_checks.json').write_text(json.dumps(checks,indent=2)+'\n',encoding='utf-8')
        report.update(passed=True,samples=len(waves),frames=len(waves)*101,boundary_comparisons=len(waves)*9,
            scalar_values_compared=total_values,output_bytes_compared=len(waves)*4040,
            rom_sha256=hashes,manifest_sha256=args.manifest_sha256,
            logical_pause_seed=240925,logical_pause_slots=paused['delay_slots'],abort_points=aborts,
            post_abort_new_epoch_equal=True,invalid_programs_rejected=rejected,
            golden_source_sha256=file_sha(args.training_root/'hw_qat/integer_frontend.py'),
            golden_bundle_manifest_sha256=file_sha(args.training_root/'artifacts/bcresnet_e2e_w8a8_v1/golden/manifest.json'),
            program_sha256=hashlib.sha256(program).hexdigest(),
            evidence_sha256=file_sha(output/'sample_checks.json'))
    except Exception as exc:
        report['error']=repr(exc); traceback.print_exc()
    (output/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print('passed='+str(report['passed']),flush=True)
    return 0 if report['passed'] else 1


if __name__=='__main__': raise SystemExit(main())
