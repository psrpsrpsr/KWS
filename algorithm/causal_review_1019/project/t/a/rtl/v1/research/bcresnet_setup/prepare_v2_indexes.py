"""Build disjoint GSC v2 indexes without copying audio or changing old test indexes."""
import hashlib
import json
import random
from collections import Counter
from pathlib import Path

DATA = Path('E:/bcresnet_runtime/data')
LABELS = ['_silence_', '_unknown_', 'down', 'go', 'left', 'no', 'off',
          'on', 'right', 'stop', 'up', 'yes']


def main():
    root = DATA / 'speech_commands_v0.02'
    out = DATA / 'indexes_v2_seed0'
    lists = {name: set((root / filename).read_text().splitlines())
             for name, filename in [('valid', 'validation_list.txt'),
                                    ('official_test', 'testing_list.txt')]}
    assert not lists['valid'] & lists['official_test']
    rows = {s: [] for s in ('train', 'valid', 'official_test')}
    unknown = {s: [] for s in rows}
    speakers = {s: set() for s in rows}
    discovered = set()
    for wav in sorted(root.glob('*/*.wav')):
        word = wav.parent.name
        if word == '_background_noise_':
            continue
        rel = wav.relative_to(root).as_posix()
        discovered.add(rel)
        split = ('valid' if rel in lists['valid'] else
                 'official_test' if rel in lists['official_test'] else 'train')
        label = LABELS.index(word) if word in LABELS[2:] else 1
        row = dict(path=wav.relative_to(DATA).as_posix(), label=label, word=word)
        (unknown[split] if label == 1 else rows[split]).append(row)
        speakers[split].add(wav.name.split('_nohash_')[0])
    for entries in lists.values():
        assert entries <= discovered, 'Official split audio missing'
    for a, b in [('train', 'valid'), ('train', 'official_test'), ('valid', 'official_test')]:
        assert not speakers[a] & speakers[b], f'Speaker overlap: {a}/{b}'
    out.mkdir(parents=True, exist_ok=True)
    summary = dict(dataset='GSC v2', seed=0, speaker_disjoint=True, splits={})
    for idx, (split, count) in enumerate(zip(rows, (3077, 371, 408))):
        random.Random(idx).shuffle(unknown[split])
        assert len(unknown[split]) >= count
        rows[split].extend(unknown[split][:count])
        rows[split].extend(dict(path=None, label=0, word='_silence_', silence_index=i)
                           for i in range(count))
        payload = dict(dataset='Google Speech Commands v2', split=split, seed=0,
                       labels=LABELS, samples=rows[split])
        path = out / f'{split}.json'
        content = json.dumps(payload, indent=2) + '\n'
        if path.exists() and path.read_text(encoding='utf-8') != content:
            raise FileExistsError(f'Refusing to change existing index: {path}')
        path.write_text(content, encoding='utf-8')
        summary['splits'][split] = dict(samples=len(rows[split]),
            counts=dict(Counter(LABELS[r['label']] for r in rows[split])),
            sha256=hashlib.sha256(path.read_bytes()).hexdigest())
    summary['official_lists_sha256'] = {
        name: hashlib.sha256((root / name).read_bytes()).hexdigest()
        for name in ('validation_list.txt', 'testing_list.txt')}
    (out / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(summary, indent=2))


if __name__ == '__main__':
    main()
