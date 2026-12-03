#!/usr/bin/env python3
"""Generate two publication-grade Chinese engineering PDF reports:
1) KWS_SoC_IP验证从计划到Sign-off标准流程与项目进度报告_20261203.pdf
2) KWS_前仿真验证六维客观闭环标准与项目进度报告_20261203.pdf

Uses python-docx + matplotlib figures + Windows Word COM PDF export + PyMuPDF (fitz)
visual page rendering for QA.
"""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.patches as patches
import numpy as np
import fitz

from docx import Document
from docx.enum.table import WD_TABLE_ALIGNMENT, WD_CELL_VERTICAL_ALIGNMENT
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.oxml import OxmlElement, parse_xml
from docx.oxml.ns import nsdecls, qn
from docx.shared import Cm, Inches, Pt, RGBColor

ROOT = Path(__file__).resolve().parents[2]
OUT_DIR = ROOT / "docs/overview"
TMP_DIR = ROOT / "build/pdf_reports_20261203"
TMP_DIR.mkdir(parents=True, exist_ok=True)
OUT_DIR.mkdir(parents=True, exist_ok=True)

plt.rcParams["font.sans-serif"] = ["Microsoft YaHei", "SimHei", "DejaVu Sans"]
plt.rcParams["axes.unicode_minus"] = False

NAVY = RGBColor(0x1B, 0x36, 0x5D)
BLUE = RGBColor(0x2B, 0x6C, 0xB0)
DARK = RGBColor(0x1F, 0x29, 0x37)
MUTED = RGBColor(0x4B, 0x55, 0x63)
HEX_NAVY = "1B365D"
HEX_LIGHT = "EFF6FF"
HEX_ALT = "F8FAFC"
HEX_BORDER = "CBD5E1"


def set_cell_bg(cell, color_hex: str) -> None:
    shading = parse_xml(f'<w:shd {nsdecls("w")} w:fill="{color_hex}"/>')
    cell._tc.get_or_add_tcPr().append(shading)


def set_cell_margins(cell, top=80, bottom=80, left=110, right=110) -> None:
    tcPr = cell._tc.get_or_add_tcPr()
    tcMar = OxmlElement("w:tcMar")
    for m, val in (("top", top), ("bottom", bottom), ("left", left), ("right", right)):
        node = OxmlElement(f"w:{m}")
        node.set(qn("w:w"), str(val))
        node.set(qn("w:type"), "dxa")
        tcMar.append(node)
    tcPr.append(tcMar)


def set_table_borders(table, border_color=HEX_BORDER) -> None:
    tblPr = table._tbl.tblPr
    borders = parse_xml(
        f'<w:tblBorders {nsdecls("w")}>'
        f'<w:top w:val="single" w:sz="6" w:space="0" w:color="{HEX_NAVY}"/>'
        f'<w:bottom w:val="single" w:sz="6" w:space="0" w:color="{HEX_NAVY}"/>'
        f'<w:insideH w:val="single" w:sz="4" w:space="0" w:color="{border_color}"/>'
        f'<w:left w:val="none"/><w:right w:val="none"/><w:insideV w:val="none"/>'
        f"</w:tblBorders>"
    )
    tblPr.append(borders)


def init_doc(title: str, subtitle: str, meta_lines: list[str]) -> Document:
    doc = Document()
    for sec in doc.sections:
        sec.page_width = Cm(21.0)
        sec.page_height = Cm(29.7)
        sec.top_margin = Cm(2.0)
        sec.bottom_margin = Cm(2.0)
        sec.left_margin = Cm(2.0)
        sec.right_margin = Cm(2.0)
        # Footer page number
        footer = sec.footer
        fp = footer.paragraphs[0]
        fp.alignment = WD_ALIGN_PARAGRAPH.CENTER
        r1 = fp.add_run(f"{title}  |  2026-12-03")
        r1.font.name = "Calibri"
        r1._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
        r1.font.size = Pt(8.5)
        r1.font.color.rgb = MUTED

    # Cover / Header banner table
    banner = doc.add_table(rows=1, cols=1)
    banner.alignment = WD_TABLE_ALIGNMENT.CENTER
    c = banner.cell(0, 0)
    set_cell_bg(c, HEX_NAVY)
    set_cell_margins(c, top=220, bottom=220, left=240, right=240)
    p = c.paragraphs[0]
    p.paragraph_format.space_after = Pt(6)
    rt = p.add_run(title)
    rt.font.name = "Calibri"
    rt._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
    rt.font.size = Pt(18)
    rt.bold = True
    rt.font.color.rgb = RGBColor(0xFF, 0xFF, 0xFF)

    p2 = c.add_paragraph()
    p2.paragraph_format.space_after = Pt(0)
    rs = p2.add_run(subtitle)
    rs.font.name = "Calibri"
    rs._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
    rs.font.size = Pt(10.5)
    rs.font.color.rgb = RGBColor(0xDB, 0xEA, 0xFE)

    # Meta info bar
    mp = doc.add_paragraph()
    mp.paragraph_format.space_before = Pt(8)
    mp.paragraph_format.space_after = Pt(10)
    mp.paragraph_format.line_spacing = 1.25
    for idx, line in enumerate(meta_lines):
        if idx > 0:
            mp.add_run("\n")
        rm = mp.add_run(line)
        rm.font.name = "Calibri"
        rm._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
        rm.font.size = Pt(9.2)
        rm.font.color.rgb = MUTED
    return doc


