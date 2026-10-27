"""All three requested modifications on the full-causal model."""
import hashlib
from pathlib import Path
from torch import nn
from hardware_candidate_model import build_candidate as original_candidate

NAME='align8_bn_relu'
CONFIGS={NAME:dict(stage_channels=[8,8,16,16],spatial_norm='BN',temporal_activation='ReLU',parameters=6380,
                  combined_model_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest())}

def build_candidate(name):
    if name!=NAME:raise ValueError(name)
    model=original_candidate('align8_down')
    for stage in model.BCBlocks:
        for block in stage:
            spatial=block.f2[-1].block
            spatial[1]=nn.BatchNorm2d(spatial[0].out_channels)
            block.f1[0].block[2]=nn.ReLU(inplace=True)
    assert sum(p.numel() for p in model.parameters())==6380
    assert sum(m.__class__.__name__=='SubSpectralNorm' for m in model.modules())==0
    assert sum(isinstance(m,nn.SiLU) for m in model.modules())==0
    return model
