# FE 功能基线与资源/时序优化记录

日期：2026-10-13。本文随本轮 FE 工作更新；正在运行的测试不计为通过。不同快照的结果分开列出，不能拼成同一 RTL 版本的完整验收。

最终冻结版生产指纹为`40a793e240b3eaa1096c378784c12f3848292b08b5a272e438a6e2380ca18b35`，已于本地时间20:05完成当前32-suite全矩阵闭环。该版包含单scratch、共享乘法、PCM ring独立流式入口、控制路径优化和无损log分段表；原预载入口保留，未更改并行UVM或NPU RTL。

## 最终验收摘要

- 功能：32类suite×seed1/7，64个唯一逻辑测试对、76次物理正向运行及27个指定checker反向检查全部PASS。14次workspace进程各自有初始reset；取消/恢复对内部及额外桥接序列不reset，不能称所有场次连续无复位。
- 证据：完整回归`build/kws-fe-regression-20261013-174031-841156/report.json`，独立审计`build/kws-fe-regression-audit-20261013-200541-292692/report.json`，完整闭环`build/kws-fe-closure-20261013-200543-637292/report.json`。闭环明确`closure_scope=current`、`production_matches_current_workspace=true`、`full_current_validation_matrix=true`，没有混用旧快照；运行期间受监控源码没有变化。
- 数值：覆盖真实PCM→4040个INT8特征、共享工作区中途取消后完整恢复，以及预载FE→共享内存→NPU logits链路。流式顶层另有全部字节、事务所有权及末B规则验收；不是stream顶层直连NPU的一条集成case，也不构成重新评估识别率或新增UVM覆盖。
- 流式顶层早期PPA：4910 Slice LUT、5279 FF、4 DSP、4 RAMB36＋5 RAMB18（6.5等效块）；内部setup +0.172ns、全局−0.143ns，内部hold +0.090ns、全局−0.197ns。仅为10ns约束下的未布局FPGA估计，不称ASIC时序签核；无MCP/false-path。见`build/kws-fe-sta/20261013-173601-01becd0c/summary.json`。

历史基线177195的24-suite完整闭环、64bcc控制版的8-suite部分闭环及全部中间失败记录均保留。下文按实施顺序记录当时的候选、待办和后续验收，历史段落不覆盖上述最终状态。

## 范围与不变项

本轮只修改 FE RTL、FE 独立 SV 测试、脚本、约束和文档，不修改并行 UVM 环境及已有 NPU 设计。FE→NPU 链路测试只读实例化已有 NPU RTL，不代表新增 UVM 覆盖。

固定使用 `hw_qat_e2e_w8a8/deploy_best.pth`，SHA256 为 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。不重训、不换 checkpoint、不改量化系数、查表内容、RNE/饱和或错误优先级；不增加硬件 watchdog/checksum。原接口仍是独立 FE AXI-Lite 控制、AXI64 读 PCM/写特征；未实现统一 FE+NPU START，也未共享 NPU NFU。

一个完整任务仍为 16000 PCM16 样本 → 101 帧，每帧依次执行加窗、FFT512、POWER257、493 项稀疏 Mel、40 个 log/requant，输出 4040 个 time-major INT8 字节。成功时退休 505 个算子；FEATURE_VALID 要等最后一笔 AXI B 成功后才发布。

详细规则见 [资源/时序合同](../spec/frontend/kws_fe_resource_timing_contract.md)；模块索引见 [FE README](../rtl/v1/frontend/README.md)。数值与接口原始依据仍为 G2-A～G3-C 合同，历史报告保留原日期和原测试结论。

## 已实施的结构调整

| 调整 | 改动目的及边界 |
|---|---|
| PCM/工作区同步 RAM 模板 | 数据数组与读寄存器不带异步复位，事务 valid/tag/error 仍按原规则复位。使原本无法正常推断的 PCM 存储可综合成 RAM；不清除已写数据，不新增响应周期。 |
| 共享乘法器 | 加窗、FFT、POWER/Mel、log 四个串行客户端共享一套四级、II=1 的 mul32。owner 随 tag 返回，最多四笔在途；soft ABORT 排空，不撤销已接受乘法。保留独立模式作比较。 |
| Mel 累加器 RAM | 40×64 寄存器数组改为单口同步 RAM，借用已有 CLEAR/ACC_READ/COMMIT/NEXT/WAIT_WRITE 状态完成读写与预取；493 项顺序、首错顺序、周期均不变。LUT/FF 的大幅下降主要是存储映射变化，不是取消了 2560 位数据。 |
| 响应 owner 寄存 | 请求接受时锁存逻辑 bank one-hot，响应 data/tag/error 用固定 owner 并行选择，背压中改变下一请求 bank 不会串路由。 |
| 加窗 AGU | 用 14 位反射地址计数器和方向位替代每拍从有符号坐标计算反射地址。480 个读取及 32 个 padding 地址均保持原值，不新增流水周期。 |
| Mel RAM 控制/数据分离 | 同拍 ABORT 只禁止 RAM enable/write，不经过 64 位 RAM 写数据选择。保留取消同拍生效及 ABORT=X 时不访问 RAM 的行为。 |
| 工作区生命周期复用 | FFT bank 0 与 POWER 共用 A；FFT bank 1 与 Mel 输出共用 B；feature 独立。逻辑边界仍是 512/512/257/40/4040，越界写不会落入物理别名。 |
| log ROM 同步读取 | 两个查表数据寄存器移到纯 posedge 读过程，使用原来的 ROM 状态和 guard，保持正常/非法 21/2 周期。两个 seed 均覆盖全部4096索引，综合确认推断了同步 ROM。 |
| FFT 临时寄存器复用 | 在单事务 butterfly 内，用两只64位 work 寄存器承接原 numerator→magnitude→round→sign 四阶段。保留位宽、全部状态及15周期延迟；ADD 显式 signed。 |
| 单 scratch 原位映射 | FFT 每对先消费两个读响应再写同址，且同级地址对不重叠；POWER逐bin原位覆盖，Mel493项全部读完才输出，feature独立。只改顶层物理映射，不改叶级双逻辑bank接口、算子周期或同拍ABORT。保留双scratch/私有bank比较模式。 |
| 取消控制与私有数据解耦 | FFT NEXT的52位临时索引递推、FFT两操作数及POWER/Mel、LOG读响应数据捕获，不再经过长ABORT判断；状态、错误优先级和所有有效请求仍由原判断控制。取消/错误时可能锁存无效内部数据，但不会触发算术或写请求，新任务先重写再使用。 |

