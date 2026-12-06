"""Audit R3 source isolation, archive integrity and PCM-to-integer-FE alignment."""
from __future__ import annotations

import argparse
from collections import Counter
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research import prepare_kws_quiet_r3_data as r3
from scripts.research.prepare_kws_quiet_r3_data import data


def audit(path):
    manifest = data.json_file(path / 'manifest.json')
    protocol = data.json_file(path / 'protocol.json')
    assert manifest['protocol_sha256'] == data.file_sha(path/'protocol.json')
    assert protocol['r3_generator_sha256'] == data.file_sha(Path(r3.__file__))
    for file, signature in protocol['source_tool_sha256'].items():
        assert data.file_sha(ROOT/file) == signature, file
    _, inventory, allowed, _, _ = data.validated_indexes(data.INDEX, data.CLEAN, data.R1, data.R2)
    permitted = {r['relative_path'] for r in allowed['train']}
    forbidden_speakers, forbidden_speech_hashes = set(), set()
    for file in (data.DEFAULT_OUT/'manifest.json', ROOT/'build/kws_quiet_r2_fresh_holdout_20261123/manifest.json'):
        for row in data.json_file(file)['cases']:
            for side in ('a', 'b'):
                if f'{side}_source' in row:
                    forbidden_speakers.add(row[f'{side}_speaker'])
                    forbidden_speech_hashes.update((row[f'{side}_source_sha256'],row[f'{side}_pcm_sha256']))
    for row in data.json_file(data.INDEX/'calibration.json')['samples']:
        if row['kind'] == 'speech':
            forbidden_speakers.add(row['speaker_id'])
            forbidden_speech_hashes.update((row['sha256'], inventory[row['relative_path']]['pcm_sha256']))
    seen_speakers, seen_recordings, seen_noise = set(), set(), set()
    report = {}
    for split in r3.COUNTS:
        receipt = data.json_file(path / f'{split}_manifest.json')
        archive = path / f'{split}.npz'
        assert receipt['cases'] == manifest['split_cases'][split]
        assert receipt['archive'] == manifest['archives'][split]
        assert data.file_sha(archive) == receipt['archive']['sha256']
        rows = receipt['cases']
        speakers, recordings, noise = set(), set(), set()
        sample_indices = {next(i for i,r in enumerate(rows) if r['kind'] == kind) for kind in ('keywords','unknown','background_only')}
        with np.load(archive, allow_pickle=False) as arrays:
            times, features, lengths, labels = [arrays[k] for k in ('times','features','lengths','labels')]
            pcm_all, sizes = arrays['pcm'], arrays['pcm_lengths']
            for i, row in enumerate(rows):
                wave = pcm_all[i,:int(sizes[i])]
                assert row['split'] == split and row['frames'] == lengths[i]
                assert row['pcm_samples'] == len(wave) and row['pcm_sha256'] == data.digest(wave.astype('<i2').tobytes())
                assert np.array_equal(labels[i,:lengths[i]], r3.frame_labels(times[:lengths[i]], row))
                if i in sample_indices:
                    assert np.array_equal(data.extract(wave)['features'], features[i,:,:lengths[i]])
                for side in ('a','b'):
                    if f'{side}_source' not in row:
                        continue
                    source = row[f'{side}_source']
                    assert source in permitted and row[f'{side}_source_sha256'] == inventory[source]['sha256']
                    identity = {row[f'{side}_source_sha256'], row[f'{side}_pcm_sha256'], inventory[source]['pcm_sha256']}
                    assert not identity & (forbidden_speech_hashes | seen_recordings | recordings)
                    speakers.add(row[f'{side}_speaker'])
                    recordings.update(identity)
                    assert row[f'{side}_speaker'] == inventory[source]['speaker_id']
                    assert row[f'{side}_start_seconds'] <= row[f'{side}_active_start_seconds'] < row[f'{side}_active_end_seconds'] <= row[f'{side}_end_seconds'] + 1e-10
                if row['background_source_sha256']:
                    noise.add(row['background_source_sha256'])
        assert speakers.isdisjoint(seen_speakers | forbidden_speakers) and noise.isdisjoint(seen_noise)
        seen_speakers.update(speakers)
        seen_recordings.update(recordings)
        seen_noise.update(noise)
        report[split] = dict(sessions=len(rows), conditions=dict(Counter(r['kind'] for r in rows)),
                             speakers=len(speakers), mixed_oov_to_target=sum(r['a_label']==1 and r['b_label']>=2 for r in rows),
                             source_occurrences=sum(2 for r in rows if r['kind']!='background_only'),
                             oov_words=sorted({r[f'{side}_source'].split('/')[0] for r in rows for side in ('a','b') if r[f'{side}_label']==1}),
                             total_seconds=float(sum(r['pcm_samples']/data.RATE for r in rows)),
                             oov_only_seconds=float(sum(r['pcm_samples']/data.RATE for r in rows if r['kind']=='unknown')),
                             pcm_checked=len(rows), fe_full_replays=len(sample_indices), archive_sha256=data.file_sha(archive))
    data.dump(path/'verification.json', dict(status='PASS', auditor_sha256=data.file_sha(Path(__file__)),
                                            manifest_sha256=data.file_sha(path/'manifest.json'), split=report))
    return report


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('dataset', type=Path)
    print(audit(cli.parse_args().dataset))
