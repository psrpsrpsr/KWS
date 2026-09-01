# KWS-NPU v1 完整设计任务计划

更新时间：2026-08-28
当前基线：生产 `W101×H40×C1` WHC input loader、NFU/CIM 双路径 Header O-01 one-op、Header→Transition block0 W101 七算子链、Normal BCResBlock 五算子、缩宽 Transition T-05 六算子与运行中 staging/空闲双 bank program swap 均已通过公共 AXI-Lite 顶层 E2E；RTL 参数主导的 FPGA/ASIC profile 已完成，KWS-NPU v1.1 基础回归 38/38 self-checking tests PASS。

状态标记：`[x]` 已完成；`[>]` 下一阶段；`[ ]` 未开始；`[!]` 需要先审查/决策。

# 1. 完成边界

本计划把“完整”分成三个层次，避免把一次仿真通过误称为产品完成。

| 层次 | 可以宣称的结果 | 必须达到的最低条件 |
|---|---|---|
| L1 功能闭环 | RTL 可以正确执行固定 BCResNet-1 KWS | Transition 六算子、全部算子顶层路径、69 条 descriptor、20+ 向量逐 bit 正确 |
| L2 NPU Core 前端签收 | NPU 核达到可交给 ASIC 后端的 RTL/IP 条件 | 随机/错误/SVA/formal/coverage、性能门限、ASIC 综合、DFT/MBIST 规划和多角 STA 全部通过 |
| L3 ASIC 流片签收 | 真实 Macro、SRAM 和物理实现满足 tapeout 条件 | PDK/工艺角、SRAM compiler、scan/MBIST、P&R、CTS、IR/EM、SI、DRC/LVS 和 GDS release 全部签收 |

最终目标是可流片的 NPU ASIC。FPGA 只可作为可选的早期原型平台，不是最终资源、时序或完成标准。CPU、SoC interconnect、音频前处理和操作系统不属于当前 NPU Core RTL 的 L1/L2 范围；但 ASIC 必须冻结 AXI/IRQ、时钟复位、电源和测试接口的集成合同。

# 2. 当前基线

| ID | 状态 | 已完成内容 | 当前证据 |
|---|---|---|---|
| BASE-01 | [x] | AXI-Lite CSR、START 快照、DONE/ERROR/IRQ | CSR unit 和顶层 E2E |
| BASE-02 | [x] | AXI4 输入/输出 DMA、4 KiB 拆分、abort drain | 完整 4,040-element WHC→SPAD bank/row 映射、同 bank 双元素串行写、stall/commit unit 与 abort/recovery E2E |
| BASE-03 | [x] | Descriptor fetch/decode/dispatch、Barrier、role swap | control unit、Normal E2E |
| BASE-04 | [x] | A/B/P SPAD、Weight/Parameter/LUT SRAM | memory unit、OOC BRAM 检查 |
| BASE-05 | [x] | NFU 功能优先路径：CONV/PW/DW/AVG/GAP/RESADD/FC/COPY | NFU unit、spatial/block tests |
| BASE-06 | [x] | CIM PW/FC/dense CONV2D、spatial K16 gather、behavior/real adapter、precision bridge、ACC40 | CIM unit tests与生产尺寸 Header-CIM E2E；尚未进入完整 block/full model |
| BASE-07 | [x] | Shared post-op、BN/SSN/ReLU/SiLU、原子 commit | post-op unit、Normal E2E |
| BASE-08 | [x] | Normal 五算子 CPU staging/COMMIT/START 顶层闭环 | 5 launch、3 Barrier、1 swap、144 SPAD 元素和 12 DMA 输出匹配 |
| BASE-09 | [x] | Normal fixture 镜像生成器及 byte-for-byte `--check` | descriptor/weight/param/LUT/manifest SHA-256 |
| BASE-10 | [x] | 当前基础回归 | 38/38 self-checking tests PASS；含双 bank BUSY staging/idle COMMIT、NFU/CIM Header O-01、W101 Header→Transition block0 与 Transition T-05 数值 E2E |
| BASE-11 | [x] | 生产输入 tensor 布局 | 默认 `W101×H40×C1` 外部 WHC 顺序映射为 `bank=c mod 4`、`row=(w×H+h)×ceil(C/4)+floor(c/4)`；完整 4,040 元素 unit/top 验证通过 |
| BASE-12 | [x] | Header 与首个生产宽度 block 链 | Header 32,320-element one-op 及 Header→Transition block0 16,160-element 七 descriptor 全 tensor bit-exact；中间 feature map 不 spill |
| BASE-13 | [x] | CIM 5×5 spatial frontend 与 Header gate | tap-major/ic-fast K16、SAME padding 读抑制、stride-H2、K=25 两 tile、8 OC pair、完整 32,320 元素 bit-exact；A8-exact-range fixture 零 saturation |

# 3. 开始 69 条整网前必须审查的 P0 决策

