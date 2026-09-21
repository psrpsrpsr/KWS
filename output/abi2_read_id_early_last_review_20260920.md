# 普通读状态 RID / early-RLAST：复现与待决策略

日期：2026-09-20。D10 RTL 未改；本轮只新增隔离 DMA 测试和报告，尚未定义 D11。按 UVM 验证/调试技能区分现状刻画与合同验收，在错误 ID 处理规则需要确认处暂停。

## 1. 已观察事实

固定 ARID=0、4040-byte 输入、首 burst=16 beats。当前 ST_READ_DATA 检出错误 RID 后会锁存协议错误，但 `rtl/v1/abi2_axi/abi2_axi_dma.sv:392` 仍使用没有 ID 条件的 RLAST 进入 ST_TERMINATE_INPUT；没有 LAST 且未到预定末拍则在 :395 推进 read_burst_index_q。

因此，上次 D10 只修复 ST_DRAIN_READ 出口，不能阻止普通读状态中的错误 RID LAST 提前结束原读事务。错误结果本身不是 SUCCESS，但结果被消费后可以接收新 job。若真正 RID=0 的旧数据随后到达，固定 ID 不能区分它与新 job 数据。

首错记录正常：无更早错误时 RID 故障 detail=0x11、匹配 RID 的 early-LAST 为 0x12；已有首拍 RRESP 错误时保持 detail=0x13 和首拍地址。本轮是 DMA runtime detail 检查，不是软件 CSR code 的新测量。

## 2. 八组定向结果

XSim 2021.1、seed=1，编译一次，8 个独立仿真；每种模式分别无先前 RRESP 错误/有首拍 RRESP 错误。

| 模式 | 刺激 | 当前行为 | checks（无/有先错） |
|---|---|---|---:|
| 0 | 第 4 拍 RID=0、RLAST=1 | early-LAST 报错，结束事务，结果消费后 ready | 45 / 36 |
| 1 | 第 4 拍 RID=1、RLAST=1 | 错误 ID 也结束原 RID=0 事务 | 45 / 36 |
| 2 | 第 16 次握手 RID=1、RLAST=1 | 错误 ID 也结束原 RID=0 事务 | 93 / 48 |
| 3 | 第 4 拍 RID=1、RLAST=0，随后 12 拍 RID=0，末拍 LAST | 总共 16 次握手但仅 15 拍 ID 匹配，仍结束事务 | 58 / 49 |

全部现状刻画成功，共 410 次检查。每次验证坏拍不转发、首错诊断和地址、一次结果握手、重新接受 job 并转发下一拍输入。仅在 mode 3 的仿真结果中，最后一拍 RLAST 本身就可以导致结束；错误 ID 非 LAST 推进内部计数的结论同时依据 :395 的源码，不把该场景当作独立黑盒计数证明。

TB 模拟 core completion/input-ready；后续 job 只验证一拍输入，最终以本地协调 flush 清理。不是完整 UVM、数值推理或系统恢复验证，也不是通过率提升。

入口：`python scripts/run_abi2_dma_read_id_probe.py`。

报告：`build/abi2-dma-read-id-20260920-204747-2f5b3030/report.json`。

独立复核：`build/abi2-read-id-probe-audit-20260920.json`，8 组、410 checks、10 个输入哈希、日志/工具版本/退出码通过。启动时 D10 43 项基线检查通过，无生产 RTL 变化。

## 3. 需要确认的处置规则

推荐选项 1：普通读状态一旦接收错误 RID，记录首错（已有错误则保留），停止向 core 提供正常数据，终止 core 输入并转入保留所有权的 poisoned-drain。该错误 ID 拍不作为原事务有效进度，也不以其 RLAST 关闭原事务；后续按 D10 等待匹配 RID 的 LAST，或共同 reset/flush。可能比当前路径更早报告错误，但只报告一次，报告不等于 idle。

匹配 RID 的 early-RLAST 保留现有规则：任务报错，不作为成功输入，收到所属事务的终止标志后完成故障收尾；不因长度错误自动要求硬复位。若从设备在该终止标志后仍返回旧数据，属于额外违规流，不能靠固定 ID 自动辨别，应共同恢复。

选项 2：任意错误 RID 都要求共同 reset/flush，后续匹配 LAST 也不能自动解除隔离。更保守，但需要更强的保持状态及软件恢复责任，不能仅修改一个条件。

不推荐只给普通状态的 `else if (m_axi_rlast)` 增加 RID 判断：仍须处理错误 ID 是否计拍、core 终止、预计末拍以及结果报告/owner 保留的关系。若批准选项 1，再实施完整状态转移和 directed/UVM 恢复回归；本轮没有先行修改。

写 BID 暂未开展新仿真，先确认读侧这项恢复合同。整体 M3/M4 与最新版 100-audio 状态不变。
