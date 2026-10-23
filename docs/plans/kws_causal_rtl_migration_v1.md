# KWS 全因果网络迁移到现有 NPU RTL：实施与交接计划 v1

日期：2026-10-20启动，2026-10-21收尾。文档状态：**因果RTL及固定FE PCM功能验收、检查器负例、版本归档与独立恢复已完成。产品触发指标与物理签核另行推进。原计划保留，最新阶段状态见第15节。**

本计划推荐的实施与恢复基线为 **`kws-noncausal-baseline-r1-20261020`**，对应 commit **`5c02e2def78311d01eae035d32b600bae3703b4b`**；本计划自身版本为 **`kws-causal-plan-v1.0-20261020`**。原历史 tag **`kws-noncausal-baseline-20261020`** 保持不动。r1 只补齐原基线 commit `acd89c6` 遗漏的 29 个被 ignore、但算法 manifest 需要的日志/证据文件，RTL、模型、schedule 和 release 资产均未变化，详见[r1 版本记录](../versioning/versions/kws-noncausal-baseline-r1-20261020.md)。新对话必须先执行第 2 节的检查，确认 tag、commit 与基线归档一致；后续阶段从 r1 比较，新增结果使用独立目录与模型身份。版本操作遵循[版本机制](../versioning/README.md)，阶段事实登记于[版本账本](../versioning/CHANGELOG.md)。

目标是将现有具备非因果持续流式能力的 NPU，迁移到 `algorithm/causal_review_1019` 中 **GSC v2、BC-ResNet-1、full causal、原通道数、SSN、SiLU** 的网络，并完成适用于现有硬件的 W8A8 数值、模型资产、编译、调度、RTL 和验证闭环。**首轮不叠加 SSN→BN、通道裁剪、ReLU 替换或其他结构搜索。**

本计划中的“全因果”指神经网络卷积特征栈不依赖未来特征帧；前端成帧、101 帧分类窗口、硬件执行和背压仍有延迟。目标不是仅替换权重，更不是将算法目录中的 Q20 软件输出直接用作现有 ABI2 RTL 的逐位 golden。

## 1. 必须保留的结论与边界

### 1.1 已知算法证据

以[逐级因果化交付报告](../../algorithm/causal_review_1019/逐级因果化交付报告.md)、[阶段结果](../../algorithm/causal_review_1019/stage_results.json)和[原始 full seed0 配置](../../algorithm/causal_review_1019/runtime/runs/gscv2_causal_full_seed0/config.json)为准：

| 对象 | 已有结果 | 本迁移可以据此声称什么 |
|---|---|---|
| v2 baseline FP32 seed0 | 4,730/4,890 = 96.728016% | 算法实验的非因果对照，不是当前生产 ABI2 镜像准确率 |
| v2 full FP32 seed0 | 4,706/4,890 = 96.237219% | 目标拓扑与 checkpoint 的离线分类基线 |
| v2 full FP32 三 seed | 96.257669% ± 0.100877 个百分点 SE | 该训练协议的三次观测；其他阶段没有三 seed 对照 |
| v2 full W8A8 MSE Q/DQ | 4,708/4,890 = 96.278119% | 浮点计算上的量化模拟，不是 ABI2 推理 |
| v2 full 导出整数参考 | 4,706/4,890 = 96.237219% | Q20 软件整数实现结果；与 Q/DQ 有 27 条预测不同 |
| 卷积前视 | 58→0 帧 | 网络未来依赖消除，不能直接等同端到端节省 580 ms 的实测值 |
| FP32 实际持久状态 | 46,216→10,056 B | 指该 Python 流式实现；非现有 NPU SRAM 容量 |
| INT8 流式缓存 | 11,656→2,616 B，尺度另 324 B | 指 Q/DQ 流式实现，排除前端、权重、临时空间；不是 Q20 参考或 RTL 的总内存 |

参数量 9,232、卷积核、dilation、通道数不变；修改时间补零方向，并独立训练各版本。不能由此推断每帧 MAC 数减少。原非因果 RTL 已经实现逐帧状态复用，不能把这一已有收益再次记在因果化名下。

`14,752→5,712 B` 未被算法交付包按同一口径复现，禁止作为设计验收值。目标硬件状态容量必须由新调度重新分配，并分别报告逻辑历史、当前列、C4 对齐、GAP 窗口、GAP sum、模型 banks 和前端。

### 1.2 本轮范围及完成分层

首选迁移 seed0 `best.pth`，保留 seed1/2 供算法稳定性参考，不按硬件测试准确率挑选 seed。固定检查点 SHA、校准索引和算法来源，任何重校准均只用训练数据。

完成状态分为两层，必须分开写报告：

1. **特征域硬件迁移完成**：新 ABI 数值模型、显式因果时间语义、packed image、独立参考和 RTL 全部逐位闭环。
2. **PCM 产品路径完成**：明确并验证 FE 域与训练域差异，用实际 FE 输出连接 NPU，得到独立重新测量的准确率与连续流指标。

若只完成第一层，不得将第二层写为完成。离线 GSC v2 准确率不能直接移植为持续 PCM 系统准确率；目前资料也不能给出新的 FAR、FRR、误唤醒/小时、检测延迟指标。

## 2. 新对话的第一步与基线保护

从仓库根目录执行以下只读命令；先阅读输出，再修改任何文件：

```powershell
git status --short
git show --no-patch --format=fuller kws-noncausal-baseline-r1-20261020
git rev-parse 'kws-noncausal-baseline-r1-20261020^{commit}'
git diff --stat kws-noncausal-baseline-r1-20261020
Get-Content docs/plans/kws_causal_rtl_migration_v1.md
Get-Content docs/architecture/kws_current_rtl_baseline_20261020.md
Get-Content docs/versioning/README.md
Get-Content docs/versioning/versions/kws-noncausal-baseline-r1-20261020.md
Get-Content spec/abi2/kws_stream_execution_plan.md
Get-Content spec/frontend/kws_fe_continuous_contract.md
Get-Content algorithm/causal_review_1019/逐级因果化交付报告.md
python tools/kws_revision_archive.py verify --archive-dir releases/kws-noncausal-baseline-20261020
python -B algorithm/causal_review_1019/review_check.py
```

tag 缺失时应先查交接记录并补齐基线归档，不能自行把已经改成因果的 HEAD 标为旧基线。不要 reset、clean 或覆盖当前用户未提交改动。

当前架构见[非因果 RTL 架构快照](../architecture/kws_current_rtl_baseline_20261020.md)。可恢复资产为 [assets.zip](../../releases/kws-noncausal-baseline-20261020/assets.zip) 和[资产清单](../../releases/kws-noncausal-baseline-20261020/assets_manifest.json)，包括既有 primitive 与完整 stream fixture；具体归档范围以 manifest 为准。**r1 继续复用原 release 路径，不新建或改写该归档。**需要恢复时在从 `kws-noncausal-baseline-r1-20261020` 建立的隔离 checkout 执行：

```powershell
python tools/kws_revision_archive.py restore --archive-dir releases/kws-noncausal-baseline-20261020
python tools/kws_revision_archive.py verify --archive-dir releases/kws-noncausal-baseline-20261020 --check-worktree
```

[恢复工具](../../tools/kws_revision_archive.py) 只创建缺失文件、保留完全一致的文件，并在写入之前拒绝内容冲突。不要为恢复旧 build 覆盖新 causal 结果；发生冲突改用独立基线 checkout。恢复不会下载数据，也不能补出归档外的 WAV。

建议实施顺序：

