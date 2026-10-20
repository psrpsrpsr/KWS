# 页面与文档的用词约定

本文件规定 `results/` 下各页面（模板在 `scripts/templates/`）和 `docs/` 中文文档的用词。目的有两个：读者是芯片设计者，页面应当使用设计者平时使用的词；同一个概念在所有页面上只有一个名字。`tests/test_page_wording.py` 检查模板里不出现第 3 节列出的旧写法。

## 1. 写法

- 行业里通用的英文术语直接使用英文，不翻译。判断标准：中文译名在芯片设计的日常交流里是否通用。通用的用中文（时钟、周期、位宽、加法树、存储器、流片、功耗、面积、漏电），不通用的用英文（macro、lane、requant、line buffer、pipeline、stall、roofline）。
- 一个术语第一次出现时用一句话说明它在本项目里的含义，之后直接使用。
- 句子写完整：有主语和谓语，写清楚谁做什么、数量和单位是什么。图例和表头可以用短语，正文不用“A = B”“A → B”这类符号代替句子。
- 不使用比喻和口语（例如“同一把尺子”“谁在干活”“卡住”“攒满”“旋钮”“工位”）。
- 数字后面写单位；估算值写明依赖的假设；模型计数和仿真实测分开标注。
- 代码里的标识符（`lean`、`hold`、`rows` 等）在页面上第一次出现时写在中文名称后的括号里，方便对应到 CSV 的列名。

## 2. 术语表

### 2.1 直接使用英文的术语

| 术语 | 在本项目里的含义 |
|---|---|
| PE | 一个乘加阵列：N 条 lane × M 列，每个 cycle 输出 M 个点积 |
| MAC | 一次乘加；计算量的单位（1 MAC = 2 ops） |
| macro | 存算宏单元（CIM macro）；参考设计是 `ref/hardware/cim_macro_bhv` |
| lane | macro 的一路输入（`xin` 的一个 byte）；N 条 lane 被所有列共享 |
| weight row（简称 row） | macro 内的一行权重，共 N × M 个 cell；RELOAD 把它装入运算寄存器，REUSE 用它连续运算 |
| beat | macro 处于 REUSE 的一个时钟周期，完成一次 N × M 的乘加并输出 M 个 sum |
| RELOAD / REUSE | macro 的两种运算状态（参考 RTL 的原名） |
| cell | weight row 中存放一个权重的单元 |
| mapping | 把一层网络的 MAC 排到 lane、列、row 和 beat 上的方案；排好的结果叫 mapping 程序 |
| sequencer | 按 mapping 程序逐步发出地址和控制信号的控制器 |
| datapath | 数据通路 |
| FSM | 状态机 |
| pipeline | 流水：前后阶段在时间上重叠执行 |
| stall | 某一级因为下游未就绪而等待 |
| requant | requantization：累加值加 bias、乘 multiplier、右移 shift、加 zero-point offset、饱和到 int8 |
| LUT | 查找表；本网络的 SiLU 激活用 256 项 LUT 实现 |
| partial sum | 一个输出的点积分多次 beat 完成时，中途暂存的部分累加值 |
| accumulator | 保存 partial sum 的寄存器或存储单元 |
| line buffer | 为时间方向有 kernel 的卷积保留的过去若干帧 |
| delay buffer | residual add 的一个输入先于另一个输入就绪时，为先就绪的输入保留的若干帧 |
| window buffer | 分类前的滑动平均 pooling 需要保留的整窗数据 |
| ring buffer | 环形缓冲；上面三种 buffer 的实现形式，深度 = 保留的帧数 |
| scratch buffer | 只在一帧内有效的中间结果 |
| word | 存储器一次访问读出或写入的数据，宽度以 byte 计 |
| streaming（流式） | 每到一帧输入只计算新增的一帧，历史结果保存在 ring buffer 里 |
| window | 一次判决使用的 101 帧输入（1.01 s） |
| hop | 相邻两次执行之间前进的帧数；逐帧执行时 hop = 1 帧 = 10 ms |
| look-ahead | 一个节点计算第 q 帧输出时需要的未来输入帧数 |
| descriptor | 合作方 NPU 的一条层指令：一个 descriptor 对应网络的一个节点 |
| dense engine / NFU / post-op | 合作方 NPU 的三个模块（沿用其设计中的名字）：经 macro 计算的引擎、逐元素串行计算的引擎、做 bias 与 requant 并写回的后级 |
| depthwise / pointwise | depthwise conv：每个通道单独卷积；pointwise conv：1 × 1 卷积 |
| dilation | 卷积 kernel 相邻 tap 之间的间隔 |
| residual add | 残差支路与主支路的逐元素相加 |
| pooling | 平均池化 |
| activation | 一层的输出数据（feature map）；存放它的存储器称为 activation 存储器 |
| baseline | 对照基线；本项目指合作方 NPU 的现有 datapath |
| golden | 合作方提供的参考输入与参考输出 |
| bit-exact | 逐个数值完全相同 |
| roofline | 以运算强度为横轴、吞吐为纵轴，画出硬件上限与各层实际位置的图 |
| heatmap | 热力图 |
| trade-off | 两个指标之间的此消彼长 |
| row image / row slot | row image：准备写入一个 weight row 的全部 cell 内容；row slot：macro 内可以存放一个 weight row 的位置 |
| mapper / dense mapping / packed depthwise mapping | mapper：生成 mapping 程序的代码；dense mapping：一个输出占一列、输入通道沿 lane 排列；packed depthwise mapping：把多个 depthwise 通道的 kernel 排进同一个 weight row |
| patch | 卷积在一个输出位置上读取的那一块输入 |
| kernel / tap | 卷积核；kernel 中的一个位置 |
| trace | 逐周期记录的信号或状态序列 |
| testbench | 仿真用的测试平台 |
| fabric | 指 macro 之外负责送数、取数和排序的那部分逻辑 |
| byte | 字节。数量单位写 byte，不写“字节” |
| step | 场景对照页和逐帧执行模型页的时间单位：一次执行被分成的一段，例如对一个 weight row 的一次访问，或者一个 descriptor |