| 决策 ID | 状态 | 问题 | 推荐方案 | 通过后输出 |
|---|---|---|---|---|
| DEC-01 | [!] | 哪个 QAT checkpoint、模型配置和 integer inference 是唯一真源 | 冻结 `.pth`、模型源码、预处理版本、量化 profile 和 SHA-256 | `model_source.lock.json` |
| DEC-02 | [x] | Parameter SRAM 512 records 无法容纳整网 | **已批准**扩为 2048×128-bit records；`param_base` 从 9 bit 扩到 11 bit；四 bank 深度从 128 行扩到 512 行 | ABI minor version、资源评估、迁移测试 |
| DEC-03 | [!] | 哪些 PW/FC 可以走 CIM | 先完成全 NFU bit-exact baseline；只有逐层 A8 scale、saturation 和准确率签核后的层才改为 CIM | engine mapping 表、A8 signoff 表 |
| DEC-04 | [!] | Manifest/RTL/Python 版本如何防止错配 | 增加显式 descriptor ABI version、parameter ABI version、model ID/profile/count 和 artifact hash；不匹配时 fail-fast | versioned manifest/schema |
| DEC-05 | [!] | 数值签收标准 | RTL 对独立 integer reference 必须逐 bit 相等；另行冻结整套验证集的分类准确率门限 | numeric signoff 文档 |
| DEC-06 | [!] | 最终 DV/形式工具 | XSim 保留 smoke；确认 coverage、UVM 和 formal 使用的有许可证工具 | tool qualification 表 |
| DEC-07 | [!] | 真实 `macro_cim` 交付条件 | 冻结 RTL/netlist、时钟、端口、延迟、错误语义和约束文件版本 | Macro delivery checklist |
| DEC-08 | [!] | ASIC 实现目标尚未冻结 | 冻结工艺节点、PDK/library、PVT corners、电压、目标频率、面积/功耗预算、SRAM compiler、CIM hard/soft macro 交付形式 | ASIC implementation target |
| DEC-09 | [!] | ASIC 上电后 Weight/Parameter/LUT 从哪里来 | 推荐模型 SRAM + 外部 image loader + CRC/version 校验；Descriptor 已独立为 CPU 运行时命令，不再纳入静态模型初始化 | model boot architecture |
| DEC-10 | [!] | SRAM 可用端口/宽度与可靠性 | 冻结 1R1W/read-old 语义、可用 depth×width、bank/mux 方案、MBIST、repair、parity/ECC 策略 | SRAM macro contract |
| DEC-11 | [x] | Descriptor（用户所称 description）的来源与生命周期 | **已批准**由 CPU 经配置 slave 写入 Descriptor Buffer；控制器只读取并执行已原子提交的命令；NPU Core 不包含 CPU/SoC | runtime command architecture |
| DEC-12 | [x] | 当前 FPGA 配置总线和地址方案 | 已实现 12-bit/4 KiB AXI-Lite wrapper + 协议无关 cfg core + 直接映射 descriptor window；未来 APB wrapper 可复用 cfg core，但不属于当前 RTL | config interface/CSR map v1.1 |

已在本机确认一个候选 checkpoint 存在：

```text
E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth
size   = 87971 byte
sha256 = 94dd8853ee2777a854955bff11407e1b689513378853e457df0ae6a80f5cbff2
```

它应作为 DEC-01 的候选项提交审查，不能仅因为文件存在就自动认定为生产真源。

## 3.1 容量审查

| 资源 | 工作负载需求 | 当前/批准容量 | 结论/动作 |
|---|---:|---:|---|
| Descriptor | 完整 KWS 为 69 条；也允许 CPU 下发其它合法算子序列 | 96 | 可容纳；改为 CPU 运行时编程、COMMIT 后由 Sequencer 只读执行 |
| Weight | 原始 INT8 权重约 6,804 B，另有对齐 padding | 8,192 B | 预计可容纳；必须用真实 allocator 给出最终 end address |
| Activation A/B | 最大每 bank 8,080 个 A24 | 每 bank 8,192 | 可容纳但仅余 112 行；地址公式必须静态证明 |
| F1 P0/P1 | 最大每 bank `ceil(20/4)×101=505` | 每 bank 512 | 可容纳但仅余 7 行；禁止隐式 padding 越界 |
| Parameter | 12 blocks 的 `ΣCout=184`；仅 SSN 即 `5×184=920` records；按当前规则整网约 1,621 records | 已实现 2,048 records | 4×512×128 bit、11-bit index/9-bit row；仍需真实 69-op allocator 证明最终使用量 |

DEC-02 已按 v1.1 实现：四 bank 保持“一拍四 channel record”接口不变，每 bank 深度为 512 行，总计 2,048 records/32 KiB；`param_base/index[10:0]`、`row[8:0]`，descriptor W3 的 parameter 字段为 `[23:13]`。旧 Normal descriptor 的新增高两位为 0，raw 编码向后兼容；RTL、decoder/router、generator、manifest 和定向边界测试已同步升级。相对旧版增加 192 Kibit 逻辑 SRAM；最终面积、功耗、macro 数量和 MBIST 代价仍必须由目标工艺的 SRAM compiler 报告。运行期逐层从外存重载参数会扩大控制面和死锁面，不建议作为 v1 首选；推荐在 job 开始前一次装载完整约 42.5 KiB 的模型只读区。

## 3.2 ASIC 片上数据存储规划

必须区分三类内容：Weight/BN/SSN/bias/LUT 是可跨 job 复用的模型常量；Descriptor 是 CPU 按任务下发的运行时命令程序；feature map 是每次推理产生的 activation。三者使用不同存储和生命周期。

| 存储 | 逻辑组织 | 逻辑容量 | 生命周期/用途 |
|---|---:|---:|---|
| Activation A | 4 banks × 8192 × 24 bit | 96 KiB | 当前源 tensor/shortcut |
| Activation B | 4 banks × 8192 × 24 bit | 96 KiB | 当前目标 tensor/aux/原位 residual |
| F1 P0/P1 | 2 × 4 banks × 512 × 24 bit | 12 KiB | 只保存 `C×W` 广播分支，不复制完整 H 维 |
| Weight SRAM | 4 banks，总计 8192 byte | 8 KiB | job 间只读；上电加载后向 CIM page loader/NFU 供数 |
| Parameter SRAM v1.1 | 4 banks × 512 × 128 bit | 32 KiB | BN/SSN/bias/requant/CIM pre 参数 |
| Descriptor Store（双 bank） | 2 × 96 × 128 bit | 3 KiB | active 供 Sequencer 读取；CPU 编程 inactive staging；idle 时原子 COMMIT 切换 |
| SiLU LUT | 4 × 256 × 8 bit | 1 KiB | 四 lane 并行查表 |
| 合计 | 不含 tap/PSUM/小 FIFO | 约 248 KiB | 物理容量可能因 SRAM compiler 只支持 32-bit 等宽度而增大 |

