"""Train-only BN statistics diagnostic: dropout off, parameters untouched."""
import torch


def recalibrate(model,batches):
    before={k:v.detach().clone() for k,v in model.state_dict().items()}
    model.eval()
    norms={name:m for name,m in model.named_modules() if isinstance(m,torch.nn.modules.batchnorm._BatchNorm)}
    if not norms or any(not m.track_running_stats for m in norms.values()):
        raise ValueError('requires tracked BN statistics')
    momentum={name:m.momentum for name,m in norms.items()}
    allowed={f'{name}.{field}' if name else field for name in norms
             for field in ('running_mean','running_var','num_batches_tracked')}
    count=0
    try:
        for m in norms.values(): m.reset_running_stats(); m.momentum=None; m.train()
        with torch.no_grad():
            for x in batches:
                if not torch.isfinite(model(x)).all(): raise ValueError('nonfinite calibration output')
                count+=1
        if not count: raise ValueError('empty calibration')
    finally:
        for name,m in norms.items(): m.momentum=momentum[name]
        model.eval()
    after=model.state_dict()
    changed=[k for k in before if not torch.equal(before[k],after[k])]
    if any(k not in allowed for k in changed): raise ValueError('calibration changed learned/non-BN state')
    for m in norms.values():
        if int(m.num_batches_tracked)!=count: raise ValueError('BN traversal mismatch')
        if not torch.isfinite(m.running_mean).all() or not torch.isfinite(m.running_var).all() or (m.running_var<0).any():
            raise ValueError('invalid calibrated statistics')
    return {'bn_layers':len(norms),'batches':count,'changed_keys':changed,
            'only_bn_buffers_changed':True,'dropout_disabled':True,
            'estimator':'PyTorch momentum=None cumulative batch-statistic average; not exact pooled population variance'}
