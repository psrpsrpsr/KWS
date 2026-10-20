# FE PCM 环形缓存候选：生命周期与结果提交边界

日期：2026-10-13。状态：**最终40a793版已通过完整32-suite闭环，包含ring/local/真实AXI/AXIL尾部、控制优化与log无损分段表**。最终报告为`build/kws-fe-closure-20261013-200543-637292/report.json`，seed1/7共64个逻辑测试对、76次物理正向和27个指定反向全部PASS，独立审计和当前源码一致性检查通过。原177195预载基线及64bcc控制部分闭环作为历史证据保留，未借用其结果替代新版本测试。本文不替代既定数值契约，也不表示默认入口已切换：预载仍保留，流式顶层是独立入口。

## 目标与不变条件

将 AXI 内部 PCM 存储候选由 32000 字节减少到 1024×16，即 2048 字节；实际 LUT、FF、RAM 和关键路径收益须综合后判定，不能把数据位减少比例当作面积收益。算子、共享乘法、数值格式、舍入、特征排布及固定 checkpoint 不变。

保留 `kws_fe_local_top` 默认预装载模式：完整 16000 PCM 才允许有效 START，PCM 跨 START 重用，flush 保留原装载进度及内容，原测试预期不变。新增显式 `STREAM_PCM` 模式先独立验收，不立即替换默认实现。原 `kws_fe_axi_job` 保留；流模式控制器独立实现，复用原突发计算和写回规则，避免修改旧路径时改变其行为。

AXI/CSR 外部条件保持：64-bit 数据、最多一笔在途、原 1～16 beat INCR/4KB 边界及地址序列、正常 4000 R/16000 PCM/505 W、同一任务内配置锁定、505 算子退休、4040 golden 特征字节、最后匹配 BID 的成功 B 才允许 FEATURE_VALID。无硬件 watchdog/checksum；不更改 NPU 或并行 UVM。主机应在整个任务持有输入/输出缓冲区；不承诺改动前后绝对同一时钟周期的内部计算进度。

原 G3-A 的“全部 PCM 与最后 RLAST 完成后才启动 core”仍适用于预装载模式。流模式明确改变这个**内部调度条件**，不是悄悄放宽软件可见的错误、完成或恢复规则。

## 活跃区间与容量

每个 generation 维护绝对样本索引半开区间 `[retain_floor, loaded_end)`，物理地址取绝对索引低 10 位。正常路径始终满足：

```text
0 ≤ retain_floor ≤ loaded_end ≤ 16000
loaded_end − retain_floor ≤ 1024
```

正常装载还需 `loaded_end ≤ reserved_end ≤ 16000`、`reserved_end−retain_floor ≤ 1024`，供下一AR使用的free为 `1024−(reserved_end−retain_floor)`。AR已经展示但尚未接受，及R已接受但尚未拆完的lane都属于预留。`loaded_end`只在实际RAM写入时增长；DMA验证/拆包进度另行计数，discard只推进该计数，不扩大可读区间。discard状态不再分配新的ring reservation，但需清理已有reservation所有权。

free/occupancy至少11位，能够表示1024；burst样本数至少7位，能够表示64；绝对frontier/floor至少14位，能够表示16000。低10位只用于物理寻址，不可用于full、credit或generation判定。扩展后再减法，避免尚未证明大小关系时发生无符号下溢。

第 f 帧读取 `reflect(160*f−256+n)`，`n=0..479`；反射不重复端点。其余 `n=480..511` 只写零，不请求 PCM。开头 frame0 需要 0..256，frame1 需要 0..383，frame2 需要 64..543；末尾 frame100 需要 15744..15999。

保守释放以 FRAME_WIN 成功退休为界：512 个 scratch 写应答完成、sample/mul/memory 排空且身份检查正确，才释放该帧不再使用的 PCM。frame0 完成后 floor=0；frame f=1..99 完成后 floor=`160*(f+1)−256`；frame100 完成后 floor=16000。随后 FFT/POWER/Mel/LOG 不再使用该帧 PCM。失败的 FRAME 不得凭私有迭代计数推进 floor。

正常装载状态下，AR 展示**之前**预留整个突发的 `4*(ARLEN+1)` 个样本槽位；展示后不能改地址、长度或撤回。当前 R word 的四个 PCM lane 处理完才能接受下一 R。容量不足只阻止下一次正常装载 AR，不能让已经打开的正常突发依赖整帧 FFT 完成才得以排空。已捕获早期 core terminal 并进入 discard 验证状态后，后续新 AR 保持原地址/突发形状，但不再写 ring，因而不要求 ring credit；PCM 拆包/丢弃握手也不依赖 `pcm_free`。否则 ring 满、floor 停止推进时会再次死锁，永远无法完成 DMA 验证。原来已经展示或预留的突发仍须按其所有权收尾，不得靠虚增 floor 伪造空间。

512 槽不能作为本方案默认值。例如 base=0x1ff8，首突发 4 个样本，其后为 64；装到 loaded_end=452 后剩余 60。frame0/1 可完成，floor 前移至64，再装64到516，但 frame2 尚缺516..543；剩余空间仍60，既不能读下一整突发，也不能完成当前帧释放空间，发生死锁。480 个窗口样本加最多63个突发过读样本给出543的保守充分界，因此选择1024槽。独立穷举确认本接口4样本对齐条件下精确最小充分容量为540，最坏例为页内base=0x008、frame13：floor=1824，最大所需样本2303，覆盖它的突发结束位置2364，因此需要540槽。它不改变1024候选选择。

