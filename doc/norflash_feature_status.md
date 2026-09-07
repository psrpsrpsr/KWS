# NOR-Flash (PPI) Audio-Source Feature — Historical status (2026-06-28)

> **2026-09-07 supersession — read this before the historical record below.**
> The physical test/provisioning device is now fixed as Micron
> **`MT28EW256ABA1HJS-0SIT`**, not the ambiguous TJ25/TJ28 target described by
> the original June plan. The old `norflash_writer.v`, `flash_prov_main.c`,
> `flash_prov_bd_2021` bit/XSA and its ELF are **not safe Micron programming
> artifacts** and must not be used on this part. Their ~10 ns polling-high gap,
> partial identity check and automatic sector-0 erase policy have been replaced.
>
> The current implementation is the isolated MT28 path:
>
> - board procedure and safety authority:
>   `mt28ew256_board_provisioning_guide.md`;
> - exact device/timing basis: `mt28ew256_vs_tj25fw02ga.md`;
> - test/provision hardware and software:
>   `create_bd_2021_mt28.tcl`, `create_vitis_2021_mt28.tcl`,
>   `mt28_test_main.c`, `mt28_audio_prov_main.c`;
> - KWS read integration:
>   `create_bd_2021_mt28_kws.tcl`, `create_vitis_2021_mt28_kws.tcl`,
>   `kws_main_mt28.c`.
>
> Audio now starts at x16 word address `0x010000`; 30 slots occupy
> `0x010000..0x087FFF` (sector 1–8), leaving sector 0 untouched. Hardware
> enforces the range, exact ID+CFI proof and a full-word arm token; software
> additionally requires an exact UART phrase and full readback. Build/simulation
> completion is not proof of an entity Flash board test. The remainder of this
> file is retained only as the dated June engineering history.

> **This documents an IN-DEVELOPMENT feature, NOT the deployed system.**
> Branch `feature/norflash-ppi`, built on top of the signed-off baseline
> `stable_V6`. Adds a **read-only parallel-NOR (PPI) audio source** so KWS can
> read test audio from an external NOR flash instead of an embedded C array.
> RTL + simulation + bitstream build are done; **on-board verification is
> pending hardware** (the flash chip + adapter).

## 0. Signed-off baseline vs. this feature — read this first

| | **Signed-off baseline (DEPLOYED)** | **norflash-read feature (THIS, in-dev)** |
|---|---|---|
| What | KWS, audio from embedded `test_batch.h` via PS→DMA | KWS **+ read-only NOR-flash audio source** |
| Branch / tag | `dual_engine_dev` / **`stable_V6`** (= `stable_V5` bit + test vectors) | **`feature/norflash-ppi`** (off `stable_V6`) |
| Vivado project | `kws_bd_2021/` (bit dated **2026-06-15**) | `kws_bd_2021_norflash/` (separate, **isolated**) |
| Status | **Function/synth/timing/board ALL closed** | RTL+sim+build done; **NOT board-verified** (HW-gated) |
| WNS (signed off) | **+0.103 ns** | **+0.126 ns** (re-closed; model RTL byte-identical) |
| Board result | 26–30/30, 0 DMA fail, 31.17 ms, deterministic | n/a yet (needs flash chip) |
| LUT | 47,861 (89.96%) | ~48,049 (~90.3%) — `+188` for `norflash_reader` |
| Authoritative docs | `progress_2026_06_22.md`, `project_report.md` | **this file** + the plan/selection docs below |

**The deployed/production version is the baseline (no norflash).** This feature
does not change, replace, or rebuild the baseline; its build lands in a separate
project dir and its bit is distinct from the Jun-15 deployed bit.

## 1. What the feature adds (architecture delta)

Integration path "(a)" — minimal disruption, model/DMA datapath **byte-identical**:
```
NOR flash --(PPI bus)--> norflash_reader (FIFO) --PS PIO--> DDR tx_buf
        --> existing AXI-DMA MM2S --> kws_system_top_v3 --> logits  (UNCHANGED)
```
- **`norflash_reader`** (`src/norflash_reader.v`): AXI4-Lite slave + page-aware
  async-NOR read FSM + 32-deep FIFO. Read-only (DQ input-only, no tristate).
