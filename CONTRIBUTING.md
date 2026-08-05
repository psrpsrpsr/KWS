# Contributing

This repository uses a small, stable integration contract for the single-Macro
NPU baseline. Keep `main` buildable and make interface changes explicit.

## Change checklist

Before handing a module to the integrator:

1. Rebase on the current integration baseline.
2. Run `make check` (or the equivalent Python commands documented in
   `README.md`).
3. Include normal, backpressure, boundary, and error tests where applicable.
4. Do not duplicate public structs or enums outside `npu_types_pkg.sv`.
5. Document any protocol, register-map, or trace-format change.

## RTL conventions

- SystemVerilog-2012, one module per file.
- Every project-owned `.sv` compilation unit begins with
  `` `timescale 1ns/1ps``. Do not depend on file order or a simulator-specific
  time-unit override. Imported files under `rtl/vendor/` or `rtl/ip/` retain
  their supplied timebase and must not be overridden globally.
- One clock domain in v0.1: `clk_i`; active-low reset: `rst_ni`. The v0.1 RTL
  uses asynchronous assertion where shown by the module implementation.
- Sequential logic uses `always_ff`; combinational logic uses `always_comb`.
- State and externally visible widths use named types or parameters.
- Streaming interfaces use `valid`/`ready`; payload remains stable while
  `valid && !ready`.
- Errors remain observable until software clears them.
- No module may rely on an unbounded response time. Controllers must expose or
  implement a timeout path before the real Macro RTL is integrated.

## Integration policy

The behavior model is the reference integration target until the complete
descriptor-to-interrupt smoke test passes. Replace one behavior block at a time
and run the regression after every replacement.

Each regression case must select exactly one top module and run in its own work
directory. Shared RTL and testbenches must not use simulator-specific language
extensions. Record the simulator name/version and suite with integration
results. XSIM is the primary local four-state lane; once the licensed VCS lane
is available, run it for key changes and at least daily, and treat VCS as the
authoritative compatibility result.
