"""Small self-checking preparation suite, independent of production UVM."""
import copy
import json
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import numpy as np
import soundfile as sf
from tools import kws_clean_dataset as data
from tools import kws_fe_contract as fe


class DescriptorTests(unittest.TestCase):
    def setUp(self):
        self.program = b''.join(d.encode() for d in fe.canonical_program())
        self.cfg = dict(pcm_addr=0x100000, feature_addr=0x200000,
                        multiplier=1233805362, shift=47)

    def test_round_trip_and_wire_vector(self):
        for d in fe.canonical_program():
            self.assertEqual(fe.Descriptor.decode(d.encode()), d)
        self.assertEqual(self.program[:16].hex(), '0101001000000000e001010000000000')
        self.assertEqual(fe.preflight(self.program, **self.cfg)['feature_beats'], 505)

    def test_every_bit_mutation_rejected(self):
        for bit in range(640):
            changed = bytearray(self.program); changed[bit//8] ^= 1 << (bit%8)
            with self.subTest(bit=bit), self.assertRaises(ValueError):
                fe.preflight(bytes(changed), **self.cfg)

    def test_program_length(self):
        for n in (0, 16, 64, 79, 81, 96):
            with self.subTest(n=n), self.assertRaises(ValueError):
                fe.preflight(bytes(n), **self.cfg)

    def test_illegal_job_fields(self):
        for key, values in {'pcm_addr':[0, -8, 9, (1 << 64)-8, True],
                            'feature_addr':[0x100008, 0x100000-8, (1 << 64)],
                            'multiplier':[0, -1, (1 << 31), True, 1.5],
                            'shift':[-1, 64, True], 'frame_count':[100, 102],
                            'pcm_bytes':[31992, 32008], 'feature_bytes':[4032, 4048]}.items():
            for value in values:
                with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                    fe.preflight(self.program, **{**self.cfg,key:value})

    def test_address_edges_and_requant_range(self):
        for addr in (0x100000+32000, (1 << 64)-4040):
            self.assertEqual(fe.preflight(self.program, **{**self.cfg,'feature_addr':addr})['last_keep'], 255)
        fe.preflight(self.program, **{**self.cfg,'shift':0,'multiplier':1})
        fe.preflight(self.program, **{**self.cfg,'shift':63,'multiplier':(1 << 31)-1})

    def test_encode_range(self):
        for d in (fe.Descriptor(-1), fe.Descriptor(256), fe.Descriptor(True), fe.Descriptor(1, src=16)):
            with self.assertRaises(ValueError): d.encode()

    def test_rne(self):
        from fractions import Fraction
        for s in range(0, 16):
            for v in range(-301, 302):
                self.assertEqual(fe.rne(v,s), round(Fraction(v,1 << s)))

    def test_reflect_all_indices(self):
        padded = list(range(256,0,-1))+list(range(16000))+list(range(15998,15742,-1))
        for t in range(101):
            self.assertEqual([fe.reflect_index(t,k) for k in range(480)], padded[160*t:160*t+480])
        for t,k in ((-1,0),(101,0),(0,480)):
            with self.assertRaises(ValueError): fe.reflect_index(t,k)


def row(path, word='down', speaker='aa', split='train', pcm='one'):
    return dict(kind='speech', relative_path=path, word=word, speaker=speaker,
                split=split, label=data.LABELS.get(word,1), pcm_sha256=pcm)


class DatasetTests(unittest.TestCase):
    def test_quarantine_speaker(self):
        rows = [row('a',split='train'), row('b',split='valid',pcm='two')]
        keep,q = data.isolate(rows)
        self.assertFalse(keep); self.assertEqual(len(q),2)
        self.assertTrue(all(r['reason']=='speaker_cross_split' for r in q))

    def test_quarantine_content_and_cross_label(self):
        for other in (row('b',speaker='bb',split='test'), row('b',speaker='bb',word='go')):
            keep,q = data.isolate([row('a'),other])
            self.assertFalse(keep); self.assertEqual(len(q),2)

    def test_deterministic_dedup(self):
        a,b = row('a'),row('b',speaker='bb')
        self.assertEqual(data.isolate([b,a]),data.isolate([a,b]))
        self.assertEqual(data.isolate([b,a])[0],[a])

    def test_global_gates(self):
        for rows in ([row('a'),row('b')],
                     [row('a'),row('b',split='test',pcm='two')],
                     [dict(kind='noise_crop',split='train',label=0,source_sha256='same',pcm_sha256='a'),
                      dict(kind='noise_crop',split='valid',label=0,source_sha256='same',pcm_sha256='b')]):
            with self.assertRaises(ValueError): data.verify_rows(rows)

    def test_split_list_safety(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'list.txt'
            for content in ('../aa.wav','down/../aa.wav','invalid/aa_nohash_0.wav',
                            'down/aa_nohash_0.wav\ndown/aa_nohash_0.wav'):
                p.write_text(content,encoding='utf-8')
                with self.assertRaises(ValueError): data.read_list(p)
            p.write_text('down/aa_nohash_0.wav\n',encoding='utf-8')
            self.assertEqual(data.read_list(p),{'down/aa_nohash_0.wav'})

    def test_pad_crop_and_q15_rne(self):
        self.assertEqual(len(data.one_second(np.arange(16001,dtype=np.int16))),16000)
        self.assertEqual(data.one_second(np.array([7],dtype=np.int16))[1:].sum(),0)
        values=np.arange(-32768,32768,dtype=np.int64)
        for gain in (328,16384,3277):
            expected=np.array([fe.rne(int(v)*gain,15) for v in values],dtype=np.int16)
            np.testing.assert_array_equal(data.scale_q15(values,gain),expected)

    def test_record_and_source_drift(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'aa_nohash_0.wav'; x=np.arange(16000,dtype=np.int16)
            sf.write(p,x,16000,subtype='PCM_16')
            r={**row(str(p)), 'path':str(p),'source_sha256':data.file_sha(p),
               'pcm_sha256':data.digest(x.astype('<i2').tobytes())}
            np.testing.assert_array_equal(data.load_record(r),x)
            for changed in ({**r,'source_sha256':'bad'}, {**r,'pcm_sha256':'bad'},
                            {**r,'kind':'bad'}, {**r,'kind':'noise_crop','offset_samples':1,'gain_q15':328}):
                with self.assertRaises(ValueError): data.load_record(changed)
            sf.write(p,x,8000,subtype='PCM_16')
            with self.assertRaises(ValueError): data.canonical_pcm(p)

    def test_manifest_hash_pin(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'manifest.json'; p.write_text('{}',encoding='utf-8')
            with self.assertRaises(ValueError): data.ManifestDataset(p,'train','bad')

    def test_label_and_kind_rejected(self):
        for changed in ({**row('a'),'kind':'unknown'}, {**row('a'),'label':1},
                        {**row('a'),'label':True}, {**row('a'),'word':'not_a_word'}):
            with self.assertRaises(ValueError): data.verify_rows([changed])

    def test_mini_corpus_reproducible_and_immutable(self):
        with tempfile.TemporaryDirectory() as td:
            root=Path(td)/'raw'; root.mkdir()
            lists={'valid':[],'test':[]}
            words=[w for w in data.WORDS if w in data.LABELS]+['bed']
            rng=np.random.default_rng(240924)
            for s,split in enumerate(data.SPLITS):
                for i,word in enumerate(words):
                    p=root/word/f'{s+1:x}{i+1:x}_nohash_0.wav'; p.parent.mkdir(exist_ok=True)
                    sf.write(p,rng.integers(-10000,10001,16000,dtype=np.int16),16000,subtype='PCM_16')
                    if split in lists: lists[split].append(p.relative_to(root).as_posix())
            for split,name in (('valid','validation_list.txt'),('test','testing_list.txt')):
                (root/name).write_text('\n'.join(lists[split])+'\n',encoding='utf-8')
            noise=root/'_background_noise_'; noise.mkdir()
            for i in range(6):
                sf.write(noise/f'{i}.wav',rng.integers(-16000,16001,16064,dtype=np.int16),16000,subtype='PCM_16')
            before={str(p):data.file_sha(p) for p in root.rglob('*') if p.is_file()}
            a=data.build(root,Path(td)/'a',lambda _:None)
            b=data.build(root,Path(td)/'b',lambda _:None)
            self.assertEqual(a,b)
            self.assertEqual(a['selected'],36)
            self.assertEqual(before,{str(p):data.file_sha(p) for p in root.rglob('*') if p.is_file()})
            with self.assertRaises(FileExistsError): data.build(root,Path(td)/'a',lambda _:None)
            # Inspect real rows without importing a training framework.
            manifest=json.loads((Path(td)/'a/manifest.json').read_text())
            for r in manifest['samples']: self.assertEqual(len(data.load_record(r)),16000)


if __name__ == '__main__':
    unittest.main(verbosity=2)
