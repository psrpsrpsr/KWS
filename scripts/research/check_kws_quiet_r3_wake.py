"""Check exported frame scores against a restored packed stream at a measured wake."""
import argparse
import json
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.evaluate_kws_quiet_r3 import GATE, fixed_mask, read, read_fold, sha
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator
from tools.kws_silence_cost import restore_oracle_snapshot


def check(dataset, replay, models):
    report = read(replay / 'report.json')
    data, rows, digest = read_fold(dataset, report['split'])
    if digest != report['fold_sha256']:
        raise ValueError('Dataset differs from the evaluated fold')
    checks = {}
    for name, path in models.items():
        model = CandidateSilenceEvaluator(path)
        evaluated = report['models'][name]
        predictions = replay / f'{name}.npz'
        if evaluated['identity']['binding'] != model.binding or sha(predictions) != evaluated['scores_sha256']:
            raise ValueError('Model or score archive differs from the evaluation')
        cases = read(replay / f'{name}.json')
        i = next(index for index, row in enumerate(cases) if 'wake' in row)
        wake = cases[i]['wake']['wake_frame']
        features = data['features'][i, :, :data['lengths'][i]]
        active = fixed_mask(features.sum(axis=0, dtype=np.int16), GATE['on_sum'], GATE['off_sum'])
        if cases[i]['id'] != rows[i]['id'] or wake < 1 or active[wake-1] or not active[wake]:
            raise ValueError('Expected a sleep-to-active transition on the bound sample')
        packed = model.new_packed()
        snapshot = path / 'stream/quiet_template/snapshot.npz'
        restore_oracle_snapshot(packed, snapshot)
        frames = 0
        with np.load(predictions, allow_pickle=False) as stored:
            logits, valid = stored['logits'][i], stored['valid'][i]
            for t in range(wake, min(len(active), wake+150)):
                if not active[t]:
                    break
                actual = packed.push(features[:, t])
                if not valid[t]:
                    raise AssertionError(f'Missing score at {t}')
                np.testing.assert_array_equal(actual.logits, logits[:, t], err_msg=f'{name} frame {t}')
                frames += 1
        checks[name] = dict(id=rows[i]['id'], wake=wake, frames=frames, scores=frames*12,
                            image=model.binding['image_sha256'], snapshot_sha256=sha(snapshot))
    return dict(fold_sha256=digest, evaluation_sha256=sha(replay/'report.json'), checks=checks)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ('dataset', 'replay', 'output'):
        parser.add_argument('--'+arg, type=Path, required=True)
    parser.add_argument('--model', action='append', required=True)
    args = parser.parse_args()
    paths = dict(item.split('=', 1) for item in args.model)
    result = check(args.dataset, args.replay, {k:Path(v) for k,v in paths.items()})
    args.output.write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    print(json.dumps(result['checks']))
