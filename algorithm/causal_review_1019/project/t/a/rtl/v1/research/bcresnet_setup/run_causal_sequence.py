"""Sequential fixed-budget experiments; never select hyperparameters using test results."""
import json
from pathlib import Path
import subprocess
import sys
import traceback

ROOT = Path('E:/bcresnet_runtime/runs')
LAUNCH = Path(__file__).parent


def write(path, data):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(data, indent=2), encoding='utf-8')
    tmp.replace(path)


def execute(level, mode, run):
    command = [sys.executable, '-u', '-B', str(LAUNCH/'train_causal.py'),
               '--dataset-version', '2', '--causal-level', str(level),
               '--mode', mode, '--run-dir', str(run)]
    with (LAUNCH/f'level{level}_{mode}.stdout.log').open('x', encoding='utf-8') as out, \
         (LAUNCH/f'level{level}_{mode}.stderr.log').open('x', encoding='utf-8') as err:
        subprocess.run(command, stdout=out, stderr=err, check=True)


def main():
    baseline = ROOT/'gscv2_tau1_seed0'
    assert json.loads((baseline/'status.json').read_text())['state'] == 'complete'
    results = [dict(level=0, run=str(baseline),
                    test=json.loads((baseline/'final_test.json').read_text())['best'])]
    write(LAUNCH/'summary.json', results)
    try:
        smoke = ROOT/'gscv2_causal8_smoke_seed0'
        write(LAUNCH/'status.json', dict(state='smoke', level=1))
        execute(1, 'smoke', smoke)
        assert json.loads((smoke/'smoke_report.json').read_text())['result'] == 'PASS'
        for level, label in enumerate(['8', '8_4', '8_4_2', '8_4_2_1', 'full'], 1):
            # A stop request prevents automatic launch of the next experiment.
            if (LAUNCH/'STOP_SEQUENCE').exists():
                write(LAUNCH/'status.json', dict(state='stopped_before_next_run', next_level=level))
                return
            run = ROOT/f'gscv2_causal_{label}_seed0'
            write(LAUNCH/'status.json', dict(state='training', level=level, run=str(run)))
            execute(level, 'train', run)
            status = json.loads((run/'status.json').read_text())
            if status['state'] != 'complete':
                write(LAUNCH/'status.json', dict(state='stopped_at_run_boundary', level=level, run=str(run)))
                return
            results.append(dict(level=level, run=str(run),
                test=json.loads((run/'final_test.json').read_text())['best'],
                state_estimate=json.loads((run/'state_estimate.json').read_text())))
            write(LAUNCH/'summary.json', results)
        write(LAUNCH/'status.json', dict(state='complete', completed_levels=5))
    except Exception:
        write(LAUNCH/'status.json', dict(state='failed', traceback=traceback.format_exc()))
        raise


if __name__ == '__main__':
    main()