- **BD change** (`scripts/create_bd_2021_norflash.tcl`): `axi_ic_gp` widened
  1→2 MI; M01 → external AXI4-Lite master **`M_AXI_NORFLASH`** @ **0x40410000/64K**
  (DMA stays 0x40400000). `norflash_reader` instantiated in the **wrapper** (per
  `implementation_guide.md` §11.3 — custom RTL must not be a BD module-ref). Flash
  bus goes straight to wrapper top-level ports (never enters the BD).
- **49 PL pins** on J11/J12 (Bank34/35, LVCMOS33) — `constraints/norflash.xdc`.
- **Pblock** `norflash_reader` → `CLOCKREGION_X0Y0` (timing; see §3).
- The KWS model (`kws_system_top_v3`), DMA, HP path, and 24→32 logit
  sign-extension are **unchanged** → the +0.103 ns sign-off is structurally
  preserved (now +0.126 after re-impl).

### Register map (`norflash_reader`, base 0x40410000)
| Off | Reg | Notes |
|---|---|---|
| 0x00 | CTRL | [0]start [1]abort |
| 0x04 | BASE_OFFSET | start **word** address (27-bit) |
| 0x08 | WORD_COUNT | words to read (=16000) |
| 0x0C | STATUS | [0]busy [1]done [2]empty [3]full [4]err [13:8]fifo_cnt |
| 0x10 | DATA | read pops one word (RO) |
| 0x14 | CONFIG | page_mode_en + tACC/tPAGE/tOE cycle counts (default 11/3/3) |
| 0x18 | VERSION | 0x4E4F5230 ("NOR0") |

## 2. Milestone status

| M | Item | Result |
|---|---|---|
| **M1** | RTL + behavioral flash model + testbench | ✅ sim **6/6 PASS** (checks=1257, errors=0): single / full 16-word page / multi-page / 1000-word / back-pressure / watchdog. Model drives X during the access window → too-short waits are caught. |
| **M2** | OOC synthesis | ✅ **188 LUT**, 174 FF, **0 BRAM, 0 DSP** (gate ≤800) |
| **M3/M4** | BD integration + XDC | ✅ authored + adversarial-review clean; 49 pins re-verified vs manual (no dup); BD-only checkpoint: validate OK, **norflash auto-mapped @0x40410000/64K** |
| **M5** | Full build + timing re-sign-off | ✅ **WNS +0.126 ns**, WHS +0.049, **0 failing endpoints**, DRC **0 errors**, bit + XSA built, **isolated** |
| **M6** | PS software (flash fetch + dual-source equiv harness) | ✅ **authored + compiles clean** — `vitis_app/kws_main_norflash.c` + isolated `scripts/create_vitis_2021_norflash.tcl`. `xsct` build EXIT=0 against the M5 XSA → `kws_vitis_ws_norflash/kws_nf_app/Debug/kws_nf_app.elf` (1.29 MB, 0 warnings/errors, `-Wall -Wextra`). Adversarial logic review vs RTL: **0 defects**. Deployed `kws_vitis_ws`/`kws_bd_2021` untouched. **Board-verify still HW-gated** (needs the flash chip). |
| — | Provisioning project (write audio→flash) | ✅ **RTL+sim+BD+bit+XSA done** — `norflash_writer.v` + model + TB **34/34 PASS**; datasheet params LOCKED (`norflash_datasheet_params.md`); 6 review defects fixed; **`flash_prov_bd_2021` bit+XSA built, WNS +3.274ns, 842 LUT/49 IOB**; Vitis app `flash_prov_main.c`. Only **on-board** run is HW-gated. See `plan_flash_provisioning.md`. |
| — | Buy test flash + adapter → on-board verify | ⏭ **hardware-gated** |

## 3. M5 timing story (why +0.126, not the naive build)

