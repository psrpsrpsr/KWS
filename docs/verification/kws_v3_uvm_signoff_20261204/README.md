# KWS V3 STR1 标准化 UVM 1.2 重构、补洞 Pattern、32-Seed CRV 与 `+cover=sbceft` 全库合并覆盖率收口报告

- **日期**：2026-12-05
- **验证分支**：`codex/kws-v3-uvm-signoff-r1`（基于 `409770c` 合流 `B-01~B-05` + `d141908` Flash/PER/UART，并同步对齐 `a7a9a61` `VQ04/PQ04` 模型配置与适配器白名单）
- **仿真平台**：实验室 Linux LSF 集群（`bsub -q normal`，计算节点 `asicskl21/22/23/31/32/33/34`），QuestaSim-64 `2021.4_2` + 内置预编译 `UVM-1.2`
- **服务器实测归档目录**：`/share/home/xxypro/xyxue/Members/srpeng/kws_v3_uvm_signoff_20261204`
- **机器可读总账**：`campaign_ledger.json` · `v3_vplan_traceability_20261205.json` · `../kws_v3_codecov_waivers_20261204.json`

---

## 1. 标准化 KWS V3 STR1 UVM 1.2 架构（严格分离 Component 树与 Object 数据）

针对遗留 `tb/v1/abi2_uvm/` 仍绑定旧 `N64/M8` 有限模式顶层且缺少 `uvm_env` 容器与 RAL 的缺口，在 `tb/v3/str1_uvm/` 建成完整面向生产 `rtl/kws/soc/abi2_kws_axi_top.sv`（`N32/M4`、`STR1 ABI 1.2`）的 UVM 1.2 环境：

### 1.1 Instantiated `uvm_component` 层次树（仅含 `uvm_component` 派生类）

```text
uvm_test_top                          [component: kws_v3_base_test 派生测试]
└── env                               [component: kws_v3_str1_env extends uvm_env]
    ├── axil_agent                    [component: abi2_uvm_axil_agent]
    │   ├── seqr / drv / mon          [components]
    ├── l2_mem_agent                  [component: kws_v3_l2_reactive_agent]
    │   ├── drv (reactive AXI4 + consumer) / mon (16B STR1 record extractor)
    ├── cu_agent                      [component: kws_v3_cu_agent]
    │   ├── seqr / drv (task + reactive RM/I2S slave) / mon
    ├── per_gate_agent                [component: kws_v3_per_gate_agent]
    │   ├── drv (4-phase CLOSED/OPENING/OPEN/CLOSING) / mon
    ├── i2s_agent                     [component: kws_v3_i2s_agent]
    │   ├── seqr / drv (async i2s_clk + fault/tag corrupt) / mon
    ├── macro_agent                   [component: kws_v3_macro_agent]
    │   ├── seqr / drv (random ready stalls + B-01/delayed err) / mon
    ├── vseqr                         [component: kws_v3_virtual_sequencer]
    ├── session_collector             [component: kws_v3_session_collector]
    ├── stream_ref_model              [component: kws_v3_stream_ref_model]
    ├── ring_scoreboard               [component: kws_v3_ring_scoreboard extends uvm_scoreboard]
    ├── protocol_checker              [component: kws_v3_protocol_checker]
    └── cov_collector                 [component: kws_v3_coverage_collector]
```

### 1.2 `uvm_object` / HDL Construct 严格隔离
- **配置与 RAL 对象（`uvm_object`）**：`kws_v3_env_cfg` 及 6 套 Agent cfg、由 `tools/gen_kws_v3_uvm_ral.py` 从 `spec/soc/kws_stream_soc_v1.json` 自动生成的 `kws_v3_csr_reg_block` 与 `kws_v3_axil_reg_adapter`。
- **只读黄金容器与事务对象（`uvm_object` / `uvm_sequence_item`）**：`kws_v3_stream_fixture_obj`（兼容 `VB31` 稠密流与 `VQ04` 229 条稀疏流）、`abi2_uvm_byte_memory`、`kws_v3_str1_req_txn`、`kws_v3_ring_record_txn`、`kws_v3_session_summary_txn`。
- **独立预言机与负向自证**：`stream_ref_model` 仅依据被接收的架构请求与只读冻结 Golden 产生期望流；`ring_scoreboard` 通过独立类型化 `uvm_analysis_imp_*` 接收期望/实际双流并深拷贝配对，强校验 `total_checks > 0` 与 `pending == 0`。负向自检 `kws_v3_sb_neg_selftest` 故意篡改 1 字节 A8 Logit，精确捕获 `SB_REC_LOGIT`（`uvm_errors=1`, `caught_sb_rec_logit=true`）。