def add_h1(doc: Document, text: str, page_break: bool = False) -> None:
    p = doc.add_paragraph()
    if page_break:
        p.paragraph_format.page_break_before = True
    p.paragraph_format.space_before = Pt(10)
    p.paragraph_format.space_after = Pt(5)
    p.paragraph_format.keep_with_next = True
    pPr = p._p.get_or_add_pPr()
    pBdr = parse_xml(f'<w:pBdr {nsdecls("w")}><w:bottom w:val="single" w:sz="8" w:space="3" w:color="2B6CB0"/></w:pBdr>')
    pPr.append(pBdr)
    r = p.add_run(text)
    r.font.name = "Calibri"
    r._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
    r.font.size = Pt(13)
    r.bold = True
    r.font.color.rgb = NAVY


def add_h2(doc: Document, text: str) -> None:
    p = doc.add_paragraph()
    p.paragraph_format.space_before = Pt(7)
    p.paragraph_format.space_after = Pt(3)
    p.paragraph_format.keep_with_next = True
    r = p.add_run(text)
    r.font.name = "Calibri"
    r._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
    r.font.size = Pt(10.8)
    r.bold = True
    r.font.color.rgb = BLUE


def add_p(doc: Document, text: str, bold_prefix: str = "", space_after: float = 4.5) -> None:
    p = doc.add_paragraph()
    p.paragraph_format.space_after = Pt(space_after)
    p.paragraph_format.line_spacing = 1.25
    if bold_prefix:
        rb = p.add_run(bold_prefix)
        rb.font.name = "Calibri"
        rb._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
        rb.font.size = Pt(9.8)
        rb.bold = True
        rb.font.color.rgb = DARK
    r = p.add_run(text)
    r.font.name = "Calibri"
    r._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "宋体")
    r.font.size = Pt(9.8)
    r.font.color.rgb = DARK


def add_callout(doc: Document, title: str, body: str, bg_hex: str = HEX_LIGHT, accent: str = "2B6CB0") -> None:
    tbl = doc.add_table(rows=1, cols=1)
    tbl.alignment = WD_TABLE_ALIGNMENT.CENTER
    c = tbl.cell(0, 0)
    set_cell_bg(c, bg_hex)
    set_cell_margins(c, top=100, bottom=100, left=150, right=140)
    tcPr = c._tc.get_or_add_tcPr()
    tcBorders = parse_xml(
        f'<w:tcBorders {nsdecls("w")}>'
        f'<w:left w:val="single" w:sz="24" w:space="0" w:color="{accent}"/>'
        f'<w:top w:val="none"/><w:right w:val="none"/><w:bottom w:val="none"/>'
        f"</w:tcBorders>"
    )
    tcPr.append(tcBorders)
    p = c.paragraphs[0]
    p.paragraph_format.space_after = Pt(2)
    p.paragraph_format.line_spacing = 1.22
    rt = p.add_run(title + "\n")
    rt.font.name = "Calibri"
    rt._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
    rt.font.size = Pt(9.8)
    rt.bold = True
    rt.font.color.rgb = NAVY
    rb = p.add_run(body)
    rb.font.name = "Calibri"
    rb._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "宋体")
    rb.font.size = Pt(9.3)
    rb.font.color.rgb = DARK
    sp = doc.add_paragraph()
    sp.paragraph_format.space_after = Pt(4)


def add_table(doc: Document, headers: list[str], rows: list[list[str]], col_widths_cm: list[float]) -> None:
    tbl = doc.add_table(rows=1 + len(rows), cols=len(headers))
    tbl.alignment = WD_TABLE_ALIGNMENT.CENTER
    set_table_borders(tbl)
    # Header row
    hdr_tr = tbl.rows[0]._tr
    hdr_trPr = hdr_tr.get_or_add_trPr()
    hdr_trPr.append(parse_xml(f'<w:tblHeader {nsdecls("w")}/>'))
    for j, h in enumerate(headers):
        cell = tbl.cell(0, j)
        cell.width = Cm(col_widths_cm[j])
        cell.vertical_alignment = WD_CELL_VERTICAL_ALIGNMENT.CENTER
        set_cell_bg(cell, HEX_NAVY)
        set_cell_margins(cell, top=80, bottom=80, left=85, right=85)
        p = cell.paragraphs[0]
        p.paragraph_format.space_after = Pt(0)
        r = p.add_run(h)
        r.font.name = "Calibri"
        r._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
        r.font.size = Pt(8.8)
        r.bold = True
        r.font.color.rgb = RGBColor(0xFF, 0xFF, 0xFF)
    for i, row in enumerate(rows):
        trPr = tbl.rows[i + 1]._tr.get_or_add_trPr()
        trPr.append(parse_xml(f'<w:cantSplit {nsdecls("w")}/>'))
        bg = HEX_ALT if i % 2 == 1 else "FFFFFF"
        for j, val in enumerate(row):
            cell = tbl.cell(i + 1, j)
            cell.width = Cm(col_widths_cm[j])
            cell.vertical_alignment = WD_CELL_VERTICAL_ALIGNMENT.CENTER
            set_cell_bg(cell, bg)
            set_cell_margins(cell, top=65, bottom=65, left=85, right=85)
            p = cell.paragraphs[0]
            p.paragraph_format.space_after = Pt(0)
            p.paragraph_format.line_spacing = 1.15
            r = p.add_run(val)
            r.font.name = "Calibri"
            r._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "宋体")
            r.font.size = Pt(8.5)
            if j == 0:
                r.bold = True
                r.font.color.rgb = NAVY
            else:
                r.font.color.rgb = DARK
    sp = doc.add_paragraph()
    sp.paragraph_format.space_after = Pt(4)


