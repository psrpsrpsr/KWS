# KWS 当前非因果 RTL 架构基线（2026-10-20）

**状态：迁移前的历史非因果代码基线记录。**

更新索引：本文保留的是 r1 **历史非因果基线**。2026-10-20 已在
`codex/causal-rtl-v1` 增加了可显式选择的因果 profile，已通过固定FE校准版的RTL/PCM功能验收；
新行为见[因果 RTL 实现](kws_causal_rtl_v1.md)，实际验证见
[CAF1版本记录](../versioning/versions/kws-causal-fixed-fe-v0.2-20261020.md)。
下文历史数字不自动成为修改后 RTL 的证明。

本文记录根仓库中已经实现的 ABI2/W8A8 整窗 NPU、持续特征流 NPU 和连续 PCM 前端，作为后续全因果模型迁移的对照。内容依据当前 RTL、生成调度、数值契约和已有验收记录；编写本文不代表重新执行了全部仿真、综合或物理签核。

推荐使用不可变 Git 标签 `kws-noncausal-baseline-r1-20261020` 恢复代码及完整证据，其 commit 为 `5c02e2def78311d01eae035d32b600bae3703b4b`。原标签 `kws-noncausal-baseline-20261020` 保持指向 `acd89c69c34a090307c4e341020157800fbb0e07`，不移动，仍可作为原非因果 RTL 的起点。

从原标签到r1只补入29个先前被ignore、但算法manifest要求存在的日志文件。RTL、模型、生成调度和release资产均未改变；r1修复的是证据恢复完整性，没有实施因果迁移。归档目录继续使用 `releases/kws-noncausal-baseline-20261020/`，无需另建r1资产包。可用以下命令核对两个标签及差异：

```text
git rev-parse 'kws-noncausal-baseline-r1-20261020^{commit}'
git rev-parse 'kws-noncausal-baseline-20261020^{commit}'
git diff --stat kws-noncausal-baseline-20261020 kws-noncausal-baseline-r1-20261020
```

恢复时应将代码、规格、生成物和经哈希绑定的模型/fixture一起恢复。标签只保存被纳入 Git 的文件；它不会自动保存被忽略的 `build/` 资产，也不会保存外部训练数据、EDA 安装或真实 Macro 交付物。本文后半部分列出复现所需资产与证据范围。

## 1. 阅读范围与版本辨识

仓库保留了不同阶段的设计，不能把同名模块或旧 README 的状态直接合并：

| 路径/入口 | 所属阶段与用途 | 本文处理方式 |
|---|---|---|
| [根 README](../../README.md)、[旧单 Macro 架构](../architecture.md)、`rtl/top`、`rtl/control` | 早期 v0.1：一次 descriptor 的 weight/input/DOT/量化/writeback 垂直切片 | 历史背景，不作为当前 KWS 网络能力依据 |
| [rtl/v1 README](../../rtl/v1/README.md)、`rtl/v1/top`、`rtl/v1/cim`、`rtl/v1/nfu` | 旧 v1/A24 路径与其演进资料 | 与 ABI2 生产意图路径区分 |
| [ABI2 core](../../rtl/v1/abi2/README.md)、[当前进展索引](../abi2_current_progress.md) | 当前 W8A8 整窗 core、后处理优化和验证进展 | 当前基线的一部分；README 中标明为历史的“尚无 AXI”等文字不能覆盖新代码 |
| [AXI wrapper](../../rtl/v1/abi2_axi/README.md) | 整窗 core 的 AXI-Lite/AXI4 外围 | 当前已有实现 |
| [持续流实施与验收计划](../../spec/abi2/kws_stream_execution_plan.md)、`rtl/v1/stream` | 2026-10-15 已验收的非因果持续流实现 | 本文主要迁移对照 |
| `algorithm/review_1019/project/t/a/...` | 算法交付包中的源码/结果快照 | 不替代根仓库当前 RTL，也不证明根 RTL 已接入其新模型 |

当前流式路径绑定原生产 canonical W8A8 网络，保留非因果时间卷积、SSN、SiLU和58-hop前瞻。算法目录中的全因果 v2 权重与软件整数模型尚未成为本基线的 RTL 数值 oracle。

## 2. 系统边界与三种执行入口

当前 NPU 是面向 BCResNet-1 的 descriptor 驱动混合架构。dense 卷积、pointwise 和 FC 使用一颗逻辑 Macro-CIM；depthwise、pool 和 residual 使用数字 NFU；两者共享参数化 post-op 和 A8 写回。具有 descriptor 编码不等于可执行任意网络：生产软件、preflight、存储容量和流式 controller 都存在明确限制。

```mermaid
flowchart LR
    PCM[PCM16 连续样本] --> FE[连续 FE]
    FE -->|每帧 40B| STREAM[流式 controller 与固定调度]
    HOST[Host 特征流] --> STREAM
    AXI[AXI-Lite 配置与 AXI DMA] --> CORE[整窗 core 与 sequencer]
    STREAM --> FAB[Execute fabric]
    CORE --> FAB
    FAB --> CIM[CIM dense engine]
    FAB --> NFU[NFU]
    CIM <--> MACRO[外部 N64/M8 Macro]
    CIM --> POST[Shared post-op]
    NFU --> POST
    POST --> STATE[整窗 SPAD 或流式 state store]
    STATE --> FAB
    MEM[Weight / Parameter / LUT] --> FAB
    MEM --> POST
    STATE --> OUT[12 个 A8 logits]
```

图中的整窗与流式是不同顶层的实例化选择，不表示两套 controller 同时争用一套计算单元。流式 top 直接实例化 execute fabric、model memory、preflight 和独立 state store，不把每帧包装成一次完整的整窗 core 作业。

