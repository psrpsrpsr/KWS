# KWS Serial Architecture — Implementation Progress

## Overall Plan
See: `c:\Users\15127\.cursor\plans\kws_fpga_deployment_83715e7f.plan.md`

## Completed Modules

### Header Conv2D (Step 0) — DONE
- **RTL**: `KWS_serial/src/header_conv2d_v2.v`
- **TB**: `KWS_serial/tb/tb_header_conv2d_v2.v`
- **Vivado project**: `KWS_serial_v2_impl/` (xpr name: KWS_serial_v2g)
- **Params**: `KWS_serial/scripts/gen_header_v2_params.py`
- **Tcl**: `KWS_serial/scripts/run_header_v2.tcl`, `resim_v2.tcl`
- **Sim result**: 32320/32320 PASS
- **Resources**: 8 DSP, ~700 LUT, 2.5 BRAM
- **Key IPs**: header_v2_input_ram, header_v2_wrom_a/b, header_v2_mult, bn_mult, header_v2_bn_scale/bias
- **Design doc**: `KWS_serial/doc/HEAD_V2_design.md`

### Existing Parallel Modules (reference, NOT serial)
These are fully verified parallel (wide-bus) implementations. They serve as **functional reference** but need rewriting for serial interface:

| Module | Directory | Status |
|--------|-----------|--------|
| Conv1x1+BN+ReLU | `conv1x1_bn_relu/` | Parallel ref only (impl deleted, superseded by serial) |
| DW Conv(3,1)+SSN | `dw_conv2d_3x1_ssn/` | Parallel ref only (impl deleted, superseded by serial) |
| BatchNorm+ReLU fused | `BatchNorm_Relu_fused/` | Parallel ref only |
| Header Conv2D (parallel) | `CONV2D/` | Parallel ref only, superseded by v2 |

### Preprocessor (pre-existing)
- `preprocessor/` — complete pipeline: reflect_pad → hamming → FFT → energy → mel → log
- All sub-modules verified individually

### Step 1: conv1x1_serial — DONE
- **RTL**: `KWS_serial/src/conv1x1_serial.v`
- **TB**: `KWS_serial/tb/tb_conv1x1_serial.v`
- **Params**: `KWS_serial/scripts/gen_conv1x1_params.py` (Stage0.Block0: C_IN=16, C_OUT=8)
- **Tcl**: `KWS_serial/scripts/run_conv1x1.tcl`
- **Vivado project**: `conv1x1_serial_impl/`
- **Sim result**: 16160/16160 PASS
- **Resources**: 2 DSP, ~1622 LUT, 0 BRAM
- **Key IPs**: conv1x1_weight_rom (dist_mem 128x8, x2), bn_mult, conv1x1_bn_scale/bias
- **Design**: FSM-based sequential MAC (no pipeline), BN via bn_mult IP (4cc)
- **Features**: BN_ENABLE parameter for reuse as pointwise conv (Step 5)

### Step 2: dw_conv2d_3x1_serial — DONE
- **RTL**: `KWS_serial/src/dw_conv2d_3x1_serial.v`
- **TB**: `KWS_serial/tb/tb_dw_conv2d_3x1_serial.v`
- **Params**: `KWS_serial/scripts/gen_dw_conv_params.py` (Stage0.Block0: C=8, H=20, stride=1)
- **Tcl**: `KWS_serial/scripts/run_dw_conv.tcl`
- **Vivado project**: `dw_conv_serial_impl/`
- **Sim result**: 16160/16160 PASS (re-verified after ROM addr fix)
- **Resources**: 6 DSP, ~1803 LUT, 0 BRAM
- **Key IPs**: dw_weight_rom (dist_mem 32x8, x6), bn_mult, dw_ssn_scale/bias (dist_mem 64x16)
- **Design**: FSM sequential, line buffer in reg arrays, SSN via bn_mult IP (4cc)
- **Bugs fixed**:
  1. Column transition logic — moved from S_SHIFT to S_NEXT
  2. Weight ROM address width — explicit 5-bit arithmetic to prevent truncation (from Step 4 debug)

