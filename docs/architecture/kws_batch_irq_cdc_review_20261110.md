# 批量通知的时钟域与验证边界

状态：结构阅读和动态验证进行中，未宣称静态 CDC/RDC 签核。

本轮批量计数、超时、CSR和结果发布均位于 NPU/SYS 域，没有新增异步数据通路。
WFI 门控 CPU 内核不能门控该计时源。实际共享 IRQ 经 FC 事件控制器唤醒路径仍须
通过真实 CPU 测试，不以 testbench 直接拉高 CPU 中断代替。

| 跨域对象 | 当前结构 | 需要检查的契约 |
|---|---|---|
| SYS→串行 ARM | i2s_rx_lifecycle 两级 toggle 同步 | budget/continuous/seq 在请求到ACK期间稳定 |
| SYS→串行 STOP | 两级电平同步 | 请求保持直到真实收尾；失钟不能伪造ACK |
| 串行→SYS stopped/fault/drained | udma_i2s_top 两级同步 | sticky状态与新会话清理顺序 |
| 64位退休计数 | drain toggle + ACK bundled data | 源先冻结计数，再发toggle，ACK前保持 |
| BCLK→SYS失钟检测 | 两级采样，边沿活动计数 | SYS采样频率满足已有约束；高/低停钟均报错 |
| 串行音频→NPU | 既有流式异步FIFO | Gray指针、复位释放和满空同步需静态检查 |
| SYS/PER时钟门控确认 | stop/idle/clock-stopped同步链 | 先排空，再门控，ACK不提前 |

已有同步器部分是手写两级寄存器，不能仅因具有两级就视为布局/时序安全。
需结合目标工艺确认 ASYNC_REG/同步器识别、reconvergence、Gray总线偏斜与
复位释放；未经约束不添加宽泛 false-path 来掩盖问题。

动态检查入口 scripts/fullsoc/run_cdc_sweep.py：四组 SYS/BCLK 比例，复用真实
I2S外部模式测试，覆盖PER停止、STOP、重启、BCLK停低/停高、恢复供钟和系统复位。
测试副本只参数化时钟，不改生产RTL。每组保留日志；这不模拟模拟电路亚稳态。

服务器默认PATH无工具，但实际安装了 SpyGlass X-2025.06-SP2。
LSF 80719 的首轮 FIFO 检查因 mthresh=4096 无法展开33280 bit存储，模块成为
黑盒；报告“零未同步路径”无效。80749 将 mthresh 提高至65536后实际展开，
得到0 Fatal、70 Error、2 Warning、14 Info，未添加waiver。

其中两条 Ac_unsync02 指向 Gray 指针两级同步链中的同步复位条件；一条指向
复位到存储写控制；65位异步读取输出也产生多域扇入报告。其余诊断需按完整
报告逐项归类。模块级初查尚未完整描述读数据由 empty/valid 和指针保护的
FIFO协议，不能把所有报错直接认定为功能故障，也不能自动豁免为误报。
后续需要完善端口域、FIFO协议与复位建模，再决定是否拆分同步链的复位结构；
任何生产FIFO改动都需重新跑整机，不能借用本轮批量IRQ证据。

动态结果：LSF 80650 四组时钟比的失钟/恢复测试通过；LSF 80832 的
`kws_fifo_cdc_boundary_tb` 验证了8槽满/空、输出背压稳定、源停钟排空、目的
停钟、停钟期间系统复位以及恢复后的105条有序数据。此结果不关闭上述静态项。