1. 读取本文件、[当前架构记录](../architecture/kws_current_rtl_baseline_20261020.md)、[现有 stream 实施与验收记录](../../spec/abi2/kws_stream_execution_plan.md)。
2. 读取算法[全因果实现](../../algorithm/causal_review_1019/project/t/a/rtl/v1/research/bcresnet_setup/causal_bcresnet.py)、[Q20 导出说明](../../algorithm/causal_review_1019/project/t/a/rtl/v1/research/bcresnet_setup/exports/v2_full_integer_seed0/README.md)、[network.json](../../algorithm/causal_review_1019/project/t/a/rtl/v1/research/bcresnet_setup/exports/v2_full_integer_seed0/network.json)。
3. 读取 ABI schema → generator → lowering → compiler → packed reference → stream schedule → stream controller，不跳过数值层直接改 RTL。
4. 记录旧 image/manifest、bundle、schedule、generated SV、FE tables、tool version 和 tag commit 的 SHA；检查历史 `build/` 证据是否仍在。Git tag 不自动保证 ignored build 产物可恢复，需另存可生成的源资产或明确恢复命令。
5. 创建 `codex/` 前缀的实施分支或用户指定分支，完成 G0 后再进入 G1。

现有非因果报告身份（仅作比对，须重新读取实际文件）：

- image SHA256：`0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f`。
- schedule semantic SHA256：`09f5eed7dde67f8b2f9fb594d2fd7491662a4d7d908578745d44ea58b005ca27`。
- generated schedule SV SHA256：`f4959a58f4a3ba5fd8eecf714dbdd06c20191834133ec62a99146542414cdcc3`。

如果当前值与历史报告不一致，应判断是合法后续修改还是资产错配，不能只编辑报告哈希让检查通过。

## 3. 当前代码链路与迁移障碍

### 3.1 模型编译链

现有主链为：

```text
strict canonical W8A8 bundle + golden bundle
  → tools/lower_kws_w8a8.py：81 graph nodes → 69 descriptors 的 IR
  → tools/compile_kws_w8a8.py：19 CIM + 50 NFU、参数/LUT/权重分配
  → tools/gen_npu_image_v2.py：image + manifest
  → tools/kws_abi2_reference.py：从 packed image 独立执行
  → tools/export_kws_w8a8_rtl_fixture.py：导出 RTL model banks 与检查点
  → tools/compile_kws_stream_schedule.py：temporal taps、lag、ring、generated SV
  → tools/kws_stream_reference.py + tools/kws_stream_fixture.py：持续流 golden
  → rtl/v1/stream + rtl/v1/abi2 + TB
```

关键限制：

- [bundle reader](../../tools/w8a8_bundle_reader.py) 读取 `hw_qat_integer_bundle`，不能直接读取算法目录的 `network.json/tensors.npz`。
- [lowering](../../tools/lower_kws_w8a8.py) 对图节点、属性集合、形状、融合和 padding 有严格约束；目前卷积形状使用对称 padding。
- [compiler](../../tools/compile_kws_w8a8.py) 包含生产固定计数：69 descriptors、6,804 原始权重字节、6,864 对齐权重字节、1,700 参数 records、3,072 LUT 字节。目标保持同拓扑时这些可作为待验证预期，必须由新导出实际重算，不能先改断言以容纳不明变化。
- [旧 QAT exporter](../../tools/export_kws_qat_specs.py) 是旧 A24/ABI-v1.2 JSON spec 路线，包含冻结 checkpoint/source 哈希，不能当作 causal W8A8 导出器直接运行。
- [stream compiler](../../tools/compile_kws_stream_schedule.py) 除了生成 tap/age，还硬性校验 `decision_lag=58`、首次判决 158、full-context 216。不能只在生成的 SV 改 `STREAM_LAG`。
- [fixture checker](../../tools/kws_stream_fixture.py) 的独立图参考来自 `kws-stream-eval-20261013/src/kwsnpu/`。该图运行器、`framemachine` 和 `streamexec` 都必须支持新因果图，否则其“独立一致”证据只覆盖旧图。

### 3.2 当前硬件执行

现有流式入口为 [kws_npu_stream_top](../../rtl/v1/stream/kws_npu_stream_top.sv)，PCM 集成为 [kws_pcm_stream_top](../../rtl/v1/stream/kws_pcm_stream_top.sv)。数据经完整 40B 特征包，进入 [stream controller](../../rtl/v1/stream/kws_stream_ctrl.sv)、[state store](../../rtl/v1/stream/kws_stream_state_store.sv)，由 ABI2 execute fabric 分派：

- dense CONV/PW/FC 走 Macro-CIM；
- DWCONV、频率池化、RESADD、GAP 走 NFU；
- shared post-op 执行既有 RNE、SSN、scale、saturation、SiLU LUT 边界。

`abi2_stream_context_t` 提供最多 5 个 temporal tap 的物理 base、time_zero、最多 3 路残差 base 和 GAP new/old base。因果网络仍在该 tap 数量与通道范围内，优先复用已有 datapath；实际是否需要改变流水级数由地址/时序证据决定。

## 4. 冻结目标语义：全因果、连续 101 帧窗口

### 4.1 网络结构

以算法 `build_model(level=5, base_c=8)` 为结构来源：

- stage blocks 数 `[2,2,4,4]`，stage 输出通道 `[8,12,16,20]`，head 16、投影 32、输出 12 类。
- temporal depthwise kernel=3，stage dilation 依次 1、2、4、8；全部左补 `2*d`，右补 0。
- 输入 head 的时间 kernel=5：左补 4、右补 0；频率轴保持原 SAME padding 与 stride=2。
- classifier depthwise 的时间 kernel=5：左补 4、右补 0；频率轴保持 VALID，不能误加 SAME_H。
- frequency-only kernel `(3,1)`、频率下采样、SSN 五组、SiLU、broadcast residual、最终投影和分类通道不变。
- BN/SSN 推理统计冻结。保留 SSN 意味保留按频率组的仿射语义；将普通推理 BN 合法折叠到卷积/参数不等于做 SSN→BN 算法替换。

### 4.2 finite utterance 与 continuous 的区别

算法包验证的是有限语句：每段初始化状态，逐帧 push，最终 sum/count 做整段池化，调用 `finish()`。不能拿它直接与持续滑窗的每一个 logit 比较。

本计划的流式目标延续当前产品接口：

- 一个 START 对应一个连续 session，输入特征帧号 `n=0,1,2,...`。
- 特征栈每个输入帧产生对应当前帧投影 `P[n]`。
- 采用 **101 个连续投影帧的滑动窗口**；只在窗口完整后分类，每帧一次，即 `decision_period=1, phase=0`。
- 不在每个滑窗起点重置卷积状态。因此窗口 `[q-100,q]` 中较早投影可使用窗口之前的历史输入；它不等价于独立切出 101 帧并对每窗重新左补零。
- finite 101 帧模式只用于单独准确率/结构对照；continuous 模式另有 oracle 与标识。可以比较第一个窗口，但先证明相同前端、相同层级左边界和相同数值规则。
- 输出仍是 12 个 signed INT8 logits 的两拍包；不是 softmax，不自动产生唤醒事件。

### 4.3 tap、lag 与时间方程

对输出逻辑帧 `q`，时间 kernel `K`、dilation `d`、左 padding `pL`：

```text
tap_offset[j] = j*d - pL,                         j=0..K-1
input logical frame used by tap j = q + tap_offset[j]
lookahead(op) = max(tap_offset)
lag(out) = max_branch(lag(in)) + lookahead(op)
q = n - lag(out)
age(in,j) = lag(out) - lag(in) - tap_offset[j]
ring_depth(in) ≥ 1 + max_over_consumers(age)
```

这里 depth 包含当前最新列。对因果时间卷积 `pL=(K-1)*d`，offset 全非正，最后一个 tap=0，lookahead=0。例如：

