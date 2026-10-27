# KWS NPU Macro 切换至 N32/M4/R18：完整实施方案 v1

日期：2026-10-28。状态：**方案已形成，RTL 尚未实施，N32/M4 功能与性能尚未验收。**

同日范围更新：用户要求与 STR1-only 和新 BN/ReLU 模型合并，见
[V3 统一迁移计划](kws_v3_integrated_migration_v1.md)。本文继续作为 Macro 改配技术细则；
“保留 finite/CAF1”用于分阶段对照，不代表最终 V3 产品仍需 finite。

目标：将当前 V2 的 N64/M8/R18/ACC24 Macro 边界改为 N32/M4/R18/ACC24，在保留 CAF1 模型数值和 finite/STR1 行为的前提下减少 Macro 面积与局部缓存。文档编写不代表已切换硬件配置。

## 1. 基线、依据与选型结论

### 1.1 当前实际基线

- 编写时 HEAD：`8a2f58614c451ed45d8f6517a170d52290b5b75f`，分支 `codex/causal-rtl-v1`。
- 产品基线：[V2 发布记录](../versioning/versions/kws-v2-20261027.md)；独立源布局恢复使用 `kws-v2-source-20261027`，远端布局标签 `kws-v2-20261027` 的工程位于 `targets/nc_a0_single_macro/`。
- 当前生产顶层：`rtl/v1/soc/abi2_kws_axi_top.sv`；共享执行后端为 `abi2_kws_dual_core` → `abi2_execute_fabric` → `abi2_cim_dense_engine`。
- 当前模型为 CAF1/CFP1，数值为 ABI2 W8A8_SYM_RNE，STR1 为 1.1。因果执行已实现，见[架构说明](../architecture/kws_causal_rtl_v1.md)。
- [V3 STR1-only](kws_v3_str1_only_plan.md)仍是独立计划。本次先在 V2 双模式上完成 Macro 改配，随后可将已验证改动移植到 V3。
- `algorithm/**/project/` 和 SoC 内旧 NPU 快照不作为生产实现修改入口；正式 filelist 仍选根目录 NPU。SoC 内实际选中的 adapter 和外围连线需要修改。

### 1.2 PDF 依据及适用范围

用户提供《Macro阵列Tradeoff与DW利用率(1).pdf》，报告日期 2026-10-20，任务一第 2–7 页。

- 原文件 SHA-256：`24e6dbe5f3abf722db039eaf41a84c91dc80b8d3db2ab1c30edbde94008ab90f`。
- 原文件位于用户微信临时目录，不是仓库受控资产；未来实施归档须保存获准使用的来源副本或可恢复来源，不能依赖临时路径长期存在。
- 以下数据为 PDF 的 Macro 面积模型和指定负载的 dense FSM 估算，不是修改后 RTL 实测，也不是整个 NPU 或 SoC 面积。

| 配置 | PDF Macro 面积 | PDF dense 拍数 | 用途 |
|---|---:|---:|---|
| N64/M8/R18 | 1,840,037 µm² | 584,461 | 原配置，保留 K≤64 余量 |
| N32/M8/R18 | 929,656 µm² | 582,541 | 拍数优先 |
| **N32/M4/R18** | **475,503 µm²** | **1,021,895** | 面积与吞吐的推荐折中 |

N32/M4 相对原配置的模型 Macro 面积减少约 74.2%，该报告的 dense 拍数增加约 74.8%。N32/M2 是更小面积点；M4 是折中点，不是绝对最小面积。R18 是报告固定条件，没有做 R 的联合搜索。

当前源码包含 `ST_GEOMETRY`、`ST_WEIGHT_SCATTER`、`ST_PROG_FETCH`、`ST_X_COORD/ROW/OFFSET/ADDR` 等阶段，PDF 的简化 FSM 拍数不能直接移作当前版本验收值。PDF 的任务二还使用了 18 个 dense 算子的统计口径；当前包含首层 CONV 的生产路径是 19 个 CIM descriptor，必须统一负载后比较。

### 1.3 当前模型可放入 N32 的依据

使用当前生成 Python ABI 绑定解码 `generated/stream/kws_stream_caf1_schedule.svh` 的 69 条 descriptor：其中 19 条走 CIM，最大 `K=kh×kw×cin=32`，首层 K25。N32 可完整容纳所有当前 dense 点积；N16 不可行。

| descriptor index | K | Cout | 每列输出 H |
|---:|---:|---:|---:|
| 0 | 25 | 16 | 20 |
| 1 | 16 | 8 | 20 |
| 5、10 | 8 | 8 | 1 |
| 12 | 8 | 12 | 20 |
| 16、21 | 12 | 12 | 1 |
| 23 | 12 | 16 | 10 |
| 27、32、37、42 | 16 | 16 | 1 |
| 44 | 16 | 20 | 5 |
| 48、53、58、63 | 20 | 20 | 1 |
| 66 | 20 | 32 | 1 |
| 68 | 32 | 12 | 1 |

