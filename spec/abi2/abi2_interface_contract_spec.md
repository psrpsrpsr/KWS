# ABI2 NPU 接口与已确认规则 Spec

版本 1.6 | 2026-09-20 | 状态：D01-D12 均已获用户确认

2026-11-09 V3 STR1 扩展：本文 finite completion/IRQ bit0 规则作为兼容契约保留。
当前 V3 wrapper 新增结果发布 IRQ bit1，成功发布一条结果不代表会话完成。
新增位、运行中确认、共享 SoC IRQ16 和 CPU 等待顺序见
[STR1 结果中断契约](../../docs/architecture/kws_stream_result_irq_r1.md)。

## 1. 范围、优先级与复查方法

本规范汇总当前单 Macro、W8A8、AXI/AXI-Lite wrapper 的已确认行为，供 RTL、软件驱动和验证共同复查。D06 保留晚到 ABORT 的拒绝行为；D07 批准修复已接受 ABORT 与同拍完成之间的结果汇合竞态，不扩大接受窗口。D08 保留共同 flush 不回滚已生效配置的行为，明确响应丢失后的软件恢复责任。其余规则沿用此前决定。

本文件不替代 ABI2 JSON 中的二进制字段、descriptor、参数记录及数值布局，也不将 provisional model portal 升格为冻结 ABI。涉及二进制合同的变更仍需 ABI 版本评审及所有生成绑定同步。

与架构指南 v1.1、旧 RTL/DV spec 配套阅读：对本文件明确列出的 wrapper/软件规则，以本版已批准条款为补充；不以旧 PDF 中的未来工作描述否定当前实现。发现本规范与 RTL/测试不一致时必须登记并复查，不得静默放宽 checker 或修改硬件。

决策索引：D01 仿真器；D02 排除项；D03 missing-RLAST；D04 metadata 零 WSTRB；D05 张量地址端点；D06 晚到 ABORT；D07 已接受取消与完成仲裁；D08 配置与 flush 重叠；D09 DMA 首错锁存；D10 poisoned-drain 的 RID 匹配。第 8 节补充 staging/IRQ，第 9 节定义 D08，第 10 节汇总 DMA corner cases，第 11 节定义 D09，第 12 节定义 D10，第 13 节定义 D11，第 14 节定义 D12，第 15 节列出证据边界。

## 2. D01/D02：工具及当前范围

- D01：验收使用 XSim 2021.1，当前实际环境为 UVM 1.2。编译通过不等于仿真通过；过程式检查次数不等于原生 coverage 百分比。
- D02：当前不增加硬件镜像 CRC/SHA 校验，不增加 DUT watchdog。软件/host 的镜像校验、fixture 哈希及测试平台超时保护不属于被排除的硬件功能。
- model portal 是可信 bring-up 路径；MODEL_VALID 不证明完整镜像已被硬件校验，也不证明每个声明位置均已写入。软件负责验证镜像、元数据和完整装载。
- 不以 FPGA 上板为目标；现有 10 ns FPGA OOC post-synthesis STA 仅作结构风险参考，不是 ASIC STA/面积签核。当前不扩展 ASIC 集成工作。
- 保持现有 ABI2 W8A8 数值语义及位精确检查；布局和数值规则直接引用 JSON/schema 与生成绑定，不能因流水化改变 golden。

<!-- pagebreak -->

## 3. D03：missing-RLAST 与恢复域

RLAST 是 AXI 读数据 R 通道的 burst 最后一拍标志。ARLEN+1 给出预定 beat 数；RLAST 必须与预定最后一拍一致。missing-RLAST 特指已收到预定最后一拍但 RLAST 未置位，不等于“slave 完全不返回 RVALID”。

### 已批准行为

- 检出 missing-RLAST 后记录故障，触发 core abort；在 core abort 完成并满足结果汇合条件后，对软件报告一次错误。
- 即使错误已经可见，旧 AXI 事务仍未收尾：wrapper 保持 busy/ownership，拒绝新 START，继续等待 late RLAST。
- 不保证若干拍后自动 idle；不得用 soft abort 或清空验证账本来假装总线排空。
- 收到匹配当前事务 ID 的 late RLAST 后可完成旧读事务的收尾，见 D10。若匹配的终止标志永不到达，只能由共同恢复域的 reset/flush 恢复；禁止仅复位 wrapper 而让旧 slave 响应继续存活。

### 软件及验证责任

