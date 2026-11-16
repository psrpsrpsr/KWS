# V3 SoC merge R1 directed-validation release

This release preserves the implementation and actual directed evidence for SYS-I2S, PER root gating with CU classification, peripheral pruning and SoC JTAG, based on V3 source `0dbc8d66a1456873b03065a434a0bb2a9f432746`. Batch=10, timeout/tail/pressure notification, the result writer, CPU C and numeric model contracts are retained.

**Full CPU/48k gate-on versus gate-off acceptance is NOT completed.** Local XSim compatibility/resource failures are included. Historical Linux PASS reports do not certify this modified RTL. Source upload for a fresh Linux Questa run remains subject to explicit destination authorization; no source was uploaded and no remote Git push was made.

## Contents and verification

- `evidence.zip`: explicit successful, failed and cancelled runs, frozen inputs, firmware provenance, required digital PCM/model/golden inputs and the staged code patch.
- `source_snapshot.zip`: standalone source selections, including newly added files, without simulator binaries/caches or tool telemetry.
- `manifest.json`: every ZIP member, original path, exact bytes and SHA256; outer archive hashes.
- `summary.json`: selection scopes, reported outcomes, exclusions and integrity checks. A failed/cancelled selection is retained as such.
- `verification.json`: successful CRC/member verification and byte-for-byte copy into this release; it is not CPU/physical signoff.

The two archives contain 14,785 members in total. The 16 directed snapshots passed, followed by a final 89-check I2S rerun after EOF-only testbench formatting; JTAG has 85 hardware-testbench checks plus 12 host tests. The 42 protected source files and generated bindings passed audit. Seven prior lifecycle scenarios passed; the additional long subsystem scenario was cancelled and is not counted as PASS. Native 2021.1 full RTL compiled but did not elaborate; an explicit FP helper analysis copy elaborated without CPU execution.

## Recovery

Use local tag `kws-v3-soc-merge-r1-directed-20261116` in a separate checkout, preserving the user's current work. The tag identifies directed evidence only. Run `python tools/check_kws_soc_merge.py --output build/NEW/audit.json` and the binding/manifest checks before new simulation. Restore digital inputs from the fixture/firmware selections in `evidence.zip` into new paths, and verify each selected member against `manifest.json`.

Snapshot roots map as follows: `sources/npu/` to `rtl/kws/`; `sources/soc/` to `soc/pulp_npu_v2/`; `sources/generated/` to `generated/`; `sources/spec/` to `spec/`; `sources/software/` to `sw/`; `sources/scripts/` to `scripts/`; `sources/tools/` to `tools/`; `sources/testbenches/` to `tb/`. Do not extract over an uncommitted checkout. The archived tracked/new-file patch applies to the recorded Git baseline in a separate checkout.

The new filelist ZIP is preserved explicitly; historical filelist ZIPs and prior releases remain unchanged. Source/model/fixture hashes and scope must be rebound for any new execution. FPGA/ASIC clock constraints, physical CDC/RDC/STA, real Macro/pads and power remain separate signoff tasks.
