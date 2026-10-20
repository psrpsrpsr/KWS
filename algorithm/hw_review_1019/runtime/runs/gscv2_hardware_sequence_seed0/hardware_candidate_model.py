"""Screened full-causal variants; no checkpoint slicing or implicit warm start."""
import os,sys
sys.path.insert(0,os.environ['BCRESNET_SOURCE_ROOT'])
import torch
from torch import nn
from bcresnet import ConvBNReLU
import train_w1_channel_candidate as w1
w1.ConvBNReLU=ConvBNReLU
from train_slim_channels import SlimBCResNets
from causal_bcresnet import make_causal

CONFIGS={
    'align8_down':dict(stage_channels=[8,8,16,16],spatial_norm='SSN',parameters=7660),
    'bn_all':dict(stage_channels=[8,12,16,20],spatial_norm='BN',parameters=7760),
}


def build_candidate(name):
    cfg=CONFIGS[name]
    model=SlimBCResNets(cfg['stage_channels'],{},None)
    for stage in model.BCBlocks:
        for block in stage:
            if cfg['spatial_norm']=='BN':
                spatial=block.f2[-1].block
                spatial[1]=nn.BatchNorm2d(spatial[0].out_channels)
            make_causal(block.f1[0].block[0])
    make_causal(model.cnn_head[0]);make_causal(model.classifier[0])
    assert sum(p.numel() for p in model.parameters())==cfg['parameters']
    assert sum(m.__class__.__name__=='SubSpectralNorm' for m in model.modules())==(12 if name=='align8_down' else 0)
    assert sum(isinstance(m,nn.SiLU) for m in model.modules())==12
    return model
