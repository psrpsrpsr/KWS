"""Verify the VB31 packed image using only its image, manifest and golden bundle."""
from pathlib import Path
import argparse
import hashlib
import json
import sys
import numpy as np

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from tools.kws_abi2_reference import PackedProgram
from tools.w8a8_bundle_reader import load_bundle


def verify(image,manifest,golden_path):
    program=PackedProgram.from_files(image,manifest)
    golden=load_bundle(golden_path)
    meta=golden.manifest['metadata']
    if (program.model_id,program.program_id)!=(0x56423331,0x56503331):
        raise ValueError('Expected VB31/VP31 image identity')
    if meta.get('deployment_profile')!='causal_bn_relu_881616_v1' or meta['num_samples']!=12 or meta['node_capture_count']!=69:
        raise ValueError('Expected 12-sample 69-node V3 oracle')
    allocations=program.model_metadata['allocation']['descriptors']
    if len(allocations)!=69 or len(program.descriptors)!=69:raise ValueError('Wrong descriptor count')
    for i,(allocation,desc) in enumerate(zip(allocations,program.descriptors)):
        if allocation['descriptor_index']!=i or allocation['graph_node_indices']!=[i] or desc['fuse_silu'] or desc['fuse_ssn']:
            raise ValueError('V3 descriptor mapping/fusion mismatch')
    def tensor(name):
        record=golden.record(name)
        if record.dtype not in ('|i1','<i1') or record.shape[0]!=12:raise ValueError('Bad golden tensor')
        return np.frombuffer(golden.read_bytes(name),dtype=np.int8).reshape(record.shape)
    inputs=tensor(meta['input_tensor'])
    captures=meta['node_captures']
    if len(captures)!=69 or [r['index'] for r in captures]!=list(range(69)):raise ValueError('Bad node inventory')
    expected=[tensor(r['tensor']) for r in captures]
    logits=tensor(meta['logits_tensor'])
    if logits.shape!=(12,12) or expected[-1].shape!=(12,12,1,1):raise ValueError('Logit geometry mismatch')
    np.testing.assert_array_equal(logits,expected[-1][:,:,0,0])
    values=0
    for sample in range(12):
        result=program.run(inputs[sample:sample+1],capture_tensors=True)
        if len(result.descriptor_outputs)!=69 or result.pre_lut_tensors:raise ValueError('Incomplete/unexpected checkpoints')
        for i,actual in enumerate(result.descriptor_outputs):
            np.testing.assert_array_equal(actual,expected[i][sample:sample+1],err_msg=f'sample={sample},descriptor={i}')
            values+=actual.size
        print('PACKED PASS',sample+1,12,flush=True)
    return dict(status='PASS',samples=12,nodes=69,comparisons=828,compared_values=values,differences=0,
        artifacts={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in (image,manifest,golden_path/'manifest.json')},
        source_sha256={str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest() for p in
            (Path(__file__),ROOT/'tools/kws_abi2_reference.py',ROOT/'tools/gen_npu_image_v2.py')})


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for name in ('image','manifest','golden','report'):p.add_argument('--'+name,type=Path,required=True)
    a=p.parse_args()
    if a.report.exists():raise FileExistsError(a.report)
    a.report.parent.mkdir(parents=True,exist_ok=True)
    try:
        report=verify(a.image,a.manifest,a.golden)
    except Exception as error:
        a.report.write_text(json.dumps(dict(status='FAIL',error=repr(error)),indent=2)+'\n')
        raise
    a.report.write_text(json.dumps(report,indent=2)+'\n')
