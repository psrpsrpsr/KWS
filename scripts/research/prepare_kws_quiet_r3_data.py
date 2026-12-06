"""Construct R3 continuous streams for independent frame-level evaluation."""
from __future__ import annotations

import argparse
from collections import defaultdict, deque
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research import prepare_kws_quiet_finetune_data as data


SEED = 'quiet-r3-raw-frames-20261124'
# Per keyword B, all-OOV sessions, pure background sessions, respectively.
COUNTS = {'train': (24, 108, 24), 'dev': (8, 42, 12), 'holdout': (16, 84, 24)}
NOISE = {'train': ('pink_noise.wav', 'exercise_bike.wav'),
         'dev': ('dude_miaowing.wav',), 'holdout': ('doing_the_dishes.wav',)}
GAPS = (.45, .9, 1.4, 2.1, 2.8)
SNRS = (None, 36., 24., None, 18.)


def frame_labels(times, row):
    labels = data.labels_for(times, row)
    for side in ('a', 'b'):
        if row[f'{side}_label'] != 1:
            continue
        start, end = row[f'{side}_start_seconds'], row[f'{side}_end_seconds']
        active = row[f'{side}_active_start_seconds']
        stop = row[f'{side}_active_end_seconds']
        labels[(times >= start) & (times < end + .60)] = -100
        # An energy-support proxy gives unknown a supervised center inside the utterance.
        core = active + min(.18, (stop - active) / 2)
        labels[(times >= core) & (times < stop)] = 1
    return labels


