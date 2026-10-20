# -*- coding: utf-8 -*-
"""比 W1 更激进的 stage 通道缩减（W2 / W3）。

在 W1 通道缩减去上泛化：stage 宽度可任意指定（head 16 与分类头扩展 32 固定，
每个 stage 起始 transition projection 保留）。通道索引按 960 条平衡训练校准样本的
平均绝对激活排序选择；从原版第 190 轮权重切片继承，20 轮 CE 微调（协议与 W1 完全一致）。
不读取官方测试集。

用法示例：
  python train_slim_channels.py --stage-channels 8,4,8,8 --tag w2
  python train_slim_channels.py --stage-channels 4,4,8,8 --tag w3
"""
import argparse
import json
import os
import random
import sys
import time
from collections import Counter
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from torch import nn
from torch.utils.data import DataLoader, Subset

import train_w1_channel_candidate as w1

ORIGINAL_WIDTHS = [8, 12, 16, 20]  # BC-ResNet-1 stage channels
HEAD = 16
CLF_IN = 32


class SlimBCResNets(nn.Module):
    """BC-ResNet-1 with per-stage widths stage_channels=[s0,s1,s2,s3]. Head (16)
    and classifier expansion (32) fixed; transition projection kept at every
    stage start, same construction rule as W1."""

    def __init__(self, stage_channels, keep_indices, official_model=None):
        super().__init__()
        self.keep_indices = keep_indices
        self.num_classes = 12
        self.n = [2, 2, 4, 4]
        self.c = [HEAD, *stage_channels, CLF_IN]
        self.s = [1, 2]
        self.cnn_head = nn.Sequential(
            nn.Conv2d(1, self.c[0], 5, (2, 1), 2, bias=False),
            nn.BatchNorm2d(self.c[0]), nn.ReLU(True))
        self.BCBlocks = nn.ModuleList([])
        for stage, count in enumerate(self.n):
            stage_blocks = nn.ModuleList()
            for block_index in range(count):
                in_channels = self.c[stage] if block_index == 0 else self.c[stage + 1]
                out_channels = self.c[stage + 1]
                stride = (2, 1) if stage in self.s and block_index == 0 else (1, 1)
                stage_blocks.append(w1.ExplicitTransitionBlock(
                    in_channels, out_channels, stage, stride, force_transition=(block_index == 0)))
            self.BCBlocks.append(stage_blocks)
        self.classifier = nn.Sequential(
            nn.Conv2d(self.c[-2], self.c[-2], (5, 5), bias=False,
                      groups=self.c[-2], padding=(0, 2)),
            nn.Conv2d(self.c[-2], self.c[-1], 1, bias=False),
            nn.BatchNorm2d(self.c[-1]), nn.ReLU(True),
            nn.AdaptiveAvgPool2d((1, 1)), nn.Conv2d(self.c[-1], 12, 1))
        if official_model is not None:
            self._transfer_from_teacher(official_model)

    def forward(self, x):
        x = self.cnn_head(x)
        for stage in self.BCBlocks:
            for block in stage:
                x = block(x)
        x = self.classifier(x)
        return x.view(-1, x.shape[1])

    @staticmethod
    def _ssn_channel_indices(channels, groups=5):
        return [c * groups + g for c in channels for g in range(groups)]

    def _transfer_from_teacher(self, teacher):
        """Weight inheritance from the original model; slicing rules identical to W1."""
        original = teacher.state_dict()
        source_channels = [list(range(HEAD)), *[list(range(w)) for w in ORIGINAL_WIDTHS],
                           list(range(CLF_IN))]
        for stage, kept in self.keep_indices.items():
            source_channels[stage + 1] = kept
        target_state = self.state_dict()

        for key, target in target_state.items():
            source = original[key]
            if key.startswith('BCBlocks.'):
                parts = key.split('.')
                stage, block = int(parts[1]), int(parts[2])
                out_keep = source_channels[stage + 1]
                in_keep = source_channels[stage]
                if '.f2.' in key and '.ssnorm.' in key and source.ndim > 0:
                    source = source[self._ssn_channel_indices(out_keep)]
                elif key.endswith('.f2.0.block.0.weight') and block == 0:
                    source = source[out_keep][:, in_keep]
                elif key.endswith('.f1.1.weight'):
                    source = source[out_keep][:, out_keep]
                elif '.f1.0.block.' in key and (key.endswith('.weight') or key.endswith('.bias')
                                                 or key.endswith('.running_mean') or key.endswith('.running_var')):
                    source = source[out_keep]
                elif '.f2.' in key and key.endswith('.block.0.weight'):
                    source = source[out_keep]
                elif '.f2.' in key and key.endswith('.block.1.weight') and '.ssnorm.' not in key:
                    source = source[out_keep]
                elif '.f2.' in key and key.endswith('.block.1.bias') and '.ssnorm.' not in key:
                    source = source[out_keep]
                elif '.f2.' in key and key.endswith('.block.1.running_mean') and '.ssnorm.' not in key:
                    source = source[out_keep]
                elif '.f2.' in key and key.endswith('.block.1.running_var') and '.ssnorm.' not in key:
                    source = source[out_keep]
                elif key.endswith('.f2.0.block.1.num_batches_tracked'):
                    pass
                elif key.endswith('.f2.1.block.1.ssnorm.num_batches_tracked') or key.endswith('.f2.0.block.1.ssnorm.num_batches_tracked'):
                    pass
                elif key.endswith('.f1.1.bias') or key.endswith('.f1.0.block.0.bias'):
                    pass
            elif key == 'classifier.0.weight':
                source = source[source_channels[4]]
            elif key == 'classifier.1.weight':
                source = source[:, source_channels[4]]
            elif key in ('classifier.1.bias', 'classifier.2.weight', 'classifier.2.bias',
                         'classifier.2.running_mean', 'classifier.2.running_var',
                         'classifier.2.num_batches_tracked', 'classifier.5.weight', 'classifier.5.bias'):
                pass
            if tuple(source.shape) != tuple(target.shape):
                raise RuntimeError(f'weight transfer mismatch {key}: {tuple(source.shape)} -> {tuple(target.shape)}')
            target.copy_(source)
        self.load_state_dict(target_state)


