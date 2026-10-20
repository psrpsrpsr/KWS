"""Symmetric INT8 post-training quantization experiment for BC-ResNet-1.

This is a reproducible fake-quant evaluation, not the ABI2 model exporter.
Weights use per-output-channel symmetric INT8; selected activation boundaries
use calibrated per-tensor symmetric INT8 (zero point 0).
"""
import argparse
import hashlib
import json
import sys
from collections import Counter
from pathlib import Path

import numpy as np
import torch
from torch import nn
from torch.utils.data import DataLoader, Subset


def sha256(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def balanced_indices(dataset, per_class, seed):
    rng = np.random.default_rng(seed)
    by_label = {i: [] for i in range(12)}
    for i, row in enumerate(dataset.rows):
        by_label[row['label']].append(i)
    result = []
    for label in range(12):
        rows = np.asarray(by_label[label], dtype=np.int64)
        if len(rows) < per_class:
            raise RuntimeError(f'Calibration class {label} has only {len(rows)} examples')
        result.extend(rng.choice(rows, per_class, replace=False).tolist())
    rng.shuffle(result)
    return result


def selected_activation_nodes(model):
    # Boundaries after nonlinearities, SSN, residual merge and final logits.
    selected = {}
    for name, module in model.named_modules():
        if isinstance(module, (nn.ReLU, nn.SiLU)):
            selected[name] = module
        elif module.__class__.__name__ in ('BCResBlock', 'ExplicitTransitionBlock', 'SubSpectralNorm'):
            selected[name] = module
    return selected


@torch.no_grad()
def main():
    p = argparse.ArgumentParser()
    p.add_argument('--run-dir', type=Path, required=True)
    p.add_argument('--data-root', type=Path, default=Path('E:/bcresnet_runtime/data'))
    p.add_argument('--out-dir', type=Path, required=True)
    p.add_argument('--calibration-per-class', type=int, default=80)
    p.add_argument('--batch-size', type=int, default=100)
    p.add_argument('--seed', type=int, default=0)
    p.add_argument('--validation-only', action='store_true', help='Do not load or evaluate the official test split')
    p.add_argument('--candidate-w1', action='store_true',
                   help='Load the structurally slimmed W1 checkpoint instead of the official baseline architecture')
    p.add_argument('--candidate-slim', action='store_true', help='Load stage widths and temporal activation from a slim checkpoint config')
    args = p.parse_args()
    if args.candidate_w1 and args.candidate_slim:
        p.error('Choose either --candidate-w1 or --candidate-slim')
    if args.out_dir.exists() and any(args.out_dir.iterdir()):
        raise FileExistsError(f'Refusing to overwrite existing PTQ outputs: {args.out_dir}')
    if args.out_dir.resolve().drive.upper() != 'E:':
        raise ValueError('All PTQ outputs must be on E:')
    runtime = Path('E:/bcresnet_runtime')
    sys.path.insert(0, str(runtime))
    from train_fp32 import IndexedSpeech, evaluate, fixed_evaluation_rng, seed_all
    from bcresnet import BCResNets, ConvBNReLU
    from utils import Preprocess
    if args.candidate_w1 or args.candidate_slim:
        import train_w1_channel_candidate as w1_module
        w1_module.ConvBNReLU = ConvBNReLU
    source = Path(__import__('os').environ['BCRESNET_SOURCE_ROOT'])
    sys.path.insert(0, str(source))

    torch.set_num_threads(4)
    torch.backends.cudnn.benchmark = False
    torch.backends.cudnn.deterministic = True
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    seed_all(args.seed)
    device = torch.device('cuda:0' if torch.cuda.is_available() else 'cpu')
    if device.type != 'cuda':
        raise RuntimeError('Expected configured CUDA device')
    checkpoint_path = args.run_dir / 'best.pth'
    checkpoint = torch.load(checkpoint_path, map_location=device, weights_only=False)
    if args.candidate_slim:
        from train_slim_channels import SlimBCResNets
        config = checkpoint['config']
        keep_indices = {int(k): v for k, v in config['selected_indices'].items()}
        model = SlimBCResNets(config['stage_channels'], keep_indices).to(device)
    elif args.candidate_w1:
        from train_w1_channel_candidate import W1BCResNets
        selected = checkpoint['config']['selected_indices']
        keep_indices = {int(k): v for k, v in selected.items()}
        model = W1BCResNets(keep_indices).to(device)
    else:
        model = BCResNets(8).to(device)
    activation = checkpoint.get('config', {}).get('temporal_activation', 'silu')
    if activation == 'relu':
        from train_a1_activation import replace_temporal_silu
        replace_temporal_silu(model)
    assert sum(isinstance(m, nn.SiLU) for m in model.modules()) == (0 if activation == 'relu' else 12)
    model.load_state_dict(checkpoint['model'])
    model.eval()

    index_root = args.data_root / f'indexes_v1_seed{args.seed}'
    if args.candidate_slim:
        for split in ('train', 'valid'):
            assert sha256(index_root / f'{split}.json') == config['data_index_sha256'][split]
    train = IndexedSpeech(index_root / 'train.json', args.data_root)
    valid = IndexedSpeech(index_root / 'valid.json', args.data_root)
    test = None if args.validation_only else IndexedSpeech(index_root / 'official_test.json', args.data_root)
    calibration = Subset(train, balanced_indices(train, args.calibration_per_class, args.seed))
    noise = str(args.data_root / 'speech_commands_v0.01' / '_background_noise_')
    preprocessor = Preprocess(noise, device)
    calibration_loader = DataLoader(calibration, batch_size=args.batch_size, shuffle=False, num_workers=0)

    fp32_valid = evaluate(model, valid, preprocessor, device, args.batch_size, False, args.seed + 4242)
    if args.candidate_slim:
        assert fp32_valid['confusion_matrix'] == checkpoint['validation']['confusion_matrix']
    fp32_test = None if test is None else evaluate(model, test, preprocessor, device, args.batch_size, False, args.seed + 5252)

    modules = selected_activation_nodes(model)
    observed = {name: 0.0 for name in modules}
    handles = []
    for name, module in modules.items():
        def observe(_module, _inputs, output, key=name):
            if not torch.is_tensor(output):
                raise TypeError(f'Non-tensor activation boundary: {key}')
            observed[key] = max(observed[key], float(output.detach().abs().max().cpu()))
        handles.append(module.register_forward_hook(observe))
    feature_max = 0.0
    with fixed_evaluation_rng(args.seed + 31337):
        for wave, labels in calibration_loader:
            wave, labels = wave.to(device), labels.to(device)
            features = preprocessor(wave, labels=labels, is_train=False, augment=False)
            feature_max = max(feature_max, float(features.abs().max().cpu()))
            model(features)
    for handle in handles:
        handle.remove()

    activation_scales = {'input_features': max(feature_max / 127.0, 1e-12)}
    activation_scales.update({name: max(value / 127.0, 1e-12) for name, value in observed.items()})
    activation_stats = {'input_features': feature_max}
    activation_stats.update(observed)

    def quant_dequant(x, scale):
        q = torch.clamp(torch.round(x / scale), -127, 127)
        return q * scale

    qweights = {}
    weight_scales = {}
    weight_report = {}
    original_params = 0
    quantized_kernel_params = 0
    for name, module in model.named_modules():
        if isinstance(module, nn.Conv2d):
            weight = module.weight.detach().clone()
            dims = tuple(range(1, weight.ndim))
            scales = weight.abs().amax(dim=dims).clamp_min(1e-12) / 127.0
            q = torch.clamp(torch.round(weight / scales.reshape(-1, 1, 1, 1)), -127, 127).to(torch.int8)
            dequant = q.to(weight.dtype) * scales.reshape(-1, 1, 1, 1)
            module.weight.copy_(dequant)
            qweights[name] = q.cpu().numpy()
            weight_scales[name] = scales.cpu().tolist()
            original_params += weight.numel()
            quantized_kernel_params += q.numel()
            weight_report[name] = {'shape': list(weight.shape), 'elements': weight.numel(),
                                   'scale': scales.cpu().tolist(), 'saturation_count': int((weight.abs() / scales.reshape(-1,1,1,1) > 127.5).sum().item())}

    activation_saturation = Counter()
    quant_hooks = []
    for name, module in modules.items():
        def apply_fake_quant(_module, _inputs, output, key=name):
            scale = activation_scales[key]
            scaled = output / scale
            activation_saturation[key] += int((scaled.abs() > 127).sum().item())
            return quant_dequant(output, scale)
        quant_hooks.append(module.register_forward_hook(apply_fake_quant))
    input_scale = activation_scales['input_features']

    class QuantizedInputModel(nn.Module):
        def __init__(self, inner):
            super().__init__()
            self.inner = inner
        def forward(self, x):
            scaled = x / input_scale
            activation_saturation['input_features'] += int((scaled.abs() > 127).sum().item())
            return self.inner(quant_dequant(x, input_scale))

    qmodel = QuantizedInputModel(model).to(device).eval()
    args.out_dir.mkdir(parents=True, exist_ok=True)
    valid_result = evaluate(qmodel, valid, preprocessor, device, args.batch_size, False, args.seed + 4242)
    test_result = None if test is None else evaluate(qmodel, test, preprocessor, device, args.batch_size, False, args.seed + 5252)
    for handle in quant_hooks:
        handle.remove()

    # Store an explicit compact int8 kernel payload plus scales; float affine
    # parameters remain in a separate state file for this research baseline.
    np.savez(args.out_dir / 'conv_weights_int8.npz', **qweights)
    qmodel_state_path = args.out_dir / 'ptq_fakequant_state.pth'
    torch.save({'model': model.state_dict(), 'activation_scales': activation_scales,
                'weight_scales': weight_scales, 'checkpoint_epoch': checkpoint['epoch']}, qmodel_state_path)
    report = {
        'method': 'PTQ fake-quant inference; per-output-channel symmetric INT8 conv weights; per-tensor symmetric INT8 activation boundaries; zero_point=0',
        'candidate': (f"Slim channels {config['stage_channels']}" if args.candidate_slim else
                      'W1 channels [8,8,16,16]' if args.candidate_w1 else 'BC-ResNet-1 baseline'),
        'official_test_used': test is not None,
        'temporal_activation': checkpoint.get('config', {}).get('temporal_activation', 'silu'),
        'hardware_compatibility': 'Research comparison only. This is not the project ABI2 integer exporter; SSN/BN, bias, requantization multipliers, SiLU LUT and exact hardware rounding are not proven bit-exact.',
        'source_checkpoint': str(checkpoint_path), 'source_checkpoint_sha256': sha256(checkpoint_path),
        'checkpoint_epoch': int(checkpoint['epoch']), 'calibration': {'dataset': 'GSC v1 train split', 'samples': len(calibration), 'per_class': args.calibration_per_class, 'seed': args.seed, 'activation_boundaries': len(activation_scales)},
        'weights': {'conv_kernel_elements': quantized_kernel_params, 'int8_bytes': quantized_kernel_params, 'fp32_kernel_bytes': 4 * original_params, 'kernel_storage_reduction': 4.0, 'quantized_conv_modules': len(qweights), 'parameters_outside_conv_kernels_remain_float': True},
        'activation_calibration_absmax': activation_stats, 'activation_scales': activation_scales,
        'activation_saturation_counts_on_eval': dict(activation_saturation),
        'fp32_validation': fp32_valid, 'fp32_official_test': fp32_test,
        'validation': valid_result, 'official_test': test_result,
        'artifacts': {'int8_kernel_npz_bytes': (args.out_dir / 'conv_weights_int8.npz').stat().st_size,
                      'fakequant_state_bytes': qmodel_state_path.stat().st_size,
                      'int8_kernel_npz_sha256': sha256(args.out_dir / 'conv_weights_int8.npz'),
                      'fakequant_state_sha256': sha256(qmodel_state_path)},
        'runtime': {'torch': torch.__version__, 'device': torch.cuda.get_device_name(0), 'calibration_seed': args.seed},
    }
    (args.out_dir / 'ptq_report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps({'validation_accuracy_pct': valid_result['accuracy_pct'], 'test_accuracy_pct': None if test_result is None else test_result['accuracy_pct'], 'calibration_samples': len(calibration), 'int8_kernel_bytes': report['weights']['int8_bytes'], 'output': str(args.out_dir)}, ensure_ascii=False))


if __name__ == '__main__':
    main()
