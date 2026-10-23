# abi2_kws_axi_top 接口实现规格（Interface Spec）

规格修订：1.0，2026-10-21；适用项目：pulp_npu。本文件是NPU侧实现与SoC联调的接口合同；文件名保留以兼容现有项目入口。它不定义CU内部指令集或音频算法。

本文以 **NPU 顶层 `abi2_kws_axi_top`** 为说明对象，按 DMA 数据接口、NPU→SoC 控制接口、SoC→NPU 控制接口、I2S 数据接口分类。所有输入、输出方向均相对于 NPU 顶层；返回的 ready/响应仍归入发起该事务的接口类别。

## 版本范围与阅读约定

本规格中的“必须/不得”是实现与验收要求，“建议”是可替换的实现选择。下列内容分为三种证据级别：**现有SoC行为**表示已在RTL中实现；**NPU实现要求**表示后续NPU必须满足的接口责任；**集成待定项**表示本项目没有足够资料确定的应用参数，不能以猜测填入或对外宣称支持。前四节的端口表与第5～10节的协议、边界条件共同构成规格，不能只依据端口名实现。

实现范围：保留原CSR/core/DMA行为，在top内部接入CU和I2S接收后端，替换新增输出的绑0逻辑。SoC的任务邮箱、资源管理、访问保护、事件收集和控制桥继续复用。所有地址是字节地址，长度是字节数，除明确写“槽字/帧”外不采用其他单位。多字内存描述符按小端解释。

当前 `abi2_kws_axi_top` 保留 **85 个 v1 端口**，新增 **62 个 CU/I2S 端口**，共 **147 个真实端口**。

源码排列遵循v1格式：原有85个端口保留原顺序，62个v2新增端口统一追加在后，并按控制主口、backend能力、结果、任务、事件、停止/故障及I2S分组添加中文功能注释。

下文统一使用两种标记：

- **v1 已有**：原接口的名称、方向、位宽和计算/DMA/CSR 逻辑保留。
- **v2 新增**：本轮已加入 NPU top 并连接到 adapter 的真实端口。

【当前实现】当前仅完成接口层，CU 执行器和 NPU 内部 CDC FIFO 尚未实现。接口已经连通不等于后端功能已经可用；下表的任务和音频功能语义是后续后端接入需要履行的合同。

SYS 表示 `clk_i` 时钟域；SRC 表示新增 I2S 接收源时钟域。新增接口不规定 CU 内部指令集或 FIFO 实现方式。

| 分类 | v1 已有 | v2 新增 |
|---|---|---|
| DMA 数据接口 | 64 位地址、64 位数据、1 位 ID 的 AXI4 Master：`m_axi_*` | 保留原接口 |
| NPU→SoC 控制接口 | `irq_o`、`busy_o`、`phase_o` 状态反馈 | CU 发起的 32 位 AXI-Lite Master、backend 能力、任务结果 |
| SoC→NPU 控制接口 | 12 位地址、32 位数据的 AXI-Lite Slave：`s_axil_*` | 任务分发、事件、quiesce、abort 与 SoC 故障旁带 |
| I2S 数据接口 | 无 | 源时钟、32 位 PCM、valid/ready、channel、seq 及状态/接入声明 |

## 1. DMA 数据接口

### 1.1 v1 已有：AXI4 Master

NPU 通过此口从 SoC 存储器读取计算输入、写回计算结果。以下均为当前模块的真实端口，时钟域为 SYS。各通道仅在 `VALID && READY` 的上升沿完成传输；背压期间发起方保持有效载荷。AW、W、B、AR、R 是五个独立通道。

| 端口 | 方向 | 位宽 | 功能／当前输出值 |
|---|---|---|---|
| `m_axi_arid` | 输出 | 1 | 事务 ID；输出固定 0，返回 ID 应为 0 |
| `m_axi_araddr` | 输出 | 64 | 原生 64 位字节地址 |
| `m_axi_arlen` | 输出 | 8 | 突发拍数减 1 |
| `m_axi_arsize` | 输出 | 3 | 每拍字节数编码，输出固定 3（8 字节） |
| `m_axi_arburst` | 输出 | 2 | 突发类型，输出固定 01（INCR） |
| `m_axi_arlock` | 输出 | 1 | 输出固定 0 |
| `m_axi_arcache` | 输出 | 4 | 输出固定 0011 |
| `m_axi_arprot` | 输出 | 3 | 输出固定 000 |
| `m_axi_arqos` | 输出 | 4 | 输出固定 0000 |
| `m_axi_arvalid` | 输出 | 1 | 本通道载荷有效 |
| `m_axi_arready` | 输入 | 1 | 本通道接收方准备好 |
| `m_axi_rid` | 输入 | 1 | 事务 ID；输出固定 0，返回 ID 应为 0 |
| `m_axi_rdata` | 输入 | 64 | 64 位数据 |
| `m_axi_rresp` | 输入 | 2 | 2 位 AXI 响应；非 OKAY 触发 DMA 错误处理 |
| `m_axi_rlast` | 输入 | 1 | 该突发最后一拍 |
| `m_axi_rvalid` | 输入 | 1 | 本通道载荷有效 |
| `m_axi_rready` | 输出 | 1 | 本通道接收方准备好 |
| `m_axi_awid` | 输出 | 1 | 事务 ID；输出固定 0，返回 ID 应为 0 |
| `m_axi_awaddr` | 输出 | 64 | 原生 64 位字节地址 |
| `m_axi_awlen` | 输出 | 8 | 突发拍数减 1 |
| `m_axi_awsize` | 输出 | 3 | 每拍字节数编码，输出固定 3（8 字节） |
| `m_axi_awburst` | 输出 | 2 | 突发类型，输出固定 01（INCR） |
| `m_axi_awlock` | 输出 | 1 | 输出固定 0 |
| `m_axi_awcache` | 输出 | 4 | 输出固定 0011 |
| `m_axi_awprot` | 输出 | 3 | 输出固定 000 |
| `m_axi_awqos` | 输出 | 4 | 输出固定 0000 |
| `m_axi_awvalid` | 输出 | 1 | 本通道载荷有效 |
| `m_axi_awready` | 输入 | 1 | 本通道接收方准备好 |
| `m_axi_wdata` | 输出 | 64 | 64 位数据 |
| `m_axi_wstrb` | 输出 | 8 | 8 个字节写使能位 |
| `m_axi_wlast` | 输出 | 1 | 该突发最后一拍 |
| `m_axi_wvalid` | 输出 | 1 | 本通道载荷有效 |
| `m_axi_wready` | 输入 | 1 | 本通道接收方准备好 |
| `m_axi_bid` | 输入 | 1 | 事务 ID；输出固定 0，返回 ID 应为 0 |
| `m_axi_bresp` | 输入 | 2 | 2 位 AXI 响应；非 OKAY 触发 DMA 错误处理 |
| `m_axi_bvalid` | 输入 | 1 | 本通道载荷有效 |
| `m_axi_bready` | 输出 | 1 | 本通道接收方准备好 |

`abi2_axi_dma` 生成上述地址和属性，并检查返回 ID、响应及读 last。`m_axi_*` 的地址宽度是 **64 位**，ID 是 **1 位**。

## 2. NPU→SoC 控制接口

### 2.1 v1 已有：状态和中断反馈

这些端口均为输出、SYS 域，无 valid/ready 握手。

| 端口 | 位宽 | 功能 | 版本 |
|---|---|---|---|
| `irq_o` | 1 | 原 NPU CSR/执行路径的中断输出；与 v2 新任务邮箱中断区分 | v1 已有 |
| `busy_o` | 1 | `core_busy \|\| dma_busy`，原核计算或 DMA 忙 | v1 已有 |
| `phase_o` | 4 | `core_phase`，原核运行阶段；不是 I2S 生命周期状态 | v1 已有 |

v1 没有独立 CU→SoC 外设控制主口。DMA Master 用于数据搬运，不应把它当成新增 AXI-Lite 控制主口。

### 2.2 v2 新增：CU AXI-Lite Master

新增控制主口由 NPU 内部未来 CU 发起，访问 SoC 外设寄存器及资源管理页。NPU 顶层已添加下表端口，通过 adapter 连接 SoC。方向列均相对 NPU，所有信号为 SYS 域。

