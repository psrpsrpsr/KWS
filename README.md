# Single-Macro NPU RTL

> **Current product: KWS V2 (2026-10-27).** CAF1 causal inference, Hamming FE and
> STR1 ABI 1.1 continuous I2S listening are implemented alongside finite tasks.
> Read the [V2 release record](docs/versioning/versions/kws-v2-20261027.md),
> [SoC architecture](docs/architecture/kws_soc_str1_v1_1.md), and
> [handoff guide](SOC_INTEGRATION_HANDOFF_20261026.md).
> Subsystem tests passed; full-SoC elaboration is blocked by the existing XSim
> 2021.1 fpnew issue. [V3 STR1-only](docs/plans/kws_v3_str1_only_plan.md) is a plan,
> not implemented RTL. The v0.1 description below is historical.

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

The memory slave and Macro are behavioral, but payload movement is real: the
RTL issues AXI reads, stores signed INT8 operands, performs a data-driven DOT,
quantizes the signed INT24 result, and waits for the AXI write response before
raising completion. Their ports are provisional, versioned replacement
boundaries for this feature branch.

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
# Or select the primary four-state local backend explicitly:
python scripts/run_regression.py --sim xsim
```

On a machine with GNU Make, the same entry points are available as:

```text
make help
make check
make smoke
make regress
```

## Simulator backends

`--sim auto` selects XSIM first, then Icarus, then Verilator. VCS is only used
when selected explicitly with `--sim vcs`, so an automatic local run never
checks out a VCS license. If no RTL simulator is found, RTL compilation and
simulation are reported as `SKIP`; with the default `all` suite, structure,
vector, comparison, and host-software checks still run, and the summary is
marked `INCOMPLETE`. A skipped RTL simulation is not evidence that the RTL
compiles.

For XSIM, the runner resolves all three commands (`xvlog`, `xelab`, and
`xsim`) in this order:

1. `--xsim-bin <directory>`;
2. `NPU_XSIM_BIN`, `XILINX_VIVADO`, or `VIVADO_HOME`;
3. `PATH`;
4. installed Vivado/Vitis entries in the Windows registry;
5. standard `C:/AMD/Vivado` and `C:/Xilinx/Vivado` installations.

Examples:

```powershell
python scripts/run_regression.py --suite all --sim xsim
python scripts/run_regression.py --suite all --sim xsim --xsim-bin C:/AMD/Vivado/2025.1/bin
make regress SIM=xsim XSIM_BIN=C:/AMD/Vivado/2025.1/bin
```

Every test has an explicit top and an isolated temporary work directory under
`build/`, preventing simulator work libraries and logs from polluting the
repository root. All shared SystemVerilog compilation units declare a
`1ns/1ps` timebase. Each smoke result is compared inside its isolated work
directory; after a successful comparison, the last passing output is published
atomically to `build/rtl_smoke_output.hex` for inspection.

For CI, select `--sim xsim`, `--sim iverilog`, `--sim verilator`, or
`--sim vcs` explicitly so a missing requested simulator fails any suite that
runs RTL. The VCS adapter resolves `NPU_VCS_BIN`, then `$VCS_HOME/bin`, then
`PATH`, and uses the same source manifest, top modules, timebase, and output
comparison as the local backends. It must still be validated on the licensed
Linux environment; once validated, VCS becomes the authoritative compatibility
and regression lane, while XSIM remains the primary local functional simulator.

When the RTL smoke runs, it reads the committed byte from the modeled memory
and writes `build/rtl_smoke_output.hex`; it also emits
`build/rtl_smoke_trace.csv`. The regression compares both artifacts with their
software-generated golden files. The test additionally checks the expected
byte-read address sequence and transfer counts, operand-buffer routing, output
guard bytes, deterministic AR/AW/W ready stalls, and B-response-before-IRQ. A
separate Macro unit test covers signed product extremes, response backpressure,
and the 256-element limit.

## Definition of done for v0.1

The baseline is complete when a CPU writes exactly one descriptor and starts
the NPU, the expected INT8 output is written to the modeled memory, and the CPU
observes and clears the completion interrupt. The RTL trace must match the
generated smoke golden trace, followed by backpressure, timeout, malformed
descriptor, alignment, and quantization-boundary tests.

See [architecture](docs/architecture.md), [interface contracts](docs/interfaces.md),
[provisional data-path spec](docs/data_path_spec.md),
[integration guide](docs/integration.md), and
[known limitations](docs/known_limitations.md) for the current design contract.
