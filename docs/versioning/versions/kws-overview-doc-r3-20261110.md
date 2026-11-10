# KWS overview R3 — 2026-11-10

Document-only update based on the user's edited R2, not a new RTL iteration.

- Output: [KWS NPU 架构与 SoC 调试进度 R3](../../overview/KWS_NPU架构与SoC调试进度_20261110_R3.docx).
- Updated CPU boot ownership, IRQ16/result bit1 publication, ISR/foreground/WFI sequence, real-WAV full-SoC results, recovery, historical FPGA synthesis and remaining platform work.
- RTL baseline `e6ebbee`; completed evidence receipt `79770cf`, tag `kws-fullsoc-irq-r1-verified-20261110`. No simulation rerun or RTL modification in this document revision.
- The original edited R2 was preserved byte-for-byte. Sections 2–4 (algorithm, RAM and activity comparisons) are XML-identical in R2 and R3. The current IRQ iteration does not claim additional model/memory savings.
- Bundled Python/python-docx authoring; packaged render_docx.py with Windows native LibreOffice rendering. Final document: 10 pages. All pages visually inspected; pages 1–9 pixel-identical after the final page-10 layout correction. No spill page, clipped table or overlapping text observed.
- Internal rendering and provenance: `build/kws_overview_r3_20261110/`. Rebuild script: `scripts/docs/update_kws_overview_20261110.py`; it uses the user-edited R2, so future source edits require review before replay.

SHA-256:

| Artifact | SHA-256 |
|---|---|
| User-edited R2 source | `6c9863150ed272e24389916e4bef25c3537fda698b3034ef3cf9092b55322a73` |
| Delivered R3 | `79017e5a4a6cbe64b7064a934b13ffd907b6416c0f9d3c6540a40c512298498d` |

Boundaries remain explicit: longest session 3 s; no measured power saving, board Flash boot, physical Macro, place-and-route or timing signoff. Historical BRAM probe predates IRQ RTL and is not a synthesis claim for the latest code.