Feature map 不按“每层各存一份”的方式累积。输入由 AXI DMA 写入 A；每个算子读逻辑 SRC、写逻辑 DST；Barrier 后仅翻转 A/B role bit，不复制整张 tensor。Normal residual 时 A 保留 shortcut，B 保存 aux 并 read-old 原位写回；Transition 不读 shortcut。最大中间 tensor 是 Header 输出 `16×20×101=32,320` 个 A24，分到四 bank 后每 bank 8,080 行，低于 8,192。Header→Transition block0 W101 E2E 已实证只 DMA 4,040 个原始输入，中间 32,320 元素留在 A/B SPAD；完整 69-op 整网不 spill 仍需 production allocator 与 full-model E2E 最终证明。

ASIC 中不能依赖 `$readmemh` 或 bitstream 初始化。Weight/Parameter/LUT 的上电加载路径仍由 DEC-09 冻结，硬件应在长度、ABI、CRC/hash 检查通过后才置 `MODEL_IMAGE_VALID=1`。Descriptor 不随模型固化：CPU 每次需要新任务时，经配置 slave 写入命令、原子 COMMIT，再发 START；相同已提交程序可用于连续多个 job。若未来模型的 feature map 超过 A/B/P 容量，v1 编译器应拒绝该模型；tiling/spill 是后续架构能力，不能静默覆盖 SRAM。

## 3.3 CPU 可编程 Descriptor Buffer

这里统一把用户所称的 `description` 记为 **Descriptor**。它是 128-bit 的算子/调度命令，不是 feature map，也不是算子参数 SRAM。当前实现把协议相关逻辑留在 AXI-Lite adapter，NPU Core 接收统一的配置请求：

```text
AXI-Lite adapter ─ cfg req/rsp ─ cfg core/router ─┬─ job/status CSR
                                                  └─ Descriptor Store CPU port
                                                               │
                                               Sequencer read port ─ NFU/CIM
```

未来若增加 APB wrapper，可复用同一 cfg core，不改变 Sequencer。Descriptor Store 采用 CPU staging 端口加 Sequencer 同步读端口，避免执行取指和配置写入互相仲裁。当前已实现 active/staging 双 bank；CPU 窗口永远解析到 inactive bank：

1. 每条 descriptor 分四个 32-bit word；硬件对 staging bank 维护每条命令的 16-bit byte-valid，正确支持 AXI `WSTRB`。
2. CPU 即使在 BUSY 时也可 CLEAR/写入 inactive staging bank；当前 active 程序和当前 Job 不受影响。
3. CPU 配置 staging count/program ID/expected model ID/profile 后发 `PROGRAM_COMMIT`。
4. COMMIT 只有在 idle、非 abort/fatal、`count∈[1,96]`、`[0,count-1]` 全部写完整、model ID 匹配且末条 `last=1` 时才成功；同一时钟沿原子切换 active bank/count/generation。失败不得改变旧 active 程序。
5. `START` 仅在 `MODEL_IMAGE_VALID=1` 且 active program valid/compatible 时接受，并原子快照 active bank/count/generation/program ID；后续执行不观察实时 staging metadata。
6. 当前 ABI 不映射 active bank；保留/未映射地址返回 AXI-Lite `SLVERR`。BUSY 时的 COMMIT 也返回错误，不能静默丢弃或在完成同拍自动切换。

已冻结并实现 4 KiB、12-bit byte-addressed 配置 aperture：`0x000～0x068` 为现有 CSR，`0x100～0x6FF` 为 staging 窗口（96×16 B），第 `i` 条 W0/W1/W2/W3 位于 `0x100+i×16+{0,4,8,12}`；`0x700 PROGRAM_CONTROL`（bit0 CLEAR、bit1 COMMIT）、`0x704 STAGING_COUNT`、`0x708 PROGRAM_ID`、`0x70C EXPECT_MODEL`、`0x710 PROGRAM_PROFILE`、`0x714 ACTIVE_INFO`、`0x718 ACTIVE_GEN`、`0x71C ACTIVE_ID`、`0x720 STAGING_STATUS`、`0x724 DESC_ERROR`。其余地址当前返回错误；`0x800～0xDFF` active 只读调试窗口尚未实现，不属于 v1.1 ABI。

生产编译器仍负责生成 69 条 descriptor 的 128-bit raw 值与 manifest，但交付形式改为 CPU 可写的 binary/word stream 或 C array；`$readmemh` 只保留为局部 RTL 单元测试 fixture，不再代表 ASIC 的生产启动流程。

# 4. 总体里程碑

| 里程碑 | 目标 | 主要交付物 | 客观退出条件 | 前置依赖 |
|---|---|---|---|---|
| M0 | 当前稳定基线 | Header O-01、Header→Transition block0 W101、Normal 5-op、Transition T-05 缩宽 6-op、双 bank swap E2E、36-test regression | 已完成 | 无 |
| M1 | 架构/ABI 冻结 | DEC-01～12、参数扩容、可编程 Descriptor、独立 reference 骨架 | 所有 P0 决策有 review 记录；旧 Normal 回归不退化 | M0 |
| M2 | Transition block 闭环 | 四种真实 Transition 配置的 6-op image/E2E | NFU fallback 版全部 bit-exact；正式 Hybrid fixture 至少一个 PW 走 CIM | M1 |
| M3 | 单算子与 CIM 路径闭合 | Header 已闭环；继续完成 Classifier 与 PW/FC CIM 顶层测试 | 每个生产 opcode/engine/fuse profile 至少一个顶层正例 | M1，可与 M2 并行 |
| M4 | 生产模型编译器 | QAT→69 descriptor/weight/param/LUT/manifest | 干净 checkout 重复生成相同 hash；全部容量/ACC40/A8 检查通过 | M1、M2/M3 的 ABI |
| M5 | Full-KWS 数值闭环 | 69-op NFU baseline、69-op Hybrid、golden traces | 20+ feature vectors 的所有 12 logits 逐 bit 相等；逐 descriptor hash/计数匹配 | M2、M3、M4 |
| M6 | 鲁棒性与 DV 签收 | 随机、fault、SVA、formal、coverage、分级回归 | 1,000 seeds；功能/FSM 100%；代码覆盖达标；0 assertion failure | M5 |
| M7 | 性能架构收敛 | cycle profile、16-MAC NFU、流水 post-op 等 | Core≤1.2 Mcycle，Job≤2.5 Mcycle，counter 与 shadow model 一致 | M5；可与 M6 部分并行 |
| M8 | ASIC 前端/真实 Macro 签收 | ASIC memory implementation/macro binding、model loader、综合、DFT/MBIST、STA、real CIM | lint/CDC/RDC/LEC/STA 通过；RF/SRAM 选型有目标工艺 PPA/DFT 依据；真实 Macro 等价；PPA 达到批准门限 | M6、M7、Macro/PDK 交付 |
| M9 | ASIC 后端与 tapeout | floorplan、P&R、CTS、IR/EM/SI、DRC/LVS、GDS | 所有 signoff corners/physical verification 通过；tapeout checklist 签字 | M8 |
| M10 | Release/Bring-up | 可复现 RTL→GDS、测试向量、芯片 bring-up 计划 | artifact 可追溯；ATE/MBIST/接口/KWS silicon validation 方案齐备 | M9 |

