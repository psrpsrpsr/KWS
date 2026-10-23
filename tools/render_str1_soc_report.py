"""Render the Chinese STR1 SoC architecture report from explicit acceptance facts.

Default facts path: build/kws_soc_str1_v1/pdf_facts.json. Missing facts produce a
clearly labelled draft. No historical report is treated as acceptance of new RTL.
Run with the bundled Python containing reportlab; --render-python may point to a
second Python with PyMuPDF. Page PNGs and provenance are written under tmp/pdfs.
"""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import sys

from reportlab.lib import colors
from reportlab.lib.enums import TA_LEFT, TA_CENTER
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen import canvas
from reportlab.platypus import Paragraph

ROOT = Path(__file__).resolve().parents[1]
W, H = A4
M = 44
CW = W - 2*M
NAVY = colors.HexColor('#102C46')
INK = colors.HexColor('#203A50')
MUTED = colors.HexColor('#60758A')
BLUE = colors.HexColor('#1679B8')
TEAL = colors.HexColor('#0C8B84')
PALE = colors.HexColor('#EAF4F8')
GREEN_PALE = colors.HexColor('#E8F5F0')
ORANGE = colors.HexColor('#B76B16')
ORANGE_PALE = colors.HexColor('#FFF3DF')
LINE = colors.HexColor('#D7E1E8')
BG = colors.HexColor('#F7FAFC')


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


DEFAULT = {
    'revision': 'STR1 ABI 1.1 / CAF1',
    'date': '2026-10-24',
    'state': '联调进行中',
    'finalized': False,
    'summary': '协议与连接修改正在联调；最终结果以本轮冻结源码的验收报告为准。',
    'source_commit': '待最终本地版本记录',
    'test_clock': '联调基准：SYS 25 MHz，I2S 外设时钟 2.048 MHz；不代表板级时钟已确定。',
    'metrics': {},
    'verification': [
        {'name': 'STR1 与回收定向 RTL', 'result': '待最终回归', 'detail': '准入、64 位计数、写回、取消、回收与超时隔离。'},
        {'name': '真实 I2S 串行链路', 'result': '联调中', 'detail': '实际接收器产生 BCLK/WS，测试麦克风仅驱动 SD。'},
        {'name': 'SoC 控制面 + NPU', 'result': '联调中', 'detail': '真实 mailbox、manager、guard、事件模块与 CAF1 NPU。'},
        {'name': '正式 SoC 顶层', 'result': '待完整展开', 'detail': '正式分组 filelist；不将依赖齐全视为运行通过。'},
        {'name': 'C 驱动协议 mock', 'result': '待最终绑定', 'detail': '主机 C 测试；不等同于 RISC-V 固件启动。'},
    ],
    'remaining': [
        '启动配置写 / START 若在 CPU reclaim 冻结后才到 access_guard，将被拒绝并安全隔离；未保证任意启动拍都可无故障取消。',
        '板级麦克风格式、时钟及 CPU 工具链 / 启动脚本待定；真实固件按用户要求暂不纳入。',
        'Macro 实体、物理 SRAM 映射、综合、CDC/STA 与功耗签核另行验收。',
    ],
    'evidence': [],
}


