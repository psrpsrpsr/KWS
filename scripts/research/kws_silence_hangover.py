"""Predeclared hangover-only ablation of frozen VB31 software quiet gating.

Replays saved source features. All four hold values are reported; test results
must not choose the operating point. No model training or hardware changes.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
import torch

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research.kws_silence_experiment import gate, case_metrics, summarize
from tools.kws_silence_stream import SilenceStreamEvaluator

BASE=ROOT/'build/silence_gate_r1_20261111'
HOLDS=(20,50,100,216)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def dump(path,value):
    Path(path).write_text(json.dumps(value,indent=2,ensure_ascii=False,allow_nan=False)+'\n',encoding='utf-8')


def registration(output):
    output.mkdir(parents=True,exist_ok=True)
    source=BASE/'streams_valid_r1/freeze.json'
    frozen=json.loads(source.read_text(encoding='utf-8'))
    config=frozen['config']
    if config['score']!='a8_mean' or config['hold_frames']!=20:
        raise ValueError('Unexpected original control configuration')
    record=dict(kind='predeclared hold-only freeze-state software ablation',
        holds_frames=list(HOLDS),hold_unit_seconds=.01,
        score='final A8 arithmetic mean of the 40 frequency bands',
        threshold=config['threshold'],off_delta=config['off_delta'],margin=config.get('margin',4),
        initial_warm_frames=217,strategy='freeze',
        selection_rule='Report every preregistered hold; do not choose a hold from test results.',
        config=config,validation_source_freeze_sha256=sha(source),
        source_sha256=sha(Path(__file__)),
        root_metrics_source_sha256=sha(ROOT/'scripts/research/kws_silence_experiment.py'),
        model_evaluator_source_sha256=sha(ROOT/'tools/kws_silence_stream.py'))
    path=output/'preregistration.json'
    if path.exists():
        if json.loads(path.read_text(encoding='utf-8'))!=record:
            raise ValueError('Immutable preregistration differs; use a new output directory')
    else:
        dump(path,record)
    return record


def run(split,output):
    prereg=registration(output)
    source=BASE/f'streams_{split}_r1'
    if not (source/'report.json').is_file():
        raise ValueError('Source stream run must finish with report.json before replay')
    source_report=json.loads((source/'report.json').read_text(encoding='utf-8'))
    if source_report['freeze']['config']!=prereg['config']:
        raise ValueError('Source threshold differs from preregistered validation config')
    out=output/split
    out.mkdir(parents=True,exist_ok=False)
    (out/'traces').mkdir()
    dump(out/'freeze.json',dict(preregistration_sha256=sha(output/'preregistration.json'),
        source_report_sha256=sha(source/'report.json'),
        source_cases_sha256=sha(source/'cases.jsonl'),split=split,
        source_model_binding=source_report['binding']))
    torch.set_num_threads(2)
    engine=SilenceStreamEvaluator()
    if engine.binding!=source_report['binding']:
        raise ValueError('Source model binding differs')
    originals=[json.loads(line) for line in (source/'cases.jsonl').read_text(encoding='utf-8').splitlines()]
    rows=[]
    started=time.monotonic()
    for number,original in enumerate(originals):
        tracepath=source/'traces'/f'{original["id"]}.npz'
        with np.load(tracepath,allow_pickle=False) as saved:
            x=saved['features'];times=saved['times']
            if x.dtype!=np.int8 or x.shape[0]!=40:
                raise ValueError('Invalid saved feature tensor')
            scores=x.astype(np.float64).mean(axis=0)
            baseline=dict(logits=saved['baseline_logits'],valid=saved['baseline_valid'])
            metrics={'baseline':original['metrics']['baseline']}
            traces={}
            for hold in HOLDS:
                active=gate(scores,prereg['threshold'],prereg['off_delta'],hold)
                result=engine.evaluate(x,active,strategy='freeze')
                if hold==20:
                    np.testing.assert_array_equal(active,saved['fe_active'])
                    np.testing.assert_array_equal(result['valid'],saved['fe_freeze_valid'])
                    np.testing.assert_array_equal(result['logits'],saved['fe_freeze_logits'])
                name=f'hold{hold}_freeze'
                metric=case_metrics(result,baseline,times,active,
                    original['condition']['start_b'],original['b_label'],prereg['margin'])
                if hold==20 and metric!=original['metrics']['fe_freeze']:
                    raise ValueError('Original hold20 metrics differ')
                metrics[name]=metric
                traces.update({name+'_active':active,name+'_logits':result['logits'],name+'_valid':result['valid']})
            row={k:v for k,v in original.items() if k!='metrics'}
            row.update(source_trace=tracepath.relative_to(ROOT).as_posix(),
                source_trace_sha256=sha(tracepath),metrics=metrics)
            rows.append(row)
            np.savez_compressed(out/'traces'/f'{original["id"]}.npz',**traces)
            with (out/'cases.jsonl').open('a',encoding='utf-8') as f:
                f.write(json.dumps(row,ensure_ascii=False)+'\n')
        if number%30==0 or number+1==len(originals):
            print(f'{split} hangover cases {number+1}/{len(originals)} elapsed={time.monotonic()-started:.1f}s',flush=True)
    summary=summarize(rows)
    report=dict(status='PASS',split=split,cases=len(rows),
        unique_b_sources=len({r['b_source'] for r in rows}),binding=engine.binding,
        preregistration_sha256=sha(output/'preregistration.json'),
        original_hold20_gate_logits_valid_metrics_exact=True,
        elapsed_seconds=time.monotonic()-started,summary=summary,
        limitations=['All holds are reported; no test-driven operating point selection.',
            'A longer hangover can prevent sleep altogether on short gaps; count actual processed frames.',
            'Event timing is relative to 1s clip boundary, not manually annotated speech onset.',
            'Core excludes same-word and other stress-grid variants; variants share B sources.',
            'Wrong events are B-window counts, not FAR/hour.',
            'Fixed-point output availability is not event recognition accuracy.',
            'NN frame counts are software work proxies, not SRAM or physical power measurements.'])
    dump(out/'report.json',report)
    print(json.dumps(summary['core'],indent=2),flush=True)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--split',choices=['valid','test'],required=True)
    parser.add_argument('--output',type=Path,default=BASE/'hangover_r1')
    args=parser.parse_args()
    run(args.split,args.output)
