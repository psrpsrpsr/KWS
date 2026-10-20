# Fixed-point KWS frontend: local RTL

Selected software model: `hw_qat_e2e_w8a8/deploy_best.pth` (SHA256 `815afd99…`).
This directory is separate from the production ABI2 core and AXI wrapper.
The local hardware sequencer validates five canonical descriptors and schedules all 101 frames after one START. The local top owns operator dispatch and memory-port switching. G3-A adds an AXI64 master for PCM loading and feature writeback; G3-C adds an independent FE AXI-Lite/CSR endpoint. The standalone chain test drives FE and NPU through their respective AXI-Lite endpoints and transfers the actual FE output through shared memory. A unified hardware START/scheduler and FE/NPU arithmetic sharing are not implemented.

Implemented blocks:

| Module | Contract |
|---|---|
| `kws_fe_mul32` | signed/unsigned 32×32→64; four register stages, tagged, stall/flush |
| `kws_fe_shared_mul` | four serial operator clients share one mul32; returned owner tags, up to four beats, drain before retirement |
| `kws_fe_rne_sat` | signed64 RNE shift0..63, sat8/16/32; four register stages |
| `kws_fe_sram_sp` | single-port synchronous storage, tagged read/write response, one outstanding |
| `kws_fe_sample_store` | preloaded PCM16 SRAM + fixed serialized Hamming ROM; ownership lock |
| `kws_fe_pcm_ring` | optional 1024×16 absolute-index/generation PCM service; future-data wait, frame retirement release, cancellation drain |
| `kws_fe_frame_win` | one frame, 480 window operations +32 zeros, 512 acknowledged complex writes |
| `kws_fe_fft_butterfly` | four mul32 beats, full-width RNE15 rotation, final sat32; one butterfly in flight |
| `kws_fe_fft512` | nine DIT stages, 512 complex values, tagged ping-pong memory service; one frame |
| `kws_fe_energy_mac` | exact POWER square-sum or 64×15 Mel multiply-accumulate; two mul32 beats, range error |
| `kws_fe_power_mel` | POWER257 and sparse MEL493 commands; acknowledged INT64 writes and per-command accumulator clear |
| `kws_fe_log_quant` | fixed epsilon, exponent/mantissa LUT, Q20 log, frozen M/S, RNE and sat8 |
| `kws_fe_log_frame` | 40 Mel word reads and 40 acknowledged INT8 byte writes at offset 40*frame+band |
| `kws_fe_sequencer` | complete canonical program validation, fixed-profile metadata, 505 operator retirements, job lifecycle |
| `kws_fe_local_top` | ordered PCM preload by default; optional `STREAM_PCM=1` ring integration; operator instances, tagged external SRAM service, full-feature publication |
| `kws_fe_axi_job` | preflight, 4000 PCM AXI64 reads, PCM16 unpack, 505 feature AXI64 writes, B-retired publication and poison recovery |
| `kws_fe_axi_top` | standalone AXI master + local FE engine; five logical banks, one shared scratch SRAM and independent feature SRAM by default, two-scratch/private comparison parameters; local descriptor configuration |
| `kws_fe_csr` | fixed descriptor initialization, address/epoch snapshot, START/ABORT, held results and separate IRQ acknowledgement |
| `kws_fe_axil_top` | reused ABI2 AXI-Lite adapter + FE CSR + FE AXI64 top; independent of the NPU CSR |
| `kws_fe_axi_stream_job` | optional ring transport; whole-burst credit, 257-sample early START, independent DMA/core/result ownership, complete DMA validation before successful writeback |
| `kws_fe_axi_stream_top` | optional streaming AXI master + ring-backed local FE + default single scratch and independent feature SRAM; separate entry point |
| `kws_fe_axil_stream_top` | FE CSR/AXI-Lite endpoint around the optional streaming AXI top; default preload deployment is not silently replaced |

The current local top defaults to `SHARE_MUL=1`: FRAME_WIN, FFT, POWER/Mel and log use one physical mul32 service. Leaf operators retain `EXTERNAL_MUL=0` for standalone/private operation, and `SHARE_MUL=0` preserves the local-top comparison configuration. The multiplier uses four 16×16 partial products with unchanged four-register latency and II=1. No sharing with the production NFU/post-op is implemented or claimed. The fixed window/log RNE paths remain separate.