这里的 K 约束只适用于 CIM dense；DW 仍走数字 NFU，不把 DW 的 `kh×kw×cin` 错用于 CIM 准入。

## 2. 范围与设计决策

本次实施包括：配置单一事实源、NPU/Macro 接口宽度、dense engine 控制、局部缓存、模型准入、SoC 全链路连线、仿真模型、工具与 filelist、回归与恢复资料。

首版确定如下：

1. 产品目标 N32/M4/R18，Macro 每 lane 结果仍为 ACC24；原 N64/M8/R18 作为显式选择的对照配置保留。
2. 仅支持这两个经过定义的 profile，拒绝任意未验证 N/M/R 组合；参数化宽度不等于任意配置都受支持。
3. 继续只用每个 ICP 的 row 0，不引入多 K tile 累加、多行权重驻留、双缓冲编程或 compute/global 重叠。
4. 全部点积由 Macro 完成，不加入数字 dense fallback。
5. 模型权重、量化参数、SiLU LUT、FE、NFU 和公共四 lane 后处理/提交契约沿用现有数值定义。
6. 保留 finite 与 STR1；不顺带实施 V3、VAD、通道裁剪、参数压缩、Booth 编码或零点新机制。
7. R 缩减作为后续独立微架构实验。即使只使用 row 0，也不在本版删除 Macro 其余物理行或宣称已节省对应面积。

## 3. 配置单一事实源与构建策略

### 3.1 新增硬件 profile schema

建议新增以下文件，均为**待实现路径**：

| 路径 | 内容 |
|---|---|
| `spec/hw/kws_macro_profiles.json` | profile ID、N/M/R/ACC_W、signed W8A8、单 K tile 上限、row0 策略和能力 |
| `tools/gen_kws_macro_profiles.py` | 校验 schema，生成绑定，支持 `--check` |
| `generated/hw/kws_macro_profile_pkg.sv` | profile 常量及派生宽度，供生产 RTL、模型和 TB 共用 |
| `generated/hw/kws_macro_profiles.py` | 编译器、runner 和模型检查读取 |
| `sw/include/kws_macro_profiles.h` | host 识别硬件配置 |

不将硬件 profile 偷塞进数值 profile 编码，不手写多套重复常量。SV、Python、C 的 profile ID 和字段来自同一 schema。

### 3.2 选择及传播

- 采用统一构建选择项 `KWS_MACRO_PROFILE_N32_M4`，由生成 package 选择对应常量；未选择时在迁移期间维持 N64/M8 对照。完成全部功能与实时门禁后，新产品构建再显式默认选择 N32/M4。
- runner 提供对应 profile 参数，并把选择写入构建 manifest、filelist defines 和结果报告。不能仅通过端口位宽猜测 profile。
- 所有层级引用同一个 package；顶层不能选择 M4 而子模块、TB 或独立综合仍使用 M8。
- 旧 `rtl/v1/pkg/kws_npu_pkg.sv` 涉及 legacy A24 路径，不全局替换它的常量以免无意迁移旧架构。ABI2 生产链使用新 profile package；旧路径通过冻结基线继续恢复。
- 所有受影响正式 filelist 中，新 package 必须早于消费者。递归 include、独立编译单元和 SoC 分组定义都要核对；不得产生重复 package。

### 3.3 派生量

```text
ICP_COUNT        = N / 2
XIN_WIDTH        = N * 8
ACC_OUT_WIDTH    = M * ACC_W
GLOBAL_DATA_W    = M * 16
GLOBAL_BWEN_W    = M * 2
GLOBAL_ENTRIES   = ICP_COUNT * R
GLOBAL_ADDR_W    = ceil(log2(GLOBAL_ENTRIES))
COMPUTE_ROW_W    = ceil(log2(R))
ICP_INDEX_W      = ceil(log2(ICP_COUNT))
K_COUNT_W        = ceil(log2(N + 1))
LOCAL_WEIGHT_B   = M * N
```

区分“计数 0..N”与“索引 0..N−1”，避免 K32 在 5-bit 计数器中回绕。零宽或非法 profile 在生成/展开时直接失败。

## 4. Macro 引脚与数据布局

### 4.1 位宽变更表