软件不能只凭 ERROR/IRQ 判定可重新 START，必须确认 busy 已清除且恢复条件满足。若需要硬恢复，必须协调 fabric/slave 与 NPU 的共同恢复域。STATUS_CLEAR/IRQ ACK 不是总线排空操作。

验证必须区分错误报告与事务退休，检查错误只报告一次、旧 owner 保留、新 START 被拒，最后用 late RLAST 或共同恢复明确收尾。观察预算属于 TB，不构成硬件 watchdog。已有 DUT UVM late-RLAST 与配置静止条件下共同 flush 后下一任务成功的证据；共同硬复位及全部重叠场景尚未闭合。

### 一般 soft abort / hard flush 规则

合法接受的 soft abort 停止新工作，但保留已接受事务：读 burst 要 drain；已接受 AW 要完成合法 W/WLAST（未提交数据可用零 WSTRB filler）并消费 B。已接受的数据不能撤销，不要求输出回滚。

hard flush 立即取消本地协议/任务状态，不产生旧任务 completion；只能用于共同同步恢复域。它与保留所有权的 soft abort 不等价。soft abort 不能跳过永不返回的 B；共同 hard flush 可以取消恢复域内旧事务，但不是收到 B 的替代性成功证据。当前不承诺有限拍自动恢复。

<!-- pagebreak -->

## 4. D04：模型 metadata 的 WSTRB 规则

适用对象：0x808、0x80c、0x810、0x814、0x818、0x81c 六个模型 metadata 寄存器。仅在地址、状态、命令等访问条件合法、写请求被接受时应用以下规则。

### 零 strobe 必须严格无副作用

- WSTRB=0：字段数据保持，MODEL_VALID 保持。
- 原来有效，写后仍有效；原来无效，写后仍无效。
- 不能因零 strobe 写清除 MODEL_VALID，也不能借此使模型重新有效。

### 任意非零 strobe 仍使模型失效

按字节 strobe 合并字段数据；只要 WSTRB 非零，就清除 MODEL_VALID。即使写入值与原值相同，或 strobe 仅选择保留字节，也仍使模型失效。此规则不能被优化成“数据确实改变才失效”。

修改 metadata 后，软件必须重新满足并执行模型 publish，再尝试 START。MODEL_VALID=0 时不能启动有效推理；不能仅凭数据读回相同认为模型仍已发布。

### 不改变的行为

busy/非法访问的拒绝优先于零 strobe 无副作用规则；不能由 D04 推导“所有 WSTRB=0 写均必须 OKAY”。显式 MODEL CLEAR、loader push 导致的失效，以及 MODEL PUBLISH 条件保持原实现。

0x800-0x850 仍是 provisional model-loader portal；D04 只批准上述语义，并未冻结整套 portal 地址 ABI，也未增加镜像完整性保证。

### 验证依据

D04 已覆盖六地址零 strobe 保持有效、6×15 种非零 mask 的同值失效、无效状态零写保持、拒绝 START，以及不重新 publish 的零写后完整推理。原始 D04 报告保持其源哈希和执行日期，不将后续文档批准当作新仿真。

<!-- pagebreak -->

## 5. D05：张量地址与固定 AXI profile

每个 tensor base 必须非零、8-byte 对齐，且 base + length（末尾后一地址，exclusive end）能用 64 bit 表示。数学上要求 base + length <= 0xffffffffffffffff；软件必须用检查溢出的加法或先比较上界，不能使用已回绕的 64-bit 加法判断。

### 当前固定张量长度与边界

- 输入：4,040 bytes，即 505 个 8-byte beats。最大合法对齐 base 为 0xfffffffffffff030。
- 输出：16 bytes，即 2 个 8-byte beats；12 个 logits bytes 加 4 个零 padding。最大合法对齐 base 为 0xffffffffffffffe8。
- 输入 base=0xfffffffffffff038、输出 base=0xfffffffffffffff0 均拒绝 START：虽最后实际字节可落在最大地址，但 exclusive end 已不可表示。
- 此为当前 NPU job 的保守约束，不是 AXI 协议禁止访问最大字节地址；不能据此错误收紧通用 AXI monitor。

### 总线 profile 与访问规则

AXI-Lite 为 32-bit 数据、12-bit byte 地址；寄存器自然 4-byte 对齐。AW/W 可独立到达，保持响应背压稳定；未映射、未对齐、只读寄存器写及状态不允许的命令返回 SLVERR。合法访问返回 OKAY。

AXI DMA 为 64-bit 地址和数据、ID=0、AxSIZE=3、INCR、burst 至多 16 beats、至多一个 outstanding，并在 4 KiB 边界前拆分。正常输出 WSTRB=0xff；abort filler 的零 strobe 与正常输出规则分开检查。

