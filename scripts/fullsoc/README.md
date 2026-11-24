# Full SoC CPU streaming validation

The 2026-11-17 merged SoC uses SYS-rooted I2S and PER root gating by default.
Its final source passed six native Questa CPU cases and the 48k gate-on/off
comparison; see [the report](../../docs/verification/kws_v3_soc_merge_fullsoc_r1_20261117/README.md).
`--disable-per-gating` changes only root gating; retain SYS-I2S for a fair pair.
`--per-i2s` is the legacy clock-routing compatibility configuration and disables
root sleep. Clock routing is static; this is not a live clock-switch command.

Batch IRQ extension (2026-11-10): the C builder defaults to `--irq-batch 10`,
`--ring-slots 32`, `--irq-timeout 1228800` SYS cycles. The timeout is 100 ms
only at the nominal 12.288 MHz test clock. Set `--irq-batch 1 --ring-slots 16`
for the earlier notification/ring settings. Hardware reset now defaults to batch=10;
firmware programs batching while idle. The no-GCC diagnostic keeps its 16-slot
ring and polling behavior. All original records are retained and compared;
there is no ten-frame averaging. A 24-record case wraps only with 16 slots;
the new C default 32-slot ring wraps in the 48k long case.

Notifications count successful producer publications. A terminal partial batch,
timeout, or near-full ring can notify before ten. Near-full uses conservatively
cached consumer progress and may notify early; it cannot prevent overflow if
software does not run. W1C clears pending only, not an unfinished batch count.
The overflow-first C case expects `8 + ring_slots` records before recovery.
Choose `--samples 48000` to provide sufficient audio for these cases.
Dynamic clock-ratio checks use `run_cdc_sweep.py --out NEW_OUTPUT` via LSF.
Static CDC findings are tracked in
`docs/architecture/kws_batch_irq_cdc_review_20261110.md`.

This suite runs the actual `pulpissimo` CPU, padframe, interconnect, I2S,
mailbox/resource manager, V3 NPU and result DMA. The microphone and Macro
are behavioral models; memories and clock generation use the repository's
simulation implementations. Serial JTAG performs the entrypoint testpattern
write/read, DMI halt/DPC/resume and completion polling. Fastboot accelerates bulk
SREC/read-only-table loading by hierarchically driving the actual debug bus and
waiting for its grants through the real interconnect/L2, then releasing it.
It does not poke RAM arrays directly or configure the NPU for the CPU; the
entire SREC is not downloaded serially or individually read back over JTAG.

`build_firmware.py` generates an auditable RV32I image and instruction listing.
Without `--gcc`, no cross compiler is required. With `--gcc /path/to/riscv-...-gcc`,
`build_firmware_c.py` compiles `sw/fullsoc/acceptance.c` for RV32IMC/ILP32,
using the included minimal startup and linker script. This is validation firmware, not a claim that
the portable C host driver or a board BSP has been validated on hardware.
The C firmware now defaults to result-publication IRQ16 and WFI. `--gcc ... --polling`
selects the old busy-polling regression explicitly; the no-GCC assembly diagnostic
continues to use polling. See [the interrupt contract](../../docs/architecture/kws_stream_result_irq_r1.md).
The IRQ handler acknowledges notification sources, while the foreground drains
the ring and performs the comparisons. IRQ acknowledgement never replaces consumer
publication or terminal mailbox ACK. SoC checks require actual core sleep cycles,
IRQ acknowledgements, result notifications and terminal notifications, not just
execution of a WFI instruction.
The CPU writes the complete model through its MMIO portal, publishes it,
sets the I2S pad mux, enables its clocks and waits for clock ACK/support,
authorizes/offers I2S, writes a STR1 descriptor/control,
submits the mailbox, compares every consumed record to frozen integer golden,
advances the consumer, checks final status/resource release, and acknowledges.
For subsequent sessions, an already offered idle I2S resource is reused;
an unoffered NONE-owned resource is reclaimed before offering. Repeating OFFER
without CPU ownership is a protocol error, not a valid restart procedure.

The default 20000-sample test expects 124 feature frames and 24 decisions,
including physical wrap when configured with a 16-slot ring. `--stop-after 8` instead uses an
unbounded STR1 descriptor and requests STOP after the CPU consumes 8 records.
Audio is 16-bit PCM in the low half of a 32-bit left slot; right slots carry a
sentinel and must not enter the FE. This is an explicit simulation setting.
External clock bypass supplies nominal 12.288 MHz; clock-generator-0 divider (CLKCFG[7:0]) is 5,
producing nominal 1.024 MHz BCLK / 16 kHz stereo frames. Time precision is 1 ps.
This is not physical clock, board microphone, Macro or power signoff.

## Long streams, restart and C firmware

The 48000-sample case runs 3 s of serial audio: 299 feature frames and 199
decisions. Records 0..115 have the warmup flag; records 116..198 have full
history. All 12 signed A8 logits, generation, task sequence, frame index,
flags and reserved fields are checked by the CPU, including warmup records.

