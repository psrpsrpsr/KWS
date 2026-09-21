# ABI2 AXI-Lite UVC (W1 foundation)

This directory implements the 12-bit-byte-address / 32-bit-data / 4-strobe ABI2
host interface. It does not implement the NPU CSR architectural predictor.

## Public API

- HDL interface: `abi2_uvm_axil_if(clk_i)`, unprefixed AXI-Lite signals, `rst_ni`
  and common-domain `flush_i`. The top owns reset/flush; the active driver owns
  the AXI master outputs.
- Configuration object: `abi2_uvm_axil_cfg`, fields `vif` and `is_active`.
  Set config-db field `cfg` at the agent instance before build.
- Agent component: `abi2_uvm_axil_agent`, members `mon`, `drv`, and `seqr`.
  Passive mode creates only `mon`.
- Request object: `abi2_uvm_axil_item`, with `write`, `addr`, `data`, `strb`,
  `prot`, `aw_delay`, `w_delay`, `ar_delay`, and `response_delay`.
  Returned fields are `rsp`, `data_read`, and `aborted`.
- Sequence object: `abi2_uvm_axil_single_seq`; allocate/configure `op` and call
  `start(agent.seqr)`. The driver returns cancellation/results through that
  request before completing the item. Only one request is driven at a time.
- Passive analysis connection: `agent.mon.observed_ap`, carrying freshly copied
  `abi2_uvm_axil_observation` objects. Consumers must copy objects they retain.
  `pending_count()` returns buffered AW/W parts plus paired writes and reads.

## Observation semantics

The monitor samples `monitor_cb` inputs with `#1step` at rising edges; the driver
changes outputs at falling edges. AW and W are paired independently in observed
FIFO order, not from sequence intent. `AXIL_REQUEST` is emitted after both halves
have handshaken, or after an AR handshake. Each request receives an epoch and UID.

`AXIL_RESPONSE_VISIBLE` means the first sampled VALID response for that request;
`AXIL_RESPONSE_HANDSHAKE` means sampled VALID and READY. Both may be emitted in
that order in one cycle. A stalled response produces only one first-visible
event. No request acceptance semantics specific to START/COMMIT are inferred by
this transport monitor; a separate CSR collector owns those decisions.

`AXIL_RESET` occurs once per observed reset/flush assertion and reports discarded
pending channels/transactions. Reset/flush removes the old epoch's queues and
stability history; it is not a soft-abort command. UID allocation does not restart
at reset. Stalled-payload checks cover all five channels. Bus payloads retain
four-state logic values and are checked for unknowns on accepted transactions.

## Selftest and evidence limits

`abi2_uvm_axil_selftest_top` connects this agent to an independent HDL CSR-like
memory slave, not to production RTL. The independent scoreboard models accepted
requests and byte merges; it does not read slave memory or driver response data.

Required observations include addresses 0x100 / 0x700 / 0x800, AW-before-W,
W-before-AW, simultaneous AW/W, all five channel stalls, full/partial/zero WSTRB,
unaligned SLVERR, reset with only AW accepted, flush with a stalled R response,
and equivalent passive-monitor counts. Completion requires exact counts:
AW/W/B/AR/R = 7/6/6/9/8; paired requests = 15; first-visible responses = 15;
completed responses = 14; one cancelled paired response; two cancelled monitor
channels/transactions; pending queues = 0. Coverage is explicit observed event
counts, not an invented functional-coverage percentage.

`+ABI2_AXIL_NEGATIVE` corrupts exactly one independent expected-data comparison.
The regular `AXIL_READ_DATA` checker must produce exactly one UVM_ERROR, with no
other errors/fatals, while normal end-of-test accounting completes. Nothing is
globally suppressed. The outer runner accepts this expected-negative experiment;
the deliberately faulty child simulation is not a normal passing test.

`ABI2_UVM_RESULT` records measured counts, not a standalone PASS. A positive run
also requires normal simulator completion and zero UVM errors/fatals. The top's
100 us timeout is a verification harness bound, not a hardware watchdog change.
Source presence or a successful compile alone is not execution evidence; refer
to the regression runner's saved logs/manifests for actual results.
