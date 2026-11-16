# CDC investigation runners

Run EDA tools on an LSF compute node, not the login node. Invoke from the project
root after sourcing the site's Questa or SpyGlass environment. Each output path
must be new; failed runs are evidence and must not be overwritten.

Questa protocol checks:

```sh
python3 scripts/fullsoc/run_fifo_stress.py --out build/fifo_stress_new
python3 scripts/cdc/run_consumer_negative.py --out build/consumer_negative_new
```

The first command runs 4/8/512-entry FIFOs with four seeds and two mutations.
The second verifies invalid/X input rejection and PCM stall behavior, then
requires the consumer-without-valid mutation to fail with its expected message.
Always inspect diagnostics as well as the OS return code: Questa may return 0
after a SystemVerilog `$fatal`.

SpyGlass structural diagnostics:

```sh
python3 scripts/cdc/run_static.py --scope fifo --out build/fifo_raw_new
python3 scripts/cdc/run_static.py --scope fifo --functional --out build/fifo_functional_new
python3 scripts/cdc/run_static.py --scope session --normalize-port-defaults --functional --out build/session_functional_new
python3 scripts/cdc/run_static.py --scope session --normalize-port-defaults --functional --negative-consumer --out build/session_negative_new
python3 scripts/cdc/run_static.py --scope wrapper --normalize-port-defaults --functional --out build/wrapper_functional_new
python3 scripts/cdc/run_static.py --scope soc --normalize-port-defaults --out build/soc_discovery_new
```

`--functional` holds reset deasserted. It does not validate reset transitions.
`--normalize-port-defaults` changes only the analysis copy, retaining original
files and a transformation/hash manifest. Review all affected instantiations
before claiming equivalence. No command installs a blanket waiver or marks the
FIFO universally safe. The static runner deliberately reports `signoff: false`;
a successful tool exit is not an acceptance result.

The SoC scope uses the production manifest and the digital `pulp_soc` top. It
excludes simulation helpers and pad/FLL source files outside that hierarchy,
records the exclusions, and defines `SYNTHESIS`. It is a discovery configuration:
it explicitly matches `pulpissimo`'s three NPU enables (1), USE_HWPE (0) and
SIM_STDOUT (0), rather than using the different standalone `pulp_soc` defaults.
external ports, generated clocks and operating-mode constraints remain open.

The 2026-11-11 static consumer mutation was **not detected as a new error**.
Baseline and mutant both had 0 Error / 6 Warning. Preserve this negative result;
it prohibits treating that structural configuration as proof of valid gating.
The independent dynamic guard test detects the mutation.

For the real CPU regression, add `--dynamic-clock` to
`scripts/fullsoc/submit_lsf.py`. This changes the actual reference-pad clock at
runtime while keeping the internal I2S divider relationship. It is variable-rate
functional testing, not a fixed-16-kHz accuracy or latency measurement.

See `docs/architecture/kws_fifo_cdc_evidence_r1.md` and the version record for
actual checked runs, boundaries and immutable evidence.

SRAM compatibility and production DFT view (2026-11-16):

```sh
python3 scripts/cdc/run_sram_analysis_check.py --out build/sram_analysis_new
python3 scripts/cdc/run_static.py --scope soc --normalize-port-defaults --sram-analysis-overlay --soc-production-mode --struct-only --out build/soc_production_new
python3 scripts/cdc/classify_report.py build/soc_production_new/cdc/consolidated_reports/pulp_soc_cdc_cdc_verify_struct/moresimple.rpt --out build/soc_production_new/classes.json
```

The SRAM overlay is source-hash locked and supports only `SimInit=none`. It
replaces an unused random-initialization helper, preserving storage and reset
logic. Differential simulation and two negative checks precede static use.
`--soc-production-mode` only disables the two DFT enables tied low by the real
parent and declares JTAG TRST; it does not complete all I2S/peripheral constraints
or equate SYS and PER. Classification includes `ElaborationError`, not just
severity `Error`. Zero blackboxes or successful tool exit is not CDC signoff.

`--optimized-memories` is a separate diagnostic view using the installed tool's
documented `handlememory yes` and `mthresh 4096`. It is not a user waiver or a
change to RTL capacity. Inspect all synthesis/blackbox and CDC diagnostics after
using it. Compare mode changes under the same memory settings. The default keeps
the previous full-expansion settings; never present tool memory optimization as
proof of FIFO protocol safety or functional SRAM equivalence.

`--parent-reset-domains` declares the SYS/PER/SLOW reset inputs' source clocks,
as implemented by the three real parent `rstgen` instances. The installed
SpyGlass `input(1)` documentation explicitly supports this use on reset ports.
The asynchronous reset declarations remain. The cluster reset is not assigned
an invented source domain, and use of a SYS reset in a PER/SER register remains
subject to crossing checks. This option assumes the real parent is connected;
it must not be reused for an unrelated integration without reviewing that parent.