### 软件与验证责任

START 前检查地址合法性及模型/程序发布条件；不能将 CSR 拒绝 START 与已接受 START 后的 preflight 错误混为一谈。后者可能已存在 DMA 预取，必须按恢复规则收尾。

D05 的实际 DUT 证据包括两个端点拒绝、零额外 DMA、恢复普通地址后的完整推理。合法最大邻居的检查目前来自独立参考边界测试，不等于已在 DUT 上执行最大地址 DMA。

<!-- pagebreak -->

## 6. D06：core 完成后的晚到 ABORT

批准日期：2026-09-16。用户选择保留拒绝规则；D07 不扩大此取消窗口。

### 可接受窗口与 too-late 拒绝

在请求地址、对齐、WSTRB 和控制 payload 均合法的前提下，现有 CSR 还要求 core_busy=1、core_completion_valid=0、dma_result_valid=0，才允许接受 CONTROL.SOFT_ABORT。上述条件是内部判定语义，不表示软件可直接读取这些内部信号。

STATUS.BUSY 则反映 core 或 DMA 尚忙。因此 BUSY=1 不保证 ABORT 可接受。当 core 已完成、输出 W 已发送、最终 AXI B 尚 outstanding 时，ABORT 返回 SLVERR，不记录新的取消，不替换既有结果；仍持有旧事务直到正常收尾。

若随后 B 正常返回，原成功任务仍报告成功；若发生真实 transport error，按原错误汇合规则报告错误。不能把 ABORT 的 SLVERR 自行解释为任务已经取消，也不能强制将原结果改为 ABORTED。

### 软件操作要求

- 发出 ABORT 后检查 AXI-Lite 响应。too-late SLVERR 表示取消未被接受；继续等待并处理原任务结果。
- 非法地址/payload、idle 等也可能产生 SLVERR，不能把任意 SLVERR 都归因于 too-late。
- 接受 ABORT 也不代表已经 idle；需等待取消结果和必要事务收尾后才能启动新任务。
- ABORT 与 completion 邻近时，以实际命令接受条件和响应为准，不能仅凭稍早读取的 BUSY 决定结果。
- 两种结果都不能撤销已写出的数据；若 B 永久不返回，仍需系统级共同恢复，不承诺 soft abort 能解除停顿。

### 实现与验证注意

不能仅删除 CSR 的 core_completion_valid 拒绝条件来扩窗：core 在 ST_RESULT 不重新执行取消，DMA cancel 标记也不自动成为 ABORTED error。未来若更改合同，必须重新评审取消记录、结果优先级及同拍仲裁。

实际 UVM 已复现 busy/core_done/B-outstanding 窗口下 ABORT=SLVERR，随后 B 返回且原任务数值正确。原报告中 late_abort_contract_approved=false 描述的是本次批准之前的状态，保留原 JSON 不改写；本规范记录后续批准。该定向证据不代表所有同拍边界已验证。

<!-- pagebreak -->

## 7. D07：已接受 ABORT 与完成仲裁

批准日期：2026-09-17。ABORT 返回 OKAY 表示取消已接受；在没有更高优先级真实错误时，该任务必须报告 ABORTED，不能因 core 在接受命令的同拍完成而报告 SUCCESS。返回 SLVERR 的 ABORT 不产生取消副作用，D06 保持不变。

### 接受记录与结果优先级

CSR 保留本任务已接受取消的记录，直到 core 和 DMA 结果汇合或共同恢复清理。寄存取消脉冲可能晚于 core 进入 ST_RESULT，但不能因此丢失已接受取消。保持 core completion payload 的稳定性，不通过改写已保持结果扩大取消窗口。

最终汇合顺序为：DMA 真实错误优先；其次保留 core 失败结果；两者都无错误时，若本任务有已接受 ABORT，报告 ABORTED；否则 SUCCESS。错误和取消只产生一个终止结果，不以取消覆盖原始错误诊断。

### Wrapper 补报的诊断字段

仅当上述补报分支被选中：architectural error code=0x0e，runtime detail=0x5a，debug error source=2（wrapper），error address=0；descriptor index 为 retired_descriptors-1，若 retired_descriptors=0 则为 0。保留既有 core/DMA 错误的 source、detail、descriptor 和地址，不重新编码。

此字段定义补充 wrapper 实现诊断，不改变 ABI2 数值/descriptor 二进制布局，也不冻结 provisional model portal。

### 收尾与软件责任

