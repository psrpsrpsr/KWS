"""Manifest-only GSC-v1 rebuild. Never copy into or edit the legacy dataset."""
import hashlib
import json
from pathlib import Path
import re

import numpy as np
import soundfile as sf

WORDS = ('bed bird cat dog down eight five four go happy house left marvin nine no off on one right seven sheila six stop three tree two up wow yes zero').split()
LABELS = {'_silence_': 0, '_unknown_': 1, 'down': 2, 'go': 3, 'left': 4,
          'no': 5, 'off': 6, 'on': 7, 'right': 8, 'stop': 9, 'up': 10, 'yes': 11}
SPLITS = ('train', 'valid', 'test')

def digest(data):
    return hashlib.sha256(data).hexdigest()

def file_sha(path):
    return digest(Path(path).read_bytes())

def canonical_pcm(path):
    info = sf.info(path)
    if info.samplerate != 16000 or info.channels != 1 or info.subtype != 'PCM_16':
        raise ValueError(f'not mono PCM16/16k: {path}')
    x, _ = sf.read(path, dtype='int16')
    return x.astype('<i2', copy=False)

def one_second(x):
    y = np.zeros(16000, dtype='<i2')
    y[:min(len(x), 16000)] = x[:16000]
    return y

def scale_q15(x, gain):
    v = x.astype(np.int64) * gain
    a = np.abs(v); q = a >> 15; r = a & 32767
    q += ((r > 16384) | ((r == 16384) & ((q & 1) != 0))).astype(np.int64)
    return np.clip(np.where(v < 0, -q, q), -32768, 32767).astype('<i2')

def read_list(path):
    entries = Path(path).read_text(encoding='utf-8').splitlines()
    if len(entries) != len(set(entries)):
        raise ValueError('duplicate official list entries')
    for entry in entries:
        parts = entry.split('/')
        if len(parts) != 2 or parts[0] not in WORDS or not re.fullmatch(r'[0-9a-f]+_nohash_[0-9]+\.wav', parts[1]):
            raise ValueError(f'unsafe/unknown split entry: {entry}')
    return set(entries)

def isolate(records):
    """Quarantine conflicts, never relocate official evaluation data to train."""
    speakers = {}; hashes = {}
    for r in records:
        speakers.setdefault(r['speaker'], set()).add(r['split'])
        hashes.setdefault(r['pcm_sha256'], []).append(r)
    bad_speakers = {s for s, folds in speakers.items() if len(folds) > 1}
    bad_hashes = {h for h, rows in hashes.items() if len({r['split'] for r in rows}) > 1
                  or len({r['word'] for r in rows}) > 1}
    kept = []; quarantine = []; seen = set()
    for r in sorted(records, key=lambda r: r['relative_path']):
        reason = ('speaker_cross_split' if r['speaker'] in bad_speakers else
                  'pcm_cross_split_or_word' if r['pcm_sha256'] in bad_hashes else
                  'duplicate_pcm_within_split' if r['pcm_sha256'] in seen else None)
        if reason:
            quarantine.append({**r, 'reason': reason})
        else:
            kept.append(r); seen.add(r['pcm_sha256'])
    return kept, quarantine

def verify_rows(rows):
    """Global PCM/speaker/noise-source isolation, including unknown/silence."""
    seen_pcm = set(); speech_speakers = {}; noise_sources = {}
    counts = {s: {str(v): 0 for v in LABELS.values()} for s in SPLITS}
    for r in rows:
        if r['split'] not in SPLITS or type(r['label']) is not int or r['label'] not in LABELS.values():
            raise ValueError('invalid split/label')
        if r['kind'] not in ('speech', 'noise_crop'):
            raise ValueError('unknown record kind')
        if (r['kind'] == 'speech' and (r['word'] not in WORDS or r['label'] != LABELS.get(r['word'], 1))
                or r['kind'] == 'noise_crop' and r['label'] != 0):
            raise ValueError('word/kind/label mismatch')
        if r['pcm_sha256'] in seen_pcm:
            raise ValueError('duplicate effective PCM')
        seen_pcm.add(r['pcm_sha256'])
        counts[r['split']][str(r['label'])] += 1
        key = 'speaker' if r['kind'] == 'speech' else 'source_sha256'
        groups = speech_speakers if r['kind'] == 'speech' else noise_sources
        prior = groups.setdefault(r[key], r['split'])
        if prior != r['split']:
            raise ValueError(f'{key} crossed split')
    return counts

