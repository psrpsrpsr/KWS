import unittest
from pathlib import Path

from tools.kws_continuous_fe_reference import (
    ContinuousFrontend, complete_frame_count, feature_beats, release_floor,
    required_samples, sample_indices, stimulus,
)
from tools.kws_fe_contract import load_tables

ROOT = Path(__file__).resolve().parents[1]
TABLES = ROOT / "kws-stream-eval-20261013/bundle/frontend_alternate/frontend"
FIXTURE = ROOT / "build/kws-fe-job-fixture-20260926-004157"


class ContinuousFramingTests(unittest.TestCase):
    def test_start_stop_boundaries(self):
        for samples, frames in ((0, 0), (256, 0), (257, 1), (383, 1), (384, 2), (543, 2), (544, 3), (16000, 99), (22000, 137)):
            self.assertEqual(complete_frame_count(samples), frames)
        self.assertEqual(sample_indices(0)[:3], (256, 255, 254))
        self.assertEqual(sample_indices(0)[255:259], (1, 0, 1, 2))
        self.assertEqual(sample_indices(1)[-1], 383)

    def test_continuous_boundary_and_wide_identity(self):
        for frame in (2, 98, 99, 100, 101, 127, 128, 1024, 2**32 - 1):
            indices = sample_indices(frame)
            self.assertEqual(indices, tuple(range(160 * frame - 256, 160 * frame + 224)))
            self.assertEqual(max(indices) + 1, required_samples(frame))
            self.assertLessEqual(release_floor(frame), required_samples(frame))
        self.assertEqual(sample_indices(100)[-1], 16223)
        for bad in (-1, 2**32, 1.0, True):
            with self.assertRaises(ValueError):
                sample_indices(bad)

    def test_feature_packet_little_endian(self):
        frame = tuple(range(-20, 20))
        beats = feature_beats(frame)
        self.assertEqual(len(beats), 5)
        self.assertEqual(bytes((b >> (8 * k)) & 255 for b in beats for k in range(8)), bytes(x & 255 for x in frame))
        with self.assertRaises(ValueError):
            feature_beats(frame[:-1])


@unittest.skipUnless((TABLES / "manifest.json").exists(), "authenticated FE tables unavailable")
class ContinuousNumericalTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tables, _ = load_tables(TABLES)
        cls.fe = ContinuousFrontend(tables)

    def test_fixed_clip_interior_matches_independent_golden(self):
        if not (FIXTURE / "job_features.mem").exists():
            self.skipTest("frozen independent job golden unavailable")
        raw = [int(x, 16) for x in (FIXTURE / "pcm.mem").read_text().split()[:16000]]
        pcm = tuple(x - 65536 if x >= 32768 else x for x in raw)
        codes = [int(x, 16) for x in (FIXTURE / "job_features.mem").read_text().split()[:4040]]
        for f in (0, 1, 2, 50, 97, 98):
            self.assertEqual(tuple(x & 255 for x in self.fe.frame(pcm, f)), tuple(codes[f * 40:(f + 1) * 40]))

    def test_true_samples_beyond_old_clip_boundary(self):
        pcm = stimulus(16400)
        self.assertEqual(len(self.fe.frame(pcm, 100)), 40)
        with self.assertRaisesRegex(ValueError, "not arrived"):
            self.fe.frame(pcm[:16000], 100)
        changed = list(pcm)
        changed[16000:16224] = [0] * 224
        self.assertNotEqual(self.fe.frame(pcm, 100), self.fe.frame(changed, 100))

    def test_ingress_chunking_does_not_change_completed_frames(self):
        pcm = stimulus(1200, 7)
        all_frames = self.fe.run(pcm)
        emitted = []
        for end in (1, 256, 257, 383, 384, 600, 700, 1024, 1200):
            while len(emitted) < complete_frame_count(end):
                emitted.append(self.fe.frame(pcm[:end], len(emitted)))
        self.assertEqual(tuple(emitted), all_frames)
        self.assertEqual(len(all_frames), 7)

    def test_numeric_range_rejection(self):
        with self.assertRaisesRegex(ValueError, "16-bit"):
            self.fe.frame([40000] * 257, 0)


if __name__ == "__main__":
    unittest.main()
