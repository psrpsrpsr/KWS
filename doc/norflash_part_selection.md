# NOR Flash Part Selection — test part for the PPI (parallel NOR) controller

> **HISTORICAL / SUPERSEDED 2026-09-07.** The actual board-test device is now
> fixed as Micron `MT28EW256ABA1HJS-0SIT`; it must not be treated as a generic
> drop-in TJ clone. Do not use the legacy writer/bit/ELF selected below. The
> current part-specific wiring, probe, scratch, provisioning and KWS procedure
> is `mt28ew256_board_provisioning_guide.md`.

**Goal:** buy a mature, in-stock parallel NOR flash with the SAME async/AMD command-set interface as the final custom part (China Flash **TJ28FW02GA**, 2Gb), to validate our read/write controller RTL before the custom part is in hand.

## Verdict
**TJ28FW02GA ≈ Micron MT28FW/MT28EW (modern M29EW), command-set-identical to Infineon/Cypress S29GL.**
- Manufacturer ID **0x89** = Intel→Numonyx→**Micron** (S29GL=0x01, Macronix=0xC2).
- Device IDs 0x227E/0x2228/0x2201 + dual VCC(2.7–3.6)/VCCQ(1.65–VCC, 1.8V I/O) + 512-word write buffer + blank-check + CRC-64 + advanced sector protection + 128-word OTP + PRI v1.3 = MT28EW/MT28FW feature bundle. Part number mirrors Micron **MT28FW02G**.
- The AMD 555/2AA `AAh/55h` protocol is JEDEC-common across M29EW/MT28EW/**S29GL**/MX29GL/IS29GL → **our command-protocol RTL runs unchanged on any of them**; only auto-select IDs and a few geometry/buffer params differ.

## Comparison
| | TJ28FW02GA (target) | Micron MT28EW256 (ID-exact) | **Infineon S29GL256S** (cmd-exact, in stock) | Macronix MX29GL256E (backup) |
|---|---|---|---|---|
| Interface | async parallel, x8/x16 | same | same | same |
| Command set | AMD 555/2AA | identical | identical | identical |
| Mfr ID | 0x89 | 0x89 ✓ | 0x01 | 0xC2 |
| VCC / VCCQ | 2.7–3.6 / 1.65–VCC | 2.7–3.6 / 1.65–VCC ✓ | 2.7–3.6 / VIO | single 3V |
| Block | 128KB uniform | 128KB ✓ | 128KB | 128KB |
| Write buffer | 512 word | 512 word ✓ | 256w (512 on -S) | **32 word** |
| Package | TSOP56 / LBGA64 | **BGA only (TSOP NRND)** | **TSOP56 + BGA** ✓ | TSOP56 + BGA |
| Availability | custom CN | **LTB 2026-08, 0 stock** ✗ | **Active, ~1,800 stock, $12** ✓ | Active, cheap on LCSC/Taobao |

## Buy recommendation (closeness vs availability)

**Closeness ranking** (to TJ28FW02GA): **MT28EW ≫ S29GL > MX29GL**. MT28EW is the
*ID-exact Micron* match (mfr 0x89, dual VCC/VCCQ, 512-word buffer, blank-check,
CRC, advanced protection) — TJ28FW02GA is essentially an MT28FW/MT28EW clone.
S29GL is only *command-set* identical (Cypress lineage, mfr 0x01). So **for the
WRITE/provisioning project** (which actually exercises write-to-buffer size,
auto-select IDs, sector protection) MT28EW is the more faithful vehicle. **For
the READ-only controller it barely matters** — reads are command-free, so any of
them behaves identically (only tACC/tPAGE differ, both CONFIG-tunable).

- **Primary IF sourceable: Micron `MT28EW256ABA1HJS-0SIT`** (TSOP variant, the
  closest part). Caveat: the MT28EW256 family is **NRND / Last-Time-Buy (~2026-08)**
  and mostly BGA — the TSOP P/N exists but must be chased at **brokers** (verify
  package = TSOP56 + real stock + lead time + price before committing). Worth it
  if the write project needs high-fidelity validation.
- **Guaranteed in-stock fallback: Infineon `S29GL256S90TFI020`** — 256Mb, 56-TSOP,
  VCC 2.7–3.6V, 90ns. DigiKey Active, ~1,800 in stock, ~$12. Command-set identical;
  only delta vs target = mfr/device ID (parameterized). Use this if MT28EW lead
  time is too long, or to validate the read controller first. Step up to
  **S29GL512S/01GS** for 512-word-buffer parity.
- **China-local cheap first article: `MX29GL256E` (TSOP56)** — LCSC/Taobao, ~¥20–60.
  Only 32-word write buffer (won't exercise the 512-word path) — fine for read /
  erase / single-word-program bring-up.

**Bottom line:** read-only controller → S29GL256S is fine and certain. If you want
the write/provisioning side validated against the truest analogue, source the
MT28EW TSOP part. Either way keep IDs / buffer-size / tACC parameterized so one
codebase covers test part + final TJ28FW02GA.

## Adapter / wiring
- TSOP56 pitch = 0.5mm → use a ready-made **TSOP56→DIP56 0.5mm adapter** (Proto-Advantage / Taobao "TSOP56 转 DIP 0.5mm 转接板"); no need to fab.
- Tie **VCC=VCCQ=3.3V** (matches AC7020 PL Bank34/35 LVCMOS33 → no level shifter).
- **RY/BY#** open-drain → add 10kΩ pull-up to 3.3V on the adapter.
- Tie **WP#=1**, **RST#=1**, drive **BYTE#=1** (x16). Keep wires short; SLOW slew / series term on OE#/WE# to tame ringing on flying-lead adapters.

## Keep these RTL-parameterizable (cover both test part and final TJ28FW02GA)
1. **Auto-select IDs** (mfr 0x01 test vs 0x89 target; device-code words) — don't hardcode or you false-reject the real part.
2. **Address width** — target A[26:0] (27 bits / 128M words); S29GL256S = A[23:0]. Size counters to 27 bits, ignore top bits on the smaller part.
3. **Write-buffer size** — 512 (target) / 256 (S29GL256S) / 32 (MX29GL) → make the buffer-fill length a parameter.
4. **Sector architecture** — read block size from **CFI at runtime** (target's text says 1MB but CFI says 128KB).
5. **Pin to x16 (BYTE#=1)** on both to avoid x8 unlock-address differences.
6. **Timing** (tACC 105 vs 90ns, tWC, page) — keep strobe widths as clock-cycle parameters.

## Sources
- Micron MT28EW256/01G, MT28FW02G datasheets; TN-13-37 (M29EW→MT28EW migration); Infineon GL-S datasheet (S29GL01GS/512S/256S/128S); DigiKey stock pages; flashrom flashchips.h (ID tables).
- Confidence note: family ID is solid; exact per-density device-code word should be confirmed line-by-line from the cached MT28FW02G / S29GL PDFs before committing the ID-check values.
