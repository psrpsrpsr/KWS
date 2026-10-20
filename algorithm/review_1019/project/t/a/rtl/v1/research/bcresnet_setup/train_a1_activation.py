"""Paired SiLU control vs ReLU recovery on the original BC-ResNet-1 widths."""
import argparse
import copy
import json
import os
from pathlib import Path
import sys
import time

import torch
from torch import nn
import torch.nn.functional as F
from torch.utils.data import DataLoader


def replace_temporal_silu(model):
    changed = []
    for parent_name, parent in model.named_modules():
        for child_name, child in list(parent._modules.items()):
            if isinstance(child, nn.SiLU):
                parent._modules[child_name] = nn.ReLU(inplace=True)
                changed.append(f'{parent_name}.{child_name}')
    if len(changed) != 12:
        raise RuntimeError(f'Expected 12 temporal SiLU modules, got {len(changed)}')
    return changed


def save_checkpoint(path, state):
    temp = path.with_suffix('.pth.tmp')
    torch.save(state, temp)
    temp.replace(path)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--out-dir', type=Path, required=True)
    p.add_argument('--epochs', type=int, default=20)
    p.add_argument('--smoke', action='store_true')
    args = p.parse_args()
    if args.epochs < 1:
        raise ValueError('epochs must be positive')
    args.out_dir.mkdir(parents=True, exist_ok=False)
    sys.path.insert(0, 'E:/bcresnet_runtime')
    sys.path.insert(0, os.environ['BCRESNET_SOURCE_ROOT'])
    from train_fp32 import IndexedSpeech, evaluate, write_json, seed_all, sha256
    from bcresnet import BCResNets
    from utils import Preprocess
    torch.set_num_threads(4)
    torch.backends.cudnn.benchmark = False
    torch.backends.cudnn.deterministic = True
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    seed_all(0)
    device = torch.device('cuda:0')
    source = Path('E:/bcresnet_runtime/runs/gscv1_tau1_seed0/best.pth')
    checkpoint = torch.load(source, map_location=device, weights_only=False)
    silu = BCResNets(8).to(device)
    silu.load_state_dict(checkpoint['model'])
    models = {'silu': silu, 'relu': copy.deepcopy(silu)}
    changed = replace_temporal_silu(models['relu'])
    assert all(torch.equal(v, models['relu'].state_dict()[k]) for k, v in silu.state_dict().items())
    data_root = Path('E:/bcresnet_runtime/data')
    index = data_root / 'indexes_v1_seed0'
    train = IndexedSpeech(index / 'train.json', data_root)
    valid = IndexedSpeech(index / 'valid.json', data_root)
    if args.smoke:
        train.rows, valid.rows = train.rows[:200], valid.rows[:100]
    loader = DataLoader(train, batch_size=100, shuffle=True, num_workers=0,
                        generator=torch.Generator().manual_seed(0))
    noise = str(data_root / 'speech_commands_v0.01/_background_noise_')
    frontend = Preprocess(noise, device, specaug=False)
    eval_frontend = Preprocess(noise, device, specaug=False)
    config = dict(candidate='BC-ResNet-1 original channels [8,12,16,20]',
                  source_checkpoint=str(source), source_sha256=sha256(source), source_epoch=checkpoint['epoch'],
                  epochs=args.epochs, batch_size=100, seed=0, data_seed=0,
                  optimizer='fresh SGD lr=0.001 momentum=0.9 weight_decay=0.0001; cosine to 0.00001',
                  loss='cross entropy only', paired_inputs=True, paired_dropout=True,
                  train_samples=len(train), validation_samples=len(valid), official_test_used=False,
                  validation='augment=False; RNG=4242; max accuracy including epoch0, earliest tie',
                  parameters=sum(p.numel() for p in silu.parameters()), replaced_modules=changed,
                  conv_kernel_elements=sum(m.weight.numel() for m in silu.modules() if isinstance(m, nn.Conv2d)),
                  script_sha256=sha256(Path(__file__)), smoke=args.smoke, torch=torch.__version__,
                  model_source_sha256=sha256(Path(os.environ['BCRESNET_SOURCE_ROOT']) / 'bcresnet.py'),
                  index_sha256={s: sha256(index / f'{s}.json') for s in ('train', 'valid')})
    write_json(args.out_dir / 'config.json', config)
    initial, best, best_epoch, optimizers, schedulers = {}, {}, {}, {}, {}
    for arm, model in models.items():
        arm_dir = args.out_dir / arm
        arm_dir.mkdir()
        arm_config = {**config, 'temporal_activation': arm}
        write_json(arm_dir / 'config.json', arm_config)
        initial[arm] = evaluate(model, valid, eval_frontend, device, 100, False, 4242)
        best[arm], best_epoch[arm] = initial[arm], 0
        save_checkpoint(arm_dir / 'best.pth', dict(model=model.state_dict(), epoch=0,
                                                validation=initial[arm], config=arm_config))
        optimizers[arm] = torch.optim.SGD(model.parameters(), lr=0.001, momentum=0.9, weight_decay=0.0001)
        schedulers[arm] = torch.optim.lr_scheduler.CosineAnnealingLR(optimizers[arm], args.epochs, eta_min=0.00001)
    if not args.smoke:
        assert initial['silu']['correct'] == 2954
        assert abs(initial['relu']['accuracy_pct'] - 64.59747817652764) < 1e-8
    write_json(args.out_dir / 'status.json', dict(state='started', initial_validation=initial))
    print(json.dumps(dict(state='started', initial={k: v['accuracy_pct'] for k, v in initial.items()})), flush=True)
    for epoch in range(1, args.epochs+1):
        start = time.perf_counter()
        totals = {k: dict(loss=0., correct=0, samples=0) for k in models}
        for m in models.values():
            m.train()
        for wave, labels in loader:
            wave, labels = wave.to(device), labels.to(device)
            features = frontend(wave, labels=labels, augment=True)
            cpu_rng, cuda_rng = torch.get_rng_state(), torch.cuda.get_rng_state()
            for arm, model in models.items():
                torch.set_rng_state(cpu_rng)
                torch.cuda.set_rng_state(cuda_rng)
                optimizers[arm].zero_grad(set_to_none=True)
                logits = model(features)
                loss = F.cross_entropy(logits, labels)
                if not torch.isfinite(loss):
                    raise RuntimeError('Nonfinite loss')
                loss.backward()
                # Aggregate finite gradient check, with no gradient clipping.
                torch.nn.utils.clip_grad_norm_(model.parameters(), float('inf'), error_if_nonfinite=True)
                optimizers[arm].step()
                totals[arm]['loss'] += loss.item()*labels.numel()
                totals[arm]['correct'] += int((logits.argmax(1) == labels).sum())
                totals[arm]['samples'] += labels.numel()
        results = {}
        for arm, model in models.items():
            schedulers[arm].step()
            val = evaluate(model, valid, eval_frontend, device, 100, False, 4242)
            state = dict(model=model.state_dict(), epoch=epoch, validation=val,
                         config={**config, 'temporal_activation': arm}, optimizer=optimizers[arm].state_dict())
            save_checkpoint(args.out_dir / arm / 'last.pth', state)
            if val['accuracy_pct'] > best[arm]['accuracy_pct']:
                best[arm], best_epoch[arm] = val, epoch
                save_checkpoint(args.out_dir / arm / 'best.pth', state)
            results[arm] = dict(validation=val, training=totals[arm], best_accuracy=best[arm]['accuracy_pct'],
                                best_epoch=best_epoch[arm])
        row = dict(epoch=epoch, seconds=time.perf_counter()-start, arms=results)
        with (args.out_dir / 'metrics.jsonl').open('a', encoding='utf-8') as f:
            f.write(json.dumps(row)+'\n')
        write_json(args.out_dir / 'status.json', dict(state='epoch_complete', **row))
        print(json.dumps(dict(epoch=epoch, seconds=row['seconds'], arms={k: dict(
            accuracy=v['validation']['accuracy_pct'], best=v['best_accuracy'], best_epoch=v['best_epoch'])
            for k, v in results.items()})), flush=True)
    summary = dict(state='complete', config=config, initial_validation=initial, best=best,
                   best_epochs=best_epoch, official_test_used=False)
    write_json(args.out_dir / 'summary.json', summary)
    write_json(args.out_dir / 'status.json', summary)
    if args.smoke:
        for arm, model in models.items():
            clone = BCResNets(8).to(device)
            if arm == 'relu':
                replace_temporal_silu(clone)
            clone.load_state_dict(torch.load(args.out_dir / arm / 'last.pth', map_location=device,
                                             weights_only=False)['model'])
            clone.eval()
            model.eval()
            with torch.no_grad():
                assert torch.equal(clone(features), model(features))
        print('SMOKE PASS: identical initial parameters; finite training; both checkpoint reloads exact', flush=True)


if __name__ == '__main__':
    main()
