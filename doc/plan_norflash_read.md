# Plan: Read-Only Parallel-NOR Controller for KWS — path (a): Flash → DDR → existing AXI-DMA → model

> **HISTORICAL / SUPERSEDED 2026-09-07.** This original plan assumes the
> ambiguous TJ25/TJ28 target and old address layout. For Micron
> `MT28EW256ABA1HJS-0SIT`, use `mt28ew256_board_provisioning_guide.md`,
> `norflash_reader.v`, `create_bd_2021_mt28_kws.tcl`, and `kws_main_mt28.c`.
> Do not combine the addresses or deployment steps below with the MT28 package.

> Replace `memcpy(tx_buf, test_samples[i].audio, …)` with a flash-fetched fill of `tx_buf`, on the signed-off KWS system (xc7z020clg400-2, AC7020, 100MHz). Flash = TJ28FW02GA, async parallel NOR, x16, **read-only at runtime**.
>
> **Prime directive:** keep `kws_top`/preprocessor PL logic **byte-identical** so WNS +0.103ns sign-off (tag `stable_V6`) holds. Only ADD a flash read path. **LUT is binding (~47,861/53,200 ≈ 90%)** → new logic must be lean.

## 0. Repo facts grounding the plan
- Today: PS → `axi_dma_0` MM2S (16b AXIS) → `kws_system_top_v3` (instantiated in `kws_top_wrapper.v`, OUTSIDE the BD) → 24b logits → wrapper 24→32 sign-extend → S2MM → DDR. BD = PS7 + DMA + 2 interconnects + reset + concat only.
- DMA ctrl on `M_AXI_GP0` via `axi_ic_gp` (1 MI). DMA regs @0x40400000/64K. GP0 has room for a 2nd AXI-Lite slave.
- PS app `kws_main.c`: `tx_buf[16000]` int16; `run_inference()` memcpy+flush+S2MM-before-MM2S+poll+invalidate+copy; warm-up round in main; `test_batch.h` 30 samples.
- Constraints `kws_system_v3_timing.xdc` false-paths AXIS for standalone; deployed relies on PS-auto FCLK; **no PL pin constraints today** (design uses no PL I/O).
- Headers (manual p33-39): J10 mixes Bank34+PS_MIO (avoid); **J11** 34 IO Bank34/35; **J12** 34 IO Bank35; both 3.3V, un-soldered.
- Toolchain: Vivado 2021.1 (BD/bit, E:/vivado2021.1), 2019.2 (RTL sim). Re-impl: `reimpl_bd_timing.tcl`.

## 1. Integration option — RECOMMENDED: (ii) AXI-Lite SLAVE + FIFO, PS PIO into tx_buf
| Option | adds | LUT | BD disruption | risk@90% |
|---|---|---|---|---|
| (i) AXI EMC, memory-mapped, PS memcpy | EMC IP + plumbing | ~2,500 | med | **High (likely overflows LUT)** |
| **(ii) custom AXI-Lite slave + FIFO, PS PIO** | tiny FSM + 16–32 FIFO + regs | **~300–600** | **minimal (1 leaf on GP0)** | **Low** ✓ |
| (iii) AXI-Full master burst → DDR (HP) | FSM + AXI write engine | ~1.2–1.8k | high | med-high |
| (iv) AXIS → 2nd S2MM DMA | FSM + 2nd DMA | ~1.5k+ | high | high |
- Pick **(ii)**: lowest LUT (only safe choice at 90%), lowest BD disruption (DMA/HP/kws_system_top untouched; just widen `axi_ic_gp` 1→2 MI), throughput a non-issue (32KB, fetch happens BEFORE `XTime_GetTime(t0)` so model latency unchanged), async-bus timing isolated. Use a small (16–32) FIFO so page-mode burst isn't word-throttled. Design FSM core decoupled from sink so a future option-(iii) master upgrade reuses it.