工作区复用不依赖“旧内容恰好没被覆盖”：FRAME 完整写 A，9 级 FFT 结束于 B；POWER 读 B 写 A；Mel 读完 A 的全部项后才写 B；LOG 最后读 B。下一帧及新任务都从完整初始化开始。复用前 scratch 为 84544 位，复用后 65536 位，减少 19008 位，即 2376 字节；PCM、feature 和内部 Mel 累加器不包含在这项差值中。

进一步的单scratch模式将A/B也合并：scratch为32768位，相对最初私有存储共减少51776位（6472字节）。FFT仍保留逻辑bank交换，物理数据在原地址更新；下一帧完整重写512字，取消后也不允许从中途算子恢复。该模式必须同时通过“消费完成前禁止覆盖”的独立单元和真实任务观察器，不能仅凭理论容量和最终PASS marker验收。

## 早期综合/时序对比

统一使用 Vivado 2021.1、`xc7a100tcsg324-1`、10ns 时钟、setup uncertainty 0.2ns；顶层暂定 input max/min=2/0.2ns、output max/min=2/−0.2ns。未添加 false path 或 multicycle path。下面是 AXI-Lite FE 顶层，LUT 为实际 Slice LUT 数，不是重复累计的原语数量。

| 版本 | Slice LUT | FF | DSP | RAMB36 / RAMB18 | 全局 setup WNS(ns) | 内部 setup WNS(ns) |
|---|---:|---:|---:|---:|---:|---:|
| 同步 RAM 基线 | 7680 | 8850 | 15 | 13 / 1 | −0.785 | −0.281 |
| 共享 mul32 | 7572 | 8433 | 4 | 13 / 1 | −0.232 | +0.122 |
| 加上 Mel RAM | 5967 | 5791 | 4 | 14 / 1 | −0.352 | +0.155 |
| 加上响应 owner 寄存 | 5923 | 5802 | 4 | 14 / 1 | −0.321 | −0.315 |
| 加上 AGU | 5927 | 5800 | 4 | 14 / 1 | −0.320 | −0.313 |
| 加上 X-safe RAM enable 分离 | 5917 | 5800 | 4 | 14 / 1 | −0.145 | −0.145 |
| 加上工作区复用 | 5843 | 5707 | 4 | 12 / 1 | +0.255 | +0.687 |
| 加上同步 log ROM | 4718 | 5578 | 4 | 14 / 3 | +0.255 | +0.684 |
| 加上 FFT work 寄存器复用（双scratch） | 4849 | 5222 | 4 | 14 / 3 | +0.253 | +0.684 |
| 加上单scratch | 4783 | 5174 | 4 | 13 / 3 | +0.664 | +0.686 |
| 加上取消控制/私有数据解耦（177195冻结基线，功能矩阵已验收） | 4771 | 5175 | 4 | 13 / 3 | +0.710 | +0.726 |

工作区复用版相对可综合的同步 RAM 基线：LUT 减少约 23.9%，FF 减少约 35.5%，DSP 从 15 降到 4；RAM 需分别看 PCM、scratch、Mel 累加器和 ROM 的映射，不能只看一个总数。与复用前相邻版本相比，实际少用 2 个 RAMB36。

双scratch最终版本相对该基线：LUT 减少约36.9%，FF 减少约41.0%，DSP 15→4。同步 log ROM 是 LUT/FF 换显式 ROM 存储，增加2个RAMB36和2个RAMB18，不能说存储面积消失。FFT work 复用另减少356个FF，但增加131个顶层LUT；local FFT 数据路径余量从3.883ns降至2.862ns，仍高于local内部路径最差2.334ns，因此保留这一资源权衡。其局部logic/估算route从2.140/3.737ns变为3.934/2.964ns，不声称每条路径均缩短。

单scratch再实际减少1个RAMB36、66个LUT、48个FF；相对同步RAM基线总计LUT约−37.7%、FF约−41.5%。该轮内部最差数据路径为8.473ns（logic1.765ns、估算route6.708ns），内部余量+.686ns与之前+.684ns基本相同；全局setup+.664ns改善也仍是未布局估计，不能当作ASIC性能承诺。

177195历史控制/数据解耦版为4771 LUT、5175 FF、4 DSP，相对同步RAM基线约−37.9% LUT、−41.5% FF。内部最差转到AXI-Lite ABORT→Mel系数寄存器，8.433ns（logic1.765ns、估算route6.668ns），内部setup+.726ns。增益不大，不宣称跨工艺Fmax改善。独立local综合从3779/4561变为3814/4565 LUT/FF，内部余量仍2.334ns、全局从1.300降至1.079ns；不同OOC边界的映射不能混加或只报告有利项。

