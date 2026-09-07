# TJ28FW02GA datasheet → locked RTL/PS parameters (verified 2026-06-29)

> **HISTORICAL / TJ-ONLY - SUPERSEDED 2026-09-07.** These locked values apply
> only to the ambiguous TJ25/TJ28 source PDF and its legacy controller. They
> are not authority for Micron `MT28EW256ABA1HJS-0SIT` and its write steps must
> not be used on that device. See `mt28ew256_board_provisioning_guide.md` and
> `mt28ew256_vs_tj25fw02ga.md` for the current MT28 flow.

Every datasheet-dependent value in `norflash_writer.v`, `flash_model_tj28fw02ga_prog.v`,
and `flash_prov_main.c` was verified one-by-one against `doc/TJ28FW02GA_V1.0.pdf`
(China-Flash TJ28FW02GA, 2Gbit x16 parallel NOR, AMD/CFI command set). Source
pages/tables cited so each can be re-checked.

## Geometry & layout (Features p6, Table 22 notes, Table 25)
| Value | Datasheet | Where used | Status |
|---|---|---|---|
| Page (random/page read) | 16 words, tPAGE 20ns | reader `tpage_cyc` | ✓ |
| Block/sector | 128KB = **64K words** = 0x10000 | `flash_prov_main.c` `SECTOR_WORDS=65536` | ✓ |
| Write buffer | **512 words** max, must stay in a 512-word page (A[8:0]) | 32-word WRBUF chunks (⊂512, aligned) | ✓ safe |
| Erased state | all 0xFFFF | erase verify / program 1→0 | ✓ |

## Command set — x16 word mode (Table 22 / 23)
| Command | Sequence (addr←data) | RTL | Status |
|---|---|---|---|
| Unlock | `555←AA`, `2AA←55` | `ADDR_UNLOCK1=0x555`, `ADDR_UNLOCK2=0x2AA` | ✓ |
| Read/Reset | `X←F0` (1-cyc) | `OP_RESET` | ✓ |
| Auto Select | `555←AA,2AA←55,555←90`; rd 0=mfr,1=dev | `OP_AUTOSEL` | ✓ |
| **Read CFI** | `555←98` (x16) | **`ADDR_CFI=0x555`** | ✓ **FIXED** (was 0x55) |
| Program | `555←AA,2AA←55,555←A0,PA←PD` | `OP_PROG` | ✓ |
| Sector Erase | `555←AA,2AA←55,555←80,555←AA,2AA←55,BAd←30` | `OP_ERASE` (BAd=`addr_reg`, "any addr in block") | ✓ |
| Write-to-Buffer | `555←AA,2AA←55,BAd←25,BAd←N,(PA←PD)×(N+1),BAd←29` | `OP_WRBUF`; **N=words−1** (`wcount-1`); BAd=`addr_reg` reused | ✓ |
| Abort-Reset | `555←AA,2AA←55,555←F0` (needed for buffered-program abort, DQ1=1) | `C_ERR` 3-cycle | ✓ |

Notes verified: BAd may be any address in the block and must match across the
WRBUF 3rd/4th/confirm cycles (Note 7) — `addr_reg` used throughout; N+1 = words
to program, max 512 (Note 8); x16 A[MAX:9] fixed within the page (Note 9).

## Device ID (Table 25, Read Electronic Signature – 2Gb)
| addr | x16 data | meaning | RTL/PS |
|---|---|---|---|
| 0 | **0x0089** | manufacturer | `MFR_ID=0x89`, `EXPECT_MFR=0x0089` ✓ |
| 1 | **0x227E** | device code 1 | `DEV_ID=0x227E`, `EXPECT_DEV=0x227E` ✓ |
| 3 | 0x2228 | device code 2 | (not gated) |
| 0xE | 0x2201 | device code 3 | (not gated) |

PS gates on mfr only (`CHECK_DEV_ID=0`) so a market-equivalent test part passes;
flip to 1 on the real target.

## Read AC (Table 16, VCC=VCCQ=2.7–3.6V)
| Param | Datasheet | RTL | Status |
|---|---|---|---|
| tACC (addr→valid) | **105ns** max | `t_acc=13` cyc (130ns) | ✓ +25ns for header-stub derating |
| tCE / tOE / tDF | 105 / 25 / 15 ns | covered by t_acc | ✓ |
| tOH | 0 | sample at counter expiry | ✓ |
> Note: derate 0.5ns/ns if edge rise/fall > 2.5ns (Table 12 note 1) — the t_acc margin covers it.

## WE#-controlled Write AC (Table 18) — the program/erase write engine
| Param | Datasheet (min) | RTL produces | Status |
|---|---|---|---|
| tWC (write cycle) | **60ns** | t_as+t_wp+t_wph = 13cyc (130ns) | ✓ |
| tWP (WE# low) | **35ns** | t_wp=5cyc (50ns) | ✓ |
| tWPH (WE# high) | **20ns** | t_wph=4cyc (40ns) | ✓ |
| tDS (data setup→WE#↑) | **30ns** | t_as+t_wp = 90ns | ✓ |
| tDH (data hold) | 0 | released after WE#↑ | ✓ |
| tAS (addr setup→WE#↓) | 0 | t_as=4cyc | ✓ |
| **tAH (addr hold after WE#↓)** | **45ns** | addr held t_wp+t_wph = 90ns | ✓ |
| tCS/tCH | 0 | CE# low whole command | ✓ |
| tBUSY (→RY/BY# low) | 90ns max | (RY/BY# optional) | ✓ |
> Table 18 Note 1: a write-timing violation can **permanently damage** the part —
> the HW cycle-counter (not the PS) owns this timing, which is why all margins are generous.

## Reset / power-on (Table 8, Table 10)
| Param | Datasheet (min) | RTL | Status |
|---|---|---|---|
| tRP (RST# low pulse) | **100ns** | `TRP_CYC=16` (160ns) | ✓ |
| tPHWL (RST#↑→WE# low) | **150ns** | recovery `INIT_CYC−TRP_CYC=32`cyc (320ns) | ✓ **FIXED** (added hold-off) |
| tRH (RST#↑→CE# low) | 50ns | covered by 320ns recovery | ✓ |
| tREADY (RST#→read during P/E) | 25µs max | (HW reset path) | noted |
| tVCS (VCC→RST# rising) | 300µs | board power-up before PL config | ✓ system-level |

## Program/Erase times → watchdog (Table 21)
| Op | typ | **max** | Watchdog |
|---|---|---|---|
| Single word / buffer program | 0.25ms | **1ms** | WD_LIMIT 16.7M iters (~2.7s) ✓ |
| Block erase (128KB) | 50ms | **1100ms** | covered ✓ |
| Chip erase (256MB) | 8s | — | (not used; block erase only) |

## Changes made this pass
1. **`ADDR_CFI` 0x055 → 0x555** (norflash_writer.v + model) — Table 22 x16 CFI address.
2. **RST# recovery hold-off** — split C_INIT into tRP-low + tPHWL/tRH-high before
   accepting commands (`TRP_CYC=16`, `INIT_CYC=48`); fixes the earlier ~1-cycle pulse.
3. Comments/headers updated to cite the locked table values; `CHECK_DEV_ID` documented.

Sim after lock: **tb_norflash_writer 34/34 PASS** (incl. CFI QRY via the new 0x555).
