"""Readable architecture narrative; build with the bundled documents runtime."""
from pathlib import Path
from docx import Document
from docx.shared import Inches, Pt, RGBColor
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'docs/overview'
QA = ROOT / 'build/kws_overview_20261103'
OUT.mkdir(parents=True, exist_ok=True)
QA.mkdir(parents=True, exist_ok=True)

# A diagram of the logical ownership boundary, not an AXI wiring diagram.
im = Image.new('RGB', (1600, 640), 'white')
dr = ImageDraw.Draw(im)
font = 'C:/Windows/Fonts/msyh.ttc'
def label(x, y, s, size=29, color='#172535'):
    dr.text((x, y), s, font=ImageFont.truetype(font, size), fill=color, anchor='mm')
def box(x, y, w, h, s):
    dr.rounded_rectangle((x,y,x+w,y+h), 12, fill='#edf2f5', outline='#778996', width=2)
    lines=s.split('\n')
    for i,l in enumerate(lines): label(x+w/2,y+h/2+(i-(len(lines)-1)/2)*41,l)
def arrow(x,y,xx,yy):
    dr.line((x,y,xx,yy),fill='#425c70',width=4)
    if yy==y: dr.polygon([(xx,yy),(xx-13,yy-8),(xx-13,yy+8)],fill='#425c70')
    else: dr.polygon([(xx,yy),(xx-8,yy-13),(xx+8,yy-13)],fill='#425c70')
dr.rounded_rectangle((355,215,1235,565),16,outline='#425c70',width=3)
label(795,250,'NPU wrapper 内部',30)
box(40,340,235,120,'SoC I2S 接收器\n串行音频 → PCM')
box(395,340,210,120,'FE 音频前端\nPCM → 特征')
box(675,340,230,120,'流式计算核心\n历史状态 + 计算')
box(975,340,220,120,'结果写回\nDMA → L2')
box(1305,340,255,120,'SoC L2 ring\n供 CPU 消费')
for a,b in [(275,395),(605,675),(905,975),(1195,1305)]:arrow(a,400,b,400)
box(500,30,590,110,'CPU 配置模型并管理监听会话\nmailbox 提交任务   资源管理器协调 I2S')
arrow(795,140,795,215)
label(800,525,'固定系数与模型存储      因果历史 RAM      握手与启停控制',27)
label(800,610,'数据持续流动；CPU 不需要为每一帧重新提交一次推理任务。',28)
im.save(QA/'architecture.png')

doc=Document()
# The bundled default template can carry a blue Title paragraph border.
for element in [doc.styles.element, doc.element]:
    for border in list(element.iter(qn('w:pBdr'))):
        border.getparent().remove(border)
sec=doc.sections[0]
sec.page_width=Inches(8.5);sec.page_height=Inches(11)
sec.top_margin=Inches(.65);sec.bottom_margin=Inches(.65)
sec.left_margin=Inches(.78);sec.right_margin=Inches(.78)
sec.header_distance=Inches(.27);sec.footer_distance=Inches(.3)
for name in ['Normal','Title','Subtitle','Heading 1','Heading 2','Caption']:
    st=doc.styles[name]
    st.font.name='Calibri';st.font.color.rgb=RGBColor(0,0,0)
    st.element.get_or_add_rPr().rFonts.set(qn('w:eastAsia'),'Microsoft YaHei')
normal=doc.styles['Normal'];normal.font.size=Pt(11)
normal.paragraph_format.line_spacing=1.22
normal.paragraph_format.space_after=Pt(8)
for name,size in [('Title',25),('Heading 1',19),('Heading 2',12)]:
    st=doc.styles[name];st.font.size=Pt(size)
    st.paragraph_format.space_before=Pt(10);st.paragraph_format.space_after=Pt(10)
