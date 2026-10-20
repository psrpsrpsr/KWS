# 完整 testplan 与当前覆盖分母的边界（只读审查）

审查依据：[testplan 第 5 节](abi2_w8a8_testplan.md#5-覆盖率oracle-和误报控制)、[129-bin 定义](../../tools/abi2_functional_coverage.py)、[17 类缺口清单](abi2_functional_coverage_plan_20261013.json)。本文件是静态分析，不宣称新增仿真 PASS。

**129 达到 95% 只代表当前 129 个投影达到目标。完整 NPU/KWS 功能覆盖的统一分母尚未定义，百分比应记为未建立；不能用 129+17 作分母。** 第 5 节还要求各里程碑 mandatory directed bins 全命中、P0 测试通过且没有未关闭 blocker，95% 不能替代这些门槛。

后续独立增量：[KWS 执行覆盖](../../output/abi2_kws_execution_coverage_20261013.md)已通过真实 DUT 与审计，固定 69 条指令的接受/成功退休共 138/138 bins 命中。它补充下表“数值 ABI/网络内部”的执行映射观察，未关闭该整类要求；17 个网络边界标签不是中间 tensor 数值检查，138 不与 129 合成完整 NPU 分母。

| 未编码需求 | 已有可复用代码/检查（不等于本轮 PASS） | 还需完成什么 / 依赖 |
|---|---|---|
| CSR 细节及 stall | AXI-Lite selftest、coverage_csr、控制面 checker | 逐寄存器副作用、具体 WSTRB、B/R 等待及稳定性义务；主要是模型与用例细化 |
| START 拒绝原因 | address/unconfigured/busy 测试 | 按缺 model/program、零值/不对齐/端点溢出等原因细分，并绑定零新 DMA；已有 D05 规则可用 |
| 装载快照与忙时 staging | config collector、fixture authentication、busy_config | 内容/fingerprint、发布顺序、inactive staging 与 active 保持义务；不能只观察 generation |
| COMMIT/preflight 拒绝 | commit_reject、preflight、paramfault | 原因 × descriptor 位置 × active 保留/失效；复用已批准语义，不根据 RTL 结果改 golden |
| START BREADY 与完成会合 | w3_test 的 start_stall_reads/core_before_b/no_early_status | 明确顺序 bins 与恰好一次结果；现有非空检查可作为 witness |
| IRQ/STATUS_CLEAR | w3_test 已检查 mask/unmask、STATUS_CLEAR 不清 IRQ、W1C | 各种清除先后、重复清除与下一 START 的独立覆盖义务 |
| 多作业身份/输入 | pair_test 已按两份输入内容选择独立 golden | 同 epoch UID、不同地址/输入、两种到达顺序、旧响应隔离与后继失败；需正确 fixture |
| DMA 长度/地址/strobe | DMA 单元、address_edge、总线 byte checker | 长度 1..16 与地址/选通；顶层固定输出 16 bytes 无法产生输出 3..16 beat burst，须分层映射可达义务，不凑交叉 |
| 背压延时/位置 | backpressure driver/monitor 和独立 60-bin 观察模型 | 当前 10 个恢复 bin 只有合并的 2..31 延时；还缺通道独立性及恢复交叉。60 不与 129 相加 |
| 错误位置/优先级 | readmatrix、RID/LAST/BRESP/BID 测试 | burst × beat、RID × LAST、多错顺序及首错字段保持；现有 18 个 readmatrix 场景压缩为 6 个 RRESP bin |
| poisoned owner 恢复 | d10/d11/d12/missing 与 owner checker | 错误类型 × late 正确响应/反复错误响应/共同恢复 × B/core/消费顺序；不是仅见到 fault 就关闭 |
| ABORT 临界边沿与后继结果 | ar/compute/write/late/completion_abort 测试 | 前/同/后握手、接受/too-late 拒绝、后继 error/abort/reset；当前 7 个 phase bin 只要求紧接 accepted 成功 |
| reset 配置子窗口 | configreset、D08 及 coverage_config | 部分 AW/W、各 loader push、发布前后/响应丢失/BVALID stall；按共同恢复域约定细分 |
| reload 方法/内容 | coverage_reload、真实装载 sequence | 真实 reload/republish/recommit、成功/失败、不同 payload 的独立 golden；当前 12 bin 只是上下文 × 代次数值关系 |
| 数值 ABI/网络内部 | scalar reference、RNE/postop 单元、full69 TB | tie/负数/shift/overflow、SSN/RESADD/SiLU 与层/张量锚点；需要单元+系统映射，不以最终 logits 替代 |
| 100 音频/连续批次 | prepare_abi2_uvm_audio、audio runner/checker | 重新认证原 WAV→A8→packed golden 与 checkpoint/model；在最终快照按样本/批次重跑，sample0 不能覆盖全部音频 |
| 环境负测/最终 suite | checker/selftest、host tests、RTL/AXI/UVM runners | 保留故意破坏被准确拒绝的门禁，在同一最终快照执行完整必需 suite；属于验收门禁，不必硬塞进统一 SV bin |

主要依赖划分：

- **可直接继续实现**：大多数控制面/生命周期需求已有规格与测试骨架，缺观察点、可达交叉、用例补齐及 requirement→witness 映射，不需要泛化为“必须等用户”。
- **需要方法/范围评审**：固定 tensor 长度下不可达组合、同一要求由 unit/full69/UVM 哪层承担、reload 的内容身份、mandatory bins 与真正豁免。先固定分母，再运行；collector 改动后重新编译并建立新快照，不能混入当前冻结批次。
- **数据依赖**：不同模型/程序内容的合法镜像与独立 golden；100 音频原始 WAV、A8、训练/量化 checkpoint 和哈希链。已有路径不代表当前资料已完成重新认证。
- **工具依赖**：原生 statement/branch/condition 报告被本机 xcrg 阻断；toggle/FSM 按安装版本能力记录 N/A。工具缺口不阻止继续补合法功能 coverpoint，也不能用功能计数替代代码覆盖率。

## 恢复执行与失败披露

最终 passing 并集与 attempt 历史分别保留；失败日志不计命中，但失败本身不消失。当前 generator 对未 completed、非 PASS report/audit、来源或快照哈希变化拒绝最终输出。

恢复 checkpoint 必须保留 failed_attempts（case/seed、原始完整 run、原/归档日志及报告哈希）和 recovery_history（原计划、剩余计划、wrapper 哈希、并发限制）。最终报告逐项关联失败 attempt 与后来通过的 case/seed witness；重试成功只说明该次通过，不证明异常根因已解决。原 failed controller 保持原样，resumed controller 明确链接并披露。

两个历史类别不能混淆：

- [旧 v2 superseded 记录](../../build/abi2-uvm-exception-20261013-003522-52c0184e/superseded.json)：首次装载误记 generation 变化后，为修正采样器而主动停止对应内核，三次 exit=3 不是三次自然崩溃，旧结果不合并。
- v3 `covconfig_hard_0@seed=1`：未主动停止却出现 `Simulator command interrupted / Simulation engine not responding`、exit=3，根因未知。恢复执行必须保留该失败记录。

原生代码覆盖工具的历史失败继续单列：既有三种报告参数变体均 `0xC0000005`；[纯 --R 自动保存旧证据](../../build/abi2-codecov-autosave-review-20261013/report.json) 也分别在 s/b 的 xcrg 报告阶段失败，因此不把“移除 explicit save”说成已验证 workaround。`build/` 链接是保留的本机运行证据，未声称已发布到 GitHub。
