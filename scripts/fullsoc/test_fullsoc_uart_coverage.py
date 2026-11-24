"""Exercise acceptance failure modes without invoking a simulator."""
import unittest

from check_uart_csv import HEADER, verify
from summarize_coverage import EVENTS, observed_hits


class UartAcceptanceTests(unittest.TestCase):
    def test_restart_requires_fresh_header_and_exact_class_scores(self):
        class TextArtifact:
            def __init__(self, content):
                self.content = content

            def read_text(self, encoding):
                self.content.encode(encoding)
                return self.content

        gold = TextArtifact("80 ff 00 7f " + "00 " * 8)
        stream = b"BEGIN,1,1\r\n" + HEADER + b"\r\n100,1,-128,-1,0,127,0,0,0,0,0,0,0,0\r\n"
        log = ("FULLSOC_BOOT 1\n# [UART]: 100,1,CPU_RECORD 1 t=100\n# -123CPU_SESSION_DONE 1\n"
               "FULLSOC_UART_PAD_PASS bytes=%d lines=3\n"
               "FULLSOC_UART_DMA_PASS bytes=%d queue_peak=3 effective_baud=114841\n"
               "FULLSOC_BOOT 2\nCPU_RECORD 1 t=200\nCPU_SESSION_DONE 1\n"
               "FULLSOC_UART_PAD_PASS bytes=%d lines=6\n"
               "FULLSOC_UART_DMA_PASS bytes=%d queue_peak=3 effective_baud=114841\n"
               ) % (len(stream), len(stream), len(stream) * 2, len(stream))

        def audit(raw):
            capture = TextArtifact("".join("%02x\n" % byte for byte in raw))
            return verify(capture, gold, log, 1, 2)

        self.assertEqual(audit(stream + stream)["records"], 2)
        with self.assertRaisesRegex(ValueError, "data differs"):
            audit(stream + stream.replace(b"-128", b"128"))
        with self.assertRaisesRegex(ValueError, "BEGIN identity"):
            audit(stream + stream.split(b"\r\n", 1)[1])
        with self.assertRaisesRegex(ValueError, "BEGIN identity"):
            audit(stream)

    def test_coverage_requires_every_bin_report_and_a_completed_publish(self):
        base = "\n".join("# FULLSOC_COV %s %d" % (name, int(name == "PUBLISH")) for name in sorted(EVENTS))
        self.assertEqual(observed_hits(base)["PUBLISH"], 1)
        for invalid in (base + "\n# FULLSOC_COV PUBLISH 1", base.split("\n", 1)[1],
                        base.replace("PUBLISH 1", "PUBLISH 0")):
            with self.assertRaises(ValueError):
                observed_hits(invalid)


if __name__ == "__main__":
    unittest.main()
