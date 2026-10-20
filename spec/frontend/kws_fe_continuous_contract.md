# Continuous PCM frontend contract

This is a new, opt-in path implemented by `kws_fe_continuous_top`. The existing
finite 16000-sample / 101-frame FE entry points and their contracts are unchanged.
The first version has a single clock and backpressurable PCM input. It does not
implement an I2S/PDM receiver, asynchronous sampling bridge, or microphone clock
control. The arithmetic profile is the existing frozen FE profile: 16 kHz PCM16,
480-point Hamming Q15, hop 160, FFT512, 40 Mel bands, and A8 output with multiplier
1233805362 and shift 47. It does not retrain the model or change its quantization.

## Session and port protocol

All transfers occur on a rising edge with `valid && ready`. Payload and identity
remain stable while valid is held without ready. Reset or common `flush_i` cancels
the whole internal domain, including all arithmetic and memory responses.

| Interface | Meaning |
|---|---|
| `begin_valid_i/ready_o`, `session_id_i[31:0]` | Start a fresh session only in idle. Session IDs may repeat. A begin clears logical ownership and counters, not RAM payloads. |
| `pcm_valid_i/ready_o`, `pcm_i[15:0]` | Signed PCM16 samples in order. The first accepted sample is sample zero. Gaps in wall-clock delivery are allowed; missing samples in the audio timeline are not silently allowed. |
| `stop_valid_i/ready_o` | Close input; process all already accepted complete frames and finish with status 0. No right-tail padding is created. STOP owns its acceptance edge, so a simultaneous offered PCM sample is not accepted. |
| `abort_valid_i/ready_o` | Close input and cancel unpublished work. Drain all accepted arithmetic/memory operations. If a feature packet has already been published, finish all five beats before reporting status 1. |
| `feature_valid_o/ready_i` | One complete frame is published as five 64-bit beats. `feature_beat_o` is 0..4 and `feature_last_o` is true on beat 4. Band `8*beat+lane` occupies byte lane `lane`, little-endian. |
| `feature_frame_id_o`, `feature_session_id_o` | The absolute frame number within the session and its full 32-bit session ID. Both remain unchanged for all five beats, including stalls and abort. |
| `done_valid_o/ready_i`, `done_status_o`, `done_session_id_o`, `frames_emitted_o` | Held terminal record. Status 0 is STOP success, 1 is ABORT, 2 is an internal error or counter limit. Count includes only complete accepted five-beat packets. DONE blocks a new begin until acknowledged. |
| `pcm_level_o[10:0]` | Number of accepted samples still owned by the PCM ring; diagnostic occupancy, not a promise of source bandwidth. |

STOP and ABORT explicitly cancel any **unaccepted ingress offer**: the source may
withdraw that PCM after the control handshake. An already accepted sample is part
of the session. ABORT wins if STOP and ABORT are accepted together. The control
ports are not accepted in idle or while a held terminal record awaits acknowledgement.
A STOP can later be superseded by ABORT while draining. `busy_o` covers the entire
session, including held terminal. There is no per-frame host START or completion IRQ.

`flush_i` is an immediate system cancellation, not a soft-abort substitute: it
does not produce a terminal record and may discard an output packet. The receiver
must invalidate the same session on that common flush. Soft ABORT, in contrast,
does not retract a displayed feature beat and waits for output progress if needed.

## Continuous framing

Frame `f` uses sample positions `160*f - 256` through `160*f + 223`, inclusive.
Negative positions reflect at sample zero without repeating the endpoint:
position `-k` reads sample `k`. Positive positions always address real samples.
There is no special processing at sample 16000, frame 100, or local tag wrap.

The scheduler launches FRAME only when every PCM value it needs has arrived:

- Frame 0 requires 257 accepted samples because its reflected left side reads 256.
- Frame `f >= 1` requires `loaded_end >= 160*f + 224`.
- A session of fewer than 257 samples emits no frames.
- Otherwise, a STOP after `N` samples emits `floor((N-224)/160)+1` frames.
  For example, 16000 samples yield 99 complete frames; the old finite-clip frontend
  yields 101 because it additionally reflects its right boundary. These are
  intentionally different framing contracts.

The absolute sample frontier is 40 bits. The external frame counter is 32 bits.
To keep the terminal count representable, the engine ends with status 2 before
starting frame `0xffffffff`; no counter silently wraps. This limit is not a
16000-sample segmentation mechanism.

## Storage and operator reuse

`kws_fe_continuous_pcm_ring` holds 1024 signed samples. It maintains the absolute
interval `[retain_floor, loaded_end)`; the low ten address bits only select RAM.
Every read validates complete absolute ownership and the local epoch before
returning data. It never uses stale RAM after a new begin. A one-entry response
register holds PCM, coefficient, tag and error stable under backpressure.

