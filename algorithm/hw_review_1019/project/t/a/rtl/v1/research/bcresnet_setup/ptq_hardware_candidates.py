"""Training-only MSE W8A8 PTQ of screened/trained hardware candidates.

Same 960 calibration indices, absmax starting range and 64 MSE thresholds as
the full-causal reference. ExplicitTransitionBlock boundaries are included.
No QAT; float Q/DQ operators, real INT8 persistent streaming history buffers.
"""
import os,sys,json,math,hashlib,traceback
from pathlib import Path
sys.path.insert(0,os.environ['BCRESNET_SOURCE_ROOT'])
import torch
from torch import nn
from torch.utils.data import DataLoader,Subset
from hardware_candidate_model import build_candidate,CONFIGS
from train_fp32 import IndexedSpeech,evaluate,seed_all
from performance_preprocess import CachedNoisePreprocess
from ptq_causal_streaming import qdq,pack,write,QuantStream

HERE=Path(__file__).parent
OUT=HERE/'hardware_mse_ptq'
ROOT=Path('E:/bcresnet_runtime')


def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()


def activation_boundaries(model):
    result={}
    for name,module in model.named_modules():
        block=module.__class__.__name__ in ('BCResBlock','ExplicitTransitionBlock')
        if isinstance(module,nn.Conv2d) or block:result[name+':in']=(module,'in')
        if block or name.endswith('.f2') or name=='classifier.3':result[name+':out']=(module,'out')
    assert len(result)==81
    assert sum(key.endswith(':in') and len(key.split(':')[0].split('.'))==3
               and key.startswith('BCBlocks.') for key in result)==12
    return result


