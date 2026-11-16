# CDC 阶段 A：先让分析对象可信

本阶段针对 Linux 当前工程的静态分析基础，不改变 ABI2、STR1、模型、
十帧通知策略或生产 SRAM。目标是让后续修复依据真实的跨域路径，
而不是依据工具未能展开的黑盒或与实际顶层不符的模式。

## 已完成的阶段结果

| 视图 | Error（含 ElaborationError） | 解释 |
|---|---:|---|
| 11 月 11 日旧报告 | 2313 | 包含 SRAM 不可展开和不完整边界约束 |
| SRAM 兼容副本 + 官方存储优化 | 2293 | 未加生产模式约束的对照 |
| 再加 DFT=0、JTAG 复位声明 | 2266 | 与上一行使用相同存储分析设置 |
| 再加真实父级复位来源域 | 148 | 当前诊断基线，0 Fatal，272 Warning（含22条 SynthesisWarning） |

当前 148 条为：`Ac_unsync01` 38、`Ac_unsync02` 72、`Ac_glitch03` 19、
`Clock_sync06` 8、`Reset_sync02` 5、`Clock_glitch05` 4、`Clock_info03a` 1、
`Setup_port01` 1。不是 148 个已确认 RTL 缺陷，也不是签核通过。

三组已完成视图均没有原 SRAM 的 `ErrorAnalyzeBBox`/`ELAB_6312`。
生产 RTL 输入哈希与旧报告逐项一致；减少主要来自分析兼容和约束修正，
不能写成修复了 2165 个硬件错误。未新增全局 waiver 或 FIFO 整体安全标记。

两个未启用存储优化的逐位展开探索完成了 16384/8192 字 SRAM 综合，
但约半小时后仍在全网时钟传播；为结束本阶段额外探索主动停止，状态
为 `operator_cancelled_incomplete`。冻结源码、日志和停止记录均归档，
不作为完整位展开 CDC 通过证据，也不宣称与优化模式完成了全报告等价比较。

正式报告根目录：
`/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/cdc_soc_reset_domains_r1_20261116/`。
报告相对路径为 `cdc/consolidated_reports/pulp_soc_cdc_cdc_verify_struct/moresimple.rpt`，
逐条错误导出为同一运行根目录下的 `classes.json`。
本地证据见 [版本记录](../versioning/versions/kws-cdc-stage-a-r1-20261116.md)。

## 为什么先处理 SRAM

原 SoC 报告的 2313 条错误包含两条相关诊断：`ELAB_6312` 和
`ErrorAnalyzeBBox`。`tc_sram.sv` 的 `$urandom()` 初始化辅助函数
导致 SpyGlass 无法展开 SRAM。这不是已经证实的硬件跨域错误。

实际 `l2_ram_multi_bank.sv` 的三处 SRAM 实例没有覆盖 `SimInit`，
因此均为默认 `none`。分析副本仅把未使用的随机函数替换为 X 返回值，
并用生成分支拒绝所有非 `none` 参数。存储阵列、读地址保持、字节写使能、
读延迟和复位逻辑均保留。没有把未初始化数据置零，也没有将 SRAM 黑盒化。

转换器绑定原文件 SHA256；源码变化后必须重新审查和验证，不能自动继续使用。
这份副本只能用于静态分析，不能替代生产 RTL。

实际容量展开还暴露出运行成本问题。旧入口把 `mthresh` 提高到 1048576；
工具官方说明指出，低于该阈值的存储不会启用 `handlememory` 优化。
本轮新增独立的 `--optimized-memories` 诊断视图，采用
`handlememory yes / mthresh 4096`，不修改 RTL 容量。该工具建模视图
与 SRAM 副本四态对比是两种不同证据，不能用后者宣称前者已形式证明。
模式约束的前后比较必须使用相同存储设置，并检查是否新增黑盒。

## 如何确认副本没有改变当前契约

Questa 将原 SRAM 和分析副本并排实例化，以四态 `!==` 逐拍比较输出。
覆盖单端口、32 位、64 字深度，延迟 0/1/2，各三个随机种子；每组含
10000 次随机事务、16 种字节掩码、104 次复位测试，以及未初始化读、
空闲保持和复位期间写请求。此处是缩小深度的差分仿真，不是所有参数的形式等价证明。

两个负向门禁分别要求：`SimInit=random` 必须拒绝展开；故意翻转读取数据
必须触发差分失败。不能只看仿真进程退出码。

## 时钟与复位的源码依据

| 边界 | 当前依据 | 本轮处理与保留事项 |
|---|---|---|
| SYS/PER/SLOW | `pulpissimo.sv` 分别实例化三个 `rstgen`，共同来自 `s_global_rst_n` | `--parent-reset-domains` 用 `input -clock` 标明三条输入的真实来源域；仍声明异步复位并保留三个独立域 |
| DFT | `pulpissimo.sv` 的 `s_dft_test_en`、`s_dft_cg_en` 均固定 0 | 新增可选生产模式视图，将对应两个输入 case 为 0 |
| JTAG | `pulp_soc` 的 `jtag_tck_i`、低有效 `jtag_trst_ni` | 保留独立时钟，补齐低有效异步复位声明 |
| I2S | 接收时钟经过内部发生器、软件配置与时钟选择 | 本轮不强行固定 CSR；默认内部供钟的完整模式约束尚待闭合 |
| Camera | `camera_if.sv` 的 `s_cam_clk_dft` 来自 camera 输入路径 | 保留未约束项；不能捏造板级时钟或随意关闭外设来消除错误 |

