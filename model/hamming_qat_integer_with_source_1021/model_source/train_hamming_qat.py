"""Fixed-range W8A8 QAT for the completed Hamming combined candidate."""
import argparse
import ctypes
import hashlib
import json
import sys
import time
import traceback
from pathlib import Path
from types import MethodType

import numpy as np
import torch
from torch import nn
from torch.nn import functional as F
from torch.utils.data import DataLoader

from combined_causal_model import build_candidate, CONFIGS
from frontend_hamming import HammingPreprocess, window_metadata
from performance_preprocess import cached_dataset_class
from train_hardware_candidates import IndexedSpeech, evaluate, seed_all, rng_state, restore_rng, write_json
from train_slim_qat import qdq, weight_scale
from ptq_hamming_combined import activation_boundaries

HERE = Path(__file__).resolve().parent
SOURCE = Path('E:/bcresnet_runtime/runs/gscv2_hw_align8_bn_relu_hamming_seed0')
PTQ = HERE/'hamming_combined_mse_ptq/align8_bn_relu'
OUT = HERE/'runs/hamming_combined_qat_seed0'


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def qat_conv(module, inputs, weight, bias):
    # Preserve CausalConv2d.forward and its explicit left padding.
    return nn.Conv2d._conv_forward(module, inputs, qdq(weight, weight_scale(weight)), bias)