### 2.2 使用中文的术语

| 术语 | 含义 |
|---|---|
| 周期 | 时钟周期（cycle）。页面上的“周期数”都是时钟周期数 |
| 判决 | 网络对一个 window 输出一次分类结果 |
| 分类器 | 网络末端的分类部分（节点名以 `classifier` 开头）；网络中部的四段沿用导出包里的名字 stage 0–3，不写“阶段”，“阶段”只指 datapath 上的读、运算、requant、写回 |
| 判决间隔 | 相邻两次判决之间的帧数 |
| 算法延迟 | 一个 window 的最后一帧到达之后，还要再等多少帧才能给出这个 window 的判决；由各层 look-ahead 累加得到 |
| 几何 | PE 的尺寸 (N, M) |
| 填充率 | weight row 中存放了权重的 cell 占全部 cell 的比例 |
| 状态 | 流式执行在两帧之间必须保留的数据，即全部 ring buffer 中除最新一帧以外的内容 |
| 权重常驻（`rows`） | 全部 weight row 常驻在 macro 内，切换 row 只需要 1 个 RELOAD 周期 |
| 权重按需加载（`direct`） | 权重紧凑地存放在普通存储器里，使用前加载到 PE 的权重寄存器 |
| 保存策略（`hold`） | 需要延迟使用的张量全部保存在 delay buffer 里 |
| 重算策略（`recompute`） | 对于可以由另一个已保存张量重新算出的张量，不保存，使用时再算一次 |
| 串行配置（`lean`） | 逐帧执行模型的一种假设配置：存储器每次访问 4 byte，1 个 requant 单元，读、运算、requant、写回依次进行 |
| pipeline 配置（`matched`） | 另一种假设配置：存储器每次访问 N byte，每列 1 个 requant 单元，读、运算、requant、写回按 pipeline 重叠 |
| 逐帧执行模型 | `src/kwsnpu/framemachine.py`：按帧执行、显式保存状态的 Python 模型，与流式执行 bit-exact；不是 RTL |
| 整窗重算 | 每次判决把整个 window 重新计算一遍；合作方 NPU 现在的执行方式 |
| 地址生成 | 计算下一次访存地址所用的周期 |
| PE 周期 | PE（或 macro）自身用于 RELOAD 和 REUSE 的周期，即 RELOAD 周期数 + beat 数；不包含访存、requant 等其他单元的周期 |
| 逐行写入（`paged`） | weight row 数多于 macro 的 row slot 数时，用到一个不在 macro 内的 row 之前先把它写入 |
| 权重存放方式 | 权重常驻、权重按需加载、逐行写入三者的统称 |
| 硬件模型 | 用来统计周期的抽象硬件（例如逐帧执行模型的 PE datapath）；不写“机器” |
| 行为规范 | 参考 RTL 规定的、mapping 程序必须遵守的时序与接口行为；不写“契约” |
| 场景 | 一个算法、一种执行方式、一种硬件、一种 mapping 的组合（`src/kwsnpu/scenario.py`） |
| 单元 | 场景里硬件框图上的一个方框：一块存储器、一组寄存器、一个运算单元或一段控制逻辑 |
| 计入的周期 / 占用 | 一行伪代码计入场景周期数的周期；这一行让它的执行单元实际工作的周期。两者不同时说明这部分工作与其他单元重叠 |
| 未计入 | 伪代码里写出了执行次数、但所在场景的周期数没有包含的工作 |
| 权重加载 | 把权重写入 macro 的 row，或加载到 PE 的权重寄存器 |
| 实测 / 计数 / 模型 / 假设 | 证据标注：仿真或真实音频上得到；由网络结构和 mapping 程序统计得到；在实测数据上再套用计数模型；依赖尚未实测的常数或尚未设计的硬件 |

