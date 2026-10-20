"""Finite-utterance frame streaming with explicit delayed residuals and exact boundary flush.

Counts persistent tensor backing storage, not weights or verification output buffers.
The schedule is deliberately straightforward, not a minimum-memory implementation.
"""
import json
from collections import deque
from pathlib import Path
import torch
import torch.nn.functional as F
from causal_bcresnet import build_model, CausalConv2d

ROOT = Path('E:/bcresnet_runtime/runs')


class StreamConv:
    def __init__(self, conv):
        self.conv = conv
        self.span = (conv.kernel_size[1]-1)*conv.dilation[1]
        self.right = 0 if isinstance(conv,CausalConv2d) else self.span//2
        self.left = self.span-self.right
        self.history = deque()
        self.template = None

    def push(self, x):
        if self.template is None:
            # Shape metadata only; never retain an additional input tensor.
            self.template = tuple(x.shape)
            self.history.extend(torch.zeros_like(x) for _ in range(self.left))
        self.history.append(x.clone())
        if len(self.history) < self.span+1:
            return None
        window = torch.cat(list(self.history),dim=-1)
        y = F.conv2d(window,self.conv.weight,self.conv.bias,self.conv.stride,
                     (self.conv.padding[0],0),self.conv.dilation,self.conv.groups)
        self.history.popleft()
        return y

    def finish(self):
        if self.template is None:
            return []
        values = [self.push(torch.zeros(self.template)) for _ in range(self.right)]
        return [v for v in values if v is not None]

    def tensors(self):
        return list(self.history)


class StreamLayer:
    def __init__(self, conv, post):
        self.conv = StreamConv(conv)
        self.post = post

    def push(self, x):
        y = self.conv.push(x)
        return None if y is None else self.post(y)

    def finish(self):
        return [self.post(y) for y in self.conv.finish()]

    def tensors(self):
        return self.conv.tensors()


class StreamBlock:
    def __init__(self, block):
        self.block = block
        self.conv = StreamConv(block.f1[0].block[0])
        self.aux = deque()
        self.identity = deque()

    def complete(self, temporal):
        b = self.block
        temporal = b.f1[0].block[1:](temporal)
        temporal = b.f1[1:](temporal)
        y = temporal + self.aux.popleft()
        if not b.transition_block:
            y = y + self.identity.popleft()
        return F.relu(y)

    def push(self, x):
        b = self.block
        aux = b.f2(x)
        self.aux.append(aux.clone())
        if not b.transition_block:
            self.identity.append(x.clone())
        y = self.conv.push(b.avg_gpool(aux))
        return None if y is None else self.complete(y)

    def finish(self):
        result = [self.complete(y) for y in self.conv.finish()]
        assert not self.aux and not self.identity
        return result

    def tensors(self):
        return self.conv.tensors()+list(self.aux)+list(self.identity)


class StreamingModel:
    def __init__(self, model, on_output=None):
        self.model = model
        self.on_output = on_output  # Verification sink, not required inference state.
        self.nodes = [StreamLayer(model.cnn_head[0],model.cnn_head[1:])]
        self.nodes += [StreamBlock(b) for stage in model.BCBlocks for b in stage]
        self.nodes += [StreamLayer(model.classifier[0],model.classifier[1:4])]
        self.total = torch.zeros(1,32,1,1)
        self.count = torch.zeros((),dtype=torch.int64)
        self.peak_bytes = 0
        self.peak_ledger = []

    def measure(self):
        # Deduplicate backing storage, so aliases cannot inflate the count.
        seen = set()
        ledger = []
        for name,tensors in [(f'node{i}',n.tensors()) for i,n in enumerate(self.nodes)] + [('pool',[self.total,self.count])]:
            size = 0
            for tensor in tensors:
                storage = tensor.untyped_storage()
                key = (str(tensor.device),storage.data_ptr())
                if key not in seen:
                    seen.add(key)
                    size += storage.nbytes()
            ledger.append(dict(name=name,bytes=size))
        size = sum(r['bytes'] for r in ledger)
        if size > self.peak_bytes:
            self.peak_bytes,self.peak_ledger = size,ledger

    def feed(self, x, start=0):
        for node in self.nodes[start:]:
            x = node.push(x)
            if x is None:
                self.measure()
                return
        self.total.add_(x)
        self.count.add_(1)
        if self.on_output is not None:
            self.on_output(x)
        self.measure()

    def finish(self):
        # Flush each layer's own right padding, never feed zero audio through BN.
        for i,node in enumerate(self.nodes):
            for x in node.finish():
                self.feed(x,i+1)
        assert int(self.count)>0
        return self.model.classifier[5](self.total/self.count).flatten(1)


@torch.no_grad()
def main():
    torch.set_num_threads(1)
    torch.manual_seed(0)
    results = []
    for level,tag in enumerate(['baseline','8','8_4','8_4_2','8_4_2_1','full']):
        run = ROOT/('gscv2_tau1_seed0' if level==0 else f'gscv2_causal_{tag}_seed0')
        assert json.loads((run/'status.json').read_text())['state']=='complete'
        model = build_model(level).eval()
        checkpoint = torch.load(run/'best.pth',map_location='cpu',weights_only=False)
        model.load_state_dict(checkpoint['model'],strict=True)
        cases=[]
        for length in [1,17,101,181]:
            x = torch.randn(1,1,40,length)
            expected = model(x)
            expected_features = model.cnn_head(x)
            for stage in model.BCBlocks:
                for block in stage:
                    expected_features = block(expected_features)
            expected_features = model.classifier[:4](expected_features)
            verification_frames = []
            stream = StreamingModel(model,lambda y:verification_frames.append(y.clone()))
            first_output = None
            for frame in range(length):
                stream.feed(x[...,frame:frame+1])
                if first_output is None and int(stream.count)>0:
                    first_output=frame
            actual = stream.finish()
            assert int(stream.count)==length
            actual_features = torch.cat(verification_frames,dim=-1)
            torch.testing.assert_close(actual_features,expected_features,atol=2e-4,rtol=2e-4)
            torch.testing.assert_close(actual,expected,atol=2e-4,rtol=2e-4)
            cases.append(dict(frames=length,max_abs_logit_error=float((actual-expected).abs().max()),
                              max_abs_feature_error=float((actual_features-expected_features).abs().max()),
                              first_output_input_index=first_output,persistent_tensor_peak_bytes=stream.peak_bytes,
                              ledger=stream.peak_ledger))
        results.append(dict(level=level,variant=tag,cases=cases,
                            state_bytes=max(c['persistent_tensor_peak_bytes'] for c in cases)))
    report=dict(result='PASS',dtype='FP32',device='CPU',batch=1,results=results,
        includes='conv histories, separate delayed residual branches, running temporal sum (128 bytes), int64 count (8 bytes)',
        excludes='model weights, frontend, Python/container overhead, temporary operator workspace',
        boundary='finite utterance with explicit layer-local flush; running utterance pool, not sliding-window KWS',
        requested_state_bytes=[14752,5712],requested_state_reproduced=False)
    path=Path(__file__).with_name('streaming_state_verification.json')
    path.write_text(json.dumps(report,indent=2),encoding='utf-8')
    print(json.dumps(dict(result=report['result'],results=[dict(variant=r['variant'],bytes=r['state_bytes']) for r in results]),indent=2))


if __name__=='__main__':
    main()