# 5. 详细任务列表

## 5.1 M1：架构、ABI 和独立数值基线

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| A-01 | [>] | Model/DV | 冻结 QAT 和 integer reference 唯一真源 | 记录路径、git revision、checkpoint hash、输入 WHC 格式、量化 profile；任何变化提升 model version | DEC-01 |
| A-02 | [>] | RTL/Model/DV | 统计真实 69-op weight/param/address 使用量 | dry-run workload manifest；不能仅使用手算估计 | A-01 |
| A-03 | [x] | RTL | 扩展 Parameter SRAM 到 2,048 records | 已更新 `param_base/index[10:0]`、row[8:0]、四 bank 512-row、W3[23:13]；旧 Normal raw 高位为 0 仍兼容 | DEC-02 |
| A-04 | [>] | DV | 参数扩容验证 | 511/512/2047/非法 2048、四 bank/SSN 跨界和 read latency 的定向测试已完成；仍需随机 record compare 与目标综合资源复核 | A-03 |
| A-05 | [>] | ASIC/RTL | 参数扩容 SRAM/PPA 可行性 | 先给出 bit/macro 组织；PDK 冻结后报告 SRAM compiler 的面积、功耗、时序和 MBIST 代价 | A-03/DEC-08/DEC-10 |
| A-06 | [>] | Model/RTL/DV | 冻结 descriptor/parameter/manifest ABI version | SV、Python、manifest round-trip；旧/新 version 错配必须 fail-fast | DEC-04 |
| A-07 | [>] | DV | 建立与生成器代码独立的 bit-exact reference | Header/combined TB 已用独立 SV 方程逐元素覆盖 padding、BN/SSN、LUT、sat；仍需 ACC40、Classifier 和 full-model reference | A-06 |
| A-08 | [>] | Model | 冻结 engine partition policy | 输出每个 production op 的 NFU/CIM/fallback 条件；无 A8 signoff 默认 NFU | DEC-03 |
| A-09 | [ ] | DV/RTL | 冻结性能 counter 记账语义 | START/最后 B/completion 边界、各 owner/stall 定义与 TB shadow counter 一致 | 无 |
| A-10 | [x] | Architecture/RTL | 冻结配置 slave 边界与 CSR/Descriptor 地址图 | 已实现协议无关 cfg core、12-bit AXI-Lite adapter、直接 staging window 和 v1.1 register map；APB wrapper 留待 SoC 选择 | DEC-11/DEC-12 |
| A-11 | [x] | RTL | Descriptor ROM 重构为 CPU 可编程双 bank Store | 已实现 2×96×128-bit active/staging、32-bit byte-strobe、独立 Sequencer 同步读、valid/count/commit/generation、START bank/count/generation/program ID 快照；生产路径不依赖 `INIT_FILE` | A-10/DEC-12 |
| A-12 | [>] | DV | Descriptor 配置、原子提交与保护验证 | 单/双 descriptor、0/97 count、乱序/缺 byte、last/model ID、bank flip/stale snapshot、总线错误、BUSY staging/COMMIT 拒绝及 Header/combined/Normal/Transition/COPY/abort/双 bank runtime E2E 已覆盖；仍需完整 69/96 count、复位中断与连续程序压力回归 | A-11 |
| A-13 | [>] | ASIC/RTL/DV | Descriptor Store 目标工艺实现评估 | 当前直接数组作为合法 standard-cell 基线，先报告面积、时序、动态/漏电与 scan 成本；仅当 PPA/DFT 不满足或选定 compiled RF/SRAM 时再抽象 backend，并适配同步读、byte-WE、CLEAR/COMMIT 和 MBIST/repair | A-11/DEC-10 |
| A-14 | [x] | Build/RTL/DV | 受控 FPGA/ASIC implementation profile | 集中宏冻结 FPGA=0/ASIC=1，顶层 `IMPLEMENTATION_P` 逐级传播并以 constant generate 隔离 `$readmemh`；ASIC 非空 INIT_FILE/非法 profile 硬失败；6/6 profile 测试及两种 Vivado OOC 均通过 | A-10/A-11 |

M1 Gate：参数容量问题解决；CPU 可通过配置 slave 原子提交 Descriptor 程序；ABI 和 reference 通过 review；36 项基线、Header/combined/Normal/Transition T-05 E2E 与双 bank swap E2E 保持全绿。

## 5.2 M2：Transition BCResBlock 六算子顶层 E2E

规范序列：

```text
d0 PW + BN + ReLU                    （Cin→Cout，仍在原 Hin，barrier+swap）
d1 DW3×1 + SSN                      （在这里执行 stride-H=1/2，barrier）
d2 AVGPOOL_H
d3 DW1×3 + BN + SiLU                （dilation=1/2/4/8）
d4 PW                               （barrier）
d5 RESADD + ReLU, has_shortcut=0    （barrier+swap）
```

