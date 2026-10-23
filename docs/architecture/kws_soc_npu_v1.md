# CAF1 NPU 侧 SoC wrapper（STR1）

历史说明：本文保留 v0.4 的 NPU 侧状态。2026-10-24 的 SoC、NPU 和连接联合改造见
[STR1 ABI 1.1 架构](kws_soc_str1_v1_1.md)及[实施记录](../plans/kws_str1_soc_upgrade_20261024.md)。
下文“尚未修改 SoC”和旧计数边界仅描述 v0.4，不代表当前源码。

日期：2026-10-23。NPU顶层混合功能验收通过；具体通过项及限制以本轮版本记录为准。
本文件描述根目录的新增生产 RTL；`soc/` 下用户提供的 SoC 源码不因此自动升级。

## 构建入口与边界

使用 `rtl/v1/soc/files.f`，顶层为其中的 `abi2_kws_axi_top`。
它保留用户提供顶层的 147 个端口，增加可覆盖的 `I2S_PER_ID` 参数，默认 3。
现 SoC `udma_cfg_pkg` 默认 `N_I2C=0,N_I2S=1`，因此默认 I2S PER_ID 恰为 3；
如果构建改变 I2C 实例数，adapter 必须显式传入 SoC 派生的 PER_ID。
外围基址为 `0x1a102080 + 128*I2S_PER_ID`，事件号为 `4*I2S_PER_ID..+3`。

不能同时编译旧 `rtl/v1/abi2_axi/abi2_kws_axi_top.sv` 或 SoC 内置的同名 top。
旧独立入口保持回归用途。新的 filelist 使用根目录 schema 8 与 CAF1 默认调度，
不能混用 SoC 快照里的 schema 7、旧计算核及模型定义。

## 计算和数据路径

- `abi2_kws_dual_core` 内只有一套 model memory、preflight 和 execute fabric；
  整窗与流式控制互斥，外部 Macro 仍只有一套。有限窗 SPAD 与流式历史状态分别保留。
- `kws_soc_pcm_session` 仅保留既有固定 FE 和会话排序，连接共享 backend。
  本轮没有改变 Hamming FE、CAF1 权重、RNE、饱和或 residual scale 规则。
- `kws_i2s_async_fifo` 跨源时钟保存 `{seq32,channel,data32}`，512×65 bit。
  SYS 的 attached 不依赖源时钟已经启动；每个域独立释放复位；会话之间不重置 FIFO 指针。
- `kws_pcm_format_adapter` 消费左右两个槽，检查交替声道与 I2S 会话序号，
  明确选择 signed low16 或 high16。没有隐式重采样、移位量推断或幅值归一化。
- `kws_stream_result_writer` 将两拍 logits 组装成 32 B 记录，默认本地 FIFO 32 项。
  只有记录写的 B 返回成功后，才发布 producer；未消费记录绝不覆盖。
- 原 4040 B/16 B DMA 与新的 1–16 beat AXI 引擎按完整任务持有总线所有权。
  请求发出后一直收完 B/RLAST；STOP/ABORT 不撤销已呈现的 AXI VALID。

新 FIFO 载荷预算为 4160+1024=5184 B。模型发布覆盖位图另有 12964 bit。
这些不是综合网表面积，也不是双模式顶层的总 SRAM 账本；旧版 62364 B 总数不可直接沿用。

## 模型装载、身份和并发保护

旧 CSR 0x000–0x850 继续负责模型 portal、有限窗 descriptor 与旧 CPU START。
0x900 起是由 `spec/soc/kws_stream_soc_v1.json` 生成的扩展页，C/SV 绑定一起生成。

| 地址 | 含义 |
|---|---|
| 0x900 | STR1 ABI version=0x10000 |
| 0x904 | MODEL_BEGIN=1 / MODEL_PUBLISH=2 |
| 0x908 | bit0 published，bit1 loading，bit2 complete coverage |
| 0x90c | 成功发布后递增的 model generation |
| 0x920–0x93c | 完整 image SHA，低有效字在低地址 |
| 0x940–0x95c | 固定 CAF1 schedule SHA，只读 |
| 0x960/964/968/96c | 会话状态、错误、已送 FE 采样数、已发布记录数 |

装载顺序：旧 MODEL_CLEAR → 新 MODEL_BEGIN → 经旧 portal 装载全部 8192 个权重字节、
前 1700 个逻辑参数记录及 3072 个 LUT 字节 → 旧 MODEL_PUBLISH → 写完整 SHA →
新 MODEL_PUBLISH。有限窗任务还需装入/提交 69 条有限窗 descriptor；流式任务使用认证 ROM。

覆盖由实际 loader commit 维护，漏装时拒绝发布；任何后续模型写使流式发布失效。
完整 SHA 是软件对装载资产的声明，硬件比较声明与固定 CAF1 身份，**不计算 SRAM 的 SHA**。
generation 是配置代次，不等于 model ID、task seq 或 I2S seq；到 0xffffffff 后拒绝继续发布。
活动邮箱任务期间 NPU 自身拒绝 CPU 写，即使测试环境没有外部 access guard。
CPU CSR 启动与邮箱任务也进行互斥准入。

## 两类任务

普通任务：flags=0，audio_valid=0，resource_mask=0，输入 4040 B、输出容量至少 16 B；
输入输出须在合法 L2 区间且 8 B 对齐。邮箱任务和 CPU 直接启动任务具有各自的完成消费路径，
旧 CSR 的 sticky DONE 不得挡住下一条邮箱任务。最终成功 bytes=16。