这些不是每一步单调改善的曲线。响应 mux 缩短后，最差路径转到 AXI-Lite 同拍 ABORT→Mel RAM 数据；去掉这条数据门控后，又转到 transport 打包寄存器。工作区复用阶段的内部最差变成AXI-Lite ABORT→FFT计数器控制；双scratch为8.475ns，单scratch为8.473ns，其中约79%是未布局的路由估计。最后的控制/数据解耦再把瓶颈移到Mel系数寄存器。暂不为了已非最差的pack数据路径再增加AXI payload改动。

local FE 的 AGU 原最差链从“有符号坐标→反射地址→PCM RAM EN”移走，内部 setup WNS 从 +1.945ns 提高到 +2.334ns。初始化帧地址运算留在已有命令接受边沿；没有用多周期约束掩盖它。

限制：本轮是 FPGA **综合后、未布局布线**的架构比较，不是100MHz ASIC签核，也不是FPGA routed closure。当前local/axil全局hold分别仍为−0.389/−0.197ns（暂定I/O边界），内部hold保持非负；HD.CLK_SRC等原警告完整保留。不会通过排除reset/flush路径来美化结果。当前local全局/internal setup为+1.079/+2.334ns，axil为+0.710/+0.726ns，setup违例均为0，但axil仍有279个全局hold违例端点，不称时序闭合。

可复查的测量目录均在 `build/kws-fe-sta/`：

| 版本 | 目录 |
|---|---|
| 同步 RAM 基线 | `20261013-000956-1f82eb1e` |
| 共享 mul32 | `20261013-002445-b5574549` |
| Mel RAM | `20261013-003105-ec86c511` |
| 响应 owner | `20261013-003819-81ec6fe4` |
| AGU | local：`20261013-004218-669a5a66`；axil 同快照重试：`20261013-004803-agu-retry` |
| X-safe RAM enable | `20261013-005100-xsafe-gate` |
| 工作区复用 | `20261013-005900-workspace-alias` |
| 同步 log ROM | `20261013-010453-125afed6` |
| FFT work 寄存器复用 | `20261013-011217-615cc6f7` |
| 单scratch | `20261013-014355-caca6046` |
| FFT NEXT索引解耦试测 | `20261013-122147-45b6bb65` |
| 当前控制/私有数据解耦 | `20261013-122516-7289132f` |
| 未保留的Mel LOOKUP/FRAME结果提取试验 | `20261013-123047-2b9dc481` |

初始 PCM RAM 无法推断的综合失败、一次 Tcl 选项失败及 AGU axil 安装文件读取瞬态失败均保留；后者在原冻结源码上重试通过，不是修改 RTL 后才通过。dry-run 快照不算实际测量。

单scratch首尝试`014155-4e4af5a8`也遇到安装文件`retarget_vhdl.tcl`读取失败；`014355`在相同26份源码/脚本/约束上重试完成，不归因为RTL语法修复。26份manifest文件及filelist均与当时的快照、待验收源码逐一核对；当前后续版本应使用`122516`。

后续`122147`只用于观察FFT索引路径移出后的瓶颈；该中间试验的四态条件写法后来恢复为原嵌套分支，不能把它当作当前精确源码证据。`122516`包含最终保留的三处读响应捕获提取。再尝试提取Mel LOOKUP和加窗结果/补零数据后，`123047`虽少6 LUT，内部setup反而从+.726降至+.615ns，故撤回这两处；未改变约束。撤回后26份当前源码/脚本/约束与`122516`manifest全部hash一致。当前全局hold仍−.197ns、279个违例端点，内部hold+.090ns，仍不称时序闭合。

## 功能证据与覆盖边界

所有新回归由 `run_kws_fe_regression.py` 先复制并校验 RTL/include/TB、固定数值 fixture、运行脚本，再进行 XSim 编译与测试。保存完整工具版本、命令、日志 hash、确切计数和负例。独立 auditor 重新读取验证；工作目录后来被其他 agent 修改，不会改变已经测试的快照。

已完成并通过独立审计的主要优化证据：

| 快照报告（均位于 `build/kws-fe-regression-日期时间/`） | 已完成内容 |
|---|---|
| `20261013-002521-212331` | 共享乘法配置：job/tail/FE→NPU chain，各 seed 1/7；3 个 checker 负例。每个完整 job 1134836 次乘法请求/响应、pending=0；链路逐字节核对真实 FE 特征与 NPU logits。 |
| `20261013-002724-502632` | Mel RAM：power_mel、pcm_int8、算术、存储、butterfly、energy、log、frame，各 seed 1/7，共 16 次。 |
| `20261013-003256-146644` | Mel RAM 定向单元、完整 job、真实 tail，各 seed 1/7，加两个负例。 |
| `20261013-003929-394567` | 私有 bank 路由定向单元与真实 tail，各 seed 1/7，加两个负例。 |
| `20261013-004416-886843` | 新 AGU 运行原完整非零加窗回归，两个 seed；每次 1235 个 frame 检查，保留 abort/flush/error 与全部精确事务数。 |
| `20261013-004943-245917` | 最终 X-safe Mel RAM gate：两个 seed，加负例；每次 56 个 X-ABORT enable 抑制探针。 |
| `20261013-010359-873086` | 共享 workspace 单元和新 AGU 定向单元，各 seed 1/7，两个 checker 负例。 |
| `20261013-005328-391208` | 工作区复用默认配置：axi_full、tail、chain、axi_transport、csr、transport、bank_route，各seed1/7，14次正例、5个checker负例均完成；这是同步log ROM/FFT work复用之前的快照，不合入最终同版本验收。 |
| `20261013-011122-353803` | 最终 butterfly/FFT/log：各seed1/7；两checker负例。每seed6156个butterfly、267帧FFT、25866个log向量，全计数/延迟保持。独立审计`011646-550399`。 |