| 卷积 | tap offsets（按原权重顺序） | ages |
|---|---|---|
| K3,d1 | -2,-1,0 | 2,1,0 |
| K3,d2 | -4,-2,0 | 4,2,0 |
| K3,d4 | -8,-4,0 | 8,4,0 |
| K3,d8 | -16,-8,0 | 16,8,0 |
| K5,d1 | -4,-3,-2,-1,0 | 4,3,2,1,0 |

不能把权重 tap 顺序反转。`time_zero` 只能表示逻辑帧 <0 的启动前历史；不能用它掩盖尚未到达的未来帧、ring 槽缺失或旧 generation。正逻辑帧没有有效 owner 时必须报错或等待。

全因果各分支 lag 应传播为 0。RESADD 三分支仍要求同一个逻辑 `q`，并按各自量化 scale 执行；广播分支 H=1 对齐完整 H 的 aux/shortcut。删除的是等待未来时间支路的额外 delay，不能删除当前列的所有权、buffer、scale 或非线性顺序。

### 4.4 首次判决与启动上下文：必须独立推导

**不得沿用现代码 `first_full_context = 2*lag+window-1` 作为一般公式。**

按本目标拓扑推导，特征栈最大历史跨度候选为：

```text
head                       4
stage0: 2 blocks × 2 × 1   4
stage1: 2 blocks × 2 × 2   8
stage2: 4 blocks × 2 × 4  32
stage3: 4 blocks × 2 × 8  64
classifier temporal        4
total past span          116 frames
```

原非因果支持区间约为 `[-58,+58]`，full causal 改为 `[-116,0]`；感受野长度仍为 117。由此得到**待 G1/G3 门禁验证的期望**：

| 项目 | 当前非因果基线 | 全因果候选值 |
|---|---:|---:|
| decision lag | 58 | 0 |
| 第一个完整 101 帧判决所需零基输入 n | 158 | 100 |
| output_window_end | n−58 | n |
| 首个窗口 | [0,100] | [0,100] |
| 不依赖任何启动前层级零上下文的投影帧 | q≥58 | q≥116 |
| 整个 101 帧窗口均无启动零上下文的输入帧 | n≥216 | n≥216 |
| `startup_context` 的候选有效区间 | 判决 n=158..215 | 判决 n=100..215 |

注意：令 lag=0 后继续用 RTL `2*STREAM_LAG+STREAM_WINDOW-1` 会得到 100，错误地把首个 causal 窗口标成 full-context。应在 schedule 增加独立 `past_context_frames`/`first_full_context_input_frame`，由图的依赖区间传播产生，在 SV 中使用生成常量。

门禁要求：独立图传播、边界 impulse、前缀变更/历史扰动以及长流对照给出一致结论，再把候选值定为契约。若真实导出图在 padding 或算子边界上不同，重新推导，不为匹配本表修改测试。

### 4.5 GAP、STOP 与 ring 生命周期

GAP 保持原整数语义：

```text
S[n,c] = S[n-1,c] + sext(P[n,c]) - sext(P[n-101,c])
P[q<0,c] = 0 仅用于滑窗 old 项
sum 持久宽度 INT32
pool_code = sat8(RNE(S * M_gap / 2^shift_gap))
```

`M_gap/2^shift_gap` 含 1/101 与量化比例，不能额外再除 101。`new-old` 必须先符号扩展，不能先在 INT8 中相减。新图的 GAP 与 FC 参数必须来自新量化导出。

投影 ring 首版继续用 **102 槽**：当前调度先写 new，再读 old；减为 101 会覆盖仍需读取的 old。只有证明调度先读旧值或另存旧值后才能单独优化。

ring 所有权要求：

- START：新 generation，逻辑有效性清空，GAP sum/count 清零；不必清 RAM 数据。
- 每个 tensor 的写槽/最新槽只在对应输出成功提交后推进；失败或 abort 不得伪造“已提交”。
- 同帧后继节点读取已提交的新列；所有地址在缩到 13 位之前检查容量与 span。
- ABORT/error：失效整个 session，排空已接受内存/Macro/post-op事务，禁止旧响应流入新 generation；相同外部 session ID 允许重用。
- hard `flush_i` 覆盖 FE/NPU/state store/Macro responder/外部接收者同一取消域；不是替代 soft ABORT 的捷径。
- STOP：关闭输入后完成已接受的完整特征帧和已发布结果；**全因果网络无需 future flush，禁止追加零特征“补齐”未来**。不足 101 个投影帧不分类。
- PCM STOP 仍只让 FE 输出真实样本足够的完整帧，不产生右边反射尾部；“NPU 不用 future flush”不等于“FE 可以输出不完整窗”。

若 session 接收 F 个完整特征帧，正常 STOP 的 causal 判决数候选为 `max(0,F−100)`；360 帧应为 260 次、173 帧为 73 次、199 帧为 99 次。它们必须由独立 oracle 与实际 DUT 计数共同验证，不能只改 TB 的期望常数。

## 5. 数值迁移：建立真正的 ABI 硬件 golden

### 5.1 三种参考必须分别保留

| 参考层 | 输入/中间/输出 | 用途 |
|---|---|---|
| 算法 FP32 / Q/DQ | FP32 算子；Q/DQ 将部分值限制为 W8A8 | 核对源模型、量化损失、逐层误差与数据分布 |
| 算法 Q20 integer reference | INT8 特征输入；INT32/Q20 与 INT64 中间量；Q20 INT32 logits | 验证算法包完整性与其整数实现；误差归因参照 |
| 新硬件 W8A8 graph + packed reference | ABI 规定的 A8 架构边界、INT32 MAC、INT64 post-op、A8 logits | RTL 唯一数值目标；需要重新导出、独立验证并测准确率 |

算法 Q20 `network.json` 规定 `[-127,127]` clamp、SiLU `[-32,32]`/step 1/1024 的高分辨率 Q20 LUT；现有 ABI2 使用架构边界 signed INT8（包括 −128）、12 张 256-entry signed A8 SiLU 表、pre-LUT 检查点、SSN group/OC 参数以及经过量化的残差边界。两者的舍入、截断位置和中间精度不同，不能拿同一准确率证明同一数值函数。

### 5.2 新导出器要输出的内容

建议新增 `tools/export_kws_causal_w8a8_bundle.py`，或在现有 W8A8 source exporter 增加显式 profile。该文件目前尚不存在，不能假定已有 CLI。实现时固定：

1. `full` 拓扑、source/checkpoint SHA、数据索引 SHA、校准样本索引、层名、通道与 class order。
2. 训练集校准，不使用测试调范围或选权重；原 MSE 960 条索引可作为起点，但 ABI 边界改变后必须重新评估误差。
3. 权重按 OC 对称量化；卷积普通 BN 折叠必须推导 bias、scale 与饱和位置。SSN 不能跨频率组错误折叠成单一 OC affine。
4. 导出全部 A8 边界的 scale、INT32 bias/乘数、shift、SSN offset、残差各分支 scale、池化比例、每张 SiLU LUT、最终 logits scale。
5. 使用现有 typed parameter records 能准确表达的算术；若范围/负 multiplier/offset/shift 超过支持范围，先报告、分析并在门禁中决定扩展，禁止默默截断。
6. 独立图参考提供 81 节点或经明确确认的新节点数的逐节点 captures、12 个 pre-LUT captures、源输入与分类输出。
7. strict bundle/manifest、source provenance、golden manifest 及其哈希；Python `torch.load` 只读取可信本地 checkpoint。

期望沿用 81→69 融合与 19 CIM/50 NFU 分派；每项由新图审计确认。不能把旧 bundle 的权重局部替换后保留旧 golden、scales、LUT 或 manifest。

### 5.3 验收顺序

依次比较：

