"""Lock the R3 learned candidate and its matched fixed-template control from dev."""
import argparse
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research import evaluate_kws_quiet_r3 as evaluation
from scripts.research.train_kws_quiet_h51 import save_json, sha


def select(reports, dataset, output):
    models, receipts = {}, {}
    evaluator_hash = sha(Path(evaluation.__file__))
    protocol_hash = sha(evaluation.PROTOCOL)
    dev_hash = sha(dataset/'dev.npz')
    for report_path in reports:
        report = evaluation.read(report_path)
        if any(report.get(key) != value for key, value in dict(
                status='PASS', split='dev', fold_sha256=dev_hash, protocol_sha256=protocol_hash,
                script_sha256=evaluator_hash, gate=evaluation.GATE).items()):
            raise ValueError(f'Development receipt mismatch: {report_path}')
        for name, model in report['models'].items():
            if name in models:
                raise ValueError(f'Duplicate model {name}')
            models[name] = model
            receipts[name] = sha(report_path)
    def primary(name):
        m = models[name]['metrics']
        return (m['wake']['first_correct'], m['targets']['missed'],
                m['oov_body']['keyword_frames']/m['oov_body']['valid_frames'])
    baseline, parent = map(primary, ('vq01', 'late_fixed_s97'))
    criteria = {}
    ranks = []
    for seed in (31, 97):
        name = f'all_learned_s{seed}'
        f, misses, oov = primary(name)
        passed = [f >= max(baseline[0],parent[0]), misses <= min(baseline[1],parent[1]), oov < parent[2]]
        criteria[name] = dict(first_correct=f,misses=misses,oov_keyword_fraction=oov,passed=passed)
        ranks.append((-sum(passed), misses, -f, oov, seed))
    seed = min(ranks)[-1]
    chosen = ['vq01','late_fixed_s97',f'all_fixed_s{seed}',f'all_learned_s{seed}']
    output.mkdir(exist_ok=False, parents=True)
    save_json(output/'development.json',dict(dev_reports=receipts,criteria=criteria,selected=chosen))
    save_json(output/'lock.json',dict(models={name:models[name]['identity'] for name in chosen},
        gate=evaluation.GATE, script_sha256=evaluator_hash, protocol_sha256=protocol_hash,
        fold_sha256=sha(dataset/'holdout.npz'),
        fold_manifest_sha256=sha(dataset/'holdout_manifest.json')))
    print(chosen, criteria, flush=True)


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--dev-report',action='append',type=Path,required=True)
    p.add_argument('--dataset',type=Path,required=True)
    p.add_argument('--output',type=Path,required=True)
    args = p.parse_args()
    select(args.dev_report,args.dataset,args.output)