doc.styles['Caption'].font.size=Pt(9)
hp=sec.header.paragraphs[0];hp.text='KWS V3 设计说明  |  2026年11月3日';hp.style='Caption'
fp=sec.footer.paragraphs[0];fp.alignment=2
r=fp.add_run();fld=OxmlElement('w:fldSimple');fld.set(qn('w:instr'),'PAGE');r._r.addnext(fld)
doc.core_properties.title='KWS NPU 组织架构与 SoC 调试进度'
doc.core_properties.subject='从持续音频输入到 CPU 消费结果的实现与验证边界'
doc.core_properties.author='KWS 项目'
def p(text,style=None):return doc.add_paragraph(text,style)
def h(text):doc.add_heading(text,2)
def page(title):doc.add_page_break();doc.add_heading(title,1)
def table(head,rows,widths):
    t=doc.add_table(rows=1,cols=len(head));t.autofit=False
    for i,w in enumerate(widths):t.columns[i].width=Inches(w)
    for i,s in enumerate(head):t.rows[0].cells[i].text=s
    repeat=OxmlElement('w:tblHeader');t.rows[0]._tr.get_or_add_trPr().append(repeat)
    for row in rows:
        for c,s in zip(t.add_row().cells,row):c.text=s
    for n,row in enumerate(t.rows):
        pr=row._tr.get_or_add_trPr();pr.append(OxmlElement('w:cantSplit'))
        for c in row.cells:
            for pp in c.paragraphs:
                pp.paragraph_format.space_after=Pt(5);pp.paragraph_format.space_before=Pt(5)
                for rr in pp.runs:rr.font.size=Pt(10.5)
            if n==0:
                sh=OxmlElement('w:shd');sh.set(qn('w:fill'),'E8EEF2');c._tc.get_or_add_tcPr().append(sh)
                for rr in c.paragraphs[0].runs:rr.bold=True
    p('')

doc.add_heading('KWS NPU 组织架构与 SoC 调试进度',0)
p('从持续监听到分类结果的完整阅读路径', 'Subtitle')
p('本文面向需要理解当前设计、但不准备立即阅读 RTL 的同事。阅读顺序从一段音频进入芯片开始，依次解释流式计算、硬件分工、CPU 控制方式，以及目前仿真究竟证明了什么。设计基线为 V3，最新功能修复提交为 8b3ae5a；进度截至 2026年11月3日。')
p('目前的 NPU 已实现持续接收音频、逐帧更新因果网络状态、连续写出分类结果的数字链路。最新完整 SoC 仿真中，真实 CPU 已完成模型装载、启动监听、读取并核对多条结果以及停止后的资源回收。接下来的工作主要是扩大整芯片验收范围，并把这条链路落实到真实平台。')
doc.add_picture(str(QA/'architecture.png'),width=Inches(6.92))
p('图 1  按职责划分的系统结构。I2S 接收器属于 SoC，FE 与计算核心处于同一个 NPU wrapper 内；图中箭头表示数据或控制关系，不表示每个连接都是 AXI。','Caption')
h('先理解系统中三种不同的职责')
p('I2S 接收器负责把麦克风的串行位流还原成 PCM 样本。NPU 内的音频前端和计算核心把这些样本变成分类分数。CPU 负责建立监听会话、提供模型和缓冲区、消费结果以及发起停止。监听开始以后，音频不必先由 CPU 收齐成一整段文件，再逐段提交。')
p('下文所说的“结果”是 12 个类别的有符号 INT8 分数，即 logits。上层若要产生一次唤醒事件，还需要选择阈值、去抖或连续命中策略；每输出一组分数，并不等于已经触发一次唤醒。')

