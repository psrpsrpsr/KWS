"""Readable architecture narrative; build with the bundled documents runtime."""
from pathlib import Path
from docx import Document
from docx.shared import Inches, Pt, RGBColor
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'docs/overview'
QA = ROOT / 'build/kws_overview_r2_20261103'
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
hp=sec.header.paragraphs[0];hp.text='KWS V3 设计说明  |  2026年11月3日  |  修订版 R2';hp.style='Caption'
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
        for ci,c in enumerate(row.cells):
            c.width=Inches(widths[ci])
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
p('下文所说的“结果”是 12 个类别的有符号 INT8 分数，即 logits。分数表达当前窗口更像哪个类别；应用还需要把连续分数归并成一次唤醒事件，避免短暂误判或同一句话重复触发。第 6 节用具体例子解释这一层判定。')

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

page('2 算法如何演进以及模型为什么更省')
p('这次变化经历了不同阶段。早期非因果网络保留 SSN 和 SiLU，并需要未来特征；V2 的 CAF1 已改为因果网络，但硬件同时保留有限任务与流式路径。V3 再换成更小的 VB31 模型，默认仅支持 STR1 流式任务，并将 Macro 从 N64/M8 改为 N32/M4。因此，不能把所有收益都归到“变成因果模型”或“减少通道数”上。')
h('通道减少与激活简化各自减少什么')
p('主干通道从 8/12/16/20 减为 8/8/16/16。卷积的权重和运算量通常随输入、输出通道及卷积核大小变化，因此缩小部分通道会减少权重、乘加和中间状态。但首层、分类头与部分层没有同比缩小，整个网络的收益不能直接套用某一层的通道下降比例。')
p('旧模型含 SSN 分组归一化及 SiLU 查表激活；新模型采用可折叠 BN（批归一化）与 ReLU。部署时 BN 效果合入整数参数，不再使用旧 SSN 的五组参数组织；ReLU 也不需要 SiLU 查表。二者共同减少参数有效量和访存，而不只是将一次复杂函数运算换成简单函数。')
table(['同一部署口径','CAF1','VB31','减少'],[
('有效 INT8 权重','6,804 B','5,536 B','18.64%'),
('128-bit 参数记录','1,700 条','880 条','48.24%'),
('有效参数字节','27,200 B','14,080 B','48.24%'),
('激活 LUT 数据','3,072 B','0 B','100%'),
('以上有效数据合计','37,076 B','19,616 B','47.09%'),
('稳态卷积 MAC 每帧','24,956','21,840','12.49%')],[2.65,1.45,1.45,1.37])
p('有效数据合计不含 ROM、镜像填充、头信息或运行状态；参数记录还包括量化执行信息与对齐记录，不能等同于训练参数数量。MAC 也不含 FE、后处理、控制与总线等待。100 帧/s 下卷积工作量相应从约 2.496 降到 2.184 MMAC/s。')
h('保留计算架构意味着复用执行单元')
p('CIM 路径执行适合阵列的密集卷积，数字路径完成深度卷积、池化、残差和量化后处理。新模型仍使用这套结构和 69 个调度步骤，只是每步处理的数据变少、选用的后处理更简单。权重和激活仍采用 W8A8，舍入、饱和和残差尺度仍按 ABI2 执行；模型更换并不要求重建整个 NPU。')

