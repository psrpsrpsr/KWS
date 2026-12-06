"""Reconstruct the Python command events and the two word-end conventions for VQ03."""
import argparse
import hashlib
import json
from pathlib import Path
import sys

import numpy as np
from scipy.io import wavfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.kws_silence_fair_data import activity, clip_second
from scripts.research.readout_one_second import decode


def reference(fixture, development, wav_root):
    meta = json.loads((fixture / 'quiet_pcm_manifest.json').read_text())
    manifest = development / 'dev_manifest.json'
    if hashlib.sha256(manifest.read_bytes()).hexdigest() != meta['development_manifest_sha256']:
        raise ValueError('development manifest mismatch')
    case = json.loads(manifest.read_text())['cases'][meta['development_case_index']]
    if wav_root is None:
        wav_root = Path(json.loads((development / 'protocol.json').read_text())['data_root'])

    def codes(name):
        path = fixture / name
        assert hashlib.sha256(path.read_bytes()).hexdigest() == meta['file_sha256'][name]
        return [int(x, 16) for x in path.read_text().split()]

    windows = codes('quiet_pcm_windows.mem')
    scores = np.zeros((meta['input_frames'], 12), np.int8)
    scores[windows] = np.asarray(codes('quiet_pcm_logits.mem'), np.uint8).view(np.int8).reshape(-1, 12)
    valid = np.zeros(len(scores), bool)
    valid[windows] = True
    events = decode(scores, valid, np.arange(len(scores)), ('delay', 6, 10))
    assert len(events) == 2
    results = []
    # Placement in the reassembled PCM, in units of 160 samples. See reassemble_pcm().
    for side, hop, (frame, label) in zip('ab', (145, 276), events):
        excerpt = meta['speech_excerpts'][side]
        wav = wav_root / excerpt['wav']
        digest = hashlib.sha256(wav.read_bytes()).hexdigest()
        assert digest == case[side + '_source_sha256']
        rate, samples = wavfile.read(wav)
        assert rate == 16000
        energy = activity(clip_second(samples))
        active = np.flatnonzero(energy['support'])
        assert len(active) == case[side + '_support_frames']
        offset = excerpt['offset_in_dev_pcm'] - round(case[side + '_start_seconds'] * rate)
        end = int((hop + 1 + active[-1]) * 160 - offset)
        crop = hop * 160 + excerpt['samples']
        assert hop * 160 < end <= crop and label == case[side + '_label']
        results.append(dict(word=excerpt['wav'].split('/')[0], label=int(label), frame=int(frame),
                            record=windows.index(frame), clean_wav_sha256=digest,
                            energy_threshold=float(energy['threshold']), last_active_hop=int(active[-1]),
                            excerpt_offset=offset, excerpt_end_samples=crop, energy_end_samples=end))
    return dict(pcm_sha256=meta['input_pcm_sha256'], windows=windows, events=results)


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('--fixture', type=Path, default=ROOT / 'build/str220/fixture')
    p.add_argument('--development', type=Path, default=ROOT / 'build/kws_quiet_finetune_data_rapid_20261122')
    p.add_argument('--wav-root', type=Path)
    p.add_argument('--out', type=Path, required=True)
    a = p.parse_args()
    a.out.write_text(json.dumps(reference(a.fixture, a.development, a.wav_root), indent=2) + '\n')