---

## 2. 本轮新增与全量回归通过矩阵

### 2.1 新版 UVM 1.2 套件 + 32 种子 CRV + `VQ04` `SCN-SUB-05`

| 套件 / 测试用例 | 覆盖场景 | 实测结果（`campaign_ledger.json`） | 状态 |
|---|---|---|---|
| `kws_v3_ral_and_e2e_test` | RAL 复位值 + RW bit-bash + 有限孔 `SLVERR` + 16,600 样本逐字节 E2E | `checks=50, proto_checks=710, matched_rec=3, matched_sum=1, pending=0, uvm_errors=0` | **PASS** |
| `kws_v3_sb_neg_selftest` | 维度 4 Scoreboard 负向变异自证 | 精确触发 `SB_REC_LOGIT` (`uvm_errors=1`, `caught_sb_rec_logit=true`) | **PASS** |
| `kws_v3_resource_race_test` | `SCN-SUB-01`：`CLAIM` no-op/`RELEASE` reclaim 竞态、事件 FLUSH、step 29 隔离 | `checks=13, proto_checks=68, matched_sum=4, pending=0, uvm_errors=0` | **PASS** |
| `kws_v3_fault_and_macro_test` | `SCN-SUB-02/03`：早取消窗口、首错保留、Macro 随机背压 + B-01、L2 故障 + 满环 + Ch1/High-Half 恢复 | `checks=115, proto_checks=1496, matched_rec=3, matched_sum=21, pending=0, uvm_errors=0` | **PASS** |
| `kws_v3_cross_closure_test` (`Q0..Q2`) | 补齐 `CSR_AP_PORTAL` 读及 `RES_ERR / RING_FULL` 全 `(bp, per)` 四象限 | 3/3 均 `pending=0, uvm_errors=0`，全功能 Cross 闭合至 **100.00%** | **PASS** |
| **`kws_v3_crv_seed_test` (32 Seeds)** | **维度 6 多随机种子 CRV**（`sv_seed = 1037..2184`，每种子 5 轮随机 + 16,300 样本数值 Anchor） | **`32/32` 全部 `pending=0, uvm_errors=0`（192 个会话，0 新 RTL Bug，0 SVA 违例）** | **PASS** |
| **`kws_v3_quiet_mid_restore_test` (`VQ04` 4 Modes)** | **`SCN-SUB-05`**：`QUIET_ENABLE=1` + `VQ04` 55,360 样本 **229 条稀疏记录逐字节比对**（Mode 0），及第 283 帧 **4,839 拍模板恢复中途注入 `abort` / `live flush_i` / `i2s_fault` + 免重装恢复**（Mode 1–3） | Mode 0: `checks=3214, matched_rec=229, pending=0, uvm_errors=0`<br>Mode 1/2/3: 各 `checks=2042, matched_rec=2, matched_sum=2, pending=0, uvm_errors=0` | **PASS** |

### 2.2 新增定向补洞 + 既有全量单元/子系统（100% 绑定 8 模块 SVA）