```text
同一浮点训练特征
 → 源 full FP32
 → 源 MSE Q/DQ
 → Q20 reference（只做诊断）
 → 新 ABI W8A8 独立图
 → 新 packed-image finite reference
 → 新 packed-image continuous reference
 → RTL descriptor/pre-LUT/column/GAP/logits
```

前几层是允许量化误差的精度/误差比较。后续在**相同执行语义内部**做逐位比较：finite 独立 ABI 图↔packed finite；continuous 独立图↔packed stream↔流式 RTL。上述流程表示开发先后，不要求逐窗重置的 finite 输出与保留历史的 continuous 每窗输出相等；两者仅在第4.2节已证明的相同上下文条件下比较。报告每层首个差异、最大误差、饱和比例和分类变化；不允许把 Q20 到 A8 的不可避免误差当成 RTL 容差。

## 6. ABI 与 padding 表达：先确定扩展，再改生成物

当前 [schema](../../spec/abi2/kws_npu_abi2.json) revision=7、image ABI2.0。`pad_mode` 2 位：0=VALID、1=SAME_ZERO、2=VALID_H_SAME_W、3=ILLEGAL。W0[31:26] 当前是 reserved，所有 reserved 位必须为零。直接把 3 改为“causal”既会改变负例语义，也不足以清晰表达两种频率 padding。

**首选方案（G1 冻结后实施）**：

- 保持已有 pad_mode 含义，使用一个原 reserved bit 表达 `causal_w`；候选 W0 bit26，其余 reserved 范围随之调整。
- `causal_w=0` 完全保持旧行为；`causal_w=1` 仅覆盖时间轴 padding 为 `left=d*(Kw−1), right=0`，频率轴按原 pad_mode。
- head 使用 SAME_ZERO + causal_w；classifier 使用 VALID_H_SAME_W + causal_w（保留 H=VALID）；temporal K3 使用 SAME_ZERO + causal_w；K1 层不无谓置位。
- 对非卷积算子、time stride、非法 flags/kernel 组合给出明确拒绝规则。现有 `VALID_H_SAME_W` 的 NFU 限制不能无证据移除。
- schema revision、image/descriptor 能力版本、metadata、preflight 和 host validator 必须明确支持新字段；旧 reader 对新 image 应干净拒绝，新 reader 对旧 image 按旧语义接受。仅更新 schema SHA 不等同部署版本门禁。
- 在 G1 记录究竟采用 ABI2 minor/feature negotiation 还是单独新 profile；版本字段与 capability 必须可测试，不能以普通 metadata 文本替代执行端拒绝。

若设计选择仅将 causal 语义放在 stream companion，也必须提供 image↔companion 的显式版本和整体语义绑定，并说明 finite image 的含义。首迁优先上述 descriptor 显式方案，以避免同一模型镜像在 finite/stream 两入口执行不同网络。

卷积几何统一使用 `out=(in+pad_before+pad_after-effective_kernel)//stride+1`。不能继续用对称 `2*pad` 计算 causal 输出尺寸。频率与时间的 `pad_before/pad_after` 必须分开。

修改 schema/generator 后重新生成 [Python](../../generated/abi2/kws_npu_abi2.py)、[SystemVerilog](../../generated/abi2/kws_npu_abi2_pkg.sv)、[C header](../../generated/abi2/kws_npu_abi2.h)；禁止手工只改 generated 文件。

## 7. FE 域闭环

算法 [LogMel 实现](../../algorithm/causal_review_1019/project/t/a/rtl/v1/research/qualcomm_bcresnet/utils.py) 使用 torchaudio `MelSpectrogram`，显式设置 16 kHz、hop160、win480、FFT512、40 bands，但未显式设置所有窗口/center 参数。必须在其冻结 torch/torchaudio 环境中展开完整参数、窗口系数、padding、mel scale/norm、log epsilon 与 PCM 归一化，不能由“40×101 LogMel”推断与硬件相同。

当前 [continuous FE contract](../../spec/frontend/kws_fe_continuous_contract.md) 和 [integer FE oracle](../../tools/kws_continuous_fe_reference.py) 固定：

- symmetric Hamming、periodic=false、Q15，480 点后补 32 个零到 FFT512；
- frame f 使用 `[160*f−256,160*f+223]`，仅 session 左边界反射；
- frame0 至少 257 个样本，其余至少 `160*f+224` 个样本；
- 16,000 样本 continuous STOP 只有 99 帧；finite clip FE 因右反射得到 101 帧；
- 当前 multiplier=1233805362、shift=47；完整数值由已认证 FE bundle 决定；
- 原 fixed-point FE input scale 约 `0.1087835505604744`，源 causal Q20 input scale 约 `0.10878354921115665`，即便数值很接近，也不能由此判定窗口/频谱/量化字节相同。

按以下两条路径隔离问题：

1. **特征域迁移先闭环**：外部直接输入新 ABI exporter 的 INT8 features，验证 NPU 因果计算。此阶段保持 FE 不变，只报告尚未适配。
2. **PCM 域门禁**：同一 PCM 同时通过冻结训练 FE、现有 fixed FE、新候选 fixed FE，逐阶段比对 waveform→frame→window→FFT→power→Mel→log→A8，再比较分类。优先实现与训练定义一致的可部署 FE 或明确重校准后的兼容方案。若确需重新训练/微调适应硬件 FE，将其作为独立受控阶段与新模型版本，不能暗中加入首轮。

FE 系数/scale 改变时同步修改 oracle、manifest、RTL ROM/参数、FFT/Mel/log/range proof、fixture 和 image/FE 兼容绑定。不能只把 A8 bytes 重新乘个 scale 就宣称消除了窗口函数差异。

使用当前 FE 的时序候选：causal 首判决需要第 100 帧，即至少 16,224 PCM 样本，约 1.014 s 的样本可用前沿；这是当前 FE framing + 101 帧窗口的推导，不含计算/排队，且取决于 G5 最终 FE 契约。不能称全系统零延迟。

## 8. 逐文件修改矩阵

下表是实施导航。按门禁修改必要文件；“检查/按需”不要求为了凑修改量而改代码。新文件名称是建议，创建后必须更新本表。