| NPU 顶层端口 | 方向 | 位宽 | adapter 对接位置 | 功能 |
|---|---|---|---|---|
| `cu_awvalid_o` | 输出 | 1 | `soc_ctrl.aw_valid` | 写地址有效 |
| `cu_awaddr_o` | 输出 | 32 | `soc_ctrl.aw_addr` | SoC 写地址 |
| `cu_awready_i` | 输入 | 1 | `soc_ctrl.aw_ready` | SoC 接受写地址 |
| `cu_wvalid_o` | 输出 | 1 | `soc_ctrl.w_valid` | 写数据有效 |
| `cu_wdata_o` | 输出 | 32 | `soc_ctrl.w_data` | 寄存器写数据 |
| `cu_wstrb_o` | 输出 | 4 | `soc_ctrl.w_strb` | 字节选通 |
| `cu_wready_i` | 输入 | 1 | `soc_ctrl.w_ready` | SoC 接受写数据 |
| `cu_bvalid_i` | 输入 | 1 | `soc_ctrl.b_valid` | 写响应有效 |
| `cu_bresp_i` | 输入 | 2 | `soc_ctrl.b_resp` | 写响应 |
| `cu_bready_o` | 输出 | 1 | `soc_ctrl.b_ready` | CU 接受写响应 |
| `cu_arvalid_o` | 输出 | 1 | `soc_ctrl.ar_valid` | 读地址有效 |
| `cu_araddr_o` | 输出 | 32 | `soc_ctrl.ar_addr` | SoC 读地址 |
| `cu_arready_i` | 输入 | 1 | `soc_ctrl.ar_ready` | SoC 接受读地址 |
| `cu_rvalid_i` | 输入 | 1 | `soc_ctrl.r_valid` | 读响应有效 |
| `cu_rdata_i` | 输入 | 32 | `soc_ctrl.r_data` | 读回数据 |
| `cu_rresp_i` | 输入 | 2 | `soc_ctrl.r_resp` | 读响应 |
| `cu_rready_o` | 输出 | 1 | `soc_ctrl.r_ready` | CU 接受读响应 |

AW 和 W 可独立握手，写操作须等 B 响应，读操作须等 R 响应。此主口地址 32 位，与原 `s_axil_*` 从口地址 12 位不同。

实际通路为：未来 CU → 新控制主口 → adapter 透传 → AXI-Lite/TCDM 桥 → SoC 地址分流与访问保护 → 外设。CPU/CU 来源身份来自物理主口；总线互连仲裁请求，guard 再按 owner/freeze 判断是否允许访问。NPU 不需要增加伪造 CPU 身份的字段。

### 2.3 v2 新增：backend 与结果

全部为 SYS 域。能力/idle 是电平声明；结果是整体 valid/ready 事务，NPU 在未被接受前保持全部结果字段。

| NPU 顶层端口 | 方向 | 位宽 | adapter 对接位置 | 功能 |
|---|---|---|---|---|
| `cu_idle_o` | 输出 | 1 | `backend_idle_o` | NPU/CU 内部工作已排空；应覆盖未来 FIFO 与消费任务，不能只表示 CU 指令空闲 |
| `cu_backend_ready_o` | 输出 | 1 | `backend_ready_o` | 后端可接受所支持任务 |
| `cu_backend_cap_o` | 输出 | 3 | `backend_cap_o` | 普通任务能力位图 |
| `cu_backend_audio_ready_o` | 输出 | 1 | `backend_audio_ready_o` | 有限音频任务后端可用 |
| `cu_backend_audio_cap_o` | 输出 | 32 | `backend_audio_cap_o` | 音频能力；当前 adapter 只保留 bit0，[31:1] 清零 |
| `cu_model_generation_o` | 输出 | 32 | `model_generation_o` | 当前模型 generation |
| `cu_result_valid_o` | 输出 | 1 | `result_valid_o` | 结果有效 |
| `cu_result_ready_i` | 输入 | 1 | `result_ready_i` | SoC 接受结果 |
| `cu_result_seq_o` | 输出 | 32 | `result_seq_o` | 结果对应任务序号 |
| `cu_result_id_o` | 输出 | 32 | `result_id_o` | 任务 ID |
| `cu_result_error_o` | 输出 | 32 | `result_error_o` | 错误码 |
| `cu_result_bytes_o` | 输出 | 32 | `result_bytes_o` | 输出字节数 |
| `cu_result_fault_addr_o` | 输出 | 64 | `result_fault_addr_o` | 故障地址 |

`cu_result_valid_o && cu_result_ready_i` 表示结果被接收；结果返回不等于所有资源已经自动归还，仍须满足 SoC 的排空与任务生命周期条件。普通 `busy_o` 只覆盖 v1 core/DMA，不能直接代替新增的 `cu_idle_o`。

## 3. SoC→NPU 控制接口

### 3.1 v1 已有：AXI-Lite Slave

CPU 经 SoC 的 NPU CSR 窗口访问原 NPU 配置和状态。外层将 SoC 地址的低 12 位送入下表端口；本模块接口覆盖 4 KiB 字节偏移空间，实际合法项由 CSR 译码决定，不表示每个偏移均可使用。数据 32 位，时钟域 SYS。

| 端口 | 方向 | 位宽 | 功能 |
|---|---|---|---|
| `s_axil_awaddr` | 输入 | 12 | CSR 写地址 |
| `s_axil_awprot` | 输入 | 3 | AXI 保护属性；当前协议适配器不据此鉴权 |
| `s_axil_awvalid` | 输入 | 1 | 写地址有效 |
| `s_axil_awready` | 输出 | 1 | 接受写地址 |
| `s_axil_wdata` | 输入 | 32 | CSR 写数据 |
| `s_axil_wstrb` | 输入 | 4 | 字节写选通 |
| `s_axil_wvalid` | 输入 | 1 | 写数据有效 |
| `s_axil_wready` | 输出 | 1 | 接受写数据 |
| `s_axil_bresp` | 输出 | 2 | 写响应 |
| `s_axil_bvalid` | 输出 | 1 | 写响应有效 |
| `s_axil_bready` | 输入 | 1 | SoC 接受写响应 |
| `s_axil_araddr` | 输入 | 12 | CSR 读地址 |
| `s_axil_arprot` | 输入 | 3 | AXI 保护属性；当前协议适配器不据此鉴权 |
| `s_axil_arvalid` | 输入 | 1 | 读地址有效 |
| `s_axil_arready` | 输出 | 1 | 接受读地址 |
| `s_axil_rdata` | 输出 | 32 | CSR 读数据 |
| `s_axil_rresp` | 输出 | 2 | 读响应 |
| `s_axil_rvalid` | 输出 | 1 | 读响应有效 |
| `s_axil_rready` | 输入 | 1 | SoC 接受读响应 |

AW/W 分别接收后才能形成写请求；读写响应均遵守 valid/ready。`abi2_axil_adapter` 把总线请求转换为内部配置请求，再交给 CSR/描述符配置逻辑；CPU 通过原 CSR 的启动操作触发原计算任务，随后可读取状态或接收 `irq_o`。这里说明的是原核控制接口，并不自动启动尚未实现的 CU。

### 3.2 v2 新增：任务分发

当前 v2 的新任务先由 CPU 配置 SoC APB 邮箱，再通过下表旁带交给未来 CU。此路径与原 `s_axil_*` CSR 路径并存。全部为 SYS 域，`cu_task_valid_i && cu_task_ready_o` 接受一次任务；正常等待期间SoC保持任务字段，但quiesce或SoC故障可在握手前撤回valid，CPU abort也可取消未分发任务。取消和同拍优先级见第6节。

| NPU 顶层端口 | 方向 | 位宽 | adapter 对接位置 | 功能 |
|---|---|---|---|---|
| `cu_task_active_i` | 输入 | 1 | `task_active_i` | 任务生命周期有效电平，不是接收脉冲 |
| `cu_task_valid_i` | 输入 | 1 | `task_valid_i` | 待分发任务有效 |
| `cu_task_ready_o` | 输出 | 1 | `task_ready_o` | NPU/CU 可接受任务 |
| `cu_task_seq_i` | 输入 | 32 | `task_seq_i` | 任务序号，与 I2S stream seq 独立 |
| `cu_task_id_i` | 输入 | 32 | `task_id_i` | 任务 ID |
| `cu_task_input_addr_i` | 输入 | 64 | `task_input_addr_i` | 输入地址 |
| `cu_task_output_addr_i` | 输入 | 64 | `task_output_addr_i` | 输出地址 |
| `cu_task_input_bytes_i` | 输入 | 32 | `task_input_bytes_i` | 输入字节数 |
| `cu_task_output_capacity_i` | 输入 | 32 | `task_output_capacity_i` | 输出容量 |
| `cu_task_resource_mask_i` | 输入 | 32 | `task_resource_mask_i` | 资源掩码 |
| `cu_task_flags_i` | 输入 | 32 | `task_flags_i` | 任务标志 |
| `cu_task_generation_i` | 输入 | 32 | `task_generation_i` | 模型 generation |
| `cu_task_audio_valid_i` | 输入 | 1 | `task_audio_valid_i` | 音频扩展有效，随 task 握手，不单独握手 |
| `cu_task_audio_desc_addr_i` | 输入 | 64 | `task_audio_desc_addr_i` | 音频描述符地址 |
| `cu_task_audio_desc_bytes_i` | 输入 | 32 | `task_audio_desc_bytes_i` | 音频描述符字节数 |

这些字段描述任务，不在顶层接口中规定 CU 的微指令格式，也不直接变成 DMA 请求。音频旁带在外层 `NPU_AUDIO_TASK_ENABLE=0` 时屏蔽；不能把仅打开接口参数解释为后端已有音频算法。