| 信号/资源 | 原 N64/M8/R18 | 目标 N32/M4/R18 |
|---|---:|---:|
| ICP_COUNT | 32 | 16 |
| `macro_xin_o` | 512 bit | 256 bit |
| `macro_acc_out_i` | 192 bit | 96 bit |
| `macro_global_wdata_o` | 128 bit | 64 bit |
| `macro_global_bwen_o` | 16 bit | 8 bit |
| `macro_global_row_addr_o` | 10 bit，合法 0..575 | 9 bit，合法 0..287 |
| `macro_cim_row_addr_o` | 5 bit | 5 bit |
| 实体 Macro `dbg_icp_sel` | 5 bit | 4 bit |
| 实体 Macro `gread_data`（若保留） | 32 bit | 16 bit |
| `MUX_SEL`（实体引脚） | 2 bit | 2 bit，正常推理绑 0 |
| 每 lane ACC | signed 24 bit | signed 24 bit |
| 模型权重读取口 | 128 bit | **保持 128 bit** |
| 公共 SPAD/post-op packet | 4 lane ACC32 | **保持 4 lane ACC32** |

除表中项目外，compute/global ready、done、error、enable、signed 配置及 reuse 配置的功能语义保持原合同。

### 4.2 映射规则

```text
global_addr = icp * 18 + row
icp         = floor(global_addr / 18)
row         = global_addr - icp * 18

global_wdata[16*oc +: 8]     = W[oc_base+oc][2*icp]
global_wdata[16*oc+8 +: 8]   = W[oc_base+oc][2*icp+1]
xin[8*k +: 8]               = A[k]
acc_out[24*oc +: 24]        = signed dot(A, W[oc])
```

R18 不是 2 的幂，global 地址不能用高低位拼接替代乘 18。本版每组实际写地址为 `0,18,36,...,270`；compute 广播 `row=0`。地址 288..511 不合法，尽管能被 9-bit 表示。

byte enable 低有效，全字节编程使用 `8'h00`。K 外和无效 OC 的权重必须明确写零；不能以“不读取旧数据”为由保留未受控尾部。

### 4.3 row0、global read 与 reuse 的边界

- compute row 固定 0，是选择当前权重矩阵所在行，不是选择特征图时间/频率位置。
- global 地址随 ICP 前进，每个 ICP 写 row0；16 个 ICP 合起来构成 4×32 权重矩阵。
- 每个输出通道组写一次权重，然后在该 descriptor 的所有输出位置上复用；STR1 每列重新执行 descriptor 时，仍按当前 engine 重新编程，不新增跨列缓存命中机制。
- `reuse_count_cfg=0` 表示不使用 Macro 内部连续 reuse window，不代表每个空间位置都重写 SRAM。
- global read 用于权重回读，compute 结果走 `acc_out/acc_valid`。ABI2 顶层继续不暴露 global read 接口；实体 Macro 的 `MUX_SEL` 由集成 wrapper 明确绑 `2'b00`，未使用输出按接口规则处理。
- 若实体 Macro 存在 S1/epoch 缓存，必须测试“同一 row0 重写后下一组 compute 使用新权重”，不能只因功能 TB 通过就假定实体缓存一致性成立。

## 5. dense engine 的具体修改

入口：`rtl/v1/abi2/abi2_cim_dense_engine.sv`。

### 5.1 命令校验与分组

- 删除局部硬编码 N64/M8 常量，引用 profile。
- 校验 `0<K≤N`，目标 profile 对 K>32 明确报错，且在 engine 开始权重请求、编程和 compute 前拒绝。
- 将 `DETAIL_K_GT_64` 改为与 profile 无关的命名；已有错误码数值尽量保持，避免软件依赖被无意改变。
- `valid_outputs = min(M, Cout−oc_base)`，下一组 `oc_base += M`。
- 更新所有与 K、ICP、OC 缓存索引有关的宽度、cast、切片和终止比较，包括 `weight_k_q[5:1]`、`program_icp_q[4:0]`、bank 编码及 `program_row_q + 10'(CIM_R)`。
- position 的 H/W 遍历、stream context、padding 与 dilation 地址公式保持现有含义。

### 5.2 权重读取、scatter 与编程

目标缓存为 `2*M=8` 个 OC/parity bank，每 bank `N/2=16` 字节，共 128 B。保留同步读与明确的 `ST_PROG_FETCH`，不要在改宽度时改成无证据的组合多读口实现。

模型读取口继续每次取 16 B；保留 `weight_skip_q`、跨 16 B 行、逐字节 scatter 和 held response 逻辑。尤其要覆盖 `K=25` 时组起始 byte 地址非 16 B 对齐的情况。

每组编程步骤：缓存加载完成 → ICP0 同步取数 → 等待 global 窗口 → 单周期写请求 → 等待完成/错误 → 下一个 ICP，直到 ICP15。每次写 4 个输出通道、每通道两个 byte。