| 文件/目录 | 计划动作 | 必须验证 |
|---|---|---|
| [schema](../../spec/abi2/kws_npu_abi2.json)、[ABI contract](../../spec/abi2/abi2_interface_contract_spec.md) | 显式 causal_w/版本能力与非对称几何；旧语义保持 | 新旧 image 接受/拒绝矩阵、非法 flag、reserved bits |
| [generator](../../tools/abi2/gen_abi2.py)、[generator tests](../../tools/abi2/test_abi2.py) | 字段、validator、header/codegen、非对称 shape | 重新生成可重复；`--check`；Python/SV 几何一致 |
| [generated ABI](../../generated/abi2/) | 由 generator 生成 | 文件哈希/无手改 |
| `tools/export_kws_causal_w8a8_bundle.py`（新增） | 源 checkpoint→硬件语义 bundle 与 golden | source/hash、校准边界、SSN/SiLU/scale、实际准确率 |
| [bundle reader](../../tools/w8a8_bundle_reader.py) | 支持显式新模型/profile 元数据；保持 strict | 缺失/错 hash/重复键/错误 dtype/版本拒绝 |
| [lowering](../../tools/lower_kws_w8a8.py)、[tests](../../tools/test_lower_kws_w8a8.py) | causal 属性、形状、IR projection、source audit | 81→69/融合拓扑；旧控制 spec 不能强迫旧 padding |
| [compiler](../../tools/compile_kws_w8a8.py)、[tests](../../tools/test_compile_kws_w8a8.py) | 新字段、数值与图身份；容量校验 | 不读旧数值；CIM/NFU mapping、所有计数与范围 |
| [image packer](../../tools/gen_npu_image_v2.py)、[tests](../../tools/test_gen_npu_image_v2.py) | 版本能力/metadata 绑定，按需 | 错版本/错 source 不得执行 |
| [packed reference](../../tools/kws_abi2_reference.py)、[tests](../../tools/test_kws_abi2_reference.py) | finite causal padding，保持 ABI 数值 | 每 descriptor、pre-LUT、尾部与负 history |
| [RTL fixture exporter](../../tools/export_kws_w8a8_rtl_fixture.py)、[tests](../../tools/test_export_kws_w8a8_rtl_fixture.py) | 新图/image/golden 绑定；检查 fixed count | wrong model/old golden/old LUT 负例 |
| [stream common](../../tools/kws_stream_common.py) | 新 profile/版本、明确路径，保留旧 profile | 禁止默认旧 image 参与新运行 |
| [stream compiler](../../tools/compile_kws_stream_schedule.py)、[tests](../../tools/test_kws_stream_schedule.py) | causal taps；past/future 独立传播；重新分配 rings | lag0、history116候选；age/depth/越界/分支负例 |
| [generated stream](../../generated/stream/kws_stream_schedule.svh) | 从新 schedule 生成；显式模型/profile身份 | 不手改58→0；新旧快照可恢复 |
| [stream reference](../../tools/kws_stream_reference.py)、[tests](../../tools/test_kws_stream_reference.py) | 兼容新 schema；startup 标志来自显式依赖元数据 | finite vs continuous、GAP、STOP、restart |
| [graph oracle](../../kws-stream-eval-20261013/src/kwsnpu/bcresnet.py)、[framemachine](../../kws-stream-eval-20261013/src/kwsnpu/framemachine.py)、[streamexec](../../kws-stream-eval-20261013/src/kwsnpu/streamexec.py) | 新因果图与依赖分析支持；可新增独立 oracle 替代扩展 | 不与 packed reference 共享同一 tap helper 来制造自洽 |
| [stream fixture](../../tools/kws_stream_fixture.py)、[assets](../../tools/kws_stream_assets.py)、[tests](../../tools/test_kws_stream_assets.py) | 所有 model/image/bundle/schedule 路径显式传递 | model banks、columns、PCM fixture 同一身份 |
| [runtime pkg](../../rtl/v1/abi2/abi2_runtime_pkg.sv)、[desc decode](../../rtl/v1/abi2/abi2_desc_decode.sv)、[desc runtime](../../rtl/v1/abi2/abi2_desc_to_runtime.sv) | 新 flag/geometry/合法性，保留 captured command | 参数截断前检查；旧 descriptor 回归 |
| [program preflight](../../rtl/v1/abi2/abi2_program_preflight.sv) 及相关读参数/配置路径 | 检查新版本/能力/geometry，按实际接口落地 | 新旧资产错配在执行前失败 |
| [NFU](../../rtl/v1/abi2/abi2_nfu_engine.sv)、[CIM](../../rtl/v1/abi2/abi2_cim_dense_engine.sv) | finite 时间左 padding；stream 使用已核验 time_base/time_zero；频率轴保留 | temporal tap、frequency边界、dilation与权重顺序 |
| [execute fabric](../../rtl/v1/abi2/abi2_execute_fabric.sv) | 传递/捕获新上下文，按需；保持取消域 | stalls/retire/owner不串帧 |
| [stream ctrl](../../rtl/v1/stream/kws_stream_ctrl.sv) | 显式startup阈值、lag0调度、输出window标签 | 首窗、216候选、完整帧提交、STOP/ABORT |
| [state store](../../rtl/v1/stream/kws_stream_state_store.sv) | 优先不改物理功能；按新allocation检查容量 | C4、跨bank、held response、wrap/invalid owner |
| [NPU top](../../rtl/v1/stream/kws_npu_stream_top.sv)、[PCM top](../../rtl/v1/stream/kws_pcm_stream_top.sv) | 新模型身份/版本、load锁、FE兼容绑定 | SHA声明不能代替bank装载真实性 |
| [FE contract](../../spec/frontend/kws_fe_continuous_contract.md)、[FE reference](../../tools/kws_continuous_fe_reference.py)、[FE executor](../../tools/kws_fe_executor.py)、[FE RTL](../../rtl/v1/frontend/) | G5按确认的训练匹配需求修改 | 真实PCM全链路、完整阶段golden、范围证明 |
| [stream TB](../../tb/v1/stream/)、[ABI2 unit TB](../../tb/v1/unit/) | causal算子/模型/恢复/计数/负例；保留非因果组 | actual DUT trace全比、无零检查PASS |
| [campaign](../../scripts/run_kws_stream_validation.py)、[RTL runner](../../scripts/run_kws_stream_rtl.py)、[STA runner](../../scripts/run_kws_stream_sta.py) | profile/资产路径贯穿；严格evidence | 不混旧build；source/fixture snapshot一致 |
| [current progress](../abi2_current_progress.md)、[stream contract](../../spec/abi2/kws_stream_execution_plan.md)、验证报告 | 新增因果profile与阶段证据，历史基线单列 | 不覆盖历史实际结果；未决项显式 |

注意同目录其他文档由并行协作者维护；执行本计划时先查看 git diff 与工作所有权，避免覆盖用户或其他 agent 正在修改的文件。

## 9. 分阶段实施门禁

### G0：基线与源资产冻结

产物：tag commit、工作区差异清单、旧/新 source asset manifest、环境版本、源 full checkpoint、校准来源、现有测量索引。确认旧模型与算法 v2 并非同一数值基线。

退出条件：新对话无需猜测路径即可读取源模型和旧实现；缺失 WAV 可以阻挡完整准确率重测，但不阻挡 ABI/结构/小样本准备；不得虚报完整准确率已复测。

### G1：接口、数值、时间语义冻结

产物：ABI 扩展决策记录；每层 before/after padding 表；tap/age/lag/past-support ledger；finite/continuous 契约；初步 SRAM ledger；FE 差异表。

退出条件：确定新 image 如何被旧执行端拒绝；head/classifier 频率 padding 正确；首判决 n=100/full-context n=216 候选有独立推导；所有 unresolved 项标明 owner、证明方法和阻挡阶段。

### G2：导出与 finite ABI 数值闭环

产物：新 exporter、strict bundle/golden、new lowering/image/manifest/model banks、per-layer误差与准确率报告。

退出条件：新独立 ABI 图与 packed finite reference 每个架构边界逐位一致；新旧源混用负例通过；数值范围证明通过；目标准确率已重新测量或明确缺数据而保持门禁未通过。不能以 Q20 报告代填。

### G3：持续流软件调度闭环

产物：新 schedule/ring allocation/generated SV、连续图与 packed stream 的列/GAP/logits/身份逐位结果。

退出条件：无未来读、负 history 与缺失正 history 区分、至少多次 102 槽回绕、session restart、short STOP、101/102/216/217边界、错误资产/age/depth负例都覆盖。确认 future=0 与 past=116 的实际传播。

### G4：RTL 单元、整网、生命周期

顺序：descriptor/preflight → temporal NFU/CIM → state/GAP → feature stream full network → protocol/abort → 原整窗回归。

退出条件：同一 frozen source 下每个执行列、pre-LUT、GAP INT32 和全部 A8 logits 与新 ABI golden 逐位一致，非零比较数；随机背压不影响值/身份；所有已接受事务排空；验证器 bit flip 负例命中指定数值 checker。无新增 dense 数字 fallback。

### G5：FE 与实际 PCM 系统

产物：冻结完整 FE 定义、适配后的 coefficients/proof/manifest/oracle/RTL、实际 PCM→FE→NPU 报告、离线和连续流准确率/检测协议。

