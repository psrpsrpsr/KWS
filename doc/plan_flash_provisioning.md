# Plan: Standalone NOR-Flash Provisioning Project (write KWS audio into flash)

> Separate, run-once Vivado project (own BD/bitstream/Vitis app) that writes the KWS audio test corpus into the external parallel NOR flash (TJ28FW02GA, x16) on AC7020, then proves the write succeeded. **Never touches the resource-tight KWS design.** Lives in a new dir (proposed `e:\vivado_pj\KWS\flash_prov\`) on branch `feature/norflash-ppi`. Shares the SAME physical pinout/adapter as the read-side controller.

## 1. Architecture — how audio gets into flash
- **Data source (chosen): PS-embedded ROM, reuse `test_batch.h`.** 30×32KB ≈ 0.96MB `.rodata` in DDR — trivial; single source of truth, regenerable via `gen_test_batch.py`; no SD/UART driver risk. (SD/UART rejected for a one-shot job; migration later changes only the PS feeder, not the RTL.)
- **Bus master (chosen): a small custom AXI-Lite "flash write engine" in PL that owns the pins and enforces write AC timing in hardware** (cycle-counted at 100MHz → damage-safe, immune to PS jitter). PS issues high-level commands + streams data. (AXI EMC / PS GPIO bit-bang rejected — awkward to guarantee tight write timing.)
- Block diagram: `DDR(.rodata payload) → PS7 (M_AXI_GP0) → AXI-Lite → nor_wr_ctrl → flash pins (J11/J12, LVCMOS33) → adapter → TJ28FW02GA`.
- PS streams payload per buffer (≤512 words) into a small PL FIFO (e.g. 512×16) so PS isn't stalled per-word; then "buffer-program-go" + poll.

## 2. Flash memory layout (x16)
- Geometry: 128M words (x16), block = **128KB = 64K words = 0x10000 words** (erase→0xFFFF; program 1→0 only). Buffer-program page = 512 words (no buffer may cross a 512-word boundary).
- On-flash map (block 0 = manifest, one block per sample):
  - **Block 0 = MANIFEST**: magic "KWSA", version, word_size=16, sample_cnt=N, audio_len=16000, then per-sample 8-word entries `{block_offset(32b), length_words=16000, expected_class, flags, crc}`, + manifest CRC-64. (Holds ~8K entries → forward-compatible.)
  - `sample[i].block_offset = (1+i) * 0x10000`; blocks needed = 1+N (=31 for N=30). 16000 words (0x3E80) fit one 128KB block with room; rest stays 0xFFFF.
- Buffers/sample = ceil(16000/512) = **32** (31×512 + 1×384). Timing estimate: program ≈ 30×32×0.25ms ≈ 240ms + erase 31×50ms ≈ 1.55s → sub-2s job.
- **Packing: x16 word = one int16 directly** (`flash_word[k]=(uint16)audio[k]`, little-endian). Must match the read controller's interpretation (cross-check OQ-1).

## 3. Write controller RTL (`nor_wr_ctrl.v`)
- **Ports:** aclk/aresetn, AXI4-Lite slave, `flash_a[26:0]`, `flash_dq_i/o/t[15:0]` (IOBUF at wrapper), `flash_ce_n/oe_n/we_n/rst_n/wp_n/byte_n`, `flash_ryby_n` (2-FF sync).
- **Top FSM:** RESET→RST_PULSE→IDLE; commands: RESET(F0), QUERY_CFI(98h), AUTOSEL_ID(90h), BLANK_CHK, ERASE_BLK, WR_BUFFER, UB_ENTER/EXIT(20h/90h-00h), READ_WORD, CRC64. Each command expands into a bus-cycle micro-sequencer emitting AMD write cycles, each gated by AC-timing cycle counters.
- **AMD sequences (x16):** reset F0; CFI 98h→0x55; auto-select AA→555,55→2AA,90→555 (read mfr@0, dev@1), F0 exit; block erase AA→555,55→2AA,80→555,AA→555,55→2AA,30→BlkAddr → poll; **write-to-buffer** AA→555,55→2AA,25h→sector,(N−1)→sector, N×(addr,data) in one 512-word page, 29h→sector confirm → poll; unlock-bypass for bulk (v1 may skip for safety); CRC-64 + blank-check for verify.
- **Write AC compliance @100MHz (10ns/cyc, ≥1 cyc margin):** addr+data setup 4cyc (40ns ≥ tDS 30), WE# low 5cyc (50ns ≥ tWP 35), WE# high 4cyc (40ns ≥ tWPH 30), total ≥13cyc (130ns ≥ tWC 60). Parameterized `WR_CYC`. **Never overlap address change with WE# low.** 50MHz engine-clock fallback knob if header stubs make edges marginal. (Confirm exact tWC/tWP/tDS/tWPH/tAS/tAH from datasheet §6.8.2 — OQ-2.)
- **Done detection:** primary RY/BY# (low=busy, 2-FF sync); secondary DQ7 data-polling; backup DQ6 toggle. **DQ5=1 = error** → abort, latch error+addr to STATUS, F0 reset, IDLE. Watchdog timeout on every poll.
- House style: single-always FSM, registered outputs, explicit widths, IOBUF for DQ at wrapper.

## 4. PS software (`flash_prov_main.c`)
- Flow: banner → nor_reset → CFI+ID sanity (assert 128KB/x16, abort on mismatch — gates all writes) → build_layout → per block: blank_check / erase / verify-erased(0xFFFF) → program manifest → per sample × 32 buffers: set addr+count, push ≤512 words, WR_BUFFER, poll, check DQ5 → verify → PASS/FAIL summary.
- **AXI-Lite reg map:** CMD(0x00, opcode+go), STATUS(0x04: busy/done/err_dq5/timeout/ryby), ADDR(0x08, 27b), WCOUNT(0x0C, 1..512), WDATA(0x10, push word→FIFO), RDATA(0x14), CRC_LO/HI(0x18), FIFO_LVL(0x1C). PS pushes WDATA until WCOUNT queued (watch FIFO_LVL), then CMD=WR_BUFFER|go.
- Payload: `test_samples[i].audio` cast word-by-word; `expected_class` → manifest. Regenerate via `gen_test_batch.py` (no RTL/BD change).

## 5. Verification (without the KWS design)
1. **Pre-write sanity (non-destructive):** CFI returns "QRY" + correct geometry; AUTO SELECT returns expected mfr/device IDs → proves wiring/addr/data mapping/read timing. **Gate the whole run on this.**
2. **Blank-check / read-back after erase:** confirm block = 0xFFFF.
3. **Read-back compare after program (primary proof):** PS reads each region, compares to in-DDR source; report first mismatch.
4. **CRC-64 cross-check:** PS CRC vs device CRC-64 over same range (fast bulk proof, 2nd independent path).
5. **Manifest self-consistency:** read back, validate magic/version/count/offsets + manifest_crc.
- Board procedure: measure WP#/VCC=3.3V → program prov bit + run `flash_prov_main.elf` via xsct (connect→fpga→ps7_init→dow→con, PuTTY before con) → watch CFI/ID→erase→program→verify→`PROVISION PASS`; idempotent re-run.

## 6. XDC
- ~50 signals LVCMOS33 on Bank34/35: A[26:0](27)+DQ[15:0](16)+CE#/OE#/WE#/RST#/WP#/BYTE#(6)+RY/BY#(1). **Must be a literal copy of the read-side pinout** (shared adapter); only top-level port names differ. SLOW slew / DRIVE 8 on WE#/control; PULLUP on RY/BY#; DQ inout→IOBUF. Cycle-counted FSM is the real timing guarantee (XDC I/O delays secondary).

## 7. Build/run, milestones, risks, OQs
- Build: new `flash_prov/` project (xc7z020clg400-2) → RTL sim (Vivado 2019.2 + behavioral flash model, verify no AC min violated) → BD (2021.1: PS7 clone DDR/UART/FCLK from create_bd_2021.tcl, +AXI-IC +nor_wr_ctrl, **no DMA/HP**) → bitstream → Vitis app → run-once via `run_flash_prov.tcl`.
- Milestones: M1 ctrl+model sim; M2 on-board CFI/ID read OK (wiring proof, non-destructive); M3 erase+program 1 sample+read-back; M4 full 30+CRC+manifest→PASS, idempotent; M5 handoff to read controller.
- Risks: **write-timing damage (highest)** → conservative cycles + gate behind CFI/ID + explicit WP# + scope edges at M2 + 50MHz fallback; long header stubs/SI; address span vs A[26:0] (resolve via CFI); pinout mismatch with read ctrl; WP#/power not at write-enable levels.
- Open questions: OQ-1 endianness matches read side; OQ-2 exact write AC numbers; OQ-3 full address width/banking of 2Gb part vs A[26:0]; OQ-4 lock J11/J12 pins (= read side); OQ-5 is RY/BY# wired; OQ-6 WP# default high?
