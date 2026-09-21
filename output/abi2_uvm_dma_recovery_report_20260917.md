# ABI2 UVM：写取消、DMA 错误与 missing-RLAST 恢复

日期：2026-09-17。状态：本轮 7 个真实 DUT 定向场景通过；后续用户已批准选择 1，配置与 flush 重叠的不回滚合同纳入 Spec v1.2 / D08，重叠场景测试仍待执行。

## 1. 结论与边界

沿用 D07 RTL 基线，本轮没有修改生产 RTL。XSim 2021.1 / UVM 1.2，seed=1，真实 AXI 顶层、原有 Macro 引脚行为模型、完整模型 portal 装载与 full69 sample0 参考数据。每个场景均有故障/取消任务及随后同 job ID 的正确推理；expected 来自独立冻结输入和参考结果，不取 DUT 的 WDATA 作为 golden。

共 5 个真实 DUT 编译快照、7 次独立仿真、14 次接受任务：3 个 ABORTED、4 个 DMA 错误、7 个后续成功。每次仿真开始 POR；每对任务之间不重新装载模型/程序，只有 missingflush 场景在任务间执行共同 flush。不能称为 14 次无复位连续任务，也不是 100 条不同语音回归。

全部普通场景 UVM_ERROR=0、UVM_FATAL=0、最终 pending=0。过程式检查次数不是原生 coverage 百分比。未完成全部错误位置、随机交叉、共同硬复位及配置中途 flush 的覆盖关闭。

## 2. 已执行场景

| 场景 | 关键检查 | 两任务 R/W/B beat 数 | 检查数 |
|---|---|---|---:|
| AW 背压取消 | 已呈现 AW 保持；接受取消后完成所需 burst，两个 W 为零 strobe filler；等待 B；下一任务成功 | 1010 / 4 / 3 | 28,477,952 |
| W 背压取消 | 已呈现的首 W 数据及 strobe 不变；后一拍零 strobe；实际内存保留首 8 字节；下一任务成功 | 1010 / 4 / 3 | 28,477,930 |
| 4 KiB split 时取消 | 第一个单 beat burst 收尾，未发起第二个输出 burst；下一任务成功 | 1010 / 3 / 3 | 28,477,903 |
| missing-RLAST → late RLAST | 第 16 拍无 RLAST；一次 error=05；busy/owner 保留；START=SLVERR；第 17 拍 late RLAST 释放；下一任务成功 | 522 / 2 / 2 | 15,170,436 |
| 首拍 RRESP=SLVERR | 只注入一次；排空该 16-beat burst；error=03；无输出写；下一任务成功 | 521 / 2 / 2 | 15,170,024 |
| 输出 BRESP=SLVERR | 只注入一次；两个已接受 W 的内存效果保留；error=04 而非成功；下一任务成功 | 1010 / 4 / 3 | 28,500,760 |
| missing-RLAST → 共同 flush | 不补发 late RLAST；共同恢复域取消恰好一个读 owner；无重复结果；保留模型/程序且下一任务成功 | 521 / 2 / 2 | 15,170,437 |

共同 flush 测试明确限制：配置通道已经静止，错误结果已被配对记录。新增 shadow 恢复组件仅改变 epoch，保留已知配置；若仍有配置 pending 或未配对任务则 fail closed。没有把未知配置状态直接清账，也没有验证“仅 wrapper flush、slave 继续保留旧响应”。

非法 slave 模式使用专用 driver/monitor 子类，只放行精确目标地址/beat 的指定故障，其余稳定性、ID、LAST、所有权等检查继续工作。通用合法 memory UVC 未放宽。数值 reference、结果 collector、monitor 的职责按 UVM functional verification / architecture discipline 分离。

## 3. 环境自身验证及失败记录

- 写取消 actual collector：6 个正向场景（3 种写效果 × 2 种 CSR/IRQ 回调先后）通过；10 个负向场景各准确触发一次指定 checker，外层判为预期拒绝通过。负向子运行仍为普通 UVM FAIL，未降级错误。
- 主机侧单元测试：58/58 通过，包括新日志门槛的缺失、重复、错误计数/场景检查；这不是 RTL 测试数。
- 首次写取消运行：RTL 仿真均无 UVM 错误，但 runner 正则多写一层转义，外层报告 FAIL；修复后重新编译并重跑全部 3 场景。旧记录保留于 `build/abi2-uvm-write-abort-20260917-005250-714a4ec1/`。
- 首次 collector 自测：duplicate_accept 被重复计入 accepted，继而触发第二个 strobe 错误。已改为报错后不更新状态；完整 6 正向 + 10 负向重新通过。旧记录保留于 `build/abi2-uvm-write-actual-20260917-005429-881bb3e1/`。
- 首次 missingflush 构建：新 package include 未替换正确，编译失败；修正新 TB 后在全新目录重跑。旧记录保留于 `build/abi2-uvm-missing-flush-20260917-011345-514fdec1/`。