退出条件：DUT NPU 输入来自真实 DUT FE，不能用 golden feature 替代；跨 16,000 样本无重启/右反射；短尾/STOP/取消正确；独立 WAV 测试结果完整且数据协议清晰。若需要后续训练，先完成可复审的域差异报告并另记版本。

### G6：性能、资源、时序与发布

产物：相同 source hash 下的 cycles/吞吐、ring占用、Macro计数、LUT/FF/BRAM/DSP、STA 与保留限制、最终验收矩阵。

退出条件：在明确时钟与有界背压条件下 100 frame/s；PCM 16 kHz 实时输入无采样 deadline miss；旧功能回归通过。前视、采集窗、计算、队列、输出停顿分别报告。不以 FPGA OOC 综合冒充 ASIC 功耗/布局布线签核，不承诺“0前视即0延迟”。

## 10. 可执行命令与尚需实现的接口

所有命令在仓库根目录执行。以下已按当前源文件核实参数，但**本轮没有执行 RTL 仿真/训练/综合**。旧路径命令属于 baseline；新路径命令需对应 G1/G2 修改完成并经过 dry-run 后才能运行。

### 10.1 当前已有的只读/轻量检查

```powershell
python -B algorithm/causal_review_1019/review_check.py
python -B algorithm/causal_review_1019/review_check.py --integer
python tools/abi2/gen_abi2.py --check
python -m unittest -v tools.abi2.test_abi2 tools.test_lower_kws_w8a8 tools.test_compile_kws_w8a8 tools.test_gen_npu_image_v2 tools.test_kws_abi2_reference tools.test_export_kws_w8a8_rtl_fixture
python scripts/run_kws_stream_validation.py --dry-run --stage P0 P1 P2 P3 P4 --negative
```

`--integer` 需要 torch/numpy，仅检查少量 golden 与算术，不重跑 4,890 条。部分工具测试依赖已有认证资产；出现 skip 或 fixture 缺失不能计入完整门禁 PASS。dry-run 只检查计划，不产生功能证明。

### 10.2 当前生产链可复用的命令形态

以下约定新目录为 `build/kws_causal_v1`，其内容由本计划未来阶段产生；这些路径在文档编写时不代表已经存在。`--model-id/--program-id` 应从项目身份登记分配新值，下面以 PowerShell 变量占位，使用前必须赋明确合法 uint32 值并写入 manifest，不可继承旧模型 ID 冒充同一模型。

```powershell
python tools/abi2/gen_abi2.py
python tools/abi2/gen_abi2.py --check
python -m tools.lower_kws_w8a8 build/kws_causal_v1/bundle --output build/kws_causal_v1/lowering.json --baseline-spec model/v1/specs/kws_nfu69.json --golden-bundle build/kws_causal_v1/bundle/golden --audit-report build/kws_causal_v1/lowering_audit.json
python -m tools.compile_kws_w8a8 --bundle build/kws_causal_v1/bundle --golden-bundle build/kws_causal_v1/bundle/golden --baseline-spec model/v1/specs/kws_nfu69.json --model-id $CausalModelId --program-id $CausalProgramId --out-dir build/kws_causal_v1/program
python -m tools.kws_abi2_reference --image build/kws_causal_v1/program/model_image.bin --manifest build/kws_causal_v1/program/manifest.json --input-npy build/kws_causal_v1/input.npy --input-layout NCHW --output-npy build/kws_causal_v1/packed_logits.npy --trace-json build/kws_causal_v1/packed_trace.json
python tools/export_kws_w8a8_rtl_fixture.py --image build/kws_causal_v1/program/model_image.bin --manifest build/kws_causal_v1/program/manifest.json --golden-bundle build/kws_causal_v1/bundle/golden --sample-index 0 --out-dir build/kws_causal_v1/model_fixture
python -m tools.compile_kws_stream_schedule --bundle build/kws_causal_v1/bundle --image build/kws_causal_v1/program/model_image.bin --manifest build/kws_causal_v1/program/manifest.json --lowering build/kws_causal_v1/lowering.json --out-dir build/kws_causal_v1/stream --decision-period 1
python -m tools.kws_stream_fixture --bundle build/kws_causal_v1/bundle --image build/kws_causal_v1/program/model_image.bin --manifest build/kws_causal_v1/program/manifest.json --schedule build/kws_causal_v1/stream/stream_schedule.json --out-dir build/kws_causal_v1/stream/fixture --session-frames 360,173
python -m tools.kws_stream_assets columns --fixture build/kws_causal_v1/stream/fixture
```

使用条件和现存坑点：

- 新 exporter 的 CLI 尚需在 G2 实现并补到本节；不要伪造已存在的转换命令。
- `lowering --baseline-spec` 当前检查包含旧 geometry/padding，不完全是控制信息。G2 必须拆分“保留控制调度”的审计与“新图几何”的审计，不能让旧 spec 数值成为目标来源。
- stream compiler 当前即使指定 `--out-dir`，也写固定的 `generated/stream/kws_stream_schedule.svh`。先将旧 include 纳入基线并提供 profile 显式选取/输出路径能力；不要以为新 out-dir 自动隔离生成物。
- `kws_stream_assets model` 当前 CLI 只有 `--source/--out-dir`；其函数还依赖默认旧 image/manifest。`pcm` CLI 只有 `--samples/--salt/--tables/--out-dir`，不暴露新 bundle/image/schedule。必须先增加并贯穿这些参数，然后补录真实命令。只改 `--out-dir` 会混用旧生产资产。
- `run_kws_stream_validation.py` 当前大量路径固定为 `build/kws_stream_v1`、`build/w8a8_program` 与旧 model fixture，且没有通用新模型 `--fixture` 参数。G3 必须显式引入 profile/路径配置并写测试；在此之前禁止把该 campaign 的默认 PASS 当作 causal PASS。
- 不默认加 `--force` 覆盖目录。一次运行一个独立目录，锁定 manifest，再传给下游。

### 10.3 已有 RTL runner 的实际入口

下面是经过源码核实的 filelist/top 组合。新的 fixture root 应包含 runner/TB 需要的 schedule arrays、model banks、feature fixture、PCM fixture；生成的 SV include 必须与之匹配。`--fixture` 只选 fixture，不自动选择新的 SV schedule。

```powershell
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/engine_files.f --top abi2_stream_nfu_tb --top abi2_stream_cim_tb --fixture build/kws_causal_v1/stream --seed 1
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/state_store_files.f --top kws_stream_state_store_tb --fixture build/kws_causal_v1/stream --seed 1
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/full_files.f --top kws_npu_stream_tb --fixture build/kws_causal_v1/stream --plusarg MODE=0 --seed 1
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/ctrl_files.f --top kws_stream_ctrl_tb --fixture build/kws_causal_v1/stream --seed 1
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/pcm_files.f --top kws_pcm_stream_tb --fixture build/kws_causal_v1/stream --plusarg MODE=0 --seed 1
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/pcm_files.f --top kws_pcm_stream_tb --fixture build/kws_causal_v1/stream --plusarg MODE=2 --seed 1
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/pcm_files.f --top kws_pcm_stream_tb --fixture build/kws_causal_v1/stream --plusarg MODE=3 --seed 1
```

默认 `--timeout 1800` 秒、XSim 路径 `E:/vivado2021.1/Vivado/2021.1/bin`，均可通过现有 `--timeout`、`--xsim-bin` 覆盖。`--compile-only` 不是验收；MODE=1 smoke 不是完整系统验收；MODE=2 发布 logits 后 abort、MODE=3 25 MHz/16 kHz 定时输入均要重新跑目标模型。

以下现有回归必须保留，新增 causal cases 不替换旧 cases：