| 入口模块 | 输入、输出和控制 | 主要用途 |
|---|---|---|
| [abi2_kws_core.sv](../../rtl/v1/abi2/abi2_kws_core.sv) | 协议无关配置/模型装载，4,040 个 A8 输入，16 B 输出，held completion/IRQ | 固定 W101×H40×C1 整窗推理 |
| [abi2_kws_axi_top.sv](../../rtl/v1/abi2_axi/abi2_kws_axi_top.sv) | 32-bit AXI-Lite；64-bit AXI tensor DMA | 对 SoC 暴露整窗任务 |
| [kws_npu_stream_top.sv](../../rtl/v1/stream/kws_npu_stream_top.sv) | START/STOP/ABORT；40 B/帧特征流；每个完整判决16 B logits | 由外部前端提供连续A8特征 |
| [kws_pcm_stream_top.sv](../../rtl/v1/stream/kws_pcm_stream_top.sv) | 同时钟域 PCM16 valid/ready；集成连续 FE 与特征流 NPU | 端到端持续音频处理 |

时钟/复位端口为 `clk_i`、低有效 `rst_ni`，另有共同恢复域的 `flush_i`。当前 PCM 入口可以回压，不含 I2S/PDM 接收器、异步时钟桥或真实麦克风时钟控制。所有外部 Macro 接口依然是待物理宏实现对接的逻辑引脚边界。

## 3. 当前模块职责与源码导航

| 层次 | 当前文件 | 责任与迁移相关边界 |
|---|---|---|
| ABI 单一事实源 | [kws_npu_abi2.json](../../spec/abi2/kws_npu_abi2.json) | 二进制字段、数值规则、容量及保留字段；schema revision 7，ABI major 2 |
| 生成绑定 | [SV package](../../generated/abi2/kws_npu_abi2_pkg.sv)、[Python](../../generated/abi2/kws_npu_abi2.py)、[C](../../generated/abi2/kws_npu_abi2.h) | 相同 schema 生成；不得另写一套 opcode/宽度常量 |
| runtime命令 | [abi2_runtime_pkg.sv](../../rtl/v1/abi2/abi2_runtime_pkg.sv) | job/op/descriptor身份、采样后的A/B role、ACC32 packet、内部stream context |
| descriptor解析 | [abi2_desc_decode.sv](../../rtl/v1/abi2/abi2_desc_decode.sv)、[abi2_desc_to_runtime.sv](../../rtl/v1/abi2/abi2_desc_to_runtime.sv) | opcode/engine/几何/flag/地址范围检查，形成runtime command |
| 程序发布 | [abi2_descriptor_store.sv](../../rtl/v1/abi2/abi2_descriptor_store.sv) | 双bank、inactive staging、byte-valid检查、原子COMMIT和generation |
| 参数预检 | [abi2_param_program_reader.sv](../../rtl/v1/abi2/abi2_param_program_reader.sv)、[abi2_program_preflight.sv](../../rtl/v1/abi2/abi2_program_preflight.sv) | 执行前逐指令检查参数类型、数量、LUT范围及绑定 |
| 整窗生命周期 | [abi2_kws_job_controller.sv](../../rtl/v1/abi2/abi2_kws_job_controller.sv)、[abi2_job_sequencer.sv](../../rtl/v1/abi2/abi2_job_sequencer.sv) | START快照、预检、输入、执行、输出、completion；barrier/role swap |
| dispatch和退休 | [abi2_execute_fabric.sv](../../rtl/v1/abi2/abi2_execute_fabric.sv) | 唯一路由、engine/post-op同拍接令、写回与完成汇合、错误及取消 |
| dense计算 | [abi2_cim_dense_engine.sv](../../rtl/v1/abi2/abi2_cim_dense_engine.sv) | K64向量收集，M8输出分组，Macro编程与计算；不含数字dense fallback |
| 非dense计算 | [abi2_nfu_engine.sv](../../rtl/v1/abi2/abi2_nfu_engine.sv)、[abi2_mac4_acc32.sv](../../rtl/v1/abi2/abi2_mac4_acc32.sv) | DW、AVGPOOL_H、GAP_W、RESADD；四lane ACC32及branch sideband |
| 数值后处理 | [abi2_shared_postop.sv](../../rtl/v1/abi2/abi2_shared_postop.sv)、[abi2_postop_lane.sv](../../rtl/v1/abi2/abi2_postop_lane.sv)、[abi2_output_math.sv](../../rtl/v1/abi2/abi2_output_math.sv) | affine、SSN、common-shift RESADD、RNE、ReLU、SiLU LUT、饱和 |
| 写回提交 | [abi2_spad_commit.sv](../../rtl/v1/abi2/abi2_spad_commit.sv) | 四lane原子提交、identity/count/last一致性 |
| 独立COPY | [abi2_copy_engine.sv](../../rtl/v1/abi2/abi2_copy_engine.sv) | A8原样复制、tail和重叠snapshot/memmove语义；当前69指令不使用 |
| 常量存储 | [abi2_model_mem.sv](../../rtl/v1/abi2/abi2_model_mem.sv) | Weight/Parameter/LUT同步读取、装载锁、held response |
| 整窗数据存储 | [activation_spad_a8.sv](../../rtl/v1/abi2/activation_spad_a8.sv) | ACT A/B与F1 P0/P1、C4 bank、packed A8和逻辑role |
| 流式控制 | [kws_stream_ctrl.sv](../../rtl/v1/stream/kws_stream_ctrl.sv) | 单session/帧/节点在途、ring位置、lag、结果身份及恢复 |
| 流式数据存储 | [kws_stream_state_store.sv](../../rtl/v1/stream/kws_stream_state_store.sv) | 四bank A8状态RAM、同步读、写优先和原子越界拒绝 |
| 流式调度生成 | [compile_kws_stream_schedule.py](../../tools/compile_kws_stream_schedule.py)、[kws_stream_schedule.svh](../../generated/stream/kws_stream_schedule.svh) | companion schedule、ring分配和固定ROM；生成物不是新模型ABI |
| 连续前端 | [kws_fe_continuous_top.sv](../../rtl/v1/frontend/kws_fe_continuous_top.sv)、[PCM ring](../../rtl/v1/frontend/kws_fe_continuous_pcm_ring.sv)、[frame window](../../rtl/v1/frontend/kws_fe_continuous_frame_win.sv) | 连续采样、成帧、共享scratch/乘法器、原整数FE运算和完整特征包 |

