# V3 SoC 时钟门控与外设裁剪合并 R1

日期：2026-11-17。用户已批准实施及指定服务器上传/执行。以 `0dbc8d66a1456873b03065a434a0bb2a9f432746` 为主线，选择移植参考 `v4-soc-jtag-debug-20261111` 的 SoC 增量。NPU 产品仍为 V3；模型、数值 ABI2、STR1 1.1 不变。实现见[架构](../architecture/kws_soc_clock_prune_r1.md)，初版定向证据和最终整机证据分别见[11月16日记录](../versioning/versions/kws-v3-soc-merge-r1-20261116.md)及[11月17日记录](../versioning/versions/kws-v3-soc-merge-fullsoc-r1-20261117.md)。

## 合并边界

- 生产 NPU 继续只选择根 `rtl/kws/`；生产 SoC 继续使用 `soc/pulp_npu_v2/`，保留当前 adapter 位置。
- 保留 CSR batch=10、超时、尾批、环压力、结果成功发布计数、IRQ mask/W1C/同拍优先及真实 CPU ISR/WFI。
- 保留当前 writer、FE/计算、模型调度、会话协议、外部 I2S 失钟恢复和环满错误恢复。
- 添加 SYS-I2S 静态供钟、PER 根 ICG、APB/管理唤醒联锁、CU 时钟归属参数和准确分类。
- 删除生产实例/filelist 中的 CPI、SDIO、HyperBus、uDMA Filter；历史库源码保留。I2S 地址、事件和资源身份保持。
- 添加 V4 已实现的 SoC JTAG 诊断；NPU pause/resume/step/inject 继续不支持。
- 不推送远端 Git；旧 commits/tags/releases 不变。隔离 worktree 不包含原工作区未提交的 CDC/研究改动。

## 阶段与证据要求

| 阶段 | 实施内容 | 放行证据 |
|---|---|---|
| G0 | 冻结 V3 和 donor 身份、逐文件保护表 | 42 项保护内容、schema/绑定一致、来源清单 |
| G1 | I2S 使用 SYS，保留原分频器及外部模式 | 真实串行接收、DIV/BCLK、叶 ACK、失钟/恢复 |
| G2 | 四类外设裁剪、空洞、掩码、pad/TB/filelist 同步 | 原保留接口及负向访问、零通道、真实层级编译 |
| G3 | 根 ICG/APB/manager/CU 精确分类 | 多时钟比、关门中唤醒、AW/W/R/B/内部响应背压 |
| G4 | 当前 CPU/C、batch10、WFI、长流与恢复 | 最终源实际 CPU；门控开/关同源逐 record/logits 对照 |
| G5 | JTAG 诊断及原调试兼容 | 真实 TAP/transport/controller、INIT/trace/bus/权限/复位 |
| G6 | 最终复核与归档 | 新源/工具/fixture/固件哈希、全部成功与失败记录、物理边界 |

当前状态：G0已冻结；G1/G2/G3/G5的代码接入及对应定向检查保持初版证据。G4在最终仲裁修复源完成六组原生Questa真实CPU、batch1/10、短超时、门控开关、拒绝/AXI等待、满环和两次STOP恢复；9会话、705条记录及共同golden对照通过。G6完成新证据归档与恢复输入逐SHA复核。物理/静态签核以及新源码的动态变频不在本次放行范围；V4的历史7595项不作为新源PASS。

整机发现的级联debug仲裁零时间循环已修复，真实串行旧FAIL/新PASS与两CANCEL配置2220项四态差分通过；最终源按全新目录重编译，不复用失败/中止源的数值结论。既有旧release不改，新release为 `releases/kws-v3-soc-merge-fullsoc-r1-20261117/`。

## 必须保留的组合场景

1. batch1/10、硬件复位默认10、不足十条的超时/尾批/压力、mask/W1C竞争。
2. PER 关闭期间持续 I2S 接收；真实 CPU 从 WFI 响应结果 IRQ 并消费原始 records。
3. root 开/关和 CU/APB 访问竞争；地址/数据在背压时稳定，每笔事务副作用一次。
4. STOP、abort、quiesce、reclaim、外部失钟；真实排空和资源归还，不强清在途事务。
5. 48k 真实/合成 PCM、32槽回绕、16槽满环与新会话恢复、非法 descriptor 和 AXI 等待。
6. 固定16k场景与变速功能场景分开；内部时钟变频后采样率和 timeout 毫秒值不能混算。
7. 删除窗口/资源/CG/旧pad选择的负向检查，保留 I2S 直通与现有 uDMA RX epoch/L2退休。
8. JTAG 老链路与新诊断仲裁、物理TRST/INIT、超时迟到、PER准入和NPU busy写拒绝。

## 时钟与发布边界

正常采集会话固定 SYS；按实际 SYS 计算 DIV，频率变更经 STOP/排空/空闲重配后新启。SYS/L2/NPU/IRQ计时器持续运行。当前变速测试不证明无缝固定16k动态跟踪。

动态功能仿真不构成 CDC/RDC/STA、真实 ICG/存储 Macro、功耗或实板签核。新增与既有静态未闭合项逐项保留，禁止全局 false-path/blackbox 来制造通过。
