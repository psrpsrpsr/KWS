"""W2 host checks: inventories and precise negative policy, not RTL tests."""
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import run_abi2_uvm_w2 as runner


def log_for(checker=None, pending=0):
    return ((f"UVM_ERROR file.sv(1) @ 0: test [ {checker} ] mismatch\n".replace('[ ', '[').replace(' ]', ']') if checker else '')
            + f"ABI2_UVM_RESULT suite=w2 checks=100 observed=200 pending={pending}\n"
            + f"UVM_ERROR : {int(checker is not None)}\nUVM_FATAL : 0\n")


class W2RunnerTests(unittest.TestCase):
    def test_batch_loader_plusargs_are_quoted(self):
        for variant in runner.NEGATIVES:
            cmd = runner.simulation_command('xsim.bat', 'w2', 7, variant)
            self.assertEqual(cmd[-1], f'"ABI2_W2_NEGATIVE={variant}"')
        cmd = runner.simulation_command('xsim.bat', 'w2csr', 1)
        self.assertEqual(cmd[-1], '"UVM_TESTNAME=abi2_uvm_w2_csr_test"')
        with self.assertRaises(ValueError):
            runner.simulation_command('xsim.bat', 'w2csr', 1, 'byte')

    def test_every_negative_requires_exact_checker(self):
        for variant, checker in runner.NEGATIVES.items():
            with self.subTest(variant=variant):
                log = log_for(checker)
                verdict = runner.evaluate_uvm(log, 0, 'w2')
                self.assertFalse(verdict['passed'])
                self.assertTrue(runner.expected_rejection(log, verdict, checker))
                self.assertFalse(runner.expected_rejection(log, verdict, 'OTHER'))

    def test_negative_cannot_waive_pending_timeout_or_tool_failure(self):
        for log, code, timeout in [(log_for('W2_JOB_BYTE', 1), 0, False),
                                   (log_for('W2_JOB_BYTE'), 1, False),
                                   (log_for('W2_JOB_BYTE'), 0, True),
                                   (log_for('W2_JOB_BYTE')+'ERROR: broken tool\n', 0, False)]:
            verdict = runner.evaluate_uvm(log, code, 'w2', timeout)
            self.assertFalse(runner.expected_rejection(log, verdict, 'W2_JOB_BYTE', timeout))

    def test_extra_checker_and_missing_normal_run_marker_fail(self):
        log = log_for('W2_JOB_BYTE')+'UVM_ERROR @ 0: test [W2_JOB_ADDR] mismatch\n'
        verdict = runner.evaluate_uvm(log, 0, 'w2')
        self.assertFalse(runner.expected_rejection(log, verdict, 'W2_JOB_BYTE'))
        self.assertFalse(runner.evaluate_uvm('UVM_ERROR : 0\nUVM_FATAL : 0\n', 0, 'w2')['passed'])

    def test_recursive_inventory_contains_all_new_components(self):
        filelist = runner.TB / 'w2/files.f'
        sources = [ROOT / line for line in filelist.read_text().splitlines() if line]
        # UVM macro include uses the existing verified simulator installation.
        uvm_dir = runner.DEFAULT_BIN.parent / 'data/system_verilog/uvm_1.2'
        if not (uvm_dir/'uvm_macros.svh').is_file():
            self.skipTest('XSim UVM include unavailable')
        inventory = runner.source_inventory(sources, [ROOT, runner.TB, runner.TB/'pkg', uvm_dir])
        names = {Path(entry['path']).name for entry in inventory}
        self.assertTrue({'abi2_uvm_job_types.svh', 'abi2_uvm_config_collector.svh',
                         'abi2_uvm_job_scoreboard.svh', 'abi2_uvm_w2_selftest.svh'} <= names)
        self.assertNotIn('abi2_kws_axi_top.sv', names)  # Honest component-only scope.
        self.assertTrue(all(len(entry['sha256']) == 64 for entry in inventory))

    def test_bad_arguments_do_not_create_build_directory(self):
        for args in (['--seed', '-1'], ['--stage-timeout', '0'], ['--negative', 'unknown-name'],
                     ['--suite', 'w2csr', '--all-negatives']):
            with self.subTest(args=args), patch.object(sys, 'argv', ['w2', *args]), \
                    patch.object(Path, 'mkdir') as mkdir:
                with self.assertRaises(SystemExit) as caught:
                    runner.main()
                self.assertEqual(caught.exception.code, 2)
                mkdir.assert_not_called()

    def test_distinct_component_and_dut_scopes(self):
        component_manifest, component_sources, component_top = runner.suite_sources('w2')
        dut_manifest, dut_sources, dut_top = runner.suite_sources('w2csr')
        self.assertEqual(component_top, 'abi2_uvm_w2_selftest_top')
        self.assertEqual(dut_top, 'abi2_uvm_w2_csr_top')
        self.assertIn(ROOT/'rtl/v1/abi2_axi/abi2_kws_axi_top.sv', dut_sources)
        self.assertNotIn(ROOT/'rtl/v1/abi2_axi/abi2_kws_axi_top.sv', component_sources)
        self.assertEqual(len(dut_sources), len(set(dut_sources)))
        self.assertTrue(all(p.is_file() for p in [component_manifest, dut_manifest, *component_sources, *dut_sources]))


if __name__ == '__main__':
    unittest.main()