编译文件顺序分别由 [ABI2 core filelist](../../rtl/v1/abi2/files.f)、[AXI filelist](../../rtl/v1/abi2_axi/files.f)、[stream filelist](../../rtl/v1/stream/files.f)、[PCM filelist](../../rtl/v1/stream/pcm_files.f)约束。PCM filelist包含两种路径的公共模块，但实际资源由顶层实例化和综合裁剪决定，不能按filelist中出现的RAM简单相加。

## 4. 69条生产指令与计算边界

生产网络由81个canonical图节点融合为69条descriptor；BN、SSN和激活相关处理并非都各自成为一条独立硬件指令。当前整窗程序应退休69条指令，其中19 CIM、50 NFU、44 barrier、20 role swap，仅index68带LAST，最后logical source位于physical A。

| opcode | 数量 | engine | descriptor index |
|---|---:|---|---|
| CONV2D | 1 | CIM | 0 |
| PWCONV | 17 | CIM | 1,5,10,12,16,21,23,27,32,37,42,44,48,53,58,63,66 |
| FC | 1 | CIM | 68 |
| DWCONV | 25 | NFU | 2,4,7,9,13,15,18,20,24,26,29,31,34,36,39,41,45,47,50,52,55,57,60,62,65 |
| AVGPOOL_H | 12 | NFU | 3,8,14,19,25,30,35,40,46,51,56,61 |
| RESADD | 12 | NFU | 6,11,17,22,28,33,38,43,49,54,59,64 |
| GAP_W | 1 | NFU | 67 |

流式执行复用同一69节点拓扑，但每次执行的是一列；节点尚未获得未来上下文时跳过，GAP/FC还有预热条件。因此不能把“每帧始终退休69条”当作启动期断言。整窗的44 barrier、20 swap统计也不能原样当作流式每帧要求；流式使用统一state store和生成的时间地址。

### 4.1 CIM

Macro边界为N64/M8/R18/ACC24：512-bit `macro_xin_o`承载64个A8，192-bit `macro_acc_out_i`承载8个ACC24结果；编程接口有128-bit数据和16-bit byte enable。dense engine将结果符号扩展为公共ACC32 packet交给post-op。

当前一次命令只支持一个K64 tile，`K = kernel_h × kernel_w × cin`，K>64会被拒绝。冻结模型dense层K≤32，header K=25。支持多个M8输出通道组，不支持借助多个K tile做通用partial-sum累加，也不能把M8分组误解成八颗Macro。当前没有稀疏跳算或数字dense替代路径。

流式资源优化将权重访问改为固定OC/parity banks及寄存地址流水，但真实计算仍由外部Macro完成。Macro编程、compute、返回和backpressure有明确owner；软取消必须排空已接受请求。实际物理宏延迟、复用能力和能耗仍需交付后验证。

### 4.2 NFU与后处理

NFU执行DW tap/reduction、pool和residual读取，形成四lane ACC32。当前实现包括同步权重行缓存、分阶段AGU、SSN索引和独立accumulator commit边界；不能用“有四lane”推断每拍完成四个输出或每拍完成整个DW kernel。

RESADD保留各支路A8及scale信息到shared post-op，进行一次共同移位后的求和和RNE。SSN是DW后处理参数路径，并非运行时计算训练batch统计。普通BN已折入部署参数；ABI2的`fuse_bn`必须为0，不存在任意独立BN指令。

engine发完最后一个packet不等于descriptor已经退休。execute fabric必须确认最后packet写入成功、累计有效lane数量正确、job/op/descriptor身份一致、子模块quiescent，才向sequencer/controller返回一次成功retire。优化时不得将这一边界提前到乘法完成。

## 5. 存储布局与资源口径

### 5.1 常量与descriptor

| 存储 | 容量/映射 | 当前使用 |
|---|---|---|
| Weight | 4×512×32-bit，共8,192 B | 逻辑权重6,864 B；unused tail填零 |
| Parameter | 4×512×128-bit，共32,768 B，2,048 records | 1,700 records，共27,200 B |
| LUT | 3,072 B | 12×256 B SiLU表 |
| Descriptor | 每条128-bit；最多96条；双bank staging/active | 69条有效payload，共1,104 B |

逻辑weight byte地址a映射为`row=a>>4, bank=(a>>2)&3, byte=a&3`。dense权重布局为`[oc][tap_h][tap_w][ic]`，base按16 B对齐；DW布局为`[tap_h][tap_w][channel]`，base按4 B对齐。

parameter全局record i映射为`bank=i%4, row=i/4`。OP_HEADER放在`i%4=3`，使紧随的body从bank0开始。SSN严格5组，group-major `[g][c]`排列；AFFINE_OC、SSN_CG、SCALE和LUT_META由typed-record检查器验证。

上述存储内容不通过复位清零，也没有production RTL的`$readmemh`初始化。host/loader负责真实装载，TB中的文件读取仅是仿真资产入口。各类model read通道保持独立的响应owner和held payload；model装载在START接受同拍及整个busy期间锁定。

### 5.2 整窗SPAD

