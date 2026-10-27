"""BN/ReLU 881616 model to existing A8 ABI; training-only fixed-FE calibration."""
from __future__ import annotations
import argparse
from collections import Counter
import importlib.util
import json
from pathlib import Path
import sys
import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.export_kws_causal_w8a8_bundle import GraphBuilder, write_bundle, sha256, NUMERIC_VERSION
from tools.kws_causal_graph_reference import CausalGraphReference

PACKAGE = ROOT / 'model/hamming_qat_integer_with_source_1021'
PROFILE = 'causal_bn_relu_881616_v1'


def source_model():
    hashes = json.loads((PACKAGE/'SHA256SUMS.json').read_text())
    for name, digest in hashes.items():
        if sha256(PACKAGE/name) != digest:
            raise ValueError('Source hash mismatch: '+name)
    spec = importlib.util.spec_from_file_location('v3_source_loader', PACKAGE/'load_model.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    cp = torch.load(PACKAGE/'evidence/qat/best.pth', map_location='cpu', weights_only=False)
    model = module.build_candidate('align8_bn_relu').cpu().eval()
    model.load_state_dict(cp['model'], strict=True)
    model.requires_grad_(False)
    return model, cp


def cache(path, index_path):
    from tools.calibrate_kws_fixed_fe import FRONTEND, read_index
    meta = json.loads(path.with_suffix('.json').read_text())
    index = read_index(index_path, calibration=meta['split']=='calibration')
    if (meta['cache_sha256'] != sha256(path) or meta['index_sha256'] != sha256(index_path)
        or meta['frontend_manifest_sha256'] != sha256(FRONTEND/'manifest.json')):
        raise ValueError('Fixed FE cache/index identity mismatch')
    data = np.load(path, allow_pickle=False)
    x, labels = data['input_int8'].copy(), data['labels'].copy()
    if x.shape != (len(index['samples']),1,40,101) or labels.tolist()!=[r['label_index'] for r in index['samples']]:
        raise ValueError('Cache geometry/labels mismatch')
    return x, labels, meta


def boundaries(model):
    from tools.calibrate_kws_fixed_fe import boundary_modules
    _, mapping = boundary_modules(model)
    mapping = {k:v for k,v in mapping.items() if not k.endswith('.silu')}
    for name in mapping:
        if name.endswith('.temporal'):
            mapping[name] = mapping[name][:-1]+'2'  # BN + ReLU, single A8 output.
    modules = dict(model.named_modules())
    return {k:modules[v] for k,v in mapping.items()}, mapping


def calibrate(args):
    model, cp = source_model()
    from tools.calibrate_kws_fixed_fe import HistogramObserver, observe_pass
    x, labels, meta = cache(args.cache, args.index)
    if meta['split'] != 'calibration':
        raise ValueError('Only training calibration split may choose scales')
    modules, mapping = boundaries(model)
    observer = HistogramObserver(expected_boundaries=69)
    observe_pass(model,x,meta['input_scale'],modules,observer,16)
    observer.mode='histogram'
    observe_pass(model,x,meta['input_scale'],modules,observer,16)
    observer.choose()
    result=dict(format=PROFILE,split='calibration',sample_count=len(x),
        uses_validation_for_scales=False,uses_test_for_scales=False,
        source_checkpoint_sha256=sha256(PACKAGE/'evidence/qat/best.pth'),
        feature_cache=dict(path=args.cache.relative_to(ROOT).as_posix(),sha256=sha256(args.cache)),
        index=dict(path=args.index.relative_to(ROOT).as_posix(),sha256=sha256(args.index)),
        frontend_manifest_sha256=meta['frontend_manifest_sha256'],
        input_scale=meta['input_scale'],activation_scales=observer.scales,
        boundary_mapping=mapping,statistics=observer.stats)
    args.output.parent.mkdir(parents=True,exist_ok=True)
    with args.output.open('x',encoding='utf-8') as f: json.dump(result,f,indent=2)
    print('PASS training-only V3 calibration',len(x),len(observer.scales),flush=True)


class Builder(GraphBuilder):
    def build(self):
        s=self.scales
        x=self.conv('head','cnn_head.0','input',s['BCBlocks.0.0:in'],bn_name='cnn_head.1',relu=True)
        height=20
        for stage,count in enumerate((2,2,4,4)):
            for block in range(count):
                src,name=f'BCBlocks.{stage}.{block}',f'stages.{stage}.{block}'
                identity=x
                transition=block==0
                spatial=f'{src}.f2.{1 if transition else 0}.block'
                if transition:
                    x=self.conv(name+'.transition',src+'.f2.0.block.0',x,s[spatial+'.0:in'],bn_name=src+'.f2.0.block.1',relu=True)
                if stage in (1,2) and transition: height//=2
                aux=self.conv(name+'.spatial_ssn',spatial+'.0',x,s[src+'.f2:out'],bn_name=spatial+'.1')
                temporal_src=src+'.f1.0.block'
                temporal=self.pool(name+'.frequency_pool',aux,(height,1),(1,1),s[temporal_src+'.0:in'],'source_QAT')
                temporal=self.conv(name+'.temporal',temporal_src+'.0',temporal,s[src+'.f1.1:in'],bn_name=temporal_src+'.1',relu=True)
                temporal=self.conv(name+'.pointwise',src+'.f1.1',temporal)
                x=self.add(name+'.residual',[temporal,aux]+([] if transition else [identity]),s[src+':out'],'source_QAT')
        x=self.conv('classifier_depthwise','classifier.0',x,s['classifier.1:in'])
        x=self.conv('classifier_project','classifier.1',x,s['classifier.3:out'],bn_name='classifier.2',relu=True)
        x=self.pool('classifier_pool',x,(1,101),(1,101),s['classifier.5:in'],'source_QAT')
        self.conv('logits','classifier.5',x)
        if len(self.nodes)!=69 or set(self.calibration['activation_scales'])!=set(self.outputs)-{'input'}:
            raise ValueError('V3 requires exact 69-node calibrated graph')
        return dict(type='IntegerGraph',input_names=['input'],output_names=['logits'],nodes=self.nodes)


def export(args):
    _, cp=source_model()
    calibration=json.loads(args.calibration.read_text())
    if (calibration['format']!=PROFILE or calibration['split']!='calibration'
        or calibration['source_checkpoint_sha256']!=sha256(PACKAGE/'evidence/qat/best.pth')):
        raise ValueError('Calibration identity mismatch')
    cache_path=ROOT/calibration['feature_cache']['path']
    index_path=ROOT/calibration['index']['path']
    if sha256(cache_path)!=calibration['feature_cache']['sha256'] or sha256(index_path)!=calibration['index']['sha256']:
        raise ValueError('Calibration provenance mismatch')
    inputs, labels, cache_meta=cache(cache_path,index_path)
    if cache_meta['input_scale']!=calibration['input_scale']: raise ValueError('FE scale mismatch')
    weights={}
    for name,tensor in cp['model'].items():
        if name.endswith('.weight') and tensor.ndim==4:
            scale=tensor.detach().abs().amax((1,2,3)).clamp_min(1e-12)/127
            q=(tensor/scale[:,None,None,None]).round().clamp(-127,127).to(torch.int8)
            weights[name[:-7]]=dict(q=q,scale=scale)
    quant=dict(weights=weights,activation_scales=cp['activation_scales'])
    network=json.loads((PACKAGE/'network.json').read_text())
    builder=Builder(cp['model'],quant,network,calibration)
    graph=builder.build()
    numeric=dict(version=NUMERIC_VERSION,activation='signed_int8_per_tensor_symmetric',weight='signed_int8_per_output_channel_symmetric',
        bias_and_mac='signed_int32',fixed_point_product='signed_int64',rounding='round_to_nearest_ties_to_even',
        saturation='at_int8_operator_boundaries',tensor_layout='NCHW',zero_point=0,endianness='little')
    metadata=dict(deployment_profile=PROFILE,temporal_profile='full_causal_v1',numeric_contract=numeric,
        source_checkpoint_sha256=sha256(PACKAGE/'evidence/qat/best.pth'),calibration_sha256=sha256(args.calibration),
        quantization_status='fixed_FE_train_calibrated_accuracy_pending',scale_ledger=builder.ledger,
        graph_statistics=dict(node_count=69,operation_counts=dict(Counter(n['op'] for n in graph['nodes']))),
        model=dict(num_classes=12,input=dict(name='input',dtype='int8',shape=[None,1,40,101],qmin=-128,qmax=127,zero_point=0,scale=builder.input_scale),
            output=dict(name='logits',dtype='int8',graph_shape=[None,12,1,1],logical_shape=[None,12],qmin=-128,qmax=127,zero_point=0,scale=builder.outputs['logits'][0])))
    canonical=write_bundle(args.output,builder.arrays,metadata,graph)
    # One sample per class from training calibration; never select scales on golden/test.
    selected=[int(np.flatnonzero(labels==label)[0]) for label in range(12)]
    x=inputs[selected]
    logits,captures=CausalGraphReference(args.output).run(x)
    arrays=dict(input=x,logits=logits,labels=labels[selected].astype('<i8'),predictions=logits.argmax(1).astype('<i8'))
    records=[]
    for i,node in enumerate(graph['nodes']):
        key=f'node.{i:03d}.{node["name"]}'
        arrays[key]=captures[node['name']]
        records.append(dict(index=i,node=node['name'],op=node['op'],tensor=key,shape=list(arrays[key].shape)))
    golden=dict(format='bcresnet_integer_golden_v1',numeric_contract_version=NUMERIC_VERSION,
        canonical_bundle_sha256=canonical['bundle_sha256'],canonical_manifest_sha256=sha256(args.output/'manifest.json'),
        deployment_profile=PROFILE,num_samples=len(x),node_capture_count=69,node_captures=records,
        input_tensor='input',logits_tensor='logits',predictions_tensor='predictions',labels_tensor='labels',
        samples=[dict(index=i,calibration_index=v) for i,v in enumerate(selected)])
    write_bundle(args.output/'golden',arrays,golden)
    print('PASS V3 export: 69 nodes, 12 training golden samples',flush=True)


def compile_model(args):
    from tools import lower_kws_w8a8 as lower, compile_kws_w8a8 as compiler
    from tools.w8a8_bundle_reader import load_bundle
    bundle=load_bundle(args.bundle)
    ir=lower.lower_bundle(bundle)
    # Geometry is new; the historical control-only route remains explicit.
    control=json.loads((ROOT/'model/v1/specs/kws_nfu69.json').read_text())
    for row,item in zip(control['descriptors'],ir['descriptors']):
        shape=item['abi_shape_projection']
        for key in ('cin','cout','hin','hout','width','expected_output_count','kernel_h','kernel_w','stride_h','stride_w','dilation_log2'):
            if key in shape:row[key]=shape[key]
        if 'pad_mode' in shape:row['pad']=shape['pad_mode']
    args.output.mkdir(parents=True,exist_ok=False)
    baseline=args.output/'control_schedule.json'
    baseline.write_text(json.dumps(control,indent=2)+'\n',encoding='utf-8')
    (args.output/'lowering.json').write_bytes(lower.canonical_json_bytes(ir))
    program=compiler.compile_program(canonical_bundle=bundle,lowering_ir=ir,baseline_spec=baseline,
        golden_bundle=load_bundle(args.bundle/'golden'),model_id=0x56423331,program_id=0x56503331)
    compiler.write_outputs(program,args.output/'image')
    print('PASS V3 ABI2 image',program.program_report['artifacts']['image_sha256'])


def evaluate(args):
    from tools.evaluate_kws_fixed_fe import metrics, save
    from tools.kws_causal_fast_reference import FastCausalReference
    import hashlib
    import time
    args.output.mkdir(parents=True,exist_ok=False)
    started=time.monotonic()
    report=dict(format='kws_v3_fixed_fe_accuracy_v1',status='running',fitting_performed=False,
        allowed_accuracy_loss_percentage_points=0.5,
        source_sha256={p:sha256(ROOT/p) for p in ('tools/kws_v3_model.py',
            'tools/kws_causal_fast_reference.py','tools/kws_causal_graph_reference.py')})
    try:
        x,labels,meta=cache(args.cache,args.index)
        if meta['split'] not in ('validation','official_test'):raise ValueError('Evaluation split required')
        for i,row in enumerate(meta['samples']):
            if row['index']!=i or hashlib.sha256(x[i].tobytes()).hexdigest()!=row['input_A8_sha256']:
                raise ValueError('Per-sample cache mismatch')
        model,_=source_model()
        fast=FastCausalReference(args.bundle)
        if fast.bundle.manifest['metadata']['model']['input']['scale']!=meta['input_scale']:
            raise ValueError('Input scale mismatch')
        report.update(split=meta['split'],sample_count=len(x),index_sha256=sha256(args.index),
            cache_sha256=sha256(args.cache),checkpoint_sha256=sha256(PACKAGE/'evidence/qat/best.pth'),
            manifest_sha256=sha256(args.bundle/'manifest.json'))
        chosen=[int(np.flatnonzero(labels==i)[0]) for i in range(12)]
        expected,columns=CausalGraphReference(args.bundle).run(x[chosen])
        actual,accelerated,_=fast.run(x[chosen],capture=True)
        np.testing.assert_array_equal(actual,expected)
        if len(columns)!=69:raise ValueError('Incomplete V3 captures')
        for key in columns:np.testing.assert_array_equal(accelerated[key],columns[key],err_msg=key)
        report['oracle_crosscheck']=dict(sample_indices=chosen,nodes=69,
            compared_values=sum(v.size for v in columns.values()),differences=0)
        integer,float_logits=[],[]
        clipping={}
        with torch.inference_mode():
            for start in range(0,len(x),16):
                batch=x[start:start+16]
                values,_,stats=fast.run(batch)
                integer.append(values)
                float_logits.append(model(torch.from_numpy(batch.astype(np.float32))*meta['input_scale']).numpy().reshape(len(batch),12))
                for layer,counts in stats.items():
                    target=clipping.setdefault(layer,dict(values=0,clipped=0,rails=0))
                    for k,v in counts.items():target[k]+=v
                if start%128==0:
                    report['evaluated']=min(start+16,len(x));save(args.output/'report.json',report)
                    print('EVALUATE',report['evaluated'],len(x),flush=True)
        integer=np.concatenate(integer);float_logits=np.concatenate(float_logits)
        report['results']=dict(abi2=metrics(labels,integer.argmax(1)),source_float=metrics(labels,float_logits.argmax(1)))
        loss=100*(report['results']['source_float']['accuracy']-report['results']['abi2']['accuracy'])
        report.update(accuracy_loss_percentage_points=loss,accuracy_gate_passed=loss<=0.5,
            integer_clipping_by_layer=clipping,
            limitations=['GSC v0.01 local split, not original 4890 GSC v2 benchmark.',
                'Source training split overlap is not excluded; silence includes repeated zeros.',
                'Finite 101-frame accuracy, not continuous FAR/FRR or RTL evidence.'])
        np.savez(args.output/'outputs.npz',labels=labels,abi2=integer,source_float=float_logits)
        report['outputs_sha256']=sha256(args.output/'outputs.npz')
        if not all(sha256(ROOT/p)==h for p,h in report['source_sha256'].items()):raise ValueError('Source changed during evaluation')
        report['status']='PASS' if loss<=0.5 else 'ACCURACY_GATE_FAILED'
        print(report['status'], 'loss_pp=',loss,flush=True)
    except Exception as error:
        report.update(status='FAIL',error=repr(error));raise
    finally:
        report['elapsed_seconds']=time.monotonic()-started
        save(args.output/'report.json',report)


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    sub=p.add_subparsers(dest='command',required=True)
    c=sub.add_parser('calibrate'); c.add_argument('--cache',type=Path,required=True);c.add_argument('--index',type=Path,required=True)
    e=sub.add_parser('export');e.add_argument('--calibration',type=Path,required=True)
    b=sub.add_parser('compile');b.add_argument('--bundle',type=Path,required=True)
    v=sub.add_parser('evaluate')
    for name in ('cache','index','bundle'):v.add_argument('--'+name,type=Path,required=True)
    for command in (c,e,b,v):command.add_argument('--output',type=Path,required=True)
    args=p.parse_args();torch.set_num_threads(4);torch.use_deterministic_algorithms(True)
    for name in ('cache','index','calibration','output','bundle'):
        if hasattr(args,name):setattr(args,name,getattr(args,name).resolve())
    {'calibrate':calibrate,'export':export,'compile':compile_model,'evaluate':evaluate}[args.command](args)