def add_figure(doc: Document, img_path: Path, caption: str, width_cm: float = 16.5) -> None:
    p = doc.add_paragraph()
    p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    p.paragraph_format.space_before = Pt(4)
    p.paragraph_format.space_after = Pt(2)
    p.paragraph_format.keep_with_next = True
    p.add_run().add_picture(str(img_path), width=Cm(width_cm))
    cp = doc.add_paragraph()
    cp.alignment = WD_ALIGN_PARAGRAPH.CENTER
    cp.paragraph_format.space_after = Pt(6)
    rc = cp.add_run(caption)
    rc.font.name = "Calibri"
    rc._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "微软雅黑")
    rc.font.size = Pt(8.5)
    rc.font.color.rgb = MUTED


def export_docx_to_pdf(docx_path: Path, pdf_path: Path) -> None:
    env = os.environ.copy()
    env["KWS_DOCX_RENDER_SOURCE"] = str(docx_path.resolve())
    env["KWS_DOCX_RENDER_PDF"] = str(pdf_path.resolve())
    ps = r"""
$ErrorActionPreference = 'Stop'
$w = $null; $d = $null
try {
    $w = New-Object -ComObject Word.Application
    $w.Visible = $false
    $w.DisplayAlerts = 0
    $d = $w.Documents.Open($env:KWS_DOCX_RENDER_SOURCE, $false, $true, $false)
    $d.Repaginate()
    $d.ExportAsFixedFormat($env:KWS_DOCX_RENDER_PDF, 17)
} finally {
    if ($null -ne $d) { $d.Close(0); [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($d) }
    if ($null -ne $w) { if ($w.Documents.Count -eq 0) { $w.Quit() }; [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($w) }
}
"""
    proc = subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps],
                          env=env, capture_output=True, text=True, timeout=60)
    if proc.returncode != 0 or not pdf_path.is_file():
        raise RuntimeError(f"Word PDF export failed: {proc.returncode}\n{proc.stdout}\n{proc.stderr}")


def render_pdf_pages(pdf_path: Path, out_prefix: str) -> int:
    doc = fitz.open(str(pdf_path))
    for i, page in enumerate(doc):
        pix = page.get_pixmap(dpi=130)
        pix.save(str(TMP_DIR / f"{out_prefix}_page{i+1}.png"))
    return len(doc)


# =====================================================================
# Charts
# =====================================================================
def make_chart_signoff_stages(out_png: Path) -> None:
    stages = [
        "G-V1 规格冻结与VPlan",
        "G-V2 IP与子系统前仿",
        "G-V3 SoC整机与冷启动",
        "G-V4 覆盖率/SVA收敛",
        "G-V5 静态Lint/CDC/RDC",
        "G-V6 硬核/DFT/网表GLS",
        "G-V7 物理STA/功耗/上板",
    ]
    pcts = [92, 98, 90, 75, 45, 30, 35]
    colors = ["#1D4ED8", "#15803D", "#15803D", "#2563EB", "#D97706", "#DC2626", "#D97706"]
    labels = [
        "92% (契约/12错码闭环，待最终模型定型)",
        "98% (B-01/B-02已修，90/90交叉100%)",
        "90% (Flash冷启动/PER唤醒/变频均通，待合流)",
        "75% (44模块基线已出，待清B-05死代码分母)",
        "45% (NPU/I2S清零，待修B-03 193条+RDC)",
        "30% (Zero-delay GLS通，缺硬核/DFT/SDF)",
        "35% (25MHz OOC通，缺B-04优化/ASIC STA/SAIF)",
    ]
    fig, ax = plt.subplots(figsize=(8.6, 3.7), dpi=200)
    y = np.arange(len(stages))[::-1]
    ax.barh(y, [100]*len(stages), color="#E2E8F0", height=0.58)
    ax.barh(y, pcts, color=colors, height=0.58)
    ax.set_yticks(y)
    ax.set_yticklabels(stages, fontsize=9.2, fontweight="bold", color="#1E293B")
    ax.set_xlim(0, 155)
    ax.set_xticks([0, 25, 50, 75, 100])
    ax.set_xticklabels(["0%", "25%", "50%", "75%", "100%"], fontsize=8.5)
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    ax.grid(axis="x", linestyle="--", alpha=0.4)
    for yi, p, lb in zip(y, pcts, labels):
        ax.text(min(p + 2, 102), yi, lb, va="center", ha="left", fontsize=8.0, color="#0F172A")
    ax.set_title("KWS V3 NPU + PULPissimo SoC 七阶段 Sign-off 完成度对账（2026-12-03）", fontsize=11, fontweight="bold", color="#1B365D", pad=10)
    plt.tight_layout()
    plt.savefig(out_png, dpi=200)
    plt.close()