ACT A和ACT B各有4 bank，每bank8,192个A8 entry，因此每个ACT buffer32,768 B；F1 P0和P1各有4 bank，每bank512个A8 entry，因此每个F1 buffer2,048 B。四个buffer合计逻辑容量69,632 B，不含model memory。

activation地址单位是“每bank A8 entry”，不是32-bit word：

```text
entry = base + (w*H+h)*ceil(C/4) + floor(c/4)
bank  = c mod 4
physical_word_row = entry >> 2
byte_select       = entry & 3
```

logical SRC/DST由采样后的A/B role决定，F1 selector固定。读写带lane mask；任意active lane越界则整笔写拒绝，不允许只写合法lane造成半tensor更新。

### 5.3 流式state store

流式顶层使用独立四bank A8 state store，所有tensor在统一ACT_SRC地址空间。生成调度为70个tensor分配ring；每个ring的depth包含最新列。当前每bank实际实例化4,895 entries，总19,580 B，低于ABI地址上限每bank8,192。

```text
bank  = c % 4
entry = tensor_base
      + (logical_frame % depth) * frame_entries_per_bank
      + h * ceil(C/4) + floor(c/4)
```

controller实现通过已生成stride/span和环指针前进/回绕来得到等价地址，不要求运行时合成通用取模。每个bank每拍一个同步访问，写优先；有未消费读响应时不接受新读。写错误原子拒绝，RAM内容无复位，控制状态决定其是否属于本session。

当前调度的容量分解：

| 口径 | 字节数 | 解释 |
|---|---:|---|
| 卷积历史line | 2,480 | 历史时间列 |
| 分支对齐delay | 9,040 | 非因果分支等待与残差对齐 |
| 滑动窗口历史window | 3,232 | 101×32个历史投影值 |
| 纯历史合计 | 14,752 | 上三项相加 |
| 各tensor最新列逻辑数据 | 4,228 | 含当前列与中间列 |
| C4分配补齐差额 | 600 | `19,580−14,752−4,228` |
| 实例化state RAM | 19,580 | 四bank实际地址容量 |
| GAP持久和 | 128 | 32个INT32，不计入A8 state RAM |

NFU还存在工作累加和、packet等内部寄存器；128 B不能解释为NFU全部寄存器容量。算法实验的2,616 B或其他“state”数值若排除了滑动GAP、临时列、对齐或采用不同终止语义，不能直接替换此表。以上也不等同于FPGA BRAM tile或ASIC SRAM宏面积。

## 6. 冻结整数数值ABI

权威定义见[ABI2说明](../../spec/abi2/README.md)和[schema](../../spec/abi2/kws_npu_abi2.json)。当前数值profile为`W8A8_SYM_RNE`，code2：A8为signed `[-128,127]`，W8为`[-127,127]`，W8=-128被镜像工具拒绝。公共accumulator为INT32，post multiplier为INT32，numerator为INT64，shift0..63。Macro局部输出ACC24与公共ACC32不可混为同一接口。

| 路径 | 当前数学顺序 |
|---|---|
| 普通CONV/PW/DW/FC | `acc=bias+Σ(A8×W8)`；乘非负M；一次signed RNE；可选ReLU；sat8 |
| SSN | MAC不先加bias；编译期折成`offset_prime=offset+bias×M`；按`min(floor(h×5/hout),4)`选组；`acc×signed_M+offset_prime`；一次RNE；可选ReLU；sat8 |
| RESADD | Scommon=max(Si)；`Σ(ai×Mi << (Scommon−Si))`；总和只RNE一次；可选ReLU；sat8 |
| AVGPOOL_H/GAP_W | 先求和，SCALE已包含完整`Sin/(divisor×Sout)`；divisor仅审计，运行时不再除一次 |
| SiLU | 普通requant后先sat8为pre_lut；地址`pre_lut+128`；256项signed A8查表值直接作为输出，不做第二次requant |
| COPY | bit-exact A8，不带算术fuse flag |

RNE为round-to-nearest ties-to-even，必须处理负数half/tie；不能用统一加偏置后右移替代。INT32/INT64溢出必须拒绝，不能默许wrap。bias折叠、RESADD对齐和加法重排不得改变舍入/饱和发生位置。

BN/SSN、ReLU/SiLU、pool、残差加法的融合顺序直接影响位精确输出。新算法包的软件整数参考使用INT32/Q20 logits、对称裁剪`[-127,127]`、高分辨率Q20 SiLU LUT与浮点LogMel，明确不是当前ABI2镜像。后续应以本节为目标重导出和校准，或在确需改变时单独版本化数值profile；不能根据同为“INT8”就认定兼容，也不应将软件Q20临时tensor全部扩大成硬件常驻存储。

## 7. 整窗任务与AXI兼容

整窗路径顺序是：装载model和inactive descriptor → COMMIT原子发布 → START锁存active bank/generation/模型metadata/job ID → 全程序preflight → 4,040 B输入 → 69条指令 → 12-logit输出 → held completion与IRQ。

输入是W101×H40×C1，WHC顺序，505个完整64-bit beat。输出始终两个完整64-bit beat：byte0..11为signed A8 logits，byte12..15为零，第二拍LAST。输出不是概率或最终唤醒事件；阈值、平滑、去抖及误唤醒控制不在该硬件接口中。

AXI wrapper的固定profile如下：

- AXI-Lite为32-bit、12-bit byte地址；AW/W独立接受，4 B对齐、WSTRB有效，错误或状态相关拒绝返回SLVERR。
- tensor AXI为64-bit地址和数据，ID固定0，8 B beat、INCR、最多16 beats/burst，跨4 KiB拆分、最多一个outstanding。
- 输入/输出base非零且8 B对齐；`base+length`的末尾后一地址也必须能用64-bit表示。
- model loader portal位于`0x800..0x850`，是provisional bring-up接口；descriptor staging为`0x100..0x6ff`，program控制为`0x700..0x724`。
- 成功DONE/IRQ必须汇合core completion与最终DMA写B响应；不能先报成功再等待写落地。STATUS_CLEAR与IRQ W1C独立。

