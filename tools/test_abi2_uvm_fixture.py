"""Host authentication/mapping tests; never counted as SV/DUT simulation."""
import json
from pathlib import Path
import shutil
import sys
import uuid
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from tools import abi2_uvm_fixture as fixture
sys.path.insert(0, str(fixture.ROOT/"scripts"))
import run_abi2_uvm_w2b as runner


class ByteEncodingTests(unittest.TestCase):
    def test_little_endian_words(self):
        self.assertEqual(fixture.decode_mem(b"12345678\n",32,1),b"\x78\x56\x34\x12")
        self.assertEqual(fixture.decode_mem(b"ff\n00\n",8,2),b"\xff\0")

    def test_reject_unknown_width_count_and_tokens(self):
        for data,bits,count in [(b"xx\n",8,1),(b"0\n",8,1),(b"ff\n",8,2),
                                (b"ff ff\n",8,1),(b"0000\n",16,1),
                                (b"ff\n@0\n",8,2),(b"ff\n00\n",8,1)]:
            with self.subTest(data=data,bits=bits,count=count), self.assertRaises(ValueError):
                fixture.decode_mem(data,bits,count)

    def test_bank_mapping(self):
        for width in (4,16):
            banks=[b"".join(bytes([(row+bank*17)%256])*width for row in range(512)) for bank in range(4)]
            result=fixture.interleave_banks(banks,width)
            for row in (0,1,424,511):
                for bank in range(4):
                    at=(row*4+bank)*width
                    self.assertEqual(result[at:at+width],banks[bank][row*width:(row+1)*width])

    def test_reject_bank_shape(self):
        with self.assertRaises(ValueError): fixture.interleave_banks([bytes(2048)]*3,4)

    def test_runner_quoted_plusargs(self):
        cmd=runner.simulation_command(Path("xsim.bat"),Path("with spaces/assets"),7,"weight")
        self.assertIn('"ABI2_W2B_NEGATIVE=weight"',cmd)
        self.assertIn('"ABI2_FIXTURE_DIR=with spaces/assets"',cmd)
        with self.assertRaises(ValueError):
            runner.simulation_command(Path("xsim.bat"),Path("assets"),1,"bad")

    def test_scenario_evidence_is_nonvacuous(self):
        line=("synthetic_events=83853 requests=27951 accepted=2 emitted=2 rejected=0 "
              "matched=2 actual_first=1 fixture=sample0 negative=\n")
        self.assertTrue(runner.binding_evidence(line))
        self.assertFalse(runner.binding_evidence(line+line))
        self.assertFalse(runner.binding_evidence(line.replace("emitted=2","emitted=1")))
        self.assertFalse(runner.binding_evidence(line,"weight"))
        negative=line.replace("rejected=0","rejected=1").replace("negative=\n","negative=weight\n")
        self.assertTrue(runner.binding_evidence(negative,"weight"))
        self.assertFalse(runner.binding_evidence(negative,"parameter"))


class FrozenFixtureTests(unittest.TestCase):
    # Required assets are deliberately NOT skipped: this test target promises a
    # real sample0 authentication run, unlike portable synthetic host tests.
    def setUp(self):
        # Retain isolated fault fixtures for diagnosis. Python 3.13's 0700
        # TemporaryDirectory ACL is inaccessible to this Windows sandbox token.
        base=fixture.ROOT/"build"/f"abi2-w2b-fixture-host-{uuid.uuid4().hex}"
        base.mkdir(exist_ok=False)
        self.base=base
        self.fd=base/"fixture"; self.pd=base/"program"
        shutil.copytree(fixture.ROOT/"build/w8a8_rtl_fixture_s0",self.fd)
        self.pd.mkdir()
        for name in ("model_image.bin","manifest.json"):
            shutil.copyfile(fixture.ROOT/"build/w8a8_program"/name,self.pd/name)

    def corrupt(self,path):
        data=bytearray(path.read_bytes()); data[len(data)//2]^=1; path.write_bytes(data)

    def test_real_reference_and_publication(self):
        assets,meta,report=fixture.authenticate(self.fd,self.pd)
        self.assertEqual(meta,[1264014185,1263997033,2,69,1700,3072])
        self.assertEqual({k:len(v) for k,v in assets.items()}, {
            "weights.mem":8192,"parameters.mem":32768,"descriptors.mem":1104,
            "lut.mem":3072,"input.mem":4040,"expected.mem":16,"offline.mem":16})
        self.assertEqual(assets["expected.mem"],assets["offline.mem"])
        self.assertEqual(assets["expected.mem"][12:],bytes(4))
        self.assertTrue(report["packed_reference_recomputed"])
        out=self.base/"published"
        fixture.publish_assets(out,assets,meta)
        for name,payload in assets.items():
            self.assertEqual(fixture.decode_mem((out/name).read_bytes(),8,len(payload)),payload)
        with self.assertRaises(FileExistsError): fixture.publish_assets(out,assets,meta)

    def test_corrupt_input_rejected(self):
        self.corrupt(self.fd/"input_whc.mem")
        with self.assertRaisesRegex(ValueError,"SHA256 mismatch"): fixture.authenticate(self.fd,self.pd)

    def test_corrupt_weight_rejected(self):
        self.corrupt(self.fd/"weight_bank3.mem")
        with self.assertRaisesRegex(ValueError,"SHA256 mismatch"): fixture.authenticate(self.fd,self.pd)

    def test_corrupt_image_rejected(self):
        self.corrupt(self.pd/"model_image.bin")
        with self.assertRaisesRegex(ValueError,"SHA256 mismatch"): fixture.authenticate(self.fd,self.pd)

    def test_missing_artifact_rejected(self):
        (self.fd/"lut.mem").unlink()
        with self.assertRaises(FileNotFoundError): fixture.authenticate(self.fd,self.pd)

    def test_self_consistent_but_changed_golden_rejected(self):
        name="golden_post_descriptor_whc.mem"
        self.corrupt(self.fd/name)
        manifest=json.loads((self.fd/"fixture_manifest.json").read_bytes())
        for entry in manifest["artifacts"]:
            if entry["file"]==name: entry["sha256"]=fixture.digest((self.fd/name).read_bytes())
        (self.fd/"fixture_manifest.json").write_text(json.dumps(manifest))
        with self.assertRaisesRegex(ValueError,"SHA256 mismatch"): fixture.authenticate(self.fd,self.pd)

    def test_recomputed_oracle_mismatch_rejected(self):
        import numpy as np
        with patch("tools.kws_abi2_reference.PackedProgram.run",
                   return_value=SimpleNamespace(output_nchw=np.zeros((1,12,1,1),dtype=np.int8))):
            with self.assertRaisesRegex(ValueError,"packed reference disagrees"):
                fixture.authenticate(self.fd,self.pd)


if __name__=="__main__": unittest.main()