def make_plan(pool, seed, root):
    speakers = sorted({r['speaker_id'] for r in pool}, key=lambda s: data.hashed_order(seed, s))
    count = len(speakers)
    groups = np.split(np.asarray(speakers), [count * 53 // 100, count * 70 // 100])
    occupied = set()
    dropped = []
    plan = []
    for (split, (per_label, negatives, nbackground)), group in zip(COUNTS.items(), groups, strict=True):
        allowed = set(group)
        queues = defaultdict(deque)
        for row in sorted((r for r in pool if r['speaker_id'] in allowed),
                          key=lambda r: data.hashed_order(seed, r['relative_path'])):
            queues[row['source_word']].append(row)
        keywords = {r['label_index']:r['source_word'] for r in pool if r['label_index'] >= 2}
        oov = sorted(set(queues) - set(keywords.values()))
        counter = 0

        def take(word):
            while queues[word]:
                row = queues[word].popleft()
                identity = {row['sha256'], row['raw_pcm_sha256'], row['padded_pcm_sha256']} - {None}
                if identity.isdisjoint(occupied):
                    clip = data.clip_second(data.checked_pcm(root, row))
                    try:
                        data.activity(clip)
                    except ValueError as exc:
                        if str(exc) != 'Speech source has no energy-support frames':
                            raise
                        dropped.append(row['relative_path'])
                        continue
                    occupied.update(identity)
                    return row
            raise ValueError(f'{split}: insufficient independent {word} sources')

        def unknown():
            nonlocal counter
            for _ in oov:
                word = oov[counter % len(oov)]
                counter += 1
                if queues[word]:
                    return take(word)
            raise ValueError(f'{split}: insufficient OOV sources')

        for i in range(per_label * 10):
            repeat, cls = divmod(i, 10)
            b = take(keywords[2 + cls])
            a = unknown() if (repeat + cls) % 3 == 0 else take(keywords[2 + (cls + 1 + repeat % 9) % 10])
            gap = GAPS[(repeat + cls) % len(GAPS)]
            snr = SNRS[(2 * repeat + cls) % len(SNRS)]
            plan.append((split, f'r3-{split}-kw-{i:04d}', 'keywords', a, b, gap, snr))
        for i in range(negatives):
            plan.append((split, f'r3-{split}-oov-{i:04d}', 'unknown', unknown(), unknown(),
                         GAPS[i % len(GAPS)], SNRS[(i // len(GAPS) + i) % len(SNRS)]))
        for i in range(nbackground):
            plan.append((split, f'r3-{split}-bg-{i:04d}', 'background_only', None, None, 0., None))
    return plan, dropped


def run(args):
    indexes, inventory, allowed, blocked_pcm, blocked_noise = data.validated_indexes(
        args.index, args.clean, args.r1, args.r2)
    previous = [data.DEFAULT_OUT/'manifest.json', ROOT/'build/kws_quiet_r2_fresh_holdout_20261123/manifest.json']
    speakers, paths, hashes = set(), set(), set()
    for manifest in previous:
        for row in data.json_file(manifest)['cases']:
            blocked_pcm.add(row['pcm_sha256'])
            for side in ('a', 'b'):
                if f'{side}_source' in row:
                    source = row[f'{side}_source']
                    speakers.add(row[f'{side}_speaker'])
                    paths.add(source)
                    hashes.add(row[f'{side}_source_sha256'])
                    blocked_pcm.update((row[f'{side}_pcm_sha256'], inventory[source]['pcm_sha256']))
    anchor = args.index / 'calibration.json'
    if data.file_sha(anchor) != data.json_file(args.index/'manifest.json')['files']['calibration.json']['sha256']:
        raise ValueError('Calibration anchor index drift')
    for row in data.json_file(anchor)['samples']:
        if row['kind'] == 'speech':
            source = row['relative_path']
            speakers.add(row['speaker_id'])
            paths.add(source)
            hashes.add(row['sha256'])
            blocked_pcm.add(inventory[source]['pcm_sha256'])
    blocked_pcm.update(row['pcm_sha256'] for row in data.json_file(args.clean)['samples']
                       if row.get('relative_path') in paths)
    pool = [r for r in allowed['train'] if r['speaker_id'] not in speakers and r['relative_path'] not in paths
            and r['sha256'] not in hashes and {r['raw_pcm_sha256'], r['padded_pcm_sha256']}.isdisjoint(blocked_pcm)]
    root = Path(indexes['train']['data_root'])
    plan, dropped = make_plan(pool, args.seed, root)
    info = dict(r3_generator_sha256=data.file_sha(Path(__file__)),
                dropped_sources_with_no_energy_support=dropped,
                excluded_manifest_sha256={p.parent.name:data.file_sha(p) for p in previous + [anchor]},
                selection='Speaker hash split then distinct source and waveform identity per occurrence, independent of model scores. All three partitions draw from original GSC train speech.',
                mixed='kind keywords always has target B. Some A words have a_label=1. Inspect individual side labels.',
                supervision='Keyword bands preserve original positive supervision. OOV core begins 180 ms after clean energy onset (or midpoint if shorter than 360 ms) and ends at final energy support. Surrounding ambiguity -100. Entire OOV-only sessions are safe for weak reject supervision.',
                limitations=['Blind speech is isolated from R3, prior quiet experiments, finite calibration anchors and official test, but comes from the original GSC training partition and may have been used to train the deployed model.',
                             'GSC background recordings have historical exposure. Each original noise recording is confined to one R3 partition; crops within it are correlated. Paired sessions are constructed rather than natural conversation.',
                             'Clip and energy-support boundaries approximate speech timing; they are not phonetic annotations. Digital active SNR is not calibrated sound pressure.'])
    data.write_dataset(args, root, inventory, blocked_pcm, blocked_noise,
                       plan, COUNTS, NOISE, GAPS, SNRS, protocol_updates=info,
                       annotate_activity=True, label_frames=frame_labels)


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--output', type=Path, default=ROOT/'build/kws_quiet_r3_data_v2_20261124')
    cli.add_argument('--seed', default=SEED)
    cli.set_defaults(clean=data.CLEAN, r1=data.R1, r2=data.R2, index=data.INDEX)
    run(cli.parse_args())