```powershell
python scripts/run_abi2_rtl_regression.py --test abi2_model_mem_tb --keep
python scripts/run_abi2_rtl_regression.py --test abi2_runtime_pkg_tb --test abi2_nfu_engine_tb --test abi2_cim_dense_engine_tb --test abi2_shared_postop_tb --test abi2_execute_fabric_tb --test abi2_kws_full69_e2e_tb --keep
python scripts/run_abi2_rtl_regression.py --test abi2_desc_decode_tb --test abi2_program_preflight_tb --test abi2_postop_rne_tb --test abi2_postop_resadd_tb --keep
```

如 test registry 与此文不符，先读 runner 的 test 表并更新计划，不能将未知 test 当作已执行。旧 full69 fixture 与新 schema能力之间必须有明确兼容分支。

### 10.4 综合、时序与新 campaign

```powershell
python scripts/run_kws_stream_sta.py --targets npu frontend --dry-run
python scripts/run_kws_stream_sta.py --targets npu frontend
python scripts/run_kws_stream_sta.py --top kws_pcm_stream_top --filelist tb/v1/stream/pcm_files.f --period-ns 40 --run-dir build/kws_causal_v1/sta_pcm
```

已核实默认 part=`xc7a100tcsg324-1`、默认 period=10 ns、默认 timeout=7200 秒、Vivado 路径 `E:/vivado2021.1/Vivado/2021.1/bin/vivado.bat`。单次一个 XSim、一个 Vivado，保存 source/fixture 快照；新 campaign CLI 实现后，将 dry-run 的实际完整参数和运行目录写进阶段记录。不得把旧 STA 报告作为修改后 RTL 时序证据。

## 11. 验证矩阵与负例

### 11.1 数值与结构

- K1/K3/K5、dilation1/2/4/8；causal temporal tap 的权重顺序、负 history、首帧、频率边缘、频率 stride。
- head SAME_H 与 classifier VALID_H 分别验证；频率-only DWCONV 不受 causal_w 影响。
- 所有 12 个 SSN、五频率组、组切换边界、负 multiplier/offset允许范围；12 个 SiLU pre/post-LUT；residual二/三路独立 scale与广播。
- A8 −128/−127/0/127、正负 tie-even、MAC最大值、INT64乘加上界、shift0/63、relu/saturation/LUT顺序。
- GAP `new=-128, old=127` 和反向极值；第 101/102 次更新；102槽回绕；不能在低位先相减；sum与FC每帧只提交一次。
- 相同前缀、不同未来的输入：causal 已发布列/窗口不得改变；改变历史只影响正确感受野。
- graph/packed/RTL 要比全部 descriptor与pre-LUT的值、地址、逻辑帧、generation，不能只比 argmax。

### 11.2 时间、协议与恢复

- session F=0,1,99,100,101,102,116,117,216,217,360，以及多次 ring wrap 的长流。
- 五拍特征包首/中/末 beat停顿、错误LAST、跳帧/重复帧、半包STOP；两拍logits分别背压，payload和window_end/startup/session保持稳定。
- command、模型参数、state read/write、Macro请求/响应、post-op到commit各处随机有界背压；control与data同一enable推进。
- 在输入、节点执行、写状态、GAP更新、结果尚未发布、结果已经发布、DONE held阶段ABORT；已接受事务排空，新session不读旧owner。
- 重复外部session ID、generation更新、模型load与START同拍、busy时load拒绝、计数上界、hard flush所有参与者同步。
- PCM不足257、257边界、15999/16000/16001、完整帧右前沿、PCM ring满/回绕/同时释放写入；跨16000不反射/不重置。

### 11.3 必须故意失败的检查

- 使用旧 image + 新 schedule、新 image + 旧 banks、新 golden + 旧 scales、错误 FE bundle、正确声明SHA配错内容：host资产校验必须识别，不能指望RTL实际计算 SHA。
- 不支持的 ABI版本/causal_w组合、非法pad3、reserved bits、错误kernel、age<0、depth不足、地址越界、错误branch tensor绑定。
- 修改一个预期column bit应命中特定 COLUMN mismatch；修改FE预期bit应命中特定FE checker；修改GAP/logit/窗口标签各应命中对应检查。
- 负例的编译失败、缺fixture、工具超时、watchdog或无关fatal不能算“成功检测数值错误”。
- 比较数量为0、unittest skip、仅compile、用golden代替DUT输入均不能形成PASS。

### 11.4 性能与资源

记录 accepted input→last input beat→节点开始/结束→GAP commit→首/末logit handshake→DONE 的边沿时间，分清采样等待、计算、队列、输出背压。修改地址流水时提供边沿级 latency 表和冲激验证，不按GUI/IP名猜延迟。

100 frame/s 的约束应写为每帧计算及有界排队能在10 ms节拍内持续服务；25 MHz 时10 ms为250,000 cycles，但单帧平均低于预算不能替代长流无overrun证明。Macro program/compute计数目前是当前/最后一个op而非全session累计，需增设或在trace上汇总，不能直接用已有末值估算全会话能耗。

逻辑缓存减少不保证LUT/BRAM成比例减少；固定state store深度、C4对齐和BRAM粒度需要综合核对。不得为了“节省状态”改变SSN/SiLU数值边界或破坏GAP旧值。

## 12. 未决项与执行时的处理方式

| 未决项 | 当前推荐/事实 | 解除方式 | 阻挡阶段 |
|---|---|---|---|
| tag实际commit与ignored资产恢复 | 使用r1 tag及commit `5c02e2d`，复用原release资产清单 | G0读取tag、核对归档/恢复脚本和算法manifest | 所有修改前 |
| causal ABI编码/版本能力 | 推荐显式causal_w，保留旧pad_mode | schema/decoder/host接受拒绝矩阵评审 | G2/G4 |
| Q20→ABI量化边界精度 | 不能直接无损转换 | 新ABI导出、逐层诊断、固定验证集策略 | G2 |
| 允许的准确率退化阈值 | 用户未在资料中给出新硬件数值阈值 | 先给完整可复核测量；不自行把“相近”定义为验收 | 精度发布 |
| source FE完整默认参数 | 算法代码未显式展开全部参数 | 冻结环境中导出实际窗口/center/Mel定义 | G5 |
| FE与训练域的适配方式 | 特征域先闭环，PCM后单独gate | A/B前端误差和准确率，选择实现并记版本 | PCM完成 |
| 首窗100/full-context216 | 由当前拓扑推导的候选 | 独立图传播+impulse+长流test确认 | G3/G4 |
| 新SRAM footprint | 不能引用Python2616B作为芯片指标 | 生成allocation、物理C4 ledger与综合 | G3/G6 |
| continuous检测产品指标 | 现数据仅离线分类 | 固定阈值/平滑/触发协议与连续音频集，另行评估 | 产品唤醒声明 |

执行者应先完成不依赖未决项的实现与证据，再把需要用户决定的具体方案和代价提交；不能因存在后续精度目标而停止所有可执行准备。涉及新的训练目标、接口改动或资源指标时，将可复审的结果作为决策依据。

## 13. 最终完成标准

仅当以下事项全部有对应产物时，才写“全因果 RTL 迁移完成”：

1. 推荐的非因果r1 tag可恢复，算法manifest所需证据完整；原tag保持不动，新模型/ABI/profile/FE身份唯一，旧新结果不混淆。
2. 原通道full结构、SSN/SiLU、14处时间卷积因果化、频率geometry有机器可读审计。
3. 新硬件W8A8数值模型与packed reference逐位一致；量化精度是新测量，不借用Q20报告。
4. schedule证明无未来读、正确past support、合法ring allocation、101滑窗与startup标签。
5. feature stream RTL全链路逐位通过、负例真实命中、背压/abort/restart及旧回归通过。
6. 实际PCM FE域已确认并闭环；若尚未完成，只能交付“特征域迁移”，明确后续门禁。
7. 同一源码快照的吞吐、资源与时序证据完整，目标条件与未签核物理限制透明。
8. 新对话可凭相对路径、manifest、完整命令、工具版本、seed和运行目录复现；无需依赖聊天记忆。