Transition 的 stride-H=2 由 d1 DW3×1 承担，不应放在 d0 PW；生成器必须把这一规则做成静态断言。

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| T-01 | [>] | Model | 把 generator 从冻结 Normal 程序重构为 versioned program schema | 已支持冻结 Header one-op、Header→Transition、Normal、Transition 四种 kind；仍需通用 Classifier one-op、production 69-op schema 和 frozen expected raw 扩展 | A-06 |
| T-02 | [x] | Model/DV | 生成 Transition block 0 fixture | 已完成 `16→8,H20→20,stride1,dilation1` 的 W12 standalone 与 W101 Header-chain 两种非平凡 fixture、严格拓扑检查和 generated-image `--check` | T-01 |
| T-03 | [ ] | Model/DV | 生成下采样 Transition fixtures | block 2/4：d0 保持 Hin，d1 stride2 得到 Hout；分别覆盖 dilation2/4 | T-01 |
| T-04 | [ ] | Model/DV | 生成最大 dilation Transition fixture | block 8：`16→20,H5,dilation8`；覆盖最大 tap 距离和 channel 扩展 | T-01 |
| T-05 | [x] | RTL/DV | NFU-only 6-op 顶层 E2E | W12 fixture 已经 CPU BFM 写六条 Descriptor、COMMIT/START；6 launch/retire/commit、0 CIM、四次 Barrier、两次 swap、随机 DMA 反压、1,920 元素 bit-exact 与 IRQ/CSR 全部通过 | T-02/A-12 |
| T-06 | [>] | DV | 验证 no-shortcut 和物理 buffer 角色 | W12 已验证 d5 `has_shortcut=0`、physical A 全 1,920 元素及 200 个 DMA tail poison；W101 combined 已验证 no-shortcut、3 次 swap 后 physical B 全 16,160 元素，仍需旧 shortcut 区域的独立 poison 定向测试 | T-05 |
| T-07 | [>] | DV | 四种真实 Transition shape 参数化回归 | block0 W101 已由 Header-chain 全 tensor bit-exact；仍需 blocks 2/4/8 的 stride2、Cout 12/16/20 与 dilation2/4/8 | T-03～T-06 |
| T-08 | [ ] | RTL/Model/DV | Hybrid Transition E2E | A8 签核后至少 d0 或 d4 真实走 `ENG_CIM`；其余走 NFU；CIM page/program/result/post-op 全链路通过 | C-05、T-07 |
| T-09 | [ ] | DV | Transition 随机反压/abort/restart | AXI、CIM、post-op stall；各 phase abort 后 drain；后续任务无需全局复位即可成功 | T-05/T-08 |

M2 Gate：不能只跑一个 toy shape。四个真实 Transition 配置都必须通过；Hybrid 版本不能只修改 descriptor 的 engine bit，必须观察到 CIM command/page/result handshake。

## 5.3 M3：生产算子和 Macro-CIM 路径闭合

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| O-01 | [x] | RTL/DV | Header `CONV5×5+BN+ReLU` 顶层 one-op | `W101×H40×C1→W101×H20×C16`；NFU 与 CIM A8-exact-range 两份 fixture 均 32,320 元素逐项 bit-exact；padding、stride-H2、Barrier/swap、固定 output DMA、IRQ/CSR 全部通过 | A-07 |
| O-02 | [ ] | RTL/DV | Classifier `DW5×5+shift` 顶层 one-op | `20×5×101→20×1×101`，25 taps 和 output shift 正确 | A-07 |
| O-03 | [ ] | RTL/DV | Classifier PW 顶层 one-op | `20→32,H1,W101`，NFU 路径 bit-exact | A-07 |
| O-04 | [ ] | RTL/DV | GAP_W 顶层 one-op | `32×1×101→32`，reciprocal、负数、round/saturation 正确 | A-07 |
| O-05 | [ ] | RTL/DV | FC 顶层 one-op | `32→12`，bias/output shift、12 logits 地址和 tail 正确 | A-07 |
| C-01 | [ ] | CIM/DV | PW 的 NFU/CIM 对照 | 对 A8 可精确表示的输入逐 bit 相同；一般输入分别与各自 reference profile 相同 | A-07/A-08 |
| C-02 | [ ] | CIM/DV | FC 的 NFU/CIM 对照 | K/OC tail、position=1、page resident hit/miss、random stall 全覆盖 | A-07/A-08 |
| C-03 | [ ] | CIM/DV | Macro page/row/position 系统验证 | 8 writes/row、row0/17、page切换、position1/16、global/compute/acc/ERR 时序 | 当前 CIM RTL |
| C-04 | [ ] | Model | 生成 CIM pre-quant 参数并证明 ACC40 bound | 每层 pre_mult/shift/round、A8 saturation 统计、最坏 accumulator 报告 | A-01/A-08 |
| C-05 | [ ] | Model | CIM A8 层级准确率签核 | 冻结允许走 CIM 的层清单；超出 accuracy/saturation 门限的层自动回退 NFU | C-04/DEC-05 |
| C-06 | [x] | CIM/DV | dense CONV2D spatial frontend 与 Header 顶层闭环 | `K=(tap_h×Kw+tap_w)×Cin+ic`、K16 tail、5×5 SAME、stride-H2、SPAD bank/row、R18 page/ACC40/post-op 全链路通过 | 当前 CIM RTL |
| O-06 | [ ] | DV | 非法 opcode/engine/parameter 顶层负例 | CIM `K>288`、未支持的 shape/stride ABI、reserved、shift/mode、range 等得到精确错误且不 launch | A-06 |

M3 Gate：69-op 中出现的每个 opcode、engine 和 fuse profile，都至少有一个不依赖层次化 RAM 写入的顶层 E2E 正例。

