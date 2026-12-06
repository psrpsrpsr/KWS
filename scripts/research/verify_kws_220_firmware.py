"""Compare production C to the frozen Python decision rule on ordered result batches."""
import argparse
import json
import re
import struct
import subprocess
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.readout_one_second import decode


def verify(cases, exe, publication_batches=None):
    wire = bytearray()
    expected = []
    cross_batch = records = 0
    for sid, (scores, valid) in enumerate(cases):
        frames = np.flatnonzero(valid)
        sizes = ([min(10, len(frames) - i) for i in range(0, len(frames), 10)]
                 if publication_batches is None else publication_batches[sid])
        assert sum(sizes) == len(frames) and all(0 < n <= 10 for n in sizes)
        batches = np.repeat(np.arange(len(sizes)), sizes)
        for j, label in decode(scores, valid, np.arange(len(valid)), ('delay', 6, 10)):
            k = int(np.searchsorted(frames, j))
            cross_batch += batches[k - 9] != batches[k]
            expected.append((sid, j, label))
        records += len(frames)
        offset = 0
        for size in sizes:
            batch = frames[offset:offset + size]
            offset += size
            wire.extend(struct.pack('<I', len(batch)))
            for frame in batch:
                wire.extend(struct.pack('<I', frame))
                wire.extend(scores[frame].tobytes())
        wire.extend(bytes(4))
    run = subprocess.run([str(exe)], input=wire, capture_output=True, check=True)
    actual = [tuple(map(int, row.split())) for row in run.stdout.splitlines()]
    if actual != expected:
        raise ValueError(f'C events differ: expected {len(expected)}, got {len(actual)}')
    return dict(sessions=len(cases), records=records, events=len(actual),
                cross_batch_events=int(cross_batch), mismatches=0), actual


def rtl_trace(log):
    text = log.read_text()
    if 'kws_soc_top_tb PASS' not in text or not json.loads((log.parent / 'report.json').read_text())['passed']:
        raise ValueError('missing successful RTL regression')
    rows = re.findall(r'^BATCH_ROW (\d+) (\d+) ([\da-fA-F]{16}) ([\da-fA-F]{8})', text, re.M)
    pubs = [(int(t), int(i)) for t, i in re.findall(r'^BATCH_PUB (\d+) (\d+)', text, re.M)]
    notices = np.array([int(t) for t in re.findall(r'^BATCH_NOTIFY (\d+)', text, re.M)])
    assert rows and len(rows) == len(pubs)
    scores = np.zeros((int(rows[-1][1]) + 1, 12), np.int8)
    valid = np.zeros(len(scores), bool)
    for idx, (record, frame, lo, hi) in enumerate(rows):
        assert int(record) == pubs[idx][1] == idx
        frame = int(frame)
        valid[frame] = True
        scores[frame] = np.frombuffer(int(lo, 16).to_bytes(8, 'little') +
                                      int(hi, 16).to_bytes(4, 'little'), np.int8)
    published = np.array([t for t, _ in pubs])
    following = notices[np.searchsorted(notices, published)]
    return (scores, valid), published, following, notices


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--holdout', type=Path)
    p.add_argument('--rtl-log', type=Path)
    p.add_argument('--gcc', default='gcc')
    a = p.parse_args()
    exe = ROOT / 'build/kws_command_replay.exe'
    subprocess.run([a.gcc, '-std=c99', '-O2', '-Wall', '-Wextra', '-Werror',
                    '-DKWS_MODEL_VQ03', '-Isw/include', 'tests/firmware/kws_command_replay.c',
                    'sw/kws_stream_host.c', 'sw/kws_soc_driver.c', '-o', str(exe)],
                   cwd=ROOT, check=True)
    report = {}
    if a.holdout:
        with np.load(a.holdout) as z:
            scores, valid = z['scores'], z['valid']
            cases = [(s[:n], v[:n]) for s, v, n in zip(scores, valid, z['lengths'])]
        report['holdout'], _ = verify(cases, exe)
    if a.rtl_log:
        case, pubs, notified, notices = rtl_trace(a.rtl_log)
        sizes = np.unique(notified, return_counts=True)[1].tolist()
        report['rtl'], events = verify([case], exe, [sizes])
        fixture = a.rtl_log.parent / 'fixture'
        meta = json.loads((fixture / 'quiet_pcm_manifest.json').read_text())
        frames = np.flatnonzero(case[1])
        ref_frames = [int(x, 16) for x in (fixture / 'quiet_pcm_windows.mem').read_text().split()]
        reference = bytes(int(x, 16) for x in (fixture / 'quiet_pcm_logits.mem').read_text().split())
        if list(frames) != ref_frames or case[0][frames].tobytes() != reference:
            raise ValueError('result ring differs from the independent software fixture')
        wake = meta['first_wake_frame']
        report['score_comparison'] = dict(records=len(frames), scores=len(reference), wake_frame=wake,
            wake_to_end_scores=int((frames >= wake).sum() * 12), wake_logits=case[0][wake].tolist(), mismatches=0)
        waits = notified - pubs
        frames = np.flatnonzero(case[1])
        report['rtl'].update(notifications=len(notices), batch_sizes=np.unique(
            notified, return_counts=True)[1].tolist(), wait_cycles=dict(
            min=int(waits.min()), median=float(np.median(waits)),
            p95=float(np.percentile(waits, 95)), max=int(waits.max())),
            events_with_wait_cycles=[(j, k, int(waits[np.where(frames == j)[0][0]]))
                                     for _, j, k in events])
    a.out.write_text(json.dumps(report, indent=2) + '\n')
    print(report)


if __name__ == '__main__':
    main()