读必须检查完整绝对地址和 generation，不能只凭低10位命中。未来尚未装载的合法地址等待；非法地址/系数地址及已释放地址必须有明确错误行为。单口 SRAM 仲裁只对已具备数据、能够实际执行的读给予优先，未来地址请求不能阻塞 loader。

generation首先由“旧owner全空→begin握手→有效区间清零”屏障保证，不要求每个RAM槽保存tag。主机epoch允许重复，epoch相同不能代替session屏障；模型/RTL测试要覆盖相同epoch连续任务的不同PCM输入。本方案不宣称仅凭host epoch就能识别任意伪造的旧operator token。

单口服务保留一笔sample响应、禁止同拍响应退休与下一读接力：响应槽空且合法地址已经loaded时，read才占RAM端口；否则未来地址让loader写入。held response期间可以继续load，但PCM/coeff/tag/error/valid响应寄存器不改变。由于read grant不可能连续两拍，持续有效且有容量的loader最多被read阻塞一拍，无需新增round-robin仲裁。读地址等于本拍loader将写的loaded_end时先仅写，下一拍再读，不依赖同地址read-during-write模式或forwarding。

## 内部接口与所有权

建议增加内部 `stream_begin_valid/ready`、`stream_discard`、`pcm_raw_free`；close可复用由流控制器持续驱动的local `abort_i`，不新增软件 CSR：

- begin：preflight 成功且未取消后握手建立 generation，只清 metadata，不清数据 RAM；该边沿不接受PCM/sample，须在 AR/core START 展示前完成。
- close：ABORT 或 DMA 错误关闭正常数据源，并持续要求 core 排空。
- discard：已捕获早期 core 错误后，后续 PCM 仅完成 DMA 验证与拆包握手，不占用 ring。
- raw_free：ring输出 `1024−(loaded_end−retain_floor)`。它是物理尚未写入的空间，不是已排除transport预约的可再次分配额度；只有不存在旧预约的READ_PREP才能用它决定是否预留新AR。

单producer、单AR且上一突发最后PCM lane处理完成之前不准备下一AR，允许由transport独占reservation，而不在ring增加第二份reservation counter。READ_PREP在无旧AR/word/lane预约时检查 `raw_free ≥ 4*next_len`，锁定本突发reserved_end并进入AR展示；此后直到本突发所有PCM commit/discard及AXI收尾完成，禁止再次用raw_free分配新AR。最后RLAST可能早于最后四个lane写入，不能因AXI outstanding已清零就提前释放预约。正常期间只有该突发能增加loaded_end，而floor只能单调增加，故整突发预留的容量保证持续成立。概念上的可分配free仍需扣除reservation，接口名不可混淆这两者。

首次core启动条件可由 `stream_primed=loaded_end≥257` 给出，也可由transport的正常commit计数推出；discard处理计数不能伪造primed。local流模式另需每generation的`cmd_used`位：begin清除，任意core命令握手置位，resources_ready为primed且尚未used。已展示未接受命令的资格不因close/error撤销；接受之后不允许无新begin的第二次START重用已释放的PCM，第二次命令应返回BAD_CONFIG。此限制不作用于默认预装载模式。frame释放仍由local内部已验证FRAME退休事件产生，不向transport提供任意可写floor。

独立ring单元接口固定1024槽，额外携带begin_epoch用于核对sample tag的epoch字段。`primed`在本generation第一次达到257个正常提交样本后持续有效，close/discard/诊断错误不撤销这一START资源资格。`complete`只表示本generation曾经正常写入全部16000个PCM，不表示它们同时驻留，也不表示discard计数完成。ring不重复维护DMA拆包计数。

单元的`protocol_error`定义为已接受的非法load/read或非法release的粘滞诊断，直到新begin或common flush/reset；合法取消终止应答不置错。正常load必须等于完整绝对loaded_end且小于16000；错误load接受并报错但不写RAM，地址0不能隐式重新开始。close/discard下的load只检查地址范围、丢弃数据，顺序与总量仍由transport验证。非法read包括PCM或系数越界、已释放地址以及tag epoch不匹配；应答保持原tag，PCM/系数均为0且error=1，不能因close改成成功。相同host epoch重复任务仍依赖begin屏障，而非epoch比较获得唯一generation身份。

release按frame0..100顺序，禁止仍有sample response或展示的sample request；新floor不得大于边沿前loaded_end。非法release只置诊断、不改变floor/顺序；close/discard同拍的release直接抑制，不能制造一次新的错误。local适配器须从`od && odready`的聚合退休事件、正确epoch/frame/opcode、status=0、无`oa`及全部sample/memory/mul排空导出release，不能只看叶级held DONE。

候选可等首帧所需257个样本到达再展示 core START。已经展示的 START 不得因随后 close 改成 BAD_CONFIG 或被撤回；即使 START 等待 ready 时收到 ABORT，也须完成已展示命令的接受与排空。generation 就绪与取消分开处理，AR/core START 都分别跟踪 offered 与 accepted 所有权。新 generation 只能在旧 AXI/core/sample/mul/local ownership 全部清空后建立。流模式结束时 ring 只保留尾部，不能借 `pcm_complete=16000` 宣称可跨 START 重用完整PCM；下一流任务必须重新建立generation并读入全部输入。

## DMA 验证与计算结果的提交边界

必须分开记录 host_cancel、DMA fault/ownership、core running/pending terminal、DMA verified、result reported，不能让早期 core error 设置共同 cancel 位并停止后续 DMA。

DMA verified 需要同时满足全部4000预期 R 的 RID/RLAST/RRESP 检查、最后事务由正确 RID/RLAST 关闭，以及全部16000 PCM lane 的正常装载或显式 discard 握手。beat/sample 数量本身不能替代 RLAST。

