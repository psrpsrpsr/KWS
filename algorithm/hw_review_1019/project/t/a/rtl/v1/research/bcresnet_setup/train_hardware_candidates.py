"""Reproducible Windows runner around unmodified Qualcomm BC-ResNet code.

Keeps official tau=1 FP32 SGD/augmentation/schedule. Adds deterministic data
indexes, checkpointing, provenance and resume. No quantization is performed.
"""
import argparse
from collections import Counter
from contextlib import contextmanager
import hashlib
import importlib.metadata
import json
import math
import os
from pathlib import Path
import random
import sys
import time

import numpy as np
import torch
import torchaudio
import torch.nn.functional as F
from torch.utils.data import Dataset, DataLoader, Subset

SOURCE = Path(os.environ['BCRESNET_SOURCE_ROOT'])
sys.path.insert(0, str(SOURCE))
from bcresnet import BCResNets
from utils import Preprocess
from causal_bcresnet import build_model, state_estimate
from hardware_candidate_model import build_candidate,CONFIGS
from performance_preprocess import CachedNoisePreprocess,cached_dataset_class
Preprocess=CachedNoisePreprocess


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path, payload):
    temp = path.with_suffix(path.suffix+'.tmp')
    temp.write_text(json.dumps(payload, ensure_ascii=False, indent=2)+'\n', encoding='utf-8')
    temp.replace(path)


def seed_all(seed):
    random.seed(seed)
    np.random.seed(seed)
    torch.manual_seed(seed)
    torch.cuda.manual_seed_all(seed)


def rng_state():
    return dict(python=random.getstate(), numpy=np.random.get_state(), torch=torch.get_rng_state(),
                cuda=torch.cuda.get_rng_state_all())


def restore_rng(state):
    random.setstate(state['python'])
    np.random.set_state(state['numpy'])
    torch.set_rng_state(state['torch'].cpu())
    torch.cuda.set_rng_state_all([value.cpu() for value in state['cuda']])


@contextmanager
def fixed_evaluation_rng(seed):
    state = rng_state()
    seed_all(seed)
    try:
        yield
    finally:
        restore_rng(state)


class IndexedSpeech(Dataset):
    def __init__(self, path, data_root):
        payload = json.loads(path.read_text(encoding='utf-8'))
        self.rows = payload['samples']
        self.labels = payload['labels']
        self.root = data_root
        if not self.rows:
            raise ValueError('Empty dataset')

    def __len__(self):
        return len(self.rows)

    def __getitem__(self, index):
        row = self.rows[index]
        if row['path'] is None:
            waveform = torch.zeros(1, 16000)
        else:
            waveform, rate = torchaudio.load(str(self.root/row['path']), backend='soundfile')
            if rate != 16000 or waveform.shape[0] != 1 or waveform.shape[1] > 16000:
                raise ValueError(f'Unexpected audio format: {row["path"]}, {rate}, {tuple(waveform.shape)}')
            waveform = F.pad(waveform, (0, 16000-waveform.shape[1]))
        return waveform, row['label']


def balanced_smoke_subset(dataset, per_class=20):
    selected = []
    counts = Counter()
    for i, row in enumerate(dataset.rows):
        if counts[row['label']] < per_class:
            selected.append(i)
            counts[row['label']] += 1
    assert len(counts) == 12 and all(n == per_class for n in counts.values())
    return Subset(dataset, selected)


@torch.no_grad()
def evaluate(model, dataset, preprocessor, device, batch_size, augment, seed):
    model.eval()
    correct, count, total_loss = 0, 0, 0.0
    confusion = torch.zeros(12, 12, dtype=torch.int64)
    with fixed_evaluation_rng(seed):
        loader = DataLoader(dataset, batch_size=batch_size, num_workers=0, shuffle=False)
        for inputs, labels in loader:
            inputs, labels = inputs.to(device), labels.to(device)
            features = preprocessor(inputs, labels=labels, is_train=False, augment=augment)
            logits = model(features)
            if not torch.isfinite(logits).all():
                raise RuntimeError('Nonfinite evaluation logits')
            predictions = logits.argmax(-1)
            correct += int((predictions == labels).sum())
            count += labels.numel()
            total_loss += F.cross_entropy(logits, labels, reduction='sum').item()
            indices = (labels*12+predictions).cpu()
            confusion += torch.bincount(indices, minlength=144).reshape(12,12)
    return dict(samples=count, correct=correct, accuracy_pct=100*correct/count,
                loss=total_loss/count, confusion_matrix=confusion.tolist())