### 3.3 v2 新增：事件、停止与故障

全部为 SYS 域。事件使用 valid/ready；quiesce、abort 使用请求/确认电平。两类协议不能混用。

| NPU 顶层端口 | 方向 | 位宽 | adapter 对接位置 | 功能 |
|---|---|---|---|---|
| `cu_evt_valid_i` | 输入 | 1 | `soc_evt_valid_i` | SoC 事件有效 |
| `cu_evt_ready_o` | 输出 | 1 | `soc_evt_ready_o` | CU 接受事件 |
| `cu_evt_id_i` | 输入 | 8 | `soc_evt_id_i` | 事件编号；背压时与 valid 一同保持 |
| `cu_quiesce_req_i` | 输入 | 1 | `quiesce_req_i` | 停止新工作并排空的请求 |
| `cu_quiesce_ack_o` | 输出 | 1 | `quiesce_ack_o` | NPU/CU 完成要求的排空确认 |
| `cu_abort_req_i` | 输入 | 1 | `abort_req_i` | 任务中止请求 |
| `cu_abort_ack_o` | 输出 | 1 | `abort_ack_o` | 任务中止确认 |
| `cu_soc_fault_i` | 输入 | 1 | `soc_fault_i` | SoC 聚合任务故障通知 |

已呈现的 AXI 事务和有效数据不能因普通 STOP/quiesce/abort 直接撤销。确认返回前，NPU必须停止新业务并处理自身FIFO、计算及在途事务；ack与result是不同握手，具体完成条件见第7节。SoC 还会结合外层 DMA/控制通路 idle 等条件判断能否归还所有权。

## 4. I2S 数据接口

### 4.1 v1 状态

v1 的 `abi2_kws_axi_top` **没有 I2S 输入端口**，输入数据经原 AXI DMA 读取。不能把 SoC 已有 I2S 外设视为 NPU 已有直接音频接口。

### 4.2 v2 新增：并行 PCM 接收端

SoC 已完成 I2S 串行采样，向 NPU 输出完整并行槽字。NPU 顶层已添加下表端口，供未来 NPU 内部 CDC FIFO 接入；NPU 不需要在此接口重复接收串行 SCK/WS/SD 引脚。

| NPU 顶层端口 | 方向 | 位宽 | adapter 对接位置 | 功能／时钟域 |
|---|---|---|---|---|
| `i2s_clk_i` | 输入 | 1 | `soc_i2s_clk_i` | SRC 源时钟，直接作为 FIFO 写时钟；可能在停止排空后停钟 |
| `i2s_data_i` | 输入 | 32 | `soc_i2s_data_i` | 完整 PCM 槽字，SRC；未缩位、重采样或特征提取 |
| `i2s_valid_i` | 输入 | 1 | `soc_i2s_valid_i` | 当前完整字有效，SRC |
| `i2s_ready_o` | 输出 | 1 | `soc_i2s_ready_o` | NPU FIFO 写侧可接受，SRC，不能使用读域 ready |
| `i2s_channel_i` | 输入 | 1 | `soc_i2s_channel_i` | SRC；0 左槽、1 右槽 |
| `i2s_seq_i` | 输入 | 32 | `soc_i2s_seq_i` | SRC；本次成功 START 的流序号 |
| `i2s_active_i` | 输入 | 1 | `soc_i2s_active_i` | SYS；SoC direct 生命周期有效，包括 STOP 排空阶段 |
| `i2s_fault_i` | 输入 | 1 | `soc_i2s_fault_i` | SYS；本次 direct 采集故障 |
| `i2s_attached_o` | 输出 | 1 | `i2s_attached_o` | SYS；实际接入且可以履行接口合同的声明，不是 FIFO 空位标志 |

`i2s_attached_o` 现在固定由 NPU top 提供，经 adapter 同名输出到 SoC 的 available 逻辑。它不能取代 `i2s_ready_o`；当前 top 输出为0，SoC 不会把尚未实现的 FIFO 识别为可用。

在 `posedge i2s_clk_i` 且 `i2s_valid_i && i2s_ready_o` 时接收一字。FIFO 应将 `{i2s_seq_i[31:0], i2s_channel_i, i2s_data_i[31:0]}` 作为 **65 位原子条目**写入，读侧同时取出数据与元信息。valid/ready 不计入 65 位载荷。active/fault 属于 SYS 域，不能直接当作 SRC 同步信号；若在其他域使用，需另做状态跨域处理。

I2S direct 绕过 SoC 原 RX CDC FIFO/uDMA/L2；有限窗采集仍走原路径，两者互斥。SoC 不再为 direct 增加 CDC FIFO，由 NPU 内部承担跨域。当前 NPU 顶层已收到 I2S 输入，但内部 FIFO 尚未实现且 ready=0，所以不能宣称打开 SoC 参数就能开始识别。

`valid && !ready` 时，SoC 保持 data/channel/seq；STOP、接入声明撤回不能撤销已经有效的字。麦克风不能被反压，保持寄存器未释放而下一完整字到达时会故障停止。NPU FIFO 已接受但未消费的数据仍属于 NPU 的排空责任：`i2s_active_i=0` 不能代替 `cu_idle_o` 或 quiesce 确认。

外层启用要求 `NPU_CU_ENABLE=1`、`NPU_I2S_STREAM_ENABLE=1`、I2S 实例存在和 attached 有效；默认关闭，当前仅实例0可用。这些是 SoC/adapter 的配置条件，**不是当前 `abi2_kws_axi_top` 的参数**。原 SoC 顶层的外部 ready/attached 输入已经移除；当前由 NPU top 的安全默认值保持未就绪。这些 enable 参数仅控制功能是否开放，不用于选择另一套 CU/FIFO 来源。

新增 FIFO 的两侧复位及同步释放应由 NPU 接入实现明确处理；当前无单独 I2S FIFO 复位端口，不应将 SYS 复位直接等同于 SRC 已完成同步释放。正常 STOP 必须排空，不能以复位清空 FIFO 代替。

## 当前实现与后续实现责任

NPU top 现有 147 个真实端口，其中 85 个继承 v1、62 个为 v2 新增。CU AXI-Lite、任务/事件/结果与排空旁带、I2S 数据及 ready/attached 均固定连接到这个 top。adapter 不再接受外部 CU/FIFO 返回信号，SoC 外层也不再导出另一套 CU/I2S 消费端口。

原 AXI DMA 和 AXI-Lite CSR 地址宽度仍分别为 64 位、12 位。CU/FIFO 后续实现时，应在 NPU top 内用实际后端输出替换新增接口的安全赋0，不得在其外侧并联第二个驱动，也不能仅把 ready/attached 改为1而没有真实消费者。

## 5. 共同协议、复位与能力声明

### 5.1 时钟与采样规则

**COM-01**：除`i2s_clk_i/data_i/channel_i/seq_i/valid_i/ready_o`这一SRC接口组外，所有新CU接口及`i2s_active_i/fault_i/attached_o`均使用SYS域。事务在各自时钟上升沿采样；不能在SYS域直接采样SRC的多位载荷。

**COM-02**：AXI和result的发送方一旦拉高valid，在握手前必须保持valid和全部载荷；不能等待ready才决定是否产生valid。接收方只在`valid && ready`时锁存一次。事件同理；task是可取消的邮箱分发接口，例外见6.2。无效周期的载荷不得被消费者解释为新事务。

**COM-03**：新增逻辑必须服从低有效`rst_ni`。复位使请求valid、结果valid、任务/事件ready、I2S ready、能力/就绪、idle、ack和attached为0；地址、数据、序号、错误记录复位为0。解除复位后，允许真实空闲后端将idle置1，允许已初始化后端声明能力。复位值0不表示初始化结束后idle仍须为0。

SYS释放必须满足系统复位时序；NPU内部异步FIFO必须实现SRC和读域各自的安全释放与指针同步，禁止仅用SYS释放状态判断SRC已就绪。硬复位必须覆盖相关事务两端；局部NPU复位可能丢失已经接受的AXI或I2S数据，不能作为正常停止手段。`flush_i`当前固定0；本规格不新增通过flush清理CU/FIFO的快捷协议。

### 5.2 复位后的外部可观察状态

| 状态 | NPU必须做到 |
|---|---|
| 复位/初始化 | 不发总线请求，不接task/event/PCM，不发result或ack；能力未就绪保持0 |
| 已初始化且空闲 | 无残留事务、FIFO或执行工作时`cu_idle_o=1`；实际可用能力才可置位 |
| task握手之后 | 原子锁存任务，撤销接收下一任务的ready，开始产生后端工作时idle为0 |
| 执行中 | 仅操作已获得的资源，消费相关事件，保留任务seq/id，不改当前模型版本 |
| 停止/故障处理中 | 停止新业务；完成已呈现事务、停止源端、处理FIFO和计算；不因超时直接报idle |
| 结果交付后 | 处理完后端全部工作才可置idle；等待`task_active`下降后释放该任务上下文 |