早期 core error 先作为**尚未提交**的内部结果保存。core 排空后，DMA 继续按原地址与突发检查全部输入：后续 DMA 出错则报告原 DMA detail/address；全部 DMA 正确才报告 core detail=0x30。这不是覆盖已锁存首错，因为 tentative core 结果尚未成为对外首错。正常成功则需 DMA verified、core 成功且身份正确、retired=505、feature 完整以及本地所有权清空，之后才允许读 feature、发 AW。最后 B 的成功/错误/取消规则不变。

ring的内部service诊断也必须能在core尚未START时收尾：保存tentative detail=0x30，禁止尚未展示的新core START，将PCM切discard，但继续验证剩余DMA。若START已经展示或接受，必须持续取消并等待真实core terminal与sample/mul/local排空；诊断本身不能伪造terminal/cleanup。仅在DMA verified且core确实未被展示或已经排空后提交0x30。DMA故障仍优先；pre-frontier ABORT是本job不可逆屏障，后续sticky service诊断不能重新建立被丢弃的tentative结果。新generation只在begin清旧诊断完成后armed采集，以免把上一job的sticky诊断重新锁入下一job。

| 边界 | 要求 |
|---|---|
| DMA 未 verified，已有 tentative core error，收到 ABORT | 不提交 core error；按读入阶段取消并排空已展示/已打开事务 |
| 最后 PCM lane 与 ABORT 同拍 | 以边沿前仍处于 DMA 阶段处理，不得同拍先置 verified 再提交 core error |
| 取消排空期间实际 R 协议错误 | DMA 错误优先于取消 |
| verified 已在前一拍建立，core error 提交与 ABORT 同拍 | 错误优先于取消 |
| 最后 OKAY B 与 ABORT 同拍 | 取消，不发布 FEATURE_VALID |
| B 错误与 ABORT 同拍 | 错误优先，首错锁存不变 |

## 缺数据请求的终止与 poison

FRAME 可能已展示合法但尚未loaded的未来 PCM 地址，此时 ABORT/DMA 错误使数据源不再提供该地址。请求不能撤回，也不能永远等数据。close 后，在持续 `core_abort` 的保护下，ring 可以接收该请求，返回原 tag、defined-zero、error=0 的**内部终止应答**。非法PCM/系数地址、已释放地址或检测到的generation错误仍是实际错误，不得借终止应答抹掉错误优先级。FRAME 在 WAIT_SAMPLE 检查取消后直接排空，不得将终止数据作为 MUL/RNE/write 输入。必须断言终止应答接受时取消已可见；已经展示的真实 response 在背压下仍保持不变，不能改写成终止应答。已展示 PCM lane 也必须允许 discard 接收，避免满缓存妨碍取消。

RID、RLAST、RRESP 错误优先级及 poison 所有权不变。foreign RID 的 RLAST 不释放事务；只有匹配 RID 的 RLAST 才能关闭。missing-RLAST 可以先报告一次错误，但保持 BUSY，直到 AXI/core 排空和结果确认条件都满足；匹配尾包永不到达时仍只能 common reset/flush 恢复。POISONED 仅标识异常 AXI 所有权，不替代普通 core-cleanup 状态。不能让 START/CLEAR_RESULT 越过尚未清空的所有权。close/core_abort必须在流控制器本地锁存至core排空，不能依赖CSR的瞬时abort信号；CSR确认早期错误结果后可以撤销其active/cancel，但不能因此重新打开数据源或解除尚未完成的内部取消。

控制器实现应把“结果可读/已确认”和“所有权已排空”拆开：真实DMA错误允许先发布一次错误，主机确认后仍须等待已展示AR、read owner、PCM lane、已展示core START及core terminal全部收尾。普通core cleanup不置POISONED；只有异常AXI owner未闭合时才置。成功/普通取消仍须在相应所有权完成后提交。core START与DMA状态机并行跟踪，但一次generation最多展示一次，core terminal只接收一次，已接受terminal后不能再接收新sample offer。

预装载路径的实例/接口默认保持，避免因候选流模式改变并行工作依赖的旧层次。优先独立实现stream transport及候选顶层；需要复用local算子时仅增加默认关闭的可选mode与内部ring端口，不修改sequencer状态机或旧NPU。

## Local可选适配边界

`kws_fe_local_top`已增加`STREAM_PCM=0`，内部附加端口为`stream_begin_valid_i/ready_o`、`stream_begin_epoch_i[15:0]`、`stream_discard_i`、`pcm_raw_free_o[10:0]`、`stream_primed_o`及`stream_service_fault_o`。旧`core/seq/samples`层级保持；旧samples实例在流模式中常量禁用，输出不参与选择，目标是由综合删除，而默认分支的新增输入不参与旧逻辑、新增输出固定零。两处现有local实例显式tie-off，不借未连接输入或工具默认值实现隔离。

ring的begin locked条件包含local busy、已展示core cmd/config、local/sample pending、未排空共享乘法及四算子busy；ring本身另拦截sample/load展示和held response。等待begin不能封锁原代排空。该条件只证明local边界，AXI outstanding、最后B与结果ACK仍由外层transport负责，不能改用local busy替代整个transport的配置锁。

`stream_service_fault`合并ring诊断与既有shared-mul诊断：叶级abort及聚合退休status=2阻止故障算子正常退休，ring close还包含本地`oa`，使future请求在取消时可终止。pre-START诊断不伪造local DONE，外层按照tentative 0x30规则收尾。不得组合重写held `status_o`。begin清feature publication；流模式诊断不得发布可交接的成功feature，包括原`done_valid&&status==0`旁路。

