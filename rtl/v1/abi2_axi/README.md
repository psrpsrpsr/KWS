# ABI2 AXI/AXI-Lite wrapper

Approved software/verification rules are consolidated in the
[contract spec](../../../spec/abi2/abi2_interface_contract_spec.md)
and [PDF](../../../output/pdf/abi2_interface_contract_spec_v1_6.pdf).

D12 (2026-09-20): wrong BID enters write-side quarantine. Core frame closure,
matching BID=0 response and failure-result consumption are tracked separately;
no new START is accepted until all required ownership has retired. Repeated
wrong BID cannot release the burst or overwrite the first error. Common-domain
reset/flush is the alternative recovery; accepted writes are not rolled back.
See [D12 execution evidence](../../../output/abi2_d12_fix_report_20260920.md).

D07 (2026-09-17): the CSR completion join retains accepted ABORT even if
core completion becomes valid on the acceptance edge. Existing DMA/core
errors retain priority; otherwise `aborting_q` produces ABORTED, detail 0x5a,
source 2 (wrapper), zero error address and last retired descriptor (zero when
none retired). The held core result, final-B gating and D06 rejection window
are unchanged. See [fix evidence](../../../output/abi2_d07_abort_join_fix_report.md).

This directory contains the SoC-facing wrapper around the bus-neutral ABI2 KWS
core.  It is intentionally kept outside `rtl/v1/abi2/`: the production core
filelist and its existing regression are unchanged, so wrapper bring-up can run
without sharing build artifacts with the UVM environment or the real-audio
campaign.

## Fixed bus profile

The control port is a 32-bit AXI4-Lite slave with a 12-bit byte address.  Legal
register accesses are naturally 4-byte aligned.  AW and W are accepted
independently, byte write strobes are honored, only one protocol-neutral CSR
request is outstanding, and R/B payloads remain stable under backpressure.
Defined accesses return `OKAY`; unaligned, unmapped, read-only writes, and
state-dependent rejected commands return `SLVERR`.  `AxPROT` is not interpreted
by this block and is expected to be enforced by the surrounding SoC firewall.

The tensor DMA port is a fixed AXI4 master subset:

- 64-bit byte address, 64-bit data, one-bit ID driven as zero;
- 8-byte beats (`AxSIZE=3`), INCR bursts, no burst longer than 16 beats;
- bursts split before a 4 KiB boundary and at most one transaction outstanding;
- `AxCACHE=4'b0011`, `AxPROT=0`, `AxQOS=0`, and `AxLOCK=0`;
- input is exactly 4,040 bytes (505 full beats); output is exactly 16 bytes
  (two full beats), with `WSTRB=8'hff` and bytes 12--15 required to be zero.

This is deliberately a narrow integration contract, not a general-purpose AXI
DMA.  Addresses presented by software must be nonzero and 8-byte aligned.

## CSR compatibility window

This bring-up wrapper preserves the frozen offsets it implements and never
aliases a reserved or unsupported address.  It is a partial CSR implementation,
not yet a claim of full v2 control-plane signoff:

| Offset | Function |
| --- | --- |
| `0x000`--`0x028` | version, control/status/error, IRQ, tensor addresses and job ID |
| `0x034`--`0x074` | model information, telemetry/debug registers, error address, ABI and active hash |
| `0x100`--`0x6ff` | 96-entry descriptor staging window, four 32-bit words per descriptor |
| `0x700`--`0x724` | staging clear/commit, program metadata, active program state and descriptor error |

Important command bits are `CONTROL.START[0]`, `CONTROL.SOFT_ABORT[1]`,
`CONTROL.STATUS_CLEAR[2]`, `PROGRAM_CTRL.CLEAR[0]`, and
`PROGRAM_CTRL.COMMIT[1]`.  START is accepted only for an idle compatible active
model/program with 69 descriptors, numeric profile 2, 1,700 parameter records,
3,072 LUT bytes, and legal tensor addresses.  Reserved holes in the fixed
window are not silently aliased; they return `SLVERR`.

`STATUS` and `ERROR_STATUS` retain the legacy bit layout.  ABI2 runtime errors
are translated into the legacy architectural error namespace; AXI RRESP and
BRESP endpoint errors become `0x03` and `0x04`, while ID/LAST/stream faults use
`0x05`.  The core does not yet export the frozen OP/STALL/NFU/CIM/POSTOP cycle
telemetry, so those read-only offsets (`0x040`, `0x044`, `0x050`, `0x054`,
`0x058`) return zero rather than being repurposed.  `DESC_INDEX` (`0x048`)
reports the completed/error descriptor available at this boundary.  The
watchdog and drain-limit controls (`0x02c`, `0x030`) are not mapped and return
`SLVERR`, because silently storing limits that are not enforced would be unsafe.
`DEBUG_CTRL[0]` gates the wrapper trace-valid output and `DEBUG_CTRL[1]`
freezes the implemented total/DMA counters.