PCM and workspace data arrays use synchronous, unreset RAM templates; only transaction ownership is reset. The internal 40×64 Mel accumulator uses one synchronous port, preserving term order and using existing states for prefetch. Log uses exact 256×20-bit base and 4096×12-bit delta tables derived from the unchanged canonical mantissa table, plus the exponent-bias ROM. Reads and the two registered additions reuse NORMALIZE/ROM/LOG_SUM; normal/invalid latency stays 21/2 cycles. The single-transaction FFT butterfly reuses two full-width work registers across numerator, magnitude, rounding and sign restoration; its existing state sequence and 15-cycle latency remain unchanged. These October 13 resource changes have revision-specific snapshot evidence; current acceptance must be taken from the associated run report, not inferred from this module inventory. Vivado post-synthesis measurements are exploratory FPGA mapping results, not ASIC signoff.

The current implementation also separates private iteration-word updates and FFT/POWER/Mel/LOG response-data capture from the long cancellation decision. It does not delay ABORT: the original FSM/error checks still determine whether any arithmetic or memory request may be issued. Rejected-response data is overwritten before reuse and never published as a valid result. The unsuccessful additional Mel LOOKUP/FRAME result-gating experiment was reverted. `build/kws-fe-sta/20261013-122516-7289132f` is the qualified pre-ring measurement baseline, not the latest streaming measurement. Current streaming control changes additionally precompute the next read burst without changing the owned ARLEN, mask zero-strobe WDATA from private pack storage, and use a dedicated same-edge CSR ABORT decode. See the resource/timing contract and dated report for each exact revision and its qualification scope.

Two logical 512×64 banks are selected by the FFT memory service; the FFT engine itself does not instantiate workspace SRAM. The AXI top's current candidate defaults to `SHARE_WORKSPACE=1, SINGLE_SCRATCH=1`, mapping FFT0/FFT1/POWER/Mel into one physical scratch SRAM. Every FFT pair is fully read before either corresponding write, and pairs within a stage are disjoint; POWER overwrites its own already-read index, while Mel finishes all input reads before emitting outputs. Feature memory remains independent. `SINGLE_SCRATCH=0` preserves the earlier two-scratch mapping; `SHARE_WORKSPACE=0` preserves four private scratch banks. These comparison configurations and the FFT leaf interface remain available. New single-scratch acceptance is tracked separately from prior two-scratch results. Logical bounds, tags, request cycles and registered response ownership remain unchanged. The window operator uses a registered reflected address counter without an added cycle.

Detailed current contract: [G2-A contract](../../../spec/frontend/kws_fe_rtl_g2_contract.md).
FFT extension: [G2-B contract](../../../spec/frontend/kws_fe_fft_g2b_contract.md).
POWER/Mel extension: [G2-C contract](../../../spec/frontend/kws_fe_energy_g2c_contract.md).
Log/requant and byte-layout extension: [G2-D contract](../../../spec/frontend/kws_fe_log_g2d_contract.md).
Single-START local hardware job: [G2-E contract](../../../spec/frontend/kws_fe_job_g2e_contract.md).
Current milestone/evidence: [G2-E local job report](../../../output/kws_fe_g2e_local_job_report_20260926.md).
AXI extension: [G3-A contract](../../../spec/frontend/kws_fe_axi_g3a_contract.md).
AXI milestone/evidence: [G3-A report](../../../output/kws_fe_g3a_axi_report_20261003.md).
AXI-Lite interface: [G3-C contract](../../../spec/frontend/kws_fe_control_g3c_contract.md).
Historical control/chain evidence: [G3-C report](../../../output/kws_fe_control_g3c_report_20261012.md).
Resource and timing invariants: [FE resource timing contract](../../../spec/frontend/kws_fe_resource_timing_contract.md).
Current optimization/evidence record: [FE resource and timing report](../../../output/kws_fe_resource_timing_optimization_20261013.md).
PCM ring architecture: [lifetime and commit-frontier design](../../../spec/frontend/kws_fe_pcm_ring_design.md). The final `40a793…` snapshot with segmented log ROM passed full 32-suite closure at seeds 1/7: 64 logical suite/seed pairs, 76 physical positive runs and 27 checker negatives, independently audited in `build/kws-fe-closure-20261013-200543-637292/report.json`. This includes ring, local streaming, diagnostics, integrated streaming AXI/AXI-Lite numerical/tail tests and the old preload interfaces. The default local/AXI entry points still use full preload. Separate `kws_fe_axi_stream_job`, `kws_fe_axi_stream_top` and `kws_fe_axil_stream_top` are available as qualified independent entry points, not silently selected deployment defaults. The PCM→NPU logits `chain` uses the preload top; stream output bytes are independently checked, not a claim of an executed streaming-top→NPU chain. These are standalone SV functional results, not new UVM coverage, recognition accuracy or ASIC signoff. Use the dated evidence report for exact scope and source identities.
The historical `kws_fe_contract_v0_1.md` contains numeric formulas and software descriptor definitions; its retraining prerequisite is superseded by the selected deployment profile.