尤其要注意：以 `pulp_soc` 为分析顶层时，父级 `rstgen` 不在网表中。
大量从 `soc_rstn_synced_i` 出发的诊断必须先核对这个切割边界，不能
直接给每个 NPU 寄存器再加两级同步器。也不能在没有协议证据时批量豁免。

安装版 SpyGlass 的 `policies/clock/sgtcl/man/man1/input.1` 明确说明：
对复位端口施加 `input -clock` 时，复位规则把它视为已在指定域同步。
本轮只对父级确有对应 `rstgen` 的三个输入使用该约束，并保留
`reset -async`。它是父级连接契约，不是将复位恒置为释放状态，也不是
允许单独复位某个域。`soc_cluster_cdc_rst_ni` 没有据此强加来源域。

## 后续落成顺序

1. 依据本轮完整报告将每条错误归入具体路径，优先复位切割边界、I2S
   时钟选择和 ARM/STOP/ACK；工具类别统计不等于逐路径审查完成。
2. 已声明父级复位来源域；进一步扩大分析边界包含真实 `rstgen`，或用
   独立复位协议检查验证父级契约。逐条核对仍存在的 SYS 复位实际用于
   PER/SER 寄存器的路径。
3. 建立默认内部供钟模式的配置稳定性检查，再约束模式；保留外部供钟
   和失钟恢复独立视图。给计数快照增加冻结到 ACK 的动态断言及负向变异。
4. 新发现 RTL 缺陷先做最小复现，再修改并跑相关回归。最终扩展整机
   活跃出结果阶段的独立 SYS/PER 变频、批量消费、STOP 与恢复交叉。

本阶段不构成 FIFO/SoC CDC 签核；动态仿真不模拟模拟亚稳态，物理
Gray 偏斜、同步器布局与复位恢复/移除约束仍需单独验收。

此外，历史入口仍使用分析副本去除默认值输入端口以兼容工具；这部分
并不由本轮 SRAM 差分测试证明，受影响实例的连接审查仍须保留。
FE `kws_fe_log_quant.sv:78` 的 `FLAT_504` 部分逻辑求值警告也在
旧、新报告中均存在，不能把“无 SRAM 展开黑盒”理解为所有工具限制均已消除。

## 为什么自动推断会偏离实际父级

分析顶层是 `pulp_soc`，不是 `pulpissimo`。即使父级文件在filelist中，
以子模块为top展开时也不会自动把父级的驱动电路带进来。`reset -async`
只声明复位类型和极性，没有声明在哪个域同步释放。原报告把这个没有来源域
约束的输入标为PER；源码则显示 `pulpissimo.sv:300` 的 `i_rstgen_soc_clk`
使用SYS时钟驱动它。这里是分析边界信息缺失，不是硬件里的复位连线被改变。
不能凭报文进一步断言工具内部一定采用了“第一个使用者”等具体启发式。

2266条视图中，有2035条报文明确包含 `source primary input
pulp_soc.soc_rstn_synced_i`。补三条复位域约束还会改变其他路径和诊断归并，
所以最终148不能简单理解为只从2266中减掉2035。保留下来的5条Reset_sync02
涉及UART/I2S/HyperBus，说明真正跨来源域使用复位的路径仍在检查中。

## SRAM CDC 的处理思路与公开资料

RTL可推断RAM优先采用工具识别的存储建模，保留端口的时钟、使能、地址和读写
依赖；实体Macro则需核对供应商库或专门的CDC接口模型。对于双时钟RAM/FIFO，
阵列模型不能替代读写指针、同址冲突、empty/full、数据保持和复位协议验证。
已独立验证的复杂IP可使用带边界契约的分层抽象，但不能将未验证FIFO整块标安全。

公开资料支持这种分层、依赖约束的方向：

- [Synopsys CDC方法说明](https://www.synopsys.com/blogs/chip-design/what-is-clock-domain-crossing.html)：自底向上的块级验证、抽象模型及上层集成检查。
- [Synopsys VC SpyGlass CDC产品说明](https://www.synopsys.com/verification/static-and-formal-verification/vc-spyglass/vc-spyglass-cdc.html)：时钟/复位信息依赖约束，支持分层抽象。
- [AMD report_cdc说明](https://docs.amd.com/r/en-US/ug835-vivado-tcl-commands/report_cdc)：时钟和I/O约束决定检查覆盖；不能用未约束路径少报错证明安全。

具体 `handlememory`、`mthresh` 和复位 `input -clock` 语义采用服务器安装版
SpyGlass X-2025.06-SP2官方man文档核实，未照搬其他工具/版本的命令。
