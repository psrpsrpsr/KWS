# W2b: authenticated sample0 reference binding

This stage closes the fixed-fixture reference-adapter gap after W2a. It does
**not** instantiate the DUT, perform AXI transfers, or close W3/M2. The real
frozen model/program/input is used with synthetic monitor-shaped observations.

## Reference contract

`tools/abi2_uvm_fixture.py` pins the existing sample0 fixture manifest, image and
sidecar identities, authenticates every fixture artifact, checks physical bank
sections against the validated packed image, and reruns the independent packed
integer executor. Its 12 logits must equal the authenticated final-descriptor
offline golden. Only then does it generate byte assets in a unique build folder.
This is host validation, not hardware image integrity or a DUT watchdog.

The initial adapter deliberately supports this one fixture, not arbitrary
programs or the 100-audio set. It requires a complete frozen snapshot of all
8,192 weight bytes, 32,768 parameter bytes, 3,072 LUT bytes, the active 1,104
descriptor bytes, and 4,040 input bytes at the accepted input address. All four
physical banks, including unused padding, must have been loaded for this first
contract; implicit zero initialization is not an oracle. Unused descriptors
outside the active 69 records do not select the model.

Portal location is `{row,bank}`: weight byte address is `location*4+byte`,
parameter byte address is `location*16+byte`. The host flattens authenticated
physical banks into that space; the test reconstructs it through observed portal
writes. It does not install a prebuilt request in place of collector operation.

## Architecture

The selftest extends the W2 test without modifying it. Components are the test,
configuration collector, fixture reference component, job scoreboard and test
sink. Fixture/byte-state/request/result instances are objects. Analysis ports
and imps are connections, not children. There is no HDL DUT in this filelist.

Flow: synthetic configuration observations -> collector -> accepted request ->
reference component -> expected result -> scoreboard. The synthetic actual
stream is separately constructed from the authenticated offline logits; it is
not a real DMA observation. The reference component never consumes that stream.

The collector freezes candidates at paired AW/W, then publishes on first
successful BVALID. The adapter checks publication, metadata, identity, legal
nonwrapping addresses, immutable byte snapshots and byte equality before
emitting a result. The result address comes from the accepted request, not a
hard-coded fixture output address. Duplicate accepted identities are rejected.

Two deterministic jobs use the same software job ID with distinct submission
UIDs and relocated input/output addresses. Candidate-to-response input mutation,
expected-first/actual-first arrival, delayed response handshake, a rejected
write and a zero-strobe PUSH are checked. No simulated bus timing, random traffic
coverage or uninterrupted real inference is claimed from these synthetic events.

## Run and acceptance

```powershell
python scripts/run_abi2_uvm_w2b.py --seed 1 --seed 7 --all-negatives
python -m unittest tools.test_abi2_uvm_fixture tools.test_run_abi2_uvm_w2 tools.test_run_abi2_uvm tools.test_audit_abi2_uvm_runs
```

The runner requires XSim 2021.1/UVM 1.2; it authenticates assets, compiles and
elaborates once, then runs tests sequentially. It preserves tool failures and
records source/asset/tool hashes, commands, seeds, exit/timeout, counters and
zero pending state. Input hashes are checked across authentication, compilation
inventory and end of run. Exact scenario counters are required in addition to
the ordinary nonempty UVM verdict.

17 negative variants must each produce exactly one designated `W2B_BIND` or
`W2B_DUP` UVM error, no fatal/unrelated failure, and no extra expected output.
Ordinary child verdict remains FAIL; only the exact expected-rejection harness
passes. Host tests also corrupt image/input/weight/manifest/golden and the
reference result, and check bank/little-endian mapping and runner evidence rules.
Host tests retain their isolated fault copies under `build/`.

Next: reuse this component with real accepted AXI-Lite observations, implement
the portal load sequence and actual AXI/CSR/IRQ job collector, and complete
sample0 DMA/guard/final-B/IRQ checks. W4 flush persistence reconciliation and
the approved missing-RLAST limitation are unchanged. W1/W2a SV and runners,
production RTL and source model/audio assets remain untouched.