- Default impl → **WNS −0.001 ns** (1-ps miss). Failing path was **entirely in
  the model** (`u_eng_trans/u_dw1d`, 93.8% routing) — i.e. pure placement
  congestion from adding +188 LUT + 49 IOBs at ~90% LUT, **not** a logic or
  constraint bug. Flash false-paths held (no flash path in the failure).
- Post-route `phys_opt` could **not** recover it ("WNS did not improve").
- Floorplan query: critical path spans **CR X1Y2 → X0Y1**; `norflash` had landed
  **407/417 cells in X0Y1**, right at the path's destination region. `u_body` is
  sparsest in **X0Y0**.
- **Fix**: Pblock `norflash_reader` → `CLOCKREGION_X0Y0` (frees X0Y1) + enable
  phys_opt. → **WNS +0.126 ns**, the worst path moved to `u_eng_nontrans/u_dw1d`.
  Costs norflash nothing (only-timed paths are the relaxed AXI-Lite; flash bus
  is false-pathed).

## 4. Target part & test part (sourcing)

- **Final target**: China-Flash **TJ28FW02GA** (2Gbit async parallel NOR, x16,
  AMD/CFI cmd set, VCC=VCCQ=3.3V). See `norflash_part_selection.md`.
- **Test part** (validate the controller before the custom part): closeness
  MT28EW ≫ S29GL (TJ28FW02GA is an MT28EW/MT28FW clone, mfr ID 0x89). Buy
  **MT28EW256ABA1HJS-0SIT** (TSOP, closest) if sourceable, else
  **S29GL256S90TFI020** (in-stock, command-set identical — fine for the read
  controller since reads are command-free). TSOP56→DIP56 0.5mm adapter.

## 5. Files (this feature)

| File | Role |
|---|---|
| `src/norflash_reader.v` | the read-only controller (AXI-Lite + read FSM + FIFO) |
| `tb/tb_norflash_reader.v`, `tb/flash_model_tj28fw02ga.v` | self-checking TB + behavioral flash model |
| `scripts/run_norflash.tcl` | standalone sim (Vivado 2019.2) |
| `scripts/synth_norflash.tcl` | OOC synth (resource check) |
| `scripts/create_bd_2021_norflash.tcl` | **full BD build** (2021.1), isolated proj `kws_bd_2021_norflash` |
| `scripts/reimpl_norflash_physopt.tcl` | incremental re-impl (reuse synth) + phys_opt |
| `vitis_app/kws_main_norflash.c` | **M6 PS app**: flash-fetch into `tx_buf` + dual-source equiv harness (isolated from deployed `kws_main.c`) |
| `scripts/create_vitis_2021_norflash.tcl` | **isolated** Vitis build (ws `kws_vitis_ws_norflash`, norflash XSA) |
| `constraints/norflash.xdc` | 49 pins (J11/J12 LVCMOS33) + async false-paths + X0Y0 Pblock |
| `doc/plan_norflash_read.md` | the read-controller implementation plan |
| `doc/plan_flash_provisioning.md` | the (separate) write/provisioning project plan |
| `doc/norflash_part_selection.md` | part sourcing |

Build outputs (NOT in git, NOT the deployed project):
`E:/vivado_pj/KWS/kws_bd_2021_norflash/` → `…/impl_1/kws_top_wrapper.bit`,
`…/hw_export/kws_bd_wrapper.xsa`.

## 6. What's left

1. **M6 PS software**: Vitis app on the new XSA; add `fetch_sample_from_flash`
   (poll STATUS, drain DATA into `tx_buf`) + a **dual-source equivalence harness**
   (flash read vs `test_batch.h` `memcmp`, then logit compare). Compiles now;
   board-verify when the chip arrives.
2. **Provisioning project** (separate, run-once): write controller (block erase +
   write-to-buffer + status polling) to load audio into flash. See
   `plan_flash_provisioning.md`.
3. **Hardware (long-lead)**: order test flash + TSOP56 adapter, build the adapter
   board (shared pinout for read + provisioning), provision flash, run the
   on-board equivalence test → only then is the feature "verified".
