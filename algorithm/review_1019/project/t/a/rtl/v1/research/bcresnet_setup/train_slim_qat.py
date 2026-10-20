"""Fixed-MSE-range W8A8 QAT for a slim checkpoint; validation only.

Float master weights, STE rounding, clipped gradients, per-output-channel
weight scales recomputed each forward. BN/SSN running statistics frozen.
This models the existing PTQ boundaries, not the ABI2 integer execution graph.
"""
import argparse
import json
import os
import sys
import time
from pathlib import Path
from types import MethodType

import numpy as np
import torch
from torch import nn
from torch.nn import functional as F
from torch.utils.data import DataLoader

import train_slim_channels as slim
from ptq_int8 import sha256, selected_activation_nodes


class QuantizeSTE(torch.autograd.Function):
    @staticmethod
    def forward(ctx, value, scale):
        scaled = value / scale
        ctx.save_for_backward((scaled >= -127) & (scaled <= 127))
        return scaled.round().clamp(-127, 127) * scale

    @staticmethod
    def backward(ctx, gradient):
        (mask,) = ctx.saved_tensors
        return gradient * mask, None


def qdq(value, scale):
    return QuantizeSTE.apply(value, scale)


def weight_scale(weight):
    return weight.detach().abs().amax(dim=(1, 2, 3)).clamp_min(1e-12)[:, None, None, None] / 127


def quantized_conv_forward(module, inputs):
    weight = qdq(module.weight, weight_scale(module.weight))
    return module._conv_forward(inputs, weight, module.bias)


class QATModel(nn.Module):
    def __init__(self, inner, scales):
        super().__init__()
        self.inner = inner
        self.scales = dict(scales)
        nodes = selected_activation_nodes(inner)
        if set(scales) != set(nodes) | {'input_features'}:
            raise ValueError('Calibration boundaries do not match model')
        if not all(np.isfinite(s) and s > 0 for s in scales.values()):
            raise ValueError('Invalid quantization scale')
        self.handles = []
        for name, module in nodes.items():
            def hook(_module, _inputs, output, key=name):
                return qdq(output, self.scales[key])
            self.handles.append(module.register_forward_hook(hook))
        for module in inner.modules():
            if isinstance(module, nn.Conv2d):
                module.forward = MethodType(quantized_conv_forward, module)

    def forward(self, features):
        return self.inner(qdq(features, self.scales['input_features']))

    def train_with_frozen_bn(self):
        self.train()
        for module in self.inner.modules():
            if isinstance(module, nn.modules.batchnorm._BatchNorm):
                module.eval()


def build_model(config, state, device):
    indices = {int(k): v for k, v in config['selected_indices'].items()}
    inner = slim.SlimBCResNets(config['stage_channels'], indices).to(device)
    if config.get('temporal_activation', 'silu') == 'relu':
        from train_a1_activation import replace_temporal_silu
        changed = replace_temporal_silu(inner)
        assert changed == config['replaced_activation_modules']
    inner.load_state_dict(state, strict=True)
    assert sum(isinstance(m, nn.SiLU) for m in inner.modules()) == (0 if config.get('temporal_activation') == 'relu' else 12)
    return inner


def write_json(path, data):
    temp = path.with_suffix(path.suffix + '.tmp')
    temp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    temp.replace(path)


