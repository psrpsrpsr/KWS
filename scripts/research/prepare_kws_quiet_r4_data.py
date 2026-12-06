"""Build and audit independent recordings for the R4 onset experiment."""
import argparse
from collections import Counter, defaultdict, deque
from pathlib import Path
import sys
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.prepare_kws_quiet_r3_data import data, frame_labels, NOISE
from tools.kws_clean_dataset import LABELS

SEED = 'quiet-r4-independent-onsets-20261124'
COUNTS = {'train': (18, 100, 24), 'dev': (7, 54, 12), 'holdout': (13, 72, 20)}
GAPS = (.85, 1.15, 1.55, 2.05, 2.7)
SNRS = (None, 36., 24., None, 18.)
PREVIOUS = [data.DEFAULT_OUT/'manifest.json', ROOT/'build/kws_quiet_r2_fresh_holdout_20261123/manifest.json',
            ROOT/'build/kws_quiet_r3_data_v2_20261124/manifest.json']
WORDS = [k for k, i in sorted(LABELS.items(), key=lambda pair: pair[1]) if i>=2]
CONFUSIONS = [('right', 'left'), ('off', 'on'), ('on', 'off'), ('down', 'go'), ('off', 'up')]


def identities():
    indexes, inventory, _, forbidden, blocked_noise = data.validated_indexes(data.INDEX, data.CLEAN, data.R1, data.R2)
    old = set()
    speakers = set()
    for r in data.json_file(data.R1)['speech']:
        old.add(r['relative_path'])
        speakers.add(r['speaker'])
    for manifest in [data.R2, *PREVIOUS]:
        for r in data.json_file(manifest)['cases']:
            for side in ('a','b'):
                if side+'_source' in r:
                    old.add(r[side+'_source'])
                    speakers.add(r[side+'_speaker'])
                    forbidden.update((r[side+'_pcm_sha256'],r[side+'_source_sha256']))
    anchor = data.INDEX/'calibration.json'
    assert data.file_sha(anchor) == data.json_file(data.INDEX/'manifest.json')['files'][anchor.name]['sha256']
    for r in data.json_file(anchor)['samples']:
        if r['kind']=='speech':
            old.add(r['relative_path'])
            speakers.add(r['speaker_id'])
    for name,r in inventory.items():
        if r['kind']=='speech' and r['split']=='official_test':
            old.add(name)
            speakers.add(r['speaker_id'])
    padded = {r['relative_path']:r['pcm_sha256'] for r in data.json_file(data.CLEAN)['samples'] if r['kind']=='speech'}
    for name in old:
        forbidden.update((inventory[name]['pcm_sha256'], inventory[name]['sha256']))
        if name in padded:
            forbidden.add(padded[name])
    pool = [dict(r, source_word=r['word'], label_index=LABELS.get(r['word'],1),
                 raw_pcm_sha256=r['pcm_sha256'], padded_pcm_sha256=padded.get(name))
            for name,r in inventory.items() if r['kind']=='speech' and r['split']=='train'
            and r['speaker_id'] not in speakers and name not in old and
            {r['sha256'],r['pcm_sha256'],padded.get(name)}.isdisjoint(forbidden)]
    return inventory, pool, forbidden, blocked_noise, Path(indexes['train']['data_root'])


def pairs(split):
    per_word, n_oov, n_bg = COUNTS[split]
    speech = [(None if (group+i)%3 else WORDS[(1+i+group%9)%10], word)
              for group in range(per_word) for i,word in enumerate(WORDS)]
    if split=='train':
        speech.extend(CONFUSIONS*3)
    return [('keywords',a,b) for a,b in speech]+[('unknown',None,None)]*n_oov+[('background_only',None,None)]*n_bg


