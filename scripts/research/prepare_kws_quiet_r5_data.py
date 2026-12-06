"""Construct R5 train/development/blind streams from speakers new to GSC v0.02."""
import argparse
from collections import Counter, defaultdict, deque
import hashlib
import io
import json
from pathlib import Path
import re
import sys
import tarfile
import wave

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.prepare_kws_quiet_r3_data import data, frame_labels, NOISE
from scripts.research.evaluate_kws_quiet_r2 import b_wake_index, fixed_mask
from tools.kws_clean_dataset import LABELS

ARCHIVE_HASH = 'af14739ee7dc311471de98f5f9d2c9191b18aedfe957f4a6ff791c709868ff58'
URL = 'https://storage.googleapis.com/download.tensorflow.org/data/speech_commands_v0.02.tar.gz'
SEED = 'r5-v002-independent-20261124'
WORDS = tuple(w for w, label in sorted(LABELS.items(),key=lambda x:x[1]) if label>=2)
OOV = ('bed','bird','cat','dog','eight','five','four','happy','house','marvin','nine','one',
       'seven','sheila','six','three','tree','two','wow','zero')
# Number of target B recordings per ordinary word, per on/off, OOV pairs, pure background.
COUNTS = {'train': (48,250,140,24), 'dev': (12,42,70,12), 'holdout': (80,80,125,24)}
GAPS = (1.05,1.35,1.75,2.15,2.55)
SNRS = (None,36.,24.,None,None)
SPEECH = re.compile(r'([a-z]+)/([0-9a-f]+)_nohash_[0-9]+\.wav')
BG = {f'_background_noise_/{n}' for names in NOISE.values() for n in names}


def sha_file(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f,'sha256').hexdigest()


def old_sources():
    old_path = data.INDEX/'inventory.jsonl'
    old_hash = data.json_file(data.INDEX/'manifest.json')['files'][old_path.name]['sha256']
    if sha_file(old_path)!=old_hash:
        raise ValueError('Historical v0.01 inventory mismatch')
    speakers, hashes = set(),set()
    with old_path.open(encoding='utf-8') as f:
        for line in f:
            row=json.loads(line)
            if row['kind']=='speech':
                speakers.add(row['speaker_id'])
                hashes.update((row['sha256'],row['pcm_sha256']))
    for row in data.json_file(data.CLEAN)['samples']:
        if row['kind']=='speech':
            hashes.add(row['pcm_sha256'])
    for name in ('kws_quiet_finetune_data_rapid_20261122','kws_quiet_r2_fresh_holdout_20261123',
                 'kws_quiet_r3_data_v2_20261124','kws_quiet_r4_data_20261124'):
        for row in data.json_file(ROOT/'build'/name/'manifest.json')['cases']:
            for side in ('a','b'):
                if side+'_speaker' in row:
                    speakers.add(row[side+'_speaker'])
                    hashes.add(row[side+'_pcm_sha256'])
                    hashes.add(row[side+'_source_sha256'])
    return speakers, hashes, old_hash


def safe_name(member):
    return member.name.removeprefix('./') if member.isfile() else ''


def inventory(archive, cache, old_speakers, forbidden):
    receipt=cache/'inventory.json'
    fingerprint=data.digest(('\n'.join(sorted(old_speakers | forbidden))+'\n'+sha_file(Path(__file__))).encode())
    if sha_file(archive)!=ARCHIVE_HASH:
        raise ValueError('Expected the original GSC v0.02 archive SHA-256')
    if receipt.exists():
        saved=data.json_file(receipt)
        if saved.get('fingerprint')==fingerprint:
            return saved
    cache.mkdir(exist_ok=True,parents=True)
    rows, rejected, reserved = [], Counter(), set()
    with tarfile.open(archive,'r|gz') as tar:
        for member in tar:
            name = safe_name(member)
            if name in ('testing_list.txt','validation_list.txt'):
                reserved.update(line.strip().split('/')[-1].split('_nohash_')[0]
                                for line in tar.extractfile(member).read().decode().splitlines() if line.strip())
                continue
            match = SPEECH.fullmatch(name)
            background = name in BG
            if not background and (not match or match[1] not in (*WORDS,*OOV) or match[2] in old_speakers):
                continue
            raw=tar.extractfile(member).read()
            with wave.open(io.BytesIO(raw),'rb') as reader:
                if (reader.getframerate(),reader.getsampwidth(),reader.getnchannels())!=(16000,2,1):
                    raise ValueError(f'Unsupported WAV {name}')
                pcm=reader.readframes(reader.getnframes())
            wave_hash,pcm_hash = data.digest(raw),data.digest(pcm)
            r = dict(relative_path=name,sha256=wave_hash,pcm_sha256=pcm_hash,
                     raw_pcm_sha256=pcm_hash)
            if not background:
                clip=data.clip_second(np.frombuffer(pcm,dtype='<i2'))
                padded=data.digest(clip.tobytes())
                if not {padded,pcm_hash,wave_hash}.isdisjoint(forbidden):
                    rejected['historical_hash']+=1
                    continue
                try:
                    data.activity(clip)
                except ValueError as exc:
                    if 'no energy-support frames' not in str(exc):
                        raise
                    rejected['empty']+=1
                    continue
                r.update(speaker_id=match[2],source_word=match[1],label_index=LABELS.get(match[1],1),
                         padded_pcm_sha256=padded)
            rows.append(r)
    result=dict(rows=rows,reserved_speakers=sorted(reserved),rejected=dict(rejected),fingerprint=fingerprint)
    data.dump(receipt,result)
    return result