整窗soft abort停止新工作并排空已接受事务。已经接受AW的写burst用必要的zero-strobe filler完成协议后消费B；已发布输出帧不能只发送一半。D06保留too-late ABORT拒绝：core结果或DMA结果已valid时，不能仅凭BUSY认为仍可取消。

missing-RLAST或wrong-BID有专门ownership隔离；未收到能终止原事务的正确响应时不能以soft abort假装释放总线。共同reset/flush是另一路恢复方式。规则细节以[接口契约v1.6](../../spec/abi2/abi2_interface_contract_spec.md)为准。当前无硬件watchdog、镜像SHA计算或secure boot；loader提交的metadata不构成内容认证。

## 8. 流式执行、时间坐标与session恢复

### 8.1 固定调度与内部context

流式只允许一个session、一帧和一个节点在途；输入帧完整接收后才开始节点执行。权重/参数/LUT通过loader装载，descriptor与companion schedule编译在[生成SV](../../generated/stream/kws_stream_schedule.svh)中，并非由stream端口动态加载。

`abi2_stream_context_t`是内部sideband，不修改ABI2序列化image：包括enable、32-bit generation、最多5个time_base/time_zero、最多3个branch_base、GAP new/old base与old_zero。controller先解析逻辑帧和ring回绕，engine在此基础上增加frequency/channel偏移。

输入已处理帧n时，节点逻辑输出为`q=n−lag`。q<0不执行；访问session开始前的历史允许按time_zero供零，缺少真实未来数据绝不能当零继续执行。不同RESADD支路必须对应同一个q。

START时内部generation递增；NFU持久GAP与generation绑定。外部session ID可重复，不能把其重复等同于复用旧状态。RAM不全阵列清零，旧内容的读取权限由新session调度、time_zero和GAP validity控制。

### 8.2 controller状态与提交

```mermaid
flowchart LR
    IDLE --> PF[预检]
    PF --> RX[完整五拍收帧]
    RX --> IW[输入写入与ACK]
    IW --> NP[节点准备]
    NP --> NC[命令接受]
    NC --> NW[等待retire]
    NW --> NP
    NW --> OR[读取并输出两拍结果]
    OR --> FC[帧提交]
    NP --> FC
    FC --> RX
    RX --> DONE
    NP --> CANCEL[取消并drain]
    CANCEL --> DONE
    DONE --> IDLE
```

实际FSM状态为`IDLE/PREFLIGHT_START/PREFLIGHT_WAIT/FRAME_WAIT/FRAME_RX/INPUT_WRITE/INPUT_ACK/NODE_PREP/NODE_CMD/NODE_WAIT/RESULT_READ/RESULT_WAIT/RESULT_LOW/RESULT_HIGH/FRAME_COMMIT/CANCEL_PULSE/DRAIN/DONE`。图合并了握手等待状态，不能据此省略真实ACK/retire。

NODE_PREP生成修改后的单列runtime descriptor和context；NODE_CMD只有execute fabric ready时接令。NODE_WAIT核对retire的身份、成功与输出数量后才推进该tensor指针。完整结果两拍均发送后才计入decision并完成该帧提交；无结果的预热帧也有明确FRAME_COMMIT。

### 8.3 特征包和结果包

每帧五个64-bit beat，共40个A8；frame ID从0连续递增，五拍身份相同，只有第5拍LAST。byte lane b对应mel band `8×beat+b`。帧数据为零是合法音频值，不是缺帧或静音跳算标志。

每个判决两个64-bit beat，class0..7在首拍，class8..11和四个零padding在次拍。两拍及停顿期间`session_id_o/output_window_end_o/output_startup_context_o`稳定。held DONE也算busy，必须由done_ready确认后才可再次START或装载模型。

### 8.4 GAP、前瞻和启动

GAP保持32个INT32和：`S += sext(new_A8)−sext(old_A8)`，每个有效投影帧更新；原SCALE已包含1/101，不能在更新或输出阶段再除101。源ring为102槽，以允许先写new再读离窗old。

当前`decision_period=1, phase=0`，每个新完整窗口输出一次；软件oracle支持的判决降频不是本版RTL功能。

| 边界 | 当前含义 |
|---|---|
| 窗口长度 | 101个特征帧 |
| 网络前瞻 | 58 hops，即580 ms |
| n=158 | 第一次判决；窗口`[0,100]` |
| n=158..215 | startup_context=1，依赖启动前的层级零上下文 |
| n≥216 | startup_context=0 |
| 任意有效判决 | window_end=n−58，窗口`[n−158,n−58]` |
| PCM首判决最少样本 | 25,504，约1.594 s；另有计算与外部握手时间 |

### 8.5 STOP、ABORT、flush和错误

STOP为DROP_TAIL：只产生已有真实未来上下文支持的结果，不向PCM、特征或各层尾端补零。直接特征入口应在完整第5拍接受后STOP；半包STOP是framing错误。PCM封装可在任意采样边界STOP，STOP该拍不再收新PCM，FE先输出能由已接收样本组成的完整帧，再STOP NPU。

ABORT/error取消未发布工作并使整个session状态失效，等待已经接受的模型、存储或Macro事务排空，不承诺回滚已写RAM。已经显示valid的logits两拍必须继续消费到LAST；PCM封装也会消费并丢弃已发布FE包的余拍以解除前端owner。重新START必须从frame0预热。