表中状态是接口可观察行为，不要求NPU采用特定FSM、微指令或实现结构。

### 5.3 backend能力的精确定义

**CAP-01**：`cu_backend_ready_o`表示普通任务执行路径、模型/程序及必要内部资源已就绪；不是task握手，也不是永久常量。`cu_backend_cap_o[0]`表示支持当前单任务张量合同：4040字节输入、16字节结果。bit1当前SoC不公开、不得用作连续音频能力，NPU输出0。bit2表示后端能够管理外设任务资源，包括CLAIM、事件、停止和RELEASE；只具备一次计算能力而不能管理外设时必须为0。

**CAP-02**：`cu_backend_audio_cap_o[0]`表示支持本规格6.4的完整有限音频任务；[31:1]输出0，adapter也会清零这些位。`cu_backend_audio_ready_o`仅在音频前处理、模型、后处理、消息输出与描述符profile都可用时置1。SoC会再与音频参数、I2S存在性及UART/I2S受支持情况取交集；NPU不能只因FIFO接通就声明音频ready。

**CAP-03**：`cu_model_generation_o`是NPU提供的32位模型/执行配置代次，邮箱在接受CPU START时锁存并返回`cu_task_generation_i`。它不是模型ID、task seq，也不自动等于原CSR的program generation。实现必须明确两者的映射；建议由后端维护统一代次，在模型/程序/前处理绑定改变时更新。任务active期间保持当前代次和对应配置不变；ready撤回不能取消已接受任务。若任务握手时发现代次不匹配，必须按错误结果结束，不能使用另一代模型继续计算。

**CAP-04**：idle、backend ready与task ready分别表示“已排空”“具备运行条件”“本拍可接收任务”。idle不得简单取`!cu_task_active_i`，否则SoC等idle发布完成、NPU等active下降的环路会死锁。NPU应在初始化完成、实际无工作时使idle有效，以便邮箱通过首次START的排空检查。模型未装载时可以idle=1而backend ready=0。

## 6. SoC→NPU任务合同与结果合同

### 6.1 接收字段及合法范围

**TASK-01**：当前邮箱最多一个活动任务。CPU经管理页提交，邮箱验证成功后递增32位seq并保存快照；CU只在task握手沿认领任务，不从参数变化推断新任务。NPU必须原子保存全部普通字段及音频字段，不得后续反复读取top输入来代替本地快照。

| 字段/组合 | 现有SoC接受条件与NPU责任 |
|---|---|
| seq/id | seq由邮箱每次成功START加1，32位自然回绕；id由CPU给出，允许重复。结果必须同时匹配seq和id |
| input_bytes | 固定4040；这是模型张量A的长度，不是I2S PCM长度 |
| output_capacity | 至少16；成功结果B固定16字节，不能因capacity较大就输出任意长度 |
| input/output地址 | 64位接口，高32位必须0；8字节对齐，各完整检查范围位于第1.2节某一L2段内，地址加长度不得溢出 |
| A/B重叠 | SoC检查A的4040字节与B的实际16字节不重叠；NPU不得写出声明容量，也不得破坏其他软件分配区 |
| flags | 当前必须0；不能用保留位私自选择continuous、音频格式或新任务类型 |
| resource_mask | 高16位0；低16位必须受平台支持并已OFFER/reserved。非零资源要求backend cap bit2；尚未CLAIM，task握手本身不授予owner |
| audio_valid=0 | 普通张量任务；忽略无效音频旁带，不读取音频描述符；CPU在启用音频扩展的构建中须将音频描述符staging清0 |
| audio_valid=1 | 固定有限音频任务；资源集合必须包含UART bit0和I2S bit4，即至少包含0x0011；描述符长度128、地址16字节对齐、高32位0 |
| 音频描述符范围 | 同一合法L2段内，不与A4040或实际B16重叠；SoC只检查外层指针/长度，内容验证由NPU负责 |

资源bit映射固定为UART0、QSPI1、I2C2、SDIO3、I2S4、CPI5、Hyper6、Filter7、GPIO8、APB timer9、advanced timer10；其余保留。存在不等于支持CU接管，NPU必须读取SUPPORTED并检查返回结果，不能因mask字段有16位就访问全部资源。

### 6.2 任务等待、取消与同拍条件

**TASK-02**：正常背压时任务字段保持。`cu_quiesce_req_i`或`cu_soc_fault_i`有效会组合屏蔽SoC的task_valid；CPU在未分发时ABORT也会取消pending task。NPU不得要求任务valid一旦出现就永不撤回；在握手前没有任何执行或资源副作用。

**TASK-03**：CPU ABORT写入与task握手恰好同拍时，邮箱可能先把该任务视为已分发，随后经`cu_abort_req_i`要求CU中止。NPU必须记录这次真实握手并响应后续abort，不能猜测CPU同拍写了什么而丢掉任务。若quiesce/fault已经令valid=0则不接收。未接收的任务不产生NPU结果，邮箱自行生成取消候选。

**TASK-04**：接收任务后，NPU只为该seq/id产生一次result；`task_active`在result握手后仍可能为1，直到SoC最终发布完成。这段时间不能重复执行、重复回报，也不能等待active=0才置idle。任务ready可以在无任务时预先置1，但接收后应禁止第二份任务，直至该上下文已退休且active下降。

### 6.3 普通张量任务的外部行为

**TASK-05**：A在原NPU启动前必须准备完成；CPU提交完成不等于音频前处理已生成A。复用原CSR执行时，CU通过自己的AXI-Lite主口访问原NPU页`0x10000000`；它不能直接并联驱动现有CSR寄存器。关键启动字段如下：

| 原NPU页偏移 | 用法 |
|---|---|
| 0x018/0x01c | INPUT地址低/高32位 |
| 0x020/0x024 | OUTPUT地址低/高32位 |
| 0x028 | JOB_ID；本规格建议使用已锁存task_id |
| 0x004 CONTROL | 单独写1=START、2=ABORT、4=清状态；不要合并这些命令 |
| 0x008 STATUS | bit0 busy、bit1 done、bit2 error、bit4 model_valid、bit5 aborting、bit7 program_compatible、bit8 program_valid |
| 0x00c、0x05c/0x060 | 原执行错误状态及故障地址 |

模型/权重/程序须先按原v1 ABI有效装载并发布；本规格不重新定义它们的二进制格式。普通任务运行时保持该配置不变。START的B响应必须成功；之后检查真实done/error，不能将START写完成或busy短暂为0当作计算完成。成功要求B16写回已结束且原执行没有错误。若NPU用内部调度接口替代CSR回环，必须维持相同的启动排他性、完成/错误和DMA排空语义，不允许同一任务通过两种路径各启动一次。

### 6.4 128字节有限音频描述符

**AUD-01**：NPU在启动采集前读取整个描述符并形成内部快照。可通过CU AXI-Lite逐个32位字读L2；不必为此新增top端口。CPU从提交到完成ACK期间不得更改描述符、模型及相关缓冲；硬件没有对L2建立通用内存锁。

| 偏移 | 字段 | NPU必须验证/解释 |
|---|---|---|
| 0x00 | MAGIC | 0x41554431，只是格式标志，不是认证 |
| 0x04 | VERSION_BYTES | 0x00010080，即版本1、128字节 |
| 0x08 | RX_PROFILE | 1=RX_P0；当前只支持SoC内部时钟、普通I2S、SD0、MSB first、左右各32位槽 |
| 0x0c | SAMPLE_RATE_HZ | LR帧率Hz，必须与实际时钟配置及后端profile相符，禁止默默近似 |
| 0x10 | FRAME_COUNT | 非零LR帧数；有效PCM字节数=8×帧数，宽位乘法检查溢出及uDMA SIZE容量 |
| 0x14 | PCM_FORMAT_ID | 必须命中已实现的有效位、符号、槽选择及缩放合同 |
| 0x18/0x1c | RAW_LO/HI | R缓冲字节物理地址，高32位0 |
| 0x20 | RAW_CAPACITY | 至少容纳8×帧数；整块分配范围合法 |
| 0x24 | FRONTEND_ID | 命中已实现的前处理、量化和模型输入布局 |
| 0x28/0x2c | MESSAGE_LO/HI | P消息缓冲物理地址，高32位0 |
| 0x30 | MESSAGE_CAPACITY | 足以容纳实际输出消息，写前检查上限 |
| 0x34 | MESSAGE_FORMAT_ID | 命中已实现的输出编码/帧格式 |
| 0x38 | LABEL_MAP_GENERATION | 与当前模型输出类别顺序一致 |
| 0x3c～0x7c | 17个保留字 | 必须全部0；禁止用作连续窗/环形队列隐含参数 |

R至少4字节对齐，有限RX SIZE必须为非零8字节倍数且符合实际`TRANS_SIZE`；若由64位DMA访问某缓冲，还须满足8字节对齐。NPU须验证R/A/B/P/描述符分配范围不重叠、位于合法L2、容量和加法不溢出。Mailbox未读取这些内容，不能省略NPU侧检查。