ring诊断可以在begin清除，但共享乘法诊断保持已有的**仅common reset/flush清除**规则，不能为了开启新generation偷偷flush乘法器或屏蔽持续mul故障。外层arming应只隔离begin清理中的旧ring诊断，不把持续mul错误当作已修复；新的真正故障仍须分类和排空。

## 2026-10-13 15:28 诊断与控制分项更新

下述早期记录中“真实内部诊断专项尚未运行”已由本节更新：`build/kws-fe-regression-20261013-151747-035463/report.json` 的local_stream_fault、stream_control各seed1/7已完成，四次正向、三个精确checker负例通过，独立审计为 `build/kws-fe-regression-audit-20261013-152830-854067/report.json`。该审计同时重审145239完整local流模式并通过。

真实local诊断专项使用zero PCM和真实算子，不force内部状态：pre-START非法load不伪造DONE，begin清ring诊断；257点primed后START与非法load同拍，状态2、退休0；自然FRAME1/index353等待PCM257时非法load触发内部取消和zero/error0终止应答，状态2、退休5；相同epoch再次begin后同位置host ABORT则状态1、退休5。每seed四次begin、三次START、771次正常及三次非法PCM，22416次local和23178次mul均请求/应答守恒，1669个sample、其中两个终止应答、两次release，最终pending0。未实际注入shared-mul sticky故障；不可把ring故障结果扩大到全部服务诊断来源。

新AXI-Lite stream早退控制专项每seed为四次preflight拒绝、两次取消、一次poison、两次flush，AR4/R5、七个结果、五次begin、零core START/PCM。覆盖held AR取消、missing-RLAST与同拍AXIL ABORT、错误报告ACK后保留owner、foreign RLAST不能解锁、IRQ/W1C/配置锁与common reset/flush。这一专项不执行完整数值任务，不替代后续真实stream AXI和尾B碰撞回归。

## 2026-10-13 15:44 真实AXI流模式运行结果

`build/kws-fe-regression-20261013-152925-816720/report.json` 已完成PASS，`stream_axi/stream_axi_abort`各seed1/7，共四次正向及三次精确checker负例。独立审计 `build/kws-fe-regression-audit-20261013-155205-941224/report.json` 已通过。测试源码SHA256为`9182f2fee4f712d5f28fcfe7b4a60f3199320ff8cfe2ec7b040c5ecc1e2f7b17`。采用真实stream AXI顶层、默认single-scratch与实际编译的lifetime observer，未mock算子或force状态。

正常模式每seed在单次初始reset后，保持epoch17767，连续wave8→9，两个完整任务均提前从257点启动，输出8080个golden字节；精确AR501/R8000/PCM32000/AW65/W1010/B65，local2192710、mul2269672均请求/应答守恒，退休1010、release202、真实sample96960、pending0。取消模式在FRAME1/index356等待未来PCM260时取消wave8，排空已经接受的第六个AR后为AR6/R81/PCM260、无AW/W/B、836个真实sample＋1个终止sample、退休5、release1、local11211/mul11592；不reset/flush、同epoch换wave9后完成4040个golden字节。取消与恢复总计AR256/R4081/PCM16260/AW32/W505/B32，local1107566/mul1146428均守恒，release102，pending0。

正常/取消恢复的seed1整场仿真时间为163620220/82677070ns，seed7为163620610/82676890ns，均为两任务场景的总时间而非单job延迟。whole-burst容量预留、最后RLAST后四lane预留保持、读计算重叠、满缓存背压、最后B延后32周期与真实scratch生命周期均被检查。负例覆盖正常首feature错误期望、提前覆盖lifetime错误期望，以及确认真实取消JOB1完成后才污染恢复JOB2的feature期望。

初次`152831-581894`在TB编译失败：hex常量紧贴三目`?`被词法分析为数值的一部分。仅补空格后重新独立冻结运行，未改RTL、golden或判断；失败报告保留。成功运行期间仅runner因接入后续suite改变，原冻结生产RTL与TB未漂移。这组不包含AXI-Lite最后B同拍控制或完整controller异常矩阵，不扩大为全部stream资格完成。

## 首版controller异常矩阵与真实AXIL尾部验收

首版controller `787f00dcbcdae2d15ace035ea85a05b7121eef0e4e61f7966ac051e482af641a` 的 `build/kws-fe-regression-20261013-155429-258554/report.json` 已完成四次正向、两个精准checker负例PASS，审计 `build/kws-fe-regression-audit-20261013-160545-216316/report.json` 通过。对应mock TB为`942b0cbd1551396a0ff2c151ffeaa3f693313f2ed75ce38d93f7bea728b05fee`，真实tail TB为`a61b3093c91cbb2a7dd25951a890fa0c054eaaba1dc6dc5fa1aebfe8cec320fb`。

mock每seed为42组/59条精确子检查：7成功、11取消、32错误、8配置拒绝及1次reset观察，2次flush。覆盖held BEGIN/START/AR/PCM/FREQ/AW/W、credit不足及discard绕过、pre/post verified、早期core/服务诊断、首错、RID/RLAST/RRESP/BID/BRESP、feature错误/tag、zero-strobe drain、六种ACK/匹配尾R/core终结先后排列。四个同拍边界各一次：pre-frontier取消后首次service不重建0x30、最后OKAY B与首次service错误、ACK＋匹配RLAST，以及ACK＋匹配RLAST＋真实mock terminal握手。mock拥有明确accepted core和抽象local owner、排空后才注册terminal，但不是数值FE证明。