## 2. Read controller RTL (`src/norflash_reader.v`) — AXI-Lite slave + read FSM + small FIFO
- **Ports:** `flash_a[26:0]` out, `flash_dq[15:0]` **input-only** (read-only → no tristate/IOBUF → saves LUT + removes a timing arc), `flash_ce_n/oe_n` out, `flash_we_n/rst_n/wp_n/byte_n` driven **constant-High** (real constrained pins so the provisioning project shares the adapter); `s_axi_aclk`=FCLK0(100MHz), `s_axi_aresetn`=peripheral_aresetn, AXI4-Lite.
- **Reg map:** CTRL(0x00: start/abort), BASE_OFFSET(0x04, 27b word addr), WORD_COUNT(0x08, 16b=16000), STATUS(0x0C: busy/done/fifo_empty/fifo_full/error/fifo_count), DATA(0x10, RO, read pops FIFO), CONFIG(0x14: page_mode_en + tACC/tPAGE/tOE cycle counts, tunable), VERSION(0x18).
- **FSM (random read for page-boundary words + page read in-page), cycle counts @100MHz +1 margin:** tACC=105ns→**11cyc**, tPAGE=20ns→**3cyc**, tOH=0.
  - IDLE→(start: latch offset/count, busy=1)→S_SETADDR (drive A, CE#=L,OE#=L; wait = tACC if page-aligned/first/page-off else tPAGE)→S_WAIT (countdown)→S_LATCH (capture DQ→FIFO if !full else stall; rem--, addr++; if rem==0→DONE; if page boundary (addr[3:0] rollover)→SETADDR full tACC; else→S_PAGE_NEXT keep CE#/OE# low, new A, tPAGE→WAIT)→DONE (CE#/OE#=H, done=1, FIFO drained by PS).
  - CE#/OE# held low across a page burst (only address toggles); raised in IDLE/DONE. Watchdog → STATUS.error → safe DONE (never hang).
- **FIFO:** 16b, depth 16–32, **BRAM-backed (fifo_generator)** — spend free BRAM (~36% headroom) not LUT.
- **LUT guardrail:** synth standalone first, gate ≤ ~800 LUT (combined ≈ 48.7k ≈ 91.5%). If over: BRAM FIFO + strip CONFIG tunables to localparams.

## 3. BD changes (Vivado 2021.1) — edit a COPY `create_bd_2021_norflash.tcl`
1. Instantiate `norflash_reader` in `kws_top_wrapper.v` (per repo precedent: custom logic in wrapper, not BD), expose its AXI-Lite **slave** as a BD external port.
2. Widen `axi_ic_gp` `NUM_MI {1}`→`{2}`: M00→DMA S_AXI_LITE (unchanged), M01→new `S_AXI_NORFLASH`. Add M01_ACLK/ARESETN to FCLK/`rst_100M` fanout.
3. Clock/reset = pl_clk(100MHz)/pl_resetn (no new clock, flash sampled by wait-counters in 100MHz domain).
4. New external ports: `flash_a[26:0]`, `flash_dq[15:0]`, `flash_ce_n`, `flash_oe_n`, tied-high `flash_we_n/rst_n/wp_n/byte_n`.
5. `assign_bd_address` → pin slave at **0x40410000/64K** (DMA stays 0x40400000).
6. Untouched: axi_dma_0, axi_ic_hp, HP0, S_AXIS_LOGIT sign-extension, `u_kws` (copy verbatim). Update the wrapper heredoc in the copied script, don't hand-edit generated output.

## 4. XDC — concrete LVCMOS33 pins (J11+J12) + async-bus timing
- Budget: A[26:0](27)+DQ[15:0](16)+CE#+OE# = 45 active; +WE#/RST#/WP#/BYTE# tie-high = 49. J11+J12 = 68 IO → fits.
- **Data+control on J11** (DQ0..15 = PIN3..18 contiguous): DQ0..7=N17,P18,P15,P16,L20,L19,M20,M19; DQ8..15=T17,R18,U20,T20,K16,J16,L16,L17; CE#=R16(19),OE#=R17(20),WE#=W20(21),RST#=V20(22),WP#=W19(23),BYTE#=W18(24); A0..5=Y18,Y19,V17,V18,V16,W16 (PIN25..30).
- **Address A6..A26 on J12** (PIN3..23 contiguous): A6..12=D18,E17,F16,F17,G19,G20,J18; A13..19=H18,H20,J20,K18,K17,G17,G18; A20..26=H16,H17,J19,K19,H15,G15,K14.
- → full 27b addr + 16b data contiguous → clean adapter routing; all Bank34/35 (3.3V). `IOSTANDARD LVCMOS33` all; `SLEW SLOW`/`DRIVE 8` on addr/control.
- **Async timing (critical — protect the 100MHz closure):** the flash bus is NOT synchronous to sys_clk (FSM wait-counters own correctness). `set_false_path -from [get_ports flash_dq[*]]` and `set_false_path -to [get_ports {flash_a[*] flash_ce_n flash_oe_n …}]`. Net: flash IO contributes NO paths to inter-clock WNS → model's +0.103 structurally protected. Only new internal synchronous paths = trivial FSM/FIFO/AXI-Lite (must pass).

## 5. PS software (`kws_main.c`) — only the SOURCE changes
- Defines: `NORFLASH_BASE 0x40410000` + reg offsets (§2).
- New `fetch_sample_from_flash(word_offset, dst, n)`: write BASE_OFFSET, WORD_COUNT, CTRL.start; loop poll STATUS.fifo_empty==0 → `dst[k]=(int16_t)Xil_In32(DATA)`; timeout via STATUS.error. (MMIO non-cacheable, no cache concern; writes straight into tx_buf.)
- `run_inference()`: replace memcpy with `fetch_sample_from_flash(flash_offset, tx_buf, AUDIO_LEN)`; **keep DCacheFlush(tx_buf)** (DMA reads from DDR), S2MM-before-MM2S, poll, logit copy identical. Do fetch **before** `XTime_GetTime(t0)`.
- Offset map: `flash_offset = N * 16384` (16K-word stride, page-aligned). expected_class/filename stay in test_batch.h (metadata).
- Warm-up: fetch sample 0 from flash too.
- Prereq: flash provisioned at `N*16384`, little-endian int16 (matches `(int16_t)DATA`).

## 6. Timing re-sign-off
- From clean tree @stable_V6 on feature/norflash-ppi: run copied BD script + new XDC → synth/impl → report_timing_summary + report_utilization.
- **Gates:** WNS≥0 (expect worst path back at `u_body/.../u_dw1d` ~+0.103, INSIDE model not flash logic); TNS=0, 0 failing endpoints, WHS≥0; flash ports appear false-pathed (no setup/hold contribution); new internal FSM/FIFO/AXI paths pass; **LUT ≤ ~49k (~92%)** else apply §2 mitigations. If WNS regresses (congestion from added pins/logic) → Pblock the flash controller away from the dense model region.
- Tag result + snapshot bit/.xsa.

## 7. Verification
- **Equivalence (headline):** dual-source bring-up ELF — keep `test_audio_N[]`, fetch from flash into tx_buf AND memcpy into ref_buf, `memcmp`==0 per sample (isolates flash-read bugs from model). Then run unchanged inference; compare 12 logits vs golden capture from current stable_V6 run (identical argmax + logits + 26/30 + same 4 MISS). Board: provision flash → program new bit + ps7_init + dual-source ELF → 30× memcmp PASS → 26/30 match golden, 0 DMA fail → re-run 3× no power-cycle deterministic. Final ELF drops the arrays + ref compare.
- **RTL sim (Vivado 2019.2):** `tb_norflash_reader.v` + behavioral `flash_model_tj28fw02ga.v` (preloaded `$readmemh`; CE#/OE#=L → after `#105` drive DQ=mem[addr]; in-page sequential → `#20`; page boundary re-incurs tACC; drive X during wait to catch premature latch). Cases: single word; full 16-word page (1 tACC+15 tPAGE); multi-page crossing boundaries; WORD_COUNT=16000; FIFO-full back-pressure (FSM stalls, drops nothing); watchdog/error injection. Run `run_norflash.tcl`.

## 8. Milestones / risks / OQs
- **Milestones:** M1 RTL+sim; M2 standalone synth + LUT gate (≤800); M3 BD integration; M4 XDC; M5 re-impl+timing sign-off+tag; M6 PS sw+dual-source ELF; M7 provision flash; M8 board equivalence (30× memcmp→26/30→3× deterministic); M9 cleanup ELF+tag+doc.
- **Risks:** **LUT headroom (highest)** → ≤800 LUT, BRAM FIFO, no DQ tristate, Pblock if congested; BD disruption → work on copy, u_kws verbatim, re-time at M5; async false-path scoping (only external flash ports; verify internal paths pass); **16-word page-boundary handling** (most likely functional bug → stale every 16th word) → multi-page sim + memcmp catch it; endianness/packing mismatch → dual-source memcmp; shared-adapter wiring (assign WE#/RST# real pins even if tied high).
- **OQs:** word-vs-byte addressing in x16 (BASE_OFFSET = word index?); exact page size + in-page protocol (CE#/OE# held, no OE# re-toggle?) + does page boundary re-incur full tACC; tACC margin for header parasitics (default 12–13 cyc?); adopt provisioning pin map if it exists; report flash-fetch latency separately; future no-PS streaming → option (iii) reusing FSM core.