hard `flush_i`立即取消session及held packet，不产生旧session DONE；必须覆盖同一取消域的FE、NPU、存储响应、外部Macro responder和输出接收端。顶层并不会替物理Macro自动生成reset；只清controller而允许旧响应返回是错误集成。

状态码包括0x00 STOP成功、0x01模型未就绪/身份不符、0x02 ABORT、0x03预检拒绝、0x04 framing、0x05 state访问、0x06 descriptor decode、0x07执行/retire、0x08帧计数上限；0x40..0x43由PCM封装报告FE及跨模块身份问题。

同拍ABORT与错误的优先级按当前RTL所在状态判断，不能承诺统一“错误总是优先”。在`kws_stream_ctrl`的PREFLIGHT_WAIT、NODE_PREP、NODE_WAIT中先检查ABORT，再检查预检/decode/retire错误；INPUT_ACK和RESULT_WAIT在收到响应后先检查I/O错误，再检查ABORT。FRAME_COMMIT先检查帧号上限，正常完整帧仍先计入提交，再处理ABORT。PCM封装另外汇合子模块结果：已经观察到的非ABORT错误可覆盖封装的ABORT状态，并保留此前真实错误，但不能恢复子controller在同拍竞态中未选择的错误。复现和后续迁移应以[controller状态代码](../../rtl/v1/stream/kws_stream_ctrl.sv)及[PCM封装仲裁](../../rtl/v1/stream/kws_pcm_stream_top.sv)为准；[stream契约](../../spec/abi2/kws_stream_execution_plan.md)提供状态码和一般使用说明。

## 9. 连续PCM前端及其非零成帧延迟

当前连续FE复用冻结整数运算，未用算法包的浮点LogMel替代：

| 阶段 | 固定实现 |
|---|---|
| 采样 | 16 kHz signed PCM16，同clock valid/ready |
| 成帧 | hop160；480-point Hamming，尾补32零进入FFT512 |
| window | symmetric Hamming480 Q15；PCM乘窗后signed RNE/sat16 |
| FFT | radix-2 DIT 9级，每级256蝶形，Q15 twiddle；自然序结果，取257 bins |
| power | re²+im²，INT64/Q30；不除512、不额外乘2 |
| Mel | 40 bands，HTK、norm=None、Q15固定系数；493个非零项，INT64累加 |
| log/输出 | 冻结leading-one和LUT规则；A8输出M=1233805362、shift47、zero point0 |

无AGC、pre-emphasis、重采样、DCT/MFCC或额外归一化。模型迁移若改变前端，不能仅保留40×101形状而省略数值重新认证。

连续帧f读取`160f−256 .. 160f+223`，负位置在sample0左侧reflect且不重复端点，正位置必须是真实已接收样本。frame0需257样本；f≥1需至少`160f+224`个样本。16,000样本STOP时产生99帧；旧整段前端会反射右端，因此产生101帧，两者终止契约不同。全因果卷积不会自动消除前端约224个样本的正向成帧需求。

前端存储包括1,024-sample PCM ring及共享512×64-bit scratch；FFT/power/Mel按生命周期原地复用。乘法服务被多个算术阶段共享，不应为每个算子独立计入一整套永久scratch。FRAME读完所需PCM并完成相应scratch写回后才释放PCM所有权。

PCM封装先START NPU，待预检通过并可收特征，再START FE，最后允许PCM ingress。FE可在NPU计算上一帧时生成下一帧，完整特征包交接可能被NPU回压。不可停采的真实麦克风需要外围FIFO与容量/丢样处理；当前1024 ring并不保证任意无限输出背压下无丢样。

权威引用：[连续FE契约](../../spec/frontend/kws_fe_continuous_contract.md)、[冻结FE算术](../../spec/frontend/kws_fe_contract_v0_1.md)。

## 10. 模型、调度及生成物身份

下列值来自当前生产资产与生成物；2026-10-20读取文件复核了image、manifest、schema和SV include的SHA256，与既有stream验收记录一致。模型ID为`0x4b575369`，program ID为`0x4b571069`。

| 对象 | SHA256 |
|---|---|
| `build/w8a8_program/model_image.bin`，448,732 B | `0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f` |
| image `manifest.json` | `70bc8105849feec8d37a8095ea33039d92dae5ef0717287762e2c56a5c0a9cab` |
| ABI schema原始文件 | `a64e464e8a0a72b4a89eba0b7e6974821ebcdf8c9d297d6efaefbfa8cd582075` |
| canonical tensor bundle | `196c0577b0aecaf5943b672b24e0b450bc4fe9ad78aaa70001b0bb7fe51b9f07` |
| canonical manifest | `f4893bbff1696393b384129598173977eb948e0f56b8d2ebd513314c61e1f282` |
| lowering IR canonical序列化身份 | `a092feb33386073bd3d5edb375f9bfb4475bcbd28b7aaeeec0e4dc0cc48e6ab0` |
| companion schedule语义SHA | `09f5eed7dde67f8b2f9fb594d2fd7491662a4d7d908578745d44ea58b005ca27` |
| `generated/stream/kws_stream_schedule.svh`原始文件 | `f4959a58f4a3ba5fd8eecf714dbdd06c20191834133ec62a99146542414cdcc3` |
| sample0 fixture manifest | `098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22` |

canonical/semantic SHA与文件原始字节SHA不是一律相同的口径。恢复时应调用相应工具的认证流程，而非任意JSON重新缩进后认为仍有相同身份。

stream START的`model_image_sha256_i`是host对已装载模型的声明。RTL与冻结常量比较，并执行程序/参数合法性预检，但不会对RAM内容计算SHA；“正确SHA配错误weight内容”不能被该比较发现。loader的真实内容一致性由host及软件镜像认证负责。

## 11. 已有验证与性能证据

### 11.1 数值和协议范围

