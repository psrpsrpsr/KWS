"""Parser/manifest tests; synthetic rows are never DUT coverage evidence."""
from copy import deepcopy
import unittest
from tools.abi2_kws_execution_coverage import build_manifest, parse


def synthetic_log(manifest, job=42):
    rows = ["ABI2_KWS_EXEC_MAP count=69 total=138", f"ABI2_KWS_EXEC_START seq=1 epoch=1 submission=1 job={job} count=69 model={manifest['model_id']} program={manifest['program_id']} profile=2 generation=1"]
    seq = 1
    for e in manifest["entries"]:
        i = e["descriptor_index"]
        seq += 1
        rows.append(f"ABI2_KWS_EXEC_ACCEPT seq={seq} epoch=1 submission=1 job={job} descriptor={i} tag={i} opcode={e['opcode']} engine={e['engine']} flags={e['flags']} output_count={e['output_count']}")
        seq += 1
        rows.append(f"ABI2_KWS_EXEC_RETIRE seq={seq} epoch=1 submission=1 job={job} descriptor={i} tag={i} error=0 produced={e['output_count']}")
    rows.append(f"ABI2_KWS_EXEC_RESULT seq=140 epoch=1 submission=1 job={job} success=1 error=0 retired=69 cim=19 nfu=50 barriers=44 swaps=20")
    rows += [f"ABI2_KWS_EXEC_HIT id={i} count=1" for i in range(138)]
    rows.append("ABI2_KWS_EXEC_SUMMARY total=138 hit=138 events=138 native=100.0000 starts=1 successes=1 cancelled=0 active=0 pending=0 failures=0")
    return "\n".join(rows)


class TestExecutionCoverage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.manifest = build_manifest()
        cls.log = synthetic_log(cls.manifest)

    def rejected(self, old, new):
        self.assertIn(old, self.log)
        with self.assertRaises(ValueError):
            parse(self.log.replace(old, new, 1), self.manifest)

    def test_frozen_map(self):
        self.assertEqual(self.manifest["total_bins"], 138)
        self.assertEqual(self.manifest["engine_histogram"], {"CIM": 19, "NFU": 50})
        self.assertEqual(sum(e["network_boundary"] for e in self.manifest["entries"]), 17)
        self.assertEqual(self.manifest["entries"][-1]["output_count"], 12)
        self.assertEqual(self.manifest["entries"][67]["output_count"], 32)

    def test_complete_observed_sequence(self):
        result = parse(self.log, self.manifest)
        self.assertEqual((result["hit"], result["total"], result["successful_jobs"]), (138, 138, 1))

    def test_stall_does_not_create_events(self):
        self.assertEqual(parse(self.log.replace("ABI2_KWS_EXEC_RETIRE", "unrelated stall diagnostic\nABI2_KWS_EXEC_RETIRE"), self.manifest)["hit"], 138)

    def test_wrong_retire_job(self):
        self.rejected("RETIRE seq=3 epoch=1 submission=1 job=42", "RETIRE seq=3 epoch=1 submission=1 job=43")

    def test_wrong_retire_epoch(self):
        self.rejected("RETIRE seq=3 epoch=1", "RETIRE seq=3 epoch=2")

    def test_wrong_retire_tag(self):
        self.rejected("tag=0 error=0", "tag=1 error=0")

    def test_wrong_retire_count(self):
        self.rejected("produced=32320", "produced=32319")

    def test_failed_retire(self):
        self.rejected("tag=0 error=0", "tag=0 error=8")

    def test_wrong_opcode(self):
        self.rejected("opcode=1 engine=2", "opcode=2 engine=2")

    def test_wrong_engine(self):
        self.rejected("opcode=1 engine=2", "opcode=1 engine=1")

    def test_wrong_flags(self):
        self.rejected("flags=150", "flags=151")

    def test_wrong_start_program(self):
        self.rejected(f"program={self.manifest['program_id']}", "program=0")

    def test_duplicate_descriptor(self):
        self.rejected("descriptor=1 tag=1 opcode=", "descriptor=0 tag=0 opcode=")

    def test_orphan_retire(self):
        self.rejected("ABI2_KWS_EXEC_ACCEPT seq=2", "ABI2_KWS_EXEC_RETIRE seq=2")

    def test_incomplete_success(self):
        self.rejected("retired=69 cim=19", "retired=68 cim=19")

    def test_native_percent_mismatch(self):
        self.rejected("native=100.0000", "native=99.0000")

    def test_claimed_hit_without_event(self):
        self.rejected("HIT id=0 count=1", "HIT id=0 count=2")

    def test_duplicate_summary(self):
        with self.assertRaises(ValueError):
            parse(self.log + "\n" + self.log.splitlines()[-1], self.manifest)

    def test_missing_summary(self):
        with self.assertRaises(ValueError):
            parse("\n".join(self.log.splitlines()[:-1]), self.manifest)

    def test_wrong_expected_jobs(self):
        with self.assertRaises(ValueError):
            parse(self.log, self.manifest, 2)

    def test_reset_cannot_join_old_retire(self):
        rows = self.log.splitlines()
        rows.insert(3, "ABI2_KWS_EXEC_CANCEL seq=3 epoch=1 submission=1 job=42 pending=1")
        rows[4] = rows[4].replace("seq=3", "seq=4")
        with self.assertRaises(ValueError):
            parse("\n".join(rows), self.manifest)

    def test_nonfinite_native(self):
        for value in ("nan", "inf", "-inf"):
            with self.subTest(value=value):
                self.rejected("native=100.0000", "native=" + value)

    def test_duplicate_map(self):
        self.rejected("ABI2_KWS_EXEC_MAP count=69 total=138", "ABI2_KWS_EXEC_MAP count=69 total=138\nABI2_KWS_EXEC_MAP count=69 total=138")

    def test_wrong_map(self):
        self.rejected("MAP count=69", "MAP count=68")

    def test_missing_map(self):
        self.rejected("ABI2_KWS_EXEC_MAP count=69 total=138", "")

    def test_missing_event_field(self):
        self.rejected("tag=0 error=0", "error=0")

    def test_reset_then_reused_job_id_full_success(self):
        prefix = self.log.splitlines()[:3]
        prefix.append("ABI2_KWS_EXEC_CANCEL seq=3 epoch=1 submission=1 job=42 pending=1")
        rest = self.log.splitlines()[1:]
        import re
        for i, row in enumerate(rest):
            if " seq=" in row:
                row = re.sub(r"seq=(\d+)", lambda m: f"seq={int(m[1])+3}", row)
                row = row.replace("epoch=1 submission=1", "epoch=2 submission=2")
            if "HIT id=0 " in row:
                row = row.replace("count=1", "count=2")
            if "SUMMARY" in row:
                row = row.replace("events=138", "events=139").replace("starts=1", "starts=2").replace("cancelled=0", "cancelled=1")
            rest[i] = row
        result = parse("\n".join(prefix + rest), self.manifest)
        self.assertEqual(result["cancelled_jobs"], 1)
        self.assertEqual(result["bins"][0]["count"], 2)
        self.assertEqual(result["bins"][1]["count"], 1)


if __name__ == "__main__":
    unittest.main()
