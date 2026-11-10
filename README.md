# Single-Macro NPU RTL

**2026-11-10 current status:** Linux Questa full-SoC runs use the real CPU and
bare-metal C firmware, with result IRQ16 notifications and WFI by default.
Real 48k PCM / 199 records, complete history warmup, ring-full recovery with
two restarts, AXI stalls and polling compatibility are verified. Start with
[the test/firmware guide](scripts/fullsoc/README.md),
[IRQ acceptance](docs/versioning/versions/kws-fullsoc-irq-r1-20261109.md), and
[R3 architecture overview](docs/overview/KWS_NPU架构与SoC调试进度_20261110_R3.docx).
This is digital simulation, not board Flash boot or physical power signoff.
The dated October notes below retain their historical scope; the XSim failure
does not describe the current Linux Questa result.

当前版本统一称 **ABI2 NPU V3 / STR1 会话协议**；模型镜像 ABI 2.1 与会话线上格式 1.1 分开编号。默认由 SoC 提供 I2S BCLK/WS。参见 [版本与时钟契约](docs/architecture/kws_abi2_version_clock_contract.md)、[Linux 耗时与 FPGA 选型](docs/architecture/kws_linux_runtime_fpga_budget_20261105.md)。

Production RTL: **`rtl/kws/`**. See [directory/build guide](docs/architecture/kws_rtl_layout_r1.md).
`rtl/v1/` retains legacy finite/A24 modules; directory names no longer encode the product release.

> **Current product: KWS V3 (2026-10-28).** Default VB31/VP31 BN/ReLU model,
> N32/M4/R18 Macro interface and STR1-only continuous I2S listening.
> Read the [V3 release record](docs/versioning/versions/kws-v3-20261028.md),
> [architecture and lifecycle](docs/architecture/kws_v3_str1_architecture.md), and
> [asset recovery / V3 build commands](releases/kws-v3-20261028/README.md).
> 48,000 PCM subsystem validation passed. Full-SoC XSim elaboration remains
> blocked in the existing fpnew library; physical Macro/power and CPU boot are
> not signed off. V2 tags retain finite support. The v0.1 description below is historical.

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
