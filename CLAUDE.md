# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

FPGA deployment of **BCResNet-1** (Broadcasted Residual Network, Qualcomm Interspeech 2021) for
12-class keyword spotting, targeting **Zynq-7020 (`xc7z020clg400-2`)**. The PyTorch reference is in
`bcresnet-main/`; the hand-written Verilog implementation lives in `KWS_serial/`. Everything runs as
integer-only fixed-point with weights quantized to int8 (from a QAT `.pth`).

## Where the code actually is

The working-directory root (`e:\vivado_pj\KWS\`) is **not** a git repo — it is a scratchpad full of
Vivado-generated project directories (`*_impl/`, `*_debug_impl/`, `kws_synth_*`, `kws_top_*`, etc.).
These are disposable: every `run_*.tcl` deletes and recreates its project from scratch. Do not treat
them as source.

**The real repository is `KWS_serial/`** (git; remote = **github.com/psrpsrpsr/KWS**; baseline branch
`dual_engine_dev`, feature work on `feature/*` branches). All authored content lives there:

- `KWS_serial/src/` — Verilog RTL (model: kws_top / body / classifier / primitives)
- `KWS_serial/src/preproc/` — preprocessor RTL (`until_fft_top.v`, `reflect_paddding.v` (sic), `hamming_window_top.v`, `fft_top.v`, `mel_filter_bank_top.v`, `axis_log2.v`, legacy `preprocessor.v`) — vendored 2026-07-14 from the scattered root projects; these in-repo copies are the canonical ones referenced by all build scripts
- `KWS_serial/ip/` — hand-configured Vivado IP definitions (`.xci`) for the preprocessor (audio RAM, hamming ROM/mult, FFT512, mel ROM/mult, legacy CORDIC) + `ip/coe/` coefficient data. The two ROM `.xci` reference their `.coe` by **absolute path** (`E:/vivado_pj/KWS/KWS_serial/ip/coe/...`) because Vivado 2019.2 resolves relative coe paths unreliably at re-customization — if the repo ever moves, patch those two `.xci`
- `KWS_serial/model/` — QAT checkpoints (`qat_1205_true_quant_8bit.pth` = single source of truth), float baseline `.pth`, QAT/analysis python scripts, training logs
- `KWS_serial/tb/` — testbenches (`tb/preproc/` covers the preprocessor chain)
- `KWS_serial/scripts/` — TCL build/sim/synth scripts, Python parameter generators, and the generated `.coe`/`.hex` artifacts
- `KWS_serial/doc/` — design docs (read these first; see below)
- `KWS_serial/vitis_app/` — bare-metal C for the ARM PS (`kws_main.c`)
- `KWS_serial/constraints/` — XDC

The old out-of-repo source trees (`reflect_padding/`, `hamming_window/`, `fft512_Useip/`, `mel_fliter/`,
`Logarithmic_Transformation/`, `Energy_Quantization/`, `preprocessor/`, `current_script/`, `CONV2D/`,
`BatchNorm_Relu_fused/`, `conv1x1_bn_relu/`, `dw_conv2d_3x1_ssn/`, `_sim_cls/`) were archived to
`_legacy_archive_2026-07-15.tar.gz` (sources only, Vivado outputs excluded) and deleted on 2026-07-15,
along with ~104 GB of disposable `*_impl` project residue. Kept on disk: `kws_bd_2021*`,
`flash_prov_bd_2021`, `kws_vitis_ws*` (deployment artifacts — bit/XSA/ELF/ps7_init),
`kws_system_v3_impl` (verified sim project), `test/`+`audio/` (datasets referenced by gen scripts),
`27_audio_i2s_stream/` (ALINX I2S demo for upcoming mic integration).

The repo has a GitHub remote: **https://github.com/psrpsrpsr/KWS** (all branches + tags pushed
2026-07-15). Note GitHub's default branch is still the placeholder `main` — the mainline here is
`dual_engine_dev`.

`stable_V1/` is a manual full-tree snapshot of a known-good baseline (rollback point), mirrored under
`stable_V1/workspace_core/`. Git tags `stable-1.0`, `stable_V1`, `stable_V3` mark corresponding commits.

### Read these docs before doing anything substantial
- `KWS_serial/doc/progress_2026_06_22.md` — the progress master doc (merges the old step-by-step build log + current state): per-module sim results, resource numbers, **every bug fixed**, timing-fix + on-board verification. This is the source of truth for project state. (Supersedes the old `progress.md` / `progress_2026-06-16.md`.)
- `KWS_serial/doc/implementation_guide.md` — per-module interface/FSM/pipeline reference (Chinese). The fastest way to understand any module without reading RTL.
- `KWS_serial/doc/design_improvements.md` — quantization scheme rationale + the block offset LUT table.

## Toolchain

Two Vivado versions are used for two different jobs:
- **Vivado 2019.2** (`E:\vivado\Vivado\2019.2\`) — RTL synthesis & xsim simulation of `KWS_serial`.
- **Vivado 2021.1** — block design / PS integration / bitstream (`*_2021.tcl`, `kws_bd_2021/`).

Scripts hardcode absolute `E:/vivado_pj/KWS/...` paths, so run them from a Vivado shell, not relatively.

## Common commands

All TCL scripts are run in batch mode and self-contain IP creation + sources + sim/synth. From a
Vivado 2019.2 prompt (working dir `KWS_serial/scripts`):

```bat
:: Full system simulation (Header + Body×12 + Classifier), single real-audio sample
vivado -mode batch -source run_kws_top.tcl

:: Re-run just the testbench against an existing project (fast iteration, no IP rebuild)
vivado -mode batch -source resim_kws_top.tcl

:: Multi-sample regression (10 classes)
vivado -mode batch -source run_kws_multi.tcl

:: Synthesize full system and dump utilization/timing reports
vivado -mode batch -source synth_kws_top.tcl

:: A single module (pattern: run_<module>.tcl drives tb_<module>.v with gen_<module>_*.py vectors)
vivado -mode batch -source run_conv1x1.tcl      :: also run_dw_conv / run_avg_pool / run_dw1d / run_bcresblock / run_body_full / run_classifier ...
```

Each `run_*.tcl` ends with `launch_simulation; run <N>s; close_sim`. Testbenches self-check and print
`PASS`/`FAIL` counts (e.g. `12/12 PASS`). When `launch_simulation` hits a broken-pipe issue, the
direct-xsim fallback is `run_xsim_direct.bat` (xvlog → xelab → xsim by hand).

Bitstream / PS deployment (Vivado 2021.1): `create_bd_2021.tcl` (block design) → `create_vitis_2021.tcl`
(Vitis app) → `hw_download_vivado.tcl` / XSCT flow (see implementation_guide.md §11.5).

## Parameter pipeline (weights → hardware)

`scripts/gen_all_coe_from_pth.py` is the **single source of truth** for all weight/BN `.coe` files. It
reads `quantized_state_dict` (int8 tensors) + `quantization_info` (per-layer scales) directly from the
QAT checkpoint (`KWS_serial/model/qat_1205_true_quant_8bit.pth`) — **never parse the JSON dump**
(`manual_true_quantized_8bit_model_*.json`); a regex parsing bug there mixes key-name digits into
weight arrays (see design_improvements.md §5).

`scripts/integer_inference.py` is the bit-exact Python reference that must use the *same* `.pth` source;
it generates the expected-output `.hex` vectors testbenches compare against.

When weights change: regenerate `.coe` with `gen_all_coe_from_pth.py`, regenerate test vectors with
`integer_inference.py` (+ `gen_real_audio_test.py` / `gen_kws_top_test.py`), then re-run sims.

## Quantization scheme (must hold across all modules)

- `ACT_SCALE = 4096` (Q12) — uniform activation fixed-point scale; keeps BN bias from truncating to 0.
- `BN_SHIFT = 16` — BN multiply uses 16 fractional bits: `bn_out = (acc * bn_mult_q) >>> 16 + bn_add_q`, where `bn_mult_q = round(fused_scale/weight_scale * 2^16)`, `bn_add_q = round(fused_bias * ACT_SCALE)`.
- No-BN layers (pointwise conv, DW5×5, FC) use a runtime/compile-time **right shift** by `log2(weight_scale)` instead of a BN multiply (ports like `pw_output_shift`, params like `OUTPUT_SHIFT`).
- All output nodes saturate to their declared signed width.

## Architecture (big picture)

Data flow: `Audio(16b)` → preprocessor → `kws_top` → `12 logits(24b)`. All inter-module interfaces are
**24-bit AXI-Stream, channel-serial** (`tdata/tvalid/tready/tlast`).

```
preprocessor_v3 : reflect_pad → hamming → FFT512 → power_spectrum_v2 → mel(40ch) → axis_log2
preproc_to_kws_bridge_v3 : log2(Q16.16) → ln×4096 (21-bit features)   [v3 system only]
kws_top : header_conv2d_v2 → body_engine_full(12 blocks) → classifier
   (1,40,101) → (16,20,101) → (20,5,101) → 12 logits
```

`kws_system_top_v3.v` wraps preprocessor + bridge + `kws_top`; `kws_top.v` is the model-only top used
for most verification.

### The dual-engine body — the central design idea
`body_engine_full.v` runs all 12 BCResBlocks on **two shared compute engines** (`u_eng_trans` for
transition blocks, `u_eng_nontrans` for non-transition + shortcut blocks). It is an FSM scheduler with:
- a **ping-pong BRAM pair** (`body_fmap_bram`, 32768×24 each) alternating source/dest every block,
- a **compile-time block config LUT** (channels, H, stride, dilation, and per-block ROM offsets into unified weight ROMs) — the offset table is in design_improvements.md.

This replaced an earlier 8-engine design and cut LUT ~54% (111,803 → ~51,160). **LUT is the binding
resource** (~96% of 53,200). FF/BRAM/DSP have headroom.

### `_rt` (runtime-configurable) vs plain modules
Compute primitives exist in two flavors:
- `conv1x1_serial.v`, `dw_conv2d_3x1_serial.v`, … — original **compile-time-parameterized** versions (used standalone and in the classifier).
- `conv1x1_serial_rt.v`, `dw_conv2d_3x1_serial_rt.v`, `avg_pool_freq_rt.v`, `dw_conv1d_1x3_silu_rt.v`, `pw_conv1x1_core_rt.v`, `residual_add_relu_rt.v`, `bcresblock_engine_rt.v` — **runtime-configured** versions that take channel/H/stride/dilation/offset/shift as input *ports*, so one instance serves many blocks. The dual-engine body uses the `_rt` variants.

When editing a compute module, decide which flavor applies — do not assume changes propagate between
them. (`.v.bak` files are stale; ignore.)

### BCResBlock internal path (`bcresblock_engine_rt`)
`[opt. transition conv1x1+BN+ReLU] → dw_conv2d_3x1+SSN → stream_fork →{ avg_pool_freq → dw_conv1d_1x3+SiLU → pw_conv1x1 }` and the forked branch buffers through `axis_fifo_bram` into `residual_add_relu`. The FIFO decoupling is **required to avoid deadlock** (f2 path back-pressuring f1 via the fork — see design_improvements.md §10).

## RTL conventions (follow these — they are load-bearing)

These are documented at length in implementation_guide.md appendix and the project memory; the essentials:

- **2-channel parallelism**: every compute module processes an even/odd output-channel pair per round (`ch_e = round*2`, `ch_o = round*2+1`); output even then odd. Total rounds = `c_out/2`.
- **All BRAM/ROM/multipliers are Xilinx IP** — no inferred memories, no wide combinational `*`. Conv datapath multipliers use `Use_Mults` (DSP); BN/aux multipliers use `Use_LUTs` (`bn_mult`, 34×16, 4-stage). Check generated IP sim-model latency/`C_HAS_ENA` before wiring pipelines.
- **`S_ADDR` pipeline state**: insert a register stage between ROM read and the MAC to break the ROM→DSP combinational path (`w_data_r <= ROM_out;` then `acc += in * w_data_r;`).
- **Registered address counters**: ROM addresses are accumulated (`base += stride` per round) rather than computed with combinational multiply — and arithmetic widths are written explicitly to prevent truncation (a recurring past bug).
- **Pipeline alignment**: track valid/pad/last through shift registers; insert a gap cycle between rounds so the next round's multiplier output doesn't corrupt this round's accumulator.
- **Testbench timing**: drive inputs with `#1` after the clock edge, sample with `#2`; back-pressure loop `while(!tready) @(posedge clk); #1;`.

## PS-side gotchas (`vitis_app/kws_main.c`)
- DMA is simple mode, polling. **Start S2MM (receive) before MM2S (send)**, or PL output is lost.
- Between samples, pulse PL reset via Zynq SLCR (`0xF8000240`) — unlock SLCR, assert, hold, deassert, lock.
- The BD does 24→32-bit logit widening by **sign-extension in the wrapper**, not `axis_dwidth_converter` (which byte-repacks and corrupts the logits — implementation_guide.md §11.2).
