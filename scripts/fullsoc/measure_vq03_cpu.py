"""Measure latencies from time-aligned I2S, NPU, CPU and mailbox timestamps (ps)."""
import argparse
from bisect import bisect_left
import hashlib
import json
from pathlib import Path
import re


def read_trace(text):
    trace = {}
    for kind, fields in re.findall(r'^# SEG (\w+) ([\d ]+)\s*$', text, re.M):
        trace.setdefault(kind, []).append(tuple(map(int, fields.split())))
    return trace


def analyze(folder, reference):
    report = json.loads((folder / 'report.json').read_text())
    raw = (folder / 'run.log').read_bytes()
    if not report['passed'] or hashlib.sha256(raw).hexdigest() != report['artifact_sha256']['run.log']:
        raise ValueError('a completed hash-matched simulation log is required')
    text = raw.decode(errors='replace')
    trace = read_trace(text)
    events = reference['events']
    if [(n, label, frame) for n, label, frame, _ in trace['CMD']] != [
            (i, e['label'], e['frame']) for i, e in enumerate(events, 1)]:
        raise ValueError('CPU command stream differs from Python')
    pubs = dict(trace['PUB'])
    if [i for i, _ in trace['PUB']][:len(reference['windows'])] != list(range(len(reference['windows']))):
        raise ValueError('missing result publication')
    samples = dict(trace['SAMPLE'])
    edges = {key: [v for v, in trace[key]] for key in ('NOTIFY', 'IRQ', 'ACK', 'AWAKE')}

    def following(kind, start, end):
        x = edges[kind]
        idx = bisect_left(x, start)
        if idx == len(x) or x[idx] > end:
            raise ValueError(f'no {kind} edge between {start} and {end}')
        return x[idx]

    results = []
    for event, (_, _, frame, reported) in zip(events, trace['CMD']):
        published = pubs[event['record']]
        notify = following('NOTIFY', published, reported)
        irq = following('IRQ', notify, reported)
        awake = following('AWAKE', irq, reported)
        ack = following('ACK', awake, reported)
        word_end = samples[event['energy_end_samples']]
        crop_end = samples[event['excerpt_end_samples']]
        stamps = dict(energy_end=word_end, excerpt_end=crop_end, published=published,
                      notify=notify, irq=irq, awake=awake, ack=ack, reported=reported)
        durations = dict(word_end_to_confirming_score=published - word_end,
                         batch=irq - published, cpu_wake=awake - irq, firmware=reported - awake)
        if sum(durations.values()) != reported - word_end:
            raise AssertionError('timing decomposition')
        results.append(dict(word=event['word'], frame=frame, timestamps_ps=stamps,
            components_ms={k: v/1e9 for k,v in durations.items()},
            word_end_to_cpu_ms=(reported-word_end)/1e9,
            excerpt_end_to_cpu_ms=(reported-crop_end)/1e9,
            awake_to_irq_ack_us=(ack-awake)/1e6))
    return dict(events=results, log_sha256=hashlib.sha256(raw).hexdigest(),
                firmware_srec_sha256=report['execution_input_sha256']['firmware.srec'],
                compile_identity=report['compile_identity']['fingerprint'],
                acceptance=report['acceptance'])


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('run', type=Path)
    p.add_argument('--reference', type=Path, required=True)
    p.add_argument('--out', type=Path, required=True)
    a = p.parse_args()
    result = analyze(a.run, json.loads(a.reference.read_text()))
    a.out.write_text(json.dumps(result, indent=2) + '\n')
