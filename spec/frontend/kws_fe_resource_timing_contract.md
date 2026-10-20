# FE resource and timing optimization contract

Date: 2026-10-13. Scope: fixed-profile FE RTL and its standalone functional/timing evidence. The checkpoint remains `hw_qat_e2e_w8a8/deploy_best.pth`, SHA256 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`. No retraining, numeric-profile changes, NPU/UVM edits, hardware watchdog, checksum, false paths or multicycle exceptions are part of this optimization.

## Numeric and job invariants

One accepted FE job processes 16000 PCM16 samples into 101 frames and 4040 time-major INT8 bytes. Each frame executes FRAME_WIN, FFT512, POWER257, sparse MEL493 and LOG40, in that order. Keep the canonical descriptors, Hamming/twiddle/Mel/log tables, intermediate widths, overflow detection, RNE/saturation and frozen requant multiplier 1233805362 with shift 47 unchanged.

Memory/tag errors retain precedence over simultaneous soft abort. Offered memory requests are not withdrawn; accepted responses drain before operator retirement. A successful local job retires 505 operators. External feature publication waits for the last AXI B response. Flush cancels ownership/responses but does not undo committed writes or clear data arrays. Missing-RLAST and common-domain reset/flush requirements remain as specified in the G3-A/G3-C contracts.

## Shared multiplication

`kws_fe_local_top` defaults to `SHARE_MUL=1`. `kws_fe_shared_mul` serves four mutually exclusive clients; this is not an arbiter for concurrent operators. `SHARE_MUL=0` retains independent arithmetic services for comparison. Leaf `EXTERNAL_MUL=0` preserves standalone instantiation behavior.

| Client owner | Operator | Accepted multiplies per successful frame |
|---|---|---:|
| 0 | FRAME_WIN | 480 |
| 1 | FFT512, four products per butterfly | 9216 |
| 2 | POWER257 | 514 |
| 2 | MEL493, two products per term | 986 |
| 3 | LOG40 | 40 |

The per-frame sum is 11236 and the full-job sum is 1134836. Requests and responses must conserve these totals. FFT can have four accepted products simultaneously in the four-register, II=1 pipeline. The service retains the owner in each returned tag and routes responses using that tag, not the current opcode. An owner is locked from the first offered request through drain. A full pipeline may replace a retiring beat on the same edge.

Soft abort is handled by the operator and does not flush accepted products. The last response releases the owner on its handshake edge when no request remains offered. Local operator retirement additionally requires zero pending products and an idle service. This does not introduce a normal-path unlock bubble. The window/log RNE instances remain separate; FFT's full-width rotation rounding is not interchangeable with saturating RNE.

Unexpected owner/request combinations diagnose an internal protocol error and block illegal new acceptance while allowing accepted responses to drain. The diagnostic is sticky until common reset/flush and converts a drained operator result to error. Arbitrarily persistent illegal internal request/owner drives are not guaranteed to terminate automatically: use common reset/flush. This diagnostic is not a new externally programmable recovery policy.

## Synchronous data storage

PCM and workspace RAM data/read-register processes have no asynchronous reset. Transaction valid/tag/error controls retain their reset behavior. Accepted-transfer enables exclude reset and flush; invalid-address and write-response masks preserve zero response data without requiring a resettable array. Response data remains stable under backpressure.

The 40×64 internal Mel accumulator has one synchronous port. It is cleared over the original 40 CLEAR cycles for every Mel command. The fixed 493 terms remain bin-major; reordering them by band would change memory and first-error order and is not allowed by this optimization.

| Existing state/edge | RAM operation | Consumer |
|---|---|---|
| CLEAR | Write zero to current band | Next command's clean accumulator state |
| ACC_READ | Read current term's band | Later MAC request |
| COMMIT | Write the validated MAC result | Following terms / final output |
| NEXT after term 492 | Read band 0 | First Mel write request |
| Successful WAIT_WRITE response, band less than 39 | Read next band | Following Mel write request |

No simultaneous read/write or read-during-write mode is relied upon. Error or cancellation suppresses prefetch; band 39 never reads address 40. A stalled write keeps the same read register, data, address and tag. Last-term COMMIT precedes the band-0 read. The state encoding, all 493 input reads followed by 40 output writes, tag sequence and operation latency remain unchanged.

RAM address/write-data decode depends on local state, not the long same-cycle AXI-Lite ABORT path. Reset, flush, cancel and ABORT inhibit only the RAM enable/write-enable. This is not a delayed ABORT: the original edge still inhibits the access. A positive known-true enable condition also inhibits access when ABORT is unknown in simulation. An unused decoded address may be 40 while enable is zero; there is no access to band 40. No RAM read-during-write behavior is assumed.

## Registered window address generation

The frame operator stores a 14-bit PCM address and direction instead of recomputing reflection from a signed numerator on every sample request. Initial addresses are 256 for frame 0, 96 for frame 1 and `frame*160-256` for later frames. The counter turns from 0 to 1, or from 15999 to 15998, on the same existing NEXT_SAMPLE edge. It advances for padding indices too, keeping all 512 address values per valid frame identical to the original formula, although only the first 480 samples are read. Invalid frame numbers 101–127 are still rejected without a memory access.

Stalls do not advance the address. ABORT and flush retain their previous request/drain rules. No pipeline stage or extra arithmetic truncation is introduced. The dedicated AGU unit checks all 101×512 addresses, four reflection turns, invalid frames, padding, cancellation and recovery using the original mathematical address expression. Its zero-PCM mock endpoints make it an address/control test, not a substitute for the nonzero full window regression.

## Synchronous log ROM and butterfly work registers

The log mantissa and exponent-bias tables are read into the original data registers by a pure posedge process. The existing ROM state still occupies the same cycle, followed by LOG_SUM; a normal scalar response remains 21 cycles without stalls and an invalid input remains 2. Table constants, addresses, signedness and tags are unchanged. The read process retains the original negative reset/flush guard rather than replacing it with a positive `active` gate; no soft-ABORT gate is introduced into log_quant. Known 0/1 reset is the external contract. Event-level equivalence for arbitrary asynchronous transitions of reset into X is not claimed.

The FFT butterfly processes one transaction at a time. Its real/imaginary rotation work words are each 64 bits and are reused only after the previous value's last consumer:

| State just executed | New work-word interpretation |
|---|---|
| SUM | Signed 64-bit numerator bit pattern |
| MAGNITUDE | Unsigned 64-bit magnitude; original sign captured separately |
| ROUND | Unsigned full-width RNE15 quotient |
| SIGN | Restored signed 64-bit rotation bit pattern |

ADD explicitly casts the words to signed before the unchanged even ± rotation operations. SATURATE still follows ADD; no early saturation, range-based narrowing, special unity-twiddle bypass or state merging is allowed. All existing 64-bit modular arithmetic, including the minimum-negative bit pattern, is preserved. The no-stall butterfly latency remains 15 cycles. Output backpressure and common reset/flush retain their previous behavior.

This is register-lifetime sharing, not a higher-throughput pipeline. The measured FPGA trade is 356 fewer FF with about 130 more LUT; the local FFT data path gains combinational selection and loses approximately 1ns of setup margin, but remains above the whole local design's worst path at the measured 10ns constraint. Do not describe the change as a free area/timing improvement or as an ASIC area result.

## Private data capture versus cancellation control

In FFT NEXT, the recurrence for half, step, butterfly, base, k and twiddle no longer depends on ABORT. NEXT is reached only after the second write response retires. A cancellation may therefore change these 52 private bits on its terminating edge, but still selects RESULT on that same edge. State, status, stage, source bank and result-bank publication retain the original cancellation logic. RESULT issues no memory or butterfly request, and the next accepted command initializes all six iteration words. Successful transactions keep the exact original cycle sequence. Preserve the nested final-stage conditional rather than changing its four-state branch behavior.

FFT WAIT_A/WAIT_B, POWER/Mel WAIT_READ and LOG WAIT_READ capture the presented data whenever their original response-valid condition holds. Error/tag and cancellation checks still determine whether the FSM may advance to its arithmetic-issue state. Data captured from a rejected response is private and cannot be consumed by a valid butterfly/MAC/quantization request; the next valid read replaces it before use. ACK_A/ACK_B do not capture FFT operands. Reset/flush, response handshakes, error-over-abort precedence, output-valid timing and held DONE payload are unchanged. Equality of invalid internal data after cancellation is intentionally not an interface requirement.

Verification includes all existing error/tag-plus-ABORT cases and no-reset numerical recoveries. The corresponding rejected read payloads are additionally poisoned with X at the DUT input: four FFT cases, four POWER/Mel cases and two LOG cases per seed. A passive guard forbids even an unaccepted arithmetic request through DONE retirement, requires the error status and counts the subsequent full golden recovery. This is a targeted rejection/stale-data check, not a claim of general X-propagation signoff. Five FFT NEXT cancellation cases cover increment, group rollover, two stage boundaries and final completion collision. Four FRAME NEXT_SAMPLE cases at indices 479/480/510/511 cover padding and final completion; the production FRAME RTL remains unchanged after its unsuccessful timing experiment.

The attempted additional extraction of Mel LOOKUP fields and FRAME result/padding data was reverted: the measured internal setup slack fell from +0.726ns to +0.615ns for six fewer LUTs. Do not report an unretained experiment as a current optimization or use its constraints/results as the accepted revision's timing evidence.

## Workspace lifetime sharing and response ownership

`kws_fe_axi_top` defaults to `SHARE_WORKSPACE=1, SINGLE_SCRATCH=1`. The logical memory interface remains five banks with the original widths, limits and tags. The current single-scratch candidate uses two physical workspace/feature memories; the already tested two-scratch comparison mode is `SHARE_WORKSPACE=1, SINGLE_SCRATCH=0`. Its evidence does not automatically qualify the new mode. PCM and the internal Mel accumulator remain separate.

| Logical bank | Logical words × width | Single scratch | Two-scratch comparison |
|---|---:|---|---|
| FFT bank 0 | 512 × 64 | A, 512 × 64 | A, 512 × 64 |
| FFT bank 1 | 512 × 64 | A | B, 512 × 64 |
| POWER | 257 × 64 | A | A |
| Mel output | 40 × 64 | A | B |
| Feature | 4040 × 8 | Independent feature memory | Independent feature memory |

Sharing is safe only under the canonical serial schedule. FRAME writes all 512 locations including padding. For every FFT butterfly both read responses retire before either corresponding address is overwritten. In each stage the 256 address pairs partition all 512 words; the last write response retires before the next stage. Thus logical source/destination bank changes need not select physically distinct arrays. POWER reads a complete complex word and retires its same-index output write before advancing. Mel consumes all 493 POWER terms, including repeated bins, before writing any of its 40 outputs; its internal accumulator remains separate. LOG reads those outputs and writes independent feature storage. The next frame fully initializes scratch again.

The original G2-B leaf-level two-bank interface and standalone tests remain unchanged. Single-scratch operation is an explicit integration mapping, not a redefinition of that interface. In the comparison mode, FFT ends in B, POWER overwrites A, and Mel overwrites B as before. Aborted work is not resumed at an arbitrary operator: a new complete job starts from FRAME and reinitializes scratch storage. Retained PCM and previously committed feature bytes are not aliased with scratch.

Scratch allocation decreases from 84544 to 65536 data bits in the two-scratch mode, then to 32768 in the single-scratch mode (51776 bits / 6472 bytes saved from private storage). This is logical storage, not a claim that ASIC area falls in the same proportion. `SHARE_WORKSPACE=0` retains four private scratch banks plus the feature bank and ignores `SINGLE_SCRATCH`. Logical scratch bank names are an operator contract, not independently retained externally addressable memories in shared mode.

POWER addresses ≥257 and Mel addresses ≥40 must still return the original tagged error and zero data and must never write any physical alias. The implementation maps these requests to address 512 of the 512-word adapter using its full 12-bit address, not a truncated 9-bit wraparound address. Bounds/tag errors do not consume a second transaction or add a response cycle.

The router latches a five-bit one-hot logical owner on an accepted core request and keeps it through response backpressure. Response data/tag/error are selected by this registered owner, never the current request bank. With shared storage, four (single-scratch) or two (comparison) logical `mvalid` aliases may reflect the same single physical response; these are not multiple outstanding transactions. Only the registered owner can consume that response. Feature memory switches between the local core and transport only after drain, as before.

Flush/reset cancel response ownership, not already committed writes. Workspace units use independent physical shadows and check alias visibility, all logical bounds, rejected-write non-corruption, stalled response stability, reset/flush persistence and feature handoffs. The single-scratch test additionally tracks remaining consumers and rejects overwrite before the last read response, including the two-operand FFT barrier. Its token-valued FFT schedule is explicitly not a numerical FFT oracle; a read-only lifetime observer on real core memory traffic and complete PCM/INT8/AXI-chain regressions are also required for the default shared configuration.

POWER/Mel NEXT and accepted WAIT_WRITE also update private index/out words
without waiting for error/cancel classification. WAIT_WRITE retains response
valid qualification, so the old address/tag remains stable for its entire
owned transaction. NEXT still uses the original terminal-index and nested op
branches. FSM/status, RAM prefetch inhibition, error-over-cancel priority and
all offered requests remain unchanged. The next command initializes both
words. Targeted POWER NEXT255/256 cancellation tests require the completed
512/514 memory transactions and 256/257 writes, no successor request/MAC,
and a full nonzero 257-word recovery without reset/flush. Existing Mel
last-term and output-band cancellation/error/RAM-boundary tests also apply.

## Lossless segmented log ROM

The fixed 4096-entry, 20-bit mantissa table remains the canonical numeric
source. Elaboration derives `base[s]=M[16*s]` for 256 segments and
`delta[i]=M[i]-base[i/16]` for 4096 entries. All current differences are in
0..3833; the 12-bit delta is exact, not interpolation or reduced precision.
Any future table change must revalidate every entry and the unsigned delta
bound against the canonical table, as well as the frozen Q20/INT8 golden.

NORMALIZE captures the index and performs synchronous base and exponent-bias
reads. ROM reads delta and registers the signed32 bias+zero-extended-base
sum. LOG_SUM adds the zero-extended delta. The state enumeration, request and
response edges, private-multiplier no-stall 21-cycle latency and 2-cycle
invalid-input path remain unchanged. Both intermediate and final sums fit
signed32 for all frozen table/bias combinations. Independent unreset payload
registers preserve ROM inference; reset/flush invalidate ownership, and a new
accepted request overwrites every dependent value before publication.

The table's logical payload decreases from 81920 to 54272 bits, at the cost
of additional arithmetic and registers. This is not a proportional ASIC area
claim. Qualification requires the original full-index/full-Q20 tests,
state-by-state reset/flush recovery, shared-multiplier integrated jobs, and
same-constraint timing that includes RAM address/enable endpoints. The
early base address depends on NORMALIZE's shift; it must not be omitted from
the timing review. Do not assume a passing integer reconstruction proves
RTL timing, four-state formal equivalence, or complete task recovery.

## Streaming transport private storage and ABORT decode

The optional stream transport uses three private read-burst plan words while
the original last-R PCM lanes drain. Current `read_len_q` continues to own the
accepted burst and its RLAST checks; a future plan cannot reserve credit or
change ARLEN before all four PCM lanes retire. CHECK replaces the initial
plan. Lane0/1 predictions may recompute while PCM ready is low because their
inputs stay stable; the real FSM and lane/address counters still require the
actual handshake. Lane1 is only reached after lane0 has supplied left_cap.
Unused predictions after cancel/error are not architectural state.
The original subtraction widths, page-boundary arithmetic and conditional
semantics are retained.

Its 64-bit feature pack captures each presented F_RSP byte without gating
private data by ABORT/error. FSM, byte/lane counters and strobe still decide
whether the word may be used. A normal FF-strobe beat overwrites all eight
lanes before publication. Zero-strobe drain beats must expose zero WDATA,
using only the registered strobe mask, including while WREADY is low. Never
gate an already offered W by live ABORT/error. A rejected response may contain
X in private storage; invalid-cycle data equality is not required. The
controller matrix includes first/last-lane poisoned error responses and
per-cycle zero-WDATA checks, separate from real PCM numerical integration.

The CSR timing candidate gives ABORT its own same-cycle decode, while keeping
the generic CSR error/response and sticky cancel update logic unchanged.
Exact address/command cases and procedural `if` decisions preserve the prior
four-state behavior: do not replace them with a logical AND of inverted
status inputs or change byte merging to an X-propagating strobe mask. This is
an equivalence-preserving logic-cone reduction, not a one-cycle delayed ABORT
or a new recovery policy. Qualification must compare both internal abort_cmd
and the externally gated abort output with the legacy expression, plus run
the real final-B/ABORT and cancellation-recovery tests.

## Functional acceptance and evidence isolation

Use `scripts/run_kws_fe_regression.py` to snapshot the actual compiled RTL, includes, testbench and scripts before invoking XSim 2021.1. Copy and authenticate frozen fixtures independently. Do not roll back or use changes in unrelated UVM files as an FE functional failure. Later FE edits are recorded separately from corruption of the immutable tested snapshot. Preserve historical failed reports and their original protection conclusions.

Acceptance requires exact successful-job/byte/transaction counts, no unexpected warnings or errors, zero pending transactions, bit-exact oracle comparisons, bounded stalls, reset/flush/abort/error recovery, and the configured checker-negative failures. Independent `audit_kws_fe_regression.py` rereads hashes, assets, logs and markers. Auditor unit mutations are checks of evidence logic, not extra RTL simulations. These tests do not add UVM coverage or establish speech classification accuracy.

Evidence labels alone are insufficient. Every run/negative must claim exactly one unique log inside its own report directory. The auditor binds suite, seed and injection to both the recorded command and XSim's actual startup echo, and checks compile source paths plus elaboration top/snapshot against their tool logs. All three tool-version stages are required exactly once. Duplicate/reused logs, unclaimed stages, a different seed relabeled as the requested seed, or a negative without its real injection must fail. Historical local negative-directory naming is allowed only with the same command/log identity checks.

The compile manifest must also equal the independently resolved recursive HDL include closure, not merely contain the top-level compilation units. Reject missing or extraneous headers, path aliases, ambiguous include roots and dependencies outside the immutable snapshot. In particular, the real-core lifetime observer is a compiled dependency and cannot be removed from the manifest while keeping a positive log.

The full FE tail test aligns an accepted AXI-Lite ABORT with the last OKAY B (cancel wins), then with the last SLVERR B (error wins), then runs success and late-ABORT rejection without reset. All 4040 output bytes are checked for each task; cancelled/error tasks must not publish FEATURE_VALID despite committed data.

The real workspace recovery matrix requires five first-write-response ABORT cases, one per operator, plus an FFT case with four independently counted multiplier requests accepted and none retired before ABORT. Every case must drain memory/sample/multiply ownership, publish no failed feature, and then reload PCM through AXI and complete a different frozen input without reset/flush. Additional reset/flush counts are zero after the initial test reset. Each recovery checks 4040 golden bytes, 505 operator retirements and 1134836 multiply request/response handshakes. The six-case aggregate requires 6610403 local requests/responses and 6842076 multiply requests/responses. Merely observing a correct status without these complete recoveries is insufficient.

For resource-bounded execution, the six cases may run in separate processes, with exactly one initial reset per process and no reset/flush within each cancel/drain/recovery pair. All six distinct cases must pass at each selected seed; a single case cannot qualify the suite. The per-case counts sum to the same matrix totals above, but this is not a claim of twelve uninterrupted jobs. A supplemental bridge runs case 3 (POWER first-write cancellation) and then case 6 (FFT four products in flight), each followed by a full different-input recovery, in one process without intervening reset/flush. This proves the selected four-job history, not every possible cross-case history. Report actual process identities, selectors, initial-reset boundaries and both numerical conservation and lifetime-checker results. Equal seed numbers in separate processes do not imply the same stall history as one continuous run.

For the new AGU checker, XSim 2021.1 was observed to skip a directly nested ternary wait expression. A standalone test with no FE RTL reproduces the behavior. Explicit sampled, known-true target predicates and independent post-hit assertions replace that expression; stimulus targets and expected counters are unchanged. The original failing runs and the minimal reproducer remain evidence, not waived failures or a DUT fix.

Long XSim runs may use several GiB per process. The regression runner defaults to one worker; explicitly coordinate memory headroom before increasing parallelism, including other agents' work. An engine-not-responding exit is a tool failure symptom, not a functional pass or proof of a particular OS cause. Preserve failed logs and rerun with fresh isolated output; do not kill unrelated UVM processes or alter machine-wide security/network settings.

`audit_kws_fe_closure.py` can assemble multiple completed run directories only if their entire FE RTL/include set and shared AXI-Lite adapter hashes are identical. It defaults to checking the current files; an explicitly supplied `--production-root` may instead close an immutable historical snapshot and records whether it matches the current workspace. Historical closure must never be presented as current RTL acceptance. It requires the full selected suite/seed and checker-negative matrix and counts each pair only once. A partial selection is explicitly marked partial; different RTL revisions cannot be combined into final closure. Historical runner-negative configurations are read from their frozen source, so adding a new checker today does not falsely invalidate an older completed campaign.

Equal production hashes are necessary but not sufficient when test coverage has evolved. Current closure also requires the current suite/seed capability policy: every required capability must be proved by that pair's frozen testbench and independently verified log. A newer runner from another suite cannot upgrade an older run that lacks the FFT/FRAME NEXT boundaries, rejected-read poison guards or workspace lifetime/bridge checks. Bind the selected capability policy to an audited runner source hash. Explicit historical closure may use its own frozen policy, but must not claim the current validation matrix. FRAME NEXT evidence includes all four exact per-index request/ack/recovery records in addition to the summary marker.

## Timing measurements

`scripts/run_kws_fe_sta.py`, `scripts/check_kws_fe_sta.tcl` and `constraints/kws_fe_100mhz_ooc.xdc` capture reproducible, isolated Vivado 2021.1 post-synthesis measurements at a 10ns clock. Report actual Slice LUT sites, FF, DSP and RAM separately from primitive LUT counts. Distinguish internal register paths from provisional top-level I/O paths, and logic delay from estimated routing delay.

No exception may be added merely to hide a failing path. Post-synthesis FPGA setup/hold reports are an early architecture comparison, not routed FPGA closure or ASIC timing/PPA signoff. Simulation at 10ns does not establish timing. Different implementation snapshots must have separate functional and timing results; a passing leaf test cannot substitute for the integrated shared configuration.