page('1 从音频流理解因果计算')
p('过去按整段音频工作的设计，把一段输入看作一次独立任务：准备完整输入，运行网络，再取回结果。持续监听把任务的边界拉长了。同一个会话可以不断收到新样本，并周期性回答“最近这段声音更像哪个类别”。')
h('每次只推进新到达的一帧')
p('当前前端使用固定 Hamming 窗和 FFT、Mel 等处理，把 16 kHz PCM 转成每帧 40 维的量化特征。帧步长为 160 个样本，因此每 10 ms 推进一帧。FE 是 NPU wrapper 内部的硬件模块，并不是需要 CPU 逐帧调用的另一台 AXI 外设。')
p('计算核心收到新特征后，依据配套调度 ROM 执行这一帧所需的算子。已经计算过、后续仍会用到的历史中间结果保存在状态 RAM 中。新一帧读取必要历史、产生新状态，并让最旧的数据退出有效窗口。这样，连续窗口之间可以复用历史计算，不必每隔 10 ms 都从头重算整段音频。')
h('因果性与启动等待是两回事')
p('网络的时间卷积只使用当前和过去的特征，不等待未来特征，这就是此处“因果模型”的含义。但前端形成一个特征帧仍需要收齐相应采样窗；网络因果并不意味着从麦克风到输出完全没有前视或等待。')
p('帧编号从 0 开始。当前第一组输出对应 n=100，之后通常每帧输出一组。第一组输出仍带有 startup 标志，因为完整历史尚未积累齐全。116 帧卷积历史与 101 帧池化窗口最早到 n=216 才同时齐全。因而“开始产生结果”和“进入完整历史上下文状态”是两个不同时间点。')
h('结果频率由音频节奏决定')
p('稳定工作时，16 kHz 与 160 样本帧步长对应约每秒 100 组 logits。NPU 必须在这一节奏下及时处理输入；缓冲只能吸收有限的短时等待，不能解决长期处理不过来的问题。当前实现没有加入 VAD、静音跳帧或按声音内容跳过计算，安静时也会按同样节奏推进。')
p('历史 25 MHz 子系统测试测得：从首个 PCM 握手到首组内部 logits 握手约 1.0194 s，后续间隔约 10 ms。该时间不含 CPU 装载模型及启动会话，也不等同于 CPU 读到 L2 结果的时刻。最新完整 SoC 用的是另一套仿真时钟配置，不能直接混用两组时间。')

page('2 计算核心与存储如何配合')
p('当前生产版本采用 VB31 模型及 VP31 调度，主要通道配置为 8、8、16、16，使用 BN（批归一化）和 ReLU 激活。部署时将可折叠的 BN 效果纳入整数参数，并沿用 ABI2 的 W8A8 约定，即权重和激活均以 8-bit 表示。模型变小以后，调度循环和有效访存随真实通道数减少；硬件仍使用原有的计算组织方式。')
h('两类执行单元共同完成网络')
p('适合映射到存内计算阵列的密集卷积由 CIM 路径执行。控制器准备权重和输入，向 Macro 发出编程、计算请求，并接收累加结果。当前 N32/M4 配置支持最多 K=32 的归约长度，每次产生 4 路输出；K 是一个输出参与归约的输入项数，并不总等于模型的通道数。')
p('深度卷积、池化、残差以及量化后处理由配套数字计算路径完成。两条路径通过共享执行结构与状态存储衔接，按调度顺序复用资源。舍入、饱和及残差尺度对齐也属于实现的一部分：数学表达式相近，不足以保证整数 logits 逐位相同。')
h('模型有效数据与硬件预留容量要分别看')
p('新模型有效权重为 5,536 B，880 条 128-bit 参数记录占 14,080 B，当前模型不使用 LUT。参数记录还包含执行量化所需的信息及对齐记录，不能仅用训练参数数量推导部署存储。硬件保留了较大的通用存储容器，因此以下容量也不等于模型文件大小。')
table(['NPU 内部逻辑 RAM','容量'],[
('权重容器、参数容器与保留的 LUT 存储','44,032 B'),
('因果历史与中间状态','9,676 B'),
('FE 的 PCM、FFT 与 Mel 存储','6,464 B'),
('I2S FIFO 与结果 FIFO','5,184 B'),
('DW 与 CIM 缓存','944 B'),
('合计','66,300 B')],[5.2,1.72])
p('这是 RTL 声明的 RAM 容量，不含外部 CIM 阵列、SoC L2、CPU/cache、ROM 或物理 SRAM 的填充与 ECC。相对 V2 的 140,252 B，减少约 52.7%，主要也包含删除有限任务通路的收益，不能全部归因于模型缩小。')
p('新模型每稳态帧约 21,840 次卷积 MAC；N32/M4 下对应 1,072 次编程和 271 次 compute。已有对照显示有效访问和执行占用减少，但尚没有实体 Macro 能耗模型，不能据此给出 mW 或节电百分比。')