## 5.4 M4：QAT checkpoint 到生产模型镜像

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| G-01 | [ ] | Model | 直接读取冻结 QAT checkpoint | 不以手工 JSON 权重 dump 为生产真源；参数名/shape 不匹配立即失败 | A-01 |
| G-02 | [ ] | Model | 模型图 lowering 为 69 条逻辑 descriptor | Header1、4×Transition6、8×Normal5、Classifier4；顺序和 shape 与模型一致 | G-01 |
| G-03 | [ ] | Model | Activation A/B/P 地址与 role allocator | 逐 op 给出 src/dst/aux/base、Barrier/swap；证明 A/B<8192、P<512、producer-before-consumer | G-02 |
| G-04 | [ ] | Model | Weight allocator/packer | dense 16-byte、DW 4-byte 对齐；区间不重叠；最终 end≤8192 | G-01/G-02 |
| G-05 | [ ] | Model | Parameter allocator/packer | SSN/BN/bias/pool/pre-quant；共享仅在完整记录数组相同且安全时允许；end≤2048 | A-03/G-01/G-02 |
| G-06 | [ ] | Model | Engine partition 和 CIM page planner | 每 op engine、page、K tile、OC pair、resident reuse 明确；无 A8 signoff 不得输出 CIM | A-08/C-05 |
| G-07 | [ ] | Model/DV | 独立 integer full-model reference | 从生成后的 descriptor/weight/param/LUT 执行，不读取 DUT，不调用 generator 算术代码 | A-07/G-02～G-06 |
| G-08 | [ ] | Model | 逐 descriptor manifest | raw、ABI、shape、engine、output/commit count、tensor hash、MAC、地址/参数范围、ACC40 bound | G-07 |
| G-09 | [ ] | Model/SW/RTL | 生成 production metadata 与 CPU command image | Descriptor binary/C array、运行时 `DESC_COUNT`、ABI、model ID/profile、Weight/Param/LUT image 路径与 manifest 单源生成；不再把 count 固化为 elaboration 参数 | G-08/A-10 |
| G-10 | [ ] | Build | 原子生成和 reproducibility | 干净 checkout 一条命令生成；两次输出逐字节相同；任何失败不留下部分 image | G-01～G-09 |
| G-11 | [ ] | DV | 生成器负例/round-trip tests | 地址、容量、alignment、last、reserved、A8、ACC40、未知字段、ABI mismatch 全部 fail-fast | G-10 |

M4 Gate：不能以“成功产生 69 行 descriptors.mem”作为完成。只有 CPU 可下发的 descriptor command image、模型常量 image、独立 reference、逐 op manifest、metadata 和所有静态证明同时生成，才算生产编译器完成。

## 5.5 M5：完整 69 条 descriptor 的 KWS 数值正确

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| F-01 | [ ] | DV | 69-op NFU-fallback 首次顶层 E2E | CPU BFM 通过真实配置 slave 写 69×4 words、COMMIT、START；恰好 69 accept/retire；每 op count/Barrier/swap 与 manifest 一致 | M2/M3/M4 |
| F-02 | [ ] | DV | 逐 descriptor tensor/hash compare | mismatch 报首个 descriptor、WHC index、expected/actual 和最近 256 个 architectural events | F-01 |
| F-03 | [ ] | DV | 最终输出和任务语义 | 12 个 A24 logits/48 byte bit-exact；guard byte 不变；final B 之前不得 DONE/IRQ | F-01 |
| F-04 | [ ] | DV | 69-op Hybrid CIM/NFU E2E | engine mapping、CIM page hit/miss、pre-saturation、NFU/CIM cycle 与 manifest 一致 | C-05/F-01 |
| F-05 | [ ] | DV/Model | 确定性合成输入集合 | zero、impulse、ramp、全正/全负/交替极值全部逐 op、逐 logit bit-exact | F-01/F-04 |
| F-06 | [ ] | DV/Model | 真实 KWS feature vectors | 至少 20 个真实 feature vector；所有 12 logits bit-exact，同时检查 top-1 类别 | F-01/F-04 |
| F-07 | [ ] | Model | 整套验证集准确率签核 | Hybrid integer model/RTL 映射与冻结 QAT baseline 的准确率差满足 DEC-05 | F-04/C-05 |
| F-08 | [ ] | DV | 多任务确定性与恢复 | 连续至少 3 次、不同地址/Job ID、无需全局复位；输出逐字节确定；counter 每 job 正确清零/冻结 | F-01/F-04 |
| F-09 | [ ] | DV | Full-model error localization | 在早/中/末 descriptor 注入错误，首错 index/state/address、DRAIN 和后续 recovery 正确 | F-01 |

M5 Gate：不得只检查 top-1 类别，也不得只检查最后 12 logits。Release 前至少要以逐 descriptor tensor hash 定位整网数值一致性。

## 5.6 M6：鲁棒性、断言、形式与覆盖率

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| D-01 | [ ] | DV | 可复现随机 backpressure | AXI/Macro/post-op stall probability 覆盖 0/低/中/高；seed 可重放 | M5 |
| D-02 | [ ] | DV | 1,000-seed 随机回归 | 所有合法 program bit-exact；失败保存最小复现和架构事件，不只保存波形 | D-01 |
| D-03 | [ ] | DV/RTL | 全错误码和 abort 状态矩阵 | 可达 0x01～0x0F；首错、一次 pending、无新 issue、outstanding=0、FATAL 硬复位语义正确 | M5 |
| D-04 | [ ] | DV/RTL | 系统化 bind SVA | valid稳定、AXI计数、one-engine、tag、SPAD writer、swap、done-after-B、completion-once、drain、Macro、atomic commit | M5 |
| D-05 | [ ] | Formal/RTL | 缩小配置 safety/liveness proof | 公平性假设下 START→completion、op→commit、DRAIN→ERROR/FATAL；所有 assumption/waiver review | D-04 |
| D-06 | [ ] | DV | 功能覆盖率 | opcode/engine/kernel/dilation/stride/tail/fuse/CIM/AXI/Barrier/round/error×state 100% | D-01～D-04 |
| D-07 | [ ] | DV | 代码/FSM覆盖率 | FSM state/transition 100%；line/branch/toggle≥95%；不可达项逐条 waiver | D-06 |
| D-08 | [ ] | DV | 分级回归 | per-commit、nightly 100 seeds、weekly 1,000 seeds+20 vectors+formal、release gate | D-02～D-07 |
| D-09 | [ ] | DV | UVM 环境（建议从 69-op 阶段引入） | AXI-Lite agent、AXI memory、Macro、event collector、independent reference、scoreboard、coverage；保留现有直接 TB smoke | M4/M5 |