真实AXI-Lite tail每seed三次完整PCM→feature任务，单次初始reset后没有reset/flush：最后OKAY B＋ABORT得到取消；最后SLVERR B＋ABORT锁存0x25；下一任务成功并拒绝晚ABORT。每次4040字节/505算子退休/101 release，总12120字节、local3289065/mul3404508请求应答守恒，AR753/R12000/AW99/W1515/B99，AXIL读38/写44。seed1/7各任务cycle分别8181187/8181192/8181189和8181197/8181218/8181192；整场为245437450/245437780ns，最终pending0。它使用真实stream single-scratch，不借mock数值结果。

初次 `155145-418672` 在case10误命中上一代保留的full元数据；修TB等待事件，要求本次BEGIN已接受且本次PCM计数1024，未改RTL、黄金数据或预期计数。失败快照保留。后续当前TB进一步给CREDIT60和full覆盖计数加本代资格，并监视当前burst长度到末PCM不变；这些额外检查随新planner候选重新执行，不追认旧快照。审计器额外拒收未知/缩进FE标记，52项Python门禁单测通过；审计器单测不计RTL覆盖。

## 长度预计算切割（控制专项与综合已完成）

2026-10-13 15:58前已实现独立private planner，controller SHA256为`feafe70c9fe46400723349288ee7f5fc24ad72ee0081d82beb72623fbcd55ada`。其FSM、结果/首错/提交及AXI输出逻辑未改，新增三个5-bit预计算寄存器；独立静态复核通过。此时尚无该hash的XSim或STA结果，前述首版stream控制器`787f00dc…af641a`的运行结果不能转计。当前mock TB另增加当前burst长度从AR到末PCM稳定的检查，并以本代BEGIN资格限定full/credit事件。

152010综合暴露的17级路径不是乘法，而是`read_words → 4000-read_words → remaining/page min → credit比较 → FSM/使能`。利用现有四个PCM lane边沿，无新增FSM状态、无新增正常周期：

| 原有边沿 | 独立预计算寄存器更新 |
|---|---|
| CHECK | 首个`plan_len=burst(input_base,4000)` |
| AR真正接受 | `following_page_cap=burst(read_addr+8*read_len,16)` |
| 最后R后的PCM lane0接受 | `left_cap=min(16,4000-read_words)`，R已经计入旧read_words |
| PCM lane1接受 | `plan_len=min(left_cap,following_page_cap)` |
| PCM lane2/3 | 保持；lane3仍按原逻辑推进完整地址 |
| READ_PREP | 仅以当前旧raw_free比较`4*plan_len`，合格后更新当前read_len/read_index |

计划寄存器不参与首错、verified、发布或AXI/core owner判断；不能提前改当前read_len，也不能借用同拍FRAME release的容量。取消时无用的预测值可丢弃，新job CHECK必须覆盖旧值。初版保留原13-bit减法、完整64-bit地址加法及burst函数procedural if；不同时窄化或将if换成三目表达式。lane更新沿用现PCM的正向ready判断，不增加`!abort`等四态门控。

只读整数模型已在512种8-byte页内起址上枚举128480个burst/2048000个R beat，首CHECK512次、三个预测阶段各128480次、实际后续消费127968次、末尾zero plan不消费512次，失败0。它不证明任意X地址行为，也不是RTL仿真或实现后的STA证据。

长度预计算版本（controller SHA `feafe70c9fe46400723349288ee7f5fc24ad72ee0081d82beb72623fbcd55ada`）控制专项 `build/kws-fe-regression-20261013-160545-838230/report.json` 通过stream_transport/stream_control各seed1/7及两个checker负例，审计 `build/kws-fe-regression-audit-20261013-160733-240250/report.json` 通过。59子检查计数及仿真时间与首版一致；不代表该版本已重新执行真实PCM数值全矩阵。

同版本完整stream AXIL综合 `build/kws-fe-sta/20261013-160733-4521b43c/summary.json` 为4923 LUT/5244 FF/4 DSP/5 RAMB36＋4 RAMB18，相对首版增加17 LUT/15 FF，RAM不变。全局setup −1.507ns、内部−1.081ns（首版均−2.625ns），全局hold−.197ns、内部+.090ns。最长全局链转为rst_ni→transport/pack_q[56]/R（9.639ns、12级），内部为adapter/wdata_q[29]→同一pack清零端点（10.240ns、12级）。仍为未布局FPGA估计，不称ASIC/100MHz时序闭合。

下一项单独试验让64-bit pack只捕获F_RSP响应字节，取消/错误仍完全由原FSM和strobe处理；输出以已寄存strobe=00屏蔽为全零。错误应答即使携带X也允许进入私有pack，但不得泄漏为有效写；合法FF beat前必须覆盖全部八个lane，AW/W背压期间pack不更新。不能用实时ABORT/error屏蔽输出，否则会破坏已经展示的W稳定性。该候选须用首/末lane错误X数据和每拍zero-WDATA断言重新验收，再测量64-bit屏蔽逻辑的实际代价。

### 控制优化阶段冻结点与最终整体验收

生产指纹`64bccf2cc1f853367f1f5764c514f932462778f7986ed3b505645496f1f83f86`包含以上planner/pack及CSR专用同拍ABORT译码、POWER/Mel私有index/out更新解耦。最终planner进一步去掉自身lane0/1计算对pcm_ready的依赖：stall时重复计算稳定值，真正PCM FSM和lane/address仍只在握手时推进；下一lane只能在前一lane握手后到达。不得将这一改变扩展到真实PCM接受逻辑或当前read_len。

`164838-208964`五suite×seed1/7、10正向/5反向PASS，主线程独立审计`165837-237172`与部分闭环`170048-704271`通过。60子检查transport含错误响应byte0/8/15的X数据及逐拍零WSTRB→零WDATA检查；case3分别停住last-R的lane0/lane1，ARLEN仍保持旧burst，预约不得提前释放。CSR三个自然状态共2688四态组合样本保留旧ABORT表达式行为；PM新增POWER NEXT255/256取消及非零恢复，原Mel所有RAM门禁保持。

