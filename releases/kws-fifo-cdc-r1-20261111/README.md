# FIFO / CDC investigation and full-SoC clock variation R1

Immutable evidence for the 2026-11-11 verification iteration. Production RTL and
model assets were not changed by this iteration; hardware batch reset remains 10.

- `evidence.zip`: 7,401 files, 26,445,461 bytes.
- SHA256: `e7f59e1fd04b13fb99470c98a297444c914667df1fd3baafd8e7d3682c21aca3`.
- `manifest.json`: every archived file's size and SHA256.
- `verification.json`: local ZIP CRC, exact membership, size/hash and final dynamic
  acceptance checks passed.
- `summary.json`: original run reports, including failed/exploratory attempts.

Accepted dynamic runs: `fifo_stress_r4_20261111`,
`cdc_consumer_dynamic_r1_20261111`, `cdc_dynamic_smoke_r2_20261111`.
Full SoC: actual CPU/C, 20k real PCM, 24 records, 3 result notifications, 2 terminal
notifications, 327 AXI wait cycles and six reference-clock changes. Simulator log
elapsed time is 651 seconds; the runner measures 652.63 seconds for that command.
The reference clock feeds SYS/PER together: this is not independent full-chip
clock-domain phase sweeping or fixed-16-kHz accuracy testing.

Static reports are **not signoff**. The consumer-without-valid mutation still
produced 0 Error / 6 Warning in structural checking; dynamic validation detects
it. No blanket FIFO abstraction or waiver was approved.

Readable reports:

- [FIFO including reset](reports/fifo_reset_included.rpt)
- [FIFO with reset held released](reports/fifo_functional.rpt)
- [Session functional view](reports/session_functional.rpt)
- [NPU wrapper functional view](reports/wrapper_functional.rpt)
- [Digital SoC discovery](reports/soc_discovery.rpt)

Digital SoC discovery r6 matches parent NPU/HWPE/stdout parameters. It reports
0 Fatal / 2313 Error / 271 Warning, including an unsupported SRAM simulation
initialization function and incomplete domain/mode modeling. These are not 2313
confirmed independent silicon bugs. Earlier r4/r5 explorations did not match all
parent parameters; r5 was terminated intentionally. Keep them as attempts only.

Original source snapshots, normalized analysis copies, tool configuration,
mutants, firmware, fixture and failed runs are preserved in the ZIP. Simulator
libraries and proprietary tool binaries are excluded.