尾组无效 OC 及 `k≥K` 时，program_data 的相关 byte 显式供零；K32 时 ICP15 的两个 byte 都必须正常写入，不能因计数截断漏掉最后一对。

### 5.3 激活 gather 与计算

- `xin_q` 缩到 256 bit，每位置清零后只 gather K 个有效激活，余量保持零。
- 保留 SPAD 的四 bank 读接口；本版不额外实现四 lane 并行 gather 或跨 OC 组激活 replay。
- `macro_cim_en_o` 仍在 `ST_COMPUTE_READY` 且同周期 `macro_compute_ready_i=1` 时发单周期脉冲。
- 只在 `macro_acc_valid_i` 捕获 96-bit 结果，ACC24 按 lane 符号扩展至公共 ACC32。
- 保留 Macro error、响应归属和 soft/hard flush 的排空规则；不借改配缩短响应生命周期。

### 5.4 必须修正的 M8 输出分包假设

当前 `emit_has_hi_c = (oc_base+4<Cout)` 是按 M8 写的。M4 下例如 Cout12、oc_base0，该式仍为真，会错误进入高半包，访问不存在的 Macro lane，并导致重复/越界结果。

正确依据是**当前 Macro 组内的有效输出数**，而不是整个算子后续还有多少通道：

```text
group_packet_count = ceil(valid_outputs / 4)
local_oc           = packet_index * 4 + lane
lane_valid         = local_oc < valid_outputs
global_oc          = oc_base + local_oc
```

在首版 M4 专用分支中固定 `packet_index=0`，每位置只发一个 packet；M8 对照分支保留一到两个 packet。采用展开分支或等效有界实现，保证 M4 展开后不存在对 lane4..7 的越界切片，仅将 HI 状态变为不可达还不够。

保留如下契约：

- `dst_addr = dst_position_base + floor(global_oc/4)`，bank 为 `global_oc%4`。当前两个 profile 的组基址均四对齐，不能顺带宣称已支持 M2/M6 任意分组。
- `param_index = param_base + 1 + global_oc`，参数仍按真实输出通道索引。
- 只有 packet 被 `valid&&ready` 接受后，才能增加 produced_count 或推进位置/通道组。
- 最终 packet 的 `last_elem` 必须同时满足最后位置、最后 OC 组及该组最后 packet。
- `produced_count = Hout×Wout×Cout`，只累加有效 lane；Cout12/M4 应发三组，每位置三包，不重发通道4..7。
- 整个算子的后处理包数在四对齐 Cout 下仍为 `S×Cout/4`；Macro compute 次数增加不等于 post-op 总包数翻倍。

## 6. 握手、时序和取消合同

具体周期由实现后的波形记录，不把 PDF 的“三拍”直接写成所有平台的响应延迟。

| 事务 | 接受/发起点 | 等待与消费 | 取消时责任 |
|---|---|---|---|
| 模型权重读 | `req_valid&&req_ready` | 对应 response 被消费 | 已接受读必须排空 |
| SPAD 激活读 | `req_valid&&req_ready` | 保存 data、lane、bounds 状态 | 已接受读必须排空 |
| Macro global write | 非冲突窗口内 Macro 采样单周期请求 | `global_done` 或 error | 不重放、不提早释放编程 owner |
| Macro compute | ready 同周期限定 cim_en，Macro 采样 | `acc_valid` 或 error | 不将旧组返回归到下一命令 |
| ACC32 packet | `packet_valid&&packet_ready` | post-op 与 commit 完成 | stall 时 payload/身份稳定 |
| descriptor retire | fabric 汇合计数、提交、子模块 quiescent | 上层确认 completion | 不以最后乘法/packet 发出替代退休 |

Macro 的 `global_ready` 是状态窗口，不是逐 beat 接受证明；本版保持编程与 compute 不重叠，并等待 `global_done` 确认写完成。全局请求不能因 ready 一直高而连续重发。

保留 job/op/descriptor、generation、stream context、lane mask 和 last 与数据共同推进。soft abort 排空已接受事务；hard flush 只有在共同恢复域确实取消相同事务时才允许直接清理。

## 7. 模型、ABI、预检和软件兼容

### 7.1 可直接沿用的资产

在只改变 N/M、保持 K 完整点积及所有数值规则的条件下，当前 dense 权重布局 `[oc][tap_h][tap_w][ic]`、descriptor 几何、参数和 LUT 不需要改变。优先复用原始 CAF1 image、CFP1 schedule 和 golden 的字节与 SHA。

不因 Macro 变化自动重训、重校准或更改模型 ID；不把 ABI2 数值主版本、产品版本和 Macro profile 混用。如果实际修改 image/ROM/字段/调度，必须另立身份和 release，原资产保持不变。

