"""Create the software quiet-gating research summary from frozen local evidence.

Run with the Python returned by Codex load_workspace_dependencies. No NN run,
training, RTL change, or external service is performed by this document builder.
"""
from pathlib import Path
import hashlib
import json

from docx import Document
from docx.enum.table import WD_TABLE_ALIGNMENT, WD_CELL_VERTICAL_ALIGNMENT
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.shared import Cm, Pt, RGBColor

ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / 'docs/versioning/evidence/kws-silence-summary-r1-20261117'
QA = ROOT / 'build/kws_silence_summary_r1_20261117'
DST = ROOT / 'docs/overview/KWS_NPU静音门控研究总结_20261117_R1.docx'
R2 = ROOT / 'docs/versioning/evidence/kws-silence-gate-fair-r2-20261116'
R1 = ROOT / 'docs/versioning/evidence/kws-silence-gate-sw-r1-20261111'


def read(path):
    return json.loads(Path(path).read_text(encoding='utf-8'))


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def dump(path, value):
    Path(path).write_text(json.dumps(value, ensure_ascii=False, indent=2)+'\n', encoding='utf-8')


def clarify_metrics():
    """Use versioned clarification after the first authenticated aggregation."""
    dst = EVIDENCE / 'metric_clarification.json'
    if dst.exists():
        return read(dst)
    source = ROOT / 'build/silence_gate_fair_r2_20261116/results/test/cases.jsonl'
    relative = source.relative_to(ROOT).as_posix()
    entries = [entry for manifest in (ROOT / 'releases/kws-silence-gate-fair-r2-20261116').glob('part-*/assets_manifest.json')
               for entry in read(manifest)['files'] if entry['path'] == relative]
    assert len(entries) == 1 and sha(source) == entries[0]['sha256']
    rows = [json.loads(line) for line in source.read_text(encoding='utf-8').splitlines()]
    counts = dict(detected_no_wrong=0, detected_with_wrong=0, missed_with_wrong=0, missed_no_wrong=0)
    histogram = {}
    for row in rows:
        metric = row['metrics']['baseline']['b']
        detected, wrong = metric['detected'], metric['wrong_keyword_events']
        key = ('detected_with_wrong' if wrong else 'detected_no_wrong') if detected else ('missed_with_wrong' if wrong else 'missed_no_wrong')
        counts[key] += 1
        histogram[str(wrong)] = histogram.get(str(wrong), 0)+1
    assert counts == dict(detected_no_wrong=807, detected_with_wrong=103, missed_with_wrong=67, missed_no_wrong=23)
    result = dict(status='PASS', source=relative, source_sha256=sha(source), cases=len(rows),
                  counts=counts, wrong_event_histogram=histogram,
                  correct_b_detected=910, wrong_event_count=252, cases_with_wrong_event=170,
                  interpretation='Read-only aggregation of existing R2 outputs; no new inference or change to the frozen R2 results.')
    dump(dst, result)
    return result


def font(run, size=None, bold=None):
    run.font.name = 'Calibri'
    run._element.get_or_add_rPr().get_or_add_rFonts().set(qn('w:eastAsia'), '宋体')
    run.font.color.rgb = RGBColor(0, 0, 0)
    if size is not None:
        run.font.size = Pt(size)
    if bold is not None:
        run.bold = bold


def paragraph(text='', *, style=None, size=None, bold=None, after=6):
    p = DOC.add_paragraph(style=style)
    p.paragraph_format.space_after = Pt(after)
    p.paragraph_format.line_spacing = 1.22
    r = p.add_run(text)
    font(r, size, bold)
    if style and (style.startswith('Heading') or style in ('Title', 'Subtitle')):
        r._element.get_or_add_rPr().get_or_add_rFonts().set(qn('w:eastAsia'), '微软雅黑')
    return p


def heading(text, level=1):
    p = paragraph(text, style=f'Heading {level}', after=8)
    p.paragraph_format.keep_with_next = True
    return p


def page(text):
    p = heading(text)
    p.paragraph_format.page_break_before = True


def note(text):
    return paragraph(text, size=9, after=6)