持续任务：flags=1，audio_valid=1，resource_mask=0x10，audio descriptor 为 128 B，
input_bytes/output_capacity 均为 0，generation 必须匹配。最终成功 bytes=0，
每个窗口的 logits 经 L2 ring 返回，不重复提交邮箱最终结果。
能力为 backend cap=0b101、audio cap bit1=1、bit0=0。旧有限音频自动 UART 流程未实现。

STR1 descriptor、control 和 record 的逐字段定义见生成头文件。
descriptor 需 16 B 对齐，且首版整个 128 B 读取不得跨 4 KiB；ring 32 B 对齐，
control 64 B 对齐，ring_slots 为至少 2 的 2 次幂。三段互不重叠，每段完整落在以下某一区间：
`[1c000000,1c008000)`、`[1c008000,1c010000)`、`[1c010000,1c090000)`。

CPU 在提交前初始化 control 中 generation、task_seq、consumer=0、stop=0。
CPU 轮询 producer，按平台要求进行屏障/缓存维护，读取记录后推进 consumer；
正常结束时在 L2 control 写 stop=1。活动任务中不要尝试写 NPU CSR 来停止。
紧急取消仍由邮箱 ABORT 发出。

每条记录包含 task_seq、generation、window_end、startup 标志、12 个 INT8 logits 和保留零字。
producer/consumer 使用 uint32 单调计数，距离不得超过容量；队列满、非法 consumer、
组包错误或 AXI 错误结束会话并报告错误。

## I2S 生命周期与停机

启动：检查 descriptor/control → 初始化结果状态 → CLAIM 并核对序号、结果及 GRANT →
配置 I2S → 订阅支持的事件 → FE/NPU 就绪 → STREAM_START → 读取新 I2S seq → 消费槽字。
输入采样率声明必须为 16 kHz；CLKCFG 低 24 位由平台提供，高 8 位必须零。
当前 managed RX 生命周期控制时钟开关，不能额外启用 master/PDM/外部时钟或其它时钟源。
声明 16 kHz 不等于硬件已经测量/证明麦克风时钟正确。

结束：停止源 → 等 active 撤销并读取冻结 COUNT → 检查 retired slots 与 COUNT 相等，
FIFO/格式器为空且经过同步稳定周期 → FE STOP → NPU DONE → 结果写回完成 →
事件排空/取消订阅 → RELEASE → 一次最终结果。
CPU quiesce 路径不再发竞争性的 CU RELEASE；早期取消留下的未订阅事件在 freeze、
源退休后通过合法 FLUSH 清理。已经呈现的 START/总线命令保持到握手和响应。

sample_limit=0 由软件 STOP；非零限制实际交给 FE 的所选声道 PCM 数量，尾部槽字仍退休。
超出上限的 PCM 不再交给 FE。DROP_TAIL 的连续窗口语义保持原样，不补造有限话语尾帧。
源 COUNT 为 32 bit 饱和计数；NPU 在 retired slots 接近 0xffff0000 时以 PCM 错误停止，
避免把饱和计数作为正常排空证明。32k 槽/s 下约 37.28 小时，长期监听软件应更早轮换会话。

无法确认副作用完成、永久总线背压或事件 overflow 时保持隔离，不通过超时伪造 idle/ack。
这类状态可能需要系统恢复。新顶层将 live flush 作为协作 abort；仅完全退休后 flush 内部协议状态。

## 验证入口

`tools/prepare_kws_soc_fixture.py` 合并同身份的 CAF1 PCM/finite fixture；不覆盖原包。
`scripts/run_kws_stream_rtl.py` 冻结源码、fixture、include、命令和 SHA，失败运行也保留。

```text
python tools/gen_kws_soc_abi.py --check
python tools/prepare_kws_soc_fixture.py
python scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/top_files.f --top kws_soc_top_tb --fixture build/kws_soc_v1/fixture --plusarg SAMPLES=16416 --plusarg MIXED=1 --timeout 2400
python scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/resource_files.f --top kws_soc_resource_tb
python scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/io_files.f --top kws_soc_io_tb
python scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/writer_files.f --top kws_soc_writer_tb
```

普通 NPU 短测已经通过 1200 PCM→7 帧/280 特征字节、正常释放和最终结果；
资源单测通过正常 RELEASE、START 前 quiesce、背压 START 期间 quiesce、早期未订阅事件清理，
以及副作用错误后保持隔离。长音频/混合模式测试曾发现第二条邮箱有限任务被旧 CSR 结果保持阻塞，
已修正完成路由，混合测试通过：普通任务→16416 PCM/102 帧/4080 特征字节/2 组 logits→
普通任务，全部逐字节匹配参考。mailbox ABORT、CPU quiesce 和错误 I2S seq 顶层检查通过。
实际 SoC mailbox/adapter/DMA guard 边界测试也通过两条普通任务，并确认旧协议拒绝 STREAM。
逐次报告、失败原因及最终源身份见本版版本记录；完整系统限制见
[SoC filelist 运行检查](kws_soc_filelist_validation_20261023.md)。

## SoC 层仍需推进

`tools/audit_kws_soc_filelist.py` 检查用户 SoC 清单，并生成候选源码替换清单。
默认 SoC 尚未使用新 wrapper，邮箱也不认识 STR1；仅替换计算核不能开启持续监听。
还需要升级 STREAM 准入/结果合同、两层 capability mask、DMA quiesce 排空接线、
实例开关及 PER_ID 参数传递，并绑定 Macro 仿真/实体接口。
SoC resource manager 的默认 65535 周期回收预算须按音频与 AXI 尾部重新配置。
完整 CPU 启动、系统中断/缓存、真实 I2S 时钟、综合/CDC/STA 与物理 Macro 签核另行验收。