@torch.no_grad()
def get_channel_importance(model, loader, frontend, device, stages):
    """Per-stage mean absolute output, measured on the teacher (original widths)."""
    totals = {s: torch.zeros(ORIGINAL_WIDTHS[s], dtype=torch.float64) for s in stages}
    counts = Counter()
    handles = []
    for stage in stages:
        for block in model.BCBlocks[stage]:
            def collect(_m, _i, output, s=stage):
                totals[s].add_(output.detach().abs().sum(dim=(0, 2, 3)).double().cpu())
                counts[s] += output.shape[0] * output.shape[2] * output.shape[3]
            handles.append(block.register_forward_hook(collect))
    for wave, labels in loader:
        wave, labels = wave.to(device), labels.to(device)
        features = frontend(wave, labels=labels, is_train=False, augment=False)
        model(features)
    for handle in handles:
        handle.remove()
    return {s: (totals[s] / counts[s]).numpy() for s in stages}


@torch.no_grad()
def model_stats(model, device):
    params = sum(p.numel() for p in model.parameters())
    conv_weights = sum(m.weight.numel() for m in model.modules() if isinstance(m, nn.Conv2d))
    macs = 0

    def hook(m, _in, out):
        nonlocal macs
        # MAC = 全部输出元素数(C_out×H×W) × 每个输出元素的乘加数(C_in×k_h×k_w)
        macs += int(out.shape[1] * out.shape[2] * out.shape[3]
                    * m.weight.shape[1] * m.weight.shape[2] * m.weight.shape[3])

    handles = [m.register_forward_hook(hook) for m in model.modules() if isinstance(m, nn.Conv2d)]
    model(torch.zeros(1, 1, 40, 101, device=device))
    for h in handles:
        h.remove()
    return dict(trainable_params=params, conv_kernel_elements=conv_weights,
                conv_w8_bytes=conv_weights, conv_mac=macs)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--stage-channels', required=True, help='comma list of 4 ints, e.g. 8,4,8,8')
    p.add_argument('--tag', required=True, help='candidate tag, e.g. w2')
    p.add_argument('--epochs', type=int, default=20)
    p.add_argument('--batch-size', type=int, default=100)
    p.add_argument('--lr', type=float, default=0.001)
    p.add_argument('--calibration-per-class', type=int, default=80)
    p.add_argument('--seed', type=int, default=0)
    p.add_argument('--resume-from', type=Path, help='Fine-tune model weights from a previous matching slim checkpoint; reset optimizer/scheduler')
    p.add_argument('--target-accuracy', type=float, default=None, help='Stop after an epoch reaches this validation accuracy percentage')
    p.add_argument('--temporal-activation', choices=('silu', 'relu'), default=None)
    args = p.parse_args()
    stage_channels = [int(x) for x in args.stage_channels.split(',')]
    assert len(stage_channels) == 4 and all(0 < c <= w for c, w in zip(stage_channels, ORIGINAL_WIDTHS))
    narrowed = [s for s in range(4) if stage_channels[s] < ORIGINAL_WIDTHS[s]]

    runtime = Path('E:/bcresnet_runtime')
    sys.path.insert(0, str(runtime))
    from train_fp32 import IndexedSpeech
    source_root = Path(os.environ['BCRESNET_SOURCE_ROOT'])
    sys.path.insert(0, str(source_root))
    from bcresnet import BCResNets, ConvBNReLU
    from utils import Preprocess
    w1.ConvBNReLU = ConvBNReLU

    torch.set_num_threads(4)
    torch.backends.cudnn.benchmark = False
    torch.backends.cudnn.deterministic = True
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    w1.seed_all(args.seed)
    device = torch.device('cuda:0')
    data_root = Path('E:/bcresnet_runtime/data')
    index_root = data_root / f'indexes_v1_seed{args.seed}'
    teacher_path = Path('E:/bcresnet_runtime/runs/gscv1_tau1_seed0/best.pth')
    teacher = BCResNets(8).to(device)
    checkpoint = torch.load(teacher_path, map_location=device, weights_only=False)
    teacher.load_state_dict(checkpoint['model'])
    teacher.eval()

    train = IndexedSpeech(index_root / 'train.json', data_root)
    valid = IndexedSpeech(index_root / 'valid.json', data_root)
    calibration = Subset(train, w1.balanced_indices(train, args.calibration_per_class, args.seed))
    calibration_loader = DataLoader(calibration, batch_size=args.batch_size, shuffle=False, num_workers=0)
    train_loader = DataLoader(train, batch_size=args.batch_size, shuffle=True, num_workers=0,
                              generator=torch.Generator().manual_seed(args.seed))
    valid_loader = DataLoader(valid, batch_size=args.batch_size, shuffle=False, num_workers=0)
    noise = str(data_root / 'speech_commands_v0.01' / '_background_noise_')
    train_frontend = Preprocess(noise, device, specaug=False)
    eval_frontend = Preprocess(noise, device, specaug=False)

    importance = get_channel_importance(teacher, calibration_loader, eval_frontend, device, narrowed)
    keep_indices = {}
    for s in narrowed:
        keep_indices[s] = sorted(np.argsort(-importance[s])[:stage_channels[s]].tolist())
    candidate = SlimBCResNets(stage_channels, keep_indices, teacher).to(device)
    resume_info = None
    temporal_activation = args.temporal_activation or 'silu'
    if args.resume_from is not None:
        resumed = torch.load(args.resume_from, map_location=device, weights_only=False)
        previous_config = resumed['config']
        previous_indices = {int(k): v for k, v in previous_config['selected_indices'].items()}
        if previous_config['stage_channels'] != stage_channels or previous_indices != keep_indices:
            raise ValueError('Resume checkpoint architecture/channel selection does not match requested model')
        candidate.load_state_dict(resumed['model'], strict=True)
        temporal_activation = args.temporal_activation or previous_config.get('temporal_activation', 'silu')
        resume_info = {'checkpoint': str(args.resume_from.resolve()),
                       'sha256': w1.sha256(args.resume_from), 'epoch': resumed['epoch'],
                       'optimizer_and_scheduler': 'reset for additional fine-tuning'}
    changed_activations = []
    if temporal_activation == 'relu':
        from train_a1_activation import replace_temporal_silu
        changed_activations = replace_temporal_silu(candidate)
    expected_silu = 0 if temporal_activation == 'relu' else 12
    assert sum(isinstance(m, nn.SiLU) for m in candidate.modules()) == expected_silu
    candidate.eval()
    pre_finetune = w1.evaluate(candidate, valid_loader, eval_frontend, device)
    stats = model_stats(candidate, device)

    out_dir = Path(__file__).with_name('runs') / f'{args.tag}_channels_seed{args.seed}'
    out_dir.mkdir(parents=True, exist_ok=True)
    config = {'candidate': f'{args.tag} stage channels {stage_channels}, explicit transition projections retained',
              'original_stage_channels': ORIGINAL_WIDTHS, 'stage_channels': stage_channels,
              'narrowed_stages': narrowed, 'selected_indices': keep_indices,
              'source_checkpoint_sha256': w1.sha256(teacher_path), 'source_epoch': int(checkpoint['epoch']),
              'calibration_samples': len(calibration), 'calibration_per_class': args.calibration_per_class,
              'calibration_seed': args.seed,
              'channel_selection': 'mean absolute stage output over balanced training calibration samples',
              'model_stats': stats, 'epochs': args.epochs, 'batch_size': args.batch_size,
              'optimizer': 'SGD', 'learning_rate': args.lr, 'momentum': 0.9, 'weight_decay': 0.0001,
              'training': 'CE fine-tune; official train augmentation; validation only, no test evaluation',
              'data_index_sha256': {name: w1.sha256(index_root / f'{name}.json') for name in ('train', 'valid')},
              'teacher_source_sha256': {name: w1.sha256(source_root / name) for name in ('bcresnet.py', 'subspectralnorm.py')},
              'official_test_used': False}
    config['resume_from'] = resume_info
    config['target_accuracy_pct'] = args.target_accuracy
    config['temporal_activation'] = temporal_activation
    config['replaced_activation_modules'] = changed_activations
    if out_dir.exists() and any(out_dir.iterdir()):
        raise FileExistsError(f'Refusing to overwrite existing experiment: {out_dir}')
    (out_dir / 'config.json').write_text(json.dumps(config, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    optimizer = torch.optim.SGD(candidate.parameters(), lr=args.lr, momentum=0.9, weight_decay=0.0001)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=args.epochs, eta_min=args.lr / 100)
    metrics_path = out_dir / 'metrics.jsonl'
    metrics_path.write_text('', encoding='utf-8')
    best_accuracy = pre_finetune['accuracy_pct']
    best_path = out_dir / 'best.pth'
    torch.save({'model': candidate.state_dict(), 'epoch': 0, 'validation': pre_finetune,
                'config': config}, best_path)
    status = {'state': 'started', 'epoch': 0, 'pre_finetune_validation': pre_finetune,
              'model_stats': stats, 'best_validation_accuracy_pct': best_accuracy}
    (out_dir / 'status.json').write_text(json.dumps(status, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps({'state': 'START', 'gpu': torch.cuda.get_device_name(0), 'candidate': config['candidate'],
                      'selected_indices': keep_indices, 'pre_finetune_val_accuracy_pct': best_accuracy,
                      'model_stats': stats, 'output': str(out_dir)}, ensure_ascii=False), flush=True)

    for epoch in range(1, args.epochs + 1):
        start = time.perf_counter()
        candidate.train()
        loss_total, count, correct = 0.0, 0, 0
        for wave, labels in train_loader:
            wave, labels = wave.to(device), labels.to(device)
            features = train_frontend(wave, labels=labels, augment=True)
            optimizer.zero_grad(set_to_none=True)
            logits = candidate(features)
            loss = F.cross_entropy(logits, labels)
            if not torch.isfinite(loss):
                raise RuntimeError('nonfinite fine-tune loss')
            loss.backward()
            optimizer.step()
            loss_total += loss.item() * labels.numel()
            count += labels.numel()
            correct += int((logits.argmax(-1) == labels).sum())
        scheduler.step()
        candidate.eval()
        validation = w1.evaluate(candidate, valid_loader, eval_frontend, device)
        row = {'epoch': epoch, 'lr_next': scheduler.get_last_lr()[0], 'train_loss': loss_total / count,
               'train_accuracy_pct': 100.0 * correct / count, 'validation': validation,
               'seconds': time.perf_counter() - start}
        with metrics_path.open('a', encoding='utf-8') as f:
            f.write(json.dumps(row) + '\n')
        torch.save({'model': candidate.state_dict(), 'epoch': epoch, 'validation': validation,
                    'optimizer': optimizer.state_dict(), 'config': config}, out_dir / 'last.pth.tmp')
        (out_dir / 'last.pth.tmp').replace(out_dir / 'last.pth')
        if validation['accuracy_pct'] > best_accuracy:
            best_accuracy = validation['accuracy_pct']
            torch.save({'model': candidate.state_dict(), 'epoch': epoch, 'validation': validation,
                        'config': config}, out_dir / 'best.pth.tmp')
            (out_dir / 'best.pth.tmp').replace(best_path)
        status = {'state': 'epoch_complete', **row, 'best_validation_accuracy_pct': best_accuracy}
        (out_dir / 'status.json').write_text(json.dumps(status, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        print(json.dumps({'epoch': epoch, 'train_loss': row['train_loss'],
                          'val_accuracy_pct': validation['accuracy_pct'],
                          'best_val_accuracy_pct': best_accuracy, 'seconds': row['seconds']}, ensure_ascii=False), flush=True)
        if args.target_accuracy is not None and best_accuracy >= args.target_accuracy:
            break
    status = {'state': 'complete', 'epochs': epoch, 'planned_epochs': args.epochs, 'pre_finetune_validation': pre_finetune,
              'best_validation_accuracy_pct': best_accuracy, 'best_checkpoint': str(best_path),
              'model_stats': stats, 'official_test_used': False}
    (out_dir / 'status.json').write_text(json.dumps(status, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(status, ensure_ascii=False), flush=True)


if __name__ == '__main__':
    main()