完整stream AXIL综合`164046-37acd9fb`为4898 LUT/5247 FF/4 DSP/5 RAMB36＋4 RAMB18；内部setup+.172ns、全局−.143ns，hold+.090/−.197ns。全局最差reset→ring RAM使能，仍为暂定I/O预算和未布局估计，不称签核。真实stream AXI/恢复/末B数值组`165826-685497`的6正向/4反向及独立审计`172247-126690`已PASS；与五suite合并后为`172248-668962`八suite部分闭环，16正向/9反向。六场正向全部可见marker和仿真结束时刻与首版相同，但部分闭环仍不冒称完整32-suite矩阵；后续共用log算子变更须绑定新hash重新验收。

最终40a793版加入log无损分段ROM后，全部32-suite已在`174031-841156`重新运行，独立审计`200541-292692`与完整闭环`200543-637292`通过；不是把64bcc结果拼接为新版本通过。对应stream AXIL综合`173601-01becd0c`为4910 LUT/5279 FF/4 DSP/4 RAMB36＋5 RAMB18（6.5等效块），global/internal setup和hold与前版保持。全部资源数字仍是未布局FPGA估计；数字计算保持固定checkpoint及原周期契约。

## 独立AXI流控制器边界与后续验收

候选`kws_fe_axi_stream_job`沿用原transport全部端口，新增内部`stream_begin_valid_o/ready_i`、`stream_begin_epoch_o`、`stream_discard_o`、`pcm_raw_free_i`、`stream_primed_i`及`stream_service_fault_i`。core terminal握手是**真实local已排空sample/local-memory/shared-mul**的证书，不能用busy低电平或一段固定等待时间代替。mock transport测试只验证该证书之外的控制逻辑，真实集成测试仍需独立计数排空。

BEGIN也遵守valid/ready不可撤回：尚未展示时取消可直接收尾；已经展示则必须在取消后仍保持到握手，再进入cleanup且不发AR/START。结果ACK与begin、AXI及core所有权分开记录，不能让新job越过旧BEGIN。BEGIN握手边沿以旧armed=0屏蔽待清ring诊断，边沿后armed立即置1；下一拍无条件采样service诊断，禁止等待它先降到0才arm。持续mul错误因此仍会在新generation被捕获。展示新的core START时也检查当前service事件，不能仅检查上一拍sticky位。

DMA已verified后若才出现service fault，可锁存首错30；普通feature/write owner仍需排空后发布普通结果。若之后出现真实foreign BID进入POISON_B，则允许提前发布**同一已锁存首错30**，但不能修改其detail/address，BUSY仍等匹配B和ACK等所有权条件完成。poison原因与首错payload是两个概念；不应因为匹配B可能永不到来而连已经知道的错误也不报告。

同拍第一次检测到service诊断与真实feature错误/错误tag或B错误时，尚无前拍首错，实际接口错误31或24/25优先于新候选30；前拍已经锁存30时，后来的接口错误不得覆盖。最后OKAY B同拍的新service故障则按30错误收尾，优先于ABORT或成功，不能发布FEATURE_VALID。这一仲裁必须集中实现，不能依靠多个nonblocking赋值的源码先后顺序偶然选出结果。

待验收的控制矩阵至少分开以下边界，不以单个完整成功任务替代：

| 类别 | 必须命中的边界 |
|---|---|
| 正常与credit | 257点提前START；1024满环阻止下一正常AR；整突发预约与4KB边界；匹配RLAST后最后四lane仍占预约；4000R/16000PCM/505W/4040byte |
| 内部提前结束 | core错误、错误epoch/retired/feature；pre-START service故障；故障后discard绕开满环且完整验证DMA；持续mul错误跨begin可见 |
| 取消优先级 | BEGIN/AR/PCM/core START已展示的保持；未来PCM close终止；最后lane与ABORT；verified后提交与ABORT；pre-frontier取消后sticky诊断不复活 |
| 首错与总线 | tentative30之后RID/RLAST/RRESP错误优先；已锁存首错后的额外错误不覆盖；早报ACK不释放owner；foreign RLAST不释放匹配AR |
| poison清理 | 匹配尾包先于ACK、ACK先于尾包、同拍；core cleanup未完；missing-RLAST只能等匹配尾包或common清除，无watchdog |
| 写回 | F_REQ/AW/W稳定；取消后zero-strobe排空；最后OKAY B＋ABORT取消；B错误＋ABORT错误；foreign BID及首错30后的poison早报 |
| generation恢复 | 相同epoch不同真实PCM无reset任务；旧ring诊断begin隔离；flush/reset取消外部与内部所有权后完整任务恢复 |

当前只是实施与验收要求；独立ring、local流模式、mock transport、真实AXI和AXI-Lite wrapper各自证据不得相互冒充。

## 实施与验收顺序

1. 当前177195功能矩阵完整通过；与对应STA源码hash一致。
2. 轻量模型检查全部512种8-byte对齐页内偏移、101帧、ring覆盖/反射/容量，并保留512死锁反例；另检查 tentative 结果提交、最后PCM/ABORT、poison/结果确认/core cleanup 的排列。模型PASS不算RTL PASS。
3. 实现独立ring和可选流模式控制器；单元测试槽位generation、wrap、仲裁、等待未来地址、满缓存取消、真实response稳定、终止应答无算术消费。
4. 保持旧默认模式全部测试；流模式从真实PCM完整比较4040特征，保留normal/abort/error/flush/reset、多任务无reset及checker负例。
5. 新旧同输入比较AXI地址/突发形状和精确成功任务计数；按握手/阶段注入边界，不宣称绝对cycle逐拍等价。
6. 同约束综合对比资源和关键路径。只有功能、所有权与资源/时序证据均合格，才考虑将AXI顶层默认切到流模式；若发现无法保留的外部语义，再请求用户判断。

