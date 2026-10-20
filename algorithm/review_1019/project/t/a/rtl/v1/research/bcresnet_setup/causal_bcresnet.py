"""Cumulative causal variants; keep upstream parameter names and dilation unchanged."""
import os
import sys
sys.path.insert(0, os.environ['BCRESNET_SOURCE_ROOT'])
import torch
import torch.nn.functional as F
from torch import nn
from bcresnet import BCResNets


class CausalConv2d(nn.Conv2d):
    def forward(self, x):
        left = (self.kernel_size[1] - 1) * self.dilation[1]
        return self._conv_forward(F.pad(x, (left, 0, 0, 0)), self.weight, self.bias)


def make_causal(conv):
    assert conv.stride[1] == 1
    conv.__class__ = CausalConv2d
    conv.padding = (conv.padding[0], 0)


def build_model(level=0, base_c=8):
    if level not in range(6):
        raise ValueError('level must be 0..5')
    model = BCResNets(base_c)
    for stage in range(4):
        if stage >= 4 - min(level, 4):
            for block in model.BCBlocks[stage]:
                make_causal(block.f1[0].block[0])
    if level == 5:
        make_causal(model.cnn_head[0])
        make_causal(model.classifier[0])
    return model


def state_estimate(model):
    """Batch=1 direct-convolution history + separate delayed residual branches.

    Excludes weights, temporary workspace, frontend, time-pooling accumulator.
    Assumes inference BN/SSN frozen and frequency-pooled temporal branch.
    This is a declared scheduling estimate, not measured device memory.
    """
    ledger = []
    future = 0
    def add(name, conv, frequency):
        nonlocal future
        history = (conv.kernel_size[1]-1)*conv.dilation[1]
        lookahead = 0 if isinstance(conv, CausalConv2d) else history//2
        future += lookahead
        ledger.append(dict(name=name, convolution_history_elements=history*conv.in_channels*frequency,
                           residual_delay_elements=0, lookahead_frames=lookahead))
        return lookahead
    add('head', model.cnn_head[0], 40)
    frequency = 20
    for stage, blocks in enumerate(model.BCBlocks):
        for idx, block in enumerate(blocks):
            if stage in model.s and idx == 0:
                frequency //= 2
            conv = block.f1[0].block[0]
            lookahead = add(f'stage{stage}.block{idx}', conv, 1)
            branches = 1 if block.transition_block else 2
            ledger[-1]['residual_delay_elements'] = lookahead*conv.out_channels*frequency*branches
    add('classifier', model.classifier[0], 5)
    elements = sum(r['convolution_history_elements']+r['residual_delay_elements'] for r in ledger)
    return dict(lookahead_frames=future, fp32_bytes=elements*4, int8_bytes=elements,
                scope='conv history + separate residual alignment buffers; excludes frontend, pooling, workspace, weights',
                ledger=ledger)


def verify():
    torch.set_num_threads(4)
    torch.manual_seed(0)
    reference = build_model().eval()
    x = torch.randn(1, 1, 40, 65)
    reports = []
    for level in range(6):
        model = build_model(level).eval()
        model.load_state_dict(reference.state_dict(), strict=True)
        assert sum(p.numel() for p in model.parameters()) == 9232
        with torch.no_grad():
            assert model(x).shape == (1, 12)
            if level == 0:
                torch.testing.assert_close(model(x), reference(x), rtol=0, atol=0)
            for conv in model.modules():
                if isinstance(conv, CausalConv2d):
                    z = torch.randn(1, conv.in_channels, max(5, conv.kernel_size[0]), 65)
                    changed = z.clone()
                    changed[..., 33:] = torch.randn_like(changed[..., 33:])
                    torch.testing.assert_close(conv(z)[..., :33], conv(changed)[..., :33], rtol=0, atol=0)
                    manual = F.conv2d(F.pad(z, ((conv.kernel_size[1]-1)*conv.dilation[1], 0, 0, 0)),
                        conv.weight, conv.bias, conv.stride, conv.padding, conv.dilation, conv.groups)
                    torch.testing.assert_close(conv(z), manual, rtol=0, atol=0)
            # Verify the entire feature stack before global temporal pooling.
            if level == 5:
                def features(v):
                    v = model.cnn_head(v)
                    for blocks in model.BCBlocks:
                        for block in blocks:
                            v = block(v)
                    return model.classifier[:4](v)
                changed = x.clone()
                changed[..., 33:] = torch.randn_like(changed[..., 33:])
                torch.testing.assert_close(features(x)[..., :33], features(changed)[..., :33], rtol=0, atol=0)
        reports.append(dict(level=level, **state_estimate(model)))
    return dict(result='PASS', checks=['strict checkpoint load', 'parameter count', 'output shape',
        'level0 identical', 'future perturbation causal conv', 'manual left padding',
        'full feature stack future independence in eval mode'], variants=reports)


if __name__ == '__main__':
    import json
    from pathlib import Path
    report = verify()
    Path(__file__).with_name('causal_structure_verification.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
    print(json.dumps(dict(result=report['result'], variants=[{k:v for k,v in r.items() if k!='ledger'} for r in report['variants']]), indent=2))
