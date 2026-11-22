"""Export the H51 streaming fixture and matching ABI2 per-result GAP/logits."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator
from tools.kws_silence_cost import restore_oracle_snapshot
from tools.kws_silence_fair import gate_mask
from tools.kws_stream_reference import PackedStream


def hex_mem(path, items, bits):
    mask = (1<<bits)-1
    path.write_text(''.join(f'{int(value)&mask:0{bits//4}x}\n' for value in items),encoding='ascii')


def build(candidate_dir, development, output):
    engine = CandidateSilenceEvaluator(candidate_dir)
    template_dir = candidate_dir/'stream/quiet_template'
    template = json.loads((template_dir/'manifest.json').read_text(encoding='utf-8'))
    baseline = PackedStream(engine.image_bytes,engine.manifest_bytes,engine.schedule)
    baseline.start()
    with np.load(development,allow_pickle=False) as data:
        words_a = data['features'][0,:,240:280]
        words_b = data['features'][0,:,390:490]
    zero = np.asarray(template['fe_quiet_feature'], np.int8)
    # First real speech ensures the destination RAM initially differs from the
    # template. The low run crosses the precise 50/51 below-off boundary.
    lengths = (217,40,60,100)
    features = np.concatenate((np.repeat(zero[:,None],lengths[0],axis=1),words_a,
                               np.repeat(zero[:,None],lengths[2],axis=1),words_b),axis=1)
    classes = np.concatenate((np.full(lengths[0],0),np.full(lengths[1],2),
                              np.full(lengths[2],0),np.full(lengths[3],2)))
    score = np.choose(classes,[-1.,0.,1.])
    active = gate_mask(score, hold=51,on=.5,off=-.5)
    expected = engine.evaluate(features,active,strategy='template',template_feature=zero)
    windows, startup, logits, gap = [],[],[],[]
    for frame in np.flatnonzero(active):
        if frame and not active[frame-1]:
            restore_oracle_snapshot(baseline,template_dir/'snapshot.npz')
        result = baseline.push(features[:,frame])
        if result.decision_valid:
            windows.append(int(frame))
            startup.append(int(result.startup_context))
            logits.append(result.logits)
            gap.append(result.gap_sum)
    np.testing.assert_array_equal(windows,np.flatnonzero(expected['valid']))
    np.testing.assert_array_equal(logits,expected['logits'][:,windows].T)
    np.testing.assert_array_equal(startup,expected['startup'][windows])
    output.mkdir(parents=True,exist_ok=False)
    shutil.copy2(candidate_dir/'stream/stream_schedule.json',output)
    shutil.copytree(candidate_dir/'stream/model',output/'model')
    hex_mem(output/'quiet_input.mem',features.T.flat,8)
    hex_mem(output/'quiet_activity.mem',classes,8)
    hex_mem(output/'quiet_windows.mem',windows,32)
    hex_mem(output/'quiet_startup.mem',startup,8)
    hex_mem(output/'quiet_logits.mem',np.asarray(logits).flat,8)
    hex_mem(output/'quiet_gap.mem',np.asarray(gap).flat,32)
    hex_mem(output/'quiet_counts.mem',[features.shape[1],int(active.sum()),len(windows),int((~active).sum()),1],32)
    receipt = dict(status='PASS', binding=engine.binding, input_source_sha256=hashlib.sha256(development.read_bytes()).hexdigest(),
                   input_frames=features.shape[1], frames_processed=int(active.sum()), results=len(windows),
                   expected_runtime_template_restores=1, low_run_frames=60, skipped_frames=int((~active).sum()),
                   first_wake_frame=sum(lengths[:3]), template_next_internal_frame=template['next_frame'],
                   stimulus='R2 scripted frame activity and A/B features from development PCM. Timing left to RTL test.')
    (output/'quiet_fixture_manifest.json').write_text(json.dumps(receipt, indent=2)+'\n',encoding='utf-8')
    print(json.dumps(receipt,indent=2),flush=True)


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for name in ('candidate','development','output'):
        p.add_argument('--'+name,type=Path,required=True)
    ns=p.parse_args()
    torch.set_num_threads(2)
    build(ns.candidate,ns.development,ns.output)
