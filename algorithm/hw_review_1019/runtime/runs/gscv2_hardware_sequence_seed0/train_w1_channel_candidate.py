"""Build and fine-tune a hardware-aligned BC-ResNet channel-slimming candidate.

W1 changes stage channels [8,12,16,20] -> [8,8,16,16]. Channel indices are
selected from mean absolute activations on a balanced train calibration subset.
The held-out official test split is never read by this script.
"""
import argparse
import hashlib
import json
import math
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


def sha256(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def seed_all(seed):
    random.seed(seed)
    np.random.seed(seed)
    torch.manual_seed(seed)
    torch.cuda.manual_seed_all(seed)


def balanced_indices(dataset, per_class, seed):
    rng = np.random.default_rng(seed)
    groups = {i: [] for i in range(12)}
    for i, row in enumerate(dataset.rows):
        groups[row['label']].append(i)
    chosen = []
    for label, candidates in groups.items():
        if len(candidates) < per_class:
            raise RuntimeError(f'not enough calibration samples in class {label}')
        chosen.extend(rng.choice(candidates, per_class, replace=False).tolist())
    rng.shuffle(chosen)
    return chosen


class ExplicitTransitionBlock(nn.Module):
    """BCResBlock with an explicit projection flag for equal-width downsample stages."""
    def __init__(self, in_plane, out_plane, idx, stride, force_transition):
        super().__init__()
        self.transition_block = bool(force_transition or in_plane != out_plane)
        layers = []
        if self.transition_block:
            layers.append(ConvBNReLU(in_plane, out_plane, idx, 1, 1))
            in_plane = out_plane
        layers.append(ConvBNReLU(in_plane, out_plane, idx, (3, 1), (stride[0], 1),
                                 groups=in_plane, ssn=True, activation=False))
        self.f2 = nn.Sequential(*layers)
        self.avg_gpool = nn.AdaptiveAvgPool2d((1, None))
        self.f1 = nn.Sequential(
            ConvBNReLU(out_plane, out_plane, idx, (1, 3), (1, stride[1]),
                       groups=out_plane, swish=True, use_dilation=True),
            nn.Conv2d(out_plane, out_plane, 1, bias=False),
            nn.Dropout2d(0.1),
        )

    def forward(self, x):
        shortcut = x
        x = self.f2(x)
        aux_2d_res = x
        x = self.avg_gpool(x)
        x = self.f1(x)
        x = x + aux_2d_res
        if not self.transition_block:
            x = x + shortcut
        return F.relu(x, True)


class W1BCResNets(nn.Module):
    def __init__(self, keep_indices, official_model=None):
        super().__init__()
        self.keep_indices = keep_indices
        self.num_classes = 12
        self.n = [2, 2, 4, 4]
        self.c = [16, 8, 8, 16, 16, 32]
        self.s = [1, 2]
        self.cnn_head = nn.Sequential(
            nn.Conv2d(1, self.c[0], 5, (2, 1), 2, bias=False),
            nn.BatchNorm2d(self.c[0]), nn.ReLU(True),
        )
        self.BCBlocks = nn.ModuleList([])
        for stage, count in enumerate(self.n):
            stage_blocks = nn.ModuleList()
            for block_index in range(count):
                in_channels = self.c[stage] if block_index == 0 else self.c[stage + 1]
                out_channels = self.c[stage + 1]
                stride = (2, 1) if stage in self.s and block_index == 0 else (1, 1)
                # Original architecture has a projection at the start of every
                # stage. Keep it even when the slim widths happen to be equal.
                stage_blocks.append(ExplicitTransitionBlock(
                    in_channels, out_channels, stage, stride, force_transition=(block_index == 0)))
            self.BCBlocks.append(stage_blocks)
        self.classifier = nn.Sequential(
            nn.Conv2d(self.c[-2], self.c[-2], (5, 5), bias=False,
                      groups=self.c[-2], padding=(0, 2)),
            nn.Conv2d(self.c[-2], self.c[-1], 1, bias=False),
            nn.BatchNorm2d(self.c[-1]), nn.ReLU(True),
            nn.AdaptiveAvgPool2d((1, 1)), nn.Conv2d(self.c[-1], 12, 1),
        )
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
        original = teacher.state_dict()
        source_channels = [list(range(16)), list(range(8)), None, list(range(16)), None, list(range(32))]
        # Selected sets are attached by the constructor before transfer.
        source_channels[2] = self.keep_indices[1]
        source_channels[4] = self.keep_indices[3]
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
                    # The reference Conv/BN instances have no such conv bias;
                    # this branch keeps any scalar-free source tensor unchanged.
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


def build_candidate(teacher, keep_indices):
    return W1BCResNets(keep_indices, teacher)


@torch.no_grad()
def get_channel_importance(model, loader, frontend, device):
    totals = {1: torch.zeros(12, dtype=torch.float64), 3: torch.zeros(20, dtype=torch.float64)}
    counts = Counter()
    handles = []
    for stage in totals:
        for block_index, block in enumerate(model.BCBlocks[stage]):
            def collect(_module, _inputs, output, s=stage):
                totals[s].add_(output.detach().abs().sum(dim=(0, 2, 3)).double().cpu())
                counts[s] += output.shape[0] * output.shape[2] * output.shape[3]
            handles.append(block.register_forward_hook(collect))
    for wave, labels in loader:
        wave, labels = wave.to(device), labels.to(device)
        features = frontend(wave, labels=labels, is_train=False, augment=False)
        model(features)
    for handle in handles:
        handle.remove()
    importance = {stage: (totals[stage] / counts[stage]).numpy() for stage in totals}
    return importance


@torch.no_grad()
def evaluate(model, loader, frontend, device):
    model.eval()
    total, correct, loss_sum = 0, 0, 0.0
    confusion = torch.zeros(12, 12, dtype=torch.int64)
    for wave, labels in loader:
        wave, labels = wave.to(device), labels.to(device)
        features = frontend(wave, labels=labels, is_train=False, augment=False)
        logits = model(features)
        loss_sum += F.cross_entropy(logits, labels, reduction='sum').item()
        predicted = logits.argmax(-1)
        correct += int((predicted == labels).sum())
        total += labels.numel()
        confusion += torch.bincount((labels * 12 + predicted).cpu(), minlength=144).reshape(12, 12)
    return {'samples': total, 'correct': correct, 'accuracy_pct': 100.0 * correct / total,
            'loss': loss_sum / total, 'confusion_matrix': confusion.tolist()}


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--epochs', type=int, default=20)
    p.add_argument('--batch-size', type=int, default=100)
    p.add_argument('--lr', type=float, default=0.001)
    p.add_argument('--calibration-per-class', type=int, default=80)
    p.add_argument('--seed', type=int, default=0)
    p.add_argument('--channel-selection', choices=('activation', 'random'), default='activation',
                   help='Select retained channels by mean absolute activation or a seeded random control')
    args = p.parse_args()
    runtime = Path('E:/bcresnet_runtime')
    sys.path.insert(0, str(runtime))
    from train_fp32 import IndexedSpeech, fixed_evaluation_rng
    source_root = Path(os.environ['BCRESNET_SOURCE_ROOT'])
    sys.path.insert(0, str(source_root))
    from bcresnet import BCResNets, ConvBNReLU
    from utils import Preprocess
    globals()['ConvBNReLU'] = ConvBNReLU

    torch.set_num_threads(4)
    torch.backends.cudnn.benchmark = False
    torch.backends.cudnn.deterministic = True
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    seed_all(args.seed)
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
    calibration = Subset(train, balanced_indices(train, args.calibration_per_class, args.seed))
    calibration_loader = DataLoader(calibration, batch_size=args.batch_size, shuffle=False, num_workers=0)
    train_loader = DataLoader(train, batch_size=args.batch_size, shuffle=True, num_workers=0,
                              generator=torch.Generator().manual_seed(args.seed))
    valid_loader = DataLoader(valid, batch_size=args.batch_size, shuffle=False, num_workers=0)
    noise = str(data_root / 'speech_commands_v0.01' / '_background_noise_')
    train_frontend = Preprocess(noise, device, specaug=False)
    eval_frontend = Preprocess(noise, device, specaug=False)

    if args.channel_selection == 'activation':
        with torch.no_grad():
            importance = get_channel_importance(teacher, calibration_loader, eval_frontend, device)
        keep_indices = {1: sorted(np.argsort(-importance[1])[:8].tolist()),
                        3: sorted(np.argsort(-importance[3])[:16].tolist())}
    else:
        selection_rng = np.random.default_rng(args.seed + 90210)
        keep_indices = {1: sorted(selection_rng.choice(12, 8, replace=False).tolist()),
                        3: sorted(selection_rng.choice(20, 16, replace=False).tolist())}
    candidate = build_candidate(teacher, keep_indices).to(device)
    candidate.eval()
    pre_finetune = evaluate(candidate, valid_loader, eval_frontend, device)

    out_dir = Path(__file__).with_name('runs') / f'w1_{args.channel_selection}_channels_seed{args.seed}'
    out_dir.mkdir(parents=True, exist_ok=True)
    config = {'candidate': 'W1 channels [8,8,16,16], explicit transition projections retained',
              'source_checkpoint_sha256': sha256(teacher_path), 'source_epoch': int(checkpoint['epoch']),
              'calibration_samples': len(calibration), 'calibration_per_class': args.calibration_per_class,
              'calibration_seed': args.seed,
              'channel_selection': args.channel_selection,
              'channel_importance': ('mean absolute stage output over balanced training calibration samples'
                                     if args.channel_selection == 'activation' else 'seeded uniform random control'),
              'selected_indices': keep_indices, 'epochs': args.epochs, 'batch_size': args.batch_size,
              'optimizer': 'SGD', 'learning_rate': args.lr, 'momentum': 0.9, 'weight_decay': 0.0001,
              'training': 'CE fine-tune; official train augmentation; validation only, no test evaluation',
              'data_index_sha256': {name: sha256(index_root / f'{name}.json') for name in ('train','valid')},
              'teacher_source_sha256': {name: sha256(source_root / name) for name in ('bcresnet.py','subspectralnorm.py')}}
    (out_dir / 'config.json').write_text(json.dumps(config, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    optimizer = torch.optim.SGD(candidate.parameters(), lr=args.lr, momentum=0.9, weight_decay=0.0001)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=args.epochs, eta_min=args.lr / 100)
    metrics_path = out_dir / 'metrics.jsonl'
    metrics_path.write_text('', encoding='utf-8')
    best_accuracy = pre_finetune['accuracy_pct']
    best_path = out_dir / 'best.pth'
    torch.save({'model': candidate.state_dict(), 'epoch': 0, 'validation': pre_finetune}, best_path)
    status = {'state': 'started', 'epoch': 0, 'pre_finetune_validation': pre_finetune,
              'best_validation_accuracy_pct': best_accuracy}
    (out_dir / 'status.json').write_text(json.dumps(status, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps({'state': 'START', 'gpu': torch.cuda.get_device_name(0), 'candidate': config['candidate'],
                      'selected_indices': keep_indices, 'pre_finetune_val_accuracy_pct': best_accuracy,
                      'train_samples': len(train), 'valid_samples': len(valid), 'output': str(out_dir)}, ensure_ascii=False), flush=True)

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
        validation = evaluate(candidate, valid_loader, eval_frontend, device)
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
    status = {'state': 'complete', 'epochs': args.epochs, 'pre_finetune_validation': pre_finetune,
              'best_validation_accuracy_pct': best_accuracy, 'best_checkpoint': str(best_path),
              'official_test_used': False}
    (out_dir / 'status.json').write_text(json.dumps(status, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(status, ensure_ascii=False), flush=True)


if __name__ == '__main__':
    main()
