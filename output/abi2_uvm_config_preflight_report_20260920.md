# UVM 配置拒绝与 preflight 失败恢复

日期：2026-09-20。当前生产 RTL：D12。工具：XSim 2021.1 / UVM 1.2。本扩展不修改生产 RTL，不增加新的软件合同或硬件能力。

## 实际 DUT 结果

| 用例 | 结果 | 关键证据 |
|---|---|---|
| COMMIT 拒绝及 active 保留 | PASS | 11 次明确 SLVERR、DESC_ERROR 精确匹配、active bank/count/profile/ID/generation 保持；随后原 active 完整推理，修复 staging 并 COMMIT 后第二次完整推理 |
| accepted START 后 preflight 失败 | PASS | 首/中/末 descriptor（0/34/68）各一个非法 opcode；三次 START 都接受、各一次错误结果、精确 BAD_DESCRIPTOR/detail/index；修复程序后第四次完整推理 |

两组运行均 UVM_ERROR=0、UVM_FATAL=0、pending=0。普通 test verdict、精确场景标志、独立 reference、逐拍 monitor 和最终内存比对同时生效。

COMMIT 的 11 个拒绝原因：count=0/68/70、program ID=0、model ID 不匹配、profile 不匹配、首/中/末 descriptor 各缺一个字节、提前 LAST、缺少最终 LAST。缺字节用 WSTRB=7 制造，再以 WSTRB=0 写入确认不会补齐有效位，随后 WSTRB=8 修复。全部拒绝发生在 payload 启动前，AR/AW 均为 0。错误详情分别对应 2/1/5/6/3/4；generation=1 保持。

第一次完整推理时 staging 仍保留缺 LAST 的无效内容，证明它未影响 active bank。之后修复该 LAST，成功 COMMIT 到 generation=2，第二次同 job ID、跨 4 KiB 推理也通过。总计 1,010 R beats、4 W beats、3 B responses，模型只装载/发布一次；两次 16-byte 输出（12 logits + 4 padding）及 guard 均验证。checks=329,430，observed=29,195。

preflight 测试不把 COMMIT 和完整程序语义校验混为一谈：COMMIT 检查完整字节、LAST 和发布 metadata；完整 opcode/形状/参数语义在 START 后 preflight 检查。三个非法 opcode 的程序均可 COMMIT，但 START 后报告 code=0x02、detail=0x03 和精确 descriptor index。三次失败均无 AR/AW、无 Macro compute、输出内存不变。当前 DMA 在 `ST_WAIT_INPUT` 等 post-preflight input readiness，因此本场景不发生预取；不据此删掉 testplan 对未来/其他可达路径 drain 的要求。

第四项修复程序后 generation=5，不 reset、不重载模型、沿用 job ID；505 R / 2 W / 2 B（输出跨页），16,667 Macro compute，16-byte 输出和 guard 均正确。总计 accepted=4、failed=3、successful=1、matched=4；checks=15,336,126，observed=29,632。

## 独立预期与环境自检

preflight reference 只允许指定 descriptor 的 opcode 变为非法值 31，保留 engine/LAST 等其他位。它先验证实际冻结快照上的精确单字节变更，再在独立副本中还原该字节，复用既有全 image/input 字节绑定。原观察对象不修改，错误 expected 不读取 DUT error/status/WDATA；修复后的成功任务使用原数值 oracle。

组件自测 12/12 通过：1 个正测、8 个镜像绑定拒绝负测（错误/额外变更、weight/parameter、缺字节、可变快照、generation、publication）、3 个实际观察负测（错误 detail/index、意外 AR）。负测普通 verdict 为 FAIL，外层仅在恰好出现一次 PREF_BIND/PREF_ACTUAL、无其他错误/超时、pending=0 且精确计数齐全时接受；没有全局错误降级。

联合审计 PASS，重新检查 COMMIT / preflight / 自测分别绑定的 118/120/121 项源码与工具输入、工具版本、退出码、日志和精确计数。主机侧 81 项 unittest 已通过，包含本轮场景标志的缺失、重复、错误计数/索引拒绝；host 测试不计为 RTL 功能覆盖。

自测首轮因 runner 的 test 类名误写为 `abi2_uvm_preflight_selftest_test` 而在时间 0 报 INVTST，尚未执行正文；已修复入口并重跑。该 FAIL 保留于 `build/abi2-uvm-preflight-selftest-20260920-221827-52c586c3/report.json`，不属于 DUT 失败，也不计为通过。

第二轮的正测与三个 actual 负测通过，八个 binder 负测因额外触发 `W2_JOB_NONEMPTY` 而被外层严格拒绝。它们本应没有 expected/actual job，因此修正为一份已接收且明确拒绝的快照、零 emitted、零 matched、零 pending 的独立非空门禁，不调用普通“至少一个已比较 job”的结束检查。没有屏蔽 PREF_BIND 或改宽外层仅允许一次指定错误的规则；失败记录保留在 `build/abi2-uvm-preflight-selftest-20260920-222114-459b0df5/report.json`。

## 文件与复现

```powershell
python scripts/run_abi2_uvm_commit_reject.py
python scripts/run_abi2_uvm_preflight.py
python scripts/run_abi2_uvm_preflight_selftest.py
```

- [COMMIT test](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_commit_reject_test.svh) 与 [运行报告](../build/abi2-uvm-commit-reject-20260920-220924-fd0cc200/report.json)。
- [Preflight test](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_preflight_test.svh)、[独立 reference](../tb/v1/abi2_uvm/reference_models/abi2_uvm_preflight_reference.svh)、[被动 collector](../tb/v1/abi2_uvm/collectors/abi2_uvm_preflight_collector.svh) 与 [运行报告](../build/abi2-uvm-preflight-20260920-221558-8eb4ba31/report.json)。
- [Host 日志](../build/abi2-config-preflight-host-tests-20260920.log)。
- [最终组件自测报告](../build/abi2-uvm-preflight-selftest-20260920-222416-7d378dad/report.json)，[联合审计](../build/abi2-config-preflight-audit-20260920.json)，[审计入口](../scripts/audit_abi2_config_preflight.py)。

## 覆盖边界

新增 TP-LOAD-03、TP-PREF-01、TP-JOB-02 的子场景证据；不关闭整个 M3。当前故意失败的程序仅改变 opcode，尚未覆盖全部非法参数记录、descriptor 几何/地址约束和多错误优先级。COMMIT metadata 拒绝不等于全部 MODEL publish/reload 验证。仍需剩余 abort/reset 邻边、有界随机及最后统一快照回归。历史 core-only 100-audio 的 100/100 bit-exact 和 97/100 分类统计没有在本扩展重新运行；也不能称 AXI/UVM 100-audio 通过。
