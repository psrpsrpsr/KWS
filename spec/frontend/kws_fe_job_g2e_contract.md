# G2-E：单次 START 的本地 PCM→INT8 硬件任务

日期：2026-09-26。冻结模型 `hw_qat_e2e_w8a8/deploy_best.pth`，SHA256 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。

本合同扩展 [G2-D](kws_fe_log_g2d_contract.md)，不改变窗函数、FFT、POWER、Mel、log 或舍入公式。本地 top 不等于 AXI top；这里的 DONE 不代表外部 DDR 写回完成。

## 1. 模块边界

- `kws_fe_sequencer.sv`：五条描述符存储、全程序预检查、frame0～100 与 opcode1～5 循环、完成/取消/错误管理。
- `kws_fe_local_top.sv`：例化 sequencer、PCM/sample store 及已有五级算子；选择存储端口所有者、检查完整返回 tag、管理特征有效性。
- 复杂数 workspace、POWER、Mel、特征 SRAM 由外部本地同步存储服务提供。测试台使用真实 `kws_fe_sram_sp`，不是组合读数组来代替同步 SRAM。
- 各算子仍拥有自己的算术实例；没有实现与生产 NPU 或算子之间的物理乘法器共享。没有新增 AXI/CSR/DMA、硬件 checksum/watchdog，也没有修改原 NPU 接口。

流程：顺序装载 16,000 个 PCM16 → 配置五条描述符 → 一次 START → 全程序检查 → 每帧 FRAME_WIN / FFT / POWER / Mel / log → 101 帧、505 个算子退休 → 发布 4,040 字节特征。

## 2. 配置、PCM 与 START

所有 ready/valid 接口在上升沿同时为 1 时接受。只有 IDLE 可以接受配置/PCM/START。START 优先于同周期配置或 PCM：`cmd_valid_i=1` 时后两者 ready=0。忙及等待 DONE 接受时 START 不接受、不排队；发送方若保持 valid 到下一次 IDLE，会被视为新请求。

配置口：index0～4，每次写入完整 128-bit descriptor；没有 WSTRB。index5～7 的握手返回一周期 `cfg_error_o`，不修改 descriptor 或 loaded bitmap。reset 清 loaded bitmap；common flush 保留配置及 bitmap。

PCM 装载口仅在新 top 中增加有序规则，不改变原 sample-store 模块：

- addr0 是新一轮装载起点，可从任意装载进度重新开始，接受后计数为 1。
- 其后只接受数据写入到下一个期望地址，直到 addr15999；共 16,000 个合法写后 `pcm_complete_o=1`。
- 非顺序地址仍可接口握手，但产生一周期 `pcm_error_o`，不写 SRAM、不递增计数、不使完整数据失效。
- 完整 PCM 可复用多个任务，不要求每个 START 重装。
- reset 清完整性/进度；common flush 保留完整性/进度，且 PCM 内容不擦除。

START 必须满足：五条描述符均已装载、descriptor_count=5、frame_count=101、multiplier=1233805362、shift=47、PCM complete。否则 status3，发出任何算子之前拒绝。epoch 在 START 接受时锁存，后续不依赖变化中的命令输入；M/S 和几何只验证冻结值，算子本身使用固定 profile。

## 3. 描述符格式与验证

128-bit little-endian 软件编码与 `tools.kws_fe_contract.canonical_program()` 一致：

| bits | 字段 |
|---|---|
| 7:0 / 15:8 / 23:16 | opcode / profile / flags |
| 27:24 / 31:28 | src / dst |
| 47:32 / 63:48 | src_base / dst_base |
| 79:64 / 87:80 / 95:88 | count / table / param |
| 127:96 | reserved |

每条与下列 canonical 完整 128-bit 字比较，所有 profile=1、base=0、reserved=0。未列出的 flags/param=0。**不是通用可编程指令引擎**：不支持改变顺序、长度、地址、表或算式；任何一位不匹配都会拒绝。

| index | opcode | src→dst | count | table | flags / param |
|---|---|---|---:|---:|---|
| 0 | 1 FRAME_WIN | 0→1 | 480 | 1 | 0 / 0 |
| 1 | 2 FFT512 | 1→1 | 512 | 2 | 0 / 0 |
| 2 | 3 POWER | 1→2 | 257 | 0 | 0 / 0 |
| 3 | 4 MEL | 2→3 | 493 | 3 | 0 / 0 |
| 4 | 5 LOG/REQUANT | 3→4 | 40 | 4 | 1 / 1 |

五条先全部通过 FETCH/CHECK，才允许第一条算子发令。防止前四条已经写存储后才发现第五条非法。

最早时序（无 abort/阻塞）：E0 START；E1 FETCH descriptor0；E2 CHECK0；依次至 E9 FETCH4、E10 CHECK4；E11 算子0最早接受。每个算子完成应答后经过 ADVANCE，再向下一个算子发令；最后一个 LOG 完成应答被接受后进入 RESULT。未用组合直通完成跨算子的所有权切换。

`retired_o` 只统计成功退休算子，完整成功任务=505，不是帧数。返回 epoch/frame/opcode 必须匹配当前任务，不能只看 done。该计数每次 START 重新清零。

## 4. 本地存储服务

64-bit 数据、48-bit tag、单 outstanding 请求；每个读/写均需要响应，**写接受不能代替写响应退休**。服务必须在请求接受之后的周期提供响应（同步存储语义），并在响应未接受时保持数据/tag/error。

