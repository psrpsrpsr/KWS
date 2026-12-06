"""Differentiable VB31 temporal graph in deployed A8/W8 code units.

The initial graph is the authenticated canonical graph, including its folded
BN constants. Learned templates are modeled by a quiet prefix evaluated with
the current model parameters. Only the backward pass approximates rounding.
"""
from __future__ import annotations

from pathlib import Path

import numpy as np
import torch
from torch import nn
import torch.nn.functional as F

from tools.kws_causal_graph_reference import CausalGraphReference


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_BUNDLE = ROOT / 'build/kws_v3/model_r1/canonical'
DEFAULT_TRAIN_NODES = ('classifier_project', 'logits')
EXACT_INTEGER_MAX = (1 << 53) - 1
ACC32_MAX = (1 << 31) - 1


def round_ste(x: torch.Tensor) -> torch.Tensor:
    """Round ties to even on the forward path and pass the local gradient."""
    x_detached = x.detach()
    return x_detached.round() + (x - x_detached)


def power_of_two_ratio(multiplier, shift):
    """The binary representation is exact for this multiplier width."""
    return np.ldexp(np.asarray(multiplier, np.float64), -np.asarray(shift, np.int32))


class _Conv(nn.Module):
    def __init__(self, ref, spec, trainable):
        super().__init__()
        self.weight_name, self.bias_name = spec['weight']['tensor'], spec['bias']['tensor']
        quant = spec['requant']
        multiplier = ref(quant['multiplier']).astype(np.int64)
        shift = ref(quant['shift'])
        ratio = power_of_two_ratio(multiplier, shift)
        weights = ref(spec['weight']).astype(np.float64)
        bias = ref(spec['bias']).astype(np.float64)
        mac_bound = int(np.prod(weights.shape[1:])) * 127 * 128
        bias_limit = np.minimum(ACC32_MAX, EXACT_INTEGER_MAX // np.maximum(1, np.abs(multiplier))) - mac_bound
        if np.any(np.abs(bias) > bias_limit):
            raise ValueError('Canonical convolution exceeds exact float64 or ACC32 range')
        if trainable:
            self.weight_master = nn.Parameter(torch.from_numpy(weights))
            # Optimize in output-code units so a gradient need not accumulate
            # thousands of sub-unit steps just to change an effective bias.
            self.bias_delta = nn.Parameter(torch.zeros_like(torch.from_numpy(bias)))
        else:
            self.register_buffer('weight_master', torch.from_numpy(weights), persistent=False)
            self.register_parameter('bias_delta', None)
        self.register_buffer('bias_base', torch.from_numpy(bias), persistent=False)
        self.register_buffer('ratio', torch.from_numpy(ratio), persistent=False)
        self.register_buffer('bias_limit', torch.from_numpy(bias_limit.astype(np.float64)), persistent=False)
        ph, pw = spec['padding']
        left = spec['dilation'][1] * (weights.shape[-1] - 1) if spec.get('causal_w', False) else pw
        self.padding = (left, 0 if spec.get('causal_w', False) else pw, ph, ph)
        self.stride = tuple(spec['stride'])
        self.dilation = tuple(spec['dilation'])
        self.groups = spec['groups']
        self.minimum = 0 if spec['relu'] else -128

    def operands(self):
        if self.bias_delta is None:
            return self.weight_master, self.bias_base
        weight = round_ste(self.weight_master.clamp(-127, 127))
        # The frozen graph includes zero-multiplier channels. Their outputs
        # and gradients are zero regardless of the bias.
        bias_ratio = self.ratio.masked_fill(self.ratio == 0, 1)
        bias_real = self.bias_base + self.bias_delta / bias_ratio
        bias = round_ste(bias_real.clamp(-self.bias_limit, self.bias_limit))
        return weight, bias

    def forward(self, value):
        weight, bias = self.operands()
        acc = F.conv2d(F.pad(value, self.padding), weight, bias=bias, stride=self.stride,
                       dilation=self.dilation, groups=self.groups)
        # All ACC32 and products use representable integer values. The ratios
        # are powers of two times a fixed integer and introduce no tie drift.
        return round_ste(acc * self.ratio[None, :, None, None]).clamp(self.minimum, 127)


class _Pool(nn.Module):
    def __init__(self, ref, spec, sliding):
        super().__init__()
        self.height, self.width = spec['kernel_size']
        self.sliding = sliding
        expected_stride = [1, self.width] if sliding else [1, 1]
        if spec['stride'] != expected_stride or spec['padding'] != [0, 0]:
            raise ValueError('Unexpected pooling geometry in VB31')
        q = spec['requant']
        multiplier, shift = int(ref(q['multiplier'])), int(ref(q['shift']))
        if self.height * self.width * 128 * abs(multiplier) > EXACT_INTEGER_MAX:
            raise ValueError('VB31 pooling product exceeds exact float64 range')
        self.ratio = float(power_of_two_ratio(multiplier, shift))

    def forward(self, value):
        if self.sliding:
            if self.height != 1 or value.shape[2] != 1:
                raise ValueError('Unexpected sliding pool input height')
            prefix = F.pad(value.cumsum(dim=3), (1, 0))
            acc = prefix[..., self.width:] - prefix[..., :-self.width]
        else:
            if self.width != 1 or value.shape[2] != self.height:
                raise ValueError('Unexpected frequency pool extent')
            acc = value.sum(dim=2, keepdim=True)
        return round_ste(acc * self.ratio).clamp(-128, 127)


class _Add(nn.Module):
    def __init__(self, ref, spec):
        super().__init__()
        shifts = [int(ref(q['shift'])) for q in spec['requants']]
        common = max(shifts)
        coefficients = [int(ref(q['multiplier'])) << (common-shift)
                        for q, shift in zip(spec['requants'], shifts)]
        if 128 * sum(abs(c) for c in coefficients) > EXACT_INTEGER_MAX:
            raise ValueError('VB31 residual sum exceeds exact float64 range')
        self.ratios = tuple(float(power_of_two_ratio(c, common)) for c in coefficients)
        self.minimum = 0 if spec['relu'] else -128

    def forward(self, *values):
        acc = sum(value * ratio for value, ratio in zip(values, self.ratios))
        return round_ste(acc).clamp(self.minimum, 127)


class QuietFineTuneModel(nn.Module):
    """VB31 values and normal backprop through configurable folded convolutions.

    ``codes`` is a signed INT8 tensor shaped ``[batch, 40, time]``. Output
    ``[batch, 12, time-100]`` is in A8 logit units, beginning at input n=100.
    Pass ``restore=True`` to prepend 217 copies of the configured quiet feature
    on a template wake and return one output per real input frame. The same
    quantized feature initializes the exported integer state snapshot.

    Batch padding is harmless *after* the actual segment because the graph is
    causal. Exclude all padding outputs and synthetic prefixes from the loss.
    """

    window = 101
    prefill_frames = 217

    def __init__(self, bundle=DEFAULT_BUNDLE, train_nodes=DEFAULT_TRAIN_NODES, *,
                 quiet_feature=None, learn_quiet=False, quiet_max_delta=32):
        super().__init__()
        ref = CausalGraphReference(bundle)
        metadata = ref.bundle.manifest['metadata']
        if len(ref.nodes) != 69 or metadata['deployment_profile'] != 'causal_bn_relu_881616_v1':
            raise ValueError('Expected the 69-node VB31 folded BN/ReLU deployment graph')
        self.bundle_sha256 = ref.bundle.manifest['bundle_sha256']
        self.input_scale = float(metadata['model']['input']['scale'])
        self.output_scale = float(metadata['model']['output']['scale'])
        self.train_nodes = tuple(train_nodes)
        convolution_names = {n['name'] for n in ref.nodes if n['op'] == 'conv2d'}
        if len(set(self.train_nodes)) != len(self.train_nodes) or set(self.train_nodes) - convolution_names:
            raise ValueError('train_nodes must name distinct deployed convolutions')
        self.nodes = [(node['name'], node['inputs']) for node in ref.nodes]
        modules = []
        for node in ref.nodes:
            name, spec, op = node['name'], node['spec'], node['op']
            if op == 'conv2d':
                modules.append(_Conv(ref.ref, spec, name in self.train_nodes))
            elif op == 'avg_pool2d':
                modules.append(_Pool(ref.ref, spec, name == 'classifier_pool'))
            elif op == 'add':
                modules.append(_Add(ref.ref, spec))
            else:
                raise ValueError(f'Unexpected VB31 operation: {op}')
        self.layers = nn.ModuleList(modules)
        if [name for name, _ in self.nodes[-2:]] != ['classifier_pool', 'logits']:
            raise ValueError('Expected classifier pool followed by the VB31 logits convolution')
        self.classifier_channels = int(self.layers[-1].weight_master.shape[1])
        if not isinstance(quiet_max_delta, int) or not 0 <= quiet_max_delta <= 255:
            raise ValueError('Expected an integer quiet feature displacement between 0 and 255')
        if learn_quiet and (quiet_feature is None or quiet_max_delta == 0):
            raise ValueError('Learning quiet state requires an initial feature and a positive displacement')
        quiet = None
        if quiet_feature is not None:
            quiet = torch.as_tensor(quiet_feature)
            if quiet.shape != (40,) or quiet.dtype != torch.int8:
                raise ValueError('Expected signed INT8 quiet feature [40]')
            quiet = quiet.to(dtype=torch.float64).clone()
        self.register_buffer('quiet_base', quiet, persistent=False)
        self.quiet_delta = nn.Parameter(torch.zeros_like(quiet)) if learn_quiet else None
        self.quiet_max_delta = quiet_max_delta

    def quiet_codes(self) -> torch.Tensor:
        """Get the bounded quiet vector with integer forward and STE backward."""
        if self.quiet_base is None:
            raise ValueError('Template restore requires a configured quiet feature')
        if self.quiet_delta is None:
            return self.quiet_base
        master = self.quiet_base + self.quiet_delta
        lower = (self.quiet_base - self.quiet_max_delta).clamp_min(-128)
        upper = (self.quiet_base + self.quiet_max_delta).clamp_max(127)
        quantized = master.detach().clamp(lower, upper).round()
        return quantized + (master - master.detach())

    @torch.no_grad()
    def quiet_template_codes(self) -> np.ndarray:
        return self.quiet_codes().to(device='cpu', dtype=torch.int8).numpy()

    @staticmethod
    def _validate_features(codes):
        if codes.ndim != 3 or codes.shape[1] != 40 or codes.dtype != torch.int8 or len(codes) == 0:
            raise ValueError('Expected nonempty signed INT8 [batch,40,time]')

    def _evaluate_graph(self, codes, node_count):
        values = {'input': codes[:, None, :, :].to(dtype=torch.float64)}
        for (name, inputs), layer in zip(self.nodes[:node_count], self.layers):
            values[name] = layer(*(values[key] for key in inputs))
        return values

    def forward(self, codes: torch.Tensor, *, capture=False, restore=False):
        self._validate_features(codes)
        if restore:
            prefix = self.quiet_codes()[None, :, None].expand(len(codes), -1, self.prefill_frames)
            codes = torch.cat((prefix, codes.to(dtype=prefix.dtype)), dim=-1)
        if codes.shape[-1] < self.window:
            logits = codes.new_empty((len(codes), 12, 0), dtype=torch.float64)
            return (logits, {}) if capture else logits
        values = self._evaluate_graph(codes, len(self.nodes))
        logits = values['logits'][:, :, 0, :]
        if restore:
            logits = logits[:, :, self.prefill_frames - (self.window - 1):]
        if capture:
            return logits, {name: values[name] for name, _ in self.nodes}
        return logits

    def classifier_input(self, codes: torch.Tensor) -> torch.Tensor:
        """Return sliding GAP output codes [B,32,T-100].

        Cache this output across optimizer steps only while every preceding
        layer is fixed. Values may be stored as INT8 and reloaded by classify.
        """
        self._validate_features(codes)
        if codes.shape[-1] < self.window:
            return codes.new_empty((len(codes), self.classifier_channels, 0), dtype=torch.float64)
        values = self._evaluate_graph(codes, len(self.nodes)-1)
        return values['classifier_pool'][:, :, 0, :]

    def classify(self, pool_codes: torch.Tensor) -> torch.Tensor:
        """Evaluate the logits convolution for exact cached GAP output codes."""
        if pool_codes.ndim != 3 or pool_codes.shape[1] != self.classifier_channels:
            raise ValueError('Expected [batch,32,time] classifier input codes')
        if pool_codes.shape[-1] == 0:
            return pool_codes.new_empty((len(pool_codes), 12, 0), dtype=torch.float64)
        value = pool_codes[:, :, None, :].to(dtype=torch.float64)
        return self.layers[-1](value)[:, :, 0, :]

    @torch.no_grad()
    def tensor_overrides(self) -> dict[str, np.ndarray]:
        """Export effective integer weight and bias values at frozen scales."""
        overrides = {}
        for (name, _), layer in zip(self.nodes, self.layers):
            if name not in self.train_nodes:
                continue
            weight, bias = layer.operands()
            overrides[layer.weight_name] = weight.cpu().numpy().astype(np.int8)
            overrides[layer.bias_name] = bias.cpu().numpy().astype('<i4')
        return overrides