- 仍等待必要 AXI 事务和最终 B；不能提前置位终止状态/IRQ 或释放旧 owner。
- 已接受或已呈现且需保持稳定的 W payload 不回滚，输出可能部分或全部写出；ABORTED 不保证输出内存未改变。
- 取消结果确认、状态清除及 IRQ 应答后，可启动下一任务；已接受取消记录不能污染下一任务。
- 共同 reset/flush 仍按 D03 清理恢复域；不新增 watchdog，不承诺无响应 slave 下有限拍取消。

验证应覆盖同拍边沿、真实错误优先级、D06 拒绝、取消后同 job ID 再次成功。规则批准不等于完整取消/故障/恢复覆盖关闭；证据见 output/abi2_d07_abort_join_fix_report.md。

<!-- pagebreak -->

## 8. 既有 staging、完成与 IRQ 规则

### 双 bank staging / COMMIT

START 固定当前 active bank、descriptor count、generation 及程序/模型标识。运行期间允许重填 inactive descriptor staging、执行 staging CLEAR 并写其 metadata；这些操作不能修改正在执行的 active 快照。

切换 active bank 的 COMMIT 必须满足 idle/quiescent 和既有合法性条件；busy COMMIT 拒绝。busy 下模型 portal、任务配置、重复 START 和 STATUS_CLEAR 按既有受保护规则拒绝。模型本身不因 descriptor 双 bank 而获得运行中重装许可。

这澄清了早期 testplan 把“busy staging 也拒绝”写得过宽的问题，不是新增加的硬件行为。已验证运行中重填同一份合法程序、第一任务正确、idle COMMIT generation 1→2、第二任务正确；不代表任意新网络/模型替换均已覆盖。

### Completion join 与 IRQ

软件可见完成由 core completion 与 DMA result 汇合；成功 DONE/IRQ 不能早于最终接受的 B 响应。core_done 本身不等于软件任务已结束。

STATUS_CLEAR 清除 DONE/ERROR 等结果状态，但不 ACK IRQ。IRQ_STATUS 的 W1C 单独清除 pending；IRQ_ENABLE 只控制输出门控，屏蔽不能清掉 pending，重新使能时仍应体现 pending。下一次被接受的 START 原子清除旧 pending；被拒绝的 START 不具有该作用。

结果读取、状态清除和 IRQ 确认按软件流程分别完成。D03 是错误已报告但 bus ownership 仍保留的明确情形，不能把“有终止结果”一律等同于“无 outstanding”。

### 推荐的软件流程

先由软件验证镜像并完整装载模型，设置 metadata/publish；准备 inactive 程序并在 idle 时 COMMIT；配置合法 tensor 地址和 job ID，再发 START 并检查响应。等待正常/取消/错误结果时同时遵守所有权和 busy 规则，读出结果后按需分别 STATUS_CLEAR 与 IRQ W1C，再使用下一任务。

job ID 允许复用；验证匹配必须结合 epoch、submission UID 和 generation，不能只靠 job ID 合并前后任务。验证中的取消不允许通过任意清空 expected/actual 账本冒充正常收尾。

<!-- pagebreak -->

## 9. D08：配置操作与共同 flush 重叠

批准日期：2026-09-17。用户选择保留当前实现：共同 flush 取消未完成协议/任务状态，但不回滚此前已生效的配置。配置操作的生效点与主机接收到 AXI-Lite 响应不是同一个事件。D08 不修改 RTL，不改变 D03 的共同恢复域要求。

### COMMIT 的两个边界

- 发布前：若 COMMIT 仍在校验且尚未发布，flush 取消该次校验；原 active 程序保留，不能凭已发出命令推断 generation 已递增。
- 发布后：active bank、descriptor metadata 和 generation 已更新，即使 AXI-Lite B 尚未握手，flush 也不撤销该发布。
- 主机可能未看到 BVALID，或已经看到 BVALID 但尚未以 BREADY 接收；两者都不能仅凭响应未完成推断操作未生效。
- flush 后不补发旧响应，也不重复发布旧任务 completion；已报告的错误不因恢复而产生第二份终止结果。
- COMMIT 发布会切换 active/staging 并清除 staging metadata；盲目重发不保证是原操作的幂等重试。

### 模型、staging 与一般配置

flush 保留已生效的模型/程序配置及存储内容；清除临时协议和任务状态。不保证一组装载写入整体原子完成，也不恢复成 flush 前最后一次主机确认的镜像。已生效的 metadata 非零 strobe 写或 loader push 所造成的 MODEL_VALID 失效，同样不会因 flush 自动撤销；D04 的零 strobe 无副作用规则保持不变。

