"""Default model identity and explicit historical regression compatibility."""
import json
from pathlib import Path
import unittest
import uuid

from scripts.run_kws_stream_rtl import ROOT, CAF1_ROM, default_fixture, validate_schedule_selection


class DefaultProfileTests(unittest.TestCase):
    def test_default_feature_and_pcm_bind_same_caf1_image(self):
        feature = validate_schedule_selection(ROOT/default_fixture(), None)
        pcm = validate_schedule_selection(ROOT/default_fixture(pcm=True), None)
        self.assertEqual(feature, pcm)
        self.assertEqual(feature['image_sha256'],
                         '471da8c85136cfe378605ca193ec355638417b87976414cd76b085f0c76af41f')
        self.assertEqual((ROOT/CAF1_ROM).read_bytes(),
                         (ROOT/default_fixture()/'kws_stream_schedule_rom.svh').read_bytes())

    def test_legacy_cannot_silently_run_under_default(self):
        with self.assertRaisesRegex(ValueError, 'default is CAF1'):
            validate_schedule_selection(ROOT/default_fixture(legacy=True), None)
        legacy = validate_schedule_selection(ROOT/default_fixture(legacy=True), None, legacy=True)
        self.assertNotEqual(legacy['image_sha256'],
                            validate_schedule_selection(ROOT/default_fixture(), None)['image_sha256'])

    def test_characterization_requires_explicit_override(self):
        old = ROOT/'build/kws_causal_v1/stream'
        with self.assertRaisesRegex(ValueError, 'default is CAF1'):
            validate_schedule_selection(old, None)
        self.assertIsNotNone(validate_schedule_selection(old, old/'kws_stream_schedule_rom.svh'))

    def test_conflicting_or_wrong_legacy_selection_rejected(self):
        with self.assertRaisesRegex(ValueError, 'mutually exclusive'):
            validate_schedule_selection(ROOT/default_fixture(), ROOT/CAF1_ROM, legacy=True)
        with self.assertRaisesRegex(ValueError, 'noncausal fixture'):
            validate_schedule_selection(ROOT/default_fixture(), None, legacy=True)

    def test_caf1_name_does_not_allow_wrong_model_banks(self):
        # Keep the rejected fixture for diagnostics; avoid Windows tempfile ACLs.
        fixture = ROOT/'build/default-profile-tests'/uuid.uuid4().hex
        fixture.mkdir(parents=True)
        source = ROOT/default_fixture()
        (fixture/'stream_schedule.json').write_bytes((source/'stream_schedule.json').read_bytes())
        (fixture/'model').mkdir()
        manifest = json.loads((source/'model/model_manifest.json').read_text())
        manifest['image_sha256'] = '0'*64
        (fixture/'model/model_manifest.json').write_text(json.dumps(manifest))
        with self.assertRaisesRegex(ValueError, 'model banks differ'):
            validate_schedule_selection(fixture, None)


if __name__ == '__main__':
    unittest.main()