An independent 11-bit occupancy register controls PCM admission. An accepted
sample increments it, a legal retention-floor advance subtracts the released
sample count, and simultaneous events perform both updates. Release legality
still uses the full absolute frontiers. At full capacity, a release makes PCM
ready on the following cycle; there is no combinational release-to-ready bypass.
Reset, common flush and begin clear occupancy together with ownership.

FRAME success releases PCM only after all 512 scratch writes have returned and
the sample and shared-multiply owners have drained. Its next retention floor is
zero after frame 0, otherwise `160*f - 96`. FFT, POWER, MEL and LOG then no longer
need that frame's PCM. A failed FRAME does not advance the floor.

`kws_fe_continuous_frame_win` changes address generation only. Its sequence is the
existing numerical contract: read 480 PCM/coefficient pairs, signed 32x32 multiply,
RNE15 and signed16 saturation, bit-reversed complex64 writes, plus 32 explicit zero
writes. There is no PCM read for those zero-padding indices.

The unchanged `kws_fe_fft512`, `kws_fe_power_mel`, `kws_fe_log_frame`,
`kws_fe_shared_mul` and `kws_fe_rne_sat` implement all subsequent arithmetic.
The leaves use local `frame_i=0` and `epoch_i=session_id[15:0]`; the adapter owns
the wide external frame/session IDs. This mapping is safe because:

1. Exactly one frame and one operator own the service at a time.
2. Operator advancement requires matching completion identity, all memory/sample
   responses consumed, and the shared multiplier completely idle.
3. Every next frame starts after all five output beats retire.
4. A new session requires terminal acknowledgement and clears internal valid/tag
   ownership at begin. A repeated host ID cannot bypass that barrier.

The 512x64 scratch is shared in place with the same lifetimes as the existing
single-scratch implementation:

- FFT reads both operands before either result write. A stage's butterfly pairs
  do not overlap, and all writes retire before the next stage.
- POWER reads each complex bin before overwriting that address with power.
- MEL consumes every sparse power input before writing its 40 Mel outputs.
- LOG reads those 40 words and writes a separate 40-byte feature buffer.
- The next FRAME overwrites all 512 words, even after an aborted prior session.

The adapter preserves logical bounds (512 FFT words, 257 power words and 40 Mel
words) despite the common physical RAM. It captures the destination and tag on
each accepted request and has at most one outstanding memory operation. The
feature buffer has no externally visible partial-frame state: publication begins
only after all 40 byte-write responses and LOG completion have retired.

## Backpressure and real-time source responsibility

While a feature packet stalls, no later frame overwrites its buffer. PCM may
continue until the ring fills; then `pcm_ready_o` goes low. The design does not
promise always-ready input or tolerate an unbounded pause at its output.

A host/DMA source must hold an unaccepted PCM sample. An actual non-backpressurable
microphone requires an upstream adapter with enough buffering and a defined
overrun policy. If a sample is lost, that adapter must explicitly abort/flush the
session and restart its downstream stream state; silently concatenating the
remaining samples violates this contract. Physical microphone and CDC integration
is outside this same-clock valid/ready endpoint.

STOP/ABORT may leave old PCM and feature bytes physically present. Metadata and
validity are cleared at the next begin, and complete arithmetic overwrites all
newly visible values. NPU state reset/retention is a separate consumer obligation;
the receiver must not join a new FE session to old NPU state merely because a
session ID happens to repeat.

## Reference and verification

`tools/kws_continuous_fe_reference.py` is a functional integer oracle using the
authenticated original coefficient bundle, with independent scalar FFT and
continuous frame indexing. It never derives expectations from DUT writes.
The unit tests check start/STOP boundaries, frame IDs beyond 127, real samples
beyond the former 16000 boundary, packet byte order, chunk-independent outputs,
and selected interior frames against existing independent fixed-clip golden data.

`tb/v1/stream/kws_fe_continuous_tb.sv` drives the real arithmetic chain. The long
mode checks 22000 PCM samples / 137 frames, crosses both old boundaries, exercises
PCM-ring and output backpressure, repeats the same session ID, aborts during all
five operators, and recovers without a hardware reset. It also holds a published
packet, aborts, and requires that all five beats remain intact. `BAD_EXPECT=1`
corrupts only an expected beat and must be rejected by the numerical checker.
One additional common-flush case cancels an in-progress FFT without a terminal
and verifies a clean same-ID recovery session.

`tb/v1/stream/kws_fe_continuous_pcm_ring_tb.sv` independently models absolute
sample ownership and checks simultaneous load/release, full-to-ready latency,
release across an 11-bit boundary, zero-length release, invalid forward/backward
release, held responses during later writes, and begin/flush recovery. The full
frontend bench also checks occupancy against its absolute frontier difference on
every active cycle. Neither check substitutes a forced DUT state for an accepted
interface transaction.

Python test success alone is not an RTL or timing result. Compile, elaboration,
simulation, source hashes, seed, accepted/check counts, pending ownership and
negative-checker results belong in the root integration report. Simulation clocks
are stimulus; they do not prove FPGA/ASIC frequency closure or real-time capacity.