| bank | 容量 | 地址单位 | 用途 |
|---|---|---|---|
| 0 / 1 | 各 512×64 bit | 64-bit 字地址 | 复杂数 ping-pong，低32 real、高32 imag |
| 2 | 257×64 bit | 64-bit 字地址 | POWER |
| 3 | 40×64 bit | 64-bit 字地址 | Mel |
| 4 | 4040×8 bit | **字节地址** | INT8 特征，wdata[7:0]，高56位为零 |

FRAME_WIN 写 bank0；FFT 从 bank0 开始，在成功响应时锁存实际 result_bank 给 POWER；不是忽略 FFT 返回的 bank。LOG 输出地址=`40*frame+band`，为 time-major / WHC，而非 tensor 默认 band-major。

外层 tag=`{5'b0, opcode[2:0], child_tag[39:0]}`；FRAME 的 32-bit child tag 高位补零。请求接受时保存完整 48-bit tag；响应完整比较。错误 tag 不用于重新选择响应接收者，而是把错误交给仍持有端口的原算子，防止错误 owner 位导致响应无人接收。

只有外部存储和内部 sample-store 请求均已退休，才能接受 child DONE 并推进所有者。没有跨算子 outstanding。每个成功 frame 的外部读写响应数：FRAME512、FFT9216、POWER514、Mel533、LOG80，总计10,855；完整任务=1,096,355。内部 PCM/窗系数服务不计入该总数。

## 5. 取消、错误和发布

| status | 含义 |
|---|---|
| 0 | 完整 101 帧成功 |
| 1 | soft abort / 子算子取消 |
| 2 | 子算子错误，或返回 epoch/frame/opcode 不匹配 |
| 3 | 装载不完整、START 固定参数非法、canonical descriptor 非法 |

该编码是本地 FE 合同，不修改原 ABI2 CSR 错误码。

- soft abort 不撤回已展示的算子命令或存储请求；在 ISSUE 锁存取消，继续等待接受，在 WAIT_OP 等待子算子排空并完成。
- FETCH/CHECK/ADVANCE 无在途算子时可以直接取消。CHECK 同周期发现坏描述符与 abort，status3 优先；WAIT_OP 同周期子错误或身份不匹配与 abort，status2 优先。不是预先扫描所有未来错误。
- IDLE abort 不取消同周期新接受的 START；RESULT 的 late abort 不改变已完成结果。
- DONE 被背压时保持 status/epoch/retired；busy 保持到 DONE 接受，不能装载或改配置。
- `feature_valid_o` 从首个成功 DONE 周期起为 1，DONE 接受后仍保留。新的 START、任意接受的配置请求（包括非法 index）、合法 PCM 写、reset 或 flush 将其清除。失败/取消任务不发布有效特征。
- flush/reset 同时作用于 top、所有算子和**外部存储响应服务**，取消旧 token、不发布旧 DONE。flush 不擦内容，不回滚已接受写，但撤销特征有效性。
- 没有 watchdog。服务永久不接受请求/不返回响应时，soft abort 不保证有限周期完成；不能用单独 flush 控制器而让旧外部响应稍后重现。
- 失败任务可能留下部分写入；只有 feature_valid=1 的完整任务数据可以消费。后续成功任务将覆盖全部 4040 字节。

## 6. 验证映射与边界

| ID | 验证点 | 证据所在测试 |
|---|---|---|
| JE-01 | 完整程序预检查，所有 640 个单比特突变 | `kws_fe_sequencer_tb`，mock 算子 |
| JE-02 | 缺配置、五项 metadata/resource 拒绝、无算子发出 | sequencer TB |
| JE-03 | 五活动状态 abort、六非 IDLE 状态 flush、reset 后重装 | sequencer TB，后随 mock 完整任务 |
| JE-04 | 错 epoch/frame/opcode/status，与同时 abort 的优先级 | sequencer TB |
| JE-05 | 一次 START、101 帧、505 退休、全部中间 POWER/Mel 与特征输出 | `kws_fe_local_top_tb`，真实全部算子 |
| JE-06 | 最后写应答延迟32周期，禁止提前 DONE/feature_valid | local-top TB，每个成功任务 |
| JE-07 | 五种 opcode 下 abort、存储 error/错误 owner-tag，同步错误优先 | local-top TB，真实算子 drain |
| JE-08 | 顺序 PCM、未装满拒绝、忙时锁定、命令锁存、flush 保留、reset 清除 | local-top TB |
| JE-09 | 有界请求/响应背压、payload 稳定、单 outstanding、读写守恒和读回 | local-top TB |
| JE-10 | 改错 POWER、feature、program 或清零 counts 后必须失败 | runner 独立负例目录 |

本轮 standalone SystemVerilog 自检不是 UVM 覆盖率。640 个单比特突变不是任意多比特程序的形式证明。任务级真实回归使用零、随机、两条真实语音共四个不同 PCM；每 seed 五次完整成功，其中随机输入重复一次用于 reset 后恢复。完整 fixture 虽含12条音频，但不能宣称本轮全部12条均通过整任务 RTL。

当前 top 数值检查为 POWER、Mel、最终 INT8；Q20 log 的直接逐值检查沿用 G2-D，没有将未使用的 job_log fixture 计作本轮检查。AXI PCM DMA、8字节打包、外部写回 B 退休、与 NPU 联动分类和其 UVM 测试仍是下一阶段。