rst_ni 硬复位与 flush 不等价：不能把 flush 的配置保留承诺外推到硬复位，也不能假设复位后物理存储字节均为零。硬复位后按有效状态重新初始化和装载。

### 软件恢复流程

- 先保证 NPU、互连及相关 slave 位于协调一致的共同恢复域，停止旧事务继续返回；恢复后确认 busy/总线状态。
- 读回 active generation、程序 ID/active 信息、MODEL_VALID 及相关 metadata，与软件记录的预期状态比较，不能只根据驱动“请求被取消”判定命令未执行。
- 对确认已发布且匹配的程序可按状态重用；尚未发布的命令需重新准备 staging 再执行，不盲目重发 COMMIT。
- 若装载在中途被打断或读回不能证明镜像一致，重新初始化装载流程，完整重装、publish/COMMIT 后再 START。MODEL_VALID 和 metadata 不是硬件镜像校验和。

### 验证要求与当前状态

分别覆盖发布前取消、发布后但 B 响应未完成、模型失效写/装载与 flush 重叠。reference shadow 必须按实际已生效操作和恢复 epoch 处理，不能把全部配置清零或全部 pending 命令当作已撤销来凑通过。

2026-09-20 已通过 COMMIT 发布前、发布后响应前、BVALID 背压、metadata 已生效四场景及合法地址 metadata 加强版，五次独立恢复推理均正确；配置静止的 missing-RLAST 共同 flush 亦已有证据。任意 loader push、部分 AW/W、共同硬复位及完整重叠矩阵仍未关闭。

<!-- pagebreak -->

## 10. DMA 取消与错误响应 corner cases

本节汇总既有协议规则及本轮明确的检查边界，配合 D03/D06/D07 使用。以下规则只在软取消确已被接受时适用；不能要求所有 BUSY 窗口均接受 ABORT。

### AW/W 背压与写入效果

- 已呈现且被背压的 AW、W 必须保持 VALID 及 payload 稳定，soft abort 不能撤回或篡改；共同 hard flush 按恢复域合同另行处理。
- AW 等待接受时取消：保持地址请求；一旦该 burst 被接受，按 AWLEN 完成 W/WLAST，并等待 B。尚未呈现有效 W 数据的剩余拍可用零 WSTRB filler 排空。
- W 已呈现但尚未握手时取消：已保持的 WDATA/WSTRB/WLAST 不能改成 filler。它随后被接受时仍可能修改内存；后续未呈现的数据拍可用零 strobe 排空。
- 已接受 AW 的 burst 不能仅因取消而少发 W 或跳过 B。尚未发出、也没有稳定性承诺的下一 burst 不需要再发起。
- 跨 4 KiB 的两个输出 burst：若取消命中首 burst，仍收尾首 burst，但不要求发出未呈现的第二 burst；不能把“固定两拍输出”当作所有取消场景的检查门槛。
- 零 WSTRB 的 WDATA 不定义写入效果；仅被 strobe 选中的字节生效。ABORTED 不保证输出缓冲区未改变，软件不得使用失败/取消任务的缓冲区作为成功结果。

### RRESP/BRESP 与错误结果

输入 RRESP 错误、输出 BRESP 错误分别映射 architectural error 0x03、0x04；missing-RLAST 在没有先前 DMA 错误时记录协议错误 0x05。若已有首错，按 D09 保留首错诊断，但仍执行 D03 的所有权保留与恢复规则。已接受 soft abort 为 0x0e；真实错误优先级仍按 D07，不以取消掩盖 transport error。

发生输入 RRESP 错误时停止新工作，但仍处理已接受读 burst 的必要排空；若预定末拍又缺 RLAST，按 D03 保留 owner 并等待 late RLAST/共同恢复。错误只报告一次，不能误报 SUCCESS。

输出 BRESP 错误不能反向撤销此前已接受的 W。是否已有部分/全部内存写入取决于从设备，错误响应不保证内存未变。本轮 slave 场景保留两个 W 的写入效果，不将该具体内存模型行为提升为所有 AXI slave 的承诺。

### 完成、恢复与复用

最终 B 未收尾时不能按成功或已完成软取消释放旧任务。missing-RLAST 则允许先报错误、继续保持 busy/owner：终止结果记账与总线所有权记账必须分开。late RLAST 仅关闭旧 burst，不增加一份 job 结果，不污染下一 job。