page('3 CPU 如何管理一次持续监听')
p('CPU 不直接调度每个卷积算子。它先建立一个有效、可控的监听会话，再通过共享内存消费结果。为理解这件事，可以把对外连接分成下面几类。')
table(['连接','在系统中的职责'],[
('CPU 到 NPU 的 32-bit AXI-Lite 从接口','读身份和状态，装载模型并发布新的模型代次'),
('NPU 到 SoC 的 64-bit AXI 主接口','DMA 访问共享 L2，读描述符和控制块，写结果'),
('会话控制与 SoC 管理接口','经 adapter 对接 mailbox、资源管理器及停止等旁带信号'),
('I2S 流接口与 Macro 功能引脚','分别输入音频槽数据、连接计算阵列；不是 CPU 的普通寄存器访问')],[2.7,4.22])
h('准备模型和音频资源')
p('CPU 装载并发布模型后取得 generation，即模型代次。任务启动后锁定该代次，防止处理中途换模型。CPU 还要配置引脚复用，开启 I2S 时钟并等到时钟确认与资源就绪。随后通过资源管理器 AUTHORIZE 和 OFFER；NPU 的会话控制器再 CLAIM，取得本次监听的使用权。')
h('提交会话并持续消费结果')
p('CPU 在 L2 中准备 128 B 描述符、64 B 控制块和一个结果 ring。描述符说明模型、格式、缓冲区及停止条件；控制块交换生产位置、消费位置、停止请求和终态。mailbox 接收一次 STR1 任务，管理整个会话的接收与完成，而非每一组 logits。sample_limit=0 表示持续运行直到停止或错误。')
p('每条结果记录为 32 B，包含任务序号、模型代次、窗口位置、标志和 12 个 logits。NPU 必须先完成结果写回，再发布 producer；CPU 确认数据可见后读取，读完才推进 consumer。一个 16 槽 ring 加上描述符和控制块占 704 B L2，无需为整段 PCM 另建输入缓冲。CPU 若长期不消费，ring 满会按协议终止，不会覆盖尚未读取的结果。')
h('停止需要等待在途工作收尾')
p('STOP 是请求，不是立即断电。NPU 停止接收并处理在途工作、排空已经发出的总线事务，写出最终状态，再释放资源并报告 mailbox 完成。CPU 消费剩余记录、检查终态后 ACK。停止可能多返回一条已在途的结果；不完整尾帧不会补零成一次有限音频推理。')

page('4 SoC 调试怎样走到目前这一步')
p('此前已经通过的 48,000 PCM 测试包含真实 I2S、FE、NPU、mailbox 和资源管理等模块，但 CPU 主机事务及部分存储仍由测试台提供。它证明了子系统能连续工作，却不能证明真实 CPU 已经能启动并驱动整颗 SoC。最新调试补上的正是这一层。')
h('先让完整芯片能够展开和启动')
p('Windows XSim 2021.1 曾在原 fpnew 浮点库展开失败。Linux 上改用 Questa 2021.4_2 后，保留 FPU/fpnew 的完整 80 组仿真清单可以编译、展开。这是换用工具后绕开兼容障碍，并非已经修复原 XSim 的问题。')
p('CPU 启动又暴露出访问保护问题：指令 guard 允许普通 RAM 和启动 ROM，却拒绝调试流程需要执行的 Debug ROM 与抽象命令区。正式修复只对 CPU 指令口放行精确的只读取指窗口；不是开放整个外设区域。uDMA 中另有一个隐式信号声明顺序问题，已通过显式声明修复。')
h('再让 CPU 真正启动音频链路')
p('全 SoC 复位后 I2S 时钟关闭，资源状态无法完成同步；CPU 如果直接申请 I2S，会被资源管理器拒绝。修正固件初始化顺序、先开钟并等待确认以后，申请和启动均能完成。调试还纠正了测试台的分频字段与初始 WS 状态处理，使音频确实经顶层串行引脚进入接收器。')
p('服务器登录节点 admin 的 LSF 计算槽数为 0。仿真改为通过 bsub 提交到 asicskl33，两个作业正常结束，未再出现 SIGKILL。此前终止与运行方式有关的解释很合理，但缺少系统终止日志，不能确证是哪项策略或资源限制触发。')
table(['完整 CPU 与 SoC 用例','实际结果'],[
('到样本上限后正常结束','20,000 PCM，24 条结果，16 槽 ring 回绕通过'),
('持续监听后 CPU 发出 STOP','第 8 条后请求停止；最终 17,545 PCM、9 条结果')],[2.7,4.22])
p('两项都由真实 CPU 装载模型、提交任务、比较每条记录的全部 logits 并完成 ACK。DMA 排空、资源释放和最终计数检查通过，均为 0 errors、288 warnings。输入仍是合成 PCM，Macro 仍是行为模型；这些边界需要与“完整 SoC”同时理解。')