## 14. 阶段版本与交接记录

实施时追加记录，不覆盖旧结论。每次变更至少写以下字段：

```text
阶段/版本：
日期：
基线tag与commit：
实现commit或工作区source hash集合：
模型profile、checkpoint SHA：
ABI schema/版本/能力：
bundle/image/manifest/schedule/generated SV SHA：
FE profile/table SHA：
本次修改文件：
完整执行命令与工具版本：
测试seed、实际比较数量、退出码：
产物目录与报告链接：
准确率协议/正确数/总数（如执行）：
周期/资源/时序条件（如执行）：
未决项、失败首因、下一步：
```

| 版本 | 状态 | 记录 |
|---|---|---|
| [`kws-noncausal-baseline-20261020`](../versioning/versions/kws-noncausal-baseline-20261020.md) | 保持不动的原历史基线 | commit `acd89c6`；遗漏29个算法manifest所需证据文件，实施推荐使用r1 |
| [`kws-noncausal-baseline-r1-20261020`](../versioning/versions/kws-noncausal-baseline-r1-20261020.md) | 推荐实施与恢复基线 | commit `5c02e2def78311d01eae035d32b600bae3703b4b`；仅补算法证据，RTL/model/schedule/release不变 |
| [`kws-causal-plan-v1.0-20261020`](../versioning/versions/kws-causal-plan-v1.0-20261020.md) | 本文完成 | 已核对源算法、现有stream/compiler/ABI/FE/runner；没有实施RTL改动或运行仿真 |
| G0 | 已通过 | r1基线与资产冻结 |
| G1 | 已实现并检查 | 显式causal_w、ABI2.1、数值合同 |
| G2 | v0.1/v0.2软件通过 | 导出与finite逐边界数值闭环 |
| G3 | v0.1/v0.2软件通过 | 零未来依赖、continuous调度与生命周期 |
| G4 | v0.1/v0.2与旧回归通过 | 两版均实际6步通过，含数值故障注入；旧ABI32项通过 |
| G5 | 固定FE适配、离线评估与实际PCM功能通过 | 3秒25MHz/16kHz零deadline miss；连续触发指标另行定义，不宣称复现v2成绩 |
| G6 | 实测吞吐、RAM/MAC账本、组合综合与独立恢复完成 | 物理时序/功耗不签核，不推送 |

## 15. 实施进展（2026-10-20至21，characterization v0.1 / fixed-FE v0.2）

本节覆盖上文“尚不存在/未实施”的历史描述，不改写原基线验收记录。
实施分支为 `codex/causal-rtl-v1`；v0.1路径为`build/kws_causal_v1/`，
用户选定固定FE适配后的CAF1路径为`build/kws_causal_fe_v1/`。
新 wrapper 草案不属于本次迁移的 RTL 实施范围。

- G0 已通过：r1 tag/commit、1,216 项归档哈希、算法包 182 文件和 47 项报告计数验证通过，
  见 [G0 记录](../versioning/evidence/causal_v1/g0.json)。
- G1 已实现：schema revision 8、W0[26] `causal_w`、ABI2.1 capability，
  head SAME_H/classifier VALID_H 分离。见 [ABI 决策](kws_causal_abi_v1.md)。
- G2 已形成**精度未验收的 characterization 模型**：81→69，14 个时间卷积因果化。
  新增 exporter、独立图 oracle、packed finite comparison。八条样例的架构数值闭环
  不等于准确率验收；25 个缺少对应校准的 A8 边界暂用记录在 manifest 中的解析范围。
- G3 已通过两条软件执行路径的逐层/逐 pre-LUT/GAP/logits 对比：
  360 帧→260 判决、173 帧→73 判决；实际新图 lag=0、past=116、首判决100、
  full-context216。新 allocation 为每 bank 2635 entries，共10540 B；
  历史5712 B是此次新图生成值，不借用算法 Python 的缓存口径。
- G4 v0.1实际6步通过，包含360/173帧、2,263,212个descriptor A8、
  99,544个PRE_LUT值、17,312个GAP值、333组logits及两个数值故障注入；
  旧模型32项ABI与旧ROM控制器回归通过。先前中断/工具失败记录保持不动。
- G5用户选择保持现有FE。CAF1/CFP1 v0.2使用960条v0.01训练样本重新校准，
  验证集2966/3093，冻结后测试集2969/3081；同FE浮点测试集2970/3081。
  不微调，不借用缺失原WAV的v2成绩。新模型实际G4六步、PCM三种模式通过：
  25MHz/16kHz连续48,000采样→299帧→199组logits，116组startup、83组full-context，
  零采样deadline miss。首PCM→首valid实测1.01920756 s，
  结果包末拍间隔9.99992～10.00020 ms；完整历史首包于2.17920788 s完成。
- G6已形成RAM数组62,364 B及稳态24,956 MAC/帧账本；3秒实际Macro program/compute
  为395,456/49,733。总内部SRAM读写带宽未实测，文档只给明确口径的payload。
  两版独立NPU及CAF1组合PCM top综合已执行；组合top为25,014 Slice LUT、
  16,615 FF、95 DSP、28.5个36Kb等效BRAM。25MHz条件下setup WNS 17.995ns，
  临时I/O预算的hold WHS -0.389ns；未布局布线或物理签核。
  v0.1已归档2,488文件，v0.2另归档3,753文件；两版均完成隔离恢复。
  CAF1首次恢复发现filelist换行转换，原失败完整保留；精确保留其原始字节后，
  新checkout的25步复验全部通过，12条finite零差异、54份PCM来源原字节一致。
  本地交接标签为`kws-causal-fixed-fe-v0.2-20261020`，详细提交及SHA见版本记录。

本次PCM功能验收使用真实DUT FE输出进入DUT NPU；固定FE有限分类精度与连续
服务能力分别测量。连续检测阈值、FAR/FRR、误唤醒/小时尚未定义，因此不将本轮
“因果RTL和PCM功能闭环”扩大为完整唤醒产品签核。第11.3节的GAP/logit/窗口标签
检查器负例已在独立测试wrapper与fixture中实际补齐，不改变生产DUT和原TB；
FE负例则通过19份当前源码与历史真实负例逐SHA一致性核对复用，保留历史口径。

截至v0.2验收时保留旧默认入口，因果构建显式选ROM。2026-10-23按用户要求，
v0.3将根RTL流式profile与通用RTL/STA runner默认切换为CAF1，旧ROM保持原样、
通过`--legacy-profile`显式回归；自定义ROM仍支持，模型/fixture/ROM身份检查保留。
本次不是重训模型或重新取得物理签核，检查范围见
[默认入口v0.3记录](../versioning/versions/kws-caf1-default-v0.3-20261023.md)。
已结合用户提供的完整SoC RTL形成[CAF1接入方案](kws_caf1_soc_integration_v1.md)，
当前待用户认可；SoC wrapper、任务ABI和CDC尚未实施。

当前实际命令：

```powershell
python tools/export_kws_causal_w8a8_bundle.py --help
python tools/validate_kws_causal_finite.py --help
python scripts/run_kws_causal_feature_validation.py --help
```

具体产物、检查结果、失败记录、直接可复制的CAF1运行命令及后续范围见
[固定FE版本记录](../versioning/versions/kws-causal-fixed-fe-v0.2-20261020.md)和
[当前实现入口](../architecture/kws_causal_rtl_v1.md)。最初未校准模型的历史范围见
[characterization记录](../versioning/versions/kws-causal-characterization-v0.1-20261020.md)。
