# FIFO、分层 CDC 与整机变频验证 R1

日期：2026-11-11。类型：验证设施与证据迭代，生产 RTL、模型及 ABI 不变。
沿用硬件复位 batch=10。未推送远端。

## 变更

- 新增 4/8/512 槽、四种种子的 FIFO 随机压力与变频/停钟/复位测试。
- 新增数据和读指针破坏的负向用例，以及 PCM 消费 valid 保护的正反向用例。
- 完整 CPU runner 新增 `--dynamic-clock`，保留真实引脚、内部 I2S 时钟关系、
  裸机 C、IRQ/WFI、逐 logits 比较和结束资源释放检查。
- 新增分层 SpyGlass 诊断入口、正常运行/复位视图区分、可审计分析副本、负向
  消费测试及证据收集器。保留失败尝试，未添加整体黑盒或 blanket waiver。

## 已完成验收

| 项目 | 证据目录（Linux build 下） | 结果 |
|---|---|---|
| FIFO 12 组随机压力 + 2 个负向用例 | `fifo_stress_r4_20261111`，LSF 107546 | 全部符合预期 |
| PCM 消费 valid 正反向 | `cdc_consumer_dynamic_r1_20261111`，LSF 107938 | 正常通过，变异触发 `INVALID_FIFO_WORD_CONSUMED` |
| 真实 CPU 整机变频、拒绝后恢复、AXI 等待 | `cdc_dynamic_smoke_r2_20261111`，LSF 107598 | 20k PCM、24 条 logits 全部正确；3 次结果通知、2 次终态通知、4 次 ISR、3 次 WFI，327 等待周期 |

整机仿真日志计651秒，runner墙钟计652.63秒；6次参考时钟变化。正式报告 `passed=true` 且
`validation_inputs_unchanged=true`。变速会改变内部音频采样率，仅用于功能检查。
首轮 r1 功能断言通过，但因并行开发改变另一验证脚本而被哈希门禁拒绝，保留
失败身份，不冒用为正式通过。

## 静态分析的实际边界

| 视图 | 结果 | 能说明什么 |
|---|---|---|
| FIFO 明确端口域、含复位 | 0 Fatal / 6 Error / 4 Warning | 原 65 位输出报告合为一条总线诊断；复位问题未关闭 |
| FIFO 复位固定释放 | 0 Fatal / 1 Error / 4 Warning | 单独模块输出缺少可见下游消费保护 |
| 会话层正常运行分析副本 | 0 Fatal / 0 Error / 6 Warning | 实际消费链路可被工具分析，但协议及重汇合未签核 |
| NPU wrapper 正常运行分析副本 | 0 Fatal / 0 Error / 16 Warning | 分析扩大到 NPU；不能代替复位、整机和物理验证 |
| 删除消费 valid 的静态负向副本 | 与会话基线相同的 0 Error / 6 Warning | 静态配置漏检该协议错误，不得据此批准 FIFO 整体安全抽象 |
| 数字 SoC 最终 discovery，LSF 108228 | 0 Fatal / 2313 Error / 271 Warning | 正确覆盖三个 NPU 使能；存在黑盒和约束未闭合项，不作签核 |

Gray 重汇合报告明确写着 Gray encoding check DISABLED。ROM 部分逻辑求值深度、
复位 case analysis 与 reset 同时存在等警告保留。SYS/I2S 的复位变化仍需单独闭合。

SoC discovery 采用数字 `pulp_soc` 顶层、生产清单和显式综合分支；排除该层级外
的 pad/FLL、tbtools 与仿真文件服务模块，并记录排除清单。该视图尚缺完整外部
端口、生成时钟与运行模式约束，不能作为整机 CDC 通过证据。原始包含仿真模型
的失败运行也完整保留。

最终 SoC 报告为 `cdc_soc_discovery_r6_20261111`。2313项 Error 中含1771项
Ac_unsync02、494项Ac_unsync01、19项Ac_glitch03、11项Clock_sync06、9项
Reset_sync02、4项Clock_glitch05，另有黑盒/时钟/复位/端口设置诊断共5项。
不能将这些计数直接解释为独立硬件缺陷数。`tc_sram.sv:94` 的 `$urandom`
初始化辅助函数仍被工具拒绝，SRAM被工具自动黑盒化；这不是本轮批准的抽象。
端口报告有1个未完全约束端口，其余含工具推断，仍需逐域审核其语义。

## 交付与下一阶段

- [说明与真实连接审查表](../../architecture/kws_fifo_cdc_evidence_r1.md)
- [实施方案状态](../../plans/kws_fifo_soc_cdc_closure_20261111.md)
- `scripts/cdc/README.md`：复现方式和明确限制。
- `releases/kws-fifo-cdc-r1-20261111/`：日志、源快照、固件、模型 fixture、失败
  尝试、报告和逐文件 SHA256。正式动态证据必须通过收集器断言和本地 ZIP 校验。

归档共7401项、26,445,461字节；CRC、精确文件集合和每项大小/SHA256已全部核对。
ZIP SHA256：`e7f59e1fd04b13fb99470c98a297444c914667df1fd3baafd8e7d3682c21aca3`。

本轮是完成首个重大节点并扩大诊断，不是全部 CDC 计划完成。下一阶段优先补
握手协议性质和精确复位/时钟建模，再决定局部抽象；继续覆盖结果输出活跃期
变频、batch1/10、尾批、屏蔽、慢消费、环满和多会话重启交叉矩阵。
未声称形式证明、板级实测、MTBF 或物理 CDC/RDC 签核；未部署 VAD。
