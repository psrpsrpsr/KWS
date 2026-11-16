# V3 SoC 门控 裁剪与 JTAG 合并 R1

日期：2026-11-16。用户批准实施；独立分支 `codex/v3-soc-clock-prune-r1`，基线 `0dbc8d66a1456873b03065a434a0bb2a9f432746`。状态：代码合并及模块/子系统定向验收完成；完整CPU/48k门控开关对照尚未完成，不能宣称整机验收通过。

## 实现范围

- 生产入口仍为根 `rtl/kws/` 与 `soc/pulp_npu_v2/`，保留现有adapter位置。参考源为 `v4-soc-jtag-debug-20261111`，不引入其内嵌旧NPU/软件覆盖当前实现。
- 默认SYS-I2S，原分频器保持；默认启用PER根门控，CPU APB与manager增加唤醒联锁，CU增加WAIT_PER及实际掩码分类。SYS/L2/NPU/IRQ计时器持续运行。
- 生产实例/filelist裁剪CPI、SDIO、HyperBus、uDMA Filter，保留旧源码库历史；删除14个HyperBus专用管脚，保留I2S slot3、CG bit3、资源bit4、事件12–15及旧SDIO错误空洞。
- 添加SoC JTAG诊断、双TAP协议、本地缓存/快照/trace/受限bus与保护；原CPU debug/fastboot保留，NPU pause/step/inject继续不支持。
- 当前CSR、writer、FE/计算、模型调度、真实CPU验收C受哈希保护；top/session保留published/start/end/pressure全部连接。batch默认10、timeout/尾批/压力通知、W1C与mask、IRQ16/WFI、32槽及轮询兼容不回退。
- schema revision6、线上常量不变。干净检出LF schema与原工作区CRLF原字节摘要不同；由现有生成器重建SCHEMA_SHA256，其余绑定不变。
- 清单生成器使用受控 `spec/integration/kws_soc_manifest_base_r1/`，不依赖disposable build；新清单包 `filelists_v3_soc_merge_r1.zip`，旧ZIP不变。当前RTL54组/644项，SIM75组/742项；SIM中既有ibex同源分组引用保持。

## 已有本轮证据

| 项目 | 当前实测结果 | 范围 |
|---|---|---|
| 源码保护与生成检查 | PASS，42项保护文件，schema及manifest check通过 | 静态保护，不替代仿真 |
| PER/APB/manager/CU/CSR/writer/guard | 最终统一16项中的对应项目全部PASS | SYS/PER比率、精确/保守/禁用、batch233、writer退休 |
| 真实I2S→512FIFO/PER关闭 | PASS，关闭期间1200个串行word、PER门后0边沿 | 加速数字时钟，含左右槽；不是NPU record或固定16k精度 |
| 外部失钟隔离/恢复 | PASS，89项I2S检查 | 不伪造idle/ACK，恢复供钟后真实退休 |
| padframe裁剪 | PASS，1914项 | 608个移除selector/pad组合及保留路径 |
| 新JTAG | PASS，85项、19命令；12项host离线 | XSim2019.2真实双TAP/transport/controller/guard |
| 外部I2S既有契约 | PASS，30项 | 当前源、独立失钟/资源场景 |
| runner生命周期 | PASS，11项 | 缺历史fixture的首次环境失败保留；恢复两项输入后通过 |
| 原生XSim2021.1整机 | 全54组编译，展开FAIL | 原fpnew_pkg:340工具限制，未删除FPU |
| 显式FPU分析副本 | 全54组编译/展开PASS | 仅副本四函数等价case改写；不是原生工具修复或CPU运行 |

最终统一定向回归16/16 PASS，295项输入及冻结副本哈希前后相同，报告SHA256为`ff3d3363617f3dd941b1daedd467430abc93192e07191ec866e01635123eccf5`。统一回归后仅清理一个I2S测试台的EOF空行，按最终字节重跑I2S 89项PASS；生产RTL未再修改。完整CPU和门控开/关对照受本地工具限制尚未完成。另有当前源7个生命周期场景通过；补充48k子系统长场景主动停止、不计PASS。上表不是对所有计划阶段的通过声明。

## 失败与工具边界

XSim2021.1定向快照启动曾卡住并超时/Access denied，保留失败；2019.2用于后续实际执行。2019.2默认调试配置下真实uDMA有限L2测试出现字节使能不符；相同源的独立配置试验中O0-only仍失败、debug-all-only通过，明确为full-debug配置敏感现象，不能归因仅优化等级。最终定向采用显式O0/full-debug，不修改生产RX或放宽BE检查；各诊断和失败保留。

原生2021.1整机仍在fpnew动态packed-struct索引处展开失败。显式 `--fpnew-compat-overlay` 仅在冻结分析副本把六个合法FP enum的四个辅助函数展开为等价case表，保存原/改文件、编码检查和前后SHA；生产FPU与HEAD逐字节相同。该副本展开不证明FPU所有算术指令或物理时序。

完整CPU本地入口使用已有已编译C固件时，须核验SREC摘要、冻结源码原字节摘要及与当前源仅换行差异、fixture数值资产，再在新RTL上实际执行；旧运行报告不构成新RTL证据。远端源码上传曾被自动审批拒绝，未上传源码；本地路线不依赖该动作。

## 完整 CPU 验收未完成项

已新建本地 `run_fullsoc_xsim.py`，严格认证已有C固件SREC、冻结C/启动/链接源与当前源仅换行差异，以及匹配PCM/模型/golden。工具尝试均保留：

- 75组SIM中的RVFI宏等号经Windows批处理误拆，改用原生响应文件保留完整宏值。
- 显式排除真实tb_pulp_simple不使用的两个tbtools DPI驱动；如TARGET_RT_DPI启用则拒绝排除，CPU/FPU/L2与实际TB保留。
- 2019.2备用tb_pulp时间声明位置不兼容，测试副本同值移位为显式选项。
- 旧JTAG只读TDO的ref形参与连续镜像触发2019多驱动检查。const-ref微探针出现非live采样，明确弃用；阻塞组合镜像保持实时变化的微探针通过，仅作为显式测试选项，不改生产JTAG。
- O0/full-debug全层级随后触发工具内存限制；O2/full-debug独立探针出现EXCEPTION_ACCESS_VIOLATION。均没有CPU功能PASS。
- 2021.1权限提升后的独立CSR启动探针也未得到执行PASS，已限定到本任务引擎取消并留记录，未修改系统设置。

需用支持该现有验证库的Linux Questa重新编译最终源，运行48k batch10/32槽真实CPU的门控开/关逐记录对照，并继续STOP/恢复/AXI等待交叉。已有旧工程PASS不补作本轮证据。源码上传仍需用户明确授权目标；本轮没有上传源码。

## 恢复和边界

架构与运行合同见[合并架构](../../architecture/kws_soc_clock_prune_r1.md)，实施阶段见[计划](../../plans/kws_v3_soc_merge_r1.md)。本轮release位于 `releases/kws-v3-soc-merge-r1-20261116/`，保存新输入、失败与成功报告及来源绑定，避免build清理后丢失。CRC、成员集及逐项SHA以release验证文件为准。

未新增VAD、SYS掉电/AON、电源隔离或保持；未改模型、FE、数值ABI、调度或ring满策略。无板级boot替代固件、实体Macro、物理CDC/RDC/STA或功耗签核结论；既有CDC未闭合项继续保留。原工作区用户Word、CDC、研究文件和两个已删除SoC快照均未改动，未推送远端Git。