## Reproduction

For current FE optimization, use immutable-source regression snapshots, which do not protect or modify unrelated parallel UVM files:

```powershell
E:/miniconda/python.exe -B scripts/run_kws_fe_regression.py --suites shared_mul job tail chain --seeds 1 7 --workers 1 --negative
E:/miniconda/python.exe -B scripts/audit_kws_fe_regression.py --reports build/<run-directory>/report.json
E:/miniconda/python.exe -B scripts/test_kws_fe_regression.py
E:/miniconda/python.exe -B scripts/run_kws_fe_sta.py --tops local axil --threads 1
```

The runner records the exact compiled HDL/includes/scripts, frozen model/oracle assets, tool versions, commands, complete marker counts and log hashes. Later workspace edits do not mutate the tested snapshot. Snapshot or fixture drift fails acceptance. Negative tests must fail at their designated checker. Different RTL snapshots remain separate evidence; passing them does not create a single mixed-revision closure.

For a full same-RTL matrix assembled from several run directories, use `scripts/audit_kws_fe_closure.py --reports <report1> <report2> ...`. Its default requires all current suites at seeds 1/7 and all configured checker negatives. It checks the complete FE RTL/include and shared AXI-Lite adapter hashes, not just filenames. Use one XSim worker by default to avoid memory pressure on parallel UVM work.

Current closure additionally checks each suite/seed's validated capability version, so an older test cannot borrow coverage from a newer runner for another suite. Compilation uses a hashed, ordered response file to avoid Windows command-length limits; the auditor still checks every actually compiled source and recursive include against the immutable snapshot.

`workspace_abort` defaults to resource-bounded batching: six independent cancel/recovery cases and a two-case continuous bridge per seed. Each process starts with one reset; the cancel/drain/full-recovery pair itself has no reset/flush. The bridge is POWER first-write cancellation/recovery followed by FFT four-in-flight-multiplies cancellation/recovery. Do not describe separate process pairs as twelve uninterrupted jobs. `--workspace-abort-mode continuous` retains the higher-memory six-case-in-one-process comparison mode. The frozen 177195 baseline's 24-suite/two-seed matrix has 48 logical suite/seed pairs but 60 positive simulator invocations, plus 15 checker-negative invocations. It passed independent closure in `build/kws-fe-closure-20261013-141846-905859/report.json` before the ring candidate was added; that report does not qualify subsequently added/modified RTL.

`files.f` includes the shared service, FE CSR/top and reused `abi2_axil_adapter`. If combining it with another filelist that already contains that adapter, deduplicate identical source paths.

The following historical per-stage workflows remain useful for generating frozen fixtures and reproducing earlier stages; their old whole-workspace protection may reject legitimate parallel UVM edits:

From the workspace root, using the installed Python environment and XSim 2021.1:

```powershell
E:/miniconda/python.exe -B scripts/prepare_kws_fe_rtl.py
E:/miniconda/python.exe -B scripts/run_kws_fe_rtl.py --fixture build/<directory-printed-by-prepare> --seeds 1 7
E:/miniconda/python.exe -B -m unittest tools.test_kws_fe_deployment -v
E:/miniconda/python.exe -B scripts/prepare_kws_fe_fft.py --base build/<G2-A-fixture>
E:/miniconda/python.exe -B scripts/run_kws_fe_fft.py --fixture build/<FFT-fixture> --seeds 1 7 --audit
E:/miniconda/python.exe -B scripts/prepare_kws_fe_energy.py --base build/<FFT-fixture>
E:/miniconda/python.exe -B scripts/run_kws_fe_energy.py --fixture build/<energy-fixture> --seeds 1 7 --audit
E:/miniconda/python.exe -B scripts/prepare_kws_fe_log.py --base build/<energy-fixture>
E:/miniconda/python.exe -B scripts/run_kws_fe_log.py --fixture build/<log-fixture> --seeds 1 7 --audit
E:/miniconda/python.exe -B scripts/prepare_kws_fe_job.py --base build/<log-fixture>
E:/miniconda/python.exe -B scripts/run_kws_fe_job.py --fixture build/<job-fixture> --seeds 1 7 --audit
E:/miniconda/python.exe -B scripts/run_kws_fe_axi.py --fixture build/<job-fixture> --seeds 1 7 --audit
```

The preparation script requires the frozen external training repository/bundles and does not train or run classification accuracy evaluation.
The runner verifies/copies integer fixture files into a unique directory under `build`, validates tool versions, records commands/source hashes and refuses zero-check success. It protects existing ABI2 RTL/UVM files using before/after hashes.
The SV benches are local self-checking tests, not a UVM environment or UVM coverage result.