验收细节、报告路径及源快照边界见[持续流实施记录](../../spec/abi2/kws_stream_execution_plan.md)。下表是已有记录，不把生成fixture或host测试当成新RTL PASS：

| 验证 | 记录的完成范围 |
|---|---|
| 整窗sample0 full69 | 69指令，418,588个descriptor边界A8值逐元素检查；dense路径确实触发Macro |
| P0软件参考 | 34 tests、无skip；连续图参考与packed-image参考一致 |
| P1 engine | NFU 228/CIM 5 cases，GAP220帧、K63、多OC组、非对齐权重及背压 |
| P2特征流 | 同次仿真360+173+8帧，217判决；2,094,284 A8、13,344 GAP INT32比较 |
| P3恢复 | 18状态分别ABORT/flush；16负例、2 STOP/drain；89 sessions |
| P4 PCM ring | 4,766检查，回绕、满环、并发收样/释放和非法释放 |
| P4连续FE | 主session22,000 PCM/137帧；含恢复17 terminal jobs、820 beats，pending=0 |
| PCM MODE0 | 32,000 PCM→199帧→41判决；760,276节点A8、4,512 GAP32；另有恢复场景 |
| PCM MODE2 | 首次logits已发布后两拍各自停顿再ABORT，保持完整结果包 |
| PCM MODE3 | 实际40 ns仿真时钟、16 kHz定时供样；7,960 feature A8、760,276 node A8、4,512 GAP32、492 logit A8一致 |
| checker负例 | 翻转expected bit，分别命中COLUMN mismatch和CONTINUOUS_FE_CHECKER_FAIL |
| 受影响整窗回归 | model memory、runtime、NFU、CIM、post-op、fabric、full69七项通过 |

另有2026-09-22 AXI/UVM固定100音频任务：100/100任务、1,200 logits bytes与400 padding bytes正确，模型分类97/100；50个两任务批次，不是同次连续100-job。2026-10-13的129/129接口/任务/恢复义务、138/138真实KWS指令接受/退休bins是特定功能覆盖投影，不代表所有算子数值corner或全芯片代码覆盖。相关入口见[验证进展索引](../abi2_current_progress.md)及[执行覆盖说明](../verification/abi2_kws_execution_coverage.md)。

### 11.2 实时周期和启动

25 MHz下每10 ms hop预算250,000 cycles。MODE3记录NPU最大帧处理50,854 cycles，样本deadline miss=0，最大接收等待1 cycle；预检后的arming为3,381 cycles。该最大值包含测试中实际遇到的停顿，是观察值，不是任意外设条件下WCET。

测试使用pin-level行为Macro：program ready恒1，done按功能模型时序返回；compute ready有周期性停顿，结果按固定模型延迟返回；输出也有有界背压。真实Macro若更慢或停顿更大，要重新验证预算。

网络58-hop前瞻、101帧观察窗、FE成帧、预检arming和计算周期应分开报告。现有流式已消除逐次整窗重算；后续因果化不能再次将整窗转流式的全部算量收益记给模型因果化。

### 11.3 FPGA OOC资源及尚未收敛的时序

以下为Vivado2021.1、xc7a100tcsg324-1、综合后OOC数据，不含外部物理CIM面积，未布局布线：

| 对象 | period | Slice LUT | FF | BRAM36等效tile | DSP | setup WNS |
|---|---:|---:|---:|---:|---:|---:|
| 初版流式NPU原型 | 10 ns | 116,685 | 81,077 | 19 | 103 | −17.609 ns |
| 当前优化流式NPU | 10 ns | 20,507 | 11,960 | 27 | 91 | −11.843 ns |
| 当前连续FE | 10 ns | 4,141 | 4,329 | 5.5 | 4 | +0.929 ns |
| 当前PCM→NPU | 40 ns | 25,065 | 16,630 | 32.5 | 95 | +18.157 ns |

首行不是旧整窗NPU基线。优化NPU LUT减少约82.4%来自权重RAM映射、缓存布局和地址流水等实现变更，不能解释成因果化收益或ASIC面积下降比例。100 MHz尚未收敛，关键路径为controller节点ROM→descriptor合法性/地址解码→command寄存器使能，数据路径21.357 ns；计算MAC数减少不一定解决该路径。

40 ns下内部寄存器间hold最差+0.090 ns，但临时I/O budget下整体hold仍−0.389 ns，需真实I/O约束与实现解决。没有通过false-path/multicycle掩盖该功能路径。尚缺目标ASIC SRAM绑定、Macro网表/liberty/LEF、DFT/MBIST、CDC/RDC、门级SDF、post-route STA与功耗签核。

## 12. 复现入口、资产与后续迁移约束

### 12.1 复现命令

在仓库根执行，Python参考路径需NumPy；真实RTL测试需要可用Vivado/XSim2021.1。工具位置可用runner的`--xsim-bin`覆盖，不能把某开发机的安装路径当作模型身份。

```text
python tools/abi2/gen_abi2.py --check
python scripts/check_abi2_rtl_policy.py
python scripts/run_kws_stream_validation.py --skip-fixtures --negative
python scripts/run_abi2_rtl_regression.py --test abi2_kws_full69_e2e_tb --keep
```

完整重建stream派生fixture后验证：

```text
python scripts/run_kws_stream_validation.py --negative
```

单独复现固定供样与OOC测量：

```text
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/pcm_files.f --top kws_pcm_stream_tb --plusarg MODE=3
python scripts/run_kws_stream_sta.py --targets npu frontend
python scripts/run_kws_stream_sta.py --top kws_pcm_stream_top --filelist tb/v1/stream/pcm_files.f --period-ns 40
```

上述命令是复现入口，不是本文编写时重新执行的日志。`--smoke`只覆盖短会话，不能代替完整判决与恢复验收；仅生成fixture、工具返回0、零比较数或无正确预期fatal的负测，都不能充当数值签核。