## 5.7 M7：性能架构收敛

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| P-01 | [ ] | Perf/DV | No-stall 69-op baseline profile | 每 op/engine/DMA/post-op/stall 周期 CSV；counter 与 shadow model 一致 | M5/A-09 |
| P-02 | [ ] | Architecture | 建立 cycle/bank-conflict model | 用同一 manifest 预测 K/tap/tile/page、bank conflict 和理论下界 | P-01 |
| P-03 | [ ] | RTL | NFU 性能化 | 从功能优先 4-MAC/单 tap 路径升级或 formally waive：DOT4/DW_TAP4，总目标 16 MAC/cycle | P-01/P-02 |
| P-04 | [ ] | RTL | Tap RF 和增量 AGU | 消除运行期 dense `oc*K` 乘法和重复 SPAD 读；保持 padding/tail bit-exact | P-02/P-03 |
| P-05 | [ ] | RTL | Shared post-op 8-stage elastic pipeline | backpressure 下全部 metadata 对齐；关闭 fuse 走等长 bypass；结果与旧实现 bit-exact | P-01 |
| P-06 | [ ] | CIM/Model | CIM page reuse 和 tile 调度优化 | page hit/miss 可观测；不重复 programming；K/OC/position tail 正确 | G-06/P-01 |
| P-07 | [ ] | RTL | SPAD/router/stall 优化 | 不破坏 single-owner/read-first；减少 bank bubble、宽 MUX 和组合地址乘法 | P-01/P-02 |
| P-08 | [ ] | Perf/DV | 性能门限签收 | 先签 Core≤1.2 Mcycle、Job≤2.5 Mcycle；实际延迟按 DEC-08 的 ASIC 目标频率换算并满足批准门限 | P-03～P-07 |

性能优化必须在 M5 bit-exact 基线之后做，并且每个优化单独 A/B compare。若当前实现已经满足某门限，可以对相应微架构重写提出 review waiver，但不能跳过 profile 和计数签收。

## 5.8 M8：ASIC 前端、SRAM、DFT 与真实 Macro

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| AS-00 | [ ] | ASIC/Architecture | 冻结 PDK、library、PVT、电压、频率和 PPA 预算 | 所有综合/STA/功耗/后端使用 DEC-08 批准的同一 target；100 MHz 仅保留为当前功能基线 | DEC-08 |
| AS-01 | [ ] | RTL/Memory | 建立 foundry-independent memory/macro 边界 | A/B/P/Weight/Param/LUT 不再依赖 FPGA `ram_style`；Descriptor 先评估直接 standard-cell 实现，仅在 PPA/DFT 需要时增加 compiled RF/SRAM wrapper；仿真模型与所选实现的 latency/端口一致 | DEC-10 |
| AS-02 | [ ] | Memory/RTL | Register File / memory compiler mapping | 对 Descriptor 比较 exact-depth standard-cell RF、compiled RF 和 SRAM；对其余存储完成 24/32/128-bit 宽度、depth cascade、bank/mux、read-old、setup/hold、面积、leakage/dynamic power 与 DFT 报告 | AS-00/AS-01 |
| AS-03 | [ ] | RTL/System | 实现模型常量 image loader | Weight/Param/LUT SRAM 可在上电后写入；长度/ABI/model ID/CRC 通过后才置 model valid；与 CPU 运行时 Descriptor 配置路径分离 | DEC-09/G-09 |
| AS-04 | [ ] | DV | 模型常量 loader/boot/保护验证 | section 缺失、CRC 错、版本错、重复加载、计算中写、掉电重启、abort 全部符合规范 | AS-03 |
| AS-05 | [ ] | CIM/RTL | 真实 CIM Macro wrapper | pin、program/compute/acc/ERR、时钟复位、隔离/电源语义与交付文档一致 | DEC-07/AS-00 |
| AS-06 | [ ] | CIM/DV | Behavior/real Macro 等价 | 相同矩阵数值及 program/compute/result 次数一致；重跑 CIM unit、Hybrid Transition、Full-KWS | AS-05/M5 |
| AS-07 | [ ] | DFT/Memory | Scan、MBIST、repair 和测试模式 | standard-cell RF 纳入 scan/ATPG，compiled RF/SRAM/CIM 接入适用的 MBIST/repair；clock/reset bypass、test coverage 和 fault model 通过 review | AS-01/AS-02/AS-05 |
| AS-08 | [ ] | RTL/ASIC | Lint、CDC/RDC、综合和 LEC | 0 blocking violation；RTL→netlist formal equivalence；无 unconstrained clock/reset/domain | M6/M7/AS-00～AS-07 |
| AS-09 | [ ] | STA/Power | MCMM STA 和功耗分析 | 所有批准 PVT/setup/hold corners 收敛；动态/漏电功耗、峰值电流满足预算 | AS-08 |
| AS-10 | [ ] | DV/ASIC | Gate-level/SDF smoke | reset、loader、one-NFU、one-CIM、Normal/Transition/IRQ 无 X 或时序协议错误 | AS-08/AS-09 |

## 5.9 M9：ASIC 后端与 Tapeout

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| BE-01 | [ ] | Physical Design | Floorplan 与 macro placement | A/B/P/Param SRAM 和 CIM 靠近消费者；通道、halo、pin、拥塞和扩展余量通过 review | M8 |
| BE-02 | [ ] | Power/PD | 电源网格和 power intent | UPF/电源域、isolation/retention（若使用）、IR-drop/EM 初始预算通过 | BE-01 |
| BE-03 | [ ] | PD | Placement、CTS、routing | 所有时钟 skew/latency、拥塞、天线和 routing DRC 达标 | BE-01/BE-02 |
| BE-04 | [ ] | STA/SI | Post-route MCMM/SI signoff | extraction 后 setup/hold、crosstalk、OCV 全 corners 通过；无 broad false-path 掩盖问题 | BE-03 |
| BE-05 | [ ] | Power/Reliability | Post-route power、IR/EM、热分析 | worst-case workload 下满足 DEC-08 的功耗、IR、EM 和温度门限 | BE-03/BE-04 |
| BE-06 | [ ] | Physical Verification | DRC/LVS/ERC/antenna/density | foundry signoff deck 0 blocking violation；所有 waiver 有审批 | BE-03 |
| BE-07 | [ ] | DFT/ATE | ATPG/MBIST pattern 和 coverage | scan/transition/MBIST coverage 达标；ATE 接口、pattern volume 和测试时间有报告 | AS-07/BE-03 |
| BE-08 | [ ] | Release | GDS/OASIS、netlist、SDF/SPEF、timing/power models | 版本、hash、PDK、corners、waiver、ECO history 可追溯；tapeout checklist 签字 | BE-04～BE-07 |

