"""Host-only W3 runner contracts, not DUT execution evidence."""
from pathlib import Path
import sys
import unittest

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/"scripts"))
import run_abi2_uvm_w3 as runner
from run_abi2_uvm import source_inventory


class W3RunnerTests(unittest.TestCase):
    def marker(self,jobs=1):
        return (f"jobs={jobs} accepted={jobs} expected={jobs} actual={jobs} matched={jobs} "
                f"input_beats={505*jobs} output_beats={2*jobs} b={1 if jobs==1 else 3} "
                f"core_before_b={jobs} early_status_checks={jobs} start_stall_reads=1 "
                f"macro_compute={16667*jobs} csr=28000")

    def test_exact_job_evidence(self):
        for jobs in (1,2): self.assertTrue(runner.job_evidence(self.marker(jobs),jobs))

    def test_missing_ordering_witness_fails(self):
        for field in ("core_before_b","early_status_checks","start_stall_reads"):
            self.assertFalse(runner.job_evidence(self.marker().replace(field+"=1",field+"=0"),1))

    def test_duplicate_missing_and_wrong_counts_fail(self):
        self.assertFalse(runner.job_evidence("",1))
        self.assertFalse(runner.job_evidence(self.marker()+"\n"+self.marker(),1))
        for before,after in (("matched=1","matched=0"),("input_beats=505","input_beats=504"),
                             ("output_beats=2","output_beats=3"),("b=1","b=0"),
                             ("macro_compute=16667","macro_compute=0")):
            self.assertFalse(runner.job_evidence(self.marker().replace(before,after),1))

    def test_quoted_assets_and_jobs(self):
        cmd=runner.simulation_command(Path("xsim.bat"),Path("with spaces/assets"),7,2)
        self.assertIn('"ABI2_FIXTURE_DIR=with spaces/assets"',cmd)
        self.assertIn('"ABI2_W3_JOBS=2"',cmd)
        self.assertIn("w3_snapshot",cmd)
        cmd=runner.simulation_command(Path("xsim.bat"),Path("assets"),1,1,True)
        self.assertIn('"UVM_TESTNAME=abi2_uvm_w3_portal_zero_strobe_test"',cmd)

    def test_portal_characterization_must_be_complete(self):
        marker=("ABI2_W3_PORTAL_CHARACTERIZATION metadata_cases=6 extra_accepted=0 "
                "extra_dma_reads=0 extra_dma_writes=0 model_republished=1")
        rows="\n".join(f"addr={0x808+4*i:03x} WSTRB=0 data_unchanged=1 STATUS_before=190 "
                       "STATUS_after=100 START_response=SLVERR" for i in range(6))
        self.assertTrue(runner.portal_evidence(marker+"\n"+rows))
        self.assertFalse(runner.portal_evidence(marker))
        self.assertFalse(runner.portal_evidence(marker+"\n"+rows.replace("addr=808","addr=804")))
        self.assertFalse(runner.portal_evidence(marker+"\n"+rows+"\n"+marker))

    def test_inventory_contains_real_dut_and_reference(self):
        filelist=ROOT/"tb/v1/abi2_uvm/w3/files.f"
        sources=[ROOT/s for s in filelist.read_text().splitlines() if s and not s.startswith("#")]
        tb=ROOT/"tb/v1/abi2_uvm"
        rows=source_inventory(sources,[ROOT,tb,tb/"pkg",tb/"agents/memory",tb/"tests/memory",
                                     runner.DEFAULT_BIN.parent/"data/system_verilog/uvm_1.2"])
        names={Path(r["path"]).name for r in rows}
        for name in ("abi2_kws_axi_top.sv","abi2_kws_core.sv","abi2_cim_macro_model.sv",
                     "abi2_uvm_w3_actual.svh","abi2_uvm_fixture_reference.svh",
                     "abi2_uvm_memory_agent.svh","abi2_uvm_w3_sequences.svh"):
            self.assertIn(name,names)
        self.assertNotIn("abi2_uvm_csr_top.sv",names)

    def test_d04_requires_all_addresses_and_nonzero_masks(self):
        marker=("ABI2_D04_CHECKED zero_valid=6 nonzero_invalidates=90 zero_invalid=90 "
                "rejected_starts=90 no_republish_before_job=1")
        rows="\n".join(f"addr={0x808+4*i:03x} WSTRB=0 data_unchanged=1 STATUS=190" for i in range(6))
        masks="\n".join(f"addr={0x808+4*i:03x} mask={m:x} same_data=1 invalidated=1 "
                        "empty_kept_invalid=1 START=SLVERR" for i in range(6) for m in range(1,16))
        log=marker+"\n"+rows+"\n"+masks
        self.assertTrue(runner.metadata_noop_evidence(log,1))
        self.assertTrue(runner.metadata_noop_evidence(log+"\n"+log,2))
        for broken in (marker,log+marker,log.replace("addr=808","addr=804"),
                       log.replace("mask=f","mask=0"),log.replace("STATUS=190","STATUS=100")):
            self.assertFalse(runner.metadata_noop_evidence(broken,1))
        cmd=runner.simulation_command(Path("xsim.bat"),Path("assets"),1,1,metadata_noop=True)
        self.assertIn('"UVM_TESTNAME=abi2_uvm_w3_metadata_noop_test"',cmd)

    def test_d04_baseline_changes_only_approved_csr(self):
        import json
        old=json.loads((ROOT/"docs/verification/abi2_verification_baseline.json").read_text())
        new=json.loads((ROOT/"docs/verification/abi2_verification_baseline_d04.json").read_text())
        old_files={e["path"]:e for e in old["files"]}
        new_files={e["path"]:e for e in new["files"]}
        self.assertEqual(old_files.keys(),new_files.keys())
        self.assertEqual([p for p in old_files if old_files[p]!=new_files[p]],
                         ["rtl/v1/abi2_axi/abi2_kws_csr.sv"])
        # Historical D04/D07 snapshots remain immutable. Current D10 also
        # changes DMA; its test verifies the exact delta and all current hashes.
        for p,e in new_files.items():
            if p not in ("rtl/v1/abi2_axi/abi2_kws_csr.sv","rtl/v1/abi2_axi/abi2_axi_dma.sv"):
                self.assertEqual(runner.sha256_file(ROOT/p),e["sha256"])


if __name__=="__main__": unittest.main()