- `--samples 48000`: extend the sample limit and TB watchdog together.
- `--sessions 2`: load the model once, complete/ACK two tasks, reset the input
  sequence and control per session, and check both against the same golden.
  This checks restart isolation, not model replacement or generation rollover.
- `--consumer-delay 100000`: delay consumption at record index 8, then require
  at least two pending records. `CPU_DELAY_BACKLOG` reports the measured backlog.
  Choose a STOP point after index 8 if this delay must execute in a STOP test.
  With C firmware, use e.g. 30000 for a bounded slow-consumer case; it is a
  different instruction sequence from the assembly loop. C IRQ dispatch is
  masked during this interval to exercise pending/coalescing and later draining.
- `--stop-after 8`: unlimited descriptor; CPU requests STOP after eight results,
  drains accepted work, checks completion/release and ACKs. Supports C and assembly.
- `--gcc GCC --reject-first`: submit a malformed descriptor, require descriptor
  error and clean ownership, ACK it, then run the requested number of valid sessions.
- `--gcc GCC --overflow-first --samples 48000`: prepend an unlimited session
  that withholds consumer after eight records until ring-full completion. Require
  `ERR_RING_FULL`, exactly 8 + ring_slots published records, compare
  those records, check release/ACK, then start the normal sessions. This tests
  runtime failure recovery without changing the hardware's ring-full policy.
- `--bus-waits`: compile a test-only adapter overlay inserting stalls on all five
  NPU AXI channels. Payload is unchanged; an opened channel stays open until its
  handshake. PASS also requires a nonzero measured stall count. No library reuse.

`--fixture` selects synthetic or real PCM and its matching model/golden files.
The real-audio fixture for this iteration contains GSC v1 `down`, `go`, `yes`,
concatenated without normalization, resampling, padding or crossfade. Its golden
must be generated with the current VB31 image/schedule, not the historical CAF1
golden. Fixture selection is functional validation, not an accuracy measurement.

Example site submissions (choose unused names, after restoring the fixtures):

```text
python3 scripts/fullsoc/submit_lsf.py --name long48k_NEW --samples 48000 --timeout 6900 --wall-minutes 120
python3 scripts/fullsoc/submit_lsf.py --name multi_NEW --sessions 2 --consumer-delay 100000 --timeout 6900 --wall-minutes 120
python3 scripts/fullsoc/submit_lsf.py --name c_recovery_NEW --fixture build/fullsoc_real_vb31_20261108 --gcc /path/to/riscv-none-embed-gcc --reject-first --bus-waits --timeout 6900 --wall-minutes 120
python3 scripts/fullsoc/submit_lsf.py --name c_stop_NEW --fixture build/fullsoc_real_vb31_20261108 --gcc /path/to/riscv-none-embed-gcc --stop-after 8 --sessions 2 --timeout 6900 --wall-minutes 120
python3 scripts/fullsoc/submit_lsf.py --name c_ring_NEW --fixture build/fullsoc_real_vb31_20261108 --gcc /path/to/riscv-none-embed-gcc --overflow-first --samples 48000 --stop-after 12 --consumer-delay 30000 --timeout 6900 --wall-minutes 120
```

Loop counts are not a time unit: the C volatile-counter loop is slower than the
assembly register-counter loop. A C delay of 100000 iterations filled the earlier
16-slot ring and correctly produced `ERR_RING_FULL`, so it is not a normal-STOP
test. The ring-full policy terminates after refreshing consumer and confirming
the ring is still full; the internal result FIFO does not guarantee an extra
grace period. Ring capacity and software service deadlines must be sized together.

C code begins at `0x1c008000`, stack at `0x1c00fff0`; descriptor/control/progress
start at `0x1c010000`, `0x1c010080`, `0x1c010100`, and the result ring starts
at `0x1c011000`. ABI 1.2 uses four words per result and 512 bytes for the
default 32 slots. UART adds 1,280 bytes of independent TX staging starting at
`0x1c018000`. The fixture write table starts at `0x1c020000`. The linker rejects overlap with the stack and BSS
requiring initialization. Fastboot loads code and fixture data; CPU MMIO performs
the actual NPU setup. This does not test board Flash/ROM startup or a vendor BSP.

## Linux / LSF

On the current site, `admin` is a login host with zero LSF compute slots. Use
`source /apps/lsf/conf/cshrc.lsf` then submit to `normal`; do not launch a large
EDA run on the login node. The job script initializes the installed Questa and
sets `MTI_VCO_MODE=64`: `vsim -64` alone does not prevent the launcher from first
trying a 32-bit binary, unavailable on some compute nodes.

Example (substitute ROOT/OUT/FIXTURE; OUT must not exist):