## 当前模型证据（不是RTL通过）

`scripts/check_kws_fe_pcm_ring_capacity.py` 不读取 checkpoint、fixture 或 HDL；只使用明确写出的固定profile常量，检查地址、整突发credit和按帧释放。主线程复跑报告为 `build/kws-fe-pcm-ring-capacity-20261013-130603-573729/report.json`，`model_passed=true, rtl_passed=null`。

全部512种起始页内偏移×101帧检查通过；1024槽物理shadow核对8192000次样本写、24821760次样本读。容量512/539/540/543/1024分别有64/448/512/512/512种起址能够完成。wrong-floor、early-overwrite、512-deadlock、padding-read、invalid-frame五类反例均被拒绝。模型假设正常AXI/PCM服务公平且不存在额外仲裁等待环；不证明RTL位宽、响应延迟、取消、总线错误、flush/reset或feature提交，这些仍须后续独立验收。

`tools/kws_fe_stream_commit.py` 及 `scripts/test_kws_fe_stream_commit.py` 另行建立读侧提交/所有权抽象模型。主线程复查、修正非法同组“core terminal＋新sample offer”及所有权测试未命中目标判断后，36个测试方法、100个显式场景矩阵行通过，历史报告为 `build/kws-fe-stream-commit-model-20261013-132530-684213/report.json`。随后补齐pre-START service诊断、已展示START排空、sticky诊断与取消、DMA优先级、service故障下held真实应答以及verified后同拍故障/ABORT，并要求0x30在真实core排空后才提交；当前为43个测试方法、128个场景行PASS，报告 `build/kws-fe-stream-commit-model-20261013-140405-934624/report.json`。覆盖AR/core/PCM已展示请求的不可撤回、tentative首错提交、最后PCM与ABORT、poison尾包/结果确认/core cleanup排列、真实held response保持以及取消终止应答；core cleanup不能绕过terminal分类。

该模型按原子事件组规定优先级，不是时钟仿真。最后PCM事件依赖调用者已经验证全部4000 R/16000 PCM和拆包顺序的证书，模型本身不证明那些计数。成功只打开feature handoff，不发布外部成功，也不代替505 W/最后B、数值golden或RTL测试。初版轻测报告 `output/kws_fe_stream_commit_model_20261013.json` 保留为历史版本，其源码hash与上述后续修正版不同。

模型的`service_fault`是调用者已经按新generation armed的事件，不是原始sticky电平。START仅清抽象metadata，未模拟ring begin/armed，因此不能声称模型证明旧诊断在begin附近不会重采；这属于后续RTL的独立验收点。

独立 `tb/v1/frontend/kws_fe_pcm_ring_tb.sv` 已在XSim2021.1通过seed1/7及两个反向检查，报告 `build/kws-fe-regression-20261013-142628-429318/report.json`，审计 `build/kws-fe-regression-audit-20261013-142717-124841/report.json`，只选pcm_ring的部分闭环 `build/kws-fe-closure-20261013-142717-474459/report.json`。每seed实际计数均与事先静态推导一致：两代同epoch完整profile、11次begin、35403次正常写、14981次discard、5次非法load；96987个sample请求=96977真实+3终止+7错误，96985应答+2次common清除；209次有效release、9次错误release、4次被close/discard抑制。其余检查固定为3次full stall、18次future wait、9次仲裁、9次begin阻塞、3次close、6次新代复用及一次flush/reset；两种release同拍不旁路边界各一次。seed1/7的hold次数为72766/72779，hold cycles为145473/145609，总cycles为634691/634827。响应hold数量和总cycle随seed变化，不能当作额外功能覆盖种类。

该TB的两个负例只污染独立shadow，分别绑定generation0/frame0/index0的PCM与generation0/frame2/index0的仍活跃slot；必须只有指定PCM字段不符且tag/coeff/error正确，才打印对应预期Fatal。其它异常不能冒充negative成功。RAM不接reset及实际存储推断仍需RTL结构审查/综合，不由此TB证明。

同约束综合 `build/kws-fe-sta/20261013-142717-63183bfc` 已完成初版ring与旧sample_store对照。旧store为33 LUT/36 FF、8 RAMB36＋1 RAMB18；ring初版为185 LUT/87 FF、2 RAMB18，均0 DSP/0 latch/0 blackbox。ring内部setup余量+1.645ns，但最长路径为release_count→下一floor组合计算→与loaded比较→release使能，7.869ns、10级。全局setup+0.860ns、hold−0.389ns；仍为未布局FPGA估计，不能称ASIC或最终时序闭合。

据此增加前瞻`release_floor_q`寄存器：reset/flush/begin为0，只在成功release时预备下一合法floor；old count0→64、99/100→16000、其它加160。判定本次release时直接使用该寄存值与旧loaded比较，保留所有握手周期和释放规则。count101之后无合法release，内部候选值不要求与旧组合无效值相同。该版本ring源码SHA256为`34b6bbc463f5acd91f956df6357af7af016a3a9646e354e3ca3f340db1b408c4`，回归 `build/kws-fe-regression-20261013-143022-647827/report.json` 与审计 `build/kws-fe-regression-audit-20261013-143124-875167/report.json` 已PASS：全部固定计数、两个seed的总cycles及两负例均保持。