- **SVA 断言扩展（`tb/v1/soc/sva/kws_str1_sva_binds.sv`）**：由 5 模块扩充至 **8 大核心生产模块**（新增 `abi2_execute_fabric_sva` B-01 守恒、`kws_soc_resource_ctrl_sva` step 29 隔离静默、`kws_soc_stream_session_sva` `per_sleep_ok_o` 安全门控），全量回归 0 违例且负向变异自检精准触发 `A_WRITER_PRESSURE_IMPLIES_PUB`。
- **`kws_v3_corner_closure_tb`**（`SCN-SUB-01~04`）：`KWS_V3_CORNER_CLOSURE_PASS total_checks=205`（`kws_soc_resource_ctrl` 全 34 步、`kws_soc_pcm_session` 全状态 7/7 + `0x43`、`kws_fe_log_frame` & `kws_fe_power_mel` 全错误/量化溢出/极值方波、`B-04` FWFT FIFO 空穿透/满边界抖动/`seq[15:0]` 回绕）。
- **`kws_v3_cim_fabric_closure_tb`**：`KWS_V3_CIM_FABRIC_CLOSURE_PASS checks=15`（命中 `abi2_cim_dense_engine` 全部 4 个 `ST_ABORT_*` 状态、所有错误详情、`hard_flush_i` 及 `abi2_spad_commit` 越界/flush）。
- **增强版 `str1_crv_cross_tb`**：已补挂 `u_top` Gen1/Gen2 两次 `16,600` 样本 **3 条紧凑记录逐字节 A8 Logits Golden 比对**及 `cg_wrapper_multicross`，全绿 PASS。
- **既有 25/26 个 SoC / Stream / Compute 单元 TB**（`rem_units_results.json`）：全部 15 个 `abi2_*` 计算核单元 TB + 10 个 SoC/Stream TB 均 100% 挂载 8 模块 SVA 通过；唯一不兼容项 `kws_fifo_cdc_boundary_tb` 系旧异步读 4-slot 深度断言与 `B-04` 同步读 `4+1` FWFT 预取容量的预期差异，已由 `kws_v3_corner_closure_tb` 与 12 组 FIFO 压力矩阵取代，未并入 UCDB。
- **SoC 辅助专项 (`SOC_AUX_ALL_PASS`)**：12 组 `B-04` FIFO 矩阵（`ADDR_BITS=2/3/9 × SEED=1..4`）+ `tb_jtag_diag`（`B-03` CDC）+ `soc_cpu_subword_guard_tb`（5,586 项检查 0 Error）全部通过。

### 2.3 Full-SoC 真实 CV32E40P 整机正交回归（基于最新统一合流源码 `409770c + VQ04`）

| 整机作业 | 验证场景 | 防篡改审计 (`passed`) | 核心实测指标 |
|---|---|---|---|
| `out_fullsoc_flash_p2_clean` | `SCN-SOC-01`：无 JTAG SPI Flash 冷启动（99,430 B）+ `PER CLOSED` 推理 + 唤醒 UART0 打印 + 重关钟 | **`True`** (`production_source_unchanged=True`) | `records=31`, `UART_STOP_BIT=455 B`, `PER_CLOSED_PUBLISH=26`, `PER_REAWAKEN=2`, `CPU_WFI=4` |
| `out_fullsoc_timeout_tail_clean` | `SCN-SOC-02`：`PER CLOSED` + 10 ms 硬件 `IRQ_TIMEOUT` + 尾批 `IRQ_TAIL` 唤醒 WFI CPU | **`True`** (`production_source_unchanged=True`) | `records=14`, `IRQ_TIMEOUT=7`, `IRQ_TAIL=1`, `IRQ16_ACK=8`, `CPU_WFI=8`, `PER_CLOSED_IRQ16_ACK=7` |
| `out_fullsoc_recovery_buswait_r2` | `SCN-SOC-03/04`：非法描述符拒绝恢复 `0x100` + 满环 `ERR_RING_FULL 0x104` 恢复 + 435 拍总线等待 | **`True`** (`production_source_unchanged=True`) | `PUBLISH=86`, `PHYSICAL_RING_WRAP=4`, `IRQ_PRESSURE=5`, `EXPECTED_RING_FULL=1`, `EXPECTED_DESCRIPTOR_ERROR=1`, `axi_wait_cycles=[435]` |

---

## 3. 71-UCDB 全库合并原生覆盖率（`+cover=sbceft`，含 Toggle）与功能 Cross 闭环

将同源冻结 RTL SHA 下通过的 **71 个 `+cover=sbceft` UCDB**（32 个 CRV 种子 + 6 个 UVM 专项 + 2 个定向补洞 + 31 个既有单元/流式/子系统 TB）合并为 `v3_signoff_total_merged.ucdb`，并经 `scripts/codecov/kws_v3_exclusions.do` 排除 `W-COV-01`（`abi2_copy_engine`）与 `W-COV-02`（`abi2_kws_csr`）后，全部 **45 个活跃生产设计单元（DU 视图）** 实测统计如下：