class QATModel(nn.Module):
    def __init__(self, state, scales, device):
        super().__init__()
        self.inner = build_candidate('align8_bn_relu').to(device)
        self.inner.load_state_dict(state, strict=True)
        self.scales = dict(scales)
        entries = activation_boundaries(self.inner)
        assert set(entries) == set(scales)
        assert all(np.isfinite(s) and s > 0 for s in scales.values())
        for key, (module, kind) in entries.items():
            def pre(m, args, k=key):
                return (qdq(args[0], self.scales[k]),) + args[1:]
            def post(m, args, y, k=key):
                return qdq(y, self.scales[k])
            if kind == 'in':
                module.register_forward_pre_hook(pre)
            else:
                module.register_forward_hook(post)
        for module in self.inner.modules():
            if isinstance(module, nn.Conv2d):
                module._conv_forward = MethodType(qat_conv, module)

    def forward(self, x):
        return self.inner(x)

    def train_frozen_bn(self):
        self.train()
        for module in self.inner.modules():
            if isinstance(module, nn.modules.batchnorm._BatchNorm):
                module.eval()


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--resume', action='store_true')
    args = p.parse_args()
    if not args.resume:
        if OUT.exists():
            raise FileExistsError(OUT)
        OUT.mkdir(parents=True)
    seed_all(0)
    torch.set_num_threads(4)
    torch.backends.cudnn.benchmark = False
    torch.backends.cudnn.deterministic = True
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    device = 'cuda:0'
    cp = torch.load(SOURCE/'best.pth', map_location=device, weights_only=False)
    calibration = json.loads((PTQ/'calibration.json').read_text())
    report = json.loads((PTQ/'report.json').read_text())
    assert calibration['source_checkpoint_sha256'] == sha(SOURCE/'best.pth') == report['source_checkpoint_sha256']
    assert cp['config']['frontend'] == calibration['frontend'] == window_metadata()
    assert cp['config']['combined_model_sha256'] == CONFIGS['align8_bn_relu']['combined_model_sha256']
    config = dict(source_config=cp['config'], source_sha256=sha(SOURCE/'best.pth'),
                  calibration_sha256=sha(PTQ/'calibration.json'), frontend=window_metadata(),
                  epochs=20, lr=0.00002, batch_size=100, seed=0,
                  method='W8A8 fixed training MSE ranges; clipped STE; per-channel dynamic weight scales',
                  optimizer='SGD momentum0.9 weight_decay0.0001; cosine eta_min=lr/100',
                  bn='frozen running statistics; trainable affine', validation='no augmentation; fixed RNG20000',
                  selection='validation best including epoch0; official test only after best frozen',
                  limitation='floating Q/DQ simulation; not integer engine or RTL validation',
                  source_files_sha256={name:sha(HERE/name) for name in
                    ['train_hamming_qat.py','train_slim_qat.py','ptq_hamming_combined.py',
                     'frontend_hamming.py','combined_causal_model.py','train_hardware_candidates.py',
                     'performance_preprocess.py','hardware_candidate_model.py','causal_bcresnet.py']})
    if args.resume:
        assert json.loads((OUT/'config.json').read_text()) == config
    else:
        write_json(OUT/'config.json', config)
    data = Path('E:/bcresnet_runtime/data')
    index = data/'indexes_v2_seed0'
    for split, digest in cp['config']['data_index_sha256'].items():
        assert sha(index/f'{split}.json') == digest
    dataset = cached_dataset_class(IndexedSpeech)
    train = dataset(index/'train.json', data)
    valid = dataset(index/'valid.json', data)
    test = dataset(index/'official_test.json', data)
    front = HammingPreprocess(str(data/'speech_commands_v0.02/_background_noise_'), device, specaug=False)
    model = QATModel(cp['model'], calibration['activation_scales'], device).eval()
    optimizer = torch.optim.SGD(model.parameters(), lr=config['lr'], momentum=.9, weight_decay=.0001)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, 20, eta_min=config['lr']/100)
    start = 0
    if args.resume:
        saved = torch.load(OUT/'last.pth', map_location=device, weights_only=False)
        model.inner.load_state_dict(saved['model'])
        optimizer.load_state_dict(saved['optimizer'])
        scheduler.load_state_dict(saved['scheduler'])
        start, best = saved['epoch'], saved['best_validation']
        restore_rng(saved['rng'])
    else:
        initial = evaluate(model, valid, front, device, 100, False, 20000)
        assert initial['confusion_matrix'] == report['validation']['confusion_matrix'], 'Initial QAT does not match PTQ'
        write_json(OUT/'initial_verification.json',dict(result='PASS',validation=initial,scope='QAT inference reproduces PTQ full validation confusion matrix'))
        best = initial
        torch.save(dict(model=model.inner.state_dict(), activation_scales=model.scales,
                        epoch=0, validation=best, config=config), OUT/'best.pth')
    bn = {k:v.clone() for k,v in model.inner.state_dict().items()
          if k.endswith(('running_mean','running_var','num_batches_tracked'))}
    loader = DataLoader(train, batch_size=100, shuffle=True, num_workers=0)
    print(json.dumps(dict(state='START',start_epoch=start,epochs=20,initial_or_best=best['accuracy_pct'])),flush=True)
    for epoch in range(start+1,21):
        t0 = time.perf_counter()
        model.train_frozen_bn()
        loss_sum = correct = total = 0
        for step,(wave,labels) in enumerate(loader,1):
            wave,labels = wave.to(device),labels.to(device)
            features = front(wave,labels=labels,augment=True)
            optimizer.zero_grad(set_to_none=True)
            logits = model(features)
            loss = F.cross_entropy(logits,labels)
            assert torch.isfinite(loss)
            loss.backward()
            if step == 1:
                grads = [m.weight.grad for m in model.inner.modules() if isinstance(m,nn.Conv2d)]
                assert all(g is not None and torch.isfinite(g).all() for g in grads)
                assert sum(g.abs().sum().item() for g in grads) > 0
            torch.nn.utils.clip_grad_norm_(model.parameters(),5.,error_if_nonfinite=True)
            optimizer.step()
            total += labels.numel()
            correct += int((logits.argmax(-1)==labels).sum())
            loss_sum += loss.item()*labels.numel()
            if step % 50 == 0:
                state = dict(state='training',epoch=epoch,step=step,steps=len(loader),train_loss=loss_sum/total)
                write_json(OUT/'status.json',state)
                print(json.dumps(state),flush=True)
        scheduler.step()
        result = evaluate(model,valid,front,device,100,False,20000)
        assert all(torch.equal(model.inner.state_dict()[k],v) for k,v in bn.items())
        if result['correct'] > best['correct']:
            best = result
            torch.save(dict(model=model.inner.state_dict(),activation_scales=model.scales,epoch=epoch,
                            validation=best,config=config),OUT/'best.pth.tmp')
            (OUT/'best.pth.tmp').replace(OUT/'best.pth')
        row = dict(epoch=epoch,validation=result,train_loss=loss_sum/total,train_accuracy_pct=100*correct/total,
                   best_validation_accuracy_pct=best['accuracy_pct'],seconds=time.perf_counter()-t0)
        torch.save(dict(model=model.inner.state_dict(),activation_scales=model.scales,epoch=epoch,
                        best_validation=best,optimizer=optimizer.state_dict(),scheduler=scheduler.state_dict(),
                        rng=rng_state(),config=config),OUT/'last.pth.tmp')
        (OUT/'last.pth.tmp').replace(OUT/'last.pth')
        with (OUT/'metrics.jsonl').open('a') as f:
            f.write(json.dumps(row)+'\n')
        write_json(OUT/'status.json',dict(state='epoch_complete',**row))
        print(json.dumps(row),flush=True)
        if (OUT/'STOP_AFTER_EPOCH').exists():
            write_json(OUT/'status.json',dict(state='stopped_at_epoch_boundary',epoch=epoch))
            return
    saved = torch.load(OUT/'best.pth',map_location=device,weights_only=False)
    reloaded = QATModel(saved['model'],saved['activation_scales'],device).eval()
    verified = evaluate(reloaded,valid,front,device,100,False,20000)
    assert verified['confusion_matrix'] == saved['validation']['confusion_matrix']
    frozen_hash = sha(OUT/'best.pth')
    write_json(OUT/'checkpoint_verification.json',dict(result='PASS',epoch=saved['epoch'],validation=verified,checkpoint_sha256=frozen_hash))
    final = evaluate(reloaded,test,front,device,100,False,20000)
    assert sha(OUT/'best.pth') == frozen_hash
    write_json(OUT/'final_test.json',dict(epoch=saved['epoch'],test=final,checkpoint_sha256=frozen_hash))
    weights, scales = {}, {}
    for name,module in reloaded.inner.named_modules():
        if isinstance(module,nn.Conv2d):
            scale = weight_scale(module.weight)
            weights[name] = (module.weight.detach()/scale).round().clamp(-127,127).to(torch.int8).cpu().numpy()
            scales[name] = scale.flatten().cpu().tolist()
    np.savez(OUT/'conv_weights_int8.npz',**weights)
    write_json(OUT/'quantization_scales.json',dict(activation=saved['activation_scales'],weights=scales,frontend=window_metadata()))
    text = f'# Hamming组合模型 QAT\n\n20轮，seed0，固定MSE范围，冻结BN统计；验证集选择best（第{saved["epoch"]}轮）。\n\n|方法|测试准确率|\n|---|---:|\n|FP32|{report["fp32_test"]["accuracy_pct"]:.6f}%|\n|MSE PTQ|{report["ptq_test"]["accuracy_pct"]:.6f}%|\n|QAT|{final["accuracy_pct"]:.6f}%|\n\nQAT测试{final["correct"]}/{final["samples"]}。浮点Q/DQ模拟，尚非独立整数网络或RTL验证。\n'
    (OUT/'RESULTS.md').write_text(text,encoding='utf-8')
    write_json(OUT/'status.json',dict(state='complete',epochs=20,best_epoch=saved['epoch'],validation=verified,test=final))


if __name__ == '__main__':
    ctypes.windll.kernel32.SetThreadExecutionState(0x80000001)
    try:
        main()
    except Exception:
        if OUT.exists():
            write_json(OUT/'status.json',dict(state='failed',traceback=traceback.format_exc()))
        raise
    finally:
        ctypes.windll.kernel32.SetThreadExecutionState(0x80000000)