对应独立审计见 `build/kws-fe-regression-audit-20261013-003718-073816`、`005127-508918`、`010130-218134`、`010641-238310`。更早的初始 baseline 回归和审计仍保留在 build，不将重复运行次数当作新增覆盖率。

`20261013-013619-167660` 使用加强后的审计器重新验收 `011122`、`000149` 和 `005328`，均通过。

新的专用检查包括：

- 共享乘法：213 次接受、205 次完成、8 次 flush/reset 取消；四客户端、四笔在途、同拍替换、非法 owner 诊断及 checker 负例。
- Mel RAM：52 次启动，30 次成功、8 次取消、12 次错误、2 次 flush；最后一项提交与 band0 预取边界、band0/38/39 输出、同拍错误+ABORT、全零后继作业。56 个 X-ABORT 探针只检查访问门控，不冒充完整 X-propagation 验证。
- workspace alias：32814 次接受、32800 次完成、14 次 reset/flush 取消；28 个错误、17 个非法写、三次 token-valued 生命周期、物理影子存储与 feature 交接。它是 mock producer + 真实 router/RAM，**不是 FE 数值运算测试**。
- AGU：51712 个地址、27 个非法帧、4 个反射转向、2 次 ABORT、2 次 flush、4 次完整恢复；原数值 window 回归另行保留。
- 真实 tail：完整输出 4040 字节之后，对齐最后 OKAY B 与 ABORT 时取消优先；对齐 SLVERR B 与 ABORT 时首错优先；然后不复位直接成功并拒绝晚到 ABORT。

完整 shared-mul 与 Mel-RAM job 回归的 seed1/7 总仿真时间分别保持 447327700ns / 447372460ns，背压计数保持 1117507 / 1119253。这里是含五次完整任务及异常刺激的整场 TB 时间，不是单任务延迟，更不是时序签核。真实 tail 每任务约 820 万 cycle，优化前后同 seed 完全一致。

## 本轮发现并处理的验证问题

新增 AGU TB 最初在错误位置取消。无 FE RTL 的最小复现表明 XSim 2021.1 会跳过该直接嵌套三目条件的 while；改为显式 sampled target predicate，并在退出后独立检查目标命中。没有减小原检查数量或放宽判定。最小复现保存在 `build/fe-agu-while-diagnostic-20261013/`。

共享 workspace TB 初次虽然打出 PASS marker，但加载两词 `energy_counts.mem` 到单词数组产生 WARNING；runner 正确拒收。将 TB 数组与两词固定 fixture 对齐，精确检查 232/1609 后，两 seed 与负例才获验收。原失败报告 `20261013-010041-184313` 保留，不记为通过。

代码复查另外指出：原真实 AXI 测试只在 DMA 阶段取消；local job 的计算途中取消使用独立外部 bank；workspace alias 单元又使用 mock producer。因此这些旧结果不能代表“默认共享 SRAM 下真实算子中途取消后恢复”。已增加真实顶层五算子各一次部分写后 ABORT、随后不 reset/flush 完整新任务的回归；双scratch矩阵已经完成，单scratch另行验收。

第二轮交叉审查又补充“FFT已接受4笔共享乘法、尚未返回时的soft ABORT”。正式恢复矩阵共6例，每例重新通过AXI加载全部PCM并完成不同输入；输入8/9交替，4040个golden特征中4000个字节不同，增强旧数据残留检测。每seed的六例总量为24240个正确特征字节、6610403笔local请求/响应、6842076笔乘法请求/响应；未跑完前不计完成。

`20261013-010449-971700`的log/pcm_int8两seed及job seed1通过，但job seed7在第四次完整恢复后发生XSim engine-not-responding、exit3，因此整份报告为FAIL，不计为完成的矩阵。同一时段一次新PowerShell启动报OutOfMemory，两个长chain进程私有内存各约8GiB。这是资源压力线索，不足以证明XSim异常的唯一原因或内存泄漏。按Vivado工作流程保留日志、减少FE并发，未终止并行UVM进程，也未更改系统安全/网络设置。最终冻结版本将重新验收完整job。

证据审计交叉检查发现，旧auditor可能接受“seed7借用seed1的run和stage日志”这一纯内存变异；真实报告并未发生该复用。现已要求report内唯一日志、run/stage一对一、实际XSim启动行与命令中的suite/seed/injection一致，并核对三种工具版本、compile源码清单和elaboration身份。进一步补齐递归include依赖集合检查，防止漏记实际编译的checker。该轮14个纯Python测试全部通过，包含30条身份变异和9条include变异反例；它们是审计逻辑测试，不算新增RTL测试次数。

## 历史验收过程（当时待办以最终闭环为准）

1. 双scratch其余15项单元/协议suite：`20261013-012419-380090`，30次正例及6个负例PASS，独立审计`014154-802792`通过。
2. 双scratch真实workspace中途ABORT→完整任务恢复6例矩阵及job/AXI/tail/chain均已完成：`20261013-012628-008301`，10次正例、4个checker负例PASS。
3. 与`011122-353803`和第1组合并历史验收。三组生产指纹为`9fc92db59535d3668fd7e032dbd4c60b636ea78c66e9ed00d7c76972ea2b5abf`，目标23项suite×2seed、12个checker负例；不会当作当前单scratch通过。
4. 取消控制解耦前的单scratch生产指纹为`706b287a716686ac4c9071213a9db3563f2717d0c484905ef90489589e49c06d`。新增单元`workspace_inplace`、真实事务lifetime observer和两个checker负例种类；它的结果不自动计入当前`177195…`版本。
5. 单scratch工作区专项：`20261013-014829-368419`，4次正例及3个负例PASS，独立审计`015806-956221`；真实AXI：`015410-511166`，2次PASS，审计`020149-695176`。AXI的seed1/7整场仿真时间分别164105380/164105420ns，各通道背压计数与旧双scratch相同；这是TB总时间，不是单次任务延迟。
6. 单scratch其余17项单元/协议suite：`015145-137772`，34次正例及7个负例已完成PASS；完整job/tail/chain组`121757-715070`于北京时间12:49完成，6次正例及3个checker负例PASS，待独立审计。这组仍为`706b…`生产快照，报告明确记录运行期间工作目录的三份RTL及runner变化；不可转计到`177195…`候选。
7. 当前`177195…`最终目标仍为24项suite×2seed、15个checker负例；workspace分批使实际正例进程数为60，而逻辑suite/seed对数为48。额外的5个FFT NEXT取消、4个FRAME padding NEXT取消及10个异常读数据X-poison场景均需严格验收；不把新增marker或尚未运行的测试算成PASS。