def table(headers, rows, widths, *, size=9.5, pad=85):
    t = DOC.add_table(rows=1, cols=len(headers))
    t.alignment = WD_TABLE_ALIGNMENT.CENTER
    t.autofit = False
    for cell, width in zip(t.rows[0].cells, widths):
        cell.width = Cm(width)
    for column, width in zip(t.columns, widths):
        column.width = Cm(width)
    for i, values in enumerate([headers]+list(rows)):
        cells = t.rows[0].cells if i == 0 else t.add_row().cells
        for j, (cell, text) in enumerate(zip(cells, values)):
            cell.width = Cm(widths[j])
            cell.vertical_alignment = WD_CELL_VERTICAL_ALIGNMENT.CENTER
            tcpr = cell._tc.get_or_add_tcPr()
            shd = OxmlElement('w:shd')
            shd.set(qn('w:fill'), 'DCE6F1' if i == 0 else ('F4F7FA' if i % 2 == 0 else 'FFFFFF'))
            tcpr.append(shd)
            margins = OxmlElement('w:tcMar')
            for side in ['top', 'left', 'bottom', 'right']:
                x = OxmlElement('w:'+side)
                x.set(qn('w:w'), str(pad if side in ('top', 'bottom') else 85))
                x.set(qn('w:type'), 'dxa')
                margins.append(x)
            tcpr.append(margins)
            p = cell.paragraphs[0]
            p.paragraph_format.space_before = Pt(1)
            p.paragraph_format.space_after = Pt(1)
            p.paragraph_format.line_spacing = 1.05
            p.alignment = WD_ALIGN_PARAGRAPH.LEFT if j == 0 else WD_ALIGN_PARAGRAPH.CENTER
            r = p.add_run(str(text))
            font(r, size, i == 0)
        trpr = t.rows[i]._tr.get_or_add_trPr()
        no_split = OxmlElement('w:cantSplit')
        trpr.append(no_split)
        if i == 0:
            repeat = OxmlElement('w:tblHeader')
            trpr.append(repeat)
    borders = OxmlElement('w:tblBorders')
    for side in ['top', 'left', 'bottom', 'right', 'insideH', 'insideV']:
        x = OxmlElement('w:'+side)
        x.set(qn('w:val'), 'single')
        x.set(qn('w:sz'), '4')
        x.set(qn('w:color'), 'D9D9D9')
        borders.append(x)
    t._tbl.tblPr.append(borders)
    paragraph('', after=2)
    return t


def matrix(report, branch):
    rows = []
    for state, label in [('freeze', '冻结'), ('reset', '重置'), ('template', '模板')]:
        for hold in (0, 20, 50, 100):
            m = report['summary']['all'][f'{branch}_hold{hold}_{state}']
            rows.append([label, str(hold*10), str(m['a']['detected']), str(m['b']['detected']),
                         f"{m['a']['baseline_detected_lost']} / {m['b']['baseline_detected_lost']}",
                         str(m['b']['wrong_keyword_events']), f"{m['real_nn_update_reduction_percent']:.2f}%"])
    table(['状态', '约收尾\nms', 'A检出\n条', 'B检出\n条', '新增漏检\nA / B 条', 'B错报\n事件次', 'NN更新\n减少'], rows, [1.3, 1.7, 1.6, 1.6, 2.8, 2.3, 3.3], size=9.2, pad=50)


