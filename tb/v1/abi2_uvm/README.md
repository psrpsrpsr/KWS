# ABI2 SV UVM bring-up

2026-09-16 W3c: [two distinct real inputs and collector tests](../../../output/abi2_uvm_stage_w3c_report.md)
pass, including no reload/reset, reused job ID and real 4 KiB splits. New runners:
`run_abi2_uvm_pair.py`, `run_abi2_uvm_actual.py`, `run_abi2_uvm_address_edge.py`.
D05 is now approved: keep the existing CSR restriction that the exclusive
tensor end must fit in 64 bits. Reference thresholds and boundary tests are
aligned; no RTL change. The W3c report retains pre-approval evidence.

2026-09-16: [W3 actual AXI sample0](w3/README.md) now passes real portal loading,
DMA/logits/guard and final-B/IRQ directed checks. See the [W3 report](../../../output/abi2_uvm_stage_w3_report.md).
D04 is now owner-approved: zero-strobe metadata writes preserve model validity.
CSR and configuration shadow are patched; [directed post-fix verification passed](../../../output/abi2_d04_metadata_noop_report.md). Use the D04 baseline/command in the W3 README. The earlier W3 report
retains pre-fix evidence; M2 is not fully closed. History below retains its
original stage boundaries.

2026-09-15, subsequent W2b: [authenticated sample0 reference binding](w2b/README.md)
is implemented and tested (2 ordinary positives, 17 exact expected rejections).
It reconstructs real fixture bytes from synthetic configuration observations;
it is **not** a DUT AXI inference. See the [W2b report](../../../output/abi2_uvm_stage_w2b_report.md).
W1/W2a source and runners remain unchanged; actual loading/DMA/IRQ integration
is the next stage.

2026-09-15: [W2a configuration snapshots and job ledger](w2/README.md) are now
implemented and tested with a separate runner. The original W1 suites below
remain unchanged. W2a includes component selftests and actual basic-CSR monitor
integration, not valid-model AXI E2E. See the [W2a report](../../../output/abi2_uvm_stage_w2a_report.md).

This is a new, isolated SystemVerilog UVM 1.2 implementation targeting the user's
selected XSim 2021.1 installation. It does not alter production RTL, import test
code into a synthesis filelist, replace the existing legacy UVM environment, or
launch the real-audio regression.

## Current implementation boundary

| Suite | HDL target | What it checks |
|---|---|---|
| probe | abi2_uvm_probe_tb | Actual UVM factory override, virtual interface/clocking, constrained randomization, analysis monitor/checker, objections, non-empty counts and expected failure |
| axil | abi2_uvm_axil_selftest_top | Reusable 12/32-bit UVC against an independent small HDL memory slave; AW/W independence, observed response stages, stalls, strobes, reset/flush, passive observation |
| memory | abi2_uvm_memory_selftest_top | Reusable 64-bit/ID0 reactive memory slave against an independent HDL master; bursts, address/lane preservation, stalls, deep-copy/frozen byte state and reset accounting |
| csr | abi2_uvm_csr_top | Actual abi2_kws_axi_top plus existing physical Macro behavior model; 36 CSR accesses checked through passive monitor events, rejected unconfigured START and no payload/compute side effects |

Suite names identify verification layers, not coverage closure. Neither a UVC
selftest nor the unconfigured CSR test demonstrates a successful NPU job.
Full-model portal loading, accepted-START collector/reference, full-job scoreboard,
final-B/IRQ completion, abort/error recovery and AXI real-audio are subsequent work.
The current memory slave only generates legal responses; W4 fault injection is
not implemented. The approved missing-RLAST limitation remains unchanged in RTL.

## Running

```powershell
python scripts/run_abi2_uvm.py --suite probe
python scripts/run_abi2_uvm.py --suite axil --suite memory --suite csr --stage-timeout 600
python scripts/run_abi2_uvm.py --suite probe --suite axil --suite memory --suite csr --seed 1 --seed 7 --stage-timeout 600
python -m unittest discover -s tools -p test_run_abi2_uvm.py
python -m unittest discover -s tools -p test_audit_abi2_uvm_runs.py
```

Default executable directory is `E:/vivado2021.1/Vivado/2021.1/bin`. The runner
verifies the selected tool version; it does not fall back to another simulator.
`--output-dir` must name a new directory. Otherwise a unique retained directory
is created under `build/abi2-uvm-w1-*`. No old run is deleted. Compilation and
elaboration occur once per suite; each requested seed and negative variant reuses
that snapshot. EDA runs serially with controlled elaboration threads.

Each run retains commands, compile/elaboration/simulation logs and exit codes,
UVM library/tool/input hashes, seeds, timeouts, exact result counters and a JSON
report. A positive result needs a single non-empty `ABI2_UVM_RESULT`, zero pending,
zero UVM error/fatal, no tool errors, successful simulation and unchanged inputs.
An injected negative child remains a failed child; the outer harness passes only
when the intended checker rejects it without unrelated failures. Testbench and
host timeouts do not add a hardware watchdog or modify recovery semantics.

For a failed multi-suite run followed by a targeted repair/rerun, the separate
`scripts/audit_abi2_uvm_runs.py --report <first-report> --report <rerun-report>
--output <new-audit-file>` rechecks current input hashes and actual logs before
selecting unaffected passing suites. A source recorded as changed during its run
is not accepted merely because it was later restored. All failed parent reports
remain failed and retained. This audit requires all four foundation suites; it
does not merge coverage databases or declare the full system testplan closed.

## Component and data separation

For the CSR target the instantiated UVM component hierarchy is:

```text
uvm_test_top                 uvm_test
  agent                     uvm_agent
    seqr                    uvm_sequencer
    drv                     uvm_driver
    mon                     uvm_monitor
  scoreboard                uvm_scoreboard
```

Items, observations, sequences, configuration and expectations are objects, not
child components. The HDL top, interfaces, DUT and Macro model are HDL constructs.
The monitor's `observed_ap` and scoreboard's `observed_imp` are TLM members.
Requests and responses are independently sampled; the checker does not use
driver-returned response fields as actual observations. Future architectural job
prediction remains separate from this control-plane intent/response checker.

The memory UVC's byte store is a `uvm_object`. The reactive driver alone applies
accepted writes to live slave memory; passive observations feed a separate
checker/reference state. Clone/freeze behavior is tested before reuse for NPU
job snapshots. Its active mode builds driver+monitor; passive mode only monitors.

## Sources and acceptance contract

- [System testplan](E:/24212020150/intern/achieve_memory/docs/verification/abi2_w8a8_testplan.md)
- [UVM adaptation plan](E:/24212020150/intern/achieve_memory/docs/verification/abi2_uvm_adaptation_plan.md)
- [Requirement/checker/coverage traceability](E:/24212020150/intern/achieve_memory/docs/verification/abi2_uvm_traceability.md)

SVA and covergroup support/export are probed separately. A toy covergroup's 100%
is only the toy's four bins, never NPU coverage. Observed-event counters are
directed coverage evidence, not fabricated native code coverage percentages.
