# V3：仅 STR1 持续监听的 NPU 修改计划

日期：2026-10-27。状态：**规划，尚未实施**。本次用户授权为发布 V2 和制定 V3 计划，不包含开始修改 V3 RTL。

2026-10-28 更新：用户进一步要求整合 N32/M4 Macro 和新 BN/ReLU 模型，后续总入口为
[V3 统一迁移计划](kws_v3_integrated_migration_v1.md)。本文保留 STR1 裁剪细节；其中“模型不变”
和 67548 B 仅适用于原单项方案，不能代替新组合目标。

## 1. 版本目标与边界

V2 是当前 CAF1/CFP1、Hamming FE、STR1 ABI 1.1 的双模式 SoC/NPU 实现；冻结入口见
[V2 版本记录](../versioning/versions/kws-v2-20261027.md)。V3 的产品顶层只接受 STR1
持续监听任务，删除有限窗任务的专用存储和控制路径。保留每 10 ms 滑窗输出、模型加载、
generation、I2S 所有权、结果 ring、STOP/ABORT/quiesce/CPU RECLAIM 以及错误隔离。

“仅持续监听”仍需要能够启动、停止和重启会话；不是上电后不可控地永远运行。
正常停止排空已经接收的完整帧，不增加有限语句尾部补零，不把取消产生的残帧当作正常输出。
V3 不默认加入 VAD、触发抑制、模型重训、参数压缩或数值位宽缩减。这些属于后续独立版本，
避免同时改变协议、存储和算术，导致无法定位差异。

## 2. 保留、删除与接口变化

| 范围 | V3 动作 | 约束 |
|---|---|---|
| `rtl/v1/soc/abi2_kws_axi_top.sv` | 建立明确的 STR1-only 产品顶层，并由 SoC 正式 filelist 选择 | 保留 CPU 控制从口、L2 AXI 主口、CU 控制主口、I2S、Macro、复位/中断/回收接口 |
| `abi2_kws_dual_core.sv` | 从共享实现提取专用 stream core，去掉 finite 仲裁与专用状态机 | 不简单绑零端口假装 RAM 已消失；检查 elaborated/synthesized hierarchy |
| `kws_npu_stream_top.sv` | 作为已有纯流计算路径参考 | 不能直接替换整个 SoC wrapper；需要接回 SoC 生命周期、加载与错误协议 |
| `activation_spad_a8` | 从 V3 层级删除 ACT A/B 和 F1 | 用现有 stream state 服务流式访存；验证全部算子请求归属 |
| `abi2_descriptor_store` | 删除 finite 双 bank descriptor RAM 和提交逻辑 | 保留 CFP1 调度 ROM 与流式 descriptor/preflight 校验 |
| finite input loader / output writer / sequencer / job controller | 去掉仅供 4040/16 普通任务使用的实例和 DMA 路径 | 共享执行 fabric、preflight、模型 RAM、NFU/CIM 不误删 |
| FE、I2S FIFO、格式器、stream state、result writer | 保留 | 背压、CDC、计数冻结与最终写响应语义不变 |
| CSR / identity / driver | 增加可辨识的 V3 实现身份与 STR1-only 能力报告 | ABI2 数值版本与 STR1 1.1 不因产品名 V3 自动升级 |
| SoC mailbox / adapter / resource manager / DMA guard | mailbox 按真实能力拒绝 finite；适配端删除 finite 就绪依赖 | 保留 STR1 bit1；不得要求 finite descriptor 已发布才允许启动 |
| 正式 `rtl.json` / `sim.json` / `.sources.txt` | 从同一生成入口更新 V3 依赖闭包 | 不混编 SoC 中旧 NPU 快照；V2 回归使用冻结 tag/独立检出 |

兼容策略：V3 不支持普通 flags=0 的 4040 B 输入、16 B 输出任务；提交时必须有明确错误，
不得接受后挂起。旧 finite 寄存器地址不重新分配为有副作用的新功能；读写返回策略由 schema
明确规定并生成绑定。保留有效的模型加载和 STR1 地址布局，驱动在 START 前检查实现身份及能力。
只有实际改变线协议字段或语义时才另升 ABI；不得把产品 V3 与 STR1 ABI 3 混为一谈。

## 3. 内存目标与性能目标

同口径 V2 声明 RAM 数组为 140,252 B。移除 finite ACT/F1 69,632 B 和 descriptor 3,072 B，
可得到首轮目标：**67,548 B（约 65.965 KiB），减少 72,704 B，约 51.84%**。

| V3 保留项目 | 字节 |
|---|---:|
| 模型权重、参数、LUT 固定 bank | 44,032 |
| NFU/CIM 权重缓存 | 1,328 |
| CAF1 stream state | 10,540 |
| FE 数组 | 6,464 |
| I2S FIFO 与结果 FIFO | 5,184 |
| 合计 | 67,548 |

这是以当前结构和深度推导的设计目标，**不是 V3 已完成数据**；不含 ROM、普通控制寄存器、
SoC L2、CPU cache、外部 Macro、SRAM 粒度与 ECC/物理开销。更新 `tools/str1_ram_ledger.py`
时应分别支持 V2/V3 层级，并核对真实实例，不能只减去常数后宣称已节省。

默认模型、量化参数和 128 bit 参数格式不变。另做参数压缩时需独立 ABI/存储分析，
前述约 20,364 B 紧凑参数数据量不是本阶段 RAM 承诺。

在相同 25 MHz SYS、16 kHz PCM、相同 fixture/背压条件下，目标保持约 1.0192 s 首输出、
约 10 ms 连续输出；以 V2 对照逐项报告实际周期，不能用目标频率替代时序签核。
内存减少不自动意味着延迟减半。结果必须跨过 216 帧完整历史预热门槛，并验证 startup 标签。

