# ABI2 异常矩阵闭环工作清单

2026-09-20 开始，2026-09-21 完成。最终 recovery-final 输入与原始日志联合审计 PASS：59 项真实 DUT UVM、23 项 RTL 单测、58 组 DMA-only、21 项 checker 自测、28 项 host 测试通过。详见[阶段报告](../../output/abi2_exception_matrix_report_20260920.md)。仅关闭下表列举的有界定向集合，整个 M3/M4 不整体关闭；D01–D12 不变。

| 组 | 本节点必需范围 | 验证层级 / 当前状态 |
|---|---|---|
| CONFIG | WSTRB 无副作用、非法地址/metadata、11 类 COMMIT 拒绝、active 保留、配置在途共同 flush | PASS：config 8 项＋配置硬复位 4 项 |
| PREFLIGHT | 非法 opcode 首中末；参数 version/type × header/body × 首中末；底层 descriptor/parameter 结构和跨记录错误 | PASS：opcode 首中末、参数 12 组合及修复后推理；结构／跨记录由 RTL 单测补充 |
| READ_RESP | SLVERR/DECERR × 首中末 burst × 首中末 beat，错误地址/首错/排空/下一任务 | PASS：18 个错误位置／响应组合及下一完整任务 |
| WRITE_RESP | SLVERR/DECERR × 单 burst / 4 KiB 拆分的第一、最后 burst；已写内存不回滚 | PASS：6 项；两 beat 输出无独立中间 burst，结构不可达 |
| ID_LAST | RID/BID 隔离、early/missing/late RLAST、首错、结果消费/收尾顺序、匹配响应/共同恢复 | PASS：ownership 8 项、RLAST 位置 6 项和 D10–D12 的 58 组 DMA-only |
| ABORT | AR stall、R 中、compute、AW/W stall、等待 B；接受与 D06 拒绝边界；邻边握手、D07 汇合 | PASS：8 项真实 DUT 场景＋DMA／CSR 邻边单测 |
| RESET | 共同 reset/flush × 输入/计算/输出；配置在途、未产生 completion 的 job 取消；reset 后重装、flush 后复用 | PASS：运行中 12 项、preflight 4 项、配置硬复位 4 项；配置 flush 另计 config 组 |
| CHECKERS | 新增 expected/actual 独立、负测精确命中、拒绝零检查/缺标志/pending、运行前后哈希一致 | PASS：21 项 checker 自测、28 项 host 门槛；联合审计当前哈希／原始日志 |

大节点退出要求：以上必需范围有当前 RTL 的可审计证据，无未修复失败；不可达项有结构证明并列入集中复核。底层单测和真实 UVM 明确区分，不能相互冒充。完整随机稳定性和 100-audio 属于后续节点，不以本清单结束宣称整个 M3/M4 签核。

默认原则：保留已批准 D01-D12；不新增 watchdog/硬件镜像校验；不改变数值 ABI、不丢 accepted 事务、不回滚已生效 W。模型/程序必须经 AXIL 装载，外部 memory 和 NPU 同域恢复；不能通过清空 scoreboard 模拟 DUT 排空。

## 执行记录（按时间顺序；未完成描述为当时状态）

- **第三处同类缺陷：执行子模块硬取消**。v2 `build/abi2-uvm-exception-20260920-232537-388bf4a7/run_1_reset_flush_compute.log` 显示共同 flush 发生在计算期间，BUSY 仍为 1。独立 CIM 复现 `build/abi2-cim-cancel-probe-20260921-001142-9f74f8eb/sim/report.json` 确认 `busy=1 ready=0 state=20 macro_acc_valid=0 completion=0`；其 PASS 只表示旧缺陷成功复现，不是验收。
- v2 三组未完成长回归已停止，保留全部原始日志，不继承为 v3 签核。execute fabric 虽已区分 hard/soft，但 CIM/NFU/shared post-op 仍共用 soft-drain 输入；Macro/存储已共同取消响应，子模块却等待旧响应。新增三个内部同步 hard_flush_i，fabric 分别接线；响应 ready、请求/输出 valid 在硬取消时禁止，直接 idle，软 ABORT 排空逻辑保留。
- v3 执行子模块单测三项通过：`build/abi2-exception-units-20260921-002210-36c45f90/sim/report.json`。CIM 覆盖 weight/SPAD/Macro program/Macro compute 四边界；NFU 与 post-op 分别覆盖两类待响应与 soft drain 后再 hard cancel；各自四次取消后均执行数值恢复检查。后续流水级及统一端到端回归正在进行，尚不宣布节点完成。