def make_chart_6dim_radar(out_png: Path) -> None:
    dims = [
        "1. 需求追溯\nVPlan (95%)",
        "2. 代码覆盖率\n(61%→90%+有效)",
        "3. 功能与Cross\n覆盖 (95%)",
        "4. Checker独立\n与负向自证 (100%)",
        "5. SVA与Formal\n完备性 (80%)",
        "6. Bug收敛与\n单一快照 (78%)",
    ]
    vals = [95, 68, 95, 100, 80, 78]
    angles = np.linspace(0, 2 * np.pi, len(dims), endpoint=False).tolist()
    vals_c = vals + vals[:1]
    angles_c = angles + angles[:1]

    fig = plt.figure(figsize=(9.0, 4.1), dpi=200)
    ax1 = fig.add_subplot(121, polar=True)
    ax1.set_theta_offset(np.pi / 2)
    ax1.set_theta_direction(-1)
    ax1.plot(angles_c, vals_c, color="#1D4ED8", linewidth=2.2, label="当前实测进度")
    ax1.fill(angles_c, vals_c, color="#3B82F6", alpha=0.22)
    ax1.plot(angles_c, [98]*len(angles_c), color="#15803D", linestyle="--", linewidth=1.2, label="Sign-off 门槛")
    ax1.set_xticks(angles)
    ax1.set_xticklabels(dims, fontsize=7.5, color="#1E293B")
    ax1.tick_params(axis="x", pad=12)
    ax1.set_ylim(0, 105)
    ax1.set_yticks([25, 50, 75, 100])
    ax1.set_yticklabels(["25", "50", "75", "100"], fontsize=7, color="#64748B")
    ax1.set_title("六维客观闭环成熟度雷达", fontsize=10, fontweight="bold", color="#1B365D", pad=20)
    ax1.legend(loc="lower center", bbox_to_anchor=(0.5, -0.32), ncol=2, fontsize=7.8, frameon=False)

    # Right subplot: Per-module code coverage highlights vs denominator pollution
    ax2 = fig.add_subplot(122)
    mods = [
        "i2s_async_fifo",
        "pcm_format_adapter",
        "descriptor_decode",
        "result_writer",
        "quiet_frame_gate",
        "abi2_kws_axi_top",
        "abi2_kws_csr (旧有限)",
        "abi2_copy_engine (无算子)",
        "identity_csr (含大svh)",
    ]
    stmt_pct = [100.0, 100.0, 100.0, 98.78, 98.73, 89.74, 51.46, 56.09, 1.26]
    bar_cols = ["#15803D"]*6 + ["#D97706", "#DC2626", "#DC2626"]
    ym = np.arange(len(mods))[::-1]
    ax2.barh(ym, stmt_pct, color=bar_cols, height=0.6)
    ax2.set_yticks(ym)
    ax2.set_yticklabels(mods, fontsize=7.8, color="#1E293B")
    ax2.set_xlim(0, 118)
    ax2.set_xlabel("Questa 原生 Statement 覆盖率 (%)", fontsize=8.2)
    ax2.set_title("核心模块实测 vs 分母污染模块 (B-05)", fontsize=10, fontweight="bold", color="#1B365D", pad=10)
    ax2.spines["top"].set_visible(False)
    ax2.spines["right"].set_visible(False)
    ax2.grid(axis="x", linestyle="--", alpha=0.4)
    for yi, v in zip(ym, stmt_pct):
        ax2.text(v + 1.5, yi, f"{v:.1f}%", va="center", fontsize=7.5, color="#0F172A")

    plt.tight_layout()
    plt.savefig(out_png, dpi=200)
    plt.close()


