"""Isolation, provenance and reproducibility checks for local FE data indexes."""
from __future__ import annotations

from array import array
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
from types import SimpleNamespace
import unittest
import uuid
import wave

from tools.prepare_kws_fe_v1_indexes import (
    LABELS, ROOT, SPLITS, build, digest, encode, official_splits)


class FEDataIndexTests(unittest.TestCase):
    def fixture(self):
        directory = ROOT/"build/kws_causal_fe_v1/test_runs"/uuid.uuid4().hex
        root, old = directory/"audio", directory/"source_indexes"
        root.mkdir(parents=True)
        old.mkdir()
        counter = 0

        def wav(name, length):
            nonlocal counter
            counter += 1
            path = root/name
            path.parent.mkdir(parents=True, exist_ok=True)
            with wave.open(str(path), "wb") as output:
                output.setnchannels(1)
                output.setsampwidth(2)
                output.setframerate(16000)
                output.writeframes(array("h", [counter]*length).tobytes())

        paths = {}
        for split in SPLITS:
            paths[split] = []
            for word in LABELS[2:]+["cat", "dog"]:
                count = 5 if word in LABELS[2:] else 3
                for n in range(count):
                    name = f"{word}/{split}_{n}_nohash_0.wav"
                    wav(name, 400)
                    paths[split].append(name)
        for n in range(6):
            wav(f"_background_noise_/noise{n}.wav", 32000)
        for split, filename in (("validation", "validation_list.txt"),
                                ("official_test", "testing_list.txt")):
            (root/filename).write_text("\n".join(paths[split])+"\n", encoding="utf-8")
        hashes = {}
        for split in ("train", "valid", "official_test"):
            raw = encode(dict(labels=LABELS, samples=[]))
            (old/(split+".json")).write_bytes(raw)
            hashes[split] = digest(raw)
        config = directory/"source_config.json"
        config.write_bytes(encode(dict(data_index_sha256=hashes)))
        args = SimpleNamespace(data_root=root, out_dir=directory/"first",
                               source_index_dir=old, source_config=config,
                               seed="test0", per_class=5, workers=2)
        return args, paths

    def test_reproducible_train_only_calibration_and_separate_background(self):
        args, _ = self.fixture()
        with redirect_stdout(io.StringIO()):
            build(args)
        first = args.out_dir
        args.out_dir = first.parent/"second"
        with redirect_stdout(io.StringIO()):
            build(args)
        for path in first.iterdir():
            self.assertEqual(path.read_bytes(), (args.out_dir/path.name).read_bytes())
        train = json.loads((first/"train.json").read_bytes())["samples"]
        calibration = json.loads((first/"calibration.json").read_bytes())["samples"]
        self.assertEqual(len(calibration), 60)
        self.assertTrue({r["sample_id"] for r in calibration} <=
                        {r["sample_id"] for r in train})
        self.assertTrue(all(r["split"] == "train" for r in calibration))
        for split in SPLITS:
            payload = json.loads((first/(split+".json")).read_bytes())
            self.assertTrue(all(r["kind"] == "zero_silence" for r in payload["samples"]
                                if r["label_index"] == 0))
        backgrounds = [{r["relative_path"] for r in json.loads(
            (first/("background_"+split+".json")).read_bytes())["samples"]} for split in SPLITS]
        for i in range(3):
            for j in range(i):
                self.assertFalse(backgrounds[i] & backgrounds[j])
        with self.assertRaisesRegex(ValueError, "overwrite"):
            build(args)

    def test_official_speaker_leak_is_rejected(self):
        args, paths = self.fixture()
        # One train filename claims the identity of an official-validation speaker.
        discovered = {p for group in paths.values() for p in group}
        discovered.add("yes/validation_0_nohash_9.wav")
        with self.assertRaisesRegex(ValueError, "speaker leakage"):
            official_splits(args.data_root, discovered)

    def test_cross_split_same_pcm_is_rejected(self):
        args, paths = self.fixture()
        source = args.data_root/paths["train"][0]
        target = args.data_root/paths["validation"][0]
        target.write_bytes(source.read_bytes())
        with self.assertRaisesRegex(ValueError, "duplicated speech"):
            with redirect_stdout(io.StringIO()):
                build(args)
        self.assertFalse(args.out_dir.exists())

    def test_checkpoint_index_identity_is_required(self):
        args, _ = self.fixture()
        path = args.source_index_dir/"train.json"
        path.write_bytes(path.read_bytes()+b" ")
        with self.assertRaisesRegex(ValueError, "checkpoint index identity"):
            build(args)
        self.assertFalse(args.out_dir.exists())


if __name__ == "__main__":
    unittest.main()
