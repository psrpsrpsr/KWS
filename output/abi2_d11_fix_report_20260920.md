# D11 普通读错误 RID 隔离修复与验证

日期：2026-09-20。用户批准方案 1；工具 XSim 2021.1 / UVM 1.2。

## 修改内容

生产 RTL 仅修改 `rtl/v1/abi2_axi/abi2_axi_dma.sv` 的 ST_READ_DATA：错误 RID 分支优先于 LAST 判断，设置 drain_after_terminate，进入 ST_TERMINATE_INPUT，不递增原事务 read_burst_index。core 输入终止后进入现有 ST_DRAIN_READ。只有匹配 RID 的 LAST 或共同恢复可以解除总线所有权。

错误数据不转发，首错锁存和单次任务结果规则不变。matching-RID early LAST 的已有错误/收尾行为不变。没有修改计算数据通路、接口 outstanding 数量、BID 处理或 watchdog。

D11 基线 `docs/verification/abi2_verification_baseline_d11.json` 相对 D10 的 43 项清单仅替换 DMA：SHA256 `c6e8638b985892c1b3f1dd65fd8f120b63a9b69bf54883478c2b4a9a32622df4`，25592 bytes。旧基线和历史报告不改写为新 RTL 证据。

## 测试状态

- 新增 DMA-only 定向测试：10/10 PASS，560 checks。首拍、中间第 4 拍、末尾第 16 拍 × LAST=0/1；中间/末尾位置另覆盖已有 RRESP 首错。检查坏拍不计数、结果消费后保留 owner、第二个错误 RID LAST 不释放、匹配 LAST 释放及下个 job 首拍正确转发。core 为 mock，不代表完整推理。
- 既有 D10 drain 单测在 D11 RTL 重跑：12/12 PASS，1010 checks，覆盖结果未消费/同拍消费/已消费、首错与 late RRESP 组合。
- matching-RID early-LAST 对照：2/2 PASS，81 checks，核对无前错/已有 RRESP 首错时仍按原规则报错并关闭 owner。复用此前 probe 的 mode=0，在 D11 RTL 重新编译运行，不将旧 snapshot 算作新证据。
- AXI smoke：2/2 PASS，DMA 与 AXI top smoke。
- host 检查：70/70 PASS，含 D11 证据标记缺失/重复/错误语义负测及基线差分。不是 RTL 功能覆盖百分比。
- 完整 UVM：4/4 PASS，分别为新 D11、既有 D10、missing-LAST、RRESP+missing-LAST。每个独立仿真包含一个失败任务及一个完整 sample0 成功任务，均核对 16 输出字节、16667 compute cycles；不是连续 8-job 或 100-audio 回归。
- 联合审计 PASS：24 组单测与 4 项 UVM 的精确标记、进程/超时、版本、源/工具/资产哈希及当前 43 项基线均复核通过。smoke 与 host 日志单独保留。

| UVM 场景 | checks | observed | pending | UVM error/fatal |
|---|---:|---:|---:|---:|
| D11 普通读错误 RID | 15171128 | 28497 | 0 | 0/0 |
| D10 drain 错误 RID | 15171108 | 28497 | 0 | 0/0 |
| missing-LAST | 15170436 | 28490 | 0 | 0/0 |
| RRESP + missing-LAST | 15170544 | 28492 | 0 | 0/0 |

## 可复查证据

- 修复前 FAIL：`build/abi2-dma-d11-20260920-210439-de1f8950/report.json`。130 ns，check 17：wrong RID released original owner。
- 新定向 PASS：`build/abi2-dma-d11-20260920-210729-c14d7267/report.json`。
- D10 重跑 PASS：`build/abi2-dma-d10-20260920-210926-161e7dea/report.json`。
- early-LAST 对照 PASS：`build/abi2-dma-early-last-20260920-211603-7fe89419/report.json`，复现 `python scripts/run_abi2_dma_early_last.py`。
- host 日志：`build/abi2-d11-host-tests-20260920.log`，70 tests / OK。
- smoke 日志：`C:/Users/15127/AppData/Local/Temp/achieve_memory-abi2-axi-smoke-0ba43b67faa74c00813ff9f5dddabd9f`。
- 新完整场景：`build/abi2-uvm-d11-fault-20260920-210650-3dc09972/report.json`。
- 既有完整场景重跑：`build/abi2-uvm-d11-regression-20260920-210535-b350fb1f/report.json`。
- 最终审计：`build/abi2-d11-final-audit-20260920.json`；入口 `scripts/audit_abi2_d11.py`。三个单测报告各 10 个捕获输入；新增 UVM 122 个，旧场景快照 132 个，全部未变化。
- 曾有一次运行因 runner 正则多重转义未识别 PASS 标记而判 FAIL：`build/abi2-dma-d11-20260920-210524-9a3026dc/report.json`。原日志保留，修正脚本后重新执行全部 10 项，没有篡改旧报告。

复现入口：`python scripts/run_abi2_dma_d11.py`；`python scripts/run_abi2_dma_d10.py --baseline docs/verification/abi2_verification_baseline_d11.json`；`python scripts/run_abi2_uvm_d11_fault.py`；`python scripts/run_abi2_uvm_d11_regression.py`；`python scripts/run_abi2_axi_smoke.py --keep`。

## 验证范围与文档

新 UVM 场景在正常首 burst 的 index=15 注入 RID=1 / LAST=1，前 15 拍正常；核对架构码 0x05、detail 0x11、错误地址 base+120、零输出写、owner 保留与 START 拒绝。再注入一个错误 RID LAST，最后释放匹配 RID LAST，并以同 job ID 运行真实 sample0 完整任务。driver、monitor 为场景特定的派生 component，故障策略为 object；独立输入/reference 与成功任务数值 scoreboard 保留，通用合法 memory UVC 不放宽。

UVM 日志的 R=16/17/18 是总线实际握手计数，包含被丢弃的错误 RID 拍，并非 core 已接收拍数或 DMA 合法事务进度。D11 的“不计拍”指原读事务 read_burst_index 不递增；单测另作直接断言，因此与总线观察计数并不矛盾。

仅对应 TP-ERR-02/03、TP-RESET-01 的部分覆盖。新增正常读错误 ID 的共同 flush、全部位置与 core/result 背压交叉、BID、随机异常组合及最新 AXI/UVM 100-audio 尚未闭合。首错多位置由单测覆盖，不冒充每个位置均做过完整 UVM。

- 主 testplan：`docs/verification/abi2_w8a8_testplan.md` v1.12。
- 需求追溯：`docs/verification/abi2_uvm_traceability.md`。
- 规则：`spec/abi2/abi2_interface_contract_spec.md` v1.5，第 13 节 D11。
- 同版 PDF：`output/pdf/abi2_interface_contract_spec_v1_5.pdf`，14 页，已渲染逐页检查。

验证技能用于保留修复前失败、明确场景/基线及源哈希边界；PDF 技能用于单源生成与逐页排版检查。本轮不提交或推送 Git，不改动其他任务的计算 RTL。