- 参数 version/type × header/body × 首/中/末算子：12 次预期失败 + 1 次完整恢复推理 PASS，`build/abi2-uvm-paramfault-20260920-223623-910b8b7e/report.json`。
- 参数 binder/collector：正测及 11 个精确负测 PASS，`build/abi2-uvm-paramfault-selftest-20260920-225539-760777cb/report.json`；合成组件测试，不计 DUT 任务。
- RRESP 18 项及恢复 PASS，`build/abi2-uvm-readmatrix-20260920-224357-77eb308c/report.json`。前一轮残留的 2-job 收尾计数/runner 默认 suite 已修正，失败目录保留。
- AR stall 时接受 ABORT，保持 ARVALID 到握手、排空 16 R、旧任务报错、下一完整任务 PASS，`build/abi2-uvm-ar_abort-20260920-225026-cd4c8429/report.json`。
- **运行中 flush 缺陷**：`build/abi2-uvm-resetmatrix-20260920-224859-11e89173/run_1_flush_read.log` 显示共同 flush 后 STATUS=0x191、下一配置写 SLVERR。代码检查：core 将 hard flush 和 soft abort 都接到 loader 的 drain 型 `flush_i`，loader 停在 ST_DRAIN 等待已被外部 DMA 取消的 LAST，controller 因 child 不 idle 保持 busy。按 Spec §3 已批准 hard-flush 立即取消语义修复，不视为新增用户决策。计划新增 loader 内部同步 `hard_flush_i`，保留旧 `flush_i` 的 soft drain 语义及测试。
- 同目录 hard reset 已完成恢复推理，但测试将 ERROR_INFO 全字错误地期望为 0（实际正常包含 controller phase=0x0b），产生 2 个 checker error；已改为由独立 actual/scoreboard 验证低 8 位 error_code=0，尚待重跑，不计 PASS。
- 所有本轮 D12 PASS 仅作修复前证据。若生产 RTL 改变，必须在新 candidate hash 基线上重新跑本节点矩阵后才能宣称闭环。
- loader 修复后，运行中 `flush_read` / `hard_read` 两项已完成下一完整任务且 UVM error/fatal/pending=0；12 项 RTL 单测通过。此为中间 candidate 证据，不代表本节点关闭。
- **同类 preflight 缺陷已复现**：`build/abi2-uvm-prefreset-20260920-231318-9edaee59/report.json` 的 descriptor/parameter 两个共同 flush 用例均报 `PREFRESET_BUSY`。原 preflight 与其 parameter reader 使用 soft-drain 型 flush，descriptor store/model memory 则已取消旧响应，形成永久等待。计划为这两个内部模块显式传递同步 hard cancel，保留普通 soft drain；同样执行 Spec §3 既有规则，不新增 D13 用户决定。旧失败日志保留。
- 矩阵扩展：运行中 reset/flush 除 AR/R/compute/AW/W/B 外增加 preflight descriptor/parameter 两个边界；底层进一步覆盖 parameter header/body、已有 soft drain 和 held result。内部观察只作取消时刻触发，不作数值 golden，不 force DUT 状态。
- recovery-v2 的 preflight 四场景全部 PASS 并经源码/原始日志复核：`build/abi2-uvm-exception-20260920-232333-5d288fd4/report.json`。
- 复查 TP-RESET 后补齐独立 configuration hard-reset 四场景（pre/post/visible/metadata）：`build/abi2-uvm-configreset-20260920-234043-fc382ff3/report.json` 全 PASS 并复核。复位后发布全部失效、START 拒绝、完整重装、下一完整数值任务成功。这四项独立于统一 runner 的 55 项，因此最终审计要求合计 59 项；本条不表示其余长回归已结束。



## 最终验收

2026-09-21：`build/abi2-uvm-exception-20260921-003141-fa1c9183/accepted-exception-audit.json` passed=true，dut_uvm_cases=59、dma_cases=58、errors=[]。逐项结果和其余报告入口见阶段报告。Host 原始日志及当前捕获输入另行复核通过。所有本轮已发现缺陷均完成修复与最终基线重跑，不继承早期候选的 PASS；未新增用户决策或调整接口合同。