FPGA 可以保留为可选原型，用于提前验证 AXI/IRQ/真实 feature vectors，但不得用 LUT/BRAM/DSP/WNS 结果替代 ASIC PPA、SRAM macro、DFT 或物理签收。

## 5.10 M10：Release、流片后 Bring-up 与可复现性

| ID | 状态 | 负责人建议 | 任务 | 交付物与验收标准 | 依赖 |
|---|---|---|---|---|---|
| R-01 | [ ] | Build | 干净 checkout 可复现 RTL→image→regression→netlist | 锁定工具/PDK/container；image、netlist、报告 hash 可重现 | M8 |
| R-02 | [ ] | Build/Model | Tapeout artifact | RTL、spec、manifest、model image、Macro/SRAM views、constraints、golden vectors 全部版本锁定 | R-01/M9 |
| R-03 | [ ] | DV/ASIC | Tapeout 签收报告 | numeric/protocol/error/coverage/performance/STA/power/DFT/physical verification 分项结论 | M6～M9 |
| R-04 | [ ] | Architecture | Known limitations | 未支持模型/算子、精度 profile、容量、功耗和条件签收明确列出 | R-03 |
| R-05 | [ ] | Validation | Silicon bring-up 计划 | JTAG/scan/MBIST、model load、CSR、AXI/IRQ、one-op、Full-KWS、PVT/功耗测试序列和 golden | M9 |
| R-06 | [ ] | Team | Tapeout review | 禁止以 RTL 仿真代替 SRAM/CIM/DFT/physical signoff；所有 checklist 签字后才 release GDS | R-02～R-05 |

# 6. 建议立即执行的任务顺序

- [x] 1. 批准 Parameter SRAM 扩到 2,048×128-bit records。
- [x] 2. 已冻结当前 FPGA 配置 slave/Descriptor ABI：协议无关 cfg core + 12-bit AXI-Lite adapter + 4 KiB 直接地址窗口 + active/staging 双 bank。
- [x] 3. 已实现 CPU 可编程 Descriptor Store、原子 bank COMMIT，以及 START 对 bank/count/generation/program ID 的快照；基础 self-checking DV 已接入。
- [x] 4. 已完成 Parameter SRAM/ABI 扩容到 4×512×128 bit，并保持旧 Normal raw 兼容；当前 36/36 基础回归 PASS，后续每次 release 重跑留档。
- [x] 5. 已实现 RTL 参数主导的 FPGA/ASIC profile；ASIC 非空文件初始化会硬失败，两种 profile 均完成 OOC 综合检查。
- [ ] 6. 冻结 ASIC 的 Weight/Parameter/LUT 启动加载方案及 SRAM 端口/read-old/MBIST 合同。
- [ ] 7. 冻结 QAT checkpoint、integer inference、模型配置和 20+ feature vectors 的唯一真源。
- [ ] 8. 先做真实工作负载 dry-run manifest，得到精确 parameter/weight/address 使用量。
- [>] 9. generator 已支持冻结 Header one-op、Header→Transition、Normal/Transition schema 和 CPU command image；仍需通用 Classifier one-op 与 production 69-op schema。
- [x] 10. 已通过配置 slave 跑通 W12 standalone Transition，以及只输入 4,040 个原始元素、无中间 spill 的 Header→Transition block0 W101 七 descriptor E2E。
- [>] 11. block0 W101 已完成；继续参数化跑通 blocks 2/4 的 stride2 与 block 8 的 dilation8。
- [>] 12. Header one-op 已完成；继续补齐 Classifier DW/PW/GAP/FC 顶层 one-op E2E。
- [ ] 13. 完成 PW/FC 的 CIM 顶层闭环和 A8 层级签核，再跑 Hybrid Transition。
- [ ] 14. 开发 QAT→69-op production compiler 和独立 full-model reference。
- [ ] 15. 先跑 69-op NFU fallback bit-exact，再跑 69-op Hybrid，最后进入随机/性能/ASIC 前后端签收。

# 7. 后续评审仍需确认的问题

1. 当前 FPGA top 已冻结为 AXI-Lite；若 ASIC SoC 最终选择 APB，仅新增 wrapper 并复用协议无关 cfg core，不改变 v1.1 Descriptor/CSR 语义。
2. Active/staging 双 bank、原子 COMMIT 和 START bank/count/generation/program ID 快照已批准并实现；后续评审只需决定是否增加 active-bank 只读调试窗口。
3. Weight/Parameter/LUT 采用配置 slave 写入、独立 load port，还是由 NPU AXI master 从外存搬入？
4. QAT `.pth`、模型源码和 integer inference 的准确路径、版本、hash 是什么？
5. 哪些层已有 A8/QAT signoff，可以进入 CIM；若尚未签核，是否接受先以全 NFU 完成功能闭环？
6. 模型准确率允许相对冻结 baseline 下降多少；CIM pre-quant saturation 的允许门限是多少？
7. 是否把 `core≤1.2 Mcycle`、`job≤2.5 Mcycle` 作为硬门限；ASIC 的目标频率、面积和功耗预算分别是多少？
8. 真实 `macro_cim` RTL/netlist/约束何时可用；没有真实 Macro 时，release 是否只能标记 conditional signoff？
9. 最终 coverage/UVM/formal 使用什么工具和许可证？
10. 目标工艺节点、PDK、标准单元库、SRAM compiler、PVT corners 和封装/接口假设是什么？
11. v1 是否明确只接受能完整放入约 248 KiB 逻辑片上 SRAM 的 KWS 图；更大模型先拒绝，而不在本版实现 tiling/spill？