page('3 实际减少的 RAM 主要来自哪里')
p('只有有效数据变少，还不足以让已声明的硬件 RAM 自动变小。为区分“模型占用下降”和“硬件容量已删除”，下表按 V2 冻结源码与当前 V3 的同一 RAM 账本逐项复核。容量单位均为字节。')
table(['RTL 中的存储组','V2','V3','减少'],[
('有限任务 A/B 激活缓冲','65,536','0','65,536'),
('有限任务 F1 缓冲','4,096','0','4,096'),
('有限任务 descriptor 双 bank','3,072','0','3,072'),
('流式历史与中间状态','10,540','9,676','864'),
('CIM 编程缓存','512','128','384'),
('权重 参数 LUT 容器','44,032','44,032','0'),
('DW 缓存 FE 与 FIFO','12,464','12,464','0'),
('总计','140,252','66,300','73,952')],[3.15,1.25,1.25,1.27])
h('只保留流式通路带来最大的容量下降')
p('删除三组有限任务存储共节省 72,704 B，占本次总节省的约 98.31%。V2 原来同时保留整窗激活空间和流式历史，V3 不再为旧任务准备这套大缓冲。旧 finite 请求会被明确拒绝；源码仍可用于历史回归，但不再实例化到当前产品中。')
p('其余变化来自新模型的历史与工作区布局缩小 864 B，以及 N32/M4 编程缓存缩小 384 B。总体 RAM 从约 136.97 KiB 降为 64.75 KiB，减少 52.73%。这是 NPU 及 FE 的逻辑 RAM，不包含外部 Macro 阵列、SoC L2/CPU、ROM、普通寄存器及物理 SRAM 的填充或 ECC。')
h('仍然保留的容量代表后续优化空间')
p('当前权重容器仍为 8,192 B，参数容器仍为 32,768 B，LUT backing 仍为 3,072 B，合计 44,032 B。VB31 的有效模型数据只需 19,616 B，算术差额为 24,416 B；这是容量预算的进一步缩减空间，并非已经实现的硬件节省。')
p('若后续固定只支持 VB31，可评估按实际 bank 布局缩小权重和参数深度，以及裁掉 LUT 存储。需要同步调整装载边界、覆盖检查及兼容配置，再做验收；实际 SRAM/BRAM 颗粒度也会影响最终面积收益。当前没有据此缩小 FE、I2S FIFO 或结果 FIFO。')

page('4 运行时计算与访存减少了多少')
p('模型分析说明工作量有下降潜力；真实 RTL 事务统计则能确认硬件确实利用了这份变化。下面固定相同 N32/M4 硬件、相同 360 帧输入和 seed，只更换 CAF1 与 VB31 模型，避免把模型收益和阵列宽度变化混在一起。')
table(['RTL 实际统计','CAF1','VB31','减少'],[
('参数 record 读取次数','1,063,070','936,958','11.86%'),
('128-bit 权重行读取次数','156,000','124,680','20.08%'),
('LUT 读取次数','66,240','0','100%'),
('执行忙周期','23,123,842','20,106,914','13.05%'),
('状态读取有效字节','5,106,048','4,457,240','12.71%'),
('状态写入有效字节','1,520,880','1,342,320','11.74%')],[2.7,1.5,1.5,1.22])
p('因此可以确认：新模型减少的不只是文件大小，还包括运行中的权重、参数、状态访问与执行占用。有效参数容量减少 48.24%，读取次数却只减少 11.86%，二者并不矛盾：不同记录的复用次数不同，固定调度及未缩小的层仍需执行。')
h('Macro 变小同时改变并行度')
p('在同一 N32/M4 上，名义稳态每帧编程请求从 1,200 降为 1,072，compute 从 302 降为 271，编程 payload 从 9,600 降为 8,576 B。当前 N32/M4 每次处理最多 K=32 个归约输入、产生 4 路输出。相对 N64/M8，其缓存和接口变窄，但也降低了每批并行输出能力。')
p('如果直接比较旧产品 CAF1/N64M8 与新产品 VB31/N32M4，compute 请求会从 167 增至 271，而不是下降。新模型分别映射到 N64/M8 与 N32/M4 时，历史测试的最大 feature 帧处理周期为 42,921 与 56,530。因此“模型减少运算量”成立，但不能据此推出“最终更窄的硬件每帧一定更快”。')
h('这些数据能够支持怎样的功耗结论')
p('权重、参数与状态访问减少，且 VB31 不再读取 LUT，为降低动态功耗提供了明确依据。以当前 100 帧/s 节奏，名义 Macro 编程 payload 为 0.8576 MB/s，外部结果 record 为 3,200 B/s；它们分别是不同路径的有效载荷，不是总内部带宽，也不含控制与总线开销。')
p('已有测试证明活动量下降；没有实体 Macro 能耗模型和物理实现，尚不能给出 mW 或节电百分比。模型 RAM 中没有使用的区域也仍可能有面积和漏电成本。当前没有 VAD、静音跳帧或稀疏跳零，静音时仍按帧执行，不能把工作量下降解释成“只在有人说话时运行”。')

