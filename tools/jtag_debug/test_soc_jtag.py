"""Protocol fixtures and CLI rejection/decoding tests for offline JTAG vectors."""
import argparse
import contextlib
import io
import json
from pathlib import Path
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import soc_jtag as jtag


class ProtocolTests(unittest.TestCase):
    def cli(self, *args):
        return subprocess.run([sys.executable, "-B", str(Path(jtag.__file__)), *args],
                              text=True, encoding="utf-8", stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, timeout=15)

    def test_literal_request(self):
        bits = jtag.Frame(jtag.Op.BUS_WRITE32, 0x10203040, 0x1C000040, 0x89ABCDEF, 1).request_bits()
        self.assertEqual(bits, 0xD6A12101102030401C00004089ABCDEF)

    def test_literal_capture(self):
        value = jtag.Frame.from_tdo(0xD6A12000000000421C00004012345678)
        self.assertEqual((value.op, value.seq, value.address, value.data, value.flags),
                         (0x20, 0x42, 0x1C000040, 0x12345678, 0))

    def test_chain_vectors(self):
        scans = jtag.make_scans(jtag.Frame(jtag.Op.SNAPSHOT, 7), polls=2)
        self.assertEqual([(s.register, s.clocks) for s in scans],
                         [("IR", 10), ("DR", 129), ("DR", 129), ("DR", 129)])
        self.assertEqual(scans[0].tdi, 0x3EA)
        self.assertEqual(scans[1].tdi >> 128, 0)
        vector = scans[1].as_vector()
        reconstructed = sum(bit << i for i, bit in enumerate(vector["tdi_lsb_first"]))
        self.assertEqual(reconstructed, 0xD6A11000000000070000000000000000)
        self.assertTrue(all(s.tdi == 0 for s in scans[2:]))

    def test_probe_chain_order(self):
        scan, = jtag.make_scans(probe=True)
        self.assertEqual((scan.clocks, scan.tdo), (64, 0x50001DB35FFFEDB3))

    def test_capture_rejects_bad_magic_and_bypass(self):
        for bits in (1, 0xD6A11000000000010000000000000000 | 1 << 128, 1 << 129):
            with self.subTest(bits=bits), self.assertRaises(ValueError):
                jtag.Frame.from_tdo(bits)
        self.assertIsNone(jtag.Frame.from_tdo(0))

    def test_unsigned_field_widths(self):
        for frame in (jtag.Frame(256, 1), jtag.Frame(2, -1), jtag.Frame(2, 1, 1 << 32),
                      jtag.Frame(2, 1, 0, 1 << 32), jtag.Frame(2, 1, 0, 0, 256)):
            with self.subTest(frame=frame), self.assertRaises(ValueError):
                frame.request_bits()

    def test_nop_is_all_zero(self):
        self.assertEqual(jtag.Frame(0, 0).request_bits(), 0)
        with self.assertRaises(ValueError):
            jtag.Frame(0, 1).request_bits()

    def test_init_cli_requires_physical_reset_acknowledgements(self):
        self.assertNotEqual(self.cli("send", "init", "--seq", "1").returncode, 0)
        result = self.cli("send", "init", "--seq", "1", "--reset-held", "--trst-cycled")
        self.assertEqual(result.returncode, 0, result.stderr)
        value = json.loads(result.stdout)
        self.assertEqual(value["initial_state"], "RESET_THEN_IDLE")
        self.assertEqual(int(value["scans"][1]["tdi_hex"], 16),
                         0xD6A101000000000100000000494E4954)

    def test_write_cli_requires_ownership(self):
        command = ("send", "bus-write32", "--seq", "2", "--address", "0x1c000040", "--data", "9")
        self.assertNotEqual(self.cli(*command).returncode, 0)
        result = self.cli(*command, "--ownership-confirmed")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((int(json.loads(result.stdout)["scans"][1]["tdi_hex"], 16) >> 96) & 255, 1)

    def test_cli_invalid_combinations(self):
        cases = [
            ("send", "snapshot", "--seq", "0"),
            ("send", "snapshot", "--seq", "1", "--address", "4"),
            ("send", "snapshot", "--seq", "1", "--ownership-confirmed"),
            ("send", "bus-read32", "--seq", "1", "--address", "0x1c000001"),
            ("send", "trace-arm", "--seq", "1", "--data", "16"),
            ("poll", "--polls", "0"),
        ]
        for args in cases:
            with self.subTest(args=args):
                self.assertNotEqual(self.cli(*args).returncode, 0)

    def test_decode_matches_all_request_identity_fields(self):
        capture = "d6a12005000000421c00004000000000"
        result = self.cli("decode", "bus-read32", "--seq", "0x42", "--address", "0x1c000040", capture)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout)["result"], "TIMEOUT")
        result = self.cli("decode", "bus-read32", "--seq", "0x43", "--address", "0x1c000040", capture)
        self.assertEqual(result.returncode, 1)
        self.assertFalse(json.loads(result.stdout)["match"])

    def test_svf_has_exact_lengths(self):
        result = self.cli("send", "snapshot", "--seq", "1", "--format", "svf")
        self.assertEqual(result.returncode, 0)
        self.assertIn("SIR 10 TDI (3EA);", result.stdout)
        self.assertEqual(result.stdout.count("SDR 129"), 2)
        self.assertNotIn("STATE RESET", result.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