# =====================================================================
# PDF 1: Standard SoC/IP Sign-off Flow + Project Progress
# =====================================================================
def build_pdf_1() -> Path:
    chart1 = TMP_DIR / "chart_signoff_stages.png"
    make_chart_signoff_stages(chart1)

    doc = init_doc(
        "KWS V3 NPU IP 与 PULPissimo SoC 验证签核（Sign-off）标准流程与项目进度报告",
        "从验证计划制定、前仿真收敛、静态 CDC/RDC，到门级后仿与物理流片签核的全链路工程对账",
        [
            "文档版本：R1（2026-12-03）  |  产品基线：KWS V3（VB31/VP31、N32/M4/R18、STR1 ABI 1.2）",
            "核心分支锚点：codex/kws-parallel-verif-r1 (1d9973b) · codex/flash-uart-wake-r1 (d141908) · codex/vq01-expanded-r5 (5a31494)",
            "依据文档：docs/plans/kws_verification_signoff_master_plan_20261129.md 及各阶段 SHA-256 绑定实测归档",
        ],
    )

    add_h1(doc, "1. 工业界 SoC / IP 验证从制定计划到 Sign-off 的七阶段标准流程")
    add_p(
        doc,
        "在量产级 ASIC / SoC 芯片研发中，验证签核（Verification Sign-off）不是单次仿真跑通即可宣布结束的动作，而是一套由前向后、层层收口的七阶段门禁体系。本报告将工业界标准签核流程与 KWS V3（持续流式语音唤醒 NPU + PULPissimo SoC）截至 2026 年 12 月 3 日的实际工程进度逐项对齐，明确已闭环资产、已修复缺陷与剩余流片缺口。",
    )
    add_figure(doc, chart1, "图 1：KWS V3 NPU 与 PULPissimo SoC 在七大 Sign-off 阶段的当前完成度对账（2026-12-03）")

    add_table(
        doc,
        ["阶段", "工业界标准要求", "KWS V3 项目当前实测进展", "状态与剩余门禁"],
        [
            [
                "G-V1\n规格与VPlan",
                "冻结总线/数值/生命周期契约；建立 Requirement→Test→Checker→Cov 追溯矩阵。",
                "ABI2 W8A8、因果流式(lag=0/n=100/216)、STR1 1.2 均由 JSON Schema 生成绑定；audit_kws_v3_vplan.py 覆盖 8 大需求簇与全部 12 个 ERR_* 错码。",
                "92% (主体完成)\n待最终 KWS+静音候选模型拍板冻结。",
            ],
            [
                "G-V2\nIP与子系统前仿",
                "独立 Golden Oracle 逐位比对、背压/FIFO压力、并发故障注入与回归保护。",
                "69算子/FE连续流零差异；49-bit FIFO 12组跨频100%覆盖；str1_crv_cross_tb 90/90多维交叉100%命中；B-01/B-02 两项 RTL 缺陷已修复并完成新旧差分验证。",
                "98% (核心闭环)\n仅待多分支合流后复跑。",
            ],
            [
                "G-V3\nSoC整机联调",
                "真实 CPU + Boot ROM + 外部 Flash 冷启动 + 真实外设引脚 + 低功耗门控。",
                "d141908 跑通无 JTAG SPI Flash 冷启动 99.4 KB KWS 固件/模型 + PER 唤醒打印 UART0 后 57.3 us 重关钟（8/8 用例）；活跃期 6 次动态变频 49 条记录全通。",
                "90% (单分支均通)\n待 d141908 与 1d9973b 合流复跑单一 SHA。",
            ],
            [
                "G-V4\n覆盖率与SVA",
                "原生 Code Coverage (Line/Branch/FSM/Toggle)、多维 Cross 100% 与 SVA/Formal。",
                "Questa 44 模块 -cover sbcef 打通（总覆盖 61.13%，活跃流模块 88%–100%、核心 FSM 100%）；bind SVA 负向自检捕获通过。",
                "75% (基线打通)\n待清理 B-05 头文件/死代码分母并做多 seed 扩跑。",
            ],
            [
                "G-V5\nLint/CDC/RDC",
                "全芯片 RTL Lint、跨时钟域 CDC、跨复位域 RDC 清零，豁免须附动态证据。",
                "合并态 pulp_soc 上 NPU/I2S 跨域已清零；但首次检出 V4 JTAG 诊断与 UART 共 193 条 Error（含 5 条 Reset_sync02 真缺陷 B-03）。",
                "45% (根因已定位)\n待修 B-03 并切 VC SpyGlass RDC 顶层签核。",
            ],
            [
                "G-V6\n硬核/DFT/GLS",
                "替换实体 SRAM/ROM/CIM Macro/Pad；Scan/MBIST 验证；Zero-delay 与 SDF GLS。",
                "已建成零探针/零 force 纯引脚测试台 str1_pin_only_gls_tb，跑通 abi2_kws_axi_top 综合网表首轮 Zero-delay GLS（11,446 项检查零 X 态）。",
                "30% (GLS破冰)\n缺实体 N32 Macro/Foundry SRAM/DFT 与 SDF 后仿。",
            ],
            [
                "G-V7\nSTA/功耗/上板",
                "多工艺角 MMMC STA 闭合、门级 SAIF 真实 mW 功耗签核、原型板级实测。",
                "25 MHz OOC 综合 WNS=+20.122ns/WHS=+0.168ns 零违例；软件模型 5a31494 独立集首词正确率达 338/400 (84.5%)。",
                "35% (预研完成)\n待优化 B-04 FIFO 面积、接入工艺库做 STA/SAIF 与上板。",
            ],
        ],
        [2.3, 4.3, 6.2, 4.2],
    )

    add_h1(doc, "2. 截至 2026-12-03 的多轨并行收口态势与核心里程碑", page_break=False)
    add_p(
        doc,
        "2026 年 11 月 29 日至 12 月 3 日期间，项目采用隔离 git worktree 多轨并行推进，在不相互污染代码索引的前提下，集中攻克了自主冷启动、PER 门控唤醒 UART、原生代码覆盖率、静态 CDC 重扫、零延时门级后仿以及两项高危 RTL 缺陷修复：",
    )
    add_table(
        doc,
        ["分支 / 锚点", "核心交付内容与实测数据", "验收状态"],
        [
            [
                "codex/kws-parallel-verif-r1\n(1d9973b, 2026-12-03)",
                "完成 P1–P6 全量专项验证，随后实施并验证 B-01（同拍 Macro 报错死锁）与 B-02（运行期 flush_i 模型保留）修复：旧 RTL 在 B01-A 复现卡死 ST_DRAIN；新 RTL 全套 11 项回归全绿（23,324 项检查，90/90 交叉 100%，总覆盖 61.13%）。",
                "DONE\n(含新旧 A/B 证据)",
            ],
            [
                "codex/flash-uart-wake-r1\n(d141908, 2026-11-29)",
                "Questa 8/8 整机用例通过（F1–F3、P1–P4、Flash-P2）：无 JTAG 自主从 SPI Flash 搬运 99.4 KB 完整 KWS 固件/模型至 L2 SRAM；PER CLOSED 状态下按需唤醒发完 10 帧 UART0 CSV 后 57.3 us 自动重回 CLOSED；CLOSING 相位扫描 536 笔 APB 读全通。",
                "DONE\n(待与 1d9973b 合流)",
            ],
            [
                "codex/vq01-expanded-r5\n(5a31494, 2026-11-29)",
                "扩充 2,700 条训练录音（307 名说话人），+220 步因果一秒首次确认读出：独立留出集首次按时正确 338/400（84.50%，95% CI [80.51, 88.12]%），词表外误触发由 245 降至 186/800，官方单段 Top-1 2918/3081（94.71%）。",
                "DONE\n(待最终模型锁定)",
            ],
            [
                "codex/str1-compact-uart-coverage-r1\n(0afa155, 2026-11-24)",
                "STR1 ABI 1.2（16B 紧凑环 512B/32槽）、CPU L2 子字访问 guard、UART0 逐帧 CSV，Questa 12/12 整机回归与 23/23 功能 bin 闭合。",
                "DONE\n(已被上两分支继承)",
            ],
        ],
        [4.5, 9.6, 2.9],
    )

    add_h1(doc, "3. B-01 ～ B-05 关键缺陷与签核阻塞项闭环总账", page_break=True)
    add_table(
        doc,
        ["编号", "类别与影响位置", "状态", "根因摘要与闭环/下一步方案"],
        [
            [
                "B-01",
                "RTL 永久死锁（高危）\nabi2_execute_fabric.sv\nabi2_cim_dense_engine.sv",
                "已修复\n(DONE)",
                "旧 RTL 中 macro_cim_en_o 置位 outstanding_q<=1 覆盖同拍 macro_err_valid_i 清零，导致 ST_DRAIN 永久死锁。已用 !macro_err_valid_i 门控发射脉冲并令错误清零具最高优先级，通过 A/B 复现与全回归。",
            ],
            [
                "B-02",
                "RTL 契约不对称（中危）\nabi2_kws_axi_top.sv\nkws_soc_identity_csr.sv",
                "已修复\n(DONE)",
                "旧 RTL 将原始 flush_i 接入 u_identity.invalidate_i，与 abi2_kws_csr D08 契约冲突。已改为 safe_flush 仅清在途响应与未完成 loading_q，保留已发布模型与 generation，下一会话免重装直接通过。",
            ],
            [
                "B-03",
                "SoC 真 CDC/RDC 缺陷（高危）\nsoc_debug_controller.v\nudma_uart_top / jtag_diag",
                "待修复\n(下一优先)",
                "合并版 pulp_soc 检出 193 条 Error，核心含 jtag_trst_ni 跨复位 soc_clk_i、soc_rstn_synced_i 跨复位 per_clk_i UART FIFO、同步器首级 D 端同步清零。需定向修复并切换 VC SpyGlass RDC。",
            ],
            [
                "B-04",
                "综合面积/扇出膨胀（高危）\nkws_i2s_async_fifo.sv",
                "待优化",
                "512×49b 组合异步读无法推断 BRAM/SRAM，退化为 25,088 个 FF + ~3.5 万 LUT6（i2s_clk 扇出 25,141），导致 abi2_kws_axi_top 达 65,055 LUT。建议改为 1 拍同步读双口 RAM + 预取寄存器。",
            ],
            [
                "B-05",
                "代码覆盖分母污染（中危）\nkws_stream_profile.svh\nabi2_copy_engine / csr",
                "待收敛",
                "头文件大调度函数表被重复包含产生 ~6,490 条未调用函数语句，叠加 V3 无 COPY 算子与绑零有限 CSR。拆分常量头文件并签正式 Waiver 后，有效代码覆盖可立即收敛至 >90%。",
            ],
        ],
        [1.5, 4.2, 2.1, 9.2],
    )

    add_h1(doc, "4. 迈向最终流片 Sign-off 的四步收口路线图")
    add_callout(
        doc,
        "核心工程建议：严格按“先清设计缺陷、再大合流、后硬核后仿”的顺序推进",
        "1) 近期（1 周内）：在独立分支连续关闭 B-03（CDC/RDC 真缺陷修复 + VC SpyGlass 顶层清零）、B-04（I2S FIFO 同步读 SRAM/BRAM 化）与 B-05（头文件拆分 + 死逻辑 Waiver）。\n"
        "2) 中期（大合流门禁）：将 d141908（Flash 冷启动 + PER 唤醒 UART）与 1d9973b（B-01/B-02 及 B-03/B-04/B-05 修复）以及最终锁定模型合并至单一主线 SHA，一次性跑通全量单元 + 子系统 + 整机 + 30 种子 CRV 回归，正式冻结 RTL（M-A / M-B 签核）。\n"
        "3) 后期（硬核与网表签核）：接入目标工艺 Foundry SRAM/ROM、实体 N32/M4 CIM Macro、真实 FLL 与 Pad，插入 DFT（Scan/MBIST），利用已就绪的纯引脚测试台执行长流 Zero-delay GLS 与多工艺角 SDF Timing GLS。\n"
        "4) 最终签核（物理与板级）：完成 MMMC STA 零违例、门级真实音频负载 SAIF 动态/静态功耗（mW）账本及 FPGA 原型板（真实 I2S 麦克风 + SPI Flash + 物理串口）实测验收（M-C 签核）。",
    )

    docx_path = TMP_DIR / "signoff_flow_20261203.docx"
    pdf_path = OUT_DIR / "KWS_SoC_IP验证从计划到Sign-off标准流程与项目进度报告_20261203.pdf"
    doc.save(str(docx_path))
    export_docx_to_pdf(docx_path, pdf_path)
    n_pages = render_pdf_pages(pdf_path, "pdf1")
    print(f"PDF1 generated: {pdf_path} ({n_pages} pages)")
    return pdf_path


