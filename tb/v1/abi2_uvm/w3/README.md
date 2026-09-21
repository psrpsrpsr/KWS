# W3: real AXI top, sample0 and completion observations

## Configuration/preflight additions (2026-09-20)

`python scripts/run_abi2_uvm_commit_reject.py`: eleven rejected COMMIT cases,
preserved active numerical job, repaired staging/generation and second job.
`python scripts/run_abi2_uvm_preflight.py`: accepted-START illegal opcodes at
descriptor 0/34/68, then a repaired full numerical job. Both DUT suites pass
on D12. [Report and scope](../../../../output/abi2_uvm_config_preflight_report_20260920.md).

## Current D12 evidence (2026-09-20)

Current production baseline is D12. `python scripts/run_abi2_uvm_d12.py`
passes wrong-BID isolation through matching B and coordinated flush recovery.
`python scripts/run_abi2_uvm_d12_regression.py` passes BRESP and both D11
read-side recovery paths on the same RTL. Each case includes the next full
sample0 job. See [D12 report](../../../../output/abi2_d12_fix_report_20260920.md).
The D11 BID decision below is historical and superseded by approved D12.

## Latest D11 evidence and pending BID decision (2026-09-20)

Current production baseline is D11. `python scripts/run_abi2_uvm_d11_fault.py`
and `python scripts/run_abi2_uvm_d11_regression.py` passed one new and three
existing full recovery scenarios. `python scripts/run_abi2_uvm_d11_flush.py`
now additionally passes wrong-RID ownership, common flush with the slave,
and a full same-ID numerical recovery job without model reload.
See [increment and pending BID review](../../../../output/abi2_d11_flush_bid_review_20260920.md).
The DMA-only BID probe describes an unsafe current behavior; it is not an
approved recovery acceptance test. Older baseline defaults below are historical.

## D10 matching late RID (2026-09-20)

Use `python scripts/run_abi2_uvm_d10_regression.py` for the current D10 baseline:
wrong late RID retention plus D03 missing-last and D09 dual-fault regressions.
All three pass on the D10 snapshot, each with one failed job and one complete
checked recovery job, zero UVM errors/fatals and no pending results.
Old runners intentionally retain historical baseline defaults and can fail
baseline checks on current RTL. Do not overwrite old baselines to bypass them.
See [current report](../../../../output/abi2_d10_fix_and_uvm_progress_20260920.md)
for actual results and remaining coverage, not blanket historical PASS reuse.

## D08 configuration flush increment (2026-09-20)

`scripts/run_abi2_uvm_config_flush.py` passes pre-publication, post-publication,
visible-response backpressure and metadata-effect cases. The independent
`scripts/run_abi2_uvm_d08_metadata_guard.py` also passes with legal tensor
addresses and public STATUS readback. Each completes one recovery inference.
`scripts/run_abi2_uvm_d08_selftest.py --all-negatives` checks support components;
`scripts/audit_abi2_uvm_d08.py` independently verifies source-bound reports.
See [D08 report](../../../../output/abi2_uvm_d08_config_flush_report_20260920.md)
for counts and exclusions. `scripts/run_abi2_uvm_dual_fault.py` characterizes
first RRESP error followed by missing RLAST; its PASS is not contract approval.
The user approved first-error retention as D09 on 2026-09-20 (Spec v1.3).
Original reports retain their pre-approval characterization labels; no new run
is implied by approval. Production RTL is unchanged.

## DMA recovery increment (2026-09-17)

Seven new real-DUT scenarios pass on the unchanged D07 RTL: three write-abort
positions, missing RLAST with late-last recovery, RRESP error, BRESP error,
and missing RLAST with common flush. Each includes a subsequent checked job.
See [report](../../../../output/abi2_uvm_dma_recovery_report_20260917.md) for
runner commands, retained failures, exact source-bound results and exclusions.
The flush extension is deliberately limited to quiescent configuration after
the first fault is reported; it fails closed on pending configuration/jobs.
D08 now approves no rollback of already-effective configuration on common flush;
software reconciles readback before reuse/reload. In-flight configuration/COMMIT
flush tests were pending at that stage; see the 2026-09-20 increment above.

## D07 accepted-abort join (2026-09-17)

