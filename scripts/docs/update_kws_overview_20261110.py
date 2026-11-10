"""Update the reader-edited R2 in place in memory; preserve the original file."""
from pathlib import Path
import hashlib
import json
from docx import Document
from docx.text.paragraph import Paragraph
from docx.table import Table
from docx.shared import Pt, RGBColor

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / 'docs/overview/KWS_NPU架构与SoC调试进度_20261103_R2.docx'
DST = ROOT / 'docs/overview/KWS_NPU架构与SoC调试进度_20261110_R3.docx'
QA = ROOT / 'build/kws_overview_r3_20261110'
QA.mkdir(parents=True, exist_ok=True)
before = hashlib.sha256(SRC.read_bytes()).hexdigest()
doc = Document(SRC)
body = list(doc.element.body)
assert len(body) == 108, 'Review source structure before updating this revision'
def replace(i, text):
    Paragraph(body[i], doc._body).text = text

updates = {
2: '本文从音频进入芯片开始，依次解释因果计算、模型与存储变化、CPU 控制以及仿真证明了什么。本文保留原 R2 的算法与容量分析，更新截至 2026年11月10日的进展。产品仍为 V3；功能源码基线 e6ebbee，完整验收回执 79770cf，验证标签 kws-fullsoc-irq-r1-verified-20261110。Linux 仿真工程为权威实现。',
3: '目前真实 CPU 已通过裸机 C 固件装载模型、启动监听，并在结果中断到来后读取和核对连续分类分数；无工作时执行 WFI。完整 SoC 已通过真实 3 秒音频、全部历史 warmup、慢消费、环满后两次重启、总线等待与主动停止。数字功能闭环已建立，板级启动与物理功耗仍待验证。',
5: '图 1  按职责划分的数据与控制结构；箭头不均为 AXI。结果发布后新增的通知路径为：NPU IRQ → SoC 共享 IRQ16 → CPU；具体运行与睡眠流程见第 5 节续页。',
60: 'CPU 装载并发布模型后取得 generation，监听期间锁定该代次。默认由 SoC 向 I2S 设备提供 BCLK/WS；CPU 配置引脚、开启时钟并等待确认与资源就绪，再 AUTHORIZE、OFFER，由 NPU 会话控制器 CLAIM。外部供钟是可选模式，失钟按报错隔离处理，恢复供钟或系统复位后恢复，不承诺无损续接。',
63: '每条结果记录为 32 B，含任务序号、模型代次、窗口位置、标志和 12 个 logits。NPU 先写记录、再发布 producer，两个 AXI B 响应均成功后才置位结果中断。CPU 被通知后排空已发布记录，再推进 consumer。16 槽 ring 加描述符和控制块占 704 B L2；满环终止，不覆盖未读结果。',
65: 'STOP 是请求，不是立即断电。NPU 停止接收、收尾在途工作并排空总线事务，写出终态、释放资源、报告 mailbox 完成。CPU 还需消费剩余记录并 ACK；在途数据可能再产生若干条结果。环满错误 0x104 后可重启，但会清除流式历史、重新 warmup；已发布结果可读，未发布数据不保证保留，因此不是无损续接。',
77: '当前验收覆盖分数生成、写回、中断和 CPU 消费；产品唤醒词、阈值及去抖策略按用户决定暂未确定。结果 IRQ 唤醒 CPU，是让它处理数据，并不表示识别到关键词；mailbox 终态表示会话结束，也不是关键词事件。连续音频误唤醒与漏检率、startup 阶段是否允许触发仍需另行定义与验收。',
80: '进展已经从子系统联调跨到真实 CPU 驱动的完整 SoC。上版报告中的两步计划——延长到完整 warmup 并加入恢复测试，以及真实 WAV 和裸机 C——均已有通过证据。本轮进一步把 C 固件的默认结果消费方式由轮询改成中断通知，并观察到 CPU 进入睡眠。',
82: 'Windows XSim 2021.1 的 fpnew 展开问题没有被宣称修复；Linux Questa 2021.4_2 已能编译、展开并运行包含真实 CPU/FPU 的完整 SoC。大型作业经 LSF 提交。输入经 I2S pad 进入，FE、NPU、DMA 和资源管理都参与运行，Macro 仍为数字行为模型。',
83: '启用共享 IRQ16 后，原轮询流程未显露的 Debug 指令预取访问故障引起中断反复进入。修复只开放 0x1a110304 与 ROM 尾部 [0x1a110898,0x1a1108a0) 的必要只读预取范围，保留相邻地址和来源保护。运行中 IRQ 服务写也单独放行；其余配置仍受保护，没有靠屏蔽故障获得通过。',
84: '最终完整 SoC 验收结果',
85: '以下均由真实 CPU 运行 C 固件，逐条检查全部 12 个 logits 以及序号、代次、frame、warmup 与保留字段。真实 WAV 来自已有 GSC v0.01；48k 用例串接 down/go/yes。结果来自最终相同 DUT 哈希，未用历史日志替代新 RTL 验收。',
88: '所有用例均检查终态、DMA 排空、资源释放与 ACK。另有单元测试覆盖 IRQ 屏蔽、W1C 同拍置位优先、写失败不通知及 33 项访问权限。64245 的 60 条结果由 48 次结果 IRQ 通知消费，说明通知可以合并。上述耗时为仿真进程墙钟时间，不含排队，也不是硬件处理时延。',
91: '当前架构仍为 ABI2 数值接口、STR1 1.1 持续监听、VB31 模型与 N32M4 Macro 配置。schema 修订 5 增加结果 IRQ 定义，不代表模型 ABI 换代。中断迭代没有改变模型、调度、32 B 记录或 RAM 容量；第 2～4 节的模型收益仍来自此前 V3 迁移。',
92: '数字功能完成到什么程度',
93: '真实 48k PCM 已得到 199 条正确结果，其中 83 条越过全部历史 warmup。非法描述符恢复、AXI 等待、慢消费、满环后两次重启、STOP 和轮询兼容均已通过。最长单会话仍只有 3 秒，不等于小时级耐久或任意错误注入覆盖，也没有重新验收识别准确率及误唤醒率。',
94: 'CPU 确实执行 RV32IMC/ILP32 的裸机 C，确实出现 core_sleep；但固件通过仿真 fastboot 预装，不是板级 Flash 启动。真实 48k 用例统计 36,720,446 个睡眠周期，这证明休眠路径工作，不足以给出整芯片节能百分比。外部时钟旁路仿真也不覆盖实体 FLL 锁定过程。',
95: '另有 11月8日、IRQ 修改前的完整 SoC OOC 综合试验：临时替换 SRAM 写法后得到 157,081 LUT、102,269 FF、1,084 latch、110.5 个 BRAM36 等效容量和 107 DSP，L2 使用 80 个 RAMB36。它不是当前 IRQ 源码的重综合结论；替代 RAM 尚未完成整机功能回归，且没有布局布线和时序签核。',
96: '后续应推进的目标',
97: '首先扩展到更长连续音频与更丰富的中断、背压、异常组合，验证最坏 CPU 服务延迟。16 槽 ring 在约 100 条/秒下，从空环起只有约 160 ms 缓冲余量，已有积压时更短；这决定了 CPU 可以睡多久，而不是允许无限期不消费。',
98: '其次在平台确定后落实 Flash/ROM 引导、BSP、中断驱动与实体 Macro；处理 FPGA pad 和 SRAM 映射，再以当前源码完成综合、布局布线、时钟及 CDC 检查。原仿真 SRAM与临时 BRAM 写法必须先做功能等价与整机回归，不能直接视为可替换。',
99: '最后用实际时钟、电压和工作负载评估功耗。模型少做计算与 CPU 少忙等是两种收益来源，均需实测才能定量。关键词触发策略待产品目标确定后单独推进，不影响已完成的逐帧流式验收。',
101: '架构：docs/architecture/kws_v3_str1_architecture.md；中断契约：同目录 kws_stream_result_irq_r1.md。',
102: '当前证据：docs/versioning/versions/kws-fullsoc-irq-r1-20261109.md；前序长流/C：kws-fullsoc-longflow-r1-20261108.md。',
103: '模型历史指标：docs/versioning/versions/kws-v3-20261028.md；综合试验：kws-fullsoc-bram-probe-r1-20261108.md。',
104: 'RAM 对照：docs/versioning/evidence/kws-v3-overview-doc-r2-20261103/ram_comparison.json；未把逻辑容量等同物理面积。',
105: '实现入口：rtl/kws/soc/abi2_kws_axi_top.sv；固件：sw/fullsoc/acceptance.c；重跑：scripts/fullsoc/README.md。',
106: '通过与失败运行均保留于 releases/kws-fullsoc-irq-r1-20261109/；2211 项证据已校验。完整回执标签见本文首页。',
}
for i, text in updates.items(): replace(i, text)
Paragraph(body[9], doc._body).style = doc.styles['Heading 1']
for i in range(101,107):
    p=Paragraph(body[i],doc._body)
    p.paragraph_format.space_after=Pt(4)
    p.paragraph_format.line_spacing=1.05
    for r in p.runs:r.font.size=Pt(9)

