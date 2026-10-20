"""Reload and validate a saved slim model on the unchanged validation split."""
import argparse
import json
import os
import sys
from pathlib import Path

import torch
from torch.utils.data import DataLoader

import train_slim_channels as slim


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('checkpoint', type=Path)
    args = parser.parse_args()
    sys.path.insert(0, 'E:/bcresnet_runtime')
    sys.path.insert(0, os.environ['BCRESNET_SOURCE_ROOT'])
    from train_fp32 import IndexedSpeech
    from bcresnet import ConvBNReLU
    from utils import Preprocess

    slim.w1.ConvBNReLU = ConvBNReLU
    slim.w1.seed_all(0)
    torch.set_num_threads(4)
    torch.backends.cudnn.benchmark = False
    torch.backends.cudnn.deterministic = True
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    device = torch.device('cuda:0')
    checkpoint = torch.load(args.checkpoint, map_location=device, weights_only=False)
    config = checkpoint['config']
    indices = {int(k): v for k, v in config['selected_indices'].items()}
    model = slim.SlimBCResNets(config['stage_channels'], indices).to(device)
    activation = config.get('temporal_activation', 'silu')
    if activation == 'relu':
        from train_a1_activation import replace_temporal_silu
        changed = replace_temporal_silu(model)
        assert changed == config['replaced_activation_modules']
    assert sum(isinstance(m, torch.nn.SiLU) for m in model.modules()) == (0 if activation == 'relu' else 12)
    model.load_state_dict(checkpoint['model'], strict=True)
    model.eval()
    data_root = Path('E:/bcresnet_runtime/data')
    index = data_root / f"indexes_v1_seed{config['calibration_seed']}" / 'valid.json'
    assert slim.w1.sha256(index) == config['data_index_sha256']['valid']
    dataset = IndexedSpeech(index, data_root)
    frontend = Preprocess(str(data_root / 'speech_commands_v0.01' / '_background_noise_'),
                          device, specaug=False)
    result = slim.w1.evaluate(model, DataLoader(dataset, batch_size=100, shuffle=False,
                                               num_workers=0), frontend, device)
    saved = checkpoint['validation']
    for key in ('samples', 'correct', 'confusion_matrix'):
        assert result[key] == saved[key], f'Reloaded result differs: {key}'
    assert sum(map(sum, result['confusion_matrix'])) == result['samples']
    assert sum(result['confusion_matrix'][i][i] for i in range(12)) == result['correct']
    report = {'checkpoint_sha256': slim.w1.sha256(args.checkpoint),
              'epoch': checkpoint['epoch'], 'stage_channels': config['stage_channels'],
              'temporal_activation': activation,
              'model_stats': slim.model_stats(model, device), 'validation': result,
              'saved_result_reproduced': True, 'official_test_used': False}
    output = args.checkpoint.parent / 'checkpoint_verification.json'
    output.write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(json.dumps({k: v for k, v in report.items() if k != 'validation'}))
    print(json.dumps({k: v for k, v in result.items() if k != 'confusion_matrix'}))


if __name__ == '__main__':
    main()