`python scripts/run_abi2_uvm_d07.py` uses the explicit D07 baseline and one
snapshot for completion-edge abort/recovery, read abort/recovery, compute
abort/recovery and D06 late rejection. The first three are two-job simulations;
the last is one original successful job. Old runners retain their historical
default baseline; pass `--baseline docs/verification/abi2_verification_baseline_d07.json`
explicitly where supported when running them on current RTL.
The old `run_abi2_uvm_abort_race.py` is a historical exploratory reproducer,
not a passing cancellation regression. See [D07 report](../../../../output/abi2_d07_abort_join_fix_report.md).

## Read-burst abort / drain (2026-09-16)

`python scripts/run_abi2_uvm_compute_abort.py --phase read --phase compute --seed 1 --stage-timeout 1200`
selects a first-burst cancellation and the existing compute-phase regression.
The read scenario uses a legal 64-cycle R gap, accepts ABORT after the first
of 16 beats, rejects START while the old burst drains, checks all remaining
bytes/RLAST and the ABORTED result, then runs a full same-ID sample0 job
without reset/reload. The expected first-job read count is fixed by policy.
It does not inject missing-RLAST or close general write/fault/reset recovery.
Add `--read-burst` to the abort collector selftest to exercise both callback
orders and drain-specific byte/RLAST/early-IRQ mutations.
See [read-drain evidence](../../../../output/abi2_uvm_read_abort_report.md).

## Compute abort / recovery (2026-09-16)

`python scripts/run_abi2_uvm_compute_abort.py --seed 1 --stage-timeout 1200`
runs a compute-phase abort after 505 input beats and before any output AW,
then a real complete sample0 job under the same software job ID, without reset
or reload. A dedicated lifecycle component compares the first aborted result;
the second retains the W3 numerical collector/reference/scoreboard checks.
This is not yet a generic burst-drain or reset reconciliation environment.
Collector selftest: `python scripts/run_abi2_uvm_abort_selftest.py --seed 1 --seed 7 --csr-before-irq --all-negatives`.
See [evidence and scope](../../../../output/abi2_uvm_abort_lifecycle_report.md).

`python scripts/run_abi2_uvm_late_abort.py --seed 1 --stage-timeout 1200`
characterizes current SLVERR for ABORT after core completion while final B is
outstanding, then checks the original successful result. The owner approved
retaining this policy on 2026-09-16; see the interface contract spec. The old
report's `late_abort_contract_approved=false` remains historical pre-approval
evidence, not a post-approval rerun or general abort coverage claim.

## Busy configuration and inactive staging (2026-09-16)

`python scripts/run_abi2_uvm_busy_config.py --seed 1 --stage-timeout 1200`
checks 29 rejected protected writes, legal busy inactive-bank staging with
276 word readbacks, unchanged first numerical result, then idle COMMIT to
generation 2 and a second complete numerical job without model reload/reset.
Both jobs use sample0; this does not replace the distinct-input pair test.
See [executed evidence](../../../../output/abi2_uvm_busy_config_report.md).

## D05 address endpoint rule (2026-09-16)

Owner chose to retain CSR RTL: tensor bases are nonzero, eight-byte aligned,
and their exclusive ends (`base + length`) must fit in 64 bits. Reference
`tensor_addresses_legal()` now uses the same rule. The standalone
`run_abi2_uvm_address_edge.py` requires eight reference boundary checks, two
real rejected STARTs without extra DMA, then a fully checked normal sample0.
The reference's legal-neighbor checks are not claims of DUT DMA execution at
those maximum bases. Historical W3c characterization remains pre-approval
evidence; new reports set `address_edge_contract_approved=true`.

## D04 approved regression (2026-09-16)

The owner approved zero-strobe metadata writes preserving model validity.
Use the explicit post-fix baseline; the original baseline and characterization
remain historical pre-fix evidence and are not expected to pass on changed RTL.

```powershell
python scripts/run_abi2_uvm_w3.py --baseline docs/verification/abi2_verification_baseline_d04.json --verify-metadata-noop --jobs 1 --seed 1 --stage-timeout 900
```

The D04 subtype checks all six addresses with all 15 nonzero masks (same-value
writes still invalidate), empty writes while invalid, and rejected STARTs.
It then writes all six addresses with zero strobes while valid and proceeds
directly to the full real numerical job, without another publish or COMMIT.
The ordinary W3 job verdict and exact D04 scenario evidence are both required.
This contract decision does not approve the entire provisional model portal.