# =====================================================================
# PDF 2: 6-Dimensional Pre-Silicon Verification Closure Report
# =====================================================================
def build_pdf_2() -> Path:
    chart2 = TMP_DIR / "chart_6dim_radar.png"
    make_chart_6dim_radar(chart2)

    doc = init_doc(
        "KWS V3 前仿真验证充分性：六维客观闭环标准与项目实测进度报告",
        "如何科学判定前仿真 Pattern 已充分完备 —— 需求追溯、代码覆盖、多维交叉、防漏检自证、SVA/Formal 与 Bug 收敛",
        [
            "文档版本：R1（2026-12-03）  |  评估对象：KWS V3 生产 RTL (rtl/kws/**) 与 PULPissimo SoC 集成层",
            "核心证据来源：Questa 2021.4_2 原生 UCDB (61.13%) · 90/90 多维 Cross · B-01/B-02 A/B 差分报告 · d141908 整机覆盖",
            "核心原则：绝不以“跑过多少条音频”判定验证充分，必须依靠六个正交维度的客观量化闭环",
        ],
    )

    add_h1(doc, "1. 为什么不能凭“用例数量”判断前仿真是否充分？")
    add_p(
        doc,
        "在数字芯片前仿真中，1,000 条正常语音样本可能始终重复走在同一条正常推理控制路径上，对总线背压、同拍报错、环回绕边界、跨时钟复位等微架构死角贡献为零。因此，工业界判定前仿真完备（Pre-silicon Functional Closure）严格依赖六个正交维度的客观闭环。只有当六个维度全部达标，才能在流片前建立足够信心。",
    )
    add_figure(doc, chart2, "图 1：左——KWS V3 前仿真六大客观闭环维度当前成熟度；右——Questa 44 模块实测语句覆盖率对比（暴露 B-05 分母污染）")

    add_h1(doc, "2. 六个正交维度的工业界标准与本项目实测进度逐项对账")

    add_table(
        doc,
        ["闭环维度", "工业界客观退出标准", "KWS V3 当前实测证据（截至 2026-12-03）", "当前差距与收口动作"],
        [
            [
                "维度 1\n需求追溯\n(VPlan 100%)",
                "规格书每一条款、寄存器位域、状态机与 ERR_* 错码均绑定 Test + Checker + Cov。",
                "tools/audit_kws_v3_vplan.py 已完成 ABI2/STR1 1.2 自动审计：8 大需求簇、全部 12 个 ERR_* 错误码 100% 映射到实测 TB 与 SVA，0 漏测错码。",
                "差距小（95%）。待主线大合流后纳入 Flash 冷启动与最终选定静音模型条款。",
            ],
            [
                "维度 2\n原生代码覆盖率\n(Code Coverage)",
                "合并 UCDB 后 Line/FSM 100%、Branch/Cond >=98%、Toggle >=95%，未命中项逐行签 Waiver。",
                "Questa 44 模块 -cover sbcef 打通：i2s_async_fifo/pcm_format/desc_decode 均 100%，result_writer 98.78%，quiet_frame_gate 98.73%，核心 FSM 状态均 100%；合并总覆盖 61.13%。",
                "主要瓶颈（B-05）：大调度头文件被重复包含引入 ~6,490 条未调用函数，叠加无算子 copy_engine 与旧有限 CSR。拆分+Waiver 后可立即达标。",
            ],
            [
                "维度 3\n功能与多维交叉\n(Cross Cov)",
                "非仅一维事件枚举，必须构建 状态×异常×背压×门控 多维 cross 并 100% 命中，illegal_bins=0。",
                "str1_crv_cross_tb 4 组多维 cross（writer 11错×背压、4阶段×取消、quiet 4态×3活动×背压、wrapper 生命周期）90/90 bins 100% 命中；整机 23+6 bins 全命中。",
                "子系统已闭环（95%）。待合流后补充整机级 Flash×PER×UART×活跃变频 交叉点。",
            ],
            [
                "维度 4\nChecker独立与\n负向变异自证",
                "独立 Golden Oracle、非零比对计数、pending==0 排空检查；故意注错必须 100% 捕获。",
                "全链路坚持独立整数参考与 SHA 绑定；已完成 Flash 单字节篡改、FIFO 删 valid 保护、SVA 负向变异（精准触发 A_WRITER_PRESSURE_IMPLIES_PUB）及 B-01 旧代码死锁复现。",
                "已达标（100%）。后续新增用例继续保持负向变异纪律即可。",
            ],
            [
                "维度 5\nSVA协议断言与\nFormal 证明",
                "全总线/握手挂载 SVA 零违例；复杂仲裁、异步 FIFO、写环状态机辅以 Formal 无死锁证明。",
                "kws_str1_sva_binds.sv 非侵入式绑定 5 大核心模块（AXI 4K/稳定、producer 晚于 B、PER wake 保持、Gray 单步单 bit），全回归零违例。",
                "局部待补（80%）。可对 tcdm_arbiter_2x1、小深度 49-bit FIFO 与 B-03 同步路径补 Formal/SVA。",
            ],
            [
                "维度 6\nBug收敛率归零\n与单一快照全绿",
                "多随机种子（>=30 seeds）扩跑无新 RTL Bug；最终冻结单一 SHA 快照全套回归 100% PASS。",
                "本轮高强度交叉压测成功抓出并彻底修复 B-01（同拍 Macro 报错死锁）与 B-02（flush_i 身份非对称），验证手段已显露真实抓 Bug 能力。",
                "待合流收敛（78%）。完成 B-03/B-04 修复与分支合流后执行 >=30 seeds 扩跑验证归零。",
            ],
        ],
        [2.4, 4.1, 5.8, 4.7],
    )

    add_h1(doc, "3. 本轮前仿真深化实战：多维 Cross 与 B-01/B-02 真 Bug 闭环案例", page_break=True)
    add_p(
        doc,
        "本轮推进中最具代表性的前仿真价值体现，是通过构建多维并发异常交叉测试台（str1_crv_cross_tb.sv）与原生代码覆盖率审计，在“此前定向回归全部 PASS”的既有 RTL 中直接抓出了 2 项真实硬件 Bug（B-01、B-02）与 1 项覆盖率结构盲区（B-05），并完成了严格的新旧 A/B 差分验证：",
    )
    add_table(
        doc,
        ["验证专题", "实测场景与激励深度", "实测结果与抓 Bug 收益"],
        [
            [
                "B-01 同拍 Macro 报错\n新旧 A/B 差分验证",
                "精确在 abi2_cim_dense_engine 处于 ST_COMPUTE_READY (ready=1) 与 ST_PROG_PULSE 同拍注入单周期 macro_err_valid_i 脉冲，并屏蔽后续 Macro 正常返回。",
                "旧 RTL 实测 12 ms 永久卡死在 ST_DRAIN (macro_compute_outstanding_q=1)；修复后新 RTL 立即排空并释放 I2S，全回归 0 误差通过。",
            ],
            [
                "B-02 运行期 flush_i\nD08 契约对称验证",
                "在 Gen 2 会话运行中施加协作式 flush_i，随后不重装 44 KB 模型 SRAM 直接提交 Gen 2 新会话；另测空闲期 CSR_MODEL_BEGIN 半途 flush_i。",
                "旧 RTL 报 ERR_IDENTITY (0x103) 迫使重装；修复后已发布模型与 Gen=2 完整保留、新会话直接 PASS，且半途装载被 safe_flush 干净拒绝。",
            ],
            [
                "Quiet Gate 门限高频\n抖动与满队列压测",
                "在 -2200/-2240 门限上下构造 LOW/HYST/HIGH 逐帧高频切换（Chatter）、4 状态×3 活动×背压 24 交叉、满 FIFO 同拍 pop+push 及反相门限负测。",
                "24/24 交叉 bin 100% 命中，kws_quiet_frame_gate 语句覆盖率达 98.73%、分支 95.55%，验证与具体训练权重完全解耦的硬件状态机健壮性。",
            ],
            [
                "整机输出活跃期\n6 次动态变频扫描",
                "修复旧脚本仅在首帧输出前（<420 ms）切钟的盲区，强制等待 records>=1（1.21–1.44 s）后在 16.0/10.5/13.5/12.288 MHz 间切换 6 次。",
                "跨 16 槽环 3 次物理回绕、5 次批量 IRQ16 + CPU WFI 睡眠（1,847 万周期）与 PER 门控，24,000 样本 / 49 条紧凑记录 100% 逐位通过。",
            ],
        ],
        [3.6, 6.7, 6.7],
    )

    add_h1(doc, "4. 前仿真最终退出（RTL Freeze）前的剩余 Checklist")
    add_callout(
        doc,
        "前仿真距离 100% 充分签核仅剩 3 项明确可量化动作",
        "1. 消除 B-05 覆盖率分母污染：将 kws_stream_profile.svh 中的纯常量（MODEL_ID / IMAGE_SHA / RECORD 计数）与大调度函数表分离，使 kws_soc_identity_csr 与 kws_npu_stream_top 不再背负 ~6,490 条未调用语句；对 V3 架构无 COPY 算子的 abi2_copy_engine 与绑零有限模式 CSR 签署正式结构不可达 Waiver，使有效生产 RTL 语句/分支覆盖率正式跨越 >=98% 门槛。\n"
        "2. 补齐 B-03（CDC/RDC）与 B-04（FIFO 同步读）修复后的关联回归：两项均为硬件结构改动，修复后须重跑 49-bit FIFO 12 组跨频压力、str1_crv_cross_tb 与 SVA 负测。\n"
        "3. 单一主线 SHA 大合流 + >=30 随机种子扩跑：合并 d141908（Flash 冷启动 + PER 唤醒 UART）、1d9973b（B-01/B-02 修复）与最终模型镜像后，在同一源码快照下一次性通过全量回归并确认多随机种子扩跑零新 Bug，即可正式宣布前仿真充分签核。",
        bg_hex="F0FDF4",
        accent="15803D",
    )

    docx_path = TMP_DIR / "presilicon_6dim_20261203.docx"
    pdf_path = OUT_DIR / "KWS_前仿真验证六维客观闭环标准与项目进度报告_20261203.pdf"
    doc.save(str(docx_path))
    export_docx_to_pdf(docx_path, pdf_path)
    n_pages = render_pdf_pages(pdf_path, "pdf2")
    print(f"PDF2 generated: {pdf_path} ({n_pages} pages)")
    return pdf_path


if __name__ == "__main__":
    build_pdf_1()
    build_pdf_2()