**AUD-02**：本profile顺序为：校验描述符与代次 → CLAIM所需资源 → 订阅事件 → 有限I2S RX写入R → 检查真实写回完成 → 前处理R生成A4040 → 原NPU计算写B16 → 将类别/标签编码到P → UART发送P → 停止、排空、RELEASE → result。B16是当前模型的12个logit字节和4个填充零，不是文本；成功result_bytes仍为16，不填PCM长度或UART消息长度。

**AUD-03**：PCM_FORMAT_ID、FRONTEND_ID、MESSAGE_FORMAT_ID、采样率集合及标签表没有在现有RTL中给出完整产品取值。NPU实现方必须交付明确的接受值表和位精确参考向量；未知ID必须返回非零错误，不能自行假设MFCC/Mel、某声道或某个缩放系数。该表未冻结前音频ready必须为0；普通张量功能可以独立实现并声明能力。

有限音频任务还须按以下寄存器顺序操作。设I2S页为P（见8.3），UART页`U=0x1a102080`。每笔写均WSTRB=0xf并等待成功B响应；所有寄存器中的SADDR均为相对`0x1c000000`的L2字节偏移，不是物理地址，也不右移成字地址。

| 阶段 | 操作/完成判断 |
|---|---|
| P0准备 | CPU在OFFER前完成pad和合法P0配置；CU在owner成立且外设空闲时可以使用8.3列出的合法配置值，实际分频必须匹配SAMPLE_RATE_HZ |
| RX参数 | 写`P+0x00=R-0x1c000000`、`P+0x04=8×FRAME_COUNT` |
| 有限ARM | 最后写`P+0x08=0x14`，同时要求无旧RX enable/pending、TX完全空闲 |
| RX完成 | 消费RX事件并读`P+0x38`：bit0 busy、bit1 stopped、bit2 complete、bit3 cancelled、bit4 fault、bit5 idle。正常窗口要求complete=1且cancelled/fault=0，不能只见stopped就读取R |
| RX写回核对 | `P+0x3c` accepted与`P+0x40` committed单位为32位字；正常完整窗应为2×FRAME_COUNT。中止/错误时不得等待不可能再达到的成功计数 |
| 生成P | 等A/B真实计算完成，生成实际消息字节，核对message_capacity；所有P写入响应退休后再启动TX |
| UART格式 | `U+0x24` SETUP由通信profile配置；既有8N1仿真值0x00030106只是分频示例，不是产品波特率承诺 |
| UART发送 | 写`U+0x10=P消息地址-0x1c000000`、`U+0x14=实际消息字节数`，最后`U+0x18=0x10`启用单次TX；长度必须符合实际uDMA SIZE宽度 |
| UART结束 | 消费TX DMA事件1；`U+0x20`状态bit0为TX busy、bit1为RX busy。串行busy为0仍不替代整个资源FIFO/CDC/在途状态，最终通过资源管理RELEASE完成确认 |

有限RX与direct使用不同启动方式，不能同时写finite ARM和STREAM_START。UART TX只发送已经完成编码的P消息，不从result旁带自动取标签。

### 6.5 result记录与最终完成

**RES-01**：result整组字段在SYS域作为一个不可拆分事务。发送时回填收到的seq/id；成功`error=0, bytes=16, fault_addr=0`，失败`error!=0, bytes=0`，有确定故障地址时填写，否则为0。发送方背压期间保持全部字段，握手后不得为同一任务重复发送。

**RES-02**：SoC会吸收过期/不匹配的结果以避免发送端永久卡住，同时记协议诊断，但它不会完成当前任务。NPU不能利用这一行为探测当前任务号。成功但bytes不等于16会被转成错误14。任意非零后端错误都会使最终bytes为0；SoC故障优先覆盖为16，abort/quiesce覆盖为12。

**RES-03**：result握手只保存候选。最终发布还要求控制桥idle、DMA guard idle、backend idle、原NPU不busy、CU guard idle、任务相关事件排空，以及任务资源不再归CU且freeze清零。没有“完成发布ack”专用端口；NPU通过task_active下降得知生命周期结束，CPU通过管理页结果/IRQ读取并ACK。

**RES-04**：现有SoC错误码为1非法模式、2忙、3结果未读、4非法长度、5非法地址、6非法资源、7后端未就绪、12中止、14协议、15静止条件不满足、16SoC故障。1～7/15主要是提交拒绝，不会因此产生一份有效task。为便于新NPU实现互通，本规格新增NPU侧错误分配如下；这是待实现的输出编码，SoC按非零32位值保存，无需改变邮箱译码：

| NPU后端错误值 | 含义 |
|---|---|
| 0x80000001 | 不支持的描述符格式/profile/保留字段 |
| 0x80000002 | 缓冲范围、容量、重叠或描述符语义非法 |
| 0x80000003 | 模型、前处理或标签代次不匹配 |
| 0x80000004 | CU控制访问失败或无法确认副作用 |
| 0x80000005 | 采集/FIFO完整性错误 |
| 0x80000006 | 原NPU计算/DMA失败 |
| 0x80000007 | 结果格式化或输出失败 |
| 0x80000008 | 后端内部进度超时；不代表已排空 |

一个错误result可以先交付，随后继续安全排空；不能为了最终完成而强制解除硬件隔离。后端诊断记录应保留详细子错误，直到任务退休，避免只靠这个一级编码丢失定位信息。

## 7. CU AXI-Lite、事件与资源生命周期

### 7.1 控制主口事务约束

**BUS-01**：本规格要求首版CU采用保守的单笔访问策略：一笔写的AW/W各完成一次且B已接收，或一笔读AR/R已完成后，才开始下一笔访问。SoC桥实际可分别缓存AW/W/AR，并对完整读写轮转，但NPU不应依赖未在此规格承诺的深度或读写全序。AW和W可以任意先后到达，必须分别记录握手；两者都发出后也不能省略B响应。

**BUS-02**：地址必须4字节对齐。APB外设和原NPU CSR写必须`WSTRB=0xf`；L2允许按4个字节lane选通。`WSTRB=0`在当前桥是无下游副作用的写空操作（非隔离状态返回OKAY），不得作为资源命令或可用性探测。AWPROT/ARPROT由adapter固定0。不能通过WDATA中的字段伪装CPU来源。

| CU地址范围 | 当前通路允许的基本类别；仍需guard和目标译码通过 |
|---|---|
| 0x1c000000～0x1c08ffff | L2读写；缓冲分配和段边界按任务合同检查 |
| 0x1a000000～0x1a03ffff | ROM只读 |
| 0x1a100000～0x1a3fffff | APB候选窗口；CU只获明确支持的外设/管理页权限，不是整段任意可写 |
| 0x10000000～0x10000fff | 原NPU CSR页 |

**BUS-03**：`BRESP/RRESP=00`才算访问成功；桥的未对齐/非法strobe返回10，范围未映射返回11，下游拒绝或返回超时返回10。CU必须消费错误响应，停止依赖该访问的新业务并记录错误；写可能已产生副作用，禁止自动重试START/CLAIM等命令。SoC还可能同时拉高cu_soc_fault。

**BUS-04**：桥默认只对TCDM已获grant后的响应等待计数，65535周期超时后进入粘滞隔离。未获grant及AW/W缺半笔不受该计数保证；不得声称每笔AXI一定在65535周期内返回。CU自有watchdog只能触发故障处理，不能撤回已呈现VALID或把等待中的写视为不存在。隔离后可能仍有已缓存事务不能完成，需要覆盖两端的系统复位恢复；NPU不得虚报idle/ack以强行回收。

### 7.2 必须支持的资源操作

管理页基址`M=0x1a107000`，以下均4字节访问。NPU不能写CPU专属AUTHORIZE/OFFER/RECLAIM或任务START；它们由CPU物理入口执行。

| M内偏移 | CU用法 |
|---|---|
| 0x004/0x008 | 读取PRESENT/SUPPORTED；检查资源存在与当前可接管能力 |
| 0x080/0x084 | 写CLAIM/RELEASE，WDATA为低16位资源集合，高16位0；集合非零 |
| 0x088 | GRANT，当前CU owner位图 |
| 0x08c/0x090 | CU_RESULT/CU_SEQ，管理操作结果及命令序号 |
| 0x100+16×r | 资源r的owner：0无、1 CPU、2 CU |
| 0x104+16×r | bit0 freeze、bit1 peripheral idle、bit2 fault、bit3 reserved |
| 0x108/0x10c+16×r | guard busy / event pending，均bit0 |
| 0x420/0x424 | CU外设时钟SET/CLR，值是PER_ID对应的位图，不是资源逻辑mask |
| 0x428/0x42c | 时钟值/时钟ACK，须按实际掩码检查 |