page('5 CPU 如何管理一次持续监听')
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

page('6 从连续分类分数到一次唤醒事件')
p('NPU 约每 10 ms 返回一次“当前窗口更像哪一类”的分数。相邻窗口高度重叠：同一句关键词会出现在许多相邻窗口中，所以可能连续几十次得到较高分。若每次最高分属于目标词就立刻唤醒，既可能把短促噪声当成关键词，也可能把同一句话算成多次事件。')
h('先判断可信度 再判断是否形成一次事件')
p('阈值用来要求目标类别的证据足够强，而不仅是“在所有类别中排名第一”。可以针对校准后的目标分数设门槛，也可以结合目标分数与次高类别的差距。当前输出为 signed INT8 logits，不是 0 到 1 的概率；不能直接把原始输出和“0.8 的置信度”比较。采用概率时要有相应转换与校准，也可以直接校准整数分数规则。')
p('连续命中要求多个相邻输出都满足条件，用来排除单帧尖峰。滑动窗口投票也是一种选择。去抖或冷却机制则在触发后暂时抑制重复触发，或者要求目标分数先回落、离开关键词状态后才重新允许触发。它们可以组合使用，也可以按产品需求选择，而不是固定必须采用同一套规则。')
table(['示意性的输出变化','一次事件的处理方式'],[
('一次高分后立即回落','尚未满足连续条件，不触发'),
('连续 3 组满足目标条件','确认一次唤醒，发出一个事件'),
('同一句话继续保持高分','处于已触发状态，抑制重复事件'),
('声音结束 分数回落','满足重新使能条件后，等待下一次')],[3.25,3.67])
p('表中的“连续 3 组”只是帮助理解的示例，不是已选参数或验收结论。10 ms 输出间隔下，从第一次合格输出到第三次约增加 20 ms 确认等待；这不包括模型首窗、FE、计算和 CPU 读取的延迟。冷却太长会漏掉紧接着的真实重复指令，门槛太高或连续次数太多也会增加漏检。')
h('这部分应放在哪里 目前完成了吗')
p('可先由 CPU 在消费 ring 时维护少量状态：上一目标类别、连续命中计数、是否已经触发及重新使能条件。它不需要重新运行神经网络，也不需要保存整段 PCM；模型或场景改变时，软件调整更方便。只有出现明确的 CPU 功耗或时延需求时，再评估专用硬件实现。')
p('当前交付验证了 logits 生成、写回和 CPU 消费，尚未完成这一应用层唤醒判定及连续音频误唤醒/漏检率验收。mailbox 完成表示监听任务结束，不是关键词出现；未来软件产生的唤醒通知应与任务完成事件分开。还需决定 startup 标志置位期间是否允许触发，并用真实长音频校准阈值、次数和重新使能策略。')

page('7 SoC 调试怎样走到目前这一步')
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

page('8 已完成的范围与下一步方向')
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
    'RAM 对照复核：docs/versioning/evidence/kws-v3-overview-doc-r2-20261103/ram_comparison.json',
    '源码：rtl/kws/soc/abi2_kws_axi_top.sv 与 rtl/kws/stream/kws_npu_stream_top.sv',
    '重跑入口：scripts/fullsoc/README.md；完整证据归档位于 releases/kws-v3-fullsoc-cpu-r1-20261102/',
]:
    pp=p(text);pp.paragraph_format.space_after=Pt(3)
    for rr in pp.runs:rr.font.size=Pt(9)

target=OUT/'KWS_NPU架构与SoC调试进度_20261103_R2.docx'
doc.save(target)
print(target)
