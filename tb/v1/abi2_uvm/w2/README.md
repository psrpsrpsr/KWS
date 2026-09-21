# W2a: configuration shadow and asynchronous job ledger

This is a bounded W2 implementation, **not W3 or the complete M2 milestone**.
No new production RTL or W1 source is modified. The standalone runner imports
and hashes the unchanged W1 execution/verdict helpers.

## Components and objects

The component selftest instantiates `collector` (`uvm_component`), `scoreboard`
(`uvm_scoreboard`) and `sink` (`uvm_component`) under the test. The sink is a
selftest receiver, not the future numerical reference adapter. Request/result
transactions and byte shadows are `uvm_object` descendants. TLM ports/imps are
component members, not nodes in the component tree.

The DUT CSR test derives from the existing W1 CSR test. It adds a collector and a
reason-aware bridge to the same passive AXI-Lite monitor; the existing CSR
scoreboard independently checks stimulus intent against real bus responses.
The HDL wrapper reuses the existing actual `abi2_kws_axi_top` and Macro model.

## Ownership and checked boundary

- Successful first-visible responses update shadow once; response completion
  only retires bus ownership. SLVERR and zero-strobe commands do not create jobs.
- Candidate START snapshots freeze on paired AW/W; successful first BVALID
  confirms acceptance independently of BREADY. Epoch, submission UID, software
  model-publication generation, program generation and job ID form a key.
- Descriptor banks, byte validity, staging CLEAR/COMMIT, model metadata and
  Weight/Parameter/LUT portal writes are reconstructed from accepted writes.
  Model CLEAR invalidates publication without pretending physical RAM cleared.
- Reference input is an independent scenario-owned object. Unknown/unwritten
  bytes remain unknown. Every retained/publication object is copied; byte
  snapshots reject writes. Later model/config/input writes cannot repair an
  already-frozen request.
- Expected/actual summaries may arrive in either order. The ledger checks
  output address/bytes/count/status/final-B ordering, duplicates, stale epochs
  and exact retirement/cancellation accounting. Actual summary construction
  from AXI/CSR/IRQ is still W3 work; the ledger does not inspect DUT internals.
- Reset cancellation is explicit and counted, never a soft-abort shortcut.
  W1's combined reset/flush event cannot safely identify persistent config.
  The CSR bridge handles observed hard reset; flush fails closed pending W4
  reconciliation, including commit-visible/response-cancelled races.

## What the tests do not prove

`w2` feeds synthetic monitor-shaped objects through real UVM TLM connections.
Its 69 descriptor records are a patterned transport fixture, **not an executable
BCResNet program**. Its fixed result vectors test checkers, not a numerical NPU
oracle. Cycle stamps are synthetic and do not constitute actual bus stall bins.

`w2csr` uses a real DUT and passive monitor, but still runs only the existing
36-access unconfigured control-plane scenario. No valid NPU START, full model
portal load, payload DMA, numerical inference, guard check or IRQ completion is
claimed. Protocol legality remains with the bus monitor and later job checker;
the shadow is not a complete CSR error-response predictor or image validator.

## Reproduce

Run at the target/workspace root:

```powershell
python scripts/run_abi2_uvm_w2.py --suite w2 --seed 1 --seed 7 --all-negatives
python scripts/run_abi2_uvm_w2.py --suite w2csr --seed 1 --seed 7 --stage-timeout 600
python -m unittest tools.test_run_abi2_uvm_w2 tools.test_run_abi2_uvm tools.test_audit_abi2_uvm_runs
```

XSim 2021.1 / UVM 1.2, unique retained build directories, sequential EDA and
compile-once/run-many per invocation. Exact-checker negative children must have
one designated UVM_ERROR, no unrelated errors, nonzero checks and zero pending;
they remain ordinary failures with a separately accepted expected rejection.
Different seeds vary the all-WSTRB test data, not a full constrained-random
system coverage campaign. Native coverage closure is not claimed.
