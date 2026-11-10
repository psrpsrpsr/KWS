# STR1 批量结果通知与 SoC 边界验收 R1

状态：批量通知与所列数字边界验收通过；整芯片静态CDC/RDC仍未关闭。
实际证据见 docs/versioning/versions/kws-fullsoc-batch-irq-r1-20261110.md。
范围：可配置批量通知、C 批量消费、SoC corner cases、CDC/RDC 排查。
VAD、关键词策略和十帧分数融合不在本轮范围；保留每条原始 logits。

## 接口与语义

- schema revision 6，数值 ABI 和 STR1 会话线上格式不变。
- CSR 0x078：成功发布数量门槛，1..65535，复位 1。
- CSR 0x07c：从第一条未通知发布起的 SYS 周期等待上限，0 禁用。
- 两项只在 idle 可写；WSTRB 合并后验证，非法写不改变配置。
- 只计算 producer B 成功后的 publication，失败写不通知。
- 达门槛或超时锁存原 bit1，计数重新开始；屏蔽仍保留 pending。
- W1C 只确认通知，不清除未凑满的计数；同拍新通知置位优先。
- 会话开始清历史通知/计数；终态有部分批次时立即通知。
- 正常 STOP/错误的 mailbox IRQ 不经过批量门槛，CPU 必须排空尾批。
- C 默认门槛10、32槽、超时1228800 SYS周期（仅12.288MHz用例对应100ms）。
  超时不是绝对毫秒配置，其他平台须按时钟调整。软件必须检查门槛小于环容量。
- 硬件 reset 默认仍是逐条通知。轮询与门槛1可作为对照。

## 验收矩阵

| 层级 | 场景 | 判据 |
|---|---|---|
| CSR | 门槛1、9/10/11发布边界、非法0和溢出值、busy写 | 恰在规定条件置位；错误配置不生效 |
| CSR | timeout前一拍/到期、空批次、终态部分批次 | 不提前、无空批周期中断、尾批不遗失 |
| CSR | W1C与发布/timeout同拍、mask/unmask | 新通知优先且不丢pending/部分计数 |
| CSR | flush/start/restart | 不携带旧会话计数或pending |
| DMA | record或producer写失败、背压 | 仅成功发布纳入批次，错误正常终结 |
| CPU/SoC | 20k真实PCM、32槽、batch10 | 24条原始记录逐字段一致，IRQ减少且真实WFI |
| CPU/SoC | 48k真实PCM、batch1与10 | 各199条、83条完整历史；所有logits一致 |
| CPU/SoC | 16槽兼容、满环、两次重启、慢消费、STOP | 保持既定满环终止语义；排空、释放、ACK |
| CPU/SoC | AXI等待、非法描述符恢复、共享故障 | 明确报错/恢复，不以屏蔽故障获得PASS |
| CDC/RDC | I2S↔SYS、配置ACK、异步FIFO、外部失钟 | 域清单/同步器结构检查与异步时钟场景证据分开 |

静态CDC工具可用性、STA约束与物理亚稳态签核单独记录。
RTL随机相位仿真不等于CDC签核；外部永久失钟保持隔离直到供钟恢复或系统复位。
环剩余四槽时按缓存 consumer 保守提前通知；极小环至少在第一条发布时提醒。
该提醒已通过 writer/CSR 单元验证，不保证 CPU 永不超时。

## 证据规则

Linux 新目录 kws_v3_batch_irq_20261110，保留旧工程与失败运行。
EDA 必须通过 LSF；每次使用新输出名，冻结源/fixture/固件哈希。
通过节点后新增版本记录并提交；未闭合项继续推进，不标记整轮完成。
