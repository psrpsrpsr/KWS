import unittest

from scripts.research.train_kws_quiet_r5 import build_schedule, exposure


class PairingTest(unittest.TestCase):
    def test_matching_changes_updates_with_identical_member_exposures(self):
        cases=[]
        for target in (6,7,9):
            for i in range(40):
                cases.append(dict(id=f'{target}-{i}',speaker=f's{i}',source=f'{target}-{i}',label=target,
                    first=target if i>=7 else 4,first_in_crop=True,acoustics=dict(noise='tap' if i%2 else None,snr=18.,
                    level=float(i%6)*8,gap=.5 if i%3 else 2.,duration=.5,onset=(i%5)*.18)))
        pools={name:list(range(30)) for name in ('other_keyword','oov','background')}
        schedule=build_schedule(cases,pools,31,80,960)
        for stop in (40,80):
            a=exposure(cases,schedule[:stop],'matched')
            b=exposure(cases,schedule[:stop],'control')
            self.assertEqual(a['equivalent_exposure_sha256'],b['equivalent_exposure_sha256'])
            self.assertLess(a['mean_acoustic_distance'],b['mean_acoustic_distance'])
            self.assertEqual(b['same_speaker_pairs'],0)
            self.assertGreater(a['permuted_positive_changed'],0)
        for step in schedule:
            h,p,u=[cases[step[k]] for k in ('hard','matched','control')]
            self.assertNotIn(h['first'],(h['label'],None))
            self.assertEqual(p['first'],h['label'])
            self.assertEqual(u['first'],h['label'])
