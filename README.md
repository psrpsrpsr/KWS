# Single-Macro NPU RTL

This repository is the v0.1 integration baseline for a single-Macro NPU. The
target transaction is:

```text
CPU submits one descriptor
  -> DMA loads input and weight data
  -> controller programs and starts one Macro
  -> 24-bit results are quantized and saturated to INT8
  -> DMA writes output data back
  -> completion status and interrupt are raised
```

The initial Macro and memory paths are intentionally behavioral. Their ports
are stable integration contracts so that implementation RTL can replace them
incrementally.

## Repository layout

```text
rtl/                 Synthesizable RTL and the temporary Macro behavior model
tb/                  Unit and end-to-end SystemVerilog tests
vectors/             Checked-in smoke inputs, expected outputs, and traces
sw/                  Register definitions, driver, and host-MMIO smoke example
scripts/             Structure checks, vector generation, comparison, regression
docs/                Architecture, interfaces, and integration guidance
build/               Generated output (ignored by Git)
```

## Quick start

The scripts require Python 3.10 or newer and use only the standard library.

```powershell
python scripts/check_structure.py
python scripts/lint_rtl.py --tool auto
python scripts/gen_smoke_vectors.py --check
python scripts/compare_trace.py --expected vectors/golden/smoke_trace.csv --actual vectors/golden/smoke_trace.csv
python scripts/run_regression.py --sim auto
```

On a machine with GNU Make, the same entry points are available as:

```text
make help
make check
make smoke
make regress
```

`--sim auto` uses an installed supported simulator. If no RTL simulator is
found, RTL compilation/simulation is reported as `SKIP`; structure, vector,
comparison, and host-software checks still run, and the summary is marked
`INCOMPLETE`. A skipped RTL simulation is not evidence that the RTL compiles.
For CI, select `--sim iverilog` or `--sim verilator` explicitly so a missing
simulator fails the job.

When the RTL smoke runs, it writes `build/rtl_smoke_output.hex`; the regression
compares that actual writeback against `vectors/golden/smoke_output.hex`.
Actual RTL event-trace generation is a documented follow-up rather than a
claimed v0.1 result.

## Definition of done for v0.1

The baseline is complete when a CPU writes exactly one descriptor and starts
the NPU, the expected INT8 output is written to the modeled memory, and the CPU
observes and clears the completion interrupt. The RTL trace must match the
software reference trace, followed by backpressure, timeout, malformed
descriptor, alignment, and quantization-boundary tests.

See [architecture](docs/architecture.md), [interface contracts](docs/interfaces.md),
[integration guide](docs/integration.md), and [known limitations](docs/known_limitations.md)
for the current design contract.