| 覆盖指标 | `b05` 基线（仅 `sbcef`） | **本轮 71-UCDB 实测（`waived_per_du_sbceft.txt`）** | 备注与透明差距说明 |
|---|---:|---:|---|
| **功能覆盖 & 多维 Cross（8 组）** | 90/90（4 组） | **全部 8 组 100.00%（0 ZERO 普通 bin，`illegal_bins=0`）** | 新增 `cx_op_wake`、`cx_ap_rw`、`cx_outc_bp_per`、`cp_rc_mode` 全闭合 |
| **DU 视图总覆盖 (`sbcef` 同口径)** | 67.32% | **`80.07%`（+12.75%）** | 同比大幅收敛 |
| **DU 视图总覆盖 (`sbceft` 含 Toggle)** | N/A（未采 Toggle） | **`77.69%`** | 首次实测完整 Toggle 数据 |
| **FSM States（全 23 个 FSM 模块）** | 多模块 33%–87% | **`265 / 266 = 99.62%`（22/23 模块 100%）** | 唯一未命中项为 `W-COV-04` (`abi2_cim_dense_engine::ST_EMIT_HI`，N32/M4 下架构不可达)；**有效可达 FSM States = `265/265 (100.00%)`** |
| **Statements（45 活跃 DU 聚合）** | 90.87% | **`4,097 / 4,429 = 92.50%`** | 42/45 模块达 `85%–100%`（仅 `abi2_execute_fabric` 含死 COPY/finite 路径为 `75.27%`、`kws_fe_continuous_frame_win` `84.61%`、`kws_npu_abi2_pkg` `35.71%`） |
| **Branches（45 活跃 DU 聚合）** | ~75% | **`2,470 / 2,813 = 87.81%`** | 关键模块如 `kws_soc_resource_ctrl` 升至 `91.50%`、`abi2_model_mem` `100%`、`kws_quiet_frame_gate` `100%` |
| **Expressions / Conditions** | ~55% / ~40% | **`77.91%` / `60.55%`** | `kws_fe_log_frame` Cond `5.55%→60.00%`，`kws_fe_power_mel` `21.21%→54.28%`，`kws_soc_resource_ctrl` `19.04%→63.09%` |
| **Toggles（45 活跃 DU 聚合）** | 未采集 | **`61,696 / 97,272 = 63.43%`** | 核心算术模块达 `90%–99.86%`（`abi2_output_math 99.86%`、`kws_fe_fft_butterfly 97.15%`、`kws_stream_state_store 95.15%`）；整体分母受 64-bit AXI 高位地址（L2 固定 `0x1C0x_xxxx`）与常量配置/ID 端口拉低，后续需对高位常量地址位建精细 Toggle Waiver |

---

## 4. 剩余前仿/流片签核透明边界

1. **RTL Toggle / Condition 精细 Waiver**：当前 63.43% 总 Toggle 与 60.55% Condition 未做细粒度信号豁免（如 64-bit AXI 高位地址 `[63:28]` 在 L2 区间恒 0、固定 `VB31/VQ04` 常量位等），后续如要求达到 `Toggle >= 95%` / `Cond >= 98%` 需结合行/信号级豁免清单与更长动态音频帧数进一步收敛。
2. **整机最终合流形态**：本轮 3 个干净 Full-SoC 用例在统一源码上跑通了 `VB31` 的 Flash-P2、Timeout-Tail 与 Recovery+BusWait；`VQ04` 229 条稀疏流及 4,839 拍恢复中途故障已由 UVM 1.2 全顶层 4/4 通过，且 `a7a9a61` 已跑通 7 项 `VQ04` JTAG 整机用例。最终“SPI Flash 冷启动 `VQ04` 固件 + PER 门控唤醒 UART 打印确认词”的一体化单次整机仿真待将 R2 确认固件与 Flash 打包脚本合流后补跑。
3. **静态与物理签核**：剩余 12 条第三方 IP CDC + `pulpissimo` 全顶层 VC SpyGlass RDC、实体 `N32/M4` CIM Macro/Foundry SRAM/FLL/Pad 替换、DFT、多工艺角 SDF Timing GLS、MMMC STA、门级 SAIF 功耗与 FPGA 板级实测仍按总控计划 `M-B / M-C / M-D` 推进。