t = Table(body[86], doc._body)
for row in list(t.rows)[1:]: t._tbl.remove(row._tr)
heads = ['用例 / 作业', '已核对结果与运行现象']
assert len(t.columns) == 2
for c,s in zip(t.rows[0].cells,heads): c.text=s
for a,b in [
 ('20k＋拒绝恢复 / 64213','24 条；327 周期 AXI 等待；24 次结果 IRQ；约 11分39秒'),
 ('真实 48k / 64244','199 条，含 83 条完整历史；199 次结果 IRQ；约 25分56秒'),
 ('环满＋两次重启 / 64245','24＋18＋18 条；积压 16/8/8；48 次结果 IRQ；约 30分23秒'),
 ('轮询兼容 / 64246','20k / 24 条；显式轮询模式仍通过；约 23分53秒')]:
    for c,s in zip(t.add_row().cells,[a,b]): c.text=s
for row in t.rows:
    for c in row.cells:
        for p in c.paragraphs:
            p.paragraph_format.space_after=Pt(4)
            p.paragraph_format.space_before=Pt(4)
            for r in p.runs:r.font.size=Pt(10)

# Insert one readable continuation page before the existing section 6.
anchor = body[67]
def insert(text, style=None):
    p=doc.add_paragraph(text,style)
    anchor.addprevious(p._p)
    return p