The historical commands below target the original baseline. In particular,
`--characterize-portal-zero-strobe` asserts the pre-fix side effect and must not
be used as a passing post-fix regression. W2b's old baseline-pinned runner also
needs a separately reviewed baseline selection before rerunning on D04 RTL.

The HDL top instantiates the current production `abi2_kws_axi_top` and unchanged
N64/M8/R18/ACC24 Macro behavior model. An active AXI-Lite UVC drives real portal
and descriptor writes. The active AXI64 memory UVC serves the NPU DMA. No model
or activation memory is deposited hierarchically and no behavioral core replaces
the production RTL.

## Responsibilities

Components: AXIL agent, memory agent, CSR intent scoreboard, configuration
collector, reset bridge, fixed-fixture reference component, actual job collector,
status monitor and job scoreboard, created under the test. The load/control
sequences, fixture, reference input, live slave memory and transaction objects
are objects, not components. HDL interfaces are not component-tree nodes.

- The sequence loads the full authenticated physical weight/parameter banks and
  LUT, publishes the model, then stages/commits the program. Actual CSR requires
  model publication before program COMMIT. The W2b synthetic order is not used
  as a hardware eligibility oracle.
- CSR intent is compared with passive monitor observations, independent of the
  driver's returned response. The return is only used to stop early on failure.
- The W2 collector derives candidate/accepted requests from the same real AXIL
  monitor. The unchanged W2b reference binds actual accepted configuration to
  the independent fixture, never to DUT DMA result data.
- The memory driver and frozen numerical reference use separate byte objects.
  DMA R is checked against frozen input, but never supplies reference input.
- The actual collector reconstructs output bytes/address from observed AW/W and
  final B, then combines observed CSR success/error/job ID and public IRQ.
  It checks no unexpected DMA, exact contiguous ranges/counts/attributes, output
  strobes, padding via the numerical scoreboard, and completion after final B.
- A separate status monitor samples public busy/IRQ and a **read-only** internal
  core-completion witness. The witness checks join ordering only; it neither
  drives hardware nor supplies numerical expected/actual data.

All monitors use rising-edge #1step samples. Status events are dispatched 1 ps
later, after same-edge AXI callbacks, to avoid ordering races. Only status changes
allocate event objects. The current actual collector supports legal successful
jobs and no mid-job reset; error/drain/flush interpretation remains W4 work.

## Directed scenarios

The normal test loads once, uses a long START BREADY delay and a 512-cycle memory
BVALID delay, and requires evidence of input R before START B handshake,
core completion before output final B, and a CSR read with no early successful
DONE/IRQ. It then checks 505 input beats, 2 output beats, 12 logits+4 padding,
input/output guards, unchanged input memory, final status, IRQ masking/unmasking,
STATUS_CLEAR distinct from IRQ W1C, and idle with zero pending transactions.

`--jobs 2` selects a second same-sample task without reset/reload/COMMIT, reusing
the software job ID with new submission UID and relocated addresses. Its input
and output start at a 4 KiB page's last beat. This option must have its own actual
passing report before continuity or boundary coverage can be claimed; it is not
two different audio inputs.

The separate portal zero-strobe characterization is designed to run after the
normal job test. It observes metadata values, MODEL_VALID/program compatibility,
rejected START and no extra DMA/compute for all six metadata registers. It tests
the *existing* behavior and does not approve it as the ABI contract. Any such
result must be reported separately as requiring owner review, not a waiver of
zero-strobe semantics.

## Execution and limits

```powershell
python scripts/run_abi2_uvm_w3.py --jobs 1 --seed 1 --stage-timeout 900
python scripts/run_abi2_uvm_w3.py --jobs 1 --seed 1 --characterize-portal-zero-strobe --stage-timeout 900
python -m unittest tools.test_run_abi2_uvm_w3
```

Only XSim 2021.1/UVM 1.2 is accepted. Each invocation uses unique retained build
assets, authenticates/recomputes the real sample0 golden, records tool/library/
source hashes and rechecks inputs. The runner requires actual job count,
505/2 beat counts, Macro compute count, ordering witnesses and zero pending;
compile success or a single generic PASS string is insufficient.

Testbench timeouts are not hardware watchdogs. Native system coverage, fault
injection, abort/drain/reset recovery, current-RTL 100-audio, full-regression
closure and ASIC integration are not implied by this directed job test.