第3项历史闭环已实际保存为 `build/kws-fe-closure-20261013-130823-032260/report.json`：46个唯一suite/seed正例、12个checker负例，`closure_scope=historical`、`production_matches_current_workspace=false`、`full_current_validation_matrix=false`。第6项`121757`的独立审计为`build/kws-fe-regression-audit-20261013-130831-291483/report.json`，已PASS。

完整回归 `build/kws-fe-regression-20261013-130756-505402/report.json` 已于本地时间14:18前完成PASS：24类suite×seed1/7，共48个唯一suite/seed对、60次物理正向运行、15类checker反向运行。独立审计 `build/kws-fe-regression-audit-20261013-141845-317151/report.json` 与闭环 `build/kws-fe-closure-20261013-141846-905859/report.json` 均PASS；闭环保存时为 `closure_scope=current`、`production_matches_current_workspace=true`、`full_current_validation_matrix=true`，生产指纹为177195。包括真实PCM→4040特征→NPU logits、完整job及所有新的NEXT/read-poison能力。

闭环前重新核对STA `122516-7289132f` 的26份源码/脚本/约束，hash差异为0。后续增加ring候选会改变生产文件集合，届时177195报告是保留的已验收基线，不能自动转称新候选全矩阵通过。此前尝试`130247-326734`因Windows batch命令行过长而在编译启动处失败，没有RTL仿真结果；该记录保留。runner已改为带hash及有序源码清单的`xvlog --file compile_sources.f`，实际70/70源码编译冒烟通过，清单/路径/选项注入/顺序/完整include闭包等审计门禁和覆盖版本门禁共24项Python单测通过。此修复不改UVM runner或生产RTL。

单scratch取消恢复矩阵已按资源有界的正式分批模式通过：每seed六个独立case进程，每个进程保留完整“取消→排空→不同输入101帧恢复”，中间零reset/flush；另运行POWER取消恢复→FFT四乘法在途取消恢复的连续bridge。共14次正向初始reset；六批之间各有初始reset，不能称十二job连续运行。bridge只证明所选四job历史，不扩大成所有跨case组合。全部case/bridge的golden、精确事务计数及lifetime门禁均通过。

## 下一阶段：PCM环形缓存候选

方案见 `spec/frontend/kws_fe_pcm_ring_design.md`。177195基线闭环后实施独立ring RTL，当前单元已验收，但尚未取得完整流式FE通过证据。保留默认local预装载/跨START重用模式，增加独立AXI流模式及1024×16 ring；正常AXI突发形状、计数、首错、missing-RLAST、最后B发布规则不变。重点不是直接缩小RAM数组，而是保留绝对地址/generation所有权，区分DMA验证和计算结果提交，并解决取消时FRAME等待未来PCM的排空问题。

容量模型已检查512种页内起址×101帧；1024全部通过，512有448种起址会在粗粒度释放/整突发预留下死锁，精确对齐最小充分容量540。主线程复跑证据 `build/kws-fe-pcm-ring-capacity-20261013-130603-573729/report.json` 明确 `model_passed=true, rtl_passed=null`；它不是新RTL或数值golden的验收。当前冻结版完整功能通过之前，不切换或改写生产数据通路。

读侧提交/所有权模型先通过主线程及独立复查：`build/kws-fe-stream-commit-model-20261013-132530-684213/report.json`，36项测试方法、100个显式场景行；再补齐pre-START service诊断、真实core排空提交边界与held response，当前 `build/kws-fe-stream-commit-model-20261013-140405-934624/report.json` 为43项方法、128个场景行PASS。它把早期core错误、DMA验证完成、ABORT、poison尾包、结果确认和core排空分别建模。复查修复了模型接受“core terminal与新sample offer同组”这一非法组合，并确认最后PCM测试确实命中未关闭read owner的拒绝条件。模型只许可成功feature handoff，不模拟505 W/最终B，也不算RTL数值或时序证据；旧sticky诊断在新begin附近的arming隔离仍是调用者前提，尚需RTL验证。

当前ring前瞻floor版回归`143022-647827`及独立审计`143124-875167`已PASS，两个seed各两代同epoch完整profile及全部错误/取消/仲裁边界，两类精确checker负例均命中。对应STA`143125-4b73efa2`为167 LUT/96 FF/2 RAMB18，内部setup +3.169ns；旧16000×16 store为8 RAMB36＋1 RAMB18，候选1024×16 ring为2 RAMB18。ring内部链相对初版缩短，但全局I/O setup从+.860降至+.147ns，全局hold仍−.389ns；必须等待完整集成比较，不能把存储位数降低直接等同ASIC面积节省。