下一 START 必须满足恢复和原有准入条件；复用软件 job ID 不等于复用内部事务身份，仍按 epoch/submission UID 区分。STATUS_CLEAR、IRQ ACK 不替代 DMA drain；无响应 slave 的观察超时只是 TB/软件预算，不是 DUT watchdog。

<!-- pagebreak -->

## 11. D09：DMA 首错锁存

批准日期：2026-09-20。用户选择保留当前 RTL 的首错锁存，不新增硬件逻辑。对于同一任务内被 DMA 检出并记录的错误，首次锁存后保留其错误类别、detail 和错误地址；后续错误不能覆盖首错或产生第二份任务终止结果。首错指硬件实际检测顺序，不是软件获知顺序。

### 诊断与恢复状态分离

后续故障仍必须影响协议收尾和准入控制，不能因为诊断已锁存而忽略 missing-RLAST。首拍 RRESP=SLVERR 后，预定末拍缺少 RLAST：软件错误保持 0x03、错误地址保持首拍地址，而 BUSY/旧读 owner 保持，新 START 被拒。late RLAST 只收尾旧 burst，不改写首错，也不重复报告任务结果。

错误码不是完整故障列表，也不是总线已空闲的证明。软件读出首错诊断后仍须检查 BUSY，按 D03 等待 late RLAST 或协调共同恢复域 reset/flush；STATUS_CLEAR、IRQ ACK 和 soft abort 都不能替代缺失的事务收尾。无 late RLAST 时不承诺有限拍恢复。

### 与既有仲裁的关系

D09 定义同一 DMA 内跨周期错误不覆盖；D07 的 DMA/core/已接受 ABORT/成功汇合优先级保持不变。同拍同时检测多项错误时，当前实现读侧依次选择 RID、RLAST、RRESP，写响应侧选择 BID、BRESP；这是实现选择顺序，不意味着这些组合已全部仿真验证。下一任务正常初始化错误记录；共同恢复按 D03/D08 处理，不允许旧任务诊断污染新任务。

### 定向证据

首拍 RRESP 错误叠加末拍 missing-RLAST 已完成真实 DUT UVM 刻画：验证 0x03 和首拍地址、BUSY 保持、START 拒绝、late RLAST 收尾及下一次完整推理成功。2026-09-20 用户在运行后批准保留该行为。原 report.json 和审计中的 unapproved_characterization 标记保留运行时状态，不回写为批准后新回归；其他组合仍待覆盖。

<!-- pagebreak -->

## 12. D10：poisoned-drain 的 RID 匹配

批准日期：2026-09-20。用户选择收紧 missing-RLAST 后 ST_DRAIN_READ 的退出条件。当前 profile 固定 ARID=0，只有 RVALID/RREADY 握手且 RLAST=1、RID=0 的拍才能关闭该状态持有的读事务；共同恢复域 reset/flush 仍可按 D03 清理旧事务。

### 错误 RID 的处理

RID 不匹配的迟到拍可以接收并丢弃，但无论其 RLAST 为何，都不转发给 core，不释放旧 owner，不允许新任务，不覆盖 D09 首错，不产生第二份任务终止结果。原错误结果尚未消费时保持稳定，消费后也继续保留必要总线所有权。

匹配 RID 的 late RLAST 即使携带非 OKAY RRESP，也可以作为原事务的终止边界；任务本来已经失败，首错不改写，不将该响应当作成功数据。若错误结果尚未消费，收尾后仍须完成原结果握手，不能提前接收下一任务。

### 范围与验证

本次修改仅针对已进入 poisoned-drain 的状态，不重定义普通 ST_READ_DATA 中错误 RID 的计拍/终止语义。后者及 early RLAST 等复合场景保留为独立待验证/评审项，不因 D10 自动视为已覆盖。

RID 匹配是此恢复路径的必要条件，不保证任意损坏响应流都可恢复。若系统无法保证原事务终止后不再出现陈旧响应，应执行共同恢复；固定 ID 本身不能区分跨任务的同 ID 陈旧数据。不新增 watchdog 或额外事务 ID。

修复与实际测试状态见 output/abi2_d10_fix_and_uvm_progress_20260920.md；新增 D10 基线仅改变 D07 基线中的 DMA 文件，历史基线与失败证据保留。

<!-- pagebreak -->

## 13. D11：普通读状态的错误 RID 隔离

批准日期：2026-09-20。用户选择方案 1。当前 DMA 固定 ARID=0，最多一笔 AXI 事务 outstanding；这不表示没有在途事务，而是不允许第二笔重叠。ST_READ_DATA 收到 RID!=0 的握手时，该拍不属于当前 AR，不能计入原 burst 进度，也不能用它的 RLAST 关闭原事务。

