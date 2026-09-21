"""Render the approved contract MD as a Chinese PDF, from a single source."""
from pathlib import Path
import hashlib
import html
import re
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.lib import colors
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.pagesizes import A4
from reportlab.platypus import SimpleDocTemplate, Paragraph, PageBreak

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'spec/abi2/abi2_interface_contract_spec.md'
TARGET = ROOT / 'output/pdf/abi2_interface_contract_spec_v1_6.pdf'


def main():
    pdfmetrics.registerFont(TTFont('ContractCN', 'C:/Windows/Fonts/simhei.ttf'))
    common = dict(fontName='ContractCN', wordWrap='CJK', textColor=colors.HexColor('#223247'))
    styles = {
        'body': ParagraphStyle('body', fontSize=10.2, leading=16.5, spaceAfter=9, **common),
        'h1': ParagraphStyle('h1', fontSize=21, leading=29, spaceAfter=16, **common),
        'h2': ParagraphStyle('h2', fontSize=15, leading=22, spaceBefore=10, spaceAfter=12, keepWithNext=True, **common),
        'h3': ParagraphStyle('h3', fontSize=11.5, leading=18, spaceBefore=10, spaceAfter=7, keepWithNext=True, **common),
        'bullet': ParagraphStyle('bullet', fontSize=10.2, leading=16.5, leftIndent=12, firstLineIndent=-10, spaceAfter=8, **common),
    }
    raw = SOURCE.read_text(encoding='utf-8')
    digest = hashlib.sha256(SOURCE.read_bytes()).hexdigest()
    story = []
    for block in re.split(r'\n\s*\n', raw.strip()):
        if block == '<!-- pagebreak -->':
            story.append(PageBreak())
            continue
        lines = block.splitlines()
        if all(line.startswith('- ') for line in lines):
            for line in lines:
                story.append(Paragraph('- ' + html.escape(line[2:]), styles['bullet']))
            continue
        style = 'body'
        for prefix, name in (('### ', 'h3'), ('## ', 'h2'), ('# ', 'h1')):
            if block.startswith(prefix):
                block = block[len(prefix):]
                style = name
                break
        story.append(Paragraph(html.escape(block.replace('\n', ' ')), styles[style]))
    def footer(canvas, doc):
        canvas.saveState()
        canvas.setStrokeColor(colors.HexColor('#c8d5e3'))
        canvas.line(42, 39, A4[0]-42, 39)
        canvas.setFont('ContractCN', 8)
        canvas.setFillColor(colors.HexColor('#52677e'))
        canvas.drawString(42, 26, 'ABI2 接口与已确认规则 | v1.6 | 2026-09-20')
        canvas.drawRightString(A4[0]-42, 26, f'{doc.page}')
        canvas.restoreState()
    TARGET.parent.mkdir(parents=True, exist_ok=True)
    doc = SimpleDocTemplate(str(TARGET), pagesize=A4, leftMargin=42, rightMargin=42, topMargin=39, bottomMargin=53,
                            title='ABI2 NPU 接口与已确认规则 Spec v1.6', author='NebulaCore / ABI2',
                            subject=f'Source MD SHA256: {digest}')
    doc.build(story, onFirstPage=footer, onLaterPages=footer)
    print(f'PDF: {TARGET}\nSource SHA256: {digest}')


if __name__ == '__main__':
    main()