## 3. 不再使用的写法

| 旧写法 | 改为 |
|---|---|
| 帧机 | 逐帧执行模型 |
| 工位 | 阶段 |
| 拍（作为周期的口语说法） | 周期；专指 macro 的 REUSE 周期时用 beat |
| 构建（指 `lean` / `matched`） | 配置 |
| 精简 / 匹配 | 串行配置 / pipeline 配置 |
| 行驻留、驻留 / 直装 | 权重常驻 / 权重按需加载 |
| 重量化 | requant |
| 状态环 | ring buffer |
| 行缓冲 | line buffer |
| 工作区 | scratch buffer |
| 部分和 | partial sum |
| 查表（名词） | LUT |
| 读激活、激活存储 | 读 activation、activation 存储器 |
| 池化 | pooling |
| 滞后 | 算法延迟；指单个节点时用 look-ahead |
| 逐位核对、逐位一致 | bit-exact 比对、bit-exact |
| 同一把尺子、同一把尺 | 同一坐标轴 / 同一刻度 |
| 旋钮 | 设计参数 |
| 算地址 | 地址生成 |
| 装权重、写宏、装行 | 权重加载 |
| 宏（单独使用） | macro |
| 流水（单独使用） | pipeline |
| 逐点卷积、深度卷积 | pointwise conv、depthwise conv |
| 膨胀 | dilation |
| 残差加法 | residual add |
| 稠密引擎、后处理（指合作方模块） | dense engine、post-op |
| 描述符 | descriptor |
| 时序器 | sequencer |
| 抽头 | tap |
| 映射程序、映射策略 | mapping 程序、mapping 策略 |
| 口径（“不是同口径”） | 统计范围（“两者的统计范围不同”） |
| 重跑（“整窗重跑”） | 重算（“整窗重算”） |
| 行镜像、行映像 / 行槽 | row image / row slot |
| 机器（指抽象硬件） | 硬件模型 |
| 范式 | 规范形式 |
| 叶子（指加法树的输入） | 乘法器 |
| 契约 | 行为规范 |
| 轨迹 | trace |
| 对拍 | 比对 |
| 闭环（“与 golden 闭环”） | 与 golden bit-exact 一致 |
| 三条轴 | 三个维度 |
| 字节 | byte |
| 核（指卷积核） | kernel |
| 数据通路 / 控制状态机 / 测试平台 | datapath / FSM / testbench |
| 全景 | 总览 |
| 周期去向 | 周期分布 |
| 窗口重算 | 整窗重算 |
| 窗口 | window |
| 执行编排 | fabric |
| 归类（名词） | 类别 |
| 一步、本步（指一次执行里的一段） | step；工作计划里的“第一步、第二步”不受影响 |