def plan_sources(pool, root, forbidden):
    # Pick first speaker split with enough source files for the pre-specified design.
    # This uses counts only, with no model scores or acoustic outcomes.
    speaker_ids = {r['speaker_id'] for r in pool}
    for attempt in range(256):
        order = sorted(speaker_ids,key=lambda s:data.hashed_order(f'{SEED}:{attempt}',s))
        cut = (len(order)*50//100,len(order)*69//100)
        groups = dict(zip(COUNTS,[set(order[:cut[0]]),set(order[cut[0]:cut[1]]),set(order[cut[1]:])]))
        enough = True
        for split,ids in groups.items():
            avail = Counter(r['source_word'] for r in pool if r['speaker_id'] in ids)
            needed = Counter(w for _,a,b in pairs(split) for w in (a,b) if w)
            enough &= all(avail[w]>=n+1 for w,n in needed.items())
        if enough:
            break
    else:
        raise ValueError('Insufficient disjoint speech inventory for design')
    seen, dropped, plan = set(forbidden), [], []
    for split,ids in groups.items():
        queues = defaultdict(deque)
        for r in sorted((r for r in pool if r['speaker_id'] in ids),key=lambda r:data.hashed_order(SEED,r['relative_path'])):
            queues[r['source_word']].append(r)
        oov_words = deque(sorted(set(queues)-set(WORDS)))
        def take(word):
            for _ in range(1 if word else len(oov_words)):
                if word:
                    choice = word
                else:
                    choice = oov_words[0]
                    oov_words.rotate(-1)
                while queues[choice]:
                    row = queues[choice].popleft()
                    clip = data.clip_second(data.checked_pcm(root,row))
                    hashes = {row['sha256'],row['pcm_sha256'],data.digest(clip.astype('<i2').tobytes())}
                    if not seen.isdisjoint(hashes):
                        continue
                    try:
                        data.activity(clip)
                    except ValueError as exc:
                        if str(exc) != 'Speech source has no energy-support frames':
                            raise
                        dropped.append(row['relative_path'])
                        continue
                    seen.update(hashes)
                    return row
            raise ValueError(f'Insufficient {word or "OOV"} for {split}')
        for i,(kind,a,b) in enumerate(pairs(split)):
            aid, bid = (take(a),take(b)) if kind!='background_only' else (None,None)
            case = f'r4-{split}-{kind}-{i:04d}'
            plan.append((split,case,kind,aid,bid,GAPS[(i+i//10)%len(GAPS)],SNRS[(i+i//10*2)%len(SNRS)]))
    return plan, dropped, attempt


def run(out):
    inventory,pool,forbidden,blocked_noise,root = identities()
    plan,dropped,attempt = plan_sources(pool,root,forbidden)
    args = argparse.Namespace(output=out,seed=SEED,index=data.INDEX,clean=data.CLEAN,r1=data.R1,r2=data.R2)
    info = dict(generator_sha256=data.file_sha(Path(__file__)), frame_labels_source_sha256=data.file_sha(ROOT/'scripts/research/prepare_kws_quiet_r3_data.py'),
                excluded_manifest_sha256={p.parent.name:data.file_sha(p) for p in PREVIOUS+[data.INDEX/'calibration.json']},
                prior_data='Exclude speaker IDs/raw, padded and file hashes from R1/R2/R3 quiet history, calibration and official test. Use full GSC train inventory, including auxiliary words outside the subsampled finite train index.',
                dropped_sources=dropped,speaker_split_seed_attempt=attempt, train_extra_confusion_pairs=CONFUSIONS*3,
                supervision='R3 frame labels and clean energy support for both word onsets. Dev and blind have equal target B frequency. Training adds 15 independent targeted pairs.',
                limitations=['Independent for quiet tuning. Deployed GSC pretraining may have used these sources.',
                             'GSC noise recordings reused historically with fresh crops. R4 train/dev/test use disjoint noise recordings within R4.',
                             'Energy support approximates acoustic boundaries. Constructed streams are not device recordings.'])
    data.write_dataset(args,root,inventory,forbidden,blocked_noise,plan,COUNTS,NOISE,GAPS,SNRS,protocol_updates=info,annotate_activity=True,label_frames=frame_labels)


def audit(out):
    _,pool,_,_,_ = identities()
    permitted = {r['relative_path']:r for r in pool}
    old_pcm = {r['pcm_sha256'] for m in PREVIOUS for r in data.json_file(m)['cases']}
    manifest = data.json_file(out/'manifest.json')
    assert manifest['protocol_sha256']==data.file_sha(out/'protocol.json')
    report = {}
    seen, speaker_groups, noise_groups = set(),set(),set()
    for split in COUNTS:
        rows = manifest['split_cases'][split]
        fold = data.json_file(out/f'{split}_manifest.json')
        assert fold['cases']==rows and data.file_sha(out/f'{split}.npz')==fold['archive']['sha256']==manifest['archives'][split]['sha256']
        speakers, noises, speech, words = set(),set(),set(),Counter()
        n_overlap = 0
        sample = {next(i for i,r in enumerate(rows) if r['kind']==kind) for kind in ('keywords','unknown','background_only')}
        with np.load(out/f'{split}.npz',allow_pickle=False) as arrays:
            pcm, lengths, times, feats, labels = [arrays[n] for n in ('pcm','lengths','times','features','labels')]
            for i,r in enumerate(rows):
                wave = pcm[i,:r['pcm_samples']]
                assert r['pcm_sha256']==data.digest(wave.astype('<i2').tobytes())
                if r['pcm_sha256'] in old_pcm:
                    assert not np.any(wave) and r['kind']=='background_only'
                    n_overlap+=1
                assert np.array_equal(labels[i,:lengths[i]],frame_labels(times[:lengths[i]],r))
                if i in sample:
                    assert np.array_equal(data.extract(wave)['features'],feats[i,:,:lengths[i]])
                if r['background_source_sha256']:
                    noises.add(r['background_source_sha256'])
                for side in ('a','b'):
                    if side+'_source' in r:
                        source=permitted[r[side+'_source']]
                        assert source['sha256']==r[side+'_source_sha256'] and source['speaker_id']==r[side+'_speaker']
                        identities_used={source['sha256'],source['pcm_sha256'],r[side+'_pcm_sha256']}
                        assert identities_used.isdisjoint(seen|speech)
                        speech.update(identities_used)
                        speakers.add(source['speaker_id'])
                        if r[side+'_label']==1:
                            words[source['word']]+=1
        assert speakers.isdisjoint(speaker_groups) and noises.isdisjoint(noise_groups)
        seen.update(speech); speaker_groups.update(speakers); noise_groups.update(noises)
        report[split]=dict(sessions=len(rows),speakers=len(speakers),oov_words=dict(words),
                           conditions=dict(Counter(r['kind'] for r in rows)),identical_historical_zero_backgrounds=n_overlap,
                           sha256=fold['archive']['sha256'],pcm_checked=len(rows),fe_full_replays=len(sample))
    data.dump(out/'verification.json',dict(status='PASS',manifest_sha256=data.file_sha(out/'manifest.json'),split=report))


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',type=Path,default=ROOT/'build/kws_quiet_r4_data_20261124')
    parser.add_argument('--audit-only',action='store_true')
    args=parser.parse_args()
    if not args.audit_only:
        run(args.output)
    audit(args.output)
