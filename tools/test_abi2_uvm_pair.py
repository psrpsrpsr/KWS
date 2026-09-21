"""Host checks for authenticated pair assets and runner setup (not DUT tests)."""
import copy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
from tools import abi2_uvm_pair_fixture as pair

sys.path.insert(0,str(pair.ROOT/"scripts"))
import run_abi2_uvm_pair as runner
import run_abi2_uvm_actual as actual


class PairTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls): cls.base=pair.authenticate()

    def test_pair_is_distinct_and_recomputed(self):
        assets,metadata,report=pair.authenticate_pair()
        self.assertEqual(len(assets["input1.mem"]),4040)
        self.assertNotEqual(assets["input.mem"],assets["input1.mem"])
        self.assertEqual(assets["expected1.mem"],assets["offline1.mem"])
        self.assertEqual(assets["expected1.mem"][12:],bytes(4))
        self.assertTrue(report["pair"]["packed_reference_recomputed"])

    def test_tampered_inputs_and_goldens_fail(self):
        original=Path.read_bytes
        for name in ("inputs.bin","golden_logits.bin","fixture_manifest.json"):
            def tamper(path):
                raw=original(path)
                if path.parent.name=="w8a8_rtl_logits_fixture_100" and path.name==name:
                    raw=bytes([raw[0]^1])+raw[1:]
                return raw
            with self.subTest(name=name),patch.object(Path,"read_bytes",tamper),self.assertRaises(ValueError):
                pair.authenticate_pair()

    def test_wrong_model_identity_fails(self):
        assets,metadata,report=copy.deepcopy(self.base)
        metadata[0]^=1
        with patch.object(pair,"authenticate",return_value=(assets,metadata,report)),self.assertRaises(ValueError):
            pair.authenticate_pair()

    def test_pair_command_selects_pair_test(self):
        cmd=runner.simulation_command(Path("xsim.bat"),Path("space path/assets"),1,2)
        self.assertIn('"UVM_TESTNAME=abi2_uvm_pair_test"',cmd)
        self.assertIn('"ABI2_W3_JOBS=2"',cmd)

    def test_actual_negative_inventory(self):
        self.assertEqual(len(actual.NEGATIVES),10)
        cmd=actual.simulation_command(Path("xsim.bat"),"actual",1,"ar_address")
        self.assertIn('"ACTUAL_VARIANT=ar_address"',cmd)
        filelist,sources,top=actual.suite_sources("actual")
        self.assertTrue(filelist.is_file())
        self.assertEqual(top,"abi2_uvm_actual_top")
        self.assertFalse(any("/rtl/" in str(p).replace("\\","/") for p in sources))


if __name__=="__main__": unittest.main()
