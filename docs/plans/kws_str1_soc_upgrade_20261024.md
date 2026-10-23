# CAF1 / STR1 SoC 升级实施记录

用户已批准实施，并于 2026-10-24 明确本轮聚焦 STR1 协议和 SoC RTL 联调。
麦克风板级格式、实际 SYS/I2S 时钟、CPU 工具链/启动镜像、Macro 实体入口暂不要求确定。
这些条件不用于阻塞本轮功能实现，也不以仿真选择代替平台最终配置。

## 目标与边界

使用 SoC 正式清单选中根目录 CAF1 NPU。通过真实 mailbox、adapter、DMA guard、
控制桥、访问 guard、资源管理器、事件收集器和 I2S 接收器，完成 STR1 启动、
持续串行音频接收、因果 FE/NPU、L2 ring 消费、一次会话最终结果及安全停机/重启。
原普通 4040 B 输入 / 16 B 输出任务继续回归。

模型、Hamming FE、调度 ROM 和整数计算 ABI 不变。STR1 集成协议升级为 1.1。
全 SoC 编译/展开与真实 CPU 执行是不同证据；本轮 CPU 行为由总线模型和 C 主机 mock 验证。
综合、CDC/STA、功耗、板级启动及 Macro 物理签核不属于已完成的功能仿真结论。

## 推进顺序及实现内容

| 阶段 | 交付 | 验收要求 |
|---|---|---|
| P0 | 冻结原始 SoC 1036 文件 / 13603246 B；STR1 1.1 schema 和生成 C/SV 绑定 | 原始逐文件 SHA 可恢复；不修改旧 release |
| P1 | 正式 JSON/TXT 选择根目录新 NPU；三使能默认开启；PER_ID/timeout 透传 | 单一 NPU top/package；分组宏/include 保留；全清单编译/展开 |
| P2 | FINITE/STR1 独立准入、三层 bit1、audio-ready、0/16 完成长度 | 正/负准入和完成保持测试；未装 finite program 也能启动 STR1 |
| P3 | 延迟 DMA 封口；区分外部 quiesce 和 CPU reclaim；处理竞争 RELEASE | 完整链停机/重启；已发出的事务不撤销；超时不伪造归还 |
| P4 | 实际 I2S BCLK/WS/SD 接收；配置合法值和空闲接管修正；64 位冻结 COUNT | 已接收槽字、退休槽、特征和 logits 一一核对 |
| P5 | CPU C 会话 API、串行提交锁、提前初始化 seq/control、uncached L2 合同 | 主机 mock，包括模糊 START/ACK 回复恢复；不宣称 CPU boot |
| P6 | ring 消费/回绕、计数进位、错误包、背压、ABORT/STOP/quiesce/reclaim | 精确帧数/记录数、状态/首因、资源收回；有限任务回归 |
| P7 | RAM/延迟/带宽说明、版本归档、本地提交、8 页 PDF | 绑定最终源码/fixture；逐页检查 PDF；列明未验收项 |

## 本轮联调发现并修复的问题

1. mailbox 的有限任务长度、flags 和 readiness 检查阻挡 STR1；三个能力出口截断 bit1。
2. 原始 DMA guard 过早封口，阻止 NPU 写最终控制状态。
3. 外部 quiesce 无 manager reclaim，却跳过 RELEASE；新增内部 reclaim 来源信号明确责任。
4. 已呈现的 RELEASE 可与 CPU reclaim 竞争；有明确 reclaim 来源且资源属于冻结拥有集合时，
   APB 退休这条冗余 RELEASE，不产生第二个管理命令或 SLVERR。
5. NPU 的禁用 TX 写值与 I2S 合法值检查不符，PDM/DSP 清零操作未开放。
   现在使用合法禁用 TX 配置，并只允许空闲时清零 PDM/DSP。
6. I2S 复位未配置时的动态 supported 阻止 NPU 首次接管。
   空闲状态可接管，ARM/START 仍检查实际格式；测试使用真实 supported 信号。
7. 槽计数饱和形成约 37 小时边界；现在使用 64 位 source/retired/PCM 计数。
   帧编号边界仍存在，单会话约 497 天会明确失败，不宣称无限运行。
8. 终止时只收到半个 logits 包可能永久等待；现在报告协议错误并完成排空。
9. 提供的 SoC 清单遗漏了实际存在的 gpio_input_stage.sv；补入既有源文件。
   默认CPU仿真分支还依赖原工程已有的cv32e40p_wrapper.sv，也已补入正式RTL清单。
10. 启动期已呈现的 CLAIM 与 CPU reclaim 竞争会留下总线 sticky fault；现在对明确
    reclaim 且 reserved/frozen/无 owner 的合法 CLAIM 正常退休，NPU 核对序号和 owner 后结束。
11. 最终控制 burst 先写终态后 B 失败可能留下看似完整的快照；现在 NPU 提升 ERR_AXI，
    CPU driver 对所有错误 mailbox 完成都不信任 control 计数，避免晚到 ABORT 掩盖传输错误。

边界：上述 CLAIM/RELEASE 特例不覆盖任意启动配置写或 START 与 freeze 的逐拍竞争。
后者若在冻结后到达 guard，仍可能进入安全隔离；不声称任意启动拍都能正常取消重启。

## 验收状态更新原则

运行期间的 PASS 只对应其冻结的源码。最终汇总见本轮版本记录和架构文档；
不得把 v0.4 的普通任务/模拟外围通过当作 v0.5 完整链路的证据。
所有失败、手动停止及编译工具限制均保留。

最终生产实现为 `e13d979fc9edd186c94fc5ed4ecc3e8e22a41b3b`。本轮7个模块top、
7个系统场景、67项C主机mock和26项Python测试已通过。系统场景含6种停机/重启的
12次会话，以及20640 PCM→128帧→28条记录的连续流；同一次长场景随后运行2条有限窗任务，
共497检查通过。各报告冻结源码与fixture，详细入口见
[v0.5记录](../versioning/versions/kws-soc-str1-v0.5-20261024.md)。

P0与P2～P6的本轮协议/子系统验收已完成。P1的正式清单和硬件源编译完成，完整展开
尚未通过：原fpnew包在XSim 2021.1报混合语言字段访问错误，工具建议选项重试仍失败。
保留CPU/FPU，未绕过硬件；后续需兼容原SoC的工具重验，不能把子系统PASS扩展为全芯片PASS。
P7以本版PDF、归档和独立恢复记录交付上述明确边界。
