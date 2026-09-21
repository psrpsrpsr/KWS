# D10 修复与当前 UVM 验证进度

日期：2026-09-20。用户已批准选择 1：poisoned-drain 只有匹配 RID 的迟到 RLAST 才能释放旧事务。修复完成，12 项单元场景、2 项 AXI smoke、3 项完整 UVM 恢复场景、66 项 host 测试及独立审计均通过。本报告区分当前 D10 RTL 实测和历史基线证据，不把历史通过计为当前全量回归。

## 1. 本轮 RTL 修改

`rtl/v1/abi2_axi/abi2_axi_dma.sv` 的 ST_DRAIN_READ 退出条件由 `r_fire && m_axi_rlast` 改为 `r_fire && m_axi_rlast && !read_id_fault`，复用固定 ID=0 的既有检测。错误 RID 的拍仍接受丢弃，不转发、不释放 owner、不覆盖首错。匹配 RID 的终止拍即使 RRESP 非 OKAY 也可收尾，原任务仍失败。没有增加 watchdog、接口或 CSR。

D10 基线：`docs/verification/abi2_verification_baseline_d10.json`。与 D07 的 43 项文件相比，仅 DMA 文件变化。DMA SHA256：`1e7b35c40cf1fedfd2e7e86ef7a12bb65ed5d2384e3f1899105b37dfd21ea4de`。修复前源码完整保存在 `build/abi2-d10-prefixed-source/abi2_axi_dma.sv`，哈希与旧基线一致。

普通 ST_READ_DATA 的错误 RID 计拍及 LAST 终止仍是原实现，本轮未改。源码审查发现该相邻路径也需单独覆盖、评审；D10 只收紧 missing-RLAST 已进入排空状态后的恢复，不宣称解决所有错误 ID 场景。

## 2. 本轮执行记录

### 修复前失败与修复后单测

- 修复前：`build/abi2-dma-d10-20260920-164340-0c609bcf/report.json`，新合同测试在第 78 次检查、280 ns 的 `wrong RID released owner` 精确失败。XSim 的退出码为 0，但 runner 根据 Fatal 正确判 FAIL。
- 修复后：`build/abi2-dma-d10-20260920-164428-10954439/report.json`，12/12 PASS，共 1,010 checks。交叉：首错 missing-RLAST/RRESP × 错误 RID 到达时结果未消费/同拍消费/已消费 × 匹配迟到拍 RRESP=OKAY/SLVERR。
- 每次包括错误 RID 的 LAST 和非 LAST 拍、8 个观察周期内禁止新任务/地址事务、首错类别/detail/地址保持、匹配 RID 收尾、终止结果恰好一次、下一任务接受并转发一拍。单测最后由 TB 协调 flush 清理，不作为完整推理证据。
- 原有 `abi2_axi_dma_tb`、`abi2_kws_axi_top_smoke_tb` 2/2 PASS；保留目录 `C:/Users/15127/AppData/Local/Temp/achieve_memory-abi2-axi-smoke-a64302d976634668b06d4d570f701d5a`。

### UVM 恢复回归

最终入口 `python scripts/run_abi2_uvm_d10_regression.py`，XSim 2021.1 / UVM 1.2，独立 D10 基线和新 filelist，一次编译展开后顺序运行三个独立仿真：D10 错误 RID 拒绝、既有 D03 missing-last、既有 D09 dual-fault。每个运行完整装载模型/程序，先执行一个错误任务，再执行同 job ID 的 sample0 完整数值恢复任务；不是三个不同语音样本。`run_abi2_uvm_d10.py` 现只作 D10 单场景入口，不再默认选择未注册的旧测试。

最终运行目录：`build/abi2-uvm-d10-regression-20260920-165523-45e8f656/report.json`，整体 PASS，changed_inputs 为空。

| 最终 UVM 场景 | checks | observed | 总 R / W / B | 结果 |
|---|---:|---:|---|---|
| d10fault：先 RRESP、missing-LAST、错误 RID LAST、匹配 RID LAST | 15,171,108 | 28,497 | 523 / 2 / 2 | PASS |
| missinglast：无先前 RRESP 错误、匹配 late-LAST | 15,170,436 | 28,490 | 522 / 2 / 2 | PASS |
| dualfault：先 RRESP、再 missing-LAST、匹配 late-LAST | 15,170,544 | 28,492 | 522 / 2 / 2 | PASS |

三个运行各为 2 accepted/expected/actual/matched（1 个错误任务、1 个恢复成功任务），UVM_ERROR=0、UVM_FATAL=0、pending=0。恢复任务均比对完整 16-byte 输出、输入不变和前后 guard，Macro compute-valid 周期均为 16,667。合计 6 个已接受任务、3 次成功 sample0 推理；每个独立仿真 POR/装载，不是连续 6-job 或 3 个不同样本。d10fault 的错误 RID 与匹配 late-LAST 均计入总线 R 计数，但不作为有效推理输入。

此前 `build/abi2-uvm-d10-20260920-164737-764b1d89/report.json` 的 D10 子运行已完整通过（15,171,108 checks、28,497 observed、pending=0、UVM_ERROR/FATAL=0），但旧两测试因对应 package 未由 HDL top 引入而在 0 时刻 INVTST，整体保留 FAIL。新增 regression top 显式 import 三个测试包，完整新目录重跑；不使用该整体 FAIL 报告作为最终三场景验收。