def main():
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    QA.mkdir(parents=True, exist_ok=True)
    DST.parent.mkdir(parents=True, exist_ok=True)
    formal = read(R2 / 'test_matrix.json')
    exact = read(R2 / 'exact_tail_test.json')
    metrics = clarify_metrics()
    assert formal['summary']['all']['baseline']['b']['wrong_keyword_events'] == metrics['wrong_event_count']
    assert exact['summary']['all']['oracle_clip_hold51_template']['b']['baseline_detected_lost'] == 9

    global DOC
    DOC = Document()
    # The bundled default template carries a blue Title border and italic
    # Subtitle formatting. Clear both rather than inheriting decorative rules.
    for x in list(DOC.styles.element.iter(qn('w:pBdr'))):
        x.getparent().remove(x)
    sec = DOC.sections[0]
    sec.page_width, sec.page_height = Cm(21), Cm(29.7)
    sec.top_margin, sec.bottom_margin = Cm(1.8), Cm(1.8)
    sec.left_margin, sec.right_margin = Cm(2.2), Cm(2.2)
    sec.footer_distance = Cm(0.8)
    for name in ['Normal', 'Title', 'Subtitle', 'Heading 1', 'Heading 2']:
        st = DOC.styles[name]
        st.font.name = 'Calibri'
        st._element.get_or_add_rPr().get_or_add_rFonts().set(qn('w:eastAsia'), '宋体' if name == 'Normal' else '微软雅黑')
        st.font.color.rgb = RGBColor(0, 0, 0)
        st.font.italic = False
        st.font.underline = False
        st.font.size = Pt({'Normal': 11, 'Title': 23, 'Subtitle': 11, 'Heading 1': 16, 'Heading 2': 12}[name])
    DOC.styles['Normal'].paragraph_format.widow_control = True
    DOC.styles['Normal'].paragraph_format.space_after = Pt(6)
    for name in ['Title', 'Subtitle', 'Heading 1', 'Heading 2']:
        DOC.styles[name].font.bold = name != 'Subtitle'
        DOC.styles[name].paragraph_format.keep_with_next = True
    footer = sec.footer.paragraphs[0]
    footer.alignment = WD_ALIGN_PARAGRAPH.CENTER
    for text in ['第 ', None, ' 页']:
        if text is not None:
            font(footer.add_run(text), 9)
        else:
            fld = OxmlElement('w:fldSimple')
            fld.set(qn('w:instr'), 'PAGE')
            footer._p.append(fld)
    props = DOC.core_properties
    props.title = 'KWS NPU 静音门控研究总结'
    props.subject = '当前部署模型的静音活动门控 状态恢复和逻辑成本研究'
    props.author = 'KWS 项目'
    props.keywords = 'KWS NPU 静音门控 FE SRAM 软件评估'

    paragraph('KWS NPU 静音门控研究总结', style='Title', after=12)
    paragraph('软件研究总结  2026年11月17日  R1', style='Subtitle', after=15)
    heading('一 研究目标与主要结论')
    paragraph('建议将预存静音模板配合约半秒收尾作为后续软件诊断与微调候选，并保留冻结配合约一秒收尾作为对照。当前尚无覆盖全部背景条件的无损方案，也没有足以确定物理功耗排名的证据。', bold=True, after=12)
    paragraph('本研究希望在安静时停止不必要的NN计算和存储访问，在声音到来时恢复识别。设计优先复用现有前端FE的声音活动信息，避免增加独立VAD网络。研究范围涵盖活动判断、何时入睡、历史状态如何处理，以及节省整网计算与恢复状态之间的成本权衡。')
    heading('研究得到的主要判断', 2)
    for text in [
        '现有FE包含安静程度信息，但简单绝对门限尚不能可靠地把人声与环境声分开。相对背景门控有休眠机会，也仍有误关和唤醒问题。',
        '冻结会保留前词历史；逻辑重置造成冷启动；模板可替换旧历史，但纯静音状态可能与实际背景不匹配。三者都需要和收尾时长一起评估。',
        '纯零背景三秒间隔的200例中，模板加50个低帧收尾保持基线检出和错误事件，NN更新少39.37%。全部1000个含背景条件样本中仍新增9个B漏检。',
        '连续研究事件不等于原来的单片段分类准确率。252次错误事件来自170条样本，103条同时检出了正确B；需要先对齐分类与触发口径，再决定训练目标。',
    ]:
        paragraph('• '+text, after=7)
    heading('固定基线与研究状态', 2)
    table(['项目', '本次采用的基线或状态'], [
        ['部署模型', 'V3  VB31 / VP31  BN与ReLU  通道8 / 8 / 16 / 16  12类'],
        ['数值与前端', 'ABI2 W8A8  固定整数Hamming FE  40维A8特征'],
        ['研究进度', 'R1探索与R2公平对照完成  未训练  未修改硬件'],
        ['结果性质', '软件行为与逻辑工作量  尚非产品连续触发或物理功耗验收'],
    ], [3.1, 11.5], size=10)
    note('报告依据2026年11月11日R1、11月16日R2冻结结果及11月17日的只读指标复核。源证据与恢复入口见第九节。')

    page('二 设计目标与前端活动信息')
    paragraph('本项目的目标是在没有需要处理的声音时关闭NN的不必要更新。有声期间继续正常运行网络，不引入另一套用于跳帧的神经网络。复用FE并不意味着零额外成本：活动统计、背景参考、滞回比较、计数器和状态控制都需要资源，FE本身也必须继续提供唤醒依据。')
    paragraph('可以研究的路径是PCM进入FE，复用能量或A8特征统计作活动判断，再控制NN是否接收新帧。暂停NN时应避免将最后一条logits当成新结果重复发布。CPU结果中断只是通知有记录可消费，不能直接等同于关键词识别事件。')
    heading('FE能反映声音强弱  尚未证明能可靠识别人声', 2)
    paragraph('R1比较最终A8均值、A8的90分位数和量化前Mel总能量。语音support来自干净录音的帧RMS弱标签，并非人工人声或音素标注，因此下表AUC不能称为VAD准确率。[1]')
    table(['测试指标', 'A8均值', 'A8的90分位', 'Mel总能量'], [
        ['声音support与背景 pooled AUC', '0.6211', '0.7773', '0.8095'],
        ['幅度1/16时support漏帧', '3.69%', '2.38%', '3.38%'],
        ['幅度1/16时完全未开启语音', '1 / 230', '0 / 230', '1 / 230'],
    ], [6.2, 2.8, 2.8, 2.8], size=9.7)
    paragraph('保护弱语音的固定门限在所测真实背景上约99.93%至99.95%的帧都判断为活动；加约200ms收尾后，独立背景轨的NN保持100%开启。因而这些背景中数值没有退化，主要是没有实际关闭NN。用户不要求低声场景后，R2改用受控正常幅度比较，但仍不能跳过真实背景检验。')
    heading('相对背景有潜力  仍依赖启动假设', 2)
    paragraph('已有探索用启动最初217帧的A8均值99%分位作背景参考，再设开关滞回。FE探索的990个关联条件流中，至少一次开启的比例为99.697%，support保留95.927%；至少开启一次不足以证明关键词所需声音被完整保留。规则依赖初始约2.4秒无人声，尚不是任意开机环境都可用的背景估计器。')
    paragraph('非关键词人声也会唤醒活动门控，仍应由NN判为unknown。30条unknown补充测试中，不断流有10条产生关键词事件、共11次，说明研究触发规则本身也需要校准。四个真实背景源只有120秒独特内容；零事件不能当作小时级误唤醒验收。')
    note('幅度1/16是数字缩放，RMS8 / 32 / 128是PCM计数，均不是声压dB SPL。R2的+20 / +10 / +5 dB是构造音频中的信噪比，不能换算成真实麦克风距离或说话声压。')

    page('三 状态处理与延迟入睡')
    paragraph('NN的运行状态包括卷积历史、循环存储位置、GAP滑动池化状态、有效性与代次等。三种策略都保持权重和参数不变；差异在于静音跨越后怎样继续使用这些运行状态。')
    table(['策略', '休眠与恢复的含义', '主要风险或额外操作'], [
        ['冻结', '停止NN更新并保存当前状态；声音回来后接着算', '静音被从NN时间轴删除，前后词可能被拼接；状态仍需保存'],
        ['逻辑重置', '新活动段按合法启动语义重建有效性、指针和代次', '无需逐地址清空全部SRAM；重新等待首输出，短词可能漏检'],
        ['预存模板恢复', '唤醒时装入离线建立的静音状态及一致元数据', '需要模板源和恢复操作；零PCM模板可能与非零背景不匹配'],
    ], [2.2, 6.0, 6.4], size=10)
    heading('什么时候改变状态', 2)
    paragraph('本轮软件执行器在休眠结束、新活动段开始时执行重置或模板初始化，然后处理唤醒当帧。硬件若以后采用该策略，也可研究在确认入睡、在途事务排空后提前恢复；但需要保证语音尾部结果已完成且不覆盖仍被使用的状态。当前没有实现硬件模板装载接口，尚不能给出恢复需要多少时钟。')
    paragraph('冻结不需要快照搬运，也不等于SRAM已断电。逻辑重置通过有效性、generation和指针生效，GAP按新代次从零积累，不需要把9676 B状态RAM逐地址清零。模板则保守按完整状态值复制估计；元数据、电源隔离和一致性控制另计。')
    heading('为什么不能一安静就立即停止计算', 2)
    paragraph('当前模型存在词片段结束后才触发正确识别的样本。R2不断流基线中，41个A、51个B的首次正确事件发生在clip结束之后。若立即停止或替换状态，尚未完成的识别可能丢失。这个现象支持收尾计算，但不能证明所有策略都必须等待一秒。')
    paragraph('延迟入睡使用低能量计数器：活动时计数清零；连续安静达到门槛才停止NN更新；休眠中满足开启阈值即恢复。滞回可降低开关抖动。收尾计算处理的是实际到来的音频帧，区别于有限片段结束后人为补零flush。')
    heading('首输出与完整历史是两个时间点', 2)
    paragraph('合法冷启动处理101帧后可在n=100产生第一组输出，完整116帧卷积历史与101帧池化窗口要到n=216才同时齐全。冻结期间的墙钟等待不增加NN历史。模板可从已预填的静音状态续跑并较快产生有效输出，但这些是人工静音历史，不代表已经积累完整真实背景，更不保证新词立即识别正确。')
    note('旧历史替换的三个数值例中，接入同样新输入后logits分别从新帧145 / 148 / 190起永久相等，n≥216全部相等。这支持有限历史最终被替换，不能保证短词在此之前及时识别。[1]')

    page('四 两轮软件实验与公平比较方法')
    heading('R1用于发现问题  R2用于对齐条件', 2)
    paragraph('R1在300条源语音和四个背景源上研究FE、冻结、重置、模板、收尾与旧历史替换。测试230条源语音含30条unknown；关键词主实验有760个关联case。原音幅度差异较大，不能将所有构造背景解释为统一SNR。R2重新校准A与B幅度，专门比较状态与收尾成本。[1][2]')
    paragraph('R2使用60条验证B、200条测试B，每条五种条件，得到300个验证、1000个测试case。连续PCM顺序为2.4秒背景、1秒A、间隔、1秒B、1.5秒尾部；A与B为不同关键词。完整流经过连续整数FE后再输入NN。')
    table(['条件', 'A与B之间间隔', '背景设置'], [
        ['zero_gap1', '1秒', '纯零PCM'],
        ['zero_gap3', '3秒', '纯零PCM'],
        ['noise_SNR20_gap3', '3秒', 'B目标SNR +20 dB'],
        ['noise_SNR10_gap3', '3秒', 'B目标SNR +10 dB'],
        ['noise_SNR5_gap3', '3秒', 'B目标SNR +5 dB'],
    ], [5.6, 3.3, 5.7], size=10)
    paragraph('A和B的干净活动RMS分别校准为1024 PCM counts；这是实验录音幅度控制，没有在部署FE中新增AGC。全部1300个正式输入无削顶，也未触发共同峰值缩放。噪声由A与B共享，测试A实际SNR分别约19.11至21.18、9.11至11.18、4.11至6.18 dB；B距目标约±0.0015 dB。')
    heading('同一开关时序比较三种状态', 2)
    paragraph('每个case保存不断流基线，以及两种门控×三种状态×四档收尾，共25条输出路径。oracle_clip利用完整clip标注边界，隔离状态和尾部影响；fe_relative使用实际FE分数与既有相对背景规则。oracle不是可部署的人声检测器，不能拿它的休眠收益冒充实际FE效果。')
    paragraph('同一门控与收尾档位下，三种状态严格使用相同mask。正式hold取0 / 20 / 50 / 100；正hold在第H个低帧已经入睡，因此实际保留H−1个低帧。表中200 / 500 / 1000ms是近似档位。前217帧统一运行并计入成本。')
    paragraph('发现H50只保留49低帧、会卡住一条A的尾部事件后，另立H51事后协议，对全部300 / 1000例和三种状态重跑，保留50个完整低帧。原矩阵不覆盖；追加结果不称新盲测。')
    note('多个条件重复使用同一B及部分A，1000case不是1000条独立录音。两split说话人和PCM隔离，但历史checkpoint训练重叠未排除，且R1语料已被研究；本轮属于开发性配对比较。')

    page('五 分类准确率与连续触发指标')
    paragraph('原验收准确率94.32%是当前VB31整数模型在3081条有限101帧输入上正确2906条，每条给一次分类。R2中的91%则是构造连续流中，在指定时间窗内至少触发一次正确B的比例。数据、历史上下文、噪声和成功条件都不同，不能直接当作模型准确率从94.32%下降到91%。[3]')
    table(['指标', '统计单位与成功条件'], [
        ['有限片段分类准确率', '每个有限101帧输入一次分类，top1等于标签'],
        ['B检出数', '每case的B窗内至少一次正确B研究事件'],
        ['基线成功变失败', '同case基线有正确B事件，门控后没有；只计新增漏检'],
        ['B错误类别事件', 'B窗内触发其他关键词的次数，一条case可有多次'],
    ], [4.7, 9.9], size=10)
    paragraph('研究事件要求关键词为top1、领先第二名至少4个A8 logit单位、连续3个新有效输出；同类事件至少间隔0.5秒。silence与unknown不作为关键词事件。B观察窗从B开始到其后1.5秒。A窗同样长，遇到B开始则截断。它是比较软件的共同规则，尚未作为产品触发策略校准。')
    heading('252是事件次数  涉及170条样本', 2)
    table(['基线B窗口表现', '样本数'], [
        ['检出正确B且没有错误事件', '807'],
        ['检出正确B且也有错误事件', '103'],
        ['未检出B但有错误事件', '67'],
        ['未检出B且没有错误事件', '23'],
        ['合计', '1000'],
    ], [11.1, 3.5], size=10)
    paragraph('252次错误事件来自170条case，其中94条各1次、70条各2次、6条各3次。103条在报错的同时仍检出了正确B，因此可同时计入检出与错报。正确B检出为807＋103＝910条；未检出B为67＋23＝90条。')
    paragraph('若额外要求检出B且窗口内没有其他关键词事件，则观察上为807 / 1000＝80.7%。这是本次连续流上的另一种更严格描述，并非原模型分类准确率。它也表明当前连续触发基线有真实问题，需要诊断，不能仅靠解释统计口径将其消除。')
    paragraph('模板H51有9个基线成功B变失败，也有4个基线失败变成功，所以净检出是910−9＋4＝905。只看净少5条会掩盖9个新增漏检。同样，重置少报错可能来自没有有效输出，必须联看漏检、输出覆盖率与延迟。')
    note('本页2×2计数由原R2逐例结果只读汇总；输入文件SHA与复核数字另存metric_clarification.json。没有重新运行NN或改变原研究指标。')

    page('六 理想边界下的状态与收尾结果')
    paragraph('下表为正式oracle矩阵的全部1000个测试case。基线A检出924、B检出910，A / B错误事件219 / 252。新增漏检指相同case中基线成功而本方案失败；NN更新减少不包含物理能量推算。')
    matrix(formal, 'oracle_clip')
    paragraph('立即冻结和立即模板均有较多新增漏检。立即重置在本构造中没有A / B事件，因为活动段结束前尚未达到当前合法首输出门槛；零错报不能解释为识别更准确。正式H50 / H100重置的B附加延迟p95约690ms，且分位只统计两边均检出的case。', size=10.5)
    heading('完整50低帧校验与纯静音结果', 2)
    paragraph('H51追加全量校验后三状态的A均检出924、新增A漏检均为0。全条件B分别为冻结908、新增漏检3；重置890、新增24；模板905、新增9。模板9个新增B漏检均来自非零背景，增加到H100也没有消失。', size=10.5)
    table(['三秒纯零间隔200例', 'A / B检出', 'B错报事件', 'NN更新减少'], [
        ['不断流基线', '191 / 185', '46', '0%'],
        ['冻结加50低帧', '191 / 185', '220', '39.37%'],
        ['重置加50低帧', '191 / 180', '15', '39.37%'],
        ['模板加50低帧', '191 / 185', '46', '39.37%'],
        ['冻结加H100', '191 / 185', '48', '28.35%'],
    ], [6.3, 2.7, 2.8, 2.8], size=9.5)
    note('模板在该纯静音组的A / B新增漏检均0，错误事件与基线一致；这是保持基线，不是185 / 200本身达到100%正确。H51是事后计时约定检查，不能取代正式H50结果。')

    page('七 实际FE门控与背景中的限制')
    paragraph('实际分支复用on＝max(最初217帧A8均值q99, −119.4)、off＝on−1。以下仍为全部1000case、同mask比较。与理想边界相比，FE误关、短暂开启和边界偏差进一步影响状态及识别。')
    matrix(formal, 'fe_relative')
    heading('净检出相同不代表逐例无损', 2)
    paragraph('实际FE的H100冻结虽然B总检出仍为910，却包含4个基线成功变失败，并由4个新增检出抵消；B错报260高于252。NN更新减少只有10.01%。H50模板新增A / B漏检4 / 24，也没有达到无损要求。')
    paragraph('R2没有一个非基线组合同时满足全条件无新增A / B漏检、A / B错误事件各不超基线的描述性筛选。更严格逐例筛选也无组合通过。这个筛选不是统计非劣检验；当前样本量、重复条件与训练重叠限制也不支持泛化保证。')
    heading('模板背景失配是待检验解释', 2)
    paragraph('理想边界H51模板的9个新增B漏检，分布为+20dB背景1例、+10dB 4例、+5dB 4例。零PCM模板未表示实际非零背景，是可能原因之一，但尚未证明全部退化由此造成。当前应先查看相同logits、事件边界、量化与背景状态，避免提前把全部问题归为需要训练。')
    paragraph('冻结的旧词错误事件、重置的无输出段、模板的背景恢复差异和FE的误休眠应分开统计。只看下一词是否最终出现，或只看休眠比例，都会漏掉对实际使用有影响的问题。')
    note('声学时间延迟按PCM数据可用时间计算，尚未加入真实硬件计算、模板复制、电源恢复或总线阻塞时间。背景与unknown负例曝光也不足以构成产品FAR / FRR验收。')

    page('八 尾部计算与状态恢复的成本')
    paragraph('用户观察到SRAM部分占据主要功耗，本轮据此分析减少访问的机会。现有证据尚未将各SRAM的动态读写、漏电、FE与NN访问分开。若主要成本是动态访问，暂停更新有潜力；若主要来自保持漏电，单纯停算不足以给出整芯片收益。')
    table(['项目', '当前调度推导的逻辑量', '计量边界'], [
        ['稳态激活列读取需求', '6392 B / NN帧', '语义依赖，不是物理端口事务'],
        ['稳态tensor写入需求', '3732 B / NN帧', '另有GAP等寄存器状态'],
        ['Macro操作', '1072次program与271次compute / 帧', '19个CIM算子，独立于上述字节账本'],
        ['Macro编程payload', '8576 B / 帧', '不是源权重SRAM读取量'],
        ['完整模板值载荷', '9676 B state＋128 B GAP＝9804 B', 'GAP是寄存器；元数据另计'],
        ['一次模板复制', '源读9804 B＋目标写9804 B', '接口、带宽和控制成本尚未实现'],
    ], [4.0, 5.6, 5.0], size=9.5)
    heading('一个完整静音周期的公平比较', 2)
    paragraph('只看A结束、经过安静、再到B到来的完整周期。H100冻结继续99个低帧；H51模板继续50个低帧并在B到来时恢复一次模板。因此模板少49次NN更新，另付一次恢复。末尾B之后没有观察下一次唤醒的收益，不重复计入这一次恢复预算。')
    paragraph('这49帧对应逻辑激活读需求313208 B、写需求182868 B，并少52528次Macro program和13279次compute。若仅作每byte同价代理，一次复制19608 B除以每帧10124 B，约为1.9368帧的激活数据需求，明显少于49帧。')
    paragraph('该1.9368是等字节工作量，不是恢复耗时1.9368帧，更不是实测能量比例。一般盈亏条件为E复制＋额外控制及唤醒保持能量，小于被省下49次稳态更新的平均总能量。模板源是ROM还是retention SRAM、端口与总线带宽、权重缓存、隔离、时钟恢复都可能改变实际结果。')
    heading('当前能作出的成本判断', 2)
    paragraph('相同hold下三策略NN更新帧相同，冻结的额外状态操作最少。跨hold比较时，模板可能以较小复制载荷换取少算几十帧，因此不能预设冻结加长收尾最省。全1000case中，H51模板的逻辑数据代理减少36.33%，H100冻结25.00%；两者含背景均有新增漏检，尚不是同质量条件下的物理能效胜出。')
    paragraph('217帧用于建立模板参考状态。主矩阵的数值前向通过拼接预填前缀等价模拟恢复，另经真实快照装入的6900列数值比较验证。成本账本按离线预存快照计，不能把软件模拟的重复预填当成硬件恢复操作。若硬件每次重新推理217帧，那是另一种高成本实现。软件NPZ、调试tags和Python对象大小也不能作为硬件存储容量。', size=10.5)

    page('九 当前结论与后续推进顺序')
    paragraph('研究方向合理，但尚未达到可直接修改硬件的阶段。预存模板加约半秒收尾在纯静音条件下有最清晰的候选证据，冻结加约一秒适合作为对照。重置受现有首输出门槛限制，不建议作为第一条微调主线。')
    heading('先对齐基线  再决定训练', 2)
    paragraph('第一步重放原3081条有限101帧分类，核对原输入、模型与数值SHA；将相同40×101整数特征送入连续执行器，对齐合法冷启动n＝100的单次输出。再用相同PCM比较有限FE与连续FE边界，最后在同一logits轨迹上拆分top1、置信差、连续命中与时间窗影响。这样才能确认连续问题来自模型、上下文还是触发规则。')
    paragraph('第二步补充目标麦克风的真实安静、变化底噪、短词和弱起音数据，检查FE误关与背景状态。门限和事件规则只用验证集校准并冻结；逐例单列新增漏检、错报、尾部完成、有效输出覆盖和延迟。')
    paragraph('第三步在完成前两步后，再从当前checkpoint研究状态感知微调。保留BN / ReLU、8 / 8 / 16 / 16、固定FE与ABI2约束，训练前向真实模拟所选门控和状态恢复。可保留不断流分支作为分类或蒸馏约束，重点覆盖尾部未完成、旧词残留、模板背景失配和唤醒起始。该方案尚未执行，不能保证训练补回被直接丢弃的必要声音。')
    paragraph('最终需要新的说话人及录音源隔离holdout；R1 / R2数据继续作开发诊断。若模型资产改变，重新导出、编译与认证整数执行，再讨论硬件状态装载、暂停边界及逐SRAM功耗测量。')
    heading('证据与复现入口', 2)
    paragraph('R1完成FE标量对照、897408个NN中间值检查及9项定向测试。R2通过20项测试；离线快照装入另一认证实例后接100帧fixture，6900个算子列及最终状态一致。21卷5521项资产恢复并逐SHA验证，指定case的五条策略路径重放逐位一致。721条弃用数据及验证123条中断、177条补齐记录均保留。[1][2][4]', size=10)
    note('[1] docs/verification/kws_silence_gate_sw_r1_20261111/README.md 及同版versioning/evidence。')
    note('[2] docs/verification/kws_silence_gate_fair_r2_20261116/README.md 及同版versioning/evidence。')
    note('[3] docs/versioning/versions/kws-v3-20261028.md 第21至27行有限分类验收记录。')
    note('[4] releases/kws-silence-gate-fair-r2-20261116/README.md 与 index.json；恢复回执见同版evidence/closure.json。')
    note('数值绑定：模型image SHA256 855328fb6ecd5e43c7ed2d75d1f4e83b9f477aa84a031dbe6796af72f3b08f22。研究源码提交 ea8c582，标签 kws-silence-gate-fair-r2-20261116。')
    note('本报告为既有软件研究总结及指标澄清，没有新增训练、NN实验、RTL修改、物理功耗测量或远端发布。')

    DOC.save(DST)
    sources = [R2 / name for name in ['test_matrix.json', 'exact_tail_test.json', 'logical_ledger.json', 'snapshot_proof.json', 'closure.json']]
    sources += [ROOT / 'docs/verification/kws_silence_gate_sw_r1_20261111/README.md', ROOT / 'docs/verification/kws_silence_gate_fair_r2_20261116/README.md', ROOT / 'docs/versioning/versions/kws-v3-20261028.md', EVIDENCE / 'metric_clarification.json']
    receipt = dict(status='AUTHORED_PENDING_RENDER', output=DST.relative_to(ROOT).as_posix(), output_sha256=sha(DST),
                   source_sha256={p.relative_to(ROOT).as_posix(): sha(p) for p in sources},
                   expected_pages=9, software_summary_only=True, no_training_or_hardware_changes=True)
    dump(QA / 'authoring_receipt.json', receipt)
    print(json.dumps(receipt, ensure_ascii=True, indent=2))


if __name__ == '__main__':
    main()