### 12.2 非代码资产清单

下表保留2026-10-20实测的紧凑输入集合，便于理解复现依赖与体积；本次实际冻结范围大于此表，详见后面的“本次实际冻结”。表中代码式路径是恢复位置，不要求Git直接追踪全部历史`build/`。

| 恢复位置 | 建议保存内容 | 字节数 |
|---|---|---:|
| `build/w8a8_program/` | model_image.bin + manifest.json | 451,378 |
| `build/w8a8_lowering_ir.json` | 认证lowering IR | 583,077 |
| `build/w8a8_rtl_fixture_s0/` | 完整17文件，含manifest/hash、model banks、input及full69/pre-LUT golden | 1,460,695 |
| `build/kws_stream_v1/`顶层 | schedule JSON/hash、ROM、ring_layout.csv、compile_report | 266,563 |
| `build/kws_stream_v1/model/` | 认证model banks和manifest | 100,326 |
| `build/kws_stream_v1/fixture/` | 特征流session0/1与逐列/gap golden | 14,429,428 |
| `build/kws_stream_v1/pcm_fixture/` | PCM、FE、NPU逐列/判决oracle | 5,439,111 |
| `build/kws-continuous-fe-fixture-20261015/` | 连续FE的5个fixture文件 | 168,073 |
| `kws-stream-eval-20261013/bundle/bcresnet_w8a8_v1/`顶层 | 416 tensor bin与manifest/hash/summary，419文件 | 199,414 |
| `kws-stream-eval-20261013/bundle/frontend_alternate/frontend/` | 14文件FE系数与manifest | 52,481 |

这组紧凑资产合计23,150,546 B，不含日志、波形和EDA中间产物，覆盖现有fixture定向复验所需的主要数据输入，但不是默认P0参考重建的自足集合。[kws_stream_fixture.py](../../tools/kws_stream_fixture.py)的`golden_features()`会直接装载canonical bundle的`golden/`，并调用`kws-stream-eval-20261013/src/`独立参考；它们未计入此紧凑表，已在下面的实际冻结范围中保存。重建时必须同时恢复这些Git文件。

`build/kws_stream_v1/test_runs/`约7.86 MB为派生运行产物，`tb_init.tmp`为临时文件，不是最小恢复输入。完整旧 `w8a8_program/`另有program/verification/signoff报告，可作为小型证据补存；大体积xsim目录、checkpoint、波形不应与模型输入混在一起。

**本次实际冻结**

本基线使用[assets.zip](../../releases/kws-noncausal-baseline-20261020/assets.zip)和[逐文件manifest](../../releases/kws-noncausal-baseline-20261020/assets_manifest.json)保存被忽略的`build/`资产，共1,216个文件，原始68,907,485 B，压缩8,713,724 B。范围包括上表中的`build/`输入，以及所选既有验收报告、工具日志和运行时冻结源码，便于恢复后同时核对输入与历史证据；这是保存既有运行材料，不是重新运行仿真。

此外，完整[canonical bundle](../../kws-stream-eval-20261013/bundle/bcresnet_w8a8_v1/)及其golden、[FE系数](../../kws-stream-eval-20261013/bundle/frontend_alternate/frontend/)、[独立参考源码](../../kws-stream-eval-20261013/src/)直接作为Git文件纳入基线。已保存的golden可用于重新导出sample0，不再依赖未归档的golden副本；扩展真实音频测试或重新训练仍需对应原WAV、数据划分及checkpoint。

归档工具为[kws_revision_archive.py](../../tools/kws_revision_archive.py)。在仓库根执行：

```text
python tools/kws_revision_archive.py verify --archive-dir releases/kws-noncausal-baseline-20261020
python tools/kws_revision_archive.py restore --archive-dir releases/kws-noncausal-baseline-20261020
python tools/kws_revision_archive.py verify --archive-dir releases/kws-noncausal-baseline-20261020 --check-worktree
```

`verify`验证压缩包与每个文件的大小/SHA256；`restore`先完成全部验证和冲突检查，只创建缺失文件，保留内容相同的文件，遇到已有不同内容则拒绝且不覆盖。默认恢复到当前脚本所在仓库，也可通过`--root`指定恢复根目录。切换标签、恢复顺序与冲突处理统一参见[版本管理说明](../versioning/README.md)。

### 12.3 因果迁移时必须保持的对照

本基线已具备持续流状态复用、滑动GAP、session恢复和模型身份约束。下一轮因果迁移应建立新的模型与调度身份，保留此标签，至少完成以下具体工作：

1. 固定目标网络、前端、滑动窗口/判决时刻、START/STOP语义和整数ABI；明确低延迟目标是否包含前端成帧和观察窗。
2. 修改导出/编译器以支持left-only时间padding，重新计算lag、tap ages、残差对齐及ring分配；当前硬编码lag58/69拓扑检查不能通过改权重绕过。
3. 在相同产品语义下分别报告历史状态、滑动GAP、当前/中间列、C4补齐、临时寄存器与物理RAM容量。
4. 保持dense→CIM和DW/pool/residual→NFU职责，先验证原数值ABI能否承载精度；不要未经证据照搬软件Q20中间格式。
5. 使用独立图参考、packed-image参考和真实RTL逐列/逐边界比较，覆盖ring回绕、未来扰动、残差分支、负数RNE、GAP new-old、输出背压及重复session ID。
6. 分别验证旧整窗兼容和新流式行为；重新测量Macro program/compute、访问次数、周期、资源与时序，不把理论MAC减少直接称为实测加速或能耗下降。

本文件冻结的是迁移前的功能、数据与协议边界；全因果算法结论不能反向改写本基线的历史验收范围。