## 4. 按阶段实施与退出条件

### P0：冻结 V2 与建立对照

- 从不可变 V2 源 tag 新建 `codex/kws-v3-str1-only` 分支或独立 worktree。
- 恢复 V2 所需模型和证据归档；记录源码、CAF1 镜像、CFP1 ROM、FE fixture SHA。
- 保存 V2 层级/容量表、STR1 host mock、已知失败记录；选定 V3 同输入对照。
- 退出条件：V2 可独立恢复，V3 分支未污染 V2 标签/归档；参考数据来源可追踪。

### P1：产品契约与准入先行

- 明确身份/能力及不支持的 finite 寄存器和任务行为；从 schema 生成绑定。
- 修改 mailbox readiness、adapter、驱动，去掉 finite descriptor-ready 对 STR1 的影响。
- 添加有限任务拒绝测试，确认不发 DMA、不 CLAIM I2S、不影响后续合法 STR1。
- 退出条件：CPU 可识别 STR1-only，非法任务有稳定终态，合法启动不依赖 finite 程序。

### P2：提取纯流计算核、删除专用 RAM

- 逐路核对 preflight/model/execute fabric/stream state 请求，保留共享通路。
- 删除 finite SPAD/descriptor banks、普通输入输出搬运及其控制器；清理仅 finite 使用的仲裁。
- 将流式调度与状态连接到专用核；保留 Macro 实际计算路径，不加入数字替代路径。
- 退出条件：功能层级不含 finite 专用 RAM；特征输入下每帧 logits、窗口标号及 startup 与 V2
  bit-exact；背压、abort 后重启通过；容量账本达到目标或逐项解释差异。

### P3：SoC wrapper 与软件闭环

- 接回现有真实 I2S 接收、CDC FIFO、格式器、Hamming FE、L2 ring 和资源生命周期。
- 保留“结果写 B 返回后发布 producer”；保留最终控制写失败时 control_valid=0。
- 保留 CPU reclaim 与外部 quiesce 的不同责任，DMA guard 等 backend idle 才封口。
- 更新正式清单与 CPU C11 STR1 示例，保留共享 L2 一致/无缓存、barrier 和命令锁约束。
- 退出条件：I2S→FE→NPU→ring 真实子系统仿真通过，正常停止/重启和四类停机无回归。

### P4：针对裁剪风险的验收

- 数值：真实 PCM 及特征两级与 V2 对照；跨 216 帧预热，至少 3 s 音频，跨多次 ring 回绕。
- 会话：STOP、sample_limit、ABORT、外部 quiesce、监听中 RECLAIM、活动计算中 RECLAIM、
  CLAIM/RELEASE 竞争、结束后第二会话；检查计数、generation、task_seq、旧记录不串会话。
- 压力：AXI 背压、最终 B 错误、ring full、输入溢出、无效模型/描述符；已提出 VALID 不撤回。
- 启动冻结竞争单独测试：记录 START/config 写在 reclaim 后被拒绝的现有隔离行为；
  不把“安全隔离”写成“任意时刻可无故障取消”。若要增强自动恢复，另立契约与版本。
- 核对 filelist 路径、唯一 top/package、schema 绑定、C host mock、层级与存储报告。
- 退出条件：所有本阶段必需用例有源/模型/fixture SHA、通过/失败判定及保留日志；
  新源码不得借用 V2 旧报告代替验收。报告首输出与间隔、容量、访存和时序结果的测量条件。

### P5：整芯片工具障碍与发布

- 全 SoC 编译/展开先复测；原 XSim 2021.1 `fpnew` 问题单独最小化和兼容性排查，
  不能删掉 CPU/FPU 或用空壳后宣称完整 SoC 通过。
- 若仍被工具问题阻断，可以明确交付“V3 NPU/SoC 子系统通过”，但全 SoC 门禁保持 BLOCKED。
  真 CPU 固件启动、真实 Macro、物理时序/功耗属于单独平台验收；当前未确定的板级条件不阻塞 P1–P4。
- 更新架构图、CPU 启停流程、接口矩阵、容量表、限制清单与恢复指南；冻结必要资产与失败证据。
- 独立检出恢复成功后创建 `kws-v3-str1-only-*` 源 tag；NebulaCore 发布 tag 单独标识布局。
  所有 V2 tag/release 不变。未来远端发布须有对应授权。

## 5. 最终验收标准与决策点

V3 的最低完成标准是：正式构建仅 STR1、finite 提交被明确拒绝、专用 RAM 真正移除、
相同 CAF1 输入结果逐位一致、持续输入及可控退出/重启通过、容量和延迟有新证据、可独立恢复。
完整 SoC 验收状态单列，不能因 NPU 裁剪完成自动变为 PASS。

默认保持现有 ring-full 报错停止策略与接口地址，不需要为执行计划反复询问。
只有遇到这些新增产品选择才需用户决策：允许丢弃未读结果以永久监听、改变模型/数值精度、
修改外部硬件接口、替换 CPU/FPU，或为解除整芯片阻断更换需购买/安装的工具。

## 6. 文档入口

- [V2 版本记录](../versioning/versions/kws-v2-20261027.md)
- [现有 SoC/STR1 架构](../architecture/kws_soc_str1_v1_1.md)
- [现有交接说明](../../SOC_INTEGRATION_HANDOFF_20261026.md)
- [STR1 软件合同](../../sw/STR1_HOST_GUIDE.md)
- [远端发布规则](../versioning/REMOTE_PUBLISH.md)