class Report:
    def __init__(self, target, facts, ledger):
        pdfmetrics.registerFont(TTFont('Chinese', 'C:/Windows/Fonts/simhei.ttf'))
        pdfmetrics.registerFont(TTFont('Latin', 'C:/Windows/Fonts/arial.ttf'))
        self.c = canvas.Canvas(str(target), pagesize=A4, pageCompression=1)
        self.c.setTitle('CAF1 流式 KWS SoC - 架构与运行流程')
        self.c.setAuthor('KWS RTL integration')
        self.f = facts
        self.ledger = ledger
        self.page = 0
        self.text_bounds = []

    def para(self, text, x, top, width, size=10.4, color=INK, leading=None, align=TA_LEFT):
        style = ParagraphStyle('p', fontName='Chinese', fontSize=size,
                               leading=leading or size*1.48, textColor=color,
                               wordWrap='CJK', alignment=align, spaceAfter=0,
                               splitLongWords=True)
        p = Paragraph(text, style)
        _, height = p.wrap(width, H)
        p.drawOn(self.c, x, top-height)
        self.text_bounds.append({'page': self.page, 'top': top, 'bottom': top-height,
                                 'x': x, 'width': width, 'text': text})
        if top-height < 42:
            raise ValueError(f'Page {self.page} content enters footer: {text}')
        return height

    def text(self, text, x, y, size=10, color=INK, font='Chinese'):
        self.c.setFillColor(color)
        self.c.setFont(font, size)
        self.c.drawString(x, y, text)

    def line(self, x1,y1,x2,y2,color=LINE,width=1):
        self.c.setStrokeColor(color); self.c.setLineWidth(width)
        self.c.line(x1,y1,x2,y2)

    def arrow(self,x1,y1,x2,y2,color=BLUE):
        import math
        self.line(x1,y1,x2,y2,color,1.25)
        angle=math.atan2(y2-y1,x2-x1)
        p=self.c.beginPath();p.moveTo(x2,y2)
        p.lineTo(x2-5*math.cos(angle-.43),y2-5*math.sin(angle-.43))
        p.lineTo(x2-5*math.cos(angle+.43),y2-5*math.sin(angle+.43));p.close()
        self.c.setFillColor(color);self.c.drawPath(p,stroke=0,fill=1)

    def box(self,x,top,width,height,title,body='',fill=PALE,accent=BLUE,size=11.2):
        self.c.setFillColor(fill);self.c.setStrokeColor(LINE);self.c.setLineWidth(.6)
        self.c.roundRect(x,top-height,width,height,7,stroke=1,fill=1)
        self.c.setFillColor(accent);self.c.roundRect(x,top-height,3,height,1,stroke=0,fill=1)
        used=self.para(title,x+12,top-11,width-24,size,accent,leading=size*1.24)
        if body:self.para(body,x+12,top-18-used,width-24,9.5,INK,leading=13.3)

    def start(self,title,kicker):
        if self.page:self.c.showPage()
        self.page += 1
        self.c.setFillColor(colors.white);self.c.rect(0,0,W,H,stroke=0,fill=1)
        self.c.setFillColor(NAVY);self.c.rect(0,H-10,W,10,stroke=0,fill=1)
        self.text(kicker.upper(),M,H-43,9,TEAL,'Latin')
        self.text(title,M,H-77,22,NAVY)
        self.line(M,H-93,W-M,H-93)
        self.text('CAF1 / STR1 1.1',M,25,8.2,MUTED,'Latin')
        self.text(self.f['date'],W-148,25,8.2,MUTED,'Latin')
        self.text(f'{self.page:02d} / 08',W-78,25,8.2,MUTED,'Latin')
        if not self.f.get('finalized'):
            self.text('工作草稿 · 联调进行中',M+148,25,8.2,ORANGE)

    def bullet(self, title, body, top, color=BLUE, width=CW):
        self.c.setFillColor(color);self.c.circle(M+3,top-7,2.5,stroke=0,fill=1)
        h=self.para(title,M+15,top,width-15,11.2,color)
        h2=self.para(body,M+15,top-h-4,width-15,10.1,INK)
        return top-h-h2-20

    def table(self, headers, rows, widths, top, row_height=39, size=9.8):
        x=M
        for h,w in zip(headers,widths):
            self.c.setFillColor(NAVY);self.c.rect(x,top-29,w,29,stroke=0,fill=1)
            self.para(h,x+9,top-7,w-18,9.8,colors.white)
            x+=w
        y=top-29
        for i,row in enumerate(rows):
            height=row_height[i] if isinstance(row_height,(list,tuple)) else row_height
            self.c.setFillColor(BG if i%2==0 else colors.white)
            self.c.rect(M,y-height,CW,height,stroke=0,fill=1)
            x=M
            for text,w in zip(row,widths):
                used=self.para(str(text),x+9,y-8,w-18,size,INK,leading=size*1.35)
                if used>height-12:raise ValueError(f'Table row overflow: {text}')
                x+=w
            self.line(M,y-height,W-M,y-height,LINE,.5)
            y-=height
        return y

    def cover(self):
        self.start('CAF1 流式 KWS SoC','Architecture & operation')
        self.para('持续监听 I2S，按滑动窗口输出分类结果',M,718,CW,18.4,NAVY,leading=26)
        self.box(M,663,CW,70,'本版状态：'+self.f['state'],self.f['summary'],
                 GREEN_PALE if self.f.get('finalized') else ORANGE_PALE,
                 TEAL if self.f.get('finalized') else ORANGE,12.5)
        gap=12;cw=(CW-2*gap)/3
        for i,(title,body) in enumerate([
            ('一次任务','START 建立监听会话\n多条 logits 进入结果环'),
            ('一套计算后端','有限窗与流式控制互斥\n共享模型、执行单元和 Macro'),
            ('一条安全结束路径','先排空数据与响应\n再交还资源并发布完成'),
        ]):self.box(M+i*(cw+gap),568,cw,93,title,body.replace('\n','<br/>'))
        y=446
        y=self.bullet('硬件分工','I2S 外设负责串行采集；FE 与 CAF1 NPU 包在同一个 NPU wrapper 中。CPU 经 SoC 管理接口提交任务，NPU 通过独立控制与数据主接口执行会话。',y)
        y=self.bullet('数值模型保持','固定 Hamming FE、CAF1 权重与 CFP1 调度 ROM 延续当前因果模型。流式迁移解决持续输入、状态保留、输出发布和会话生命周期。',y)
        y=self.bullet('本次验收边界','本报告关注 STR1 协议和 SoC RTL 联调。真实 CPU 启动、麦克风板级配置、Macro 实体及物理时序，按用户本次要求暂不纳入。',y)
        self.para('阅读顺序：架构 → 内存协议 → 启动 → 持续监听 → 停机 → 容量与速率 → 验收边界',M,109,CW,10.1,MUTED)

    def architecture(self):
        self.start('SoC 内的连接关系','01 / system architecture')
        self.para('CPU 是系统控制者；NPU 同时具有 CSR 从接口、控制主接口和数据主接口。',M,723,CW,10.8)
        self.box(182,682,231,65,'CPU / SoC 互连','模型装载、任务提交、消费结果、停止或回收')
        self.arrow(182,648,151,648);self.arrow(151,648,151,591)
        self.arrow(413,648,449,648);self.arrow(449,648,449,591)
        self.box(M,591,216,107,'SoC 控制面','TASK mailbox<br/>资源 manager + 事件 collector<br/>CPU / NPU 访问 guard',PALE,BLUE)
        self.box(282,591,269,107,'NPU adapter / CSR 从接口','模型 portal、generation、状态<br/>CPU 与邮箱任务互斥<br/>CAF1 构建默认启用 CU / AUDIO / I2S',GREEN_PALE,TEAL)
        self.arrow(260,535,282,535)
        self.arrow(282,513,260,513,TEAL)
        self.box(M,437,216,79,'托管 I2S 外设','BCLK / WS / SD → 完整槽字<br/>START / STOP、冻结 64 位 COUNT')
        self.arrow(151,484,151,437)
        self.text('CU 主接口配置 / 资源授权',M+7,458,8.6,MUTED)
        self.box(282,437,269,147,'同一个 NPU wrapper 内','512 × 65 bit 异步 FIFO<br/>PCM 格式与声道选择 → Hamming FE<br/>因果历史状态 + 共享执行 fabric<br/>32 × 32 B logits FIFO',GREEN_PALE,TEAL)
        self.arrow(260,396,282,396,TEAL)
        self.arrow(416,484,416,437,TEAL)
        self.box(M,310,216,73,'外部 CIM Macro 接口','权重编程与计算请求 / 响应<br/>实体或功能模型独立绑定',BG,MUTED)
        self.arrow(282,326,260,273,TEAL)
        self.box(282,248,269,62,'AXI 数据主接口 + DMA guard','独立请求与背压；完整收取 B / RLAST')
        self.arrow(416,290,416,248)
        # CPU ring access is separate from the external Macro programming path.
        self.line(182,626,30,626,BLUE,1.2)
        self.line(30,626,30,135,BLUE,1.2)
        self.arrow(30,135,M,135)
        self.arrow(416,186,416,162)
        self.box(M,162,CW,56,'SoC L2：descriptor / control / 结果 ring',
                 'CPU 消费记录并写 consumer / stop；NPU 发布 producer / 终态',BG,BLUE,11.3)
        self.para('FE 不单独作为 AXI 外设挂载。连续 PCM 经专用直连流进入 NPU；L2 保存任务与结果，不需要逐帧搬运 PCM。图中省略无关 SoC 外设。',M,89,CW,9.5)

    def contract(self):
        self.start('STR1：任务、控制块与结果环','02 / memory and ownership')
        self.table(['对象','大小 / 对齐','关键内容'],[
            ['描述符','128 B / 16 B','CAF1 / CFP1、generation、PCM 格式、ring/control 地址'],
            ['共享 control','64 B / 64 B','身份、consumer、stop、producer、终态及 64 位计数'],
            ['每条结果','32 B / 32 B','task_seq、generation、窗口标签、标志、12 个 INT8 logits'],
        ],[91,113,CW-204],724,54)
        self.text('control 的写入所有权',M,502,12,BLUE)
        segs=[(0,16,'CPU：0..15','generation / task_seq / consumer / stop',BLUE,PALE),
              (16,32,'NPU：16..47','producer / status / counters / error',TEAL,GREEN_PALE),
              (48,16,'保留：48..63','初始化为零',MUTED,BG)]
        x=M
        for _,n,title,body,color,fill in segs:
            width=CW*n/64
            self.box(x,483,width,88,title,body,fill,color,10.0)
            x+=width
        self.box(M,370,CW,66,'共享 L2 必须无缓存或真正一致','CPU 与 NPU 字段可能共用一个缓存行。使用 acquire/release 屏障；不能用泛化的整行 clean/invalidate 覆盖硬件刚更新的 producer。',ORANGE_PALE,ORANGE)
        y=277
        y=self.bullet('发布顺序','NPU 写完整 32 B 记录 → 等待该写的 B 响应 → 更新 producer。CPU 读 producer → acquire → 复制记录 → release → 更新 consumer。',y)
        y=self.bullet('容量与身份','ring 槽数为至少 2 的 2 次幂；producer - consumer 使用 uint32 模运算。队列满报错并停止，绝不覆盖未读记录。task_seq 与 generation 防止跨任务误认。',y)
        self.para('终态统计只在 mailbox 零错误完成后可信。所有非零错误（含取消）由驱动返回 control_valid=0、计数=0；不能仅凭内存中的终态字判断整个写回成功。',M,139,CW,9.5,ORANGE)
        self.para('描述符不得跨 4 KiB；descriptor、control、ring 须互不重叠且各自落在单个合法 L2 区间。STR1 普通输入/输出地址与长度为零，最终 mailbox bytes=0。',M,91,CW,8.8,MUTED)

    def startup(self):
        self.start('从 CPU 初始化到开始监听','03 / startup flow')
        self.para('提交前准备好全部共享状态；START 之后由 NPU 自主推进。',M,724,CW,11)
        lx=M;rx=306;bw=245;bh=76;gap=21
        self.text('CPU 侧',lx,678,12,BLUE);self.text('NPU / SoC 侧',rx,678,12,TEAL)
        left=[
            ('1  分配与检查','无活动任务；预留 L2 descriptor / control / ring；建立 CPU 命令锁。'),
            ('2  装载并发布 CAF1','装入权重、参数与 LUT，声明匹配 SHA；成功发布获得 generation。'),
            ('3  授权并提供 I2S','AUTHORIZE；无主时先 RECLAIM 给 CPU；再 OFFER，等待 manager 完成。'),
            ('4  初始化任务身份','锁内读取 seq+1，写 descriptor/control，consumer=0、stop=0，执行 release。'),
            ('5  提交并核对 START','flags=1、audio=1、resource=0x10；核对 accepted 与实际 seq，解除命令锁。'),
        ]
        right=[
            ('6  mailbox 准入与快照','检查 STREAM bit1、audio_ready、参数与资源；无需有限窗程序 ready。'),
            ('7  获取并核对描述符','检查 ABI、CAF1 / CFP1、generation、地址与 PCM 格式；初始化结果状态。'),
            ('8  CLAIM 与配置外设','NPU CU 主接口取得资源；配置 I2S，订阅支持的事件。'),
            ('9  准备 FE 与因果状态','建立新会话，待 FE / 后端就绪后发送 I2S STREAM_START。'),
            ('10  进入持续监听','读取新 I2S seq，接收完整槽字；按窗口输出 logits，CPU 持续消费 ring。'),
        ]
        top=654
        for i in range(5):
            y=top-i*(bh+gap)
            self.box(lx,y,bw,bh,*left[i],fill=PALE,accent=BLUE,size=11)
            self.box(rx,y,bw,bh,*right[i],fill=GREEN_PALE,accent=TEAL,size=11)
            if i<4:
                self.arrow(lx+bw/2,y-bh,lx+bw/2,y-bh-gap)
                self.arrow(rx+bw/2,y-bh,rx+bw/2,y-bh-gap,TEAL)
        # START crossing is shown as a labelled route without crossing flow boxes.
        self.line(289,215,300,215,BLUE,1.3);self.line(300,215,300,616,BLUE,1.3)
        self.arrow(300,616,306,616)
        self.text('START 后转入右侧流程',M,151,9.6,BLUE)
        self.para('START 响应不确定时，驱动核对 seq/status，不能盲目重发或复用缓冲区。启动期 CLAIM 与 CPU 回收也需仲裁：已呈现请求必须退休；未领取资源时不等待不存在的释放。活动会话中禁止模型改写。',M,111,CW,9.5)

    def listening(self):
        self.start('持续监听时，每一段数据如何前进','04 / continuous inference')
        self.para('因果网络仅使用当前与过去的特征；历史预热与未来 lookahead 是不同概念。',M,723,CW,10.8)
        self.para('当前从 window_end=100 起输出；到216才具备完整因果历史。此前记录 startup=1，首条 logits 不代表历史已预热完成。',M,699,CW,9.4,ORANGE)
        stages=[('I2S 完整槽字','左右槽 / session seq'),('跨时钟 FIFO','512 × 65 bit，保序'),('PCM 与固定 FE','选声道 / low16 或 high16'),('CAF1 因果后端','历史状态保留 / 逐帧更新'),('L2 结果 ring','32 B 记录 + producer')]
        for i,(title,body) in enumerate(stages):
            top=665-i*83
            self.box(M+95,top,CW-190,61,title,body,GREEN_PALE,TEAL,11.6)
            if i<4:self.arrow(W/2,top-61,W/2,top-83,TEAL)
        self.box(M,219,CW,62,'CPU 的常驻服务循环','持续 pop 可用记录并推进 consumer，同时 poll 整个会话状态；只有决定结束时才写 stop，或发送 ABORT / RECLAIM。',PALE,BLUE)
        self.para('16 kHz 选定声道 × 160 sample hop = 每 10 ms 推进一帧；稳态约 100 组 logits/s。首条输出延迟与完整历史预热时刻需分开衡量；实际输出测量见第 7 页。',M,137,CW,10.0)
        self.para('sample_limit=0 为软件控制的持续会话；非零限制送入 FE 的采样数。流式 STOP 保持 DROP_TAIL 语义，不补造有限话语尾帧。',M,86,CW,9.6,MUTED)

    def shutdown(self):
        self.start('结束流程：排空之后才交还资源','05 / stop, abort and reclaim')
        bw=(CW-20)/2
        self.box(M,724,bw,69,'正常 STOP / 样本上限','停止继续送入 FE；排空已接收数据。',PALE,BLUE)
        self.box(M+bw+20,724,bw,69,'ABORT / quiesce / RECLAIM','记录取消或失败原因；已呈现的 AXI 请求必须完成。',ORANGE_PALE,ORANGE)
        self.arrow(M+bw/2,655,M+bw/2,635);self.line(M+bw/2,635,W/2,635,BLUE,1.25)
        self.arrow(M+bw+20+bw/2,655,M+bw+20+bw/2,635,ORANGE)
        self.line(M+bw+20+bw/2,635,W/2,635,ORANGE,1.25);self.arrow(W/2,635,W/2,619)
        steps=[
            ('停止 I2S 源','等待 active 撤销，读取停止后的 64 位 COUNT_LO / COUNT_HI。'),
            ('证明输入已退休','retired slots = 冻结 COUNT；FIFO / 格式器为空并满足同步稳定周期。'),
            ('排空 FE 与计算后端','正常 STOP 收尾；取消可丢弃未发布结果，已发布记录不回撤。'),
            ('完成结果与终态写回','记录 B → producer；封存终态 payload，等待最终控制写 B。'),
            ('排空事件并处理资源','正常 STOP / ABORT / 外部 quiesce：NPU RELEASE。<br/>CPU RECLAIM：NPU 先 ACK，manager 再撤销 grant。'),
            ('一次最终 mailbox 完成','等待 DMA、控制路径、资源全部退休；CPU 消费剩余记录并按 seq ACK。'),
        ]
        top=619
        for i,(title,body) in enumerate(steps):
            ht=70 if i==4 else 59
            self.box(M+33,top,CW-66,ht,title,body,GREEN_PALE,TEAL,11)
            if i<5:self.arrow(W/2,top-ht,W/2,top-ht-15,TEAL)
            top-=ht+15
        self.para('避免死锁：quiesce 立即通知 NPU；DMA guard 在 backend idle 后才封口。外部 quiesce 与 CPU reclaim 分开传递，避免双方同时等待对方释放所有权。',M,139,CW,9.8)
        self.para('control burst 可能部分写入后 B 失败；取消 / SoC 故障还可能覆盖 AXI 错误。非零 mailbox error 下，驱动返回 control_valid=0、计数=0。超时保留隔离，不能伪造 idle/ACK。',M,91,CW,9.3,ORANGE)

    def resources(self):
        self.start('容量、计算量与链路速率','06 / resources and timing')
        total=self.ledger['total_ram_array_bytes']
        self.box(M,724,CW,64,f'逻辑 RAM 数组总量：{total:,} B  /  {total/1024:.3f} KiB',
                 '覆盖当前双模式 NPU + FE；按 RTL 数组声明计数，不等同于 SRAM / BRAM 物理面积。',GREEN_PALE,TEAL,14)
        cat=self.ledger['bytes_by_category']
        rows=[['共享模型 / 计算缓存',f"{cat['shared_compute']:,} B",'有限窗与流式共用'],
              ['流式历史状态',f"{cat['stream_compute']:,} B",'因果状态保留'],
              ['有限窗专用数组',f"{cat['finite_only']:,} B",'激活 + 双 descriptor bank'],
              ['固定 FE',f"{cat['frontend']:,} B",'PCM ring + FFT scratch + Mel'],
              ['I2S / logits FIFO',f"{cat['soc_stream']:,} B",'4,160 B + 1,024 B']]
        bottom=self.table(['类别','容量','口径'],rows,[164,96,CW-260],641,33,9.7)
        self.para('另计：模型覆盖位图 12,964 bit、GAP 工作寄存器 2,048 bit。排除外部 Macro、常量 ROM、SoC L2、普通控制寄存器及物理映射填充。',M,bottom-13,CW,9.1,MUTED)
        y=bottom-70
        self.text('分析值：用于容量与带宽预算',M,y,11.3,BLUE)
        rows=[['L2 每会话', '192 + 32 × ring_slots B；16 槽 = 704 B'],
              ['NPU 稳态 MAC', '24,956 MAC/帧 × 100 帧/s = 2.4956 M MAC/s'],
              ['有效数据载荷', 'PCM 32 kB/s；特征 4 kB/s；结果记录 3.2 kB/s'],
              ['结果写入载荷', '32 B 记录 + 8 B producer ≈ 4 kB/s'],
              ['control 轮询', '25 MHz / 25,000 周期 × 8 B ≈ 8 kB/s']]
        yy=y-13
        for key,val in rows:
            self.text(key,M,yy-14,9.7,TEAL);self.para(val,M+110,yy-4,CW-110,9.7)
            yy-=28
        self.para('以上载荷不含 AXI 地址/响应开销，也不是计算 fabric 的全部内部读写带宽。MAC 量沿用未改变的 CAF1 调度分析。',M,yy-3,CW,8.9,MUTED)
        metrics=self.f.get('metrics',{})
        first=metrics.get('first_logits_ms')
        interval=metrics.get('logits_interval_ms')
        interval_max=metrics.get('logits_interval_max_ms')
        stop=metrics.get('stop_to_complete_us')
        interval_text=f'{interval:.5f}'.rstrip('0').rstrip('.')+' ms' if isinstance(interval,(int,float)) else '待本轮测量'
        if isinstance(interval,(int,float)) and isinstance(interval_max,(int,float)):
            interval_text=f'{interval:g}~{interval_max:.5f} ms'
        values=[('首 logits',f'{first:.4f} ms' if isinstance(first,(int,float)) else '待本轮测量'),
                ('logits 间隔',interval_text),
                ('停止至完成',f'{stop:.1f} us' if isinstance(stop,(int,float)) else '待本轮测量')]
        for i,(title,body) in enumerate(values):self.box(M+i*(CW+12)/3,143,(CW-24)/3,53,title,body,PALE,BLUE,10.2)
        self.para(self.f.get('metric_note','延迟测量需说明起点、时钟与测试模式；单次观测不构成最坏时延保证。'),M,77,CW,8.8,MUTED)

    def acceptance(self):
        self.start('本轮证据与后续边界','07 / acceptance and next steps')
        verification=self.f.get('verification',[])[:6]
        rows=[[v['name'],v['result'],v.get('detail','')] for v in verification]
        heights=[50,55,50,50,50,75] if len(rows)==6 else 55
        bottom=self.table(['验证项','结果','证明范围'],rows,[128,91,CW-219],724,heights,9.2)
        self.para(self.f['test_clock'],M,bottom-14,CW,9.2,MUTED)
        y=bottom-56
        self.text('运行边界与平台后续工作',M,y,12.0,BLUE);y-=18
        remaining=self.f.get('remaining',DEFAULT['remaining'])
        remaining=['64 位槽计数解除约 37 小时限制；FE 帧计数仍在回绕前明确失败，单会话上界约 497 天（100 帧/s）。',*remaining]
        for item in remaining:
            h=self.para('- '+item,M,y,CW,9.8);y-=h+7
        evidence=self.f.get('evidence',[])
        if evidence:
            self.text('可复核入口',M,y-7,10.6,TEAL);y-=25
            for item in evidence[:4]:
                h=self.para(item,M,y,CW,8.1,MUTED,leading=10.6);y-=h+5
        else:
            self.para('可复核入口：spec/soc/kws_stream_soc_v1.json；sw/STR1_HOST_GUIDE.md；tools/str1_ram_ledger.py。最终验收路径由本轮 facts 注入。',M,y-5,CW,8.8,MUTED)
        self.para('源码版本：'+self.f.get('source_commit','待最终记录'),M,65,CW,8.2,MUTED)

    def finish(self):
        self.cover();self.architecture();self.contract();self.startup()
        self.listening();self.shutdown();self.resources();self.acceptance()
        if self.page != 8:raise ValueError('Expected eight pages')
        self.c.save()


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--facts',type=Path,default=ROOT/'build/kws_soc_str1_v1/pdf_facts.json')
    p.add_argument('--output',type=Path,default=ROOT/'output/pdf/kws_str1_soc_architecture.pdf')
    p.add_argument('--render',action='store_true')
    p.add_argument('--render-python',default='E:/miniconda/python.exe')
    args=p.parse_args()
    facts=dict(DEFAULT)
    if args.facts.exists():facts.update(json.loads(args.facts.read_text(encoding='utf-8')))
    spec=importlib.util.spec_from_file_location('ledger',ROOT/'tools/str1_ram_ledger.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    ledger=module.make_ledger()
    args.output.parent.mkdir(parents=True,exist_ok=True)
    temp=ROOT/'tmp/pdfs/str1_soc';temp.mkdir(parents=True,exist_ok=True)
    report=Report(args.output,facts,ledger);report.finish()
    audit={'generated_at':datetime.now().isoformat(timespec='seconds'),
           'pdf_sha256':sha(args.output),'script_sha256':sha(__file__),
           'facts_path':str(args.facts),'facts_sha256':sha(args.facts) if args.facts.exists() else None,
           'facts':facts,'ram_ledger':ledger,'pages':8}
    (temp/'generation.json').write_text(json.dumps(audit,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    (temp/'text_bounds.json').write_text(json.dumps(report.text_bounds,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    if args.render:
        code='''import fitz,sys
from pathlib import Path
doc=fitz.open(sys.argv[1]);out=Path(sys.argv[2]);assert len(doc)==8
for i,page in enumerate(doc):
 page.get_pixmap(matrix=fitz.Matrix(1.5,1.5),alpha=False).save(out/f"page-{i+1:02d}.png")
text="\\n".join(page.get_text() for page in doc)
(out/"extracted.txt").write_text(text,encoding="utf-8")
assert "STR1" in text and "140,252" in text
print("Rendered",len(doc),"pages")
'''
        subprocess.run([args.render_python,'-X','utf8','-c',code,str(args.output),str(temp)],check=True)
    print(args.output)
    print('DRAFT' if not facts.get('finalized') else 'FINAL FACTS APPLIED')
    print(temp/'generation.json')


if __name__=='__main__':
    main()