insert('5（续）CPU 如何启动、等待和醒来','Heading 1')
insert('先区分仿真装载与 CPU 执行','Heading 2')
insert('GCC 将启动汇编和 C 编译为 RV32IMC/ILP32 固件，入口为 0x1c008000。测试台通过 JTAG 暂停 CPU、设置启动地址，并经 debug TCDM 握手预装 L2 中的代码、模型表和参考结果；并非每个字节都串行通过 JTAG。随后 JTAG 恢复 CPU，启动代码设置栈并调用 main。')
insert('此后装载 NPU 模型、配置 I2S 与资源、提交任务、取回分数、核对结果和 ACK 都是真实 CPU 发出的事务。测试台负责串行音频刺激与外围检查。比较参考 logits 属于验收程序，产品程序会在这里执行实际应用策略。')
insert('运行时由结果发布驱动通知','Heading 2')
insert('I2S → FE → 因果网络 → 写 L2 记录 → 发布 producer → 结果 IRQ\nCPU 醒来 → 短 ISR 确认来源 → 前台排空 ring → 更新 consumer → 再等待')
insert('NPU 的 IRQ_ENABLE / IRQ_STATUS 位于基址 0x10000000 的偏移 0x010 / 0x014，bit1 表示流式结果；经现有共享 IRQ16 到 CPU，不增加引脚。pending 在屏蔽期间保留，写 1 清除，同拍新事件优先置位。ISR 确认 NPU、mailbox 或共享故障来源并清除相应请求，不代替消费记录或会话 ACK。')
insert('WFI 是什么，怎样进入','Heading 2')
insert('WFI 是 Wait For Interrupt，即“等待中断”，是一条 RISC-V 指令。固件先安装 mtvec 中断入口，打开 NPU 结果通知、SoC IRQ16 和 CPU 局部中断使能。前台没有工作时执行 wfi；当前内核在条件满足时门控 CPU 时钟，I2S、FE 和 NPU 继续运行。它不是整颗 SoC 断电。')
insert('为避免刚检查完空环就来了结果的竞态，await_work 先关闭全局中断派发，但保留局部使能，再用内存屏障重新检查 producer 和 mailbox。确认没有工作才执行 wfi，然后恢复全局派发。当前 CV32E40P 的已使能局部中断可在全局 MIE=0 时唤醒 WFI；恢复 MIE 后再进入 ISR，处理结束以 mret 返回。')
insert('中断次数不必等于结果条数。CPU 每次醒来应排空所有已发布记录；多个发布可以合并成一次通知。显式 --polling 保留轮询回归，默认 C 路径使用中断和 WFI。调试/单步等条件下 WFI 可能不睡眠，本轮完整 SoC 已实际观察到 core_sleep。')
p=doc.add_paragraph();p.add_run().add_break(__import__('docx').enum.text.WD_BREAK.PAGE);anchor.addprevious(p._p)

for sec in doc.sections:
    sec.header.paragraphs[0].text='KWS V3 设计说明  |  2026年11月10日  |  修订版 R3'
for name in ['Title','Heading 1','Heading 2']:
    doc.styles[name].font.color.rgb=RGBColor(0,0,0)
doc.core_properties.subject='持续监听架构、模型与存储收益、裸机 C 中断/WFI 和完整 SoC 验收'
doc.save(DST)
assert hashlib.sha256(SRC.read_bytes()).hexdigest()==before
(QA/'document_provenance.json').write_text(json.dumps({
 'source':str(SRC),'source_sha256':before,'output':str(DST),
 'output_sha256':hashlib.sha256(DST.read_bytes()).hexdigest(),
 'rtl_baseline':'e6ebbee','verified_receipt':'79770cf',
 'preserved_algorithm_sections':'2-4; tables and text unchanged',
},ensure_ascii=False,indent=2),encoding='utf-8')
print(DST)