```text
bsub -q normal -m asicskl33 -n 1 -R 'rusage[mem=8192]' -W 60 -J kws_fullsoc_pcm \
  -oo ROOT/build/lsf_run.log /bin/csh ROOT/scripts/fullsoc/run_lsf.csh ROOT \
  --out OUT --fixture FIXTURE \
  --uvm-library /apps/EDAs/mentor/questa/questasim2021.4_2p/questasim/uvm-1.2 \
  --timeout 3300
```

`submit_lsf.py --name UNIQUE_NAME` supplies this site's paths and the bypassed
FLL retention option; add `--stop-after 8` for software STOP. Output names must
be new. The tested host is `asicskl33`. A trial on `asicskl32` could not enter
the shared HOME/CWD and exited before simulation, so it is not a fallback
without checking the filesystem mount. A login-node SIGKILL alone does not
prove which policy or resource limit killed the process.

The runner compiles all groups of `soc/pulp_npu_v2/sim.json`, keeps fpnew/FPU,
and disables only execution trace logging macros to avoid multi-GB traces.
It maps the installed UVM1.2 library locally and supplies a timescale only for
the CPU wrapper compilation group. Build output records commands, source and
fixture hashes, firmware, generated TB and logs. PASS requires the explicit
marker with no Fatal/Error; simulator exit code zero alone is insufficient.
Source/headers/ROMs and validation inputs are frozen under `OUT/source`, fixtures
under `OUT/fixture`. PASS requires unchanged source, fixture and execution inputs,
the CPU/IRQ/PER markers, serial BYPASS and RISC-V DTM ID markers, and no unhandled
FAILED/Error/Fatal. The two unused global SimDTM DPI binding warnings have a
precise source/time/function allowlist recorded in acceptance metadata.

`--reuse-library OLD` is optional and requires the complete ordered compile,
all source/include/ROM, tool, UVM and overlay fingerprint plus compiled-library
artifact hashes. Legacy reports without this identity are rejected. Bus-wait
overlays require fresh compilation. Preserve every failed/cancelled directory.
The final six-case acceptance used a fresh library for every run.

`compare_soc_merge_runs.py` authenticates the historical ABI 1.1 48k SYS-I2S pair using identical
SREC, fixture and CPU eight-word record checks. Supply the original transfer manifest and exact
patch manifest with `--source-manifest` and `--source-patch-manifest` when checking
the upload provenance; `--expected-result-irqs 20` asserts the nominal batch10
count. `run_arbiter_protocol_questa.py` preserves and compares the old/new arbiter
under both cancellation configurations; its baseline must be explicitly supplied.

`run_guard.py --out OUT` is a small independent regression for the debug-fetch
fix: five request sources, debug code window boundaries, writes, unaligned
access, original RAM/ROM access and three cycles of downstream backpressure.
Run it inside a compute job initialized with the same EDA environment.

## Compact records, UART and functional coverage

`run_str1_compact.py --simulator questa --out OUT` runs the independent writer,
descriptor and lifecycle tests. The USB-to-UART terminal setting for the
firmware is 115200 baud, 8N1. Use `--uart-csv --disable-per-gating --gcc GCC`
for a fixed-clock UART pin run. The passive receiver decodes every byte at the
TX pad. The checker matches the header, class columns and all twelve scores at
every frame to the frozen golden. The limit is 74 bytes per data row including
CRLF. The test tracks DMA retirement and the queue high-water mark.

`submit_str1_campaign.py` takes the compact UART smoke's passing report, the
three frozen fixtures and a unique LSF prefix. Its cases cover cold boot,
hardware reset, session restart, recorded audio and gaps, batch 1 and 10, the
9/10/11 boundaries, timeout, pressure, ring full, STOP, gate on/off, and bad
descriptor recovery with AXI waits. Each run saves a native `run.ucdb` and a
text report. Use `summarize_coverage.py --out OUT --merge REPORT ...` in the
Questa environment to combine compatible passing UCDBs and to list witnesses
for the required bins across configurations.

```text
python3 scripts/fullsoc/submit_str1_campaign.py --prefix PREFIX --gcc GCC --real REAL --gap GAP --edge EDGE --uart-smoke-report UART_REPORT.json
python3 scripts/fullsoc/check_str1_campaign.py --campaign build/PREFIX_campaign.json --coverage-summary COVERAGE/coverage.json --out build/PREFIX_acceptance.json
```

The final check compares the 9/10/11 notification boundaries, byte-identical
batch-1 and batch-10 TX captures, and the gate-on/off pair. It verifies restart
and reset identities, recovery and the frozen coverage evidence. To recheck a
completed UART capture against its published hashes, run
`check_uart_csv.py --report RUN/report.json --out UART_REPORT.json`.

Run results are documented in the version record once acceptance completes;
this README does not itself certify a successful end-to-end run.

The default PCM fixture is synthetic and bit-exact; real PCM is an explicit fixture
choice. Neither case measures speech-recognition accuracy or defines wakeup thresholds.
With `--quiesce-bypassed-fll`, unused behavioral FLL RET inputs are forced to retention.
The selected external clock bypass path and all CPU/NPU/SoC digital logic remain active.