local新增`STREAM_PCM=0`可选端口、旧实例显式tie-off后的兼容回归`143544-410880`已PASS：job/axi_transport/csr/transport各seed1/7，8次正向、1类CSR负例；独立审计`145226-108372`通过。旧job每seed5次完整任务和20200个feature字节，以及原abort/error/flush/reset计数和周期保持。新local流模式另在`145239-344715`通过seed1/7与一个feature负例，审计`150745-297392`通过：每seed四次完整wave8/9/8/9任务，16160个feature逐字节写入比对和读回，保留POWER/Mel中间数值核对、257点启动、满缓存、future请求取消、同epoch恢复及flush/reset恢复。使用外部私有SRAM，不能冒称新stream AXI single-scratch已经验收。新增stream controller及两个wrapper保持独立入口，未切换默认部署，也未触碰并行UVM。

local层面的同约束资源/时序测量：旧预装载target `150801-29a6f031/reports/local`完成；流模式 `151053-a300662b/reports/local_stream`完成，18份RTL/include与145239功能快照hash一致。预装载为3814 LUT/4565 FF/4 DSP/11 RAMB36＋3 RAMB18；流模式3920 LUT/4612 FF/4 DSP/3 RAMB36＋4 RAMB18。增加106 LUT/47 FF，RAMB36等效块12.5→5（减少60%，仅local，不含外部工作区/feature）。层次报告确认旧sample_store消失，ring仅2 RAMB18。内部setup +2.334→+2.385ns近似不变；全局setup +1.079→+.799ns略差，最差为flush→begin_ready。全局hold仍−.389ns、流模式1049个失败端点，内部hold+.090ns；0 latch/blackbox，不称布局或ASIC签核。

150801整轮summary保留failed：其中流模式因Windows batch参数传递导致Tcl参数个数检查退出，未开始综合；改用无等号selector并在Tcl内恢复明确`STREAM_PCM=1`后，151053完成。此为脚本修复，不是RTL修复，未改变约束或隐藏警告。完整AXI流模式的功能与映射仍须后续独立验收。

完整AXI-Lite顶层资源/时序比较 `152010-154a0493` 已实际完成：旧4771 LUT/5175 FF/4 DSP/13 RAMB36＋3 RAMB18；stream候选4906 LUT/5229 FF/4 DSP/5 RAMB36＋4 RAMB18。完整顶层RAMB36等效14.5→7（−51.7%），增加135 LUT/54 FF；并非ASIC面积实测。候选全局及内部setup均−2.625ns，明显差于旧+.710/+.726ns：read_words_q→read_index_q/CE为12.139ns、17级，logic5.078ns/估算route7.061ns。全局hold两者−.197ns、内部+.090ns，未加例外。此时完整真实stream AXI数值任务尚未跑完，因此存储收益与时序问题分别如实记录；下一轮先完成候选功能资格，再切割控制链。

诊断和早退控制分项 `151747-035463` 已完成四次正向、三个精确反向检查，独立审计 `152830-854067` 通过。真实local无force注入非法PCM，分别覆盖pre-START、START同拍、自然future等待中的内部故障与下一同epochhost ABORT，正确区分status2/1并排空；未注入shared-mul sticky。新AXIL早退控制覆盖preflight/held AR/missing-RLAST/foreign RLAST、结果ACK与owner分离、IRQ/配置锁/common清除。该组零完整AXI数值job，不借作完整流式顶层通过证据。

真实stream AXI single-scratch组 `152925-816720` 已完成：两个seed各正常wave8→9两任务、取消wave8→同epoch完整wave9恢复，四次正向/三次指定checker负例PASS；独立审计 `155205-941224` 已通过。正常模式每seed8080字节、AR501/R8000/PCM32000、local2192710/mul2269672；取消恢复每seed4040字节、AR256/R4081/PCM16260、local1107566/mul1146428。实际workspace lifetime、整体burst容量预留及R末尾lane保留、future请求取消/zero终止、最后B延后均检查。详细计数与报告身份见ring设计说明。完整AXIL尾部与59子检查controller矩阵仍待执行；不扩大为新stream全矩阵或时序闭合。

首版stream controller异常与真实AXIL尾部组 `155429-258554` 四正向/两反向PASS，独立审计 `160545-216316` 通过。每seed控制器42组59子检查；真实tail三次完整任务/12120字节、303 release、local3289065/mul3404508守恒，覆盖最后OKAY B＋ABORT、最后错误B＋ABORT及无reset成功后继。首次TB的full事件误用了上一generation元数据，在`155145`失败后补本代BEGIN/PCM资格再通过，未改RTL或预期值。当前controller又增加独立长度预计算寄存器（SHA feafe70c…55ada），是尚待重新验证的新候选，不能借首版787f00dc的结果称当前全矩阵PASS。

长度预计算版（controller feafe70c）随后在 `160545-838230` 完成stream_transport/stream_control各seed1/7、四正向/两负例，审计 `160733-240250` 通过。59子检查的精确计数、两个seed的9909270/9913950ns总仿真时间保持。对应STA `160733-4521b43c` 为4923 LUT/5244 FF/4 DSP/7 RAMB36等效块；全局setup从−2.625改善至−1.507ns，内部至−1.081ns，代价17 LUT/15 FF。全局hold−.197ns、内部+.090ns；仍未闭合。最差端点转到64-bit写回pack清零，因此下一项仅解耦该私有数据存储的取消控制，并补错误X数据及零WSTRB/WDATA动态断言。当前数值全矩阵还未重新验收，不借用首版不同controller hash的通过结果。

写回pack解耦候选（controller SHA `936aa50f36b17f888bebd19605cc6f19c5cdeafcf3554db00160942343d20181`）控制专项 `162559-254322` 四正向/两负例PASS，独立审计 `162952-976296` 通过。mock扩至60子检查：既有AW后的byte8和byte15分别携带X错误数据，检查15拍零strobe排空的WDATA始终全零（包括stall），旧有效W稳定与全部计数保持；追加`stream_transport_pack_x_v2`能力，不能由旧59-case报告借领。主线程独立复跑54项证据工具Python测试PASS，此数不是RTL覆盖。