### 7.2 K32 准入必须贯穿工具与硬件

- `tools/compile_kws_w8a8.py`、`tools/compile_kws_stream_schedule.py` 或其发布检查入口读取目标硬件 profile，为全部 CIM descriptor 输出 K、N、是否适配的报告；原有调用仍能显式选择 N64 对照。
- `abi2_program_preflight` 增加目标 profile 的 dense K 限制，尽量在整程序执行及外部数据流启动前拒绝不兼容模型。固定 ROM 在构建时也要检查；仅靠 engine 执行到该算子时拒绝不足以证明整程序已预检。
- engine 保留独立 `K≤N` 防线，防止绕过 preflight 的单元接口发起副作用。
- K>32 时明确返回失败，不静默截断、不跳过、不自动切到 NFU，也不擅自拆 tile。

### 7.3 硬件身份与 host

新增可查询的只读 Macro profile ID，并能关联 N/M/R/ACC_W 和单 K tile 上限。具体 CSR 地址在实施 P1 时核对当前地址分配后，从 `spec/soc/kws_stream_soc_v1.json` 分配未占用项；不能挪用现有 CSR。

`tools/gen_kws_soc_abi.py` 生成相应绑定，`kws_soc_identity_csr.sv` 返回构建实际 profile，host 在 START 前检查目标/镜像兼容。不要把 host 声明的 image SHA 当成硬件计算出的完整性认证。

新增硬件发现项所需的 schema/接口版本按兼容规则记录；STR1 descriptor 和数值 ABI 没变时，不仅因为 N/M 改变就升其 major。旧驱动的兼容行为、新驱动遇旧硬件的错误处理必须写清并测一次。

## 8. 文件级修改清单

表中是执行范围；新建 profile 文件见第 3 节。路径均相对独立工程根，NebulaCore 布局下须加 `targets/nc_a0_single_macro/`。

| 现有文件/范围 | 必要修改 |
|---|---|
| `rtl/v1/abi2/abi2_cim_dense_engine.sv` | 常量、全部引脚/缓存/计数宽度、ICP 遍历、K 准入、M4 分包、错误说明 |
| `rtl/v1/abi2/abi2_execute_fabric.sv` | Macro 宽度传播及 engine profile 一致性，保持公共 packet/retire |
| `rtl/v1/abi2/abi2_kws_core.sv` | finite 独立入口接口与预检配置 |
| `rtl/v1/abi2_axi/abi2_kws_axi_top.sv` | 独立 AXI finite 入口宽度，避免只改 SoC 同名顶层 |
| `rtl/v1/soc/abi2_kws_dual_core.sv` | 双模式共享后端及顶层宽度 |
| `rtl/v1/soc/abi2_kws_axi_top.sv` | 当前生产 wrapper 宽度、身份及新 CSR 路由 |
| `rtl/v1/stream/kws_npu_stream_top.sv`、`kws_pcm_stream_top.sv` | 独立特征流/PCM 入口宽度及 profile |
| `rtl/v1/abi2/abi2_program_preflight.sv` | 对所有 CIM descriptor 检查目标 K 上限 |
| `rtl/v1/soc/kws_soc_identity_csr.sv`、`spec/soc/kws_stream_soc_v1.json` | 可查询的硬件 profile，生成绑定及驱动检查 |
| `tb/v1/models/abi2_cim_macro_model.sv` | 支持目标接口、4×32 权重映射、延迟/背压/故障验证 |
| `rtl/v1/cim/cim_macro_model.sv`、`cim_macro_select.sv`、`cim_macro_real_wrapper.sv`、`cim_macro_top_blackbox.sv` | 若用于本次实体绑定，新增目标 profile 的明确支持与引脚检查；保留 legacy 默认，不单纯删除 N64 断言 |
| `tools/compile_kws_w8a8.py`、`compile_kws_stream_schedule.py` 及关联检查 | 目标 profile 准入报告、原资产 SHA 不变检查 |
| `scripts/run_kws_stream_rtl.py`、`run_kws_stream_sta.py`、相关 ABI2 runner | profile 选择、唯一 package、源 SHA、独立运行目录 |
| `tools/str1_ram_ledger.py` | 按真实 profile/实例计算局部权重缓存，不保留 512 B 硬编码 |
| `tools/audit_kws_soc_filelist.py` 及正式清单维护入口 | 纳入 package 依赖与 profile define，核对 JSON/TXT 一致性 |
| `tb/v1/abi2*`、`tb/v1/stream`、`tb/v1/soc` 中实例与监测 | 同步接口宽度，更新精确拍数/计数假设，不覆盖历史报告 |
| `sw/include/`、host/STR1 驱动与 mock | 新硬件身份识别、兼容性和错误路径 |