## Provisional model-loader portal

Offsets `0x800`--`0x850` are **provisional** and are not part of the frozen ABI2
CSR contract.  They are an indirect bring-up path to the core's existing
synthesizable Weight/Parameter/LUT loader ports:

| Offset | Register |
| --- | --- |
| `0x800`, `0x804` | model clear/publish control and model status |
| `0x808`--`0x81c` | staged model ID, profile, parameter/LUT used counts, hash low/high |
| `0x820`--`0x82c` | weight bank/row, 32-bit data, byte strobe, push |
| `0x830`--`0x844` | parameter bank/row, four 32-bit data words, push |
| `0x848`--`0x850` | LUT byte address, data, push |

Approved D04 metadata byte-write rule (2026-09-16): accepted writes to
`0x808`--`0x81c` with `WSTRB=0` preserve both the field and `MODEL_VALID`.
Any nonzero WSTRB retains the existing invalidation rule, including same-value
writes and strobes selecting reserved bytes. Busy/illegal-access rejection,
explicit model clear, loader push invalidation and publish are unchanged.

Software must treat this portal as trusted bring-up plumbing.  Publish checks
the fixed metadata envelope, but this wrapper does not parse the 64-byte image
header, walk sections, calculate CRC/SHA, verify the complete image, or prove
that every advertised loader location has been written.  A production ROM or
boot loader must replace or formally freeze this transport and implement the
full image-validation contract before asserting `MODEL_VALID`.

## Completion and recovery semantics

D05 tensor address contract (owner-approved 2026-09-16): each base must be
nonzero and eight-byte aligned, and `base + length` (the exclusive end) must
fit in 64 bits. Lengths are 4,040 input bytes and 16 output bytes. Consequently,
the largest aligned bases are `0xfffffffffffff030` (input) and
`0xffffffffffffffe8` (output). Starts at `0xfffffffffffff038` or
`0xfffffffffffffff0`, respectively, are rejected even though the final actual
byte would be representable. This retains existing CSR RTL; it is an NPU job
constraint, not a general AXI prohibition on accessing the last address.

The wrapper joins the core's held completion with the DMA result.  Architectural
DONE/ERROR and IRQ become visible only after both are available; therefore a
successful output is never reported before the final accepted AXI B response.
AXI R/B/ID, RLAST, output keep/LAST, and zero-padding faults are converted to a
transport/protocol error and request a core abort.  The first visible result is
sticky until software clears it.  `STATUS_CLEAR` clears DONE/ERROR payload state
but deliberately does not acknowledge the interrupt; IRQ is cleared separately
through `IRQ_STATUS` W1C, or atomically by the next accepted START.

D06 owner-approved 2026-09-16: retain the too-late ABORT rejection. For an
otherwise legal command, acceptance requires core busy, no core completion
valid, and no DMA result valid. STATUS.BUSY alone is not an abort-ready flag.
After core completion while final B is outstanding, ABORT returns SLVERR
without cancelling or replacing the original job result. Software must check
the AXIL response and continue handling the original result on too-late
rejection. Accepted writes cannot be undone and B cannot be skipped.

An accepted soft abort stops new work while preserving AXI handshakes: an already accepted
read burst is drained, and an already accepted write address is completed with
zero-strobe filler beats before its B response is consumed.  A hard `flush_i`
immediately drops local protocol state and produces no old-job completion.  It
is safe only when the AXI fabric and wrapper belong to the same synchronous
recovery/reset domain; use soft abort if the fabric can continue independently.
If a broken slave omits RLAST on the programmed final beat, the wrapper publishes
the fault once after the core abort completes, but remains busy, rejects new jobs,
retains AXI ownership, and waits for a late RLAST.  Without one, only a
common-domain hard flush can recover it.

There is currently no watchdog, timeout-to-FATAL path, or complete image
verification in this wrapper.  CDC/RDC, SoC reset synchronization, system-level
firewall policy, randomized recovery testing, and implementation signoff remain
integration work.

## Isolated smoke test

Run:

```powershell
python scripts/run_abi2_axi_smoke.py
```

The runner compiles only `tb/v1/abi2_axi/abi2_axi_dma_tb.sv` and
`tb/v1/abi2_axi/abi2_kws_axi_top_smoke_tb.sv`.  Every XSim work directory is a
unique child of the operating-system TEMP directory and is deleted afterward
unless `--keep` is requested.  It never writes the repository `build/` tree,
runs `clean`, invokes UVM, or starts any real-audio test.

The directed DMA test covers 4 KiB read/write splitting, final-B completion
gating, RRESP/BRESP error reporting, and AR/AW/W stability when abort arrives
under backpressure.  The top smoke test covers reset, VERSION, independent
AW/W ordering, WSTRB, fail-closed accesses, and rejection of an unconfigured
START without payload AXI traffic.  These are preliminary integration checks;
they do not replace full69 execution, randomized UVM, or real-audio signoff.
