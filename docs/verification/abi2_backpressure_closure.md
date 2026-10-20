# ABI2 有界随机背压验收清单

状态：2026-09-21 本轮节点验收通过，对应 TP-DMA-02；不是整个 M3/M4 签核。见[最终报告](../../output/abi2_bounded_backpressure_report_20260921.md)与[联合审计](../../build/abi2-uvm-bp-20260921-223406-5324c2f3/accepted-bp-audit.json)。

最终结果：必需实际命中 60/60；新增真实 DUT 仿真 19/19（14 正常 + 5 恢复）、UVC/checker 自测 12/12、既有定向回归 59/59、host 测试 45/45。五通道独立性与同 seed 重放通过。以下是预声明范围和判据，不将本次成功外推至最新版 100-audio 或全部随机错误组合。

## 固定范围

- XSim 2021.1 / UVM 1.2，recovery-final 的 43 项生产/fixture 基线不变。
- 独立 opt-in package，不修改生产 RTL、既有数值 oracle 或 D01–D12。
- memory slave 单 outstanding、ID0、8-byte INCR、burst 1..16；正常响应 OKAY。
- sample0 独立 golden；每次 DUT 仿真连续两个任务，同 job ID、无 reset/reload，普通地址后跨页地址。不称为两个不同语音。
- delay profiles: zero=0, short=1..3, medium=4..15, long=16..31, edge=31, mixed=0..31。每次等待只抽一次；五个随机流使用显式 seed 分开初始化。
- channel 编码：0 ARREADY，1 RVALID offer，2 AWREADY，3 WREADY，4 BVALID offer。
- 每次请求的实际等待周期不包括最终 handshake/offer 那一拍。R/B 的 offer 计时从接受 AR/前一 R handshake/末 W handshake 后的下一采样边沿开始；RREADY/BREADY 等待单独统计，不归因于 slave。
- 观测到 reset/共同 flush 时取消未结束等待；取消事件不计为成功命中，也不豁免取消前已经超界的等待。

## 组件与独立性

`abi2_uvm_bp_cfg` 和 `abi2_uvm_bp_draw` 是 object；driver、timing monitor、coverage subscriber 是 component。
timing monitor 仅观察时钟块采样，发布 timing observation object；coverage subscriber 从观察事件累积 bins，不能读取随机抽取值当作命中。
数值 oracle 仍来自 accepted 配置和独立输入快照，不使用 DUT 返回数据生成 golden。

## 预声明验收 bins

按兼容源码快照合并，DUT 与 UVC 自测分开：

1. 五通道 × 四个实际延迟档（0、1..3、4..15、16..31），20 项。
2. R 的 single/first/middle/last × 四延迟档，16 项；W 的 single/first/last × 四档，12 项。
3. 五通道分别命中普通和跨页任务；用任务场景/地址见证解释，不把单个 burst 跨越 4 KiB 当作合法场景。
4. AR/R 命中页内、页首、恰到页尾的合法 burst；AW/W/B 命中页首和页尾。分类优先页首，再页尾，其余页内。
5. zero 与 edge profiles 分别证明实际零等待和最大 31-cycle；五种单通道 mask 与混合随机均完成完整任务。
6. 连续任务各 505 R / 2 W；合计 65 AR / 1010 R / 3 AW / 4 W / 3 B。两个独立结果匹配，Macro compute=33334，commit/publish=1，pending=0。
7. 选定随机恢复交叉需单独列出已运行的场景和观察触发，不能从正常随机结果外推。
8. 同源码/配置/seed 重放的实际统计一致；同一 channel seed 下，单独启用该通道与同时启用五通道时，该通道的实际 delay/position 分布一致。DUT 的 RREADY/BREADY 反馈等待可以随其他通道时序改变，不纳入通道独立性相等检查。

不要求全笛卡尔积：当前输出只有两个 beat，W middle 不可达；只有两个跨页输出 burst，不存在独立 middle output burst。当前 DUT 不保证产生 RREADY/BREADY 背压，其 stable-stall 触发在 UVC master 自测单独见证，不伪造 DUT 命中。

## 验收证据

- UVC 自测覆盖逐拍稳定性、零/最大等待、观测事件守恒、reset 后 owner 清空；统计器正负测、host parser 损坏证据负测。
- 正常 DUT: golden/guard/地址/ID/LAST/strobe/owner/IRQ 顺序、连续任务守恒，无 UVM ERROR/FATAL、无 timeout。
- 每个 run 保存 seed/profile/mask、工具身份、源码/资产 hashes、命令、原始日志、退出码与 JSON bins。
- custom hit matrix 不等价于原生 statement/branch/toggle/FSM coverage。原生指标没有采集则明确 unavailable。
- 重跑 59 项既有真实 DUT 定向集合，相关自测按修改影响补跑。旧结果不能自动作为新快照结果。
- 发现生产 RTL 疑点保留最小复现，不静默修改 RTL 或放宽 spec/checker。

## 执行入口

`scripts/run_abi2_uvm_backpressure.py --kind self`：先短自测。

`scripts/run_abi2_uvm_backpressure.py --kind dut --profile mixed --seed 1`：两个 sample0 连续任务。

`--kind dut --profile long --mask 1 --mask 2 --mask 4 --mask 8 --mask 16 --workers 2`：单通道施压；每个 case 独立仿真，但 case 内两任务连续。

`--kind recovery`：默认 long/all-channel，flush_read、flush_w、flush_b、abort_read、abort_w 五场景。触发条件要求已经实际观察到至少两拍等待；无无限人工 hold。共同 flush 丢弃旧任务并取消其 scoreboard 期望，soft ABORT 必须完整 drain 并匹配一次错误结果；均随后完成跨页正常任务。

`scripts/audit_abi2_backpressure.py`：联合审计随机报告、55+4 定向回归与 host 测试；缺必需 bins、缺测试类别、raw-log 与汇总不一致、或当前输入哈希变化时拒绝验收。

输出为独立 `build/abi2-uvm-bp-*/report.json`。只有报告及原始日志经过审计后才更新本文件状态。