page('5 已完成的范围与下一步方向')
p('目前可以确认：这套设计已从单独的流式计算核心，推进到真实 CPU 驱动的完整 SoC 多帧数字功能闭环。默认产品只保留 STR1 持续监听通路；旧 finite 实现留作历史回归。最新测试同时证明了正常结束和主动 STOP 能收尾，不能再把当前进度描述为“尚未接入 SoC”。')
h('还有哪些结论不能提前下')
p('完整芯片的两项新用例仍处于 startup 标志置位的历史积累阶段。覆盖 n≥216 的 48k 长流结果来自先前的子系统测试；它不能替代完整 CPU/SoC 的同等长流证据。新测试也没有重新测量语音识别准确率或连续监听的误唤醒、漏检率。')
p('当前使用 JTAG fastboot 预装固件和只读数据，再让真实 CPU 执行控制流程；尚非板级 Flash 引导。验收固件是可审计的 RV32I 指令程序，不能据此宣称通用 C 驱动、目标工具链和 BSP 全部验收完成。仿真采用外部 12.288 MHz 时钟旁路，未使用的行为 FLL 处于 retention，不覆盖 FLL 锁定过程。')
p('实体 Macro、真实麦克风电气接口、平台时钟、CDC、布局布线与功耗仍待进一步确认。288 条 warning 也需要按类型审查；0 errors 只说明当前用例没有触发错误检查，并不等于物理设计已签核。')
h('建议顺着现有链路继续推进')
p('第一步，把完整 CPU/SoC 用例延长到越过全部历史 warmup，再加入多会话、总线等待、CPU 消费变慢和异常恢复。重点验证长时间运行及重启时，结果是否连续、旧状态是否清除、资源是否始终能交还。')
p('第二步，将真实 WAV 通过同一串行输入路径送入整芯片，并把当前验收程序移植为目标工具链下的 C 固件。前者检查真实输入及触发策略，后者验证正常软件启动和驱动接口，两者回答不同问题。')
p('第三步，在平台信息确定后接入实体 Macro 和真实时钟、麦克风配置，完成时序、CDC 与功耗评估。工作量减少带来的低功耗潜力，需要在这一步转化为有条件、有测量依据的结果。')
h('需要深入时从这些文件继续阅读')
for text in [
    '架构与接口：docs/architecture/kws_v3_str1_architecture.md',
    '最新完整 SoC 证据：docs/versioning/versions/kws-v3-fullsoc-cpu-r1-20261102.md',
    '历史长流与模型指标：docs/versioning/versions/kws-v3-20261028.md',
    '源码：rtl/kws/soc/abi2_kws_axi_top.sv 与 rtl/kws/stream/kws_npu_stream_top.sv',
    '重跑入口：scripts/fullsoc/README.md；完整证据归档位于 releases/kws-v3-fullsoc-cpu-r1-20261102/',
]:
    pp=p(text);pp.paragraph_format.space_after=Pt(3)
    for rr in pp.runs:rr.font.size=Pt(9)

target=OUT/'KWS_NPU架构与SoC调试进度_20261103.docx'
doc.save(target)
print(target)