本轮未发现新的已证实生产 RTL 错误；上述失败没有被覆盖或改名成 PASS。

## 4. 可复现证据

运行入口（默认 seed=1，各自生成独立 build 目录）：

```text
python scripts/run_abi2_uvm_write_abort.py
python scripts/run_abi2_uvm_write_actual.py --seed 1 --csr-before-irq --all-negatives --stage-timeout 600
python scripts/run_abi2_uvm_missing_last.py
python scripts/run_abi2_uvm_read_error.py
python scripts/run_abi2_uvm_write_error.py
python scripts/run_abi2_uvm_missing_flush.py
```

当前通过报告均为目录下的 `report.json`：

```text
build/abi2-uvm-write-abort-20260917-010514-a7c139b8/
build/abi2-uvm-write-actual-20260917-010524-3af1e31a/
build/abi2-uvm-missing-last-20260917-010423-aaed0488/
build/abi2-uvm-read-error-20260917-010838-462252e4/
build/abi2-uvm-write-error-20260917-011006-aba1b30a/
build/abi2-uvm-missing-flush-20260917-011451-db6182cc/
```

报告保存 compile/elaborate/sim 命令、日志、退出码、超时、fixture/RTL/TB/工具脚本及工具库哈希。独立只读复核 `scripts/audit_abi2_uvm_lifecycle.py` 已重新验证日志及当前输入哈希；汇总 `build/abi2-lifecycle-final-audit-20260917.json` 为 PASS。D07 的 43 文件基线未变化。

## 5. 需求追溯与尚未关闭项

- TP-ABORT-01/02：新增 AW stall、W stall、4 KiB split 的接受取消/排空/再使用证据；并非所有同拍组合已覆盖。
- TP-ERR-01：新增 RRESP 首 beat、BRESP 首个完整输出 burst 的错误恢复；其他 beat/burst 位置、双错误优先级仍待扩展。
- TP-ERR-02/03：新增 missing-RLAST 的 late-last 与共同 flush 两条恢复路径；错误 RID/BID、early LAST、共同硬复位等仍待扩展。
- TP-RESET-01：仅覆盖已报告 missing-RLAST、配置静止条件下的共同 flush。配置/计算/输出阶段的全矩阵仍未关闭。
- fault 专用 monitor/collector 的更多自身负测试、合法随机背压及最终快照的全套回归/100 音频仍待补齐。

## 6. 后续已批准 D08：配置操作与 flush 重叠

这不是本轮仿真发现的新 RTL FAIL，而是展开 TP-RESET-01 配置阶段前的合同澄清点。

源码事实：`abi2_descriptor_store.sv:415` 开始的成功 COMMIT 分支先切换 active bank/metadata、递增 generation，然后进入 COMMIT_RESPONSE；其 `:264` flush 分支保留已发布内容。`abi2_kws_csr.sv:875` 同样保留模型/程序镜像，`:894` 还专门处理刚发布而响应被 flush 取消的窗口。`abi2_axil_adapter.sv:111` 的 flush 则丢弃挂起响应。

因此软件可能没有完成 AXI-Lite B 握手，COMMIT 却已发布。未收到响应不能等同于命令无效。简单重发 COMMIT 不一定等价于重试原操作，因为 active/staging 已经切换、staging metadata 已清除。

用户已批准选择 1：保留现有“flush 取消事务、不回滚已生效配置”的设计；恢复后软件读回 active generation/ID、模型有效状态再决定重用或重新装载。验证分别覆盖发布前取消与发布后响应丢失，不把两者统一算作命令撤销。

如果要求“没有返回 B 响应的配置命令必须全部回滚”，则需要另行设计配置原子性/恢复机制，涉及 RTL、驱动和验证，不能仅更改 scoreboard 期待值。本报告首次执行时该建议尚待确认；后续批准现已写入 spec/abi2/abi2_interface_contract_spec.md 与 output/pdf/abi2_interface_contract_spec_v1_2.pdf（D08）。原始运行 JSON/日志不改写，不将批准视为新测试通过。