对应综合 `162308-77b508f9` 为4913 LUT/5244 FF/4 DSP/7 RAMB36等效块，相比长度预计算版减少10 LUT、FF/RAM不变。pack清零路径退出最差端点，但全局setup为−1.626ns、内部−1.202ns，分别比前版差.119/.121ns；因此不能称整体时序已改善。新最差是adapter/wdata[29]→CSR ABORT合法性→POWER/Mel index_q/R，10.361ns/13级、估算route占78.18%。全局hold仍−.197ns、内部+.090ns。下一试验缩短共用的same-edge ABORT译码，而非加周期或时序例外；真实数值全矩阵须在最终保留版本统一重跑。

CSR专用ABORT译码候选（CSR SHA `892350ebb5f30fe9f88a827cbafdc12b708895f894cb31deaf26ff0400c40851`）综合 `163125-3e45b3ca` 完成：4907 LUT/5250 FF/4 DSP/7 RAMB36等效块，global/internal setup均−.930ns、hold−.197/+.090ns；setup失败端点245→22。与pack版相比少6 LUT、多6个映射FF，源码未新增时序级。ABORT不再依赖无关START/CLEAR/其它寄存器的通用错误树，通用CSR响应逻辑保持。最差仍为AXIL数据→POWER/Mel index/R，10.089ns/12级。这一条目仅记录综合结果；针对旧表达式的组合四态等价探针及真实末B/ABORT回归仍须完成。

POWER/Mel私有索引解耦（PM SHA `451c98c9cec81f5796980d3893fa2f57ad0976644f2b371e1679c7ef125c2c19`）综合 `163707-179158c5` 将global setup改善到−.502ns、internal−.276ns；最差内部转为read_left_cap捕获中的ready控制。接着仅让lane0/1私有预测在stall期间反复算稳定值，真正PCM握手/状态/计数不变（controller SHA `912ff739eed5f3101430f660ed99f31f652cf7845356c134031d43e542a86fbe`）。综合 `164046-37acd9fb` 为4898 LUT/5247 FF/4 DSP/5 RAMB36＋4 RAMB18；内部setup +.172ns、global−.143ns，hold内部+.090ns/global−.197ns。最差内部为AXIL strobe→write_remaining/S，8.987ns/10级；全局为reset→ring PCM RAM enable，8.389ns。仍为未布局FPGA估计，未添加例外，也不称时序签核。上述三个组合候选的增强CSR/PM/transport控制专项与真实PCM数值回归尚须统一验收。

当前控制/算子增强专项 `164838-208964` 已完成：csr、power_mel、mel_ram、stream_transport、stream_control各seed1/7，10次正向、5个精确checker负例PASS。主线程独立审计 `165837-237172` 与五suite部分闭环 `170048-704271` 通过；该闭环明确不是完整32-suite验收。CSR每seed三个自然状态各896组四态组合样本，共2688组，新旧abort_cmd/abort_o一致，clock停住期间无新增事务；这不是未知AXI信号容错或穷尽形式证明。PM每seed232个链式frame、241次POWER/261次Mel成功、13次取消、72377次golden读回；新增NEXT255/256严格验证已完成512/514事务、256/257写及两次非零恢复。60子检查stream控制同时通过lane0/lane1背压和原owned ARLEN保持。

首次独立审计因新增CSR/PM路径检查没有规范化Windows manifest中的反斜杠而拒收；修复仅涉及auditor/tests，不改RTL、TB或已保存报告。当前与两份历史真实报告再审计均PASS，Python57/57单测通过。不能将这次证据工具格式错误计为RTL功能失败。真实stream AXI/取消恢复/AXIL末B组 `165826-685497` 已启动，未完成前不计通过。

该真实组随后完成6次正向/4个指定反向PASS，独立审计 `172247-126690` 通过；与164838合并的八suite部分闭环 `172248-668962` 为16正向/9反向，生产指纹64bcc，保存时匹配工作目录，但明确不是32-suite完整矩阵。6场正向的40对FE marker与首版152925/155429逐行相同，对应冻结TB相同，整场仿真结束时刻差值均0；tail六个逐job周期也完全相同。AXI/abort没有独立逐job周期字段，不扩大该对比结论。真实数值/背压/生命周期/事务守恒与指定checker负例均通过，控制时序优化未增加已观测的任务周期。

## 无损 log 表压缩（已通过最终冻结版全矩阵）

独立草案保存在 `build/fe-log-lossless-design-20261013/kws_fe_log_quant_candidate.sv`，SHA256为 `ece42f3ad5072aea053971b179a6f4a6945efd8573bc40d86327d7206a7890e9`。它从未改动的 canonical table 在 elaboration 派生256×20-bit分段基值和4096×12-bit差值；每16项共用一个基值，没有近似、插值或舍入。NORMALIZE读取base/bias，ROM读取delta并寄存base+bias，LOG_SUM加delta；状态编号、正常21/非法2周期及后续共享乘法/RNE接口不变。

主线程与独立复查分别核算全部4096×64=262144个整数重构组合，零不一致；delta范围0..3833，中间和范围−32706659..13807516，最终和范围−32706659..13809437，均在signed32内。原表SHA256保持 `1ee39440d317367e1868b7aa2887045096ea573bf7908904a7026159bb49d6e9`。这只是整数恒等式核对，不算RTL仿真或时序通过。