**OWN-01**：CPU先AUTHORIZE再OFFER；OFFER完成仅进入reserved。NPU收到task后，读旧CU_SEQ，写CLAIM，检查B、CU_SEQ递增一次、CU_RESULT=0以及GRANT包含整个集合，再配置外设。RELEASE同样要检查序号和最终结果：0成功、1排空中、2非法集合、3未授权、4条件忙/未准备、5非owner、6排空超时。管理器忙时APB可返回错误，不应假定会无限等待ready；即使命令最终拒绝也要核对序号/结果。

**OWN-02**：RELEASE完成后资源无人持有，不自动恢复CPU owner。CPU RECLAIM成功才归CPU。总线仲裁只调度合法事务；task握手、总线grant、I2S停止、result握手均不能替代owner切换。

**OWN-03**：freeze期间禁止重新配置/START；当前owner允许I2S `+0x48=1`完整字STOP，以及UART RX/TX CFG `+0x08/+0x18=0x40`安全清理。仅特定无副作用状态读被允许，不能把整个外设页读访问都视为合法。global pad/FLL等由CPU准备，CU没有全局任意配置权。

### 7.3 事件订阅、消费与排空

事件收集器复位后subscription为0。`cu_evt_ready_o=1`不会自动打开订阅。

| M内偏移 | 协议 |
|---|---|
| 0x200 EVENT_INDEX | 写事件号0～159 |
| 0x204 EVENT_STATUS | bit[7:0]待消费计数、bit8 overflow、bit9 subscribed、bit10 supported |
| 0x208 EVENT_COMMAND | 写1订阅、2取消订阅、4清空计数/溢出；必须one-hot，完整字写 |
| 0x20c EVENT_RESULT | bit0=命令错误；同时检查AXI响应 |

**EVT-01**：只对已由CU拥有且受支持的资源订阅；freeze后不能新订阅。UART事件0=RX DMA、1=TX DMA、2=RX字符、3=错误；I2S RX=`4×PER_ID_I2S`、TX=`4×PER_ID_I2S+1`。默认I2C=0/I2S=1时I2S事件12/13；I2C=1时16/17。事件ID不是资源bit编号；UART字符/错误事件是否产生仍取决于对应配置，受管UART不开放RX polling/字符IRQ模式，不把整个事件组都解释为TX完成。

**EVT-02**：valid/id在背压期间保持；每次握手消费该ID的一次计数，重复同ID是多个事件，不能去重丢弃。计数8位饱和，下一到达导致overflow故障；轮转会影响不同事件交付顺序，不能把序号先后当作真实发生时间。事件不带task seq，必须通过owner、订阅和任务前后的排空避免跨任务混淆。

**EVT-03**：先CLAIM、再订阅、后启动外设。STOP/RELEASE过程中继续接收必要事件；取消订阅不等于清除计数，提前取消后直接等RELEASE可能死锁。优先停源并消费至pending为0，再取消订阅和释放。异常清空只能在freeze、源已idle、该ID没有已呈现输出时进行；不得丢弃已valid未握手的事件。

**EVT-04**：I2S有限RX事件以真实写回完成为依据；UART DMA事件不等于最后串行位已输出。I2S direct绕过uDMA，不产生逐PCM字的RX DMA完成事件，必须根据直接数据握手和STREAM状态工作。原NPU完成也不是自动从本CU事件收集器送入，应读取原CSR或使用保留语义的内部完成信号。

### 7.4 quiesce、abort、故障与无死锁条件

**STOP-01**：abort针对已分发任务；quiesce是后端停止和排空要求，可能由CPU活动任务回收产生；soc_fault是SoC错误通知。NPU要停止新的业务动作，仍须补齐已发AW/W的另一半、接收B/R、继续处理已valid的I2S字和事件。正常取消可以停止算法，但不能丢失总线协议状态。

**STOP-02**：`cu_abort_ack_o`只在abort_req仍有效且NPU已确认该任务不会继续产生新业务副作用、已有操作已安全处理后置1，保持到请求撤回；撤回后的下一SYS沿清0。`cu_quiesce_ack_o`同理，在后端停止与内部排空条件成立后确认。两种ack彼此不能直接短接，也不能用task_active下降来生成；二者同时请求时可以在各自条件成立后同时确认。

**STOP-03**：abort ack不是result。已分发任务中止后仍须交付匹配seq/id的错误result；仅返回ack会使邮箱缺少候选而不能完成。未分发取消由邮箱生成候选，NPU不补发结果。SoC当前最终发布公式没有单独要求abort_seen，因此NPU更不能利用result已收就跳过本地停止责任。

**STOP-04**：`cu_idle_o=1`必须证明：没有待发/已呈现AXI请求、半笔写或未收响应；无未处理PCM/FIFO条目、前后处理/计算或内部写回；无待发送的任务result；不再有当前任务新业务待执行。已经发送并被接受的result记录可保留，等待task_active下降不算执行工作。对可取消计算，后端可以将已接收数据有记录地标为本次失败并消费/退休，不能清FIFO指针伪装排空或返回成功。

**STOP-05**：资源owner本身不是NPU内部工作。CPU RECLAIM时，资源管理器要先取得后端停止确认才会清owner/freeze，因此NPU的ack/idle不得等待owner已交还CPU、任务active清零或最终完成IRQ。正常CU主动RELEASE需要完成的AXI操作应先完成，再置idle。CPU回收已在进行时不要再发互相竞争的RELEASE；停止并确认，让SoC管理器完成回收。

**STOP-06**：SoC只有在`quiesce_req && backend_idle`时才关闭CU桥的新请求入口。后端仍忙时可以完成必要的STOP、状态轮询等清理访问，但仍受freeze权限约束。一旦报告idle并ack，不得再冒出必须发出的清理事务。错误导致桥隔离或永久背压时不能承诺有限时间内完成；保持故障隔离并由系统恢复。

时序示例，箭头表示协议因果而非固定周期延迟：

```mermaid
sequenceDiagram
  participant CPU
  participant MB as SoC任务邮箱
  participant CU as NPU后端
  participant RM as 资源管理器
  CPU->>RM: AUTHORIZE/OFFER，等reserved
  CPU->>MB: START
  MB->>CU: task_valid与快照
  CU->>MB: task_ready（该沿接收）
  CU->>RM: CLAIM，确认成功
  CU->>CU: 采集/计算/输出
  CU->>RM: STOP与RELEASE，排空事件/外设
  CU->>MB: result_valid，等待ready接受
  CU->>MB: backend idle（不等待active下降）
  MB->>CPU: 所有完成条件满足后IRQ/结果
  MB->>CU: task_active下降
  CPU->>RM: RECLAIM取得资源
```

该图是正常顺序；RTL允许result先作为候选接收，再完成RELEASE和排空，不能据此提前发布CPU完成。

## 8. I2S直接接收与CDC实现合同

### 8.1 数据格式、序号和FIFO责任

**PCM-01**：此口是SoC解串后的32位原始槽字，不是AXI-Stream，也没有TLAST。`i2s_channel_i=0/1`分别表示左/右槽，正常START从完整左帧开始，然后按握手交付顺序交替。两个槽不表示两条SD输入线。有效采样位数、符号扩展、有效声道及量化由PCM_FORMAT profile规定；接口层必须保留完整32位，不自行截取高16位或转换成模型输入。

**PCM-02**：FIFO写条件恰为`i2s_valid_i && i2s_ready_o`。原子载荷排列固定为`entry[64:33]=seq[31:0]`、`entry[32]=channel`、`entry[31:0]=data`。read侧不得将数据与跨域单独采样的seq/channel重新拼接。FIFO不得满写、空读；内部消费握手和状态必须在各自域实现。SYS输出的backend idle/ack需等待真实读侧/消费者退休状态，不能用异步组合比较指针。

**PCM-03**：seq是SoC每次成功STREAM_START递增的流代次，第一次正常启动为1，32位自然回绕；它不是样本编号、task seq或连续窗编号，同一流所有条目seq相同。拒绝START不递增。NPU对新代次重新建立窗口边界，不将前一代残留拼入新窗。重启前必须处理完前代条目；如果接收到不符合预期的seq/channel，记录本次采集失败并进入停止处理，不能悄悄继续成功任务。

**PCM-04**：SoC只有一个完整字保持槽，不能无限吸收背压。valid=1且ready=0时data/channel/seq保持；新的完整字到达而保持槽未释放将产生sticky fault并停止新采样，原valid字仍待接收。ready=0不能停止麦克风。NPU FIFO深度必须根据最大连续处理停顿和长期吞吐设计：若LR采样率为Fs，每秒输入2×Fs个槽字，最低缓冲估算为`ceil(2×Fs×最长停顿秒数)+跨域/流水余量`，还须计入停顿前已有占用。长期消费率不足输入率时任何有限FIFO都会溢出，不能用增深FIFO宣称解决。

### 8.2 attached与停钟启动

