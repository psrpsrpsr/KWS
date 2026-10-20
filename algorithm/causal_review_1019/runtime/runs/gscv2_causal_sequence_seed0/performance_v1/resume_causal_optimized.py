"""Continue stopped level1 then remaining fixed experiments; keep original snapshots."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import traceback

ROOT = Path('E:/bcresnet_runtime/runs')
SEQUENCE = ROOT/'gscv2_causal_sequence_seed0'
HERE = Path(__file__).parent


def write(path, data):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(data, indent=2), encoding='utf-8')
    tmp.replace(path)


def main():
    report = json.loads((HERE/'causal_performance_report.json').read_text())
    assert report['result'] == 'PASS'
    run = ROOT/'gscv2_causal_8_seed0'
    status = json.loads((run/'status.json').read_text())
    assert status['state'] == 'stopped_at_epoch_boundary'
    assert json.loads((SEQUENCE/'status.json').read_text())['state'] == 'stopped_at_run_boundary'
    manifest = dict(resume_epoch=status['epoch'], optimization='lossless PCM16 CPU audio cache if RAM permits; cache GPU noise; CPU batch labels; upstream math/RNG unchanged',
        verification=report, sha256={p.name:hashlib.sha256(p.read_bytes()).hexdigest()
            for p in HERE.glob('*.py')})
    write(HERE/'performance_manifest.json', manifest)
    results = json.loads((SEQUENCE/'summary.json').read_text())
    (run/'STOP_AFTER_EPOCH').unlink()
    (SEQUENCE/'STOP_SEQUENCE').unlink()
    try:
        for level, label in enumerate(['8','8_4','8_4_2','8_4_2_1','full'],1):
            if (SEQUENCE/'STOP_SEQUENCE').exists():
                write(SEQUENCE/'status.json', dict(state='stopped_before_next_run',next_level=level))
                return
            run = ROOT/f'gscv2_causal_{label}_seed0'
            write(SEQUENCE/'status.json',dict(state='training',level=level,run=str(run),performance_launcher=str(HERE)))
            command = [sys.executable,'-u','-B',str(HERE/'causal_optimized_worker.py'),
                       '--causal-level',str(level),'--mode','train','--run-dir',str(run)]
            if level == 1:
                command.append('--resume')
            with (HERE/f'level{level}.stdout.log').open('x') as out, (HERE/f'level{level}.stderr.log').open('x') as err:
                subprocess.run(command,stdout=out,stderr=err,check=True)
            if json.loads((run/'status.json').read_text())['state'] != 'complete':
                write(SEQUENCE/'status.json',dict(state='stopped_at_run_boundary',level=level,run=str(run)))
                return
            results.append(dict(level=level,run=str(run),
                test=json.loads((run/'final_test.json').read_text())['best'],
                state_estimate=json.loads((run/'state_estimate.json').read_text())))
            write(SEQUENCE/'summary.json',results)
        write(SEQUENCE/'status.json',dict(state='complete',completed_levels=5))
    except Exception:
        write(SEQUENCE/'status.json',dict(state='failed',traceback=traceback.format_exc()))
        raise


if __name__ == '__main__':
    main()