### 处理和恢复

立即丢弃错误 ID 数据并终止 core 输入；不增加 read_burst_index，不启动后续 AR/AW。完成 core 输入终止后进入 poisoned-drain。记录一次任务错误，保留 BUSY 和 AXI owner，拒绝新 START。若尚无首错，记录 RID 协议错误（架构码 0x05、detail 0x11、当前期望拍地址）；若已有错误，按 D09 保持原诊断。

后续错误 RID 拍仍不能释放 owner、改写首错或产生第二份结果。只有握手的 RID=0 / RLAST=1，或符合 D03 的共同恢复域 reset/flush，可以清理原总线事务。结果消费与总线清理独立，适用 D10 的结果背压约束。

匹配 RID 的 early RLAST 仍按现有规则报错并关闭事务；本决策不改变这一行为，不扩展 BID、outstanding 数量或 watchdog。固定 RID 无法识别任意跨任务的同 ID 陈旧响应，无法保证旧流彻底结束时仍须共同恢复。

### 验证边界

D11 使用独立 baseline，保留修复前失败日志。首/中/末拍及 LAST=0/1、首错优先级由 DMA 单测覆盖；真实 core 的错误恢复和下一任务数值正确性由独立 UVM 用例检查。实际 PASS 数量与未完成项见 output/abi2_d11_fix_report_20260920.md，不凭规则批准关闭 testplan。

<!-- pagebreak -->

## 14. D12：错误 BID 的写侧隔离与恢复

批准日期：2026-09-20。用户选择方案 1。当前 AWID 固定为 0；错误 BID 的 B 握手不代表已接受写事务完成。不得因此释放原 owner、推进下一 split burst 或接受新任务。

### 诊断与状态

错误 BID 被丢弃，停止后续 AW，按 core 输出流约定收尾；未有首错时记录 PROTOCOL、detail 0x24、当前写 burst 地址，映射到架构错误 0x05。同拍 BID/BRESP 均异常时 BID 优先；已有首错按 D09 保留。已经接受的 W 数据不回滚，也不自动重试。

core 输出终止、匹配 B 返回、错误结果消费是独立事件。core 输出收尾后可以报告一次失败，即使匹配 B 尚未到达；仍保持必要的总线所有权与 BUSY，拒绝 START。重复错误 BID 不改写首错、不再产生结果。

### 恢复判据

握手的 BID=0 可以关闭原写事务，BRESP 非 OKAY 也只作为原失败事务的收尾，不升级为成功或覆盖首错。B 通道没有 RLAST；匹配 B 握手就是该写 burst 的响应边界。匹配响应到达早于 core 收尾时，继续等待 core 和结果消费；结果先消费时，继续等匹配响应。所有必要条件满足后才回到可接受任务的状态。

符合 D03/D08 的共同恢复域 reset/flush 也可以清理旧事务；STATUS_CLEAR、IRQ ACK 和普通 soft abort 不能代替总线收尾。若匹配 B 永不到达，则保持隔离直到共同恢复，不增加 watchdog。固定 ID 不保证识别任意跨任务的同 ID 陈旧响应，系统仍须保证旧流真正结束。

### 证据边界

新增 ST_DRAIN_WRITE 及独立的响应在途/输出收尾状态，不改变合法 BID/BRESP 处理与读侧 D10/D11 规则。独立 D12 baseline 只改变 DMA，历史 BID probe 保留修复前现状。定向单测与真实 AXI-top UVM 的执行范围见 output/abi2_d12_fix_report_20260920.md；批准、实现和完整矩阵关闭分别记录。

<!-- pagebreak -->

## 15. 证据、未关闭项与版本记录

规则批准、代码实现、定向仿真通过、完整覆盖关闭是不同状态。v1.6 新增 D12 错误 BID 的写侧隔离合同；实际执行结果见独立报告，没有将历史通过升级为最新 RTL 的全量回归。

### 已有证据入口（仓库相对路径）

