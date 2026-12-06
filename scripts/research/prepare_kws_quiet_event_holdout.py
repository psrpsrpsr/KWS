"""Build a new speaker-disjoint command-event holdout and replay three frozen models.

Run the 'data' stage first. The 'scores' stage only writes signed per-frame
scores. Neither step uses a product decoder or tunes any parameters.
"""
import argparse
from collections import Counter, defaultdict, deque
from pathlib import Path
import sys
import wave

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research import prepare_kws_quiet_r5_data as r5
from scripts.research import evaluate_kws_quiet_r3 as frames
from scripts.research.check_kws_quiet_r3_wake import check as packed_check
from scripts.research.evaluate_kws_quiet_r5 import paths
from scripts.research.prepare_kws_quiet_r3_data import data, frame_labels
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator

BUILD = ROOT / 'build'
OUTPUT = BUILD / 'kws_quiet_event_fresh_20261129'
ARCHIVE = BUILD / 'speech_commands_v0.02_r5.tar.gz'
R5DATA = BUILD / 'kws_quiet_r5_data_20261124'
R5EVAL = BUILD / 'kws_quiet_r5_eval_20261124'
R5TRAIN = BUILD / 'kws_quiet_r5_training_20261124'
CACHE = BUILD / 'kws_r5_gsc_v002'
SEED = '20261129-first-committed-command-new-speakers-v1'
NAMES = ('vq01', 'paired_s97_240', 'unpaired_s97_240')
NOISE = 'seeded_lowpass_white_20261129.wav'


def source_ids(row):
    return {row['sha256'], row['pcm_sha256'], row['padded_pcm_sha256']}