前瞻版STA `build/kws-fe-sta/20261013-143125-4b73efa2` 已完成：167 LUT/96 FF、2 RAMB18，0 DSP/latch/blackbox。相对ring初版少18 LUT、多9个实际映射FF；内部setup由+1.645升至+3.169ns，最长内部链转到loaded_end→RAM enable，6.104ns、7级（logic2.306/估算route3.798ns）。全局setup反而由+0.860降至+0.147ns，位于load_addr输入→load_ready输出的组合边界，5.618ns、7级；全局hold仍−0.389ns，内部hold+.173ns。暂保留资源及内部链改善，后续仍以完整local/AXI集成路径判断，不能只报告有利的内部数字。两个STA均保留Tcl Store权限warning和OOC HD.CLK_SRC warning；未为之改系统权限或时序例外。

可选local端口接入后的默认兼容回归 `build/kws-fe-regression-20261013-143544-410880/report.json` 已完成：job、axi_transport、csr、transport各seed1/7，共8次正向及1类CSR checker反向PASS，独立审计 `build/kws-fe-regression-audit-20261013-145226-108372/report.json` PASS。每seed旧job仍为5次完整任务/20200特征、5次ABORT、1次flush、1次reset、12次错误；仿真周期及原精确计数保持。冻结local RTL SHA256为`3d6890f75d258d24ab4c84ba4286262569ab907be934fd31d21db7ccf324012f`，旧AXI顶层为`f4214532b1119d13f78aa0ad6d3d8b66d8228d10f6fb4792f078718d5a552954`。它只证明`STREAM_PCM=0`的所选兼容矩阵；运行期间增加的wrapper/runner及新流式模式不能借用其结论。

`STREAM_PCM=1`完整local专项已通过：`build/kws-fe-regression-20261013-145239-344715/report.json`，审计`build/kws-fe-regression-audit-20261013-150745-297392/report.json`，seed1/7及一个精确feature checker负例。TB SHA256为`7ccf09e24fdf5bb7d66652a43d5ff5d2fff52f180878be97fd31e4c103176514`，local/ring仍分别为3d6890/34b6bb。每seed四次完整wave8/9/8/9任务，均从257点启动，逐项核对POWER、Mel及4040个最终字节，再读回全部feature。每完整job为48480样本、1096355本地事务、1134836乘法、101次release、505算子退休；四job共16160个feature字节。

同一专项还覆盖无begin重启BAD_CONFIG；自然frame1/index353等待PCM257时ABORT，返回一个受取消保护的zero/error0终止应答；held BEGIN跨旧DONE ACK后以相同epoch恢复不同输入；相同未来请求处common flush；真实第一FRAME写应答尚未返回时reset。每seed全部场景总计64771次正常PCM、4407837本地请求/4407836应答＋1次reset丢弃、4562523乘法请求/应答、195588样本请求/应答、1次dummy、406次release，pending最终为0。seed1/7整场仿真分别357590040/357623070ns，不是单job延迟。该TB使用外部私有SRAM服务，不能冒称新stream AXI默认single-scratch或AXI-Lite顶层已通过；真实内部诊断自动收尾另设专项，尚未运行。

完整local综合对照已取得测量：预装载target在`build/kws-fe-sta/20261013-150801-29a6f031/reports/local`完成，流模式target在`build/kws-fe-sta/20261013-151053-a300662b/reports/local_stream`完成。后者18份RTL/include依赖与145239功能快照逐一匹配，差异0；两者约束、part、10ns周期相同。预装载3814 LUT/4565 FF/4 DSP/11 RAMB36＋3 RAMB18；流模式3920 LUT/4612 FF/4 DSP/3 RAMB36＋4 RAMB18，local RAMB36等效块12.5→5（−60%）。hierarchical report中旧samples实例消失、ring为2 RAMB18，证明不是额外并存两套PCM存储。local不含外部scratch/feature SRAM，因此此比例不能冒称完整AXI FE的资源节省。

local流模式内部setup +2.385ns（旧+2.334ns），最差仍opcode→共享乘法输入，6.790ns/13级；全局setup +.799ns（旧+1.079ns），flush输入→begin_ready输出4.966ns/5级。全局hold−.389ns、1049个失败端点；内部hold+.090ns。0 latch/blackbox，仍为未布局、暂定I/O预算下的FPGA估计，不称时序闭合。150801的流模式target曾在Tcl参数个数检查处退出，未进入综合；脚本后改用封闭selector `stream_pcm_on`穿过Windows batch，在Tcl内显式恢复`STREAM_PCM=1`，151053运行成功。未改RTL或约束，失败日志保留，150801整份summary仍为failed，不能把它改写成整轮PASS。

完整AXI-Lite顶层比较已在 `build/kws-fe-sta/20261013-152010-154a0493/summary.json` 完成：旧预装载4771 LUT/5175 FF/4 DSP/13 RAMB36＋3 RAMB18；独立stream候选4906 LUT/5229 FF/4 DSP/5 RAMB36＋4 RAMB18，RAMB36等效14.5→7（约−51.7%），LUT增加135、FF增加54。候选此时只有local数值与早退控制的分项功能证据，完整真实AXI任务仍待执行；综合成功不替代功能资格。旧顶层setup +.710ns、内部+.726ns；stream均为−2.625ns，最差为transport/read_words_q[0]→read_index_q[0]/CE，12.139ns、17级（logic5.078、估算route7.061ns）。两者全局hold−.197ns、内部+.090ns。约束未变、无MCP/false-path，不称100MHz收敛；先完成流式功能矩阵，再针对这条新增控制链作结构切割。