- D04：output/abi2_d04_metadata_noop_report.md。metadata 零写与非零失效、实际完整推理。
- D05：output/abi2_d05_address_contract_report.md。参考边界、实际拒绝及普通地址推理。
- staging：output/abi2_uvm_busy_config_report.md。29 次 busy 拒绝、276-word staging 读回、两任务与 generation 切换。
- D06/abort：output/abi2_uvm_abort_lifecycle_report.md。计算阶段取消后同 job ID 成功；late-abort 拒绝及原任务成功；collector 正负自测。
- DMA 恢复：output/abi2_uvm_dma_recovery_report_20260917.md。7 个 DUT 场景、14 个任务（每场景 2 个），包含写侧取消、RRESP/BRESP、missing-RLAST 两种恢复及后续正确推理；本轮 RTL 不变。
- D07：output/abi2_d07_abort_join_fix_report.md。已接受取消的结果汇合修复与独立回归记录；修复前失败另存，不改写历史证据。
- 连续不同输入：output/abi2_uvm_stage_w3c_report.md。两不同输入、跨 4 KiB 及 collector 自测。
- XSim 注意项：output/abi2_xsim_wait_probe.md。class/virtual-interface 混合 wait 的最小复现及 TB 时钟采样处理，不是 RTL bug。

新增证据：output/abi2_uvm_d08_config_flush_report_20260920.md。D08 五次独立 sample0 恢复推理、自测、62 项 host 测试及联合审计；另有 D09 组合读错误及下一任务成功的定向刻画。生产 RTL 未修改。

### 必须保留的验证边界

已有 AW/W/split 取消、RRESP 首拍、BRESP 输出 burst、missing-RLAST 经 late RLAST/共同 flush 恢复、D08 配置在途边界及 D09 一个组合读错误的定向证据；仍缺其他错误位置、RID/BID、early LAST、共同硬复位、任意装载中途 flush、全部相邻边沿与随机交叉。此前 7 个 DMA 场景分为独立仿真，不能视为无复位连续 14-job 或完整矩阵关闭。

历史 100 条语音为 core-only 的 100/100 位精确功能通过、1,200 logits bytes 一致；分类正确率为 97/100，二者不是同一指标。分为两个 50-job 批次，不是最新 RTL 的 AXI/UVM 连续 100-job 验证。

固定 sample0、行为 Macro、定向正测和精确负测不能外推为真实 Macro 电路签核、任意网络支持或整个 testplan 关闭。每次证据保留源/工具/资产哈希、版本、命令、种子、超时与 pending/error 计数；未经重跑不得更新历史报告哈希或批准前状态字段。

### 来源与维护

二进制权威源：spec/abi2/kws_npu_abi2.json 及同目录 README。实现说明：rtl/v1/abi2_axi/README.md。需求/验收：docs/verification/abi2_w8a8_testplan.md 与 abi2_uvm_traceability.md。当前架构入口：docs/abi2_current_progress.md。

架构 PDF：output/pdf/kws_npu_abi2_architecture_implementation_guide_v1_1.pdf。本 spec 的同版 PDF：output/pdf/abi2_interface_contract_spec_v1_6.pdf；由 scripts/render_abi2_contract_spec.py 从本 Markdown 生成，避免手工维护两个内容副本。v1.0/v1.1/v1.2/v1.3 PDF 保留历史版本。

版本记录：v1.0（2026-09-16），汇总 D01-D06，记录 D06 用户批准保留现状，补齐 staging/IRQ 和证据边界。未来规则调整需新增版本/决策记录；不能用文档改写代替实际 RTL 与验证变更。

v1.1（2026-09-17）：新增 D07 已接受 ABORT 的结果仲裁、错误优先级及 wrapper 诊断字段；D01-D06 不变。

v1.2（2026-09-17）：新增 D08 配置与共同 flush 重叠的不回滚规则、软件状态核对/重装要求；汇总 AW/W/split 取消、零 strobe filler、RRESP/BRESP 和 missing-RLAST corner cases；更新 7 个场景证据与剩余验证边界。未修改生产 RTL。

v1.3（2026-09-20）：新增 D09 首错锁存及诊断/恢复状态分离规则，澄清先 RRESP 后 missing-RLAST 保留 0x03 和首拍地址；补充 D08 定向实测和剩余边界。未修改生产 RTL，未将批准前证据改写为新运行。

v1.4（2026-09-20）：新增 D10，仅匹配 RID 的迟到 RLAST 可结束 poisoned-drain；错误 RID 不释放 owner、不覆盖首错。生产 DMA 增加退出条件，当前回归范围与历史证据分别记录。

v1.5（2026-09-20）：新增 D11 普通读错误 RID 的立即隔离与 owner 保留；D10 历史范围保留，普通状态待决项由 D11 关闭。代码和实际运行报告分别维护。

v1.6（2026-09-20）：新增 D12，错误 BID 保留写 owner，匹配 B 或共同恢复才能清理总线；诊断、core 收尾和结果消费相互独立。D01-D11 不变。
