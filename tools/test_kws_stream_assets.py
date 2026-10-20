"""SV export ordering, authenticated model copies and PCM fixture integrity."""
from __future__ import annotations

from pathlib import Path
import unittest
import uuid
import wave

import numpy as np

from tools.kws_stream_assets import (DEFAULT_MODEL_FIXTURE, DEFAULT_FE_TABLES,
    copy_model_banks, export_columns, read_pcm_wav)
from tools.kws_stream_common import DEFAULT_OUT, StreamError, read_json, sha256


def directory():
    path=DEFAULT_OUT/"test_runs"/uuid.uuid4().hex
    path.mkdir(parents=True)
    return path


class ExplicitPcmTests(unittest.TestCase):
    def write_wav(self, rate=16000, channels=1):
        path=directory()/"input.wav"
        values=np.array([-32768,-1,0,1,32767],dtype="<i2")
        with wave.open(str(path),"wb") as output:
            output.setparams((channels,2,rate,0,"NONE","not compressed"))
            output.writeframes(values.tobytes()*channels)
        return path,values

    def test_signed_pcm_is_unmodified_and_hash_bound(self):
        path,values=self.write_wav()
        pcm,record=read_pcm_wav(path,5)
        self.assertEqual(pcm,values.tolist())
        self.assertEqual(record["sha256"],sha256(path.read_bytes()))
        self.assertEqual(record["pcm16_payload_sha256"],sha256(values.tobytes()))

    def test_rate_channels_and_length_mismatch_rejected(self):
        for rate,channels in ((8000,1),(16000,2)):
            path,_=self.write_wav(rate,channels)
            with self.assertRaisesRegex(StreamError,"mono 16-bit 16000"):
                read_pcm_wav(path,5)
        path,_=self.write_wav()
        with self.assertRaisesRegex(StreamError,"sample count"):
            read_pcm_wav(path,4)


@unittest.skipUnless((DEFAULT_MODEL_FIXTURE/"fixture_manifest.json").exists(), "source fixture absent")
class ModelBankExportTests(unittest.TestCase):
    def test_model_bank_copy_is_identical_to_authenticated_source(self):
        out=directory()/"model"
        report=copy_model_banks(out_dir=out)
        self.assertEqual(report["status"],"PASS")
        self.assertEqual(len(report["files"]),10)
        for name,record in report["files"].items():
            self.assertEqual((out/name).read_bytes(),(DEFAULT_MODEL_FIXTURE/name).read_bytes())
            self.assertEqual(sha256((out/name).read_bytes()),record["sha256"])
        self.assertEqual(report["files"]["weight_bank0.mem"]["word_bits"],32)
        self.assertEqual(report["files"]["param_bank0.mem"]["word_bits"],128)

    def test_corrupted_source_bank_rejected_before_any_output(self):
        temp=directory()
        source=temp/"source"
        source.mkdir()
        for name in ("fixture_manifest.json","fixture_manifest.sha256"):
            (source/name).write_bytes((DEFAULT_MODEL_FIXTURE/name).read_bytes())
        raw=(DEFAULT_MODEL_FIXTURE/"weight_bank0.mem").read_bytes()
        (source/"weight_bank0.mem").write_bytes(b"f"+raw[1:])
        if (source/"weight_bank0.mem").read_bytes()==raw:
            (source/"weight_bank0.mem").write_bytes(b"0"+raw[1:])
        out=temp/"output"
        with self.assertRaisesRegex(StreamError,"hash/size mismatch"):
            copy_model_banks(source,out)
        self.assertFalse(out.exists())


@unittest.skipUnless((DEFAULT_OUT/"fixture/fixture_manifest.json").exists(), "stream fixture absent")
class ColumnExportTests(unittest.TestCase):
    def test_packed_metadata_roundtrip_and_byte_order(self):
        reports=export_columns()
        for report in reports:
            root=DEFAULT_OUT/"fixture"
            prefix=f"session{report['session_id']}"
            path=root/prefix
            data=bytes(int(word,16) for word in (path/"column_data.mem").read_text().split())
            self.assertEqual(data,(root/(prefix+"_columns.bin")).read_bytes())
            meta=[int(word,16) for word in (path/"column_meta.mem").read_text().split()]
            self.assertEqual(len(meta),report["column_count"])
            cursor=0
            previous=(-1,-1)
            for word in meta:
                frame,step,offset,count=((word>>shift)&0xffffffff for shift in (96,64,32,0))
                self.assertGreater((frame,step),previous)
                self.assertEqual(offset,cursor)
                self.assertLess(step,69)
                self.assertGreater(count,0)
                cursor+=count
                previous=(frame,step)
            self.assertEqual(cursor,len(data))
            words=[int(word,16) for word in (path/"gap_sums.mem").read_text().split()]
            raw=b"".join(word.to_bytes(4,"little") for word in words)
            self.assertEqual(raw,(root/(prefix+"_gap_sums.bin")).read_bytes())
            self.assertEqual(len(words),report["gap_sum_words"])
        self.assertEqual(reports[0]["column_count"],23231)


@unittest.skipUnless((DEFAULT_OUT/"pcm_fixture/fixture_manifest.json").exists(), "PCM fixture absent")
class ContinuousPcmFixtureTests(unittest.TestCase):
    def test_pcm_framing_values_and_first_decision_frontier(self):
        from tools.kws_continuous_fe_reference import ContinuousFrontend, complete_frame_count, required_samples
        from tools.kws_fe_contract import load_tables
        root=DEFAULT_OUT/"pcm_fixture"
        report=read_json(root/"fixture_manifest.json")
        for name,record in report["pcm_files"].items():
            raw=(root/name).read_bytes()
            self.assertEqual(sha256(raw),record["sha256"])
            self.assertEqual(len(raw),record["bytes"])
        counts=[int(word,16) for word in (root/"counts.mem").read_text().split()]
        self.assertEqual(counts,[32000,199,995,41])
        self.assertEqual(complete_frame_count(counts[0]),counts[1])
        self.assertEqual(len((root/"logits.mem").read_text().split()),41*12)
        pcm=[int(word,16) for word in (root/"pcm.mem").read_text().split()]
        pcm=[v-65536 if v>=32768 else v for v in pcm]
        feature=[int(word,16) for word in (root/"feature.mem").read_text().split()]
        tables,_=load_tables(DEFAULT_FE_TABLES)
        frontend=ContinuousFrontend(tables)
        # Includes the old one-second boundary, not just the session prefix.
        for frame in (0,100,158,198):
            self.assertEqual([v&255 for v in frontend.frame(pcm,frame)],feature[frame*40:(frame+1)*40])
        frontier=[int(word,16) for word in (root/"feature_frontier.mem").read_text().split()]
        self.assertEqual(frontier[158],required_samples(158))
        self.assertEqual(frontier[-1],31904)
        self.assertEqual(report["sessions"][0]["comparison"]["differences"],0)


if __name__=="__main__":
    unittest.main()