逻辑表容量81920→54272 bit（−33.75%），但草案显式payload寄存器增加44 bit并增加一次32-bit加法，实际BRAM/LUT/FF收益须按后述综合测量。主要风险是提前读取base后形成NORMALIZE移位器→ROM地址/查表路径。原quant层次已经是2 RAMB36＋2 RAMB18，不能把逻辑位数下降直接称为总面积下降。控制版本真实回归验收后，将同一逻辑补丁应用到生产文件试验，log RTL SHA为`ca96f2d2f71a9dc27039f55ae273aefd9ca985049204cc7859e443d5d2916deb`；先执行`172323-238976`的log/pcm_int8分项，再依据数值/周期、共享任务及同约束STA结果保留，进入最终同版本全矩阵。

`172323-238976`随后完成log/pcm_int8两seed的4正向/1反向PASS，独立审计`173601-073481`通过。每seed的log完成25866个Q20/code/sat/error/tag精确比较、4096索引、38指数、15个状态flush和reset，正常21/非法2周期保持；pcm_int8完成232个chain frame、255次log job、10200字节读回及原取消/错误/恢复矩阵。索引与指数覆盖不等于4096×38 RTL笛卡尔积；262144项检查仅为前述整数重构。

同约束stream AXIL综合`173601-01becd0c`完成：4910 LUT/5279 FF/4 DSP/4 RAMB36＋5 RAMB18（6.5等效块）。相对64bcc实测增加12 LUT、32 FF，减少0.5等效BRAM；实际quant自身为310 LUT/321 FF/1 RAMB36＋3 RAMB18（不含其RNE子模块）。delta/base/bias三表均推断为同步Block RAM，RAM地址和使能列入LOG timing capture集合。global/internal setup仍为−.143/+.172ns，hold−.197/+.090ns，LOG组setup最差仍+1.193ns；0 latch/blackbox，未新增时序例外。此为未布局FPGA估计，不是ASIC面积或时序签核。保留候选进入最终全矩阵，尚不把分项结果称为所有系统场景通过。

完整32-suite首轮`173917-460288`在编译阶段被门禁拒收：stream AXI与workspace ABORT同时include未设防重复包含的`kws_fe_inplace_lifetime_checker.svh`，产生模块重复定义警告；没有RTL仿真结果。只给该测试头文件增加标准ifndef/define/endif guard，checker行为、DUT、runner及预期不变。重新启动`174031-841156`，全源码编译已无该诊断，32个suite、64个逻辑suite/seed对、76次物理正向及27个反向检查正在串行执行；未完成前不记PASS。生产指纹保持40a793，后续不边跑边改RTL。

最终链路证据需区分：`chain`使用预装载`kws_fe_axil_top`，实际PCM→FE写内存→NPU logits；新stream顶层另由`stream_axi`核对全部4040输出字节。两者验证共用算子及各自集成，但不能写成已运行一条stream顶层直连NPU的端到端case。

上述`174031-841156`已于本地时间20:04完成全部76正向/27反向PASS；独立审计`200541-292692`、完整32-suite闭环`200543-637292`通过。所有case来自同一40a793生产快照，测试头文件include guard仅修复统一编译时的重复定义，没有修改checker行为；此前173917编译失败仍原样保留。最终完整job与两种AXI入口的已比较同seed周期保持，不新增log运算周期。主线程证据工具57项Python单测也通过，它们不计作RTL场次。

## 后续结构取舍的边界

剩余64×32 exponent-bias表经只读核对满足精确式`bias(e)=726817*e−32706787=726817*(e−45)−22`，全部64项相同；不能丢弃−22偏置。直接乘积最大45789471，作为signed至少27位，完整偏置结果最少signed26；当前保持signed32。常数不是简单移位：二进制有9个非零位。不新增周期时，需要在最终LEAD1确定exponent之后的NORMALIZE一拍内完成常数乘加，可能以新的多级进位链换走一只RAMB18。没有ASIC映射证据，也不是已确认瓶颈，本轮不继续这一微调。

更大的算术资源机会是把现有32×32服务内部四个并行16×16部分积进一步时分复用。它不是当前已实施优化：现有四级/II=1、最多四笔在途仍保留。每个完整FE任务接受1134836笔乘法，其中FFT930816笔，约82%；因此降低吞吐会显著影响任务时间，不能只按4→1乘法阵列数量宣布总面积收益。粗略服务模型中，L=7/II=4可能把约818万cycle推到约1158万cycle；更完全串行的模型约1391万～1468万cycle。它们不是新RTL实测或任意AXI背压下的上界，尚未承诺资源和Fmax。进入这一轮前需要明确每个1秒音频窗口的FE延迟预算、窗口启动间隔，以及面积与吞吐优先级；不在当前冻结回归中悄悄改变乘法契约。

## 复现入口

```powershell
E:/miniconda/python.exe -B scripts/run_kws_fe_regression.py --suites workspace_alias workspace_abort agu mel_ram shared_mul log pcm_int8 job axi_full tail chain --seeds 1 7 --workers 1 --negative
E:/miniconda/python.exe -B scripts/audit_kws_fe_regression.py --reports build/<run>/report.json
E:/miniconda/python.exe -B scripts/test_kws_fe_regression.py
E:/miniconda/python.exe -B scripts/run_kws_fe_sta.py --tops local axil --threads 1
```

约束：[kws_fe_100mhz_ooc.xdc](../constraints/kws_fe_100mhz_ooc.xdc)。综合脚本：[check_kws_fe_sta.tcl](../scripts/check_kws_fe_sta.tcl)。运行入口：[run_kws_fe_sta.py](../scripts/run_kws_fe_sta.py)。当前结果证明的是固定 profile 的硬件数值/任务行为及早期资源时序趋势，不重新估计语音识别率。