SoC 还需沿真实实例链修改以下文件中的 Macro 端口和内部总线：

```text
SoC/pulp_npu_v2/rtl/pulpissimo/hw/pulpissimo.sv
SoC/pulp_npu_v2/rtl/pulpissimo/hw/soc_domain.sv
SoC/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/pulp_soc.sv
SoC/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/soc_interconnect_wrap.sv
SoC/pulp_npu_v2/rtl/pulpissimo/working_dir/npu_v1/rtl/v1/abi2_axi/abi2_kws_pulp_adapter.sv
```

正式依赖包括根目录 `rtl/v1/{abi2,abi2_axi,stream,soc}` 相应 filelist 和 `SoC/pulp_npu_v2/{rtl.json,sim.json,rtl.sources.txt,sim.sources.txt}`。保持分组 defines、include dirs、file type、顺序和其他 SoC 模块，不混编 SoC 内旧计算核。

`SoC/abi2_kws_axi_top.sv` 等未选入的交付副本不作为生产入口批量修改；如需更新交付快照，应从已验证生产源同步并记录其来源。

## 9. 存储和性能预算

### 9.1 存储口径

| 项目 | 原配置 | 目标配置 | 解释 |
|---|---:|---:|---|
| engine 局部权重缓存 | 512 B | 128 B | 直接由 M×N 推导，减少 384 B |
| Macro 总权重存储 | 9,216 B | 2,304 B | N×M×R；属于外部 Macro |
| Macro row0 有效矩阵容量 | 512 B | 128 B | 非整个模型常驻容量 |
| NPU 模型 Weight SRAM | 8,192 B | 保持 | dense/DW 模型来源，不能因 Macro 缩小直接删掉 |
| 模型参数/LUT、stream state、finite SPAD | 原容量 | 保持 | 本版不做其他容量优化 |

若 V2 层级只发生这 384 B 数组减少，则声明 RAM 由 140,252 B 推导为 **139,868 B**，不含 Macro、ROM和普通寄存器。该数是预算，必须由新层级账本验证后才能报作实现值。

V3 原计划的 67,548 B 属于另一变更；若未来在该层级再应用此缓存缩减，可推导 67,164 B，同样只是组合预算。本轮不得把 V3 删除 finite RAM 的收益记到 Macro 改配上。

### 9.2 当前调度的事务数量推导

对第 1.3 节全部 19 个 CIM descriptor，假设稳态每帧各执行一列且 FC/GAP 已预热：

```text
groups_per_frame   = Σ ceil(Cout/M)
programs_per_frame = Σ ceil(Cout/M) * (N/2)
computes_per_frame = Σ ceil(Cout/M) * Hout
```

| 目标 | N64/M8 | N32/M4 |
|---|---:|---:|
| OC 组总数/帧 | 42 | 75 |
| global write 请求/帧 | 1,344 | 1,200 |
| Macro compute 请求/帧 | 167 | 302 |

这不是周期测量，也不含启动期跳过的 FC、等待、NFU、post-op、FE、DMA。compute 增加约 80.8%，编程请求减少约 10.7%；整机延迟不能由任一比例直接缩放。

### 9.3 实时目标及测量

目标 SYS25 MHz、PCM16 kHz、hop160 samples，平均每特征帧 250,000 SYS 周期预算。PCM 每个 sample 间隔为 1562.5 SYS 周期，测试必须处理非整数间隔而非持续向下取整。

验收要求：持续采样 deadline miss=0；稳态无不断增长的输入积压；真实结果每帧产生并满足长期 100 帧/s；FIFO/ring 峰值及有界背压均可解释。实测首输出、feature→logits、ring 最终写响应延迟、间隔 min/max 及各阶段周期。

保持原时间语义：第 100 帧首次 logits，0-based 帧 n≥216 时完整历史预热结束。首输出约 1.0192 s 是原 N64 参考，不要求新计算延迟机械等于旧值；必须报告采样/FE/计算/发布分别增加多少。STOP 不用未来补零伪造额外帧。

若实时目标失败，先按 gather、program、compute、post-op、NFU、FE 的周期归因，再选择独立优化或回到 N32/M8；不能降低检查精度、丢结果或改变输出节奏掩盖不足。

## 10. 验证矩阵与验收条件