def plan_holdout():
    old_speakers, forbidden, old_inventory = r5.old_sources()
    source = r5.inventory(ARCHIVE, CACHE, old_speakers, forbidden)
    speaker_block = old_speakers.copy()
    paths_block = set()
    historical = {}
    for split in ('train', 'dev', 'holdout'):
        path = R5DATA / f'{split}_manifest.json'
        historical[split] = data.file_sha(path)
        for case in data.json_file(path)['cases']:
            for side in ('a', 'b'):
                if side + '_speaker' in case:
                    speaker_block.add(case[side + '_speaker'])
                    paths_block.add(case[side + '_source'])
                    forbidden.update((case[side + '_source_sha256'], case[side + '_pcm_sha256']))
    lookup = {row['relative_path']: row for row in source['rows']}
    for source_path in paths_block:
        forbidden.update(source_ids(lookup[source_path]))
    rows = sorted((r for r in source['rows'] if 'speaker_id' in r and
                   r['speaker_id'] not in speaker_block and r['relative_path'] not in paths_block and
                   source_ids(r).isdisjoint(forbidden)), key=lambda r: data.hashed_order(SEED, r['relative_path']))
    queues = defaultdict(deque)
    used = set()
    unique_rows = []
    for row in rows:
        ids = source_ids(row)
        if ids.isdisjoint(used):
            unique_rows.append(row)
            queues[row['source_word']].append(row)
            used.update(ids)
    b_sources = []
    for word in r5.WORDS:
        count = 17 if word in ('on', 'off') else 12
        b_sources.extend(queues[word].popleft() for _ in range(count))
    b_sources.sort(key=lambda row: data.hashed_order(SEED + '-case', row['relative_path']))
    a_words = deque(word for word in r5.WORDS if word not in ('on', 'off'))
    oov = deque(r5.OOV)

    def take_next(words):
        for _ in range(len(words)):
            word = words[0]
            words.rotate(-1)
            if queues[word]:
                return queues[word].popleft()
        raise ValueError('Fresh source rotation exhausted')

    case_plan = []
    for i, b in enumerate(b_sources):
        a = take_next(a_words if i % 4 == 0 else oov)
        case_plan.append(('keywords', a, b))
    for _ in range(100):
        case_plan.append(('unknown', take_next(oov), take_next(oov)))
    case_plan.extend([('background_only', None, None)] * 12)
    plan = [('holdout', f'event-fresh-{kind}-{i:04d}', kind, a, b, r5.GAPS[(i+i//10) % len(r5.GAPS)],
             r5.SNRS[(i+i//7) % len(r5.SNRS)]) for i, (kind, a, b) in enumerate(case_plan)]
    selected = [r for _, _, _, a, b, _, _ in plan for r in (a, b) if r is not None]
    identities = set()
    for row in selected:
        ids = source_ids(row)
        assert row['speaker_id'] not in speaker_block and row['relative_path'] not in paths_block
        assert ids.isdisjoint(forbidden | identities)
        identities.update(ids)
    selection = [dict(id=key, kind=kind, gap_s=gap, snr_db=snr,
                      a=None if a is None else a['relative_path'], b=None if b is None else b['relative_path'])
                 for _, key, kind, a, b, gap, snr in plan]
    receipt = dict(seed=SEED, v001_inventory_sha256=old_inventory, r5_fold_manifests_sha256=historical,
                   gsc_v002_archive_sha256=r5.ARCHIVE_HASH, r5_filtered_inventory_sha256=data.file_sha(CACHE/'inventory.json'),
                   speakers_blocked=len(speaker_block), available_speakers=len({r['speaker_id'] for r in unique_rows}),
                   available_distinct_sources=len(unique_rows), available_by_word=dict(Counter(r['source_word'] for r in unique_rows)),
                   selected_speakers=len({r['speaker_id'] for r in selected}), selected_distinct_speech_sources=len(selected),
                   previously_seen_speakers=0, previously_seen_source_paths=0, previously_seen_pcm_or_wav_hashes=0,
                   reused_sources=0, b_targets=dict(Counter(r['source_word'] for r in b_sources)),
                   case_types=dict(Counter(c[0] for c in case_plan)), cases=selection)
    return plan, lookup, forbidden, receipt


def seeded_noise(folder):
    """A new stationary interferer. No recording of historical acoustic scenes is reused."""
    path = folder / '_background_noise_' / NOISE
    path.parent.mkdir(parents=True, exist_ok=True)
    white = np.random.default_rng(20261129).integers(-6400, 6401, size=480007, dtype=np.int32)
    signal = np.convolve(white, np.ones(8, dtype=np.int32), mode='valid') // 8
    pcm = signal.astype('<i2').tobytes()
    with wave.open(str(path), 'wb') as writer:
        writer.setparams((1, 2, 16000, 0, 'NONE', 'not compressed'))
        writer.writeframes(pcm)
    return dict(relative_path='_background_noise_/' + NOISE, sha256=data.file_sha(path), pcm_sha256=data.digest(pcm))


def prepare(output):
    plan, lookup, forbidden, receipt = plan_holdout()
    output.mkdir(parents=True, exist_ok=True)
    data.dump(output/'selection.json', receipt)
    names = {r['relative_path'] for _, _, _, a, b, _, _ in plan for r in (a, b) if r}
    print('Locked source plan:', receipt['case_types'], receipt['selected_speakers'], flush=True)
    source_folder = output/'sources'
    r5.materialize(ARCHIVE, source_folder, names)
    noise_record = seeded_noise(source_folder)
    lookup[noise_record['relative_path']] = noise_record
    kwargs = argparse.Namespace(output=output/'data', seed=SEED, index=data.INDEX, clean=data.CLEAN, r1=data.R1, r2=data.R2)
    info = dict(selection_sha256=data.file_sha(output/'selection.json'), source_archive_url=r5.URL,
                source_license='Speech Commands v0.02, CC BY 4.0, Pete Warden and contributors',
                source_archive_sha256=r5.ARCHIVE_HASH, background=noise_record,
                limitations=['New speakers and source recordings relative to the full v0.01 inventory and all R5 folds.',
                             'Speech Commands English read words, separated by constructed gaps, not room or device recordings.',
                             'The only added background is deterministic filtered white noise. Crops share one synthetic source.',
                             'Energy support estimates word boundaries; +24/+36 dB digital SNR and silence are not SPL.'])
    data.write_dataset(kwargs, source_folder, lookup, forbidden, set(), plan, {'holdout':receipt['case_types']},
                       {'holdout':(NOISE,)}, r5.GAPS, r5.SNRS, protocol_updates=info,
                       annotate_activity=True, label_frames=frame_labels)
    fold, manifest, fold_sha = frames.read_fold(output/'data', 'holdout')
    example_indices = {next(i for i,r in enumerate(manifest) if r['kind']==k) for k in receipt['case_types']}
    with np.load(output/'data/holdout.npz', allow_pickle=False) as stored:
        pcms, labels = stored['pcm'], stored['labels']
        for i, (r, s) in enumerate(zip(manifest, receipt['cases'], strict=True)):
            assert r['id'] == s['id'] and r.get('a_source') == s['a'] and r.get('b_source') == s['b']
            sig = pcms[i, :r['pcm_samples']]
            n = r['frames']
            assert data.digest(sig.astype('<i2').tobytes()) == r['pcm_sha256']
            assert np.array_equal(labels[i,:n], frame_labels(fold['times'][:n], r))
            if i in example_indices:
                assert np.array_equal(data.extract(sig)['features'], fold['features'][i,:,:n])
    data.dump(output/'provenance.json', dict(status='PASS', selection_sha256=info['selection_sha256'],
              fold_sha256=fold_sha, fold_manifest_sha256=data.file_sha(output/'data/holdout_manifest.json'),
              source_builder_sha256=data.file_sha(Path(__file__)), all_session_pcm_labels_checked=len(manifest),
              independent_fe_replays=len(example_indices), synthetic_background=noise_record,
              **{k:v for k,v in receipt.items() if k not in ('cases',)}))


def score(output, name):
    torch.set_num_threads(1)
    folder = output/'scores'
    folder.mkdir(exist_ok=True)
    fold, rows, fold_sha = frames.read_fold(output/'data', 'holdout')
    paths_by_model = paths(R5TRAIN)
    previous = data.json_file(R5EVAL/'blind'/name/'report.json')['models'][name]['identity']
    model = CandidateSilenceEvaluator(paths_by_model[name], expected_image_sha256=previous['binding']['image_sha256'])
    if frames.model_identity(model, paths_by_model[name]) != previous:
        raise ValueError(f'Changed frozen model or template: {name}')
    lengths, times = fold['lengths'], fold['times']
    logits = np.zeros((len(rows),12,len(times)), np.int8)
    valid = np.zeros((len(rows),len(times)), bool)
    template = np.asarray(model.template['fe_quiet_feature'], np.int8)
    case_index = []
    for i,n in enumerate(lengths):
        x = fold['features'][i,:,:n]
        mask = frames.fixed_mask(x.sum(0, dtype=np.int16), frames.ON_SUM, frames.OFF_SUM)
        case = dict(id=rows[i]['id'])
        if rows[i]['b_label'] >= 2:
            wake = frames.b_wake_index(rows[i], times[:n], mask)
            if wake is not None:
                case['wake'] = dict(wake_frame=int(wake))
        case_index.append(case)
        result = model.evaluate(x, mask, strategy='template', template_feature=template)
        if result['logits'].dtype != np.int8 or not np.array_equal(mask, result['active']):
            raise ValueError('Invalid model/gate result')
        logits[i,:,:n], valid[i,:n] = result['logits'], result['valid']
        if (i+1)%50==0:
            print(name, i+1, '/', len(rows), flush=True)
    save = folder/(name+'.npz')
    np.savez_compressed(save, logits=logits, valid=valid, lengths=lengths, times=times)
    data.dump(folder/(name+'.json'), case_index)
    digest = data.file_sha(save)
    data.dump(folder/(name+'_receipt.json'), dict(identity=previous, scores_sha256=digest, fold_sha256=fold_sha,
              valid_sha256=data.digest(valid.tobytes()), body_shape=list(logits.shape)))


def verify_scores(output):
    data_dir, folder = output/'data', output/'scores'
    previous_grid = None
    results = {}
    for name in NAMES:
        record = data.json_file(folder/(name+'_receipt.json'))
        score_path = folder/(name+'.npz')
        assert record['scores_sha256'] == data.file_sha(score_path)
        with np.load(score_path, allow_pickle=False) as observed:
            grid = [observed[k] for k in ('valid','times','lengths')]
            logits = observed['logits']
            assert logits.dtype == np.int8 and grid[0].dtype==bool and np.all(np.diff(grid[1])>0)
            assert logits.shape==(len(grid[2]),12,len(grid[1]))
            if previous_grid is not None:
                assert all(np.array_equal(a,b) for a,b in zip(grid, previous_grid, strict=True))
            previous_grid = grid
        results[name] = record
    manifest = data.json_file(data_dir/'holdout_manifest.json')
    assert previous_grid[2].tolist() == [r['frames'] for r in manifest['cases']]
    fold_sha = data.file_sha(data_dir/'holdout.npz')
    assert all(r['fold_sha256']==fold_sha for r in results.values())
    data.dump(folder/'report.json', dict(status='PASS', split='holdout', gate=frames.GATE, models=results,
              fold_sha256=fold_sha, fold_manifest_sha256=data.file_sha(data_dir/'holdout_manifest.json'),
              script_sha256=data.file_sha(Path(__file__)), protocol_sha256=data.file_sha(data_dir/'protocol.json'),
              selection_sha256=data.file_sha(output/'selection.json'), valid_time_length_grid_equal=True))
    models = {k:paths(R5TRAIN)[k] for k in NAMES}
    data.dump(folder/'packed_check.json', packed_check(data_dir, folder, models))


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('stage', choices=('data','scores','verify'))
    p.add_argument('--output', type=Path, default=OUTPUT)
    p.add_argument('--model', choices=NAMES)
    args = p.parse_args()
    if args.stage=='data':
        prepare(args.output)
    elif args.stage=='scores':
        if args.model:
            score(args.output, args.model)
        else:
            for model_name in NAMES:
                score(args.output, model_name)
            verify_scores(args.output)
    else:
        verify_scores(args.output)
