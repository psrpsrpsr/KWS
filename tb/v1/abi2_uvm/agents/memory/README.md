# ABI2 AXI memory UVC: W1 foundation

`abi2_uvm_axi_if` is an HDL interface (64-bit address/data, 8-bit WSTRB,
1-bit ID). `abi2_uvm_memory_agent`, its reactive slave driver, and its passive
monitor are UVM components. `abi2_uvm_byte_memory`, configuration, and observed
transactions are objects, not component-tree children.

The driver supports one outstanding transaction, ID zero, aligned 8-byte INCR
beats, 1 through 16 beats, and finite configurable R/W/B delays. The monitor
checks accepted addresses against the profile and the 4 KiB boundary rule;
the master must split a crossing request into separate legal bursts. The
driver never rewrites an illegal request to make it appear legal.

Connect `cfg.vif`, construct `cfg.mem`, set the typed cfg for the agent, then
factory-create the agent. A passive configuration does not construct a driver.
`observed_ap` belongs to the monitor and publishes freshly allocated AR, R,
AW, W, B, and reset observations. Retaining consumers must clone before storage.
Bus payloads retain four-state types. Sampling uses the interface clocking
block's pre-edge inputs; the driver drives on the falling edge.

The live memory defaults unmapped bytes to zero and supports byte writes and
strobe-masked 64-bit writes. Zero WSTRB consumes a beat but changes no byte.
`clone()` deep-copies sparse state; `freeze()` causes mutation methods to return
false. The selftest's expected-memory object is separately initialized and
updated from observed writes, never aliased with the live slave state. Future
NPU numerical prediction must use a separately frozen input/model snapshot,
not DMA return data or this memory-UVC selftest scoreboard.

The standalone selftest exercises high versus low 64-bit addresses, 1/16-beat
bursts, two bursts around a 4 KiB boundary, full/partial/zero strobes, R/W/B
stability under stalls, and reset of an accepted but unconsumed read. Required
counts are AR/R/AW/W/B = 8/37/2/17/2, one reset event and one canceled read,
67 total observed events, and zero pending ownership. Independent fixed-value
beat/byte anchors additionally validate full, partial, and zero strobes so a
shared byte-memory helper bug cannot self-consistently pass the write/read
loop. Snapshot mutation and deep-copy checks are also required. These are memory-agent selftest witnesses,
not NPU DUT coverage or full functional-coverage closure.

Scope exclusions: no AXI error injection, missing/late RLAST policy validation,
multiple outstanding transactions, arbitrary AXI sizes, or hardware watchdog.
Current legal-policy monitor reports erroneous RID/RRESP/LAST as errors.
Future W4 negative tests need explicit injection and exact expected-error
classification before such cases may be claimed. Testbench-only finite
selftest timeout does not add hardware timeout behavior.