def main():
    global IndexedSpeech
    parser = argparse.ArgumentParser()
    parser.add_argument('--mode', choices=('smoke','train'), default='smoke')
    parser.add_argument('--run-dir', type=Path, required=True)
    parser.add_argument('--data-root', type=Path, default=Path('E:/bcresnet_runtime/data'))
    parser.add_argument('--epochs', type=int, default=200)
    parser.add_argument('--stop-after-epochs', type=int)
    parser.add_argument('--batch-size', type=int, default=100)
    parser.add_argument('--seed', type=int, default=0)
    parser.add_argument('--dataset-version', type=int, choices=(2,), default=2)
    parser.add_argument('--causal-level', type=int, choices=(5,), default=5)
    parser.add_argument('--candidate', choices=tuple(CONFIGS), required=True)
    parser.add_argument('--resume', action='store_true')
    args = parser.parse_args()
    if args.epochs <= 5:
        raise ValueError('The official cosine schedule requires epochs > 5')
    if args.run_dir.resolve().drive.upper() != 'E:':
        raise ValueError('User requires all output on E:')
    if not torch.cuda.is_available():
        raise RuntimeError('Expected the configured CUDA environment')
    torch.set_num_threads(4)
    torch.backends.cudnn.benchmark = False
    torch.backends.cudnn.deterministic = True
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    seed_all(args.seed)
    device = torch.device('cuda:0')
    index_root = args.data_root/f'indexes_v{args.dataset_version}_seed{args.seed}'
    dataset_paths = {name:index_root/f'{name}.json' for name in ('train','valid','official_test')}
    config = dict(model='BC-ResNet-1', tau=1, classes=12, dataset=f'GSC v{args.dataset_version}', seed=args.seed,
                  epochs=args.epochs, batch_size=args.batch_size, mode=args.mode,
                  optimizer='SGD', momentum=0.9, weight_decay=0.001,
                  peak_lr=0.1, warmup_epochs=5, schedule='iteration-wise warmup+cosine',
                  precision='FP32, no AMP or TF32', training_specaugment=False,
                  validation='official augmentation semantics, fixed RNG isolated from training',
                  final_test=f'official GSC v{args.dataset_version} test, augment=False',
                  differences_from_upstream=['Windows-safe index loader; no copied WAV trees',
                      'sorted deterministic unknown sampling and seed',
                      'validation augmentation RNG fixed; checkpoint selection by validation',
                      'modern Python/PyTorch/torchaudio, soundfile WAV backend',
                      'logs, best/last checkpoints, resume and source/data hashes'],
                  packages={n:importlib.metadata.version(n) for n in ('torch','torchvision','torchaudio','numpy','soundfile')},
                  source_sha256={n:sha256(SOURCE/n) for n in ('bcresnet.py','subspectralnorm.py','utils.py','main.py')},
                  data_index_sha256={n:sha256(p) for n,p in dataset_paths.items()},
                  runner_sha256=sha256(Path(__file__)))
    run = args.run_dir
    config.update(causal_level=args.causal_level,
                  causal_dilations=[8,4,2,1][:min(args.causal_level,4)],
                  causal_head_classifier=args.causal_level == 5,
                  initialization='random seed0; independent 200-epoch training, not fine-tuning',
                  causal_source_sha256=sha256(Path(__file__).with_name('causal_bcresnet.py')))
    config.update(candidate=args.candidate,**CONFIGS[args.candidate],
                  source_files_sha256={name:sha256(Path(__file__).with_name(name)) for name in
                    ('hardware_candidate_model.py','performance_preprocess.py','train_slim_channels.py','train_w1_channel_candidate.py')},
                  optimization='lossless CPU audio cache if RAM allows; GPU noise cache; batch CPU labels',
                  initialization='from random initialization, no pretrained weights')
    if args.resume:
        previous = json.loads((run/'config.json').read_text(encoding='utf-8'))
        if previous != config:
            raise ValueError('Resume config/source/data/environment differs from original run')
    else:
        if run.exists() and any(run.iterdir()):
            raise ValueError(f'Refusing to overwrite nonempty run: {run}')
        run.mkdir(parents=True, exist_ok=True)
        write_json(run/'config.json', config)
    if args.mode=='train':
        IndexedSpeech=cached_dataset_class(IndexedSpeech)
    datasets = {name:IndexedSpeech(p,args.data_root) for name,p in dataset_paths.items()}
    if args.mode == 'smoke':
        datasets['train'] = balanced_smoke_subset(datasets['train'])
        datasets['valid'] = balanced_smoke_subset(datasets['valid'],per_class=5)
    training = DataLoader(datasets['train'], batch_size=args.batch_size,shuffle=True,num_workers=0)
    noise = str(args.data_root/f'speech_commands_v0.0{args.dataset_version}'/'_background_noise_')
    train_frontend = Preprocess(noise,device,specaug=False)
    eval_frontend = Preprocess(noise,device,specaug=False)
    model = build_candidate(args.candidate).to(device)
    write_json(run/'state_estimate.json',state_estimate(model))
    optimizer = torch.optim.SGD(model.parameters(),lr=0,momentum=0.9,weight_decay=0.001)
    start_epoch, iterations, best_accuracy = 0, 0, -1.0
    if args.resume:
        # This checkpoint is generated by this runner in the user-controlled run directory.
        checkpoint = torch.load(run/'last.pth', map_location=device, weights_only=False)
        model.load_state_dict(checkpoint['model'])
        optimizer.load_state_dict(checkpoint['optimizer'])
        start_epoch, iterations = checkpoint['epoch'], checkpoint['iterations']
        best_accuracy = checkpoint['best_validation_accuracy_pct']
        restore_rng(checkpoint['rng'])
    full_epochs = 1 if args.mode == 'smoke' else args.epochs
    end_epoch = min(full_epochs, start_epoch+args.stop_after_epochs) if args.stop_after_epochs else full_epochs
    total_steps, warmup_steps = len(training)*args.epochs, len(training)*5
    print(json.dumps(dict(status='START',gpu=torch.cuda.get_device_name(0),mode=args.mode,
                          train_samples=len(datasets['train']),valid_samples=len(datasets['valid']),
                          start_epoch=start_epoch,end_epoch=end_epoch,run=str(run))),flush=True)
    try:
        for epoch in range(start_epoch,end_epoch):
            t0 = time.perf_counter()
            model.train()
            train_loss, train_correct, count = 0.0, 0, 0
            for step,(inputs,labels) in enumerate(training,1):
                iterations += 1
                lr = 0.1*iterations/warmup_steps if iterations < warmup_steps else 0.05*(1+math.cos(math.pi*(iterations-warmup_steps)/(total_steps-warmup_steps)))
                for group in optimizer.param_groups:
                    group['lr'] = lr
                inputs,labels = inputs.to(device),labels.to(device)
                features = train_frontend(inputs,labels,augment=True)
                optimizer.zero_grad(set_to_none=True)
                logits = model(features)
                loss = F.cross_entropy(logits,labels)
                if not torch.isfinite(loss):
                    raise RuntimeError('Nonfinite training loss')
                loss.backward()
                optimizer.step()
                train_loss += loss.item()*labels.numel()
                train_correct += int((logits.argmax(-1)==labels).sum())
                count += labels.numel()
                if step%50 == 0 or step == len(training):
                    status = dict(state='training',epoch=epoch+1,step=step,steps=len(training),
                                  samples=count,lr=lr,train_loss=train_loss/count,
                                  elapsed_seconds=time.perf_counter()-t0)
                    write_json(run/'status.json',status)
                    print(json.dumps(status),flush=True)
            validation = evaluate(model,datasets['valid'],eval_frontend,device,args.batch_size,True,10000+args.seed)
            is_best = validation['accuracy_pct'] > best_accuracy
            best_accuracy = max(best_accuracy,validation['accuracy_pct'])
            row = dict(epoch=epoch+1,lr=lr,train_loss=train_loss/count,train_accuracy_pct=100*train_correct/count,
                       validation=validation,seconds=time.perf_counter()-t0,best_validation_accuracy_pct=best_accuracy)
            checkpoint = dict(model=model.state_dict(),optimizer=optimizer.state_dict(),epoch=epoch+1,
                              iterations=iterations,best_validation_accuracy_pct=best_accuracy,rng=rng_state(),config=config)
            torch.save(checkpoint,run/'last.pth.tmp')
            (run/'last.pth.tmp').replace(run/'last.pth')
            if is_best:
                torch.save(checkpoint,run/'best.pth.tmp')
                (run/'best.pth.tmp').replace(run/'best.pth')
            with (run/'metrics.jsonl').open('a',encoding='utf-8') as stream:
                stream.write(json.dumps(row)+'\n')
            write_json(run/'status.json',dict(state='epoch_complete',**row))
            print(json.dumps(dict(epoch=epoch+1,validation_accuracy_pct=validation['accuracy_pct'],
                                  train_loss=row['train_loss'],seconds=row['seconds'])),flush=True)
            if (run/'STOP_AFTER_EPOCH').exists():
                write_json(run/'status.json',dict(state='stopped_at_epoch_boundary',epoch=epoch+1,checkpoint=str(run/'last.pth')))
                return
        if args.mode == 'smoke':
            write_json(run/'smoke_report.json',dict(result='PASS',scope='240 training-index samples + 60 validation-index samples, including synthetic silence as in the official protocol; no official test evaluation; not accuracy reproduction',
                       completed_steps=iterations,validation=validation,weights_sha256=sha256(run/'last.pth')))
            write_json(run/'status.json',dict(state='smoke_complete',epoch=1))
        elif end_epoch == args.epochs:
            results = {}
            for name in ('last','best'):
                checkpoint = torch.load(run/f'{name}.pth',map_location=device,weights_only=False)
                model.load_state_dict(checkpoint['model'])
                results[name] = dict(epoch=checkpoint['epoch'],
                    test=evaluate(model,datasets['official_test'],eval_frontend,device,args.batch_size,False,20000+args.seed),
                    checkpoint_sha256=sha256(run/f'{name}.pth'))
            write_json(run/'final_test.json',results)
            write_json(run/'status.json',dict(state='complete',epochs=args.epochs,test=results))
            print(json.dumps(results),flush=True)
        else:
            write_json(run/'status.json',dict(state='segment_complete',epoch=end_epoch,remaining_epochs=args.epochs-end_epoch))
    except Exception as exc:
        write_json(run/'failure.json',dict(type=type(exc).__name__,message=str(exc)))
        raise


if __name__ == '__main__':
    main()
