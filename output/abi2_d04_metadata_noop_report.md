# D04：metadata 零字节写无副作用修复

日期：2026-09-16。用户已批准方案，RTL/UVM 修改及本轮定向验证完成。**D04 本次修复通过；不代表整个 M2/testplan 或当前 RTL 的 100-audio 回归闭合。**

## 修改范围

- [CSR RTL](../rtl/v1/abi2_axi/abi2_kws_csr.sv:1100)：仅在 `0x808/80c/810/814/818/81c` 六个 metadata 写分支给 `model_valid_q <= 0` 增加 `if (|cfg_req_wstrb_i)`。
- 字段仍按原 merge_wstrb 更新。零 WSTRB 保持数据和有效状态；任何非零掩码仍使模型失效，即使写入相同值或只选择保留字节。
- reset、显式 clear、publish、loader push、busy/地址/访问合法性规则不变。未改运算、DMA、Macro 模型或语音资产。
- [配置 collector](../tb/v1/abi2_uvm/reference_models/abi2_uvm_config_collector.svh:121)同步新语义，[W2 自测](../tb/v1/abi2_uvm/tests/w2/abi2_uvm_w2_selftest.svh:139)修正旧预期。
- [新增 D04 test](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_w3_metadata_noop.svh)通过 W3 的 before_start hook 添加定向访问；仍沿用独立参考、被动 CSR/AXI 观察和实际输出 scoreboard，没有替换 golden 或强制 DUT 状态。

遵循 UVM functional-verification/architecture-discipline：sequence 是 object，checker/collector 是 component；期望数据独立于 DUT 结果。未屏蔽错误以适配新行为。

## 实际测试结果

XSim **2021.1 / UVM 1.2**，10 ns TB 时钟。

| 验证项 | 本轮结果 |
|---|---|
| 模型有效时六个 metadata 的 WSTRB=0 | 六处数据保持、STATUS=0x190、shadow 有效；无重新 publish/COMMIT 后直接启动真实任务 |
| 六地址 × 15 种非零 WSTRB | 90 组合全部使模型失效；同值写及保留字节掩码也不例外；STATUS=0x100 |
| 模型已失效时再做零字节写 | 90 次保持失效且数据不变，不意外重新置位 MODEL_VALID |
| 失效模型 START | 90 次 SLVERR，无额外接受任务或 DMA 读写；每组随后 publish 恢复 |
| 最后的真实 sample0 | accepted/expected/actual/matched=1/1/1/1；505 输入 beat、2 输出 beat、1 B；12 logits+4 zero padding 与独立参考一致 |
| 完成顺序和保护 | guard、输入保持、START BREADY 背压、final-B 延迟、DONE/IRQ 和 mask/W1C 检查均通过 |
| 实际计算 | Macro compute=16,667；final B cycle=2,862,677，IRQ cycle=2,862,679；185 个 R beat 早于 START B 握手 |
| W3 普通 UVM 判定 | checks=15,128,819，observed=29,294，pending=0，UVM_ERROR/FATAL=0/0 |
| W2 组件回归 | seed 1/7 两个正测通过；16 个精确 checker 负测均按预期拒绝（每次一个预期 UVM_ERROR，不是普通 PASS） |
| 实际基础 CSR 集成 | seed 1/7 均通过；各 36 个访问、712 checks、pending=0、UVM_ERROR/FATAL=0/0 |
| Host 单测 | 42/42 PASS；这是 Python runner/fixture/audit 单测，不是 42 条语音或 DUT 场景 |

W3 CSR 完成访问数 28,787。TB 结束约 28,627,690 ns，包含模型装载、metadata 边界测试、推理、背压和状态确认，不是纯推理延迟。W3 XSim wall time 120.094 s。逐周期 checks 不解释为独立用例数量或功能覆盖率。

## 证据与基线

- [D04 真实任务报告](../build/abi2-uvm-w3-20260916-004544-d573f944/report.json)：104 个源/资产/基线输入及 8 个工具/库输入；changed_inputs=[]、baseline_mismatches=[]。
- [W2 组件 18 次运行报告](../build/abi2-uvm-w2-20260916-004606-29af722a/report.json)。
- [实际基础 CSR 两次运行报告](../build/abi2-uvm-w2-20260916-004652-3babf926/report.json)。
- [Host 日志](../build/abi2-d04-host-tests-20260916.log)。其中 argparse 错误输出来自预期非法参数测试；unittest 总结果为 OK。
- [只读重新审计脚本](../scripts/audit_abi2_d04.py)已重读三个报告的全部阶段/运行日志、重新执行判定并核验所有输入哈希，全部通过。

保留[原规划基线](../docs/verification/abi2_verification_baseline.json)和[修复前 W3 证据](abi2_uvm_stage_w3_report.md)，不改写旧通过记录。新增 [D04 基线](../docs/verification/abi2_verification_baseline_d04.json)的 `files` 清单仅改变 43 项中的 CSR，`change_scope` 记录原因及旧哈希；继承的 Git/阶段 5T 发布和历史 evidence 信息属于父快照溯源，不代表 D04 已发布或历史测试自动覆盖新 RTL。

与旧哈希一致的已发布 CSR 副本作只读 diff，确认只有六个条件和一行注释变化。其余 42 项基线文件保持原哈希。

## 复现

```powershell
python scripts/run_abi2_uvm_w3.py --baseline docs/verification/abi2_verification_baseline_d04.json --verify-metadata-noop --jobs 1 --seed 1 --stage-timeout 900
python scripts/run_abi2_uvm_w2.py --suite w2 --seed 1 --seed 7 --all-negatives --stage-timeout 900
python scripts/run_abi2_uvm_w2.py --suite w2csr --seed 1 --seed 7 --stage-timeout 900
python -m unittest tools.test_run_abi2_uvm_w3 tools.test_abi2_uvm_fixture tools.test_run_abi2_uvm_w2 tools.test_run_abi2_uvm tools.test_audit_abi2_uvm_runs
```

旧 `--characterize-portal-zero-strobe` 刻意检查修复前的失效行为，不应拿来要求修复后 PASS。W3 默认仍使用旧基线，因此新 RTL 运行须显式指定 D04 基线，不能绕过哈希门槛。W2b 的旧 runner 同样固定旧规划基线，本轮没有重新执行它的 SV 场景；W3 实际任务已使用其参考组件。

本轮只执行一个完整真实输入任务，不是连续两任务或最新版 100-audio；未新增 STA、ASIC 集成、镜像校验、硬件 watchdog、Git commit/push。旧 UVM 目录、其他发布工作区和原语音测试资产未修改。后续优先恢复既定 testplan：实际 collector 负测、连续/不同输入任务和异常生命周期。
