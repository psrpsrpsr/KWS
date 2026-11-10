# STR1 结果中断及 CPU 休眠验收 R1

版本/tag：`kws-fullsoc-irq-r1-20261109`。2026-11-09 实施和运行，11-10
复核、归档。基线为 `57c5011`，Linux `kws_v3_fullsoc_cpu_20261102` 为权威。
本轮本地提交，不推送 GitHub；旧 release/tag 不变。

实现提交 `e6ebbee` 对应上述R1标签。归档的 `verification.log` 被通用日志
忽略规则排除，随后以独立文档提交显式收录，完整校验回执恢复标签为
`kws-fullsoc-irq-r1-verified-20261110`；原R1标签不移动，RTL及证据ZIP未改变。

## 最终行为

NPU writer 成功退休 producer 发布 B 响应后，经会话模块置位 CSR 的结果
IRQ bit1。IRQ_ENABLE/STATUS 位于 0x010/0x014，mask 不丢 pending，W1C 与
新发布同拍时置位优先。经现有 SoC IRQ16 唤醒 CPU，不新增顶层引脚。

裸机 C 默认中断服务、前台排空和 WFI；显式 `--polling` 保留兼容回归，
无 GCC 的旧汇编诊断入口仍轮询。ISR 不代替 consumer 更新或 mailbox ACK。
进入睡眠前关闭全局派发、保留局部中断使能并重新检查工作，防止检查/睡眠竞态。

NPU wrapper 和 SoC source guard 仅放行必要的运行中 IRQ 配置/确认写。
模型、任务等受保护配置仍禁止运行中修改。共享 IRQ16 的诊断故障明确报告。
SoC guard 修正 Debug 0x1a110304 以及 ROM 尾部 [0x1a110898,0x1a1108a0)
只读预取；保留相邻地址、数据窗口和非授权来源的访问限制。

schema revision 4→5，由 schema 重新生成 SV/C 绑定；模型 ABI2、STR1 1.1、
VB31/N32M4 数值和调度、32B结果环、满环终止及重启 warmup 策略不变。
详见 [完整契约](../../architecture/kws_stream_result_irq_r1.md)。

## 实际验收

所有完整 SoC 运行均使用真实 CPU/FPU、I2S pad 输入、原仿真 SRAM和 Macro
数字行为模型，经 LSF normal/asicskl19 运行 Questa 2021.4_2。C 工具链为
此前独立安装的 xPack GCC 10.2.0-1.2，RV32IMC/ILP32。未安装新的系统工具。

| 作业 | 结果 | IRQ / 睡眠证据 | 仿真进程墙钟耗时 |
|---|---|---|---|
| 64213 | 非法描述符恢复后20k真实PCM，24条全部正确；327周期AXI等待 | 24结果IRQ＋2终态IRQ；15401672睡眠周期 | 698.98s |
| 64244 | 48k真实PCM，199条，含83条完整历史结果 | 199结果IRQ＋1终态IRQ；36720446睡眠周期 | 1556.43s |
| 64245 | 环满0x104后两次恢复和主动STOP；24＋18＋18条，积压16/8/8 | 48结果IRQ＋3终态IRQ；42957965睡眠周期 | 1822.68s |
| 64246 | 显式轮询兼容，20k PCM/24条全部正确 | 未启用IRQ模式 | 1432.84s |

每条记录全部12个 logits、序号、generation、frame、warmup和保留字段均
由真实 CPU 校验；结束时释放资源、ACK、DMA/control/NPU/mailbox 空闲。
各报告 `passed=true` 且 `validation_inputs_unchanged=true`，最终 DUT 哈希一致。
恢复用例的60条结果由48次结果通知完成消费，覆盖中断屏蔽期间的通知合并。

最终单元作业64212通过：旧 finite completion语义、新IRQ屏蔽/重启使能/
同拍W1C/flush、结果和producer写失败不通知、33项多来源guard权限检查。
旧 guard 对 active task IRQ 写的拒绝也通过独立负向测试复现。
schema绑定、Python语法、SoC manifests、diff空白检查通过。
历史目录整理的“HDL内容完全不变”检查不适用于本次功能修改，未当作通过项。

## 保留的失败

- 64017：Questa启动未设64位环境，vlib返回126；补齐环境后通过。
- 64018：共享启动诊断未处理，ISR反复进入直到启动超时。
- 64083/64123/64124：明确诊断到 Debug 指令预取0x1a110304被拒绝。
- 64125：取消仍使用待修guard的轮询作业，由64246重新验收。
- 64162：修复WhereTo后继续诊断到ROM尾部0x1a110898被拒绝。

Debug ROM 本就为尾部预取返回零；guard需允许有限的只读预取范围，不能
将启动故障清掉或屏蔽异常来获得PASS。原轮询用例能跑通不代表这条共享
中断路径没有潜伏故障。本轮分别保留旧guard和失败固件/报告。

## 证据与边界

[证据目录](../../../releases/kws-fullsoc-irq-r1-20261109/README.md)包含
2211项文件，ZIP大小7443618 B，SHA-256：
`389d84a5e8ce969fb631bf591aba71b716224ed64a4f9234c8cb96e4a6ad55f9`。
已逐项校验大小、SHA及ZIP CRC，保存成功、失败、取消运行的源码与日志。

最长单会话3秒；不是小时级耐久或任意错误注入的覆盖声明。没有板级
Flash/BSP、中断驱动跨平台可移植性、实体Macro或物理时序/功耗签核。
测试到 core_sleep 不等于测得整芯片节能百分比；唤醒词策略仍按用户决定待定。
