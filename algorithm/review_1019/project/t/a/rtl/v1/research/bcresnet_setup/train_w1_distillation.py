"""Paired CE/KD continuation: identical W1 initialization, batches and dropout RNG.

Only train/validation indexes are read. The frozen full model teaches the KD arm.
"""
import argparse
import copy
import json
import os
from pathlib import Path
import sys
import time

import torch
import torch.nn.functional as F
from torch.utils.data import DataLoader

import train_w1_channel_candidate as w1


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--epochs', type=int, default=20)
    p.add_argument('--seed', type=int, default=0)
    p.add_argument('--data-seed', type=int, default=0)
    p.add_argument('--lr', type=float, default=0.001)
    p.add_argument('--temperature', type=float, default=2.0)
    p.add_argument('--alpha', type=float, default=0.5)
    p.add_argument('--smoke', action='store_true')
    p.add_argument('--out-dir', type=Path, required=True)
    args = p.parse_args()
    if args.epochs < 1 or args.temperature <= 0 or not 0 <= args.alpha <= 1:
        raise ValueError('Invalid training configuration')
    args.out_dir.mkdir(parents=True, exist_ok=False)
    sys.path.insert(0, 'E:/bcresnet_runtime')
    sys.path.insert(0, os.environ['BCRESNET_SOURCE_ROOT'])
    from train_fp32 import IndexedSpeech, evaluate, fixed_evaluation_rng, write_json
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
    source = Path(__file__).with_name('runs') / 'w1_channels_seed0' / 'best.pth'
    teacher_path = Path('E:/bcresnet_runtime/runs/gscv1_tau1_seed0/best.pth')
    checkpoint = torch.load(source, map_location=device, weights_only=False)
    keep = {int(k): v for k, v in checkpoint['config']['selected_indices'].items()}
    student = w1.W1BCResNets(keep).to(device)
    student.load_state_dict(checkpoint['model'])
    models = {'ce': student, 'kd': copy.deepcopy(student)}
    teacher = BCResNets(8).to(device)
    teacher.load_state_dict(torch.load(teacher_path, map_location=device, weights_only=False)['model'])
    teacher.eval().requires_grad_(False)
    teacher_initial = {k: v.clone() for k, v in teacher.state_dict().items()}
    data_root = Path('E:/bcresnet_runtime/data')
    indexes = data_root / f'indexes_v1_seed{args.data_seed}'
    train = IndexedSpeech(indexes / 'train.json', data_root)
    valid = IndexedSpeech(indexes / 'valid.json', data_root)
    if args.smoke:
        train.rows = train.rows[:200]
        valid.rows = valid.rows[:100]
    loader = DataLoader(train, batch_size=100, shuffle=True, num_workers=0,
                        generator=torch.Generator().manual_seed(args.seed))
    noise = str(data_root / 'speech_commands_v0.01' / '_background_noise_')
    frontend = Preprocess(noise, device, specaug=False)
    eval_frontend = Preprocess(noise, device, specaug=False)
    config = dict(candidate='W1 channels [8,8,16,16]', selected_indices=keep,
                  source_checkpoint=str(source), source_sha256=w1.sha256(source),
                  teacher_checkpoint=str(teacher_path), teacher_sha256=w1.sha256(teacher_path),
                  seed=args.seed, data_seed=args.data_seed, epochs=args.epochs,
                  temperature=args.temperature, alpha=args.alpha, learning_rate=args.lr,
                  optimizer='fresh SGD momentum=0.9 weight_decay=0.0001; cosine eta_min=lr/100',
                  loss='CE control; KD=(1-alpha)*CE+alpha*T*T*KL(teacher || student)',
                  paired_inputs=True, paired_dropout=True, official_test_used=False,
                  validation='augment=False, seed=4242; highest accuracy, earliest tie; includes epoch 0',
                  train_samples=len(train), validation_samples=len(valid), smoke=args.smoke,
                  index_sha256={s: w1.sha256(indexes / f'{s}.json') for s in ('train', 'valid')},
                  script_sha256=w1.sha256(Path(__file__)), torch=torch.__version__,
                  model_source_sha256=w1.sha256(Path(w1.__file__)))
    write_json(args.out_dir / 'config.json', config)
    optimizers = {k: torch.optim.SGD(m.parameters(), lr=args.lr, momentum=0.9, weight_decay=0.0001)
                  for k, m in models.items()}
    schedulers = {k: torch.optim.lr_scheduler.CosineAnnealingLR(o, args.epochs, eta_min=args.lr / 100)
                  for k, o in optimizers.items()}
    initial = evaluate(student, valid, eval_frontend, device, 100, False, 4242)
    best = {k: initial for k in models}
    best_epochs = {k: 0 for k in models}
    for arm, model in models.items():
        arm_dir = args.out_dir / arm
        arm_dir.mkdir()
        write_json(arm_dir / 'config.json', {**config, 'arm': arm})
        torch.save(dict(model=model.state_dict(), epoch=0, validation=initial, config=config), arm_dir / 'best.pth')
    write_json(args.out_dir / 'status.json', dict(state='started', initial_validation=initial))
    print(json.dumps(dict(state='started', initial_accuracy=initial['accuracy_pct'], config=config)), flush=True)
    for epoch in range(1, args.epochs + 1):
        start = time.perf_counter()
        totals = {k: dict(loss=0., ce=0., kd=0., correct=0, count=0) for k in models}
        for m in models.values():
            m.train()
        for wave, labels in loader:
            wave, labels = wave.to(device), labels.to(device)
            features = frontend(wave, labels=labels, augment=True)
            with torch.no_grad():
                target = F.softmax(teacher(features) / args.temperature, dim=1)
            cpu_rng, cuda_rng = torch.get_rng_state(), torch.cuda.get_rng_state()
            for arm, model in models.items():
                torch.set_rng_state(cpu_rng)
                torch.cuda.set_rng_state(cuda_rng)
                optimizer = optimizers[arm]
                optimizer.zero_grad(set_to_none=True)
                logits = model(features)
                ce = F.cross_entropy(logits, labels)
                kd = F.kl_div(F.log_softmax(logits / args.temperature, dim=1), target,
                              reduction='batchmean') * args.temperature ** 2
                loss = ce if arm == 'ce' else (1 - args.alpha) * ce + args.alpha * kd
                if not torch.isfinite(loss):
                    raise RuntimeError('Nonfinite training loss')
                loss.backward()
                if any(p.grad is not None and not torch.isfinite(p.grad).all() for p in model.parameters()):
                    raise RuntimeError('Nonfinite gradient')
                optimizer.step()
                stats = totals[arm]
                for key, value in (('loss', loss), ('ce', ce), ('kd', kd)):
                    stats[key] += value.item() * labels.numel()
                stats['correct'] += int((logits.argmax(1) == labels).sum())
                stats['count'] += labels.numel()
        results = {}
        for arm, model in models.items():
            schedulers[arm].step()
            val = evaluate(model, valid, eval_frontend, device, 100, False, 4242)
            state = dict(model=model.state_dict(), epoch=epoch, validation=val,
                         config={**config, 'arm': arm}, optimizer=optimizers[arm].state_dict())
            torch.save(state, args.out_dir / arm / 'last.pth')
            if val['accuracy_pct'] > best[arm]['accuracy_pct']:
                best[arm], best_epochs[arm] = val, epoch
                torch.save(state, args.out_dir / arm / 'best.pth')
            results[arm] = dict(validation=val, training=totals[arm], best_accuracy=best[arm]['accuracy_pct'],
                                best_epoch=best_epochs[arm])
        teacher_unchanged = all(torch.equal(v, teacher_initial[k]) for k, v in teacher.state_dict().items())
        if not teacher_unchanged or any(p.grad is not None for p in teacher.parameters()):
            raise RuntimeError('Teacher was modified')
        row = dict(epoch=epoch, seconds=time.perf_counter()-start, arms=results, teacher_unchanged=True)
        with (args.out_dir / 'metrics.jsonl').open('a', encoding='utf-8') as f:
            f.write(json.dumps(row) + '\n')
        write_json(args.out_dir / 'status.json', dict(state='epoch_complete', **row))
        print(json.dumps(dict(epoch=epoch, seconds=row['seconds'],
                              arms={k: {n: v[n] for n in ('best_accuracy', 'best_epoch')} |
                                    {'accuracy': v['validation']['accuracy_pct']} for k, v in results.items()})), flush=True)
    summary = dict(state='complete', initial_validation=initial, best=best, best_epochs=best_epochs,
                   official_test_used=False, teacher_unchanged=True, config=config)
    write_json(args.out_dir / 'summary.json', summary)
    write_json(args.out_dir / 'status.json', summary)
    if args.smoke:
        for arm in models:
            saved = torch.load(args.out_dir / arm / 'last.pth', weights_only=False, map_location=device)
            clone = w1.W1BCResNets(keep).to(device)
            clone.load_state_dict(saved['model'])
            clone.eval()
            models[arm].eval()
            with torch.no_grad():
                assert torch.equal(clone(features), models[arm](features))
        print('SMOKE PASS: finite updates, teacher frozen, checkpoint reload exact', flush=True)


if __name__ == '__main__':
    main()
