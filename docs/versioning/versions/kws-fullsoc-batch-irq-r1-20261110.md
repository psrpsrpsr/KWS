# STR1 批量结果通知 R1 — 2026-11-10

从已发布IRQ/WFI基线31fb9f3推进；Linux实际工程
`/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110`。
VAD、分数融合及物理功耗签核不在本轮范围。没有修改模型或计算调度。

## 行为

CSR 0x078数量门槛、0x07c SYS周期超时，只允许idle配置。复位仍逐条通知。
C默认十条、32槽、1228800周期超时；保持原始逐条logits，前台排空所有已发布记录。
终态部分批次、超时和剩余四槽的环压力可提前通知。W1C不丢部分批次计数，
新通知同拍优先；新会话清旧计数。schema修订6，由schema生成SV/C绑定。
参见 [架构契约](../../architecture/kws_stream_batch_irq_r1.md)。

## 完整 SoC 实测

均在LSF normal/asicskl19、Questa 2021.4_2上运行真实CPU/FPU、I2S pad、FE/NPU、
L2/DMA及Macro数字行为模型。C使用既有RV32IMC/ILP32 GCC。四项源码哈希相同，
每条全部12个logits、序号/代次/frame/warmup/保留字段由真实CPU校验。

| 作业 | 场景 | 结果 | 结果IRQ | 仿真进程墙钟 |
|---|---|---|---|---|
| 80614 | 20k真实PCM、拒绝恢复、AXI等待327周期 | 24条正确；32槽/batch10 | 3 | 653.82s |
| 80624 | 48k真实PCM；32槽/batch10 | 199条，含83条完整历史 | 20 | 1541.06s |
| 80625 | 同输入；32槽/batch1 | 199条，含83条完整历史 | 199 | 1532.27s |
| 80626 | 16槽满环后两次慢消费恢复并STOP | 24+18+18条；积压16/8/8 | 10 | 1877.74s |

正常长流结果通知减少89.95%，全部原始记录一致，尾部9条已取回。中断合并允许
结果和终态共用一次ISR：batch10长流20次handler/WFI，batch1有200次handler、
199次WFI。睡眠周期分别36809510与36720660；不据此宣称功耗降低89.95%。
各任务释放资源、排空DMA并ACK；环满仍为0x104终止，恢复重建历史。
全部报告passed=true、validation_inputs_unchanged=true。

## 单元与CDC

- 80732最终单元回归：218项CSR检查、writer成功/失败发布及四次压力提醒、33项guard权限通过。
- 80650四组SYS/BCLK比例的真实I2S STOP、停钟高/低、恢复供钟和系统复位通过。
- 80832异步FIFO满/空、背压稳定、源/目的停钟、停钟复位及恢复后105条顺序检查通过。
- 本地schema、Python AST与manifest检查通过；rtl699、sim798项均存在且选择V3。
- 静态SpyGlass初查实际运行，但未通过。80719因mthresh4096造成FIFO黑盒；80749
  提高到65536后0 Fatal/70 Error/2 Warning/14 Info，未豁免。涉及同步复位、
  Gray同步链识别和异步存储读出建模，详见 [CDC记录](../../architecture/kws_batch_irq_cdc_review_20261110.md)。

保留80581提交脚本CRLF导致的环境失败，随后改为LF；未把该次失败算作RTL失败。
原静态检查失败同样保留。动态通过不能替代静态CDC/RDC和物理时序签核。

## 证据与后续

[release](../../../releases/kws-fullsoc-batch-irq-r1-20261110/README.md)含1545项文件，
5807260B ZIP，SHA256 `c4d4835b938f2ae155ef1b37544bf499a4e265945913a3e7643d5441f415983a`。
逐项大小/SHA和ZIP CRC复核通过；生产源、固件、fixture、测试和失败报告可恢复。

本轮完成批量通知功能和所列边界验收；第二阶段的整芯片静态CDC/RDC关闭、
更长耐久及更多总线异常组合仍未完成。最长单会话3秒，不能称小时级耐久验收。
下一步应完善FIFO/顶层域约束和协议建模，评估真实结构问题后再修改并重跑。
无VAD部署、板级启动、实体Macro或功耗结论。本轮仅本地版本提交，不推送远端。