**PCM-05**：`i2s_attached_o`是SYS域接收端存在且能履约的能力声明，不等于FIFO当前不满。复位时0；接收硬件和复位策略已准备好后可置1，正常满/背压不得反复撤回attached。未实现FIFO保持0。异常撤回attached会使SoC停止采集，但NPU仍须接收已呈现字，不能用attached门控ready把排空永久堵住。

**PCM-06**：SRC时钟可能在START前和STOP排空后停止。禁止形成“等SRC运行/释放复位才attached，SoC又等attached才START”的死锁。NPU可以先在SYS声明接收硬件已经准备好，并在源时钟到来后完成SRC复位同步；该方案必须证明在SoC最早可能交付完整字前能够接收或在一个保持槽耗尽前释放背压。若所选FIFO需要另一种初始化时钟序列，必须与SoC集成方落实，不能仅靠本spec假定时钟一直运行。

**PCM-07**：正常STOP不清空FIFO、不重置指针；NPU读域继续消费已接受数据，即使SRC已经停钟。异步FIFO所用指针、标志和复位跨域结构需通过CDC分析及仿真验证；不能将SYS的active/fault接到SRC同步使能或直接用它们异步改写存储指针。

### 8.3 direct启动、停止的总线序列

设`P=0x1a102080 + 0x80×PER_ID_I2S`，当前配置`PER_ID_I2S=3+N_I2C`。默认I2C=0时P为`0x1a102200`。资源仍固定bit4，事件号和时钟位图则按PER_ID派生。

| P内偏移 | CU访问与语义 |
|---|---|
| 0x20 CLKCFG | 使用合法内部clock0；既有P0示例0x01000001，实际帧率须由时钟profile确认 |
| 0x24 SLV_SETUP | P0示例0x80001f00，SD0普通I2S、32位槽；CPU须先建立受支持配置才能OFFER/CLAIM |
| 0x48 STOP | 全字写1，finite/direct共用；不撤回已经有效的完整字 |
| 0x50 STREAM_START | 全字写1；仅CU受管、RX_P0合法、整个I2S空闲、available=1时接受 |
| 0x54 STREAM_STATUS | bit0 active、bit1 fault、bit2 !active、bit3 available |
| 0x58 STREAM_COUNT | 停止排空后冻结的成功交付槽字数，32位饱和；运行中不能用于逐窗计数 |
| 0x5c STREAM_SEQ | 成功START的流代次 |

**PCM-08**：CPU先准备pad/时钟/P0、授权并OFFER；CU取得I2S owner，检查available和实际时钟ACK，保存旧SEQ，写START并检查B响应及SEQ=旧值+1。direct不配置RX SADDR/SIZE，不写finite ARM `RX_CFG=0x14`。配置错误、busy、freeze、未attached均不能启动。finite与direct不能同时运行。

**PCM-09**：正常结束由CU写STOP，或CPU回收使SoC冻结/请求停止。NPU继续接收挂起字；SoC停止生产、完成冻结计数握手与停钟后active下降。NPU再把其内部FIFO/算法/结果处理排空，最后满足idle/ack；两阶段不能合并成“active=0即NPU完成”。不等待active上升才准备接收，valid/ready是SRC唯一逐字接收条件。

**PCM-10**：没有每流TLAST或end握手。正常停止时可结合SYS的active下降、稳定COUNT/SEQ和本地读侧处理计数确认尾部；CDC状态延迟必须包含在判断里。COUNT饱和后不能进行精确总数比较；长时间连续运行应使用更宽的本地计数和seq，不把32位饱和视为回绕。STOP或故障时允许最后一帧仅剩完整左槽；截断的尾部不能被标成完整成功窗。无论正常或失败，已valid字须握手，FIFO已接受字须有明确消费/退休结果。

### 8.4 direct通路与持续识别任务ABI的边界

**PCM-11**：当前SoC实现“持续PCM传输”，但邮箱的audio_valid仅表示128字节描述符的有限任务，flags仍必须0，audio_cap bit1被屏蔽。不得把direct数据通路已连接解释成已有“连续任务命令”，也不得对每个窗口重复发送同一task的result。一个邮箱task只有一个最终result；逐窗标签可走已授权UART或另行约定的数据缓冲协议。

**PCM-12**：若不使用邮箱活动任务而由CU自行长期持有I2S，当前资源管理器只有在`task_active=1`的CPU RECLAIM过程中才等待task_stop_ack。无活动task时回收不保证NPU FIFO/计算已经排空。因此当前合同禁止把“无活动task的direct + CPU可随时回收”当作完整安全的持续识别产品流程。可先验证PCM接口和由CU主动STOP/处理全部内部数据后RELEASE的受控流程；要支持CPU随时取消持续识别，须另行冻结持续任务ABI或扩展回收条件。

这不是NPU侧通过常量idle/ack可以修补的问题。持续任务的启动来源、结束条件、窗口大小/步长、逐窗输出、异常处理和回收绑定均属于第9节集成待定项；不得挪用保留字段让两端语义不一致。

## 9. 实现交付边界与模块对应

| 本规格接口组 | SoC端真实模块 | NPU侧实现责任 |
|---|---|---|
| task/audio/result/backend | `soc_task_mailbox`，在`soc_interconnect_wrap`实例化 | 任务快照接收、能力与代次、一次执行/一次结果 |
| CU AXI-Lite | `npu_soc_ctrl_bridge` → `soc_access_guard` → 原互连 | 独立AW/W处理、响应退休、合法配置访问及错误处理 |
| owner/stop/quiesce | `soc_resource_mgr`、`soc_resource_apb`及wrapper组合条件 | 获权后使用、停止并真实确认、不等待owner清除才ack |
| event | `npu_event_collector` | 订阅、逐次接收、处理积压，不把事件当作所有排空完成 |
| I2S数据 | `i2s_rx_lifecycle` → `udma_i2s_top`及SoC层级 → adapter | SRC接收、65位CDC FIFO、序号/声道保护、SYS消费和尾部处理 |
| 原计算与DMA | 原`abi2_kws_csr/core/axi_dma`及adapter DMA guard | 保留v1语义，确保同一任务不被重复启动，不绕过地址/所有权保护 |

NPU侧实现必须交付端口映射、复位释放说明、能力位生成条件、实际错误编码、算法/缓冲的退出条件、时钟/吞吐预算，以及第10节测试证据。可以分模块实现，但本规格不规定CU内部ISA、FIFO宏型号或FSM编码。

以下产品参数尚不能从当前资料推导，必须由NPU实现方与平台方共同确定；在确定前对应能力保持不就绪：

| 集成待定项 | 所影响的能力 | 交付时必须明确 |
|---|---|---|
| 模型/程序与generation关联 | 普通及音频任务 | 实际装载版本、代次更新与稳定规则、参考输入输出 |
| PCM有效位、声道与采样率 | 音频前处理 | 具体PCM_FORMAT_ID表、时钟来源/分频可实现值 |
| 前处理与量化 | 生成A4040 | FRONTEND_ID、窗长、步长、输出布局和位精确算法 |
| 类别和消息格式 | UART识别结果 | LABEL_MAP_GENERATION、MESSAGE_FORMAT_ID、最大消息长度及示例字节流 |
| FIFO/计算吞吐 | direct持续输入 | 最坏处理停顿、深度、CDC延迟、启动准备时间、允许背压上限 |
| 持续任务控制ABI | CPU可取消的持续识别 | 版本化命令、任务生命周期绑定、逐窗输出与退出/回收规则 |

这些待定项不妨碍实现task/AXI/event/停止协议和FIFO传输。它们阻止的是对未验证应用能力的声明，不能以接口仿真通过代替真实识别验证。

## 10. 实现验收与源码溯源

### 10.1 必须通过的协议测试

