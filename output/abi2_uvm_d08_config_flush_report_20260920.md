# ABI2 UVM：D08 配置在途 flush 验证

日期：2026-09-20。D08 已批准；本轮不修改生产 RTL，使用原 D07 的 43 文件基线。后续用户已批准保留首错锁存，登记为 D09 并写入 Spec v1.3。下文运行时的待决描述保留历史上下文，不改写原始 JSON/审计。

## 1. 已完成的 D08 验证

XSim 2021.1 / UVM 1.2，seed=1；真实 AXI 顶层、原有 Macro 引脚行为模型、完整 portal 装载的 full69 sample0。四个主场景各自 POR、装载一次模型，执行一次被共同 flush 取消的配置请求，然后完成一个真实推理任务。取消的是配置事务，不是一个已接受的推理任务。

| 场景 | 命中的实际窗口 | 恢复结果 | checks / observed |
|---|---|---|---|
| pre | 第二次 COMMIT 已接受、尚未发布，BVALID=0 | active generation 保持 1，staging count 保持 69，旧程序推理成功 | 15,096,676 / 28,750 |
| post | COMMIT 内部成功响应已有效，但 AXI-Lite BVALID=0 | generation 保持已发布的 2，staging metadata 清除，推理成功 | 15,097,021 / 28,750 |
| visible | BVALID=1、BREADY=0 | 响应被 flush 取消，但 generation=2，不重复应用 COMMIT，推理成功 | 15,097,039 / 28,750 |
| metadata | 0x808 非零 strobe 同值写已生效、BVALID=0 | 保留模型失效副作用；重新 publish 后推理成功 | 15,080,269 / 28,472 |

每个场景均为 1 accepted / 1 expected / 1 actual / 1 matched；505 个 R、2 个 W、1 个 B；16 输出字节逐字节验证（12 logits + 4 padding），16,667 个 Macro compute-valid 周期。全部 UVM_ERROR=0、UVM_FATAL=0、最终 pending=0。

### metadata 独立加强测试

原 metadata 主用例在配置 tensor 地址之前执行拒绝 START，因此单独的 SLVERR 不能充分证明是 MODEL_VALID 导致拒绝。为避免该检查盲点，新增独立加强版：先配置合法高 64-bit 输入/输出地址，再进行相同 flush；验证 START=SLVERR、随后公开 STATUS 读回 0x100；重新 publish 后 STATUS=0x190，完整推理成功。该运行 checks=15,080,692、observed=28,479，零 UVM 错误和 pending。

只改了同值 metadata，没有改模型字节，所以本用例可重新 publish 后复用原镜像。这不意味着任意中断装载都只需重新 publish；镜像是否一致不确定时仍须按 D08 完整重装。

## 2. 验证环境变更

- 新增 d08 shadow 组件：按测试事先固定的生效策略维护独立配置状态；已由可见成功响应应用的写不能再次应用。flush 仅处理精确的一个配置 pending，不支持任意清账。
- 新增 CSR checker：把被 flush 取消的请求、已可见但未握手的响应单独计数，不当作正常完成。
- 新增 bridge 组件：分开处理 AXI-Lite epoch 恢复与 memory reset 事件；配置测试要求没有在途推理结果/数据事务。
- 新增只读 HDL witness interface：用于命中内部 COMMIT 请求/发布和 metadata 接受窗口，不驱动 DUT，不向数值 golden 提供数据。
- 加强版使用 sequence 对象扩展合法地址初始化和公开状态读回，不替换 core 或数值参考模型。

按 UVM functional verification 与 architecture discipline 保持 component、sequence/config object、HDL interface 及 observed transaction 的职责分离。通用合法 memory UVC、既有生产 RTL 和旧测试入口均未修改。

## 3. 自测、诊断与可复现证据

新增 shadow/checker 自测：一个正向运行覆盖 pre/post/visible/metadata 四种合成事务，63 次检查、9 个 observed 事件；一个 wrong_target 负向运行准确产生一次 D08_TARGET 错误，外层按预期拒绝通过。负向子运行仍是普通 UVM FAIL，没有降级错误。

主机测试 62/62 通过，日志 `build/abi2-d08-host-tests-20260920.log`；这些不是 62 个 RTL 场景。

发布前场景运行较久时增加过独立只读诊断快照：每 100,000 拍记录 phase、R/W/B、compute 计数，观察到正常计算推进并最终通过，没有证实 RTL 恢复停顿或 wait 问题。该重复 pre 运行不计作新增功能场景。

通过报告（以下目录中的 report.json）：