def design(split):
    ordinary,onoff,negatives,backgrounds=COUNTS[split]
    bs=[word for word in WORDS for _ in range(onoff if word in ('on','off') else ordinary)]
    order = np.random.default_rng(511+list(COUNTS).index(split)).permutation(len(bs))
    plans=[]
    for i,j in enumerate(order):
        b=bs[j]
        # Some vocabulary-to-vocabulary transitions; OOV-to-target in the other sessions.
        a=WORDS[(WORDS.index(b)+1+i%9)%10] if i%4==0 else None
        plans.append(('keywords',a,b))
    return plans+[('unknown',None,None)]*negatives+[('background_only',None,None)]*backgrounds


def choose(source, forbidden):
    rows = [r for r in source['rows'] if 'speaker_id' in r]
    reserved=set(source['reserved_speakers'])
    ids={r['speaker_id'] for r in rows}
    plans = {k:design(k) for k in COUNTS}
    # Reserve all official v0.02 validation/test speakers for evaluation. New speakers
    # from the official training partition can augment evaluation while remaining
    # speaker-disjoint from the fine-tune.
    for attempt in range(150):
        train_ids=sorted(ids-reserved,key=lambda s:data.hashed_order(f'{SEED}-{attempt}',s))
        groups={'train':set(train_ids[:round(.64*len(train_ids))])}
        other=sorted(ids-groups['train'],key=lambda s:data.hashed_order(f'{SEED}-eval-{attempt}',s))
        cut=round(.21*len(other))
        groups.update(dev=set(other[:cut]),holdout=set(other[cut:]))
        acceptable=True
        for k,plan in plans.items():
            counts=Counter(r['source_word'] for r in rows if r['speaker_id'] in groups[k])
            need=Counter(w for kind,a,b in plan for w in (a,b) if kind!='background_only')
            acceptable &= all(counts[w]>=q+2 for w,q in need.items() if w is not None)
            acceptable &= sum(counts[w] for w in OOV)>=need[None]+2
        if acceptable:
            break
    else:
        raise ValueError(f'Insufficient speech supply: {counts}; requested: {need}, split: {k}')
    selected, seen = [],set(forbidden)
    for k,plan in plans.items():
        queues=defaultdict(deque)
        for r in sorted((r for r in rows if r['speaker_id'] in groups[k]),
                        key=lambda r:data.hashed_order(SEED,r['relative_path'])):
            queues[r['source_word']].append(r)
        rotation=deque(OOV)
        def take(word):
            for _ in range(1 if word else len(rotation)):
                cur=word or rotation[0]
                if word is None:
                    rotation.rotate(-1)
                while queues[cur]:
                    r=queues[cur].popleft()
                    identity={r['sha256'],r['pcm_sha256'],r['padded_pcm_sha256']}
                    if identity.isdisjoint(seen):
                        seen.update(identity)
                        return r
            raise ValueError(f'No unique {word} remaining in {k}')
        for i,(kind,a,b) in enumerate(plan):
            aa,bb=(take(a),take(b)) if kind!='background_only' else (None,None)
            selected.append((k,f'r5-{k}-{kind}-{i:04d}',kind,aa,bb,
                             GAPS[(i+i//10)%len(GAPS)],SNRS[(i+i//7)%len(SNRS)]))
    return selected


def materialize(archive, folder, names):
    needs={n for n in names if not (folder/n).is_file()}
    if needs:
        with tarfile.open(archive,'r|gz') as tar:
            for m in tar:
                name=safe_name(m)
                if name not in needs:
                    continue
                dest=folder/name
                dest.parent.mkdir(parents=True,exist_ok=True)
                dest.write_bytes(tar.extractfile(m).read())
                needs.remove(name)
                if not needs:
                    break
    if needs:
        raise ValueError(f'Missing selected files: {sorted(needs)[:4]}')


def audit(out):
    old_sp,old_pcm,old_hash=old_sources()
    manifest=data.json_file(out/'manifest.json')
    seen_speakers,seen_source,seen_background=set(),set(),set()
    report={}
    for k in COUNTS:
        meta=data.json_file(out/f'{k}_manifest.json')
        rows=meta['cases']
        archive_hash=sha_file(out/f'{k}.npz')
        assert rows==manifest['split_cases'][k] and archive_hash==meta['archive']['sha256']==manifest['archives'][k]['sha256']
        speakers,background=set(),set()
        wakes,targets=Counter(),Counter()
        identities=set()
        replay={next(i for i,r in enumerate(rows) if r['kind']==kind) for kind in ('keywords','unknown','background_only')}
        with np.load(out/f'{k}.npz',allow_pickle=False) as f:
            features,times,lens,pcm,labels=(f[key] for key in ('features','times','lengths','pcm','labels'))
            for i,r in enumerate(rows):
                sig=pcm[i,:r['pcm_samples']]
                x=features[i,:,:lens[i]]
                t=times[:lens[i]]
                assert data.digest(sig.astype('<i2').tobytes())==r['pcm_sha256']
                assert np.array_equal(frame_labels(t,r),labels[i,:lens[i]])
                if i in replay:
                    assert np.array_equal(data.extract(sig)['features'],x)
                if r['background_source_sha256']:
                    background.add(r['background_source_sha256'])
                if r['kind']=='keywords':
                    word=r['b_source'].split('/')[0]
                    targets[word]+=1
                    if b_wake_index(r,t,fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240)) is not None:
                        wakes[word]+=1
                for side in ('a','b'):
                    if side+'_source' not in r:
                        continue
                    ids={r[side+'_source_sha256'],r[side+'_pcm_sha256']}
                    assert ids.isdisjoint(old_pcm) and ids.isdisjoint(identities) and ids.isdisjoint(seen_source)
                    identities.update(ids)
                    speakers.add(r[side+'_speaker'])
        assert speakers.isdisjoint(old_sp|seen_speakers) and background.isdisjoint(seen_background)
        assert k=='dev' or sum(wakes.values())>=500
        seen_speakers.update(speakers)
        seen_source.update(identities)
        seen_background.update(background)
        report[k]=dict(sessions=len(rows),speakers=len(speakers),target_b=dict(targets),
                       actual_b_wakes=dict(wakes),wake_count=sum(wakes.values()),
                       pcm_checked=len(rows),fe_replays=len(replay),archive_sha256=archive_hash,
                       distinct_b_recordings=sum(r['kind']=='keywords' for r in rows))
    data.dump(out/'verification.json',dict(status='PASS',v1_inventory_sha256=old_hash,
              v2_archive_sha256=ARCHIVE_HASH,manifest_sha256=sha_file(out/'manifest.json'),folds=report))
    print(report,flush=True)


def build(args):
    old_sp,forbidden,old_hash=old_sources()
    source=inventory(args.archive,args.cache,old_sp,forbidden)
    plan=choose(source,forbidden)
    lookup={r['relative_path']:r for r in source['rows']}
    names=BG | {r['relative_path'] for _,_,_,a,b,_,_ in plan for r in (a,b) if r}
    materialize(args.archive,args.cache/'wav',names)
    info=dict(r5_source_sha256=sha_file(Path(__file__)), v002_archive_url=URL,v002_archive_sha256=ARCHIVE_HASH,
              historical_v001_inventory_sha256=old_hash,
              reserved_v002_official_test_and_dev_excluded_from_training=True,
              speech_selection='Only new v0.02 speakers absent from v0.01 inventory. No reused speech recording in any role. Hash-based speaker partitions, independent of model and gate.',
              limitations=['GSC background recordings have historical exposure. R5 folds use disjoint original noise recordings.',
                           'Digital SNR and clean energy support approximate recording conditions; constructed sessions are not device recordings.'])
    input_args=argparse.Namespace(output=args.output,seed=SEED,index=data.INDEX,clean=data.CLEAN,r1=data.R1,r2=data.R2)
    data.write_dataset(input_args,args.cache/'wav',lookup,forbidden,set(),plan,COUNTS,NOISE,GAPS,SNRS,
                       protocol_updates=info,annotate_activity=True,label_frames=frame_labels)
    audit(args.output)


if __name__=='__main__':
    cli=argparse.ArgumentParser(description=__doc__)
    for option,default in [('archive','speech_commands_v0.02_r5.tar.gz'),('cache','kws_r5_gsc_v002'),
                           ('output','kws_quiet_r5_data_20261124')]:
        cli.add_argument('--'+option,type=Path,default=ROOT/'build'/default)
    cli.add_argument('--audit-only',action='store_true')
    options=cli.parse_args()
    audit(options.output) if options.audit_only else build(options)