| 测试ID | 刺激/检查 | 通过条件 |
|---|---|---|
| T01 端口/复位 | 对照147端口；异步复位、SYS/SRC不同相位释放、SRC暂时停钟 | 无X驱动、无复位期握手、无伪ready/attached/ack，最终合法进入空闲 |
| T02 首次提交 | 模型未就绪→已就绪→CPU START | 未就绪拒绝；初始化后idle=1允许合法START，不发生ready/idle循环等待 |
| T03 task背压与取消 | 延迟task_ready；未握手时CPU abort/quiesce/fault | 快照正确；取消任务不执行、不产生NPU结果 |
| T04 同拍中止 | task握手同拍CPU ABORT | CU记录任务并响应后续abort，恰好一次错误result，无遗留执行 |
| T05 总线拆分 | AW先/W先/同拍、各通道随机背压、R/B延迟 | 每通道只握手一次，载荷稳定，无缺半笔写、无过早完成 |
| T06 总线失败 | 非对齐/部分外设写/无权限/迟到响应/响应超时 | 正确处理非OKAY和SoC fault；不重试副作用命令，不伪造idle恢复 |
| T07 task字段 | 长度、flags、地址、容量、资源、generation、seq回绕 | 拒绝/报错符合合同，结果匹配seq/id，不能执行错误代次 |
| T08 result背压 | 候选早到、错误seq/id、重复结果、成功bytes非16 | 载荷保持；每task仅一次有效结果；最终完成等待真实排空 |
| T09 事件 | 不订阅/订阅后、同ID多次、背压、取消订阅、满255 | 不丢计数/重复事件；overflow失败；释放前pending真实清空 |
| T10 所有权 | CPU违规配置、CLAIM失败、RELEASE排空、CPU回收 | CPU/CU不能越过owner；ack不等待owner/task_active而形成死锁 |
| T11 中止收尾 | 计算中、半笔AXI中、FIFO非空、result未收时abort/quiesce | 所有已呈现事务处理完；错误result与停止确认均可完成 |
| T12 I2S CDC | 非同源时钟、相位扫描、连续LR数据、随机背压 | 原子65位，无错序/重复/丢已握手字；channel和seq一致 |
| T13 I2S停流 | valid阻塞时STOP/attached撤回；SRC停止而读侧尚有数据 | 原valid保持并被接收，FIFO安全处理，不用active代替idle |
| T14 I2S溢出/重启 | 消费率不足、下一完整字冲突、短暂停顿、换seq | 触发失败且不伪报成功；恢复遵守隔离/复位条件，新流不混入旧字 |
| T15 音频描述符 | 全字段合法/非法、保留位、范围溢出、缓冲重叠 | 启动外设前完成内容校验，不访问非法范围 |
| T16 音频应用 | 已冻结profile的PCM→A→B→UART消息 | 位精确比对A4040、B16及消息内容；不是用预制消息代替算法 |
| T17 参数构建 | CU/audio/stream关闭、无I2S、默认/有I2C | 能力门控正确、无误启动；地址/事件号随配置正确派生 |
| T18 无活动task回收 | 独立direct运行且NPU仍有FIFO数据时CPU回收 | 揭示8.4的当前限制；持续任务ABI/回收扩展未完成前不得作为支持场景签核 |

需要同时检查有限进度与安全性：正常有界背压下最终能完成；永久背压/故障隔离时保持安全，不以“测试没结束”诱导逻辑强行清空。性能、CDC、综合和板级结果必须分别记录，不能从功能仿真推定。

### 10.2 当前证据与本规格的关系

现有top/adapter的5028项测试验证的是接口映射、参数屏蔽与安全绑0，部分测试使用force注入top输出；它们不证明本规格要求的CU、FIFO或算法已经实现。完整SoC展开/复位检查也不代替T02～T18。本文是后续NPU实现与验收合同，不修改当前RTL，不把提出的NPU要求标记为已完成。

### 10.3 源码依据与修改边界

以下路径均相对正式源码`npu/v2/pulp_npu_v2`，可以独立定位实际合同，不依赖其他说明文档：

| 文件 | 重点逻辑 |
|---|---|
| `rtl/pulpissimo/working_dir/npu_v1/rtl/v1/abi2_axi/abi2_kws_axi_top.sv` | 147端口、原CSR/core/DMA集成、新增输出绑0 |
| 同目录`abi2_kws_pulp_adapter.sv` | 命名映射、静态功能门控、audio cap bit0掩码、源域I2S直连 |
| `rtl/pulp_soc/rtl/pulp_soc/soc_interconnect_wrap.sv` | 邮箱接线、drain_done/resources_released、quiesce门控、故障汇总、I2S available |
| `rtl/pulp_soc/rtl/pulp_soc/autonomy/soc_task_mailbox.sv` | reject_c、dispatch_c、result_match_c、publish_c、音频快照及取消优先级 |
| 同autonomy目录`npu_soc_ctrl_bridge.v` | AW/W/AR缓存、local_reject/noop、响应与隔离状态 |
| 同autonomy目录`soc_resource_mgr.v`、`soc_resource_apb.v` | 管理命令、owner/reserved/freeze、任务回收条件、寄存器与序号 |
| 同autonomy目录`soc_access_guard.v` | 来源身份、CU白名单、freeze STOP/RO例外 |
| 同autonomy目录`npu_event_collector.v` | subscription、计数、轮转输出、overflow和清理限制 |
| `rtl/udma_i2s/rtl/i2s_rx_lifecycle.sv`、`udma_i2s_top.sv` | SRC保持槽、channel/seq、direct寄存器、停止与冻结计数 |
| `rtl/pulp_io/src/udma_cfg_pkg.sv` | 实例数、PER_ID及事件号派生 |
| NPU同目录`abi2_kws_csr.sv`、`abi2_axi_dma.sv`、`abi2_axil_adapter.sv` | 原计算启动/完成、64位DMA、12位CSR接口 |

源码绑定清单与本次文档检查存放于项目`npu/v2/interface_spec_review`。规格冲突处理原则：现有RTL行为与本规格的“NPU实现要求”分开评估；若实现要求需要改变SoC ABI，必须显式升级合同和对应代码，不能仅修改注释或把保留字段赋予新含义。


## 附录：v1 已有公共、调试与计算宏接口

以下均已存在于 v1，不属于 v2 新增；为完整覆盖顶层端口而单列。Macro-CIM 是计算宏边界，不是 SoC 外设控制总线。

### A. 公共时钟、复位与恢复

| 端口 | 方向 | 位宽 | 功能 |
|---|---|---|---|
| `clk_i` | 输入 | 1 | 原 CSR、DMA、计算核、trace 和 macro 协议的 SYS 时钟 |
| `rst_ni` | 输入 | 1 | 原逻辑低有效复位 |
| `flush_i` | 输入 | 1 | 原公共恢复域的 flush，可清除原协议适配器和 core 状态；当前 PULP adapter 固定接0 |

`flush_i` 可能取消协议状态，只能按整个恢复域的合同使用，不能直接接成普通 CU STOP、abort 或 I2S 停止信号。v2 正常排空协议与 v1 flush 的语义不同。

### B. trace 观测端口（v1 已有）

均为 SYS 输出，无 ready/反压。`trace_exec_write_valid_o` 受 debug_trace_enable 限定；它们不是任务结果或 I2S 接收握手。

| 端口 | 位宽/类型 | 语义 |
|---|---|---|
| `trace_exec_write_valid_o` | 1 | 原核执行写trace有效；原核还由debug_trace_enable限定 |
| `trace_descriptor_index_o` | `abi2_runtime_pkg::abi2_desc_index_t`，当前7 | 描述符索引；类型宽度为max(1,clog2(DESCRIPTOR_COUNT_MAX))，当前上限96 |
| `trace_buffer_o` | `kws_npu_abi2_pkg::abi2_buffer_e`，2 | 原核buffer选择枚举 |
| `trace_lane_valid_o` | `SPAD_BANK_COUNT`，当前4 | 各SPAD lane的写有效位 |
| `trace_addr_o` | `[SPAD_BANK_COUNT][13]`，当前52 | 各lane的13位地址，保持打包二维含义 |
| `trace_data_o` | `[SPAD_BANK_COUNT][8]`，当前32 | 各lane的8位数据 |

### C. Macro-CIM 端口（v1 已有）

均以 SYS 为时序基准，遵守原计算宏的启动/结果与编程请求/完成协议，不属于 AXI valid/ready 通道。

| 端口 | 方向 | 位宽 | 发起者/语义 |
|---|---|---|---|
| `macro_cim_en_o` | 输出 | 1 | NPU计算启动脉冲，当前引擎在compute_ready有效的启动窗口发出 |
| `macro_cim_row_addr_o` | 输出 | 5 | NPU计算行地址；当前冻结引擎固定0 |
| `macro_xin_o` | 输出 | 512 | NPU计算输入向量 |
| `macro_wsignd_cfg_o` | 输出 | 1 | NPU权重符号配置；当前固定1 |
| `macro_reuse_count_cfg_o` | 输出 | 8 | NPU复用次数配置；当前固定0 |
| `macro_compute_ready_i` | 输入 | 1 | 宏声明计算启动窗口可用，限定启动脉冲 |
| `macro_acc_out_i` | 输入 | 192 | 宏返回累加结果，与acc_valid关联 |
| `macro_acc_valid_i` | 输入 | 1 | 宏累加结果有效；无独立result-ready端口 |
| `macro_global_rw_en_o` | 输出 | 1 | NPU编程请求脉冲；引擎先等待global_ready |
| `macro_global_rw_mode_o` | 输出 | 1 | 宏编程读写模式；当前引擎固定1 |
| `macro_global_row_addr_o` | 输出 | 10 | NPU编程行地址 |
| `macro_global_wdata_o` | 输出 | 128 | NPU编程数据 |
| `macro_global_bwen_o` | 输出 | 16 | 宏字节写使能，低有效；当前编程写全部字节，固定0 |
| `macro_global_ready_i` | 输入 | 1 | 宏可接受编程请求 |
| `macro_global_done_i` | 输入 | 1 | 宏报告编程完成 |
| `macro_err_valid_i` | 输入 | 1 | 宏错误有效 |
| `macro_err_code_i` | 输入 | 4 | 与err_valid关联的宏错误码 |

