"""Prove training constructors match screened structures before launching training."""
import json
from pathlib import Path
import torch
from hardware_candidate_model import build_candidate,CONFIGS
from screen_hardware_candidates import build


@torch.no_grad()
def main():
    torch.set_num_threads(1)
    results=[]
    for name,cfg in CONFIGS.items():
        model=build_candidate(name).eval()
        config=dict(name=name,widths=cfg['stage_channels'])
        if name=='bn_all':config['bn_stages']=[0,1,2,3]
        screened,_=build(config)
        screened.load_state_dict(model.state_dict(),strict=True)
        x=torch.randn(2,1,40,65)
        torch.testing.assert_close(model(x),screened(x),rtol=0,atol=0)
        def features(z):
            z=model.cnn_head(z)
            for stage in model.BCBlocks:
                for block in stage:z=block(z)
            return model.classifier[:4](z)
        altered=x.clone();altered[...,33:]=torch.randn_like(altered[...,33:])
        torch.testing.assert_close(features(x)[...,:33],features(altered)[...,:33],rtol=0,atol=0)
        results.append(dict(candidate=name,parameters=cfg['parameters'],screened_graph_exact=True,full_causal_features=True))
    report=dict(result='PASS',candidates=results)
    Path(__file__).with_name('hardware_candidate_verification.json').write_text(json.dumps(report,indent=2),encoding='utf-8')
    print(json.dumps(report,indent=2))


if __name__=='__main__':main()