| 层次 | 必测内容 | 退出条件 |
|---|---|---|
| schema/构建 | 两个受支持 profile、非法配置、生成一致性、依赖顺序、全链路端口宽度 | 无相关截断/扩展/越界告警；profile 实际一致 |
| engine 定向 | K1/K25/K31/K32 及合法编码的 K>32；Cout 小于4、等于4、12、20、32；多位置、负数、padding、跨权重行 | 独立 signed 点积/packet oracle 零差异；不兼容命令无 engine 副作用 |
| 编程映射 | 16 个 ICP，地址间隔18，低有效 mask，K/OC 补零，连续组切换 | 请求数量、地址、数据逐项匹配；row0 重写后无旧权重 |
| M4 分包 | Cout12 三组、尾组、参数索引、目标地址、last、输出计数 | 每个有效输出恰好一次，无 lane4..7 访问 |
| 数值边界 | A=-128、W=±127、ACC24→32 符号扩展、RNE tie、SSN、SiLU 和 residual 对齐 | 当前 ABI2 数值逐位不变 |
| 协议故障 | 权重/SPAD 延迟、ready 撤回、packet stall、Macro error、各在途阶段 abort、hard flush、无复位连续任务 | 无丢响应/重发/陈旧结果；completion 与 owner 正确 |
| finite 生产图 | 当前 69 descriptor 的真实 fixture，逐层/PRE_LUT/GAP/logits | 与原整数 golden 零差异；成功退休/计数正确 |
| 特征流 | 跨 n100、n216、state ring/GAP 回绕、随机有界背压、停止/重启 | 每列值、窗口身份、startup、generation 均正确 |
| PCM/SoC | I2S→CDC→FE→NPU→L2 ring；ring wrap、满队列、STOP/ABORT/quiesce/reclaim、finite/STR1 交替 | 同一 PCM 的结果逐位一致；资源/总线排空和错误隔离保持 |
| 实时性 | 至少 48,000 连续 PCM 及覆盖多次回绕的长流；固定 seed/背压同基线比较 | 0 sample deadline miss，0 结果丢失，长期吞吐达标 |
| 综合与实体集成 | 新宽度下资源、时序、实际 Macro wrapper、Liberty/LEF/netlist | 数字综合和物理签核分开报告，未知项明确未完成 |
| 恢复 | 新提交独立检出、恢复资产、重做最小定向与端到端检查 | 源/模型/fixture SHA 匹配且可复现 |

生产 Cout 都是四对齐仍需单独测尾部；合成单元场景必须先满足 descriptor 自身几何限制，不能把 decoder 拒绝误报成 engine 尾部覆盖。

独立参考从原始模型/激活计算，不使用同一待测 lane 重排代码生成 expected。checker 负例至少包含“故意重发 M4 高半包”或等效通道污染，以及权重尾部污染；只有确实命中数值/计数错误才算 checker 有效。

当前 `tb/v1/models/abi2_cim_macro_model.sv` 只存一套 M×N 权重并限制 compute row0，不能作为 18 行功能验证证明。本版可以保留其 row0 验证边界，但非零 row 写应明确拒绝或通过更完整的模型检查，不能接受后悄悄别名到 row0。

## 11. 分阶段实施与交付

| 阶段 | 工作及产物 | 退出条件 |
|---|---|---|
| P0 基线冻结 | 独立实施分支建议 `codex/kws-macro-n32-m4`；恢复 CAF1 资产，冻结原 N64/M8 源/fixture/结果，审计全部端口 | 基线可恢复，用户未提交内容受保护 |
| P1 profile 与准入 | schema、生成绑定、构建选择、硬件身份、工具/硬件 K 上限检查 | 两 profile 可识别，K>32 在目标构建明确拒绝 |
| P2 engine 与模型 | 改缓存/位宽/ICP，修复分包，适配功能模型和定向 TB | 第10节 engine/协议/数值检查通过 |
| P3 全层级连接 | finite、stream、PCM、SoC wrapper/adapter/peripheral chain，正式 filelist 和 runner | 所有相关 top 编译/展开通过，宽度一致；外部库阻断单独列出 |
| P4 生产数值 | finite69、特征流、PCM/SoC 场景及 checker 负例 | 独立 oracle 零差异，身份/生命周期正确 |
| P5 实时与资源 | 同条件 N64/M8 对照，阶段周期、请求量、FIFO/ring 峰值，数字综合/STA 与 RAM ledger | 实时要求通过，资源数据有来源；物理待办不冒充通过 |
| P6 版本与恢复 | 新版本记录、CHANGELOG/架构、release manifest、独立恢复；合格后选择产品默认 N32/M4 | 证据可恢复，旧版本不变；远端仅在用户授权后发布 |

P0–P6 为待实施清单，本次仅完成方案文档。功能回归可使用模型先行；实体 Macro 交付、完整 SoC 外部库兼容和物理签核分别设门，不把模型 PASS 等同于芯片可交付。

## 12. 工具入口与执行约定