```text
build/abi2-uvm-config-flush-20260920-143858-ab9ea750/
build/abi2-uvm-d08-metadata-guard-20260920-145114-a8a07575/
build/abi2-uvm-d08-selftest-20260920-144240-89ffef50/
build/abi2-uvm-config-flush-probe-20260920-144801-6fc0f41a/
```

入口：

```text
python scripts/run_abi2_uvm_config_flush.py
python scripts/run_abi2_uvm_d08_metadata_guard.py
python scripts/run_abi2_uvm_d08_selftest.py --all-negatives --stage-timeout 900
```

报告绑定工具/库、fixture、RTL/TB/脚本哈希，保留 compile/elaborate/sim 命令、退出码、超时和 UVM 计数。`scripts/audit_abi2_uvm_d08.py` 对完成报告做独立只读复核，不能只凭一个 PASS 字符串通过。最终联合审计 PASS，结果为 `build/abi2-d08-final-audit-20260920.json`；主场景、自测、加强版、组合错误刻画分别核对 120、50、123、120 个未变化输入，组合错误明确标为 unapproved_characterization。

## 4. 追溯与未关闭范围

TP-RESET-01 / D08 获得上述配置在途边界及恢复推理证据；TP-LOAD-01/03 获得取消后 publication 和准入检查的部分证据。不是整个 reset/flush 矩阵关闭。

第二次 staging 使用同一合法 descriptor 镜像及同一程序 ID，验证 generation/metadata 与数值恢复，不宣称切换成另一个网络已验证。读回 generation/ID 不替代任意 active-bank 故障覆盖。

仍未关闭：任意 loader push 中途 flush、部分 AW/W 配置请求、共同硬复位、所有边沿/随机交叉、所有 DMA 错误位置、最终完整回归和最新 RTL/AXI/UVM 100 音频。D08 主场景加加强版是 5 次独立成功推理，不是 5 个不同语音样本或连续任务批次。

Spec v1.2 是 2026-09-17 的已批准规则快照，其中“配置在途用例待执行”描述当时证据；本报告和更新后的 testplan 记录 2026-09-20 的实际增量。随后用户批准 D09，规则已补入 Spec v1.3 MD/PDF；v1.2 保留历史版本。

## 5. 组合错误：先 RRESP 错误，后 missing-RLAST

批准更新：用户于 2026-09-20 选择保留首错锁存。正式规则见 Spec v1.3 第 11 节 D09；RTL 无需修改。以下保留刻画时的选择分析及证据边界。

场景：首个 16-beat 读 burst 的第 1 拍返回 RRESP=SLVERR，之后第 16 拍不置 RLAST。当前实现锁存首个错误：ERROR_STATUS 保持 0x03，ERROR_ADDR 保持首拍地址；随后 missing-RLAST 仍触发 owner 保留、busy=1、新 START=SLVERR。late RLAST 到达才释放旧 burst，不产生第二份 job 结果。

源码依据：`rtl/v1/abi2_axi/abi2_axi_dma.sv:373` 只有 result_error 为空才记录新的读错误；该拍内优先级为 RID、RLAST、RRESP。`:427` 的 DRAIN_READ 保留旧错误结果和读所有权直到 late RLAST/共同恢复。写 B 通道 `:523` 也只在错误为空时记录，BID 优先 BRESP。D07 的 DMA/core/ABORT 优先级并未明确规定同一 DMA 内先后两个错误是否覆盖。

本轮新增 `scripts/run_abi2_uvm_dual_fault.py` 作为现状刻画，不是用户批准后的合同验收。它同时检查软件可读的错误地址是首拍、busy/owner 保留、拒绝新 START、late-last 恢复及下一任务数值结果。运行及独立审计均 PASS：checks=15,170,544、observed=28,492、pending=0，UVM_ERROR/FATAL=0；2 个 accepted/matched 任务（1 个 DMA 错误、1 个恢复后成功），累计 R=522、W=2、B=2。报告为 `build/abi2-uvm-dual-fault-20260920-145338-cf796e80/report.json`。不能把 characterization PASS 当作规则已批准。

建议保留首错锁存：诊断根因稳定，不让排空阶段后续错误覆盖初始证据。软件不能仅凭 error=0x03 推断总线已经排空；任何错误后都结合 BUSY/owner 恢复状态决定能否重新 START。无 late RLAST 时仍按 D03 执行共同恢复。

另一个选择是允许后续协议错误覆盖先前 RRESP 错误（例如改报 0x05 并改变错误地址）；这需要明确跨周期覆盖与错误结果发布后稳定性的规则，并修改 RTL/验证。当前没有采取覆盖首错的 RTL 变更；新增 D09 明确保留现有首错行为。
