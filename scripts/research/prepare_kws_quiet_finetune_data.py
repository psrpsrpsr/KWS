"""Build a speaker-disjoint PCM/FE stream set for the H51 training pilot."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from scripts.research.kws_silence_fair_data import activity, clip_second, make
from scripts.research.kws_silence_fe import extract
from tools.kws_clean_dataset import canonical_pcm
from tools.kws_silence_fair import make_masks, relative_threshold

RATE = 16000
HOLD = 51
INDEX = ROOT / 'build/kws_causal_fe_v1/data_index'
CLEAN = ROOT / 'build/kws-clean-data-20260924-173015/manifest.json'
R1 = ROOT / 'build/silence_gate_r1_20261111/data/selection_r1/manifest.json'
R2 = ROOT / 'build/silence_gate_fair_r2_20261116/data_r2/manifest.json'
DEFAULT_OUT = ROOT / 'build/kws_quiet_finetune_data_rapid_20261122'
COUNTS = {'train': (10, 12, 8), 'dev': (4, 4, 4), 'holdout': (8, 8, 8)}
NOISE = {
    'train': ('exercise_bike.wav', 'pink_noise.wav'),
    'dev': ('dude_miaowing.wav',),
    'holdout': ('doing_the_dishes.wav',),
}
GAPS = (0.52, 0.75, 1.00, 1.65)
SNRS = (None, 20., 10., 5.)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def file_sha(path):
    return digest(path.read_bytes())


def json_file(path):
    return json.loads(path.read_text(encoding='utf-8'))


def dump(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False)+'\n', encoding='utf-8')


def hashed_order(seed, value):
    return digest(f'{seed}:{value}'.encode())


def validated_indexes(index, clean, r1_path, r2_path):
    inventory_path = index / 'inventory.jsonl'
    paths = {name: index / f'{name}.json' for name in ('train', 'validation', 'official_test')}
    frozen = json_file(index / 'manifest.json')['files']
    for path in (*paths.values(), inventory_path):
        if file_sha(path) != frozen[path.name]['sha256']:
            raise ValueError(f'Index identity drift: {path}')
    indexes = {name: json_file(path) for name, path in paths.items()}
    with inventory_path.open(encoding='utf-8') as stream:
        inventory = {row['relative_path']: row for line in stream if (row := json.loads(line))}
    old_clean = {row['relative_path']: row for row in json_file(clean)['samples'] if row['kind']=='speech'}
    r1, r2 = json_file(r1_path), json_file(r2_path)
    blocked_paths = {row['relative_path'] for row in r1['speech']}
    blocked_speakers = {row['speaker'] for row in r1['speech']}
    blocked_pcm = {row['pcm_sha256'] for row in r1['speech']}
    blocked_source = {row['source_sha256'] for row in r1['speech']}
    for row in r2['cases']:
        for side in ('a', 'b'):
            blocked_paths.add(row[f'{side}_source'])
            blocked_speakers.add(row[f'{side}_speaker'])
            blocked_pcm.add(row[f'{side}_pcm_sha256'])
            blocked_source.add(row[f'{side}_source_sha256'])
    # The official split is consulted only through already-frozen identity metadata.
    for row in inventory.values():
        if row['kind']=='speech' and row['split']=='official_test':
            relative = row['relative_path']
            blocked_paths.add(relative)
            blocked_speakers.add(row['speaker_id'])
            blocked_pcm.add(row['pcm_sha256'])
            blocked_source.add(row['sha256'])
            if relative in old_clean:
                blocked_pcm.add(old_clean[relative]['pcm_sha256'])

    allowed = {}
    for split in ('train', 'validation'):
        rows = []
        for row in indexes[split]['samples']:
            if row['kind']!='speech':
                continue
            relative = row['relative_path']
            source = inventory[relative]
            if source['sha256']!=row['sha256'] or source['speaker_id']!=row['speaker_id']:
                raise ValueError(f'Index/inventory mismatch: {relative}')
            clean_row = old_clean.get(relative)
            pad_sha = clean_row['pcm_sha256'] if clean_row else None
            if (relative not in blocked_paths and row['speaker_id'] not in blocked_speakers
                    and row['sha256'] not in blocked_source and source['pcm_sha256'] not in blocked_pcm
                    and pad_sha not in blocked_pcm):
                rows.append(dict(row, raw_pcm_sha256=source['pcm_sha256'], padded_pcm_sha256=pad_sha))
        allowed[split] = rows
    return indexes, inventory, allowed, blocked_pcm, set(n['sha256'] for n in r1['noise'] if n['split']=='test')


def select(allowed, counts, seed):
    training_speakers = {row['speaker_id'] for row in allowed['train']}
    validation_speakers = {row['speaker_id'] for row in allowed['validation']} - training_speakers
    ranked = sorted(validation_speakers, key=lambda s: hashed_order(f'{seed}:validation', s))
    dev_speakers = set(ranked[:len(ranked)//2])
    pool = {
        'train': allowed['train'],
        'dev': [r for r in allowed['validation'] if r['speaker_id'] in dev_speakers],
        'holdout': [r for r in allowed['validation'] if r['speaker_id'] in validation_speakers - dev_speakers],
    }
    selections = {}
    used_hashes = set()
    for split, (per_class, negatives, noise_only) in counts.items():
        by_class = {}
        for label in range(1,12):
            limit = negatives if label==1 else per_class
            ranked = sorted((r for r in pool[split] if r['label_index']==label),
                            key=lambda r: hashed_order(f'{seed}:{split}', r['relative_path']))
            selected = []
            used_speakers = set()
            for row in ranked:
                identity = {row['sha256'], row['raw_pcm_sha256'], row['padded_pcm_sha256']} - {None}
                if row['speaker_id'] in used_speakers or used_hashes & identity:
                    continue
                selected.append(row)
                used_speakers.add(row['speaker_id'])
                used_hashes.update(identity)
                if len(selected)==limit:
                    break
            if len(selected)!=limit:
                raise ValueError(f'{split} label {label} needs {limit} distinct speakers, got {len(selected)}')
            by_class[label] = selected
        selections[split] = by_class, noise_only
    return selections


def checked_pcm(root, row):
    path = root / row['relative_path']
    if file_sha(path)!=row['sha256']:
        raise ValueError(f'WAV source drift: {path}')
    pcm = canonical_pcm(path)
    if digest(pcm.tobytes())!=row['raw_pcm_sha256']:
        raise ValueError(f'PCM source drift: {path}')
    return pcm


def labels_for(fe_times, case):
    # Only clear classification bands are supervised. The final transient
    # after a word and the first 450 ms of new speech are left to teacher loss.
    labels = np.zeros(len(fe_times), np.int8)
    if case['kind']=='background_only':
        return labels
    for side in ('a', 'b'):
        start, end = case[f'{side}_start_seconds'], case[f'{side}_end_seconds']
        labels[(fe_times>=start)&(fe_times<end+.60)] = -100
        labels[(fe_times>=start+.45)&(fe_times<end+.18)] = case[f'{side}_label']
    return labels


def make_plan(selection):
    plan = []
    for split, (words, noise_count) in selection.items():
        per_class = len(words[2])
        for i in range(per_class):
            for label in range(2,12):
                j = i*10 + label-2
                # Each keyword recording supplies B once. A comes from an unrelated label.
                a_label = 2+(label-2+1+i%9)%10
                a = words[a_label][(i+label)%per_class]
                b = words[label][i]
                gap = GAPS[(i+(label-2)//2)%len(GAPS)]
                snr = SNRS[(2*i+label-2)%len(SNRS)]
                plan.append((split, f'{split}-kw-{j:04d}', 'keywords', a, b, gap, snr))
        for i, b in enumerate(words[1]):
            a = words[1][(i+1)%len(words[1])]
            plan.append((split, f'{split}-unk-{i:04d}', 'unknown', a, b, GAPS[i%len(GAPS)], SNRS[i%len(SNRS)]))
        for i in range(noise_count):
            plan.append((split, f'{split}-bg-{i:04d}', 'background_only', None, None, 0., None))
    return plan


def run(args):
    indexes, inventory, eligible, blocked_pcm, blocked_noise = validated_indexes(args.index, args.clean, args.r1, args.r2)
    root = (args.data_root or Path(indexes['train']['data_root'])).resolve()
    selection = select(eligible, COUNTS, args.seed)
    plan = make_plan(selection)
    write_dataset(args, root, inventory, blocked_pcm, blocked_noise, plan, COUNTS, NOISE, GAPS, SNRS)


def write_dataset(args, root, inventory, blocked_pcm, blocked_noise, plan, counts, noise, gaps, snrs,
                  *, protocol_updates=None, annotate_activity=False, label_frames=labels_for,
                  post_clip_seconds=.75):
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=False)
    tool_paths = [Path(__file__), ROOT/'scripts/research/kws_silence_fair_data.py',
                  ROOT/'scripts/research/kws_silence_fe.py', ROOT/'tools/kws_silence_fair.py']
    protocol = dict(format='kws_quiet_finetune_data_v1', seed=args.seed, hold=HOLD, retained_low_frames=50,
        data_root=str(root), planned_counts=counts, gaps_seconds=gaps, digital_active_snr_db=snrs,
        noise_sources=noise, source_tool_sha256={str(p.relative_to(ROOT)):file_sha(p) for p in tool_paths},
        source_index_sha256={name:file_sha(p) for name,p in [('fixed_fe_index',args.index/'manifest.json'),('clean',args.clean),('r1',args.r1),('r2',args.r2)]},
        supervision='-100 ignore; 0 silence/background; 1 unknown; 2..11 keywords. Target word band starts 450 ms after its source clip start and ends 180 ms after its clip end. Margin areas are ignored up to 600 ms after clip end.',
        timings='times are wall seconds at which PCM support makes an FE frame available. a/b clip timestamps are real PCM time, not frame-center time.',
        oracle='R2 oracle clip intervals; only diagnostic gating uses labels.',
        actual='R2 initial 217-frame A8 q99 with -119.4 floor and 1.0 hysteresis; assumes 2.4 s startup background.',
        limitations=['Historical VB31 learned on related GSC. These sessions are new and speaker-isolated for this fine-tune. An independently recorded product holdout is still needed.',
                     'GSC background clips are reused within a split; each recording is exclusive to one pilot split. The holdout dish recording is the frozen background diagnostic test source and does not enter training/dev.',
                     'Source WAVs from original official test and R1/R2 are excluded by existing source/PCM/speaker metadata; the fine-tuning processes do not access old test PCM.',
                     'Activity RMS is in PCM counts, not SPL. Negatives are a small coverage check, not a FAR certification.'])
    protocol.update(protocol_updates or {})
    dump(out/'protocol.json', protocol)
    split_cases = {}
    archives = {}
    noise_seen = set()
    pcm_seen = set()
    t0 = time.monotonic()
    for split in counts:
        records, samples = [], []
        backgrounds = []
        for filename in noise[split]:
            relative = f'_background_noise_/{filename}'
            inv = inventory[relative]
            if inv['sha256'] in noise_seen or (split!='holdout' and inv['sha256'] in blocked_noise):
                raise ValueError(f'Background leakage: {relative}')
            noise_seen.add(inv['sha256'])
            row = dict(inv, raw_pcm_sha256=inv['pcm_sha256'])
            backgrounds.append((row, checked_pcm(root, row)))
        speech_cache = {}
        for _, case_id, kind, a, b, gap, snr in (p for p in plan if p[0]==split):
            index = len(records)
            noise_row, background = backgrounds[index%len(backgrounds)]
            crop_seed = int(hashed_order(args.seed, case_id)[:8], 16)
            if kind=='background_only':
                length = int(5.2*RATE)+160*index+160*200*list(counts).index(split)
                offset = crop_seed % (len(background)-length+1)
                crop = background[offset:offset+length].astype(np.float64)
                noise_rms = (0., 24., 48., 96.)[index%4]
                scale = noise_rms / max(1., float(np.sqrt(np.mean(crop**2))))
                wave = np.clip(np.rint(crop*scale), -32768, 32767).astype(np.int16)
                # Empty oracle windows prevent an artificial wake on background-only input.
                meta = dict(a_start_seconds=10., a_end_seconds=10., b_start_seconds=10., b_end_seconds=10.,
                            noise_offset_samples=offset, noise_scale=scale)
                actual_noise_row = noise_row if scale else None
            else:
                for row in (a,b):
                    key = row['relative_path']
                    if key not in speech_cache:
                        clip = clip_second(checked_pcm(root, row))
                        padded = digest(clip.astype('<i2',copy=False).tobytes())
                        if padded in blocked_pcm or (row['padded_pcm_sha256'] and padded!=row['padded_pcm_sha256']):
                            raise ValueError(f'Padded PCM leak or drift: {key}')
                        speech_cache[key] = clip, activity(clip), padded
                pa, aa, _ = speech_cache[a['relative_path']]
                pb, ab, _ = speech_cache[b['relative_path']]
                # Normalize at realistic digital RMS with deterministic level variation.
                target = (512., 1024., 1536.)[(index//3)%3]
                wave, meta = make(pa, pb, aa, ab, background, crop_seed,
                                  ('zero' if snr is None else 'noisy', gap, snr), target)
                # Retain 600 ms of post-B supervision and 150 ms extra for event evaluation.
                wave = wave[:int(round((meta['b_end_seconds']+post_clip_seconds)*RATE))]
                actual_noise_row = noise_row if snr is not None else None
            case = dict(id=case_id, group_id=case_id, split=split, kind=kind,
                        a_label=a['label_index'] if a else 0, b_label=b['label_index'] if b else 0,
                        gap_seconds=gap, target_snr_db=snr,
                        background_source=actual_noise_row['relative_path'] if actual_noise_row else None,
                        background_source_sha256=actual_noise_row['sha256'] if actual_noise_row else None)
            case.update(meta)
            for side, row in (('a', a), ('b', b)):
                if row:
                    case.update({f'{side}_source': row['relative_path'], f'{side}_speaker': row['speaker_id'],
                                 f'{side}_source_sha256': row['sha256'],
                                 f'{side}_pcm_sha256': speech_cache[row['relative_path']][2]})
                    if annotate_activity:
                        support = np.flatnonzero(speech_cache[row['relative_path']][1]['support'])
                        start = case[f'{side}_start_seconds']
                        case[f'{side}_active_start_seconds'] = start + int(support[0]) / 100
                        case[f'{side}_active_end_seconds'] = start + (int(support[-1]) + 1) / 100
            fe = extract(wave)
            times = fe['available_sample']/RATE
            scores = fe['scores']['a8_mean']
            masks = make_masks(case,times,scores,HOLD)
            labels = label_frames(times,case)
            case.update(frames=len(times), pcm_samples=len(wave), pcm_sha256=fe['input_pcm_sha256'],
                        fe_threshold_on=relative_threshold(scores), fe_manifest_sha256=fe['fe_manifest_sha256'],
                        oracle_sleep_frames=int((~masks['oracle_clip']).sum()), fe_sleep_frames=int((~masks['fe_relative']).sum()))
            if case['pcm_sha256'] in pcm_seen:
                raise ValueError(f'Duplicate effective session: {case_id}')
            pcm_seen.add(case['pcm_sha256'])
            records.append(case)
            samples.append((fe['features'], times, labels, masks, wave))
            if len(records)%20==0:
                print(split,len(records),'sessions',f'{time.monotonic()-t0:.1f}s',flush=True)
        longest = max(len(s[1]) for s in samples)
        sample_count = len(samples)
        lengths = np.array([len(s[1]) for s in samples], np.int32)
        times = max(samples,key=lambda s:len(s[1]))[1]
        features = np.full((sample_count,40,longest),-127,np.int8)
        labels = np.full((sample_count,longest),-100,np.int8)
        masks_oracle = np.zeros((sample_count,longest),bool)
        masks_fe = np.zeros_like(masks_oracle)
        pcm = np.zeros((sample_count,max(len(s[4]) for s in samples)),np.int16)
        for i,(codes, seconds, targets, masks, signal) in enumerate(samples):
            length = lengths[i]
            if not np.array_equal(times[:length],seconds):
                raise ValueError('Fixed FE timestamps differ across sessions')
            features[i,:,:length],labels[i,:length] = codes,targets
            masks_oracle[i,:length],masks_fe[i,:length] = masks['oracle_clip'],masks['fe_relative']
            pcm[i,:len(signal)] = signal
        path = out/(split+'.npz')
        np.savez_compressed(path,features=features,times=times,labels=labels,oracle_mask=masks_oracle,
                            fe_mask=masks_fe,lengths=lengths,pcm=pcm,pcm_lengths=np.array([len(s[4]) for s in samples],np.int32))
        archives[split] = dict(file=path.name, sha256=file_sha(path), features_shape=list(features.shape),
                               sessions_with_fe_sleep=sum(r['fe_sleep_frames']>0 for r in records),
                               noisy_keyword_sessions_with_fe_sleep=sum(r['kind']=='keywords' and r['background_source'] and r['fe_sleep_frames']>0 for r in records if r['background_source']))
        split_cases[split] = records
        dump(out/f'{split}_manifest.json', {'cases':records, 'archive':archives[split]})
    for key in ('speaker','source_sha256','pcm_sha256'):
        sets = {split:{r[f'{side}_{key}'] for r in records for side in ('a','b') if f'{side}_{key}' in r}
                for split,records in split_cases.items()}
        for a in sets:
            for b in sets:
                if a!=b and sets[a]&sets[b]:
                    raise ValueError(f'{key} leakage across {a}/{b}')
    manifest = dict(format='kws_quiet_finetune_data_v1', status='PASS', split_cases=split_cases, archives=archives,
                    protocol_sha256=file_sha(out/'protocol.json'), data_shapes='features[N,40,T], labels/masks[N,T], times[T], lengths[N], pcm[N,S], pcm_lengths[N]',
                    cases=[r for records in split_cases.values() for r in records],
                    checks=dict(speaker_cross_split=0, speech_source_sha256_cross_split=0, speech_padded_pcm_sha256_cross_split=0, noise_source_sha256_cross_split=0),
                    elapsed_seconds=time.monotonic()-t0)
    dump(out/'manifest.json',manifest)
    print(json.dumps(archives,indent=2),flush=True)


if __name__=='__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--index',type=Path,default=INDEX)
    cli.add_argument('--clean',type=Path,default=CLEAN)
    cli.add_argument('--r1',type=Path,default=R1)
    cli.add_argument('--r2',type=Path,default=R2)
    cli.add_argument('--data-root',type=Path)
    cli.add_argument('--output',type=Path,default=DEFAULT_OUT)
    cli.add_argument('--seed',default='vb31-quiet-template-20261122-pilot0')
    run(cli.parse_args())
