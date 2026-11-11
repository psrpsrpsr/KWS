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