@torch.no_grad()
def main():
    if OUT.exists():raise FileExistsError(OUT)
    OUT.mkdir()
    seed_all(0);torch.set_num_threads(4)
    torch.backends.cudnn.benchmark=False;torch.backends.cudnn.deterministic=True
    torch.backends.cuda.matmul.allow_tf32=False;torch.backends.cudnn.allow_tf32=False
    device='cuda:0'
    data=ROOT/'data';index=data/'indexes_v2_seed0'
    train=IndexedSpeech(index/'train.json',data)
    valid=IndexedSpeech(index/'valid.json',data)
    test=IndexedSpeech(index/'official_test.json',data)
    calibration_source=HERE/'v2_full_mse_diagnosis/calibration.json'
    ids=json.loads(calibration_source.read_text())['indices']
    assert len(ids)==960 and len(set(ids))==960
    assert all(sum(train.rows[i]['label']==c for i in ids)==80 for c in range(12))
    frontend=CachedNoisePreprocess(str(data/'speech_commands_v0.02/_background_noise_'),device,specaug=False)
    summary=[]
    try:
        for name in ('align8_down','bn_all'):
            output=OUT/name;output.mkdir()
            source=ROOT/f'runs/gscv2_hw_{name}_seed0'
            assert json.loads((source/'status.json').read_text())['state']=='complete'
            checkpoint=source/'best.pth';checkpoint_sha=sha(checkpoint)
            cp=torch.load(checkpoint,map_location=device,weights_only=False)
            assert cp['config']['candidate']==name
            for split in ('train','valid','official_test'):
                assert sha(index/f'{split}.json')==cp['config']['data_index_sha256'][split]
            model=build_candidate(name).eval().to(device);model.load_state_dict(cp['model'],strict=True)
            entries=activation_boundaries(model)
            write(OUT/'status.json',dict(state='fp32_reload_test',candidate=name))
            fp32=evaluate(model,test,frontend,device,100,False,20000)
            saved=json.loads((source/'final_test.json').read_text())['best']['test']
            assert fp32['confusion_matrix']==saved['confusion_matrix'], 'FP32 source not reproduced'
            write(output/'fp32_reload_test.json',fp32)
            write(OUT/'status.json',dict(state='training_calibration',candidate=name))
            samples={k:[] for k in entries};maxima={k:0. for k in entries};handles=[]
            def observe(x,key):
                flat=x.detach().flatten()
                maxima[key]=max(maxima[key],float(flat.abs().max()))
                stride=max(1,math.ceil(flat.numel()/8192))
                samples[key].append(flat[::stride].clone())
            for key,(module,kind) in entries.items():
                def pre(m,args,k=key):observe(args[0],k)
                def post(m,args,y,k=key):observe(y,k)
                handles.append(module.register_forward_pre_hook(pre) if kind=='in' else module.register_forward_hook(post))
            stream_inputs=[]
            for wave,labels in DataLoader(Subset(train,ids),batch_size=100,shuffle=False):
                features=frontend(wave.to(device),labels.to(device),is_train=False,augment=False)
                model(features)
                if not stream_inputs:stream_inputs=[x.unsqueeze(0).cpu() for x in features[:3]]
            for handle in handles:handle.remove()
            scales={};details={}
            for key,parts in samples.items():
                x=torch.cat(parts);absolute=max(maxima[key]/127,1e-12)
                best=(float('inf'),absolute,1.)
                for fraction in torch.linspace(.05,1.,64).tolist():
                    scale=absolute*fraction;error=float((qdq(x,scale)-x).square().mean())
                    if error<best[0]:best=(error,scale,fraction)
                scales[key]=best[1];details[key]=dict(mse=best[0],fraction=best[2],absmax=maxima[key])
            write(output/'calibration.json',dict(method='training960 MSE 64 thresholds, <=8192 samples per batch/node',
                  indices=ids,train_index_sha256=sha(index/'train.json'),source_checkpoint_sha256=checkpoint_sha,
                  calibration_source_indices_sha256=sha(calibration_source),activation_scales=scales,details=details))
            del samples
            weights={}
            for key,module in model.named_modules():
                if isinstance(module,nn.Conv2d):
                    scale=module.weight.abs().amax((1,2,3)).clamp_min(1e-12)/127
                    q=pack(module.weight,scale[:,None,None,None])
                    module.weight.copy_(q.float()*scale[:,None,None,None])
                    weights[key]=dict(q=q.cpu(),scale=scale.cpu())
            for key,(module,kind) in entries.items():
                def pre(m,args,k=key):return (qdq(args[0],scales[k]),)+args[1:]
                def post(m,args,y,k=key):return qdq(y,scales[k])
                if kind=='in':module.register_forward_pre_hook(pre)
                else:module.register_forward_hook(post)
            torch.save(dict(weights=weights,activation_scales=scales,candidate=name,
                            config=CONFIGS[name],source_checkpoint_sha256=checkpoint_sha),output/'int8_weights_scales.pth')
            evaluations={}
            for split,dataset in [('valid',valid),('official_test',test)]:
                write(OUT/'status.json',dict(state='quantized_evaluation',candidate=name,split=split))
                evaluations[split]=evaluate(model,dataset,frontend,device,100,False,20000)
                write(output/'evaluation.json',evaluations)
                print(json.dumps(dict(candidate=name,split=split,accuracy=evaluations[split]['accuracy_pct'])),flush=True)
            write(OUT/'status.json',dict(state='streaming_verification',candidate=name))
            model.cpu();torch.set_num_threads(1);cases=[]
            for features in stream_inputs:
                expected=model(features)
                y=model.cnn_head(features)
                for stage in model.BCBlocks:
                    for block in stage:y=block(y)
                expected_features=model.classifier[:4](y)
                frames=[];stream=QuantStream(model,scales,lambda x:frames.append(x.clone()))
                for i in range(features.shape[-1]):stream.feed(features[...,i:i+1])
                actual=stream.finish();actual_features=torch.cat(frames,dim=-1)
                torch.testing.assert_close(actual_features,expected_features,atol=2e-4,rtol=2e-4)
                torch.testing.assert_close(actual,expected,atol=2e-4,rtol=2e-4)
                assert all(t.dtype==torch.int8 for node in stream.nodes for t in node.tensors())
                cases.append(dict(logit_error=float((actual-expected).abs().max()),
                    feature_error=float((actual_features-expected_features).abs().max()),state_bytes=stream.peak_bytes))
            verification=dict(result='PASS',cases=cases,actual_state_bytes=max(c['state_bytes'] for c in cases),
                scale_metadata_bytes=len(scales)*4,
                state_scope='INT8 histories/residuals + INT32 pooling sum + INT64 count; metadata separately reported')
            write(output/'streaming_verification.json',verification)
            report=dict(candidate=name,parameters=CONFIGS[name]['parameters'],fp32_test=fp32,
                        ptq_test=evaluations['official_test'],validation=evaluations['valid'],
                        streaming=verification,source_checkpoint_sha256=checkpoint_sha,
                        limitation='W8A8 Q/DQ software simulation; BN/SSN/SiLU/conv remain floating operators; not independent integer network')
            write(output/'report.json',report);summary.append(report);write(OUT/'summary.json',summary)
            torch.set_num_threads(4)
        lines=['# 硬件候选 W8A8 MSE PTQ（seed0）','',
               '训练集每类80条共960条校准，固定与先前全因果MSE相同的索引和阈值搜索规则，无QAT，未用验证/测试选择范围。FP32重载完整混淆矩阵与原报告一致。','',
               '|候选|FP32测试|MSE PTQ测试|正确数/总数|实际INT8流式状态byte|',
               '|---|---:|---:|---|---:|']
        for r in summary:
            t=r['ptq_test'];lines.append(f'|{r["candidate"]}|{r["fp32_test"]["accuracy_pct"]:.6f}%|{t["accuracy_pct"]:.6f}%|{t["correct"]}/{t["samples"]}|{r["streaming"]["actual_state_bytes"]}|')
        lines+=['','此表为Q/DQ模拟准确率，不是导出整数网络的独立准确率。卷积权重和激活边界为对称INT8；卷积/归一化/SiLU仍浮点。实际流式缓存使用INT8，pool sum为INT32、计数INT64，尺度元数据各324byte单列；排除权重/前端/Python/临时workspace。三条真实特征的逐帧特征及logits核验通过，不代表全部测试都采用逐帧执行。',
                '所有81个边界均包含ExplicitTransitionBlock，不能复用仅识别BCResBlock的旧选择器而漏掉候选残差边界。']
        (OUT/'RESULTS.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')
        write(OUT/'status.json',dict(state='complete',candidates=list(CONFIGS)))
    except Exception:
        write(OUT/'status.json',dict(state='failed',traceback=traceback.format_exc()));raise


if __name__=='__main__':main()