新增 fault policy 是 uvm_object，driver/monitor/lifecycle collector/test 是 components，HDL top/interface 不属于 component 树。monitor 精确允许本场景一个错误 ID 拍并保留 read_pending；collector 独立跟踪 wrong_seen/late_seen，参考输入和 golden 不取自 DUT 输出。数值成功仍使用原独立 reference/actual/scoreboard。

### Host、自检与保留问题

66/66 host tests PASS。新四项检查证据必需/唯一、错误语义拒绝和 D07→D10 仅 DMA 差异，以及当前 43 项哈希一致。先前两个 host 失败来自历史 D04/D07 测试仍要求当前 DMA 等于旧哈希；改为保留历史基线差异检查，并由 D10 检查全部当前文件，没有放宽硬件 checker。

UVM 首次构建目录 `build/abi2-uvm-d10-20260920-164603-662df213` 因代码复查发现 ERROR_STATUS 全字比较错误而主动中止，未作为通过证据。修正为被动 collector 检查低 8-bit code=0x03、高 8-bit detail=0x13，再启动新目录。旧输入/日志不改写。

审计入口 `scripts/audit_abi2_d10.py` 独立读回日志、版本、退出码、12 组单测及 3 组 UVM 精确标志和当前输入哈希。最终审计 PASS，结果为 `build/abi2-d10-final-audit-20260920.json`；单测核对 10 项输入，UVM 核对 132 项源码/资产/工具库输入。Host 完整输出为 `build/abi2-d10-host-tests-20260920.log`。

## 3. 当前 UVM 到什么阶段

总体已超出“环境搭建”：已能从 AXI-Lite 装载真实 W8A8 模型/程序，经真实 AXI 顶层运行、独立数值比对，并验证一批连续任务和异常恢复。当前主要在 testplan 的 M3 生命周期/异常恢复阶段；M4 同一最终快照全量回归及大样本仍未关闭。

| 方面 | 已有证据 | 仍需完成 |
|---|---|---|
| 工具与 UVC | XSim 2021.1/UVM 1.2；AXI-Lite、AXI64 memory UVC 正负自测；基础 CSR | 更广随机交叉，不以编译通过代替系统验证 |
| reference/scoreboard | 配置 shadow、不可变输入快照、独立 fixture golden、expected/actual 异步匹配、epoch/job 身份；组件精确拒绝负测 | 多样本扩展、更多 reload/generation 组合 |
| AXI 真实任务 | portal 完整装载 full69；505 输入 beats、2 输出 beats、12 logits+4 padding；最终 B/CSR/IRQ 闭环 | 最新 RTL 的完整全量重跑 |
| 连续任务 | 历史 W3c 两个不同真实输入连续运行、跨 4 KiB、同 job ID 复用、guard 检查 | 最新 D10 快照重跑该 pair；更长连续批次 |
| 配置/准入 | D04 六 metadata 零 strobe、非零失效；D05 地址端点拒绝；busy 写保护、inactive staging、idle recommit | 更完整非法配置和切换不同网络/模型 |
| 取消与错误 | D06 晚到 ABORT 拒绝、D07 已接受取消结果汇合；读/计算/写 AW-W-split 取消、RRESP/BRESP、missing-last 恢复 | 普通读状态 RID、BID、early LAST、其他错误位置和更多同拍交叉 |
| flush | D08 COMMIT 发布前/后/响应背压及 metadata 已生效边界，五次独立恢复推理 | loader 中途、部分 AW/W、共同硬复位、全阶段矩阵 |
| 首错与 late RID | D09 首错锁存已批准；D10 本轮修复、12 组 DMA 单测和 3 项完整恢复 UVM 均通过 | 不等于所有多错组合验证完成 |

上述历史证据分别保留各自源码哈希。生产 DMA 已变，不能把所有历史报告自动升级成 D10 当前快照 PASS。

## 4. 语音通过率与覆盖率口径

- 历史 core-only 100 条语音：100/100 位精确功能通过，1,200 logits bytes 一致；分类正确率 97/100。两批各 50 job，不是 AXI/UVM 连续 100 job。
- UVM 已有两个不同真实量化输入的连续任务证据，和大量复用 sample0 的错误/恢复场景。未在最新版 AXI/UVM 上跑完 100 条，也没有本轮重跑音频前端。
- W1 的 SVA 和 covergroup 工具探针已验证，4-bin 探针 100% 只是工具能力，不是 NPU 覆盖率。当前不提供未经采集的整体 coverage 百分比；checks、host tests 和场景数分开记录。

## 5. 后续优先级与复查入口

建议先完成普通读状态 RID/early-LAST、写 BID 等剩余高风险所有权边界；随后冻结 RTL，统一跑必需回归及最新 core-only 100 条，再扩展 AXI/UVM 小样本和 100 条。现阶段不追加性能优化或 ASIC 集成。

规则：`spec/abi2/abi2_interface_contract_spec.md` / `output/pdf/abi2_interface_contract_spec_v1_4.pdf`；需求：`docs/verification/abi2_w8a8_testplan.md`；历史增量：W1/W2a/W2b/W3/W3c、D07、20260917 DMA 恢复、20260920 D08 报告。Spec v1.4 已按 PDF 技能逐页检查 13 页，源 MD 哈希绑定。

本轮遵循 UVM 技能区分对象/组件、独立 oracle 和源绑定证据；保留修复前 FAIL、未完成运行和历史基线，不以批准或 PASS 字符串代替验收。未提交或推送 Git。