def save_checkpoint(path, model, epoch, result, config, optimizer=None):
    state = dict(model=model.inner.state_dict(), activation_scales=model.scales,
                 epoch=epoch, validation=result, config=config,
                 method='QAT float master weights; fixed MSE W8A8 Q/DQ with clipped STE')
    if optimizer is not None:
        state['optimizer'] = optimizer.state_dict()
    temp = path.with_suffix('.pth.tmp')
    torch.save(state, temp)
    temp.replace(path)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--source-run', type=Path, required=True)
    p.add_argument('--ptq-run', type=Path, required=True)
    p.add_argument('--out-dir', type=Path, required=True)
    p.add_argument('--epochs', type=int, default=20)
    p.add_argument('--lr', type=float, default=0.0001)
    p.add_argument('--batch-size', type=int, default=100)
    p.add_argument('--seed', type=int, default=0)
    p.add_argument('--smoke', action='store_true')
    args = p.parse_args()
    if args.epochs < 1 or args.lr <= 0:
        p.error('epochs and lr must be positive')
    if args.out_dir.exists():
        raise FileExistsError(args.out_dir)
    sys.path.insert(0, 'E:/bcresnet_runtime')
    sys.path.insert(0, os.environ['BCRESNET_SOURCE_ROOT'])
    from train_fp32 import IndexedSpeech, evaluate
    from bcresnet import ConvBNReLU
    from utils import Preprocess
    slim.w1.ConvBNReLU = ConvBNReLU
    slim.w1.seed_all(args.seed)
    torch.set_num_threads(4)
    torch.backends.cudnn.benchmark = False
    torch.backends.cudnn.deterministic = True
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    device = torch.device('cuda:0')
    source = args.source_run / 'best.pth'
    checkpoint = torch.load(source, map_location=device, weights_only=False)
    diagnostics = json.loads((args.ptq_run / 'diagnostics.json').read_text(encoding='utf-8'))
    assert diagnostics['complete'] and diagnostics['source_checkpoint_sha256'] == sha256(source)
    scales = json.loads((args.ptq_run / 'mse_calibration.json').read_text(encoding='utf-8'))['scales']
    config = dict(checkpoint['config'])
    root = Path('E:/bcresnet_runtime/data')
    indexes = root / 'indexes_v1_seed0'
    for split in ('train', 'valid'):
        assert sha256(indexes / f'{split}.json') == config['data_index_sha256'][split]
    train = IndexedSpeech(indexes / 'train.json', root)
    valid = IndexedSpeech(indexes / 'valid.json', root)
    if args.smoke:
        train.rows = train.rows[:200]
    loader = DataLoader(train, batch_size=args.batch_size, shuffle=True, num_workers=0,
                        generator=torch.Generator().manual_seed(args.seed))
    noise = str(root / 'speech_commands_v0.01/_background_noise_')
    train_frontend = Preprocess(noise, device, specaug=False)
    eval_frontend = Preprocess(noise, device, specaug=False)
    inner = build_model(config, checkpoint['model'], device)
    inner.eval()
    stats = slim.model_stats(inner, device)
    model = QATModel(inner, scales).to(device).eval()
    initial = evaluate(model, valid, eval_frontend, device, 100, False, 4242)
    expected = diagnostics['cases']['mse_all_int8']['validation']
    assert initial['confusion_matrix'] == expected['confusion_matrix'], 'QAT initial inference differs from MSE PTQ'
    config.update(qat=dict(source_checkpoint=str(source.resolve()), source_sha256=sha256(source),
                           calibration_sha256=sha256(args.ptq_run / 'mse_calibration.json'),
                           script_sha256=sha256(Path(__file__)),
                           epochs=args.epochs, lr=args.lr, batch_size=args.batch_size, seed=args.seed,
                           optimizer='SGD momentum=0.9 weight_decay=0.0001; fresh cosine eta_min=lr/100',
                           activation_scales='fixed training-calibrated MSE',
                           weight_scales='per-output-channel absmax, recomputed from detached float master weights',
                           gradient='STE inside [-127,127], zero outside; no gradients for scales',
                           bn='running stats frozen; affine parameters trainable',
                           gradient_clip_norm=5.0,
                           train_samples=len(train), validation_samples=len(valid), smoke=args.smoke),
                  official_test_used=False, hardware_compatibility='Software W8A8 Q/DQ; BN/SSN and arithmetic float; not ABI2 bit-exact')
    args.out_dir.mkdir(parents=True)
    write_json(args.out_dir / 'config.json', config)
    optimizer = torch.optim.SGD(model.parameters(), lr=args.lr, momentum=0.9, weight_decay=0.0001)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, args.epochs, eta_min=args.lr / 100)
    best = initial
    best_epoch = 0
    save_checkpoint(args.out_dir / 'best.pth', model, 0, initial, config)
    write_json(args.out_dir / 'status.json', dict(state='started', initial_validation=initial))
    print(json.dumps(dict(state='started', initial_accuracy=initial['accuracy_pct'], model_stats=stats)), flush=True)
    bn_buffers = {k: v.clone() for k, v in inner.state_dict().items()
                  if k.endswith(('running_mean', 'running_var', 'num_batches_tracked'))}
    for epoch in range(1, args.epochs + 1):
        start = time.perf_counter()
        model.train_with_frozen_bn()
        loss_sum = correct = total = 0
        for batch, (wave, labels) in enumerate(loader):
            wave, labels = wave.to(device), labels.to(device)
            features = train_frontend(wave, labels=labels, augment=True)
            optimizer.zero_grad(set_to_none=True)
            logits = model(features)
            loss = F.cross_entropy(logits, labels)
            if not torch.isfinite(loss):
                raise RuntimeError('Nonfinite QAT loss')
            loss.backward()
            if epoch == 1 and batch == 0:
                gradients = [m.weight.grad for m in inner.modules() if isinstance(m, nn.Conv2d)]
                assert all(g is not None and torch.isfinite(g).all() for g in gradients)
                assert sum(g.abs().sum().item() for g in gradients) > 0, 'No convolution gradient through quantizers'
            torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0, error_if_nonfinite=True)
            optimizer.step()
            loss_sum += loss.item() * labels.numel()
            total += labels.numel()
            correct += int((logits.argmax(-1) == labels).sum())
        scheduler.step()
        model.eval()
        result = evaluate(model, valid, eval_frontend, device, 100, False, 4242)
        assert all(torch.equal(inner.state_dict()[k], v) for k, v in bn_buffers.items())
        row = dict(epoch=epoch, train_loss=loss_sum/total, train_accuracy_pct=100*correct/total,
                   validation=result, seconds=time.perf_counter()-start, lr_next=scheduler.get_last_lr()[0])
        with (args.out_dir / 'metrics.jsonl').open('a', encoding='utf-8') as f:
            f.write(json.dumps(row) + '\n')
        save_checkpoint(args.out_dir / 'last.pth', model, epoch, result, config, optimizer)
        if result['correct'] > best['correct']:
            best, best_epoch = result, epoch
            save_checkpoint(args.out_dir / 'best.pth', model, epoch, result, config)
        write_json(args.out_dir / 'status.json', dict(state='epoch_complete', **row,
                   best_validation_accuracy_pct=best['accuracy_pct'], best_epoch=best_epoch))
        print(json.dumps(dict(epoch=epoch, accuracy=result['accuracy_pct'], best=best['accuracy_pct'], seconds=row['seconds'])), flush=True)
    saved = torch.load(args.out_dir / 'best.pth', map_location=device, weights_only=False)
    reloaded = QATModel(build_model(config, saved['model'], device), saved['activation_scales']).to(device).eval()
    verified = evaluate(reloaded, valid, eval_frontend, device, 100, False, 4242)
    assert verified['confusion_matrix'] == best['confusion_matrix']
    qweights, wscales = {}, {}
    for name, module in reloaded.inner.named_modules():
        if isinstance(module, nn.Conv2d):
            scale = weight_scale(module.weight)
            qweights[name] = (module.weight.detach()/scale).round().clamp(-127,127).to(torch.int8).cpu().numpy()
            wscales[name] = scale.flatten().cpu().tolist()
    np.savez(args.out_dir / 'conv_weights_int8.npz', **qweights)
    write_json(args.out_dir / 'quantization_scales.json', dict(activation=saved['activation_scales'], weights=wscales))
    write_json(args.out_dir / 'checkpoint_verification.json', dict(saved_result_reproduced=True,
               source_checkpoint_sha256=sha256(source), checkpoint_sha256=sha256(args.out_dir/'best.pth'),
               epoch=best_epoch, validation=verified, model_stats=stats, temporal_activation=config['temporal_activation'],
               quantized_kernel_bytes=sum(q.nbytes for q in qweights.values()), official_test_used=False))
    write_json(args.out_dir / 'status.json', dict(state='complete', epochs=args.epochs,
               initial_validation=initial, best_validation_accuracy_pct=best['accuracy_pct'], best_epoch=best_epoch,
               checkpoint_verified=True, official_test_used=False))
    print(json.dumps(dict(state='complete', best=best['accuracy_pct'], best_epoch=best_epoch)), flush=True)


if __name__ == '__main__':
    main()