def load_record(row, *, verify_source=True):
    if verify_source and file_sha(row['path']) != row['source_sha256']:
        raise ValueError('source hash drift')
    pcm = canonical_pcm(row['path'])
    if row['kind'] == 'speech':
        pcm = one_second(pcm)
    elif row['kind'] == 'noise_crop':
        begin = row['offset_samples']
        if type(begin) is not int or begin < 0 or begin + 16000 > len(pcm):
            raise ValueError('noise crop outside source')
        if type(row['gain_q15']) is not int or not 328 <= row['gain_q15'] <= 3277:
            raise ValueError('noise gain outside manifest policy')
        pcm = scale_q15(pcm[begin:begin+16000], row['gain_q15'])
    else:
        raise ValueError('unknown record kind')
    if digest(pcm.tobytes()) != row['pcm_sha256']:
        raise ValueError('PCM hash drift')
    return pcm

def build(root, output, progress=print):
    root = Path(root).resolve(); output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=False)
    valid = read_list(root/'validation_list.txt'); test = read_list(root/'testing_list.txt')
    if valid & test:
        raise ValueError('official lists intersect')
    paths = sorted(p for word in WORDS for p in (root/word).glob('*.wav'))
    actual = {p.relative_to(root).as_posix() for p in paths}
    if (valid | test) - actual:
        raise ValueError('official split entries missing from source')
    records = []
    for i, p in enumerate(paths):
        relative = p.relative_to(root).as_posix(); word = p.parent.name
        if not re.fullmatch(r'[0-9a-f]+_nohash_[0-9]+\.wav', p.name):
            raise ValueError('unknown speaker filename')
        source_bytes = p.read_bytes(); pcm = canonical_pcm(p)
        # Metadata source hash and effective 1-sec PCM are separately recorded.
        if digest(source_bytes) != file_sha(p):
            raise ValueError('source changed during scan')
        records.append({'kind': 'speech', 'path': str(p), 'relative_path': relative,
            'word': word, 'label': LABELS.get(word, 1), 'speaker': p.name.split('_nohash_')[0],
            'split': 'valid' if relative in valid else 'test' if relative in test else 'train',
            'source_samples': len(pcm), 'source_sha256': digest(source_bytes),
            'pcm_sha256': digest(one_second(pcm).tobytes())})
        if i % 5000 == 0: progress(f'scanned {i}/{len(paths)}')
    cleaned, quarantine = isolate(records)
    selected = []; budgets = {}
    for split in SPLITS:
        keywords = [r for r in cleaned if r['split'] == split and r['label'] >= 2]
        budget = (len(keywords) + 9)//10; budgets[split] = budget
        unknown = sorted((r for r in cleaned if r['split'] == split and r['label'] == 1),
                         key=lambda r: digest(('unknown-v1:'+r['relative_path']).encode()))
        if len(unknown) < budget: raise ValueError('insufficient unknown data')
        selected.extend(keywords + unknown[:budget])
    noise_paths = sorted((root/'_background_noise_').glob('*.wav'), key=lambda p:p.name)
    if len(noise_paths) != 6: raise ValueError('v1 noise policy requires six source recordings')
    noise = []
    for i, p in enumerate(noise_paths):
        noise.append({'path': str(p), 'sha256': file_sha(p), 'split': SPLITS[i//2]})
    if len({n['sha256'] for n in noise}) != 6: raise ValueError('duplicate noise sources')
    seen = {r['pcm_sha256'] for r in selected}
    for split in SPLITS:
        sources = [(n, canonical_pcm(n['path'])) for n in noise if n['split'] == split]
        made = 0
        for attempt in range(budgets[split]*20):
            n, pcm = sources[attempt % len(sources)]
            if len(pcm) < 16000: raise ValueError('noise source too short')
            draw = int(digest(f'silence-v1:{split}:{attempt}'.encode()),16)
            offset = draw % (len(pcm)-16000+1)
            gain = 328 + ((draw >> 32) % 2950) # approx 0.01..0.10, fixed per manifest
            q = scale_q15(pcm[offset:offset+16000],gain); h = digest(q.tobytes())
            if h in seen: continue
            seen.add(h); made += 1
            selected.append({'kind':'noise_crop','path':n['path'],'source_sha256':n['sha256'],
                'split':split,'label':0,'offset_samples':offset,'gain_q15':gain,'pcm_sha256':h})
            if made == budgets[split]: break
        if made != budgets[split]: raise ValueError('insufficient unique silence crops')
    counts = verify_rows(selected)
    if any(count == 0 for per in counts.values() for count in per.values()):
        raise ValueError('missing class in split')
    manifest = {'format':'kws_clean_manifest_v1','status':'candidate_for_fresh_training',
        'source_root':str(root),'labels':LABELS,
        'official_lists':{name:file_sha(root/name) for name in ('validation_list.txt','testing_list.txt')},
        'policy':{'speech':'official v1 lists; quarantine speaker/content conflict; within-fold dedup',
            'unknown':'stable SHA rank, ceil(keyword_count/10)',
            'silence':'noise source-file disjoint, deterministic PCM16 crop and Q15 gain 328..3277',
            'augmentation':'TRAIN noise sources only; no augmentation in valid/test',
            'benchmark':'custom source-disjoint 12-class variant; not old 3081-sample score'},
        'noise_sources':noise,'counts':counts,'samples':selected}
    def write(name, value):
        p = output/name
        p.write_text(json.dumps(value,ensure_ascii=False,sort_keys=True,indent=2)+'\n',encoding='utf-8')
        return file_sha(p)
    scan_sha = write('source_inventory.json',records)
    quarantine_sha = write('quarantine.json',quarantine)
    manifest_sha = write('manifest.json',manifest)
    report = {'passed':True,'source_files':len(records),'quarantined':len(quarantine),
        'selected':len(selected),'counts':counts,'manifest_sha256':manifest_sha,
        'source_inventory_sha256':scan_sha,'quarantine_sha256':quarantine_sha,
        'numeric_pcm_policy':'mono PCM16, 16 kHz, zero pad/crop to 16000 samples',
        'trained_model_approved':False,'teacher_policy':'legacy weights disallowed without clean provenance'}
    write('report.json',report)
    return report

class ManifestDataset:
    """Manifest-aware adapter. Existing directory-enumerating loaders must not be used."""
    def __init__(self, path, split, expected_sha256):
        if file_sha(path) != expected_sha256: raise ValueError('manifest hash mismatch')
        m = json.loads(Path(path).read_text(encoding='utf-8'))
        if m['format'] != 'kws_clean_manifest_v1' or split not in SPLITS: raise ValueError('bad manifest/split')
        if m['labels'] != LABELS: raise ValueError('class mapping mismatch')
        counts = verify_rows(m['samples'])
        if counts != m['counts'] or any(v == 0 for per in counts.values() for v in per.values()):
            raise ValueError('manifest count/coverage mismatch')
        self.rows = [r for r in m['samples'] if r['split'] == split]
        self.noise_sources = [n for n in m['noise_sources'] if n['split'] == split]
    def __len__(self): return len(self.rows)
    def __getitem__(self, index):
        import torch
        r = self.rows[index]
        return torch.from_numpy(load_record(r).copy()).to(torch.float32).unsqueeze(0)/32768.0, r['label']