现有可复用入口如下，具体 fixture、输出目录和 profile 参数须在实施阶段固定到新版本。新增 profile 参数在当前脚本中尚不存在，先实现再运行，不能把本节当作已可一键执行的完成脚本。

```powershell
# 现有 ABI/SoC 生成物一致性检查
python -B tools/abi2/gen_abi2.py --check
python -B tools/gen_kws_soc_abi.py --check

# 正式 SoC 清单审计：输出到本轮独立目录
python -B tools/audit_kws_soc_filelist.py --soc SoC/pulp_npu_v2 --output build/kws_macro_n32_m4_v1/soc_audit

# 新层级容量复核，先扩展脚本支持目标 profile
python -B tools/str1_ram_ledger.py --output build/kws_macro_n32_m4_v1/ram_ledger.json
```

相关现有 runner：`scripts/run_kws_causal_feature_validation.py`、`scripts/run_kws_stream_rtl.py`、`scripts/run_kws_stream_sta.py`、`scripts/run_abi2_cim_cancel_probe.py`；SoC 场景及 filelist 位于 `tb/v1/soc/`。沿用其真实测试入口并逐项核对 Macro 宽度，不照搬旧 source-bound report 中的期望哈希或周期。

每个运行保存：命令、工具版本、profile、seed/背压、开始/结束边沿定义、结果与失败原因、所用源码清单及 SHA、模型 image/manifest/ROM/fixture SHA。报告必须区分 PASS、FAIL、SKIP 和未执行，超时/编译失败不计作故障注入成功。

`build/kws_macro_n32_m4_v1/` 为建议新输出根；不同 attempt 单独子目录。交付前将必要 ignored 资产归档到新的 `releases/<version>/`，保留失败运行，不覆盖历史 release/tag，不清理用户未提交内容。

## 13. 风险、处理与最终完成定义

| 风险 | 处理 |
|---|---|
| 只改 engine 常量，外层仍接 512/192 bit | profile 统一生成，独立 top 与 SoC 链逐层宽度检查 |
| M4 仍发 HI 包、索引结果 lane4..7 | 编译期 M4 分支加定向 Cout12/20 用例，独立计数与数值 checker |
| K32/ICP15 边界或 cast 截断 | 分开 count/index 宽度，最后一对权重与激活定向检查 |
| 非对齐权重组、上一组尾部残留 | 保留 skip/scatter，K25 连续组和尾部污染检查 |
| profile 与模型不兼容直到执行中才发现 | 编译/发布报告、整程序 preflight 和 engine 三层校验 |
| M4 compute 增加造成持续流跟不上 | 阶段周期与长流 deadline/FIFO 测量；必要时另评 N32/M8 |
| 把旧 Macro 限制断言删除即称已支持 N32 | 功能模型、实体 wrapper、引脚/时序/物理资料各自验收 |
| 全 SoC 被原 fpnew/XSim 外部兼容问题阻断 | 保留失败；报告模块/子系统已通过范围，不宣称 CPU boot/整芯片通过 |
| 同时实施 V3 导致无法归因 | Macro 改配与删除 finite 两条版本链分别验收再集成 |

完成定义：目标 N32/M4 profile 的全部相关接口真实收窄，engine 分组/packet/数值正确，生产 finite 和 STR1 端到端检查通过，实时性有新实测，资源账本与源码一致，硬件 profile 可识别且模型准入正确，证据完成独立恢复。物理 Macro/完整芯片尚未完成的门禁必须保留其真实状态。

## 14. 本次文档核对记录

本次实际执行：读取版本账本、架构/计划与当前源码；解码 CAF1 ROM 得到 19 个 CIM descriptor 的 K/Cout/Hout；按公式核对 42→75 组、1344→1200 编程请求、167→302 compute 请求；计算来源 SHA；检查文档路径和 Git diff。未修改生产 RTL、模型或 ROM，未运行新 RTL 仿真、综合、STA 或物理测试。

| 编写时来源 | 工作区原始字节 SHA-256 |
|---|---|
| `rtl/v1/abi2/abi2_cim_dense_engine.sv` | `75bebe7cbca45f5c4e867b2e6966cf257bc87e1db9fef6899a809afa71aac2e7` |
| `generated/stream/kws_stream_caf1_schedule.svh` | `caedc0c2cb6ce82d1403b26a0c784dd8a0c27b8d844be961453866121e1b7a46` |
| `spec/abi2/kws_npu_abi2.json` | `a42ce535663699895b324ba24a35d9a6fe212e72b58b3fa4bae2bbc101c2995b` |

上述哈希只定位本方案所审阅的现状，不构成未来修改后 RTL 的验证证据。实施时从 P0 重新记录实际起点和新来源身份。