### Step 3: avg_pool_freq — DONE
- **RTL**: `KWS_serial/src/avg_pool_freq.v`
- **TB**: `KWS_serial/tb/tb_avg_pool_freq.v`
- **Params**: `KWS_serial/scripts/gen_avg_pool_test.py` (C=8, H=20, W=101)
- **Tcl**: `KWS_serial/scripts/run_avg_pool.tcl`
- **Vivado project**: `avg_pool_impl/`
- **Sim result**: 808/808 PASS
- **Resources**: 0 DSP, ~680 LUT, ~351 FF, 0 BRAM
- **Design**: FSM sequential, 32-bit accumulator array, division via (acc*3277)>>>16
- **No IP cores needed**

### Step 4: dw_conv1d_1x3_silu — DONE
- **RTL**: `KWS_serial/src/dw_conv1d_1x3_silu.v`
- **TB**: `KWS_serial/tb/tb_dw_conv1d_1x3_silu.v`
- **Params**: `KWS_serial/scripts/gen_dw1d_params.py` (Stage0.Block0: C=8, W=101, dilation=1)
- **Tcl**: `KWS_serial/scripts/run_dw1d.tcl`
- **Vivado project**: `dw1d_impl2/`
- **Sim result**: 808/808 PASS
- **Resources**: 8 DSP, ~2079 LUT, 0 BRAM
- **Key IPs**: dw1d_weight_rom (dist_mem 32x8, x6), bn_mult, dw1d_bn_scale/bias, sigmoid_lut (dist_mem 256x8, x2)
- **Design**: FSM + column buffer (reg array) + conv + BN + SiLU via sigmoid LUT
- **Bugs fixed**:
  1. BN ROM address width mismatch (3-bit ch connected to 4-bit ROM port)
  2. Weight ROM address arithmetic truncation ({idx_round,1'b0}*3 truncated to 3-bit)
  3. col_buf shift race condition: in_buf[C-1] non-blocking update vs col_buf shift in same cycle.
     Fix: added S_SHIFT state to separate in_buf update from col_buf shift by 1 cycle.

### Step 5: conv1x1_pointwise (BN_ENABLE=0) — DONE
- **RTL**: Reuses `KWS_serial/src/conv1x1_serial.v` with `BN_ENABLE=0`
- **Wrapper**: `KWS_serial/src/pw_conv1x1_wrapper.v` (for standalone synthesis)
- **TB**: `KWS_serial/tb/tb_pw_conv1x1.v`
- **Params**: `KWS_serial/scripts/gen_pw_conv1x1_params.py` (Stage0.Block0: C_IN=C_OUT=8)
- **Tcl**: `KWS_serial/scripts/run_pw_conv1x1.tcl`, `synth_pw_conv1x1.tcl`
- **Vivado project**: `pw_conv1x1_impl/`
- **Sim result**: 808/808 PASS
- **Resources**: 2 DSP, ~1343 LUT, ~1560 FF, 0 BRAM
- **Key IPs**: conv1x1_weight_rom (dist_mem 64x8, x2), bn_mult (identity: scale=256, bias=0)
- **Design**: Reuses conv1x1_serial FSM with BN_ENABLE=0
  - BN path becomes identity: acc * 256 >>> 8 = acc
  - Output: signed saturation to 24-bit (no ReLU)
- **RTL fix applied**: Added signed saturation for BN_ENABLE=0 branch (was truncating before)
- **Design doc**: `KWS_serial/doc/step5_pw_conv1x1_plan.md`

### Step 6: residual_add_relu — DONE
- **RTL**: `KWS_serial/src/residual_add_relu.v`
- **TB**: `KWS_serial/tb/tb_residual_add_relu.v`
- **Params**: `KWS_serial/scripts/gen_res_add_test.py` (Stage0.Block0: C=8, H=20, W=101, HAS_SHORTCUT=0)
- **Tcl**: `KWS_serial/scripts/run_res_add.tcl`
- **Vivado project**: `res_add_impl/`
- **Sim result**: 16160/16160 PASS
- **Resources**: 0 DSP, ~271 LUT, ~354 FF, 11 BRAM36 (7.86%)
- **Key IPs**: res_aux_bram (blk_mem_gen SDP 16384x24, latency=1)
- **Design**: 2-phase FSM
  - Phase 1: Store aux_2d_res (C,H,W) into BRAM sequentially
  - Phase 2: For each column, receive f1_out C channels, then read BRAM + broadcast f1 over H rows + ReLU
  - add_relu function: 26-bit signed sum -> ReLU clamp to 24-bit unsigned
  - HAS_SHORTCUT parameter for non-transition blocks (optional 3rd addend)
- **Design doc**: `KWS_serial/doc/step6_res_add_plan.md`

### Step 7: bcresblock_engine — DONE
- **RTL**: `KWS_serial/src/bcresblock_engine.v` (top), `stream_fork.v`, `pw_conv1x1_core.v`, `axis_fifo_simple.v`
- **TB**: `KWS_serial/tb/tb_bcresblock_engine.v`
- **Params**: `KWS_serial/scripts/gen_bcresblock_test.py` (Stage0.Block0: C_IN=16, C_OUT=8, H=20, W=101, transition)
- **Tcl**: `KWS_serial/scripts/run_bcresblock.tcl`
- **Vivado project**: `bcresblock_impl/`
- **Sim result**: 16160/16160 PASS (end-to-end)
- **Key IPs**: 13 total (conv1x1_weight_rom, conv1x1_bn_scale/bias, dw_weight_rom, dw_ssn_scale/bias, dw1d_weight_rom, dw1d_bn_scale/bias, sigmoid_lut, pw_weight_rom, bn_mult, res_aux_bram)
- **Design**: Pure structural wiring of 6 sub-modules
  - stream_fork: AXI-Stream 1-to-2 fork (dw_conv output -> avg_pool + res_add aux)
  - axis_fifo_simple: 1024-deep FIFO between avg_pool output and dw1d input to prevent deadlock
  - pw_conv1x1_core: conv1x1_serial clone with ROM renamed to pw_weight_rom
  - HAS_TRANSITION parameter to bypass transition conv1x1
  - HAS_SHORTCUT parameter for shortcut input to residual_add_relu
- **Bugs fixed**:
  1. Deadlock: avg_pool output blocked by f1 path not ready -> added FIFO to decouple
  2. BRAM collision: res_add_relu BRAM read port enabled during write phase -> disabled enb in S_STORE_AUX
  3. pw_weight_rom depth mismatch: ROM depth=128 vs addr width=6 bit -> changed to depth=64
- **Latency**: ~2.92ms for Stage0.Block0 @ 100MHz

### Step 8: body_engine — DONE
- **RTL**: `KWS_serial/src/body_engine.v` (top-level 2-block FSM + ping-pong BRAM)
- **Modified sub-modules**: Added ROM address offset ports to conv1x1_serial, pw_conv1x1_core, dw_conv2d_3x1_serial, dw_conv1d_1x3_silu, bcresblock_engine (backward compatible, default=0)
- **TB**: `KWS_serial/tb/tb_body_engine.v`
- **Params**: `KWS_serial/scripts/gen_body_params.py` (Block 0+1 unified ROMs + end-to-end test)
- **Tcl**: `KWS_serial/scripts/run_body.tcl`
- **Vivado project**: `body_impl/`
- **Sim result**: 16160/16160 PASS (Block 0 transition + Block 1 non-transition, end-to-end)
- **Key IPs**: 14 total (unified body_* ROMs for 2 blocks, body_fmap_bram x2, res_aux_bram, bn_mult)
- **Design**:
  - Two bcresblock_engine instances with different compile-time parameters
  - Ping-pong BRAM pair (32768x24 SDP each) for feature map buffering
  - Unified ROM with address offsets: Block 0 uses offset=0, Block 1 uses block-specific offsets
  - FSM: LOAD_EXT -> RD_BRAM_A -> Block0 -> WR_BRAM_B -> RD_BRAM_B -> Block1 -> WR_BRAM_A -> OUTPUT
  - Shortcut not yet implemented (HAS_SHORTCUT=0 for both blocks)
- **Verified backward compatibility**: Step 7 resim with offset=0 → 16160/16160 PASS
- **Latency**: ~5.4ms for Block 0+1 @ 100MHz

### Step 9: classifier — DONE
- **RTL**: `KWS_serial/src/classifier.v` (top), `dw_conv2d_5x5.v`, `global_avg_pool_w.v`, `conv1x1_bias.v`
- **TB**: `KWS_serial/tb/tb_classifier.v`
- **Params**: `KWS_serial/scripts/gen_classifier_params.py`
- **Tcl**: `KWS_serial/scripts/run_classifier.tcl`
- **Vivado project**: `classifier_impl/`
- **Sim result**: 12/12 PASS (end-to-end)
- **Key IPs**: cls_dw5x5_weight_rom (512x8), conv1x1_weight_rom (1024x8), conv1x1_bn_scale/bias (32x16), bn_mult, cls_fc_weight_rom (512x8), cls_fc_bias_rom (16x24)
- **Design**: 4-module pipeline
  - dw_conv2d_5x5: 5x5 depthwise conv, sequential 25-tap MAC, 5-col sliding window, (20,5,101)->(20,1,101)
  - conv1x1_serial: 20->32 + BN + ReLU (reuse Step 1 module)
  - global_avg_pool_w: accumulate C channels over W=101 columns, divide by 101
  - conv1x1_bias: 32->12 FC + int8 bias, no BN/ReLU
- **Latency**: ~740us for full classifier @ 100MHz

### Step 10a: body_engine_full (12-block) — DONE
- **RTL**: `KWS_serial/src/body_engine_full.v` (8 engines + 12-block FSM + ping-pong BRAM)
- **TB**: `KWS_serial/tb/tb_body_engine_full.v` (with watchdog + progress monitor)
- **Params**: `KWS_serial/scripts/gen_body_full_params.py` (all 12 block unified ROMs + offset table)
- **Tcl**: `KWS_serial/scripts/run_body_full.tcl`
- **Vivado project**: `body_full_impl/`
- **Sim result**: 10100/10100 PASS (all 12 blocks end-to-end)
- **Latency**: ~20.8s simulated time @ 100MHz
- **Critical bugs fixed**:
  1. dw_conv2d_3x1_serial: STRIDE_H was not implemented (stride always 1) -> added stride skip logic
  2. dw_conv2d_3x1_serial: tlast used geometric condition instead of in_last_frame -> fixed
  3. bcresblock_engine: avg_pool_freq DIV_M not passed (always used H=20 default) -> computed from H_OUT
  4. body_engine_full: multiple always blocks driving same reg -> merged into single block
  5. body_engine_full: wire array dynamic indexing -> explicit case mux
  6. body_engine_full: count-based wr_done instead of relying on engine tlast
  7. Watchdog timer for deadlock detection

### Step 10b: kws_top — DONE
- **RTL**: `KWS_serial/src/kws_top.v` (Header -> Body -> Classifier cascade)
- **TB**: `KWS_serial/tb/tb_kws_top.v` (tolerance-based comparison, TOLERANCE=50)
- **Params**: `KWS_serial/scripts/gen_all_coe_from_pth.py` (unified .pth-based .coe generation), `gen_real_audio_test.py` (test vectors via integer_inference.py)
- **Tcl**: `KWS_serial/scripts/run_kws_top.tcl`, `resim_kws_top.tcl`
- **Vivado project**: `kws_top_impl/`
- **Sim result (single)**: **12/12 PASS** (max diff=18, tolerance=50, argmax correct)
- **Sim result (multi)**: **10/10 classification correct** (10 classes x 1 sample, 8/120 logits exceed tol=50)
- **Python reference accuracy**: 80% (24/30) on 10-class x 3 samples; 100% (10/10) on first sample per class
- **System latency**: ~22.9ms per frame @ 100MHz
- **Synthesis (xc7z020clg400-2)**:
  - LUT: 111,803 / 53,200 (210.2%) — **较 stable-1.0 降低约 50%，主要瓶颈转为 8 套 engine 常驻复制**
  - FF: 103,361 / 106,400 (97.1%) — **已压回器件容量内**
  - BRAM: 135.5 / 140 (96.8%)
  - DSP: 148 / 220 (67.3%)
  - **当前主要下一步：将 `body_engine_full` 从 8 engine 收缩为 2 engine（transition / non-transition）**
- **Design**: Pure structural cascade — Header -> Body(12 block) -> Classifier
- **Merged ROMs**: conv1x1_weight_rom (2048x8), conv1x1_bn_scale/bias (128x16) shared between body and classifier with offset
- **Quantization**: ACT_SCALE=4096 (Q12), BN_SHIFT=16, per-layer weight scale from .pth
- **Parameter source**: All .coe files generated from .pth via `gen_all_coe_from_pth.py` (fixed JSON parsing bug)
- **Design improvements doc**: `KWS_serial/doc/design_improvements.md`
- **Stable snapshot**: `stable-1.0` 为原始全链可工作版本；即将建立 `stable_V1` 作为当前优化后可回退基线

### Step 11: dual-engine body prototype — IN PROGRESS
- **Branch**: `dual_engine_dev`
- **Stable rollback point**: git tag `stable_V1` + manual package `E:\vivado_pj\KWS\stable_V1\`
- **New RTL**:
  - `KWS_serial/src/body_engine_full.v` — refactored to 2 engines (`u_eng_trans`, `u_eng_nontrans`)
  - `KWS_serial/src/bcresblock_engine_rt.v`
  - `KWS_serial/src/conv1x1_serial_rt.v`
  - `KWS_serial/src/dw_conv2d_3x1_serial_rt.v`
  - `KWS_serial/src/avg_pool_freq_rt.v`
  - `KWS_serial/src/dw_conv1d_1x3_silu_rt.v`
  - `KWS_serial/src/pw_conv1x1_core_rt.v`
  - `KWS_serial/src/residual_add_relu_rt.v`
- **Single-block debug PASS**:
  - Block0 transition: PASS
  - Block1 non-transition + shortcut: PASS
  - Block2 transition (stride=2, dilation=2): PASS
- **Body debug PASS**:
  - `tb_body_debug.v` with `dbg_body_input.hex` / `dbg_body_expected.hex`
  - **10100/10100 PASS**
- **System debug PASS**:
  - `kws_top` single-sample simulation
  - **12/12 logits exact match** (diff=0 for all logits)
- **System multi-sample PASS**:
  - `tb_kws_multi.v`
  - **10/10 samples classified correctly**
  - **0/120 logit tolerance errors**
- **Dual-engine synthesis (xc7z020clg400-2)**:
  - first dual-engine version:
    - LUT: `75,030 / 53,200` (`141.0%`)
    - FF: `89,060 / 106,400` (`83.7%`)
    - BRAM: `72.5 / 140` (`51.8%`)
    - DSP: `58 / 220` (`26.4%`)
  - after `u_sc_fifo -> axis_fifo_bram`:
    - LUT: `66,883 / 53,200` (`125.7%`)
    - FF: `64,066 / 106,400` (`60.2%`)
    - BRAM: `73.5 / 140` (`52.5%`)
    - DSP: `58 / 220` (`26.4%`)
  - after `u_dw1d` runtime-LUT optimization:
    - LUT: `52,360 / 53,200` (`98.4%`)
    - FF: `56,184 / 106,400` (`52.8%`)
    - BRAM: `73.5 / 140` (`52.5%`)
    - DSP: `58 / 220` (`26.4%`)
  - after `u_dw_conv` runtime-LUT optimization:
    - LUT: `51,160 / 53,200` (`96.2%`)
    - FF: `54,848 / 106,400` (`51.6%`)
    - BRAM: `73.5 / 140` (`52.5%`)
    - DSP: `58 / 220` (`26.4%`)
- **Improvement vs 8-engine optimized baseline**:
  - LUT: `111,803 -> 51,160` (about `-54.2%`)
  - FF: `103,361 -> 54,848` (about `-47.0%`)
  - BRAM: `135.5 -> 73.5` (about `-45.8%`)
  - DSP: `148 -> 58` (about `-60.8%`)
- **Remaining work**:
  - clean debug-only prints / helper scripts and finalize dual-engine branch
  - rerun full 10-sample dual-engine regression after latest `u_sc_fifo + u_dw1d + u_dw_conv` optimizations
  - current largest LUT contributors from hierarchical report:
    - `u_body/u_eng_trans`: `18,308 LUT`
    - `u_body/u_eng_nontrans`: `16,243 LUT`
    - `u_cls/u_dw5x5`: `10,574 LUT`
  - `u_sc_fifo` has already been reduced from `7,857 LUT / 24,660 FF` to `112 LUT / 25 FF / 1 RAMB36`
  - `u_dw_conv` has already been reduced:
    - non-transition: `5,254 -> 4,646 LUT`
    - transition: `5,129 -> 4,577 LUT`
  - next highest-value logic target is classifier `u_dw5x5`

## All Modules Complete

| Step | Module | Sim Result |
|------|--------|------------|
| 0 | header_conv2d_v2 | 32320/32320 PASS |
| 1 | conv1x1_serial | 16160/16160 PASS |
| 2 | dw_conv2d_3x1_serial | 16160/16160 PASS |
| 3 | avg_pool_freq | 808/808 PASS |
| 4 | dw_conv1d_1x3_silu | 808/808 PASS |
| 5 | conv1x1_pointwise | 808/808 PASS |
| 6 | residual_add_relu | 16160/16160 PASS |
| 7 | bcresblock_engine | 16160/16160 PASS |
| 8 | body_engine (2-block) | 16160/16160 PASS |
| 9 | classifier | 12/12 PASS |
| 10a | body_engine_full (12-block) | 10100/10100 PASS |
| **10b** | **kws_top (full system)** | **12/12 PASS** (max diff=18, tolerance=50) |

## Key Design Decisions
- Parallelism = 2 (process 2 output channels per round)
- All interfaces: 24-bit AXI-Stream, channel-serial
- IP cores for all BRAM/ROM/multipliers (no reg arrays, no combo `*`)
- BN mult via bn_mult IP (34x16, 4cc LUT pipeline)
- Gap cycle between rounds to prevent pipeline boundary hazards
- Testbench: drive with #1, sample with #2

## Model Parameter Keys (from JSON)
```
Header:     cnn_head.0.weight, cnn_head.1.*
Block S.B:  BCBlocks.S.B.f2.0.block.0.weight (transition conv1x1)
            BCBlocks.S.B.f2.0.block.1.* (transition BN)
            BCBlocks.S.B.f2.1.block.0.weight (DW conv 3x1)
            BCBlocks.S.B.f2.1.block.1.ssnorm.* (SSN params)
            BCBlocks.S.B.f1.0.block.0.weight (DW conv 1x3)
            BCBlocks.S.B.f1.0.block.1.* (f1 BN)
            BCBlocks.S.B.f1.1.weight (pointwise conv1x1)
Classifier: classifier.0.weight (DW 5x5)
            classifier.1.weight (conv1x1 20->32)
            classifier.2.* (BN)
            classifier.5.* (conv1x1 32->12)
```

## Vivado Project Directories

| Project | Step | Status |
|---------|------|--------|
| `KWS_serial_v2_impl/` | Step 0 Header | PASS |
| `conv1x1_serial_impl/` | Step 1 Conv1x1 | PASS |
| `dw_conv_serial_impl/` | Step 2 DW Conv 3x1 | PASS |
| `avg_pool_impl/` | Step 3 AvgPool | PASS |
| `dw1d_impl2/` | Step 4 DW Conv 1x3 + SiLU | PASS |
| `pw_conv1x1_impl/` | Step 5 PW Conv1x1 (BN_ENABLE=0) | PASS |
| `res_add_impl/` | Step 6 Residual Add ReLU | PASS |
| `bcresblock_impl/` | Step 7 BCResBlock Engine | PASS |
| `body_impl/` | Step 8 Body Engine (Block 0+1) | PASS |
| `classifier_impl/` | Step 9 Classifier | PASS |
| `body_full_impl/` | Step 10a Body Engine (12-block) | PASS |
| `kws_top_impl/` | Step 10b KWS Top (full system) | **12/12 PASS** |

Deleted (superseded): `dw1d_impl`, `conv1x1_bn_relu_impl`, `dw_conv2d_3x1_ssn_impl`
