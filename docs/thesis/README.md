# 硕士学位论文工程主线索引（`paper/kws-thesis-sdcim-r1`）

- **论文题目**：面向关键词检测的异构硬件加速系统设计与实现
- **分支名称**：`paper/kws-thesis-sdcim-r1`
- **基线锚点**：`62a45c2`（`RTL-Freeze-VQ04-20261206`，涵盖 CDC 0-Error 签核、VCST RDC 基线、VQ04 整机回归、Flash 冷启动 + PER 根时钟门控 + UART0 唤醒、标准化 UVM 1.2 + RAL 与 73-UCDB 收敛）
- **指定远端仓库**：`paper-kws` → `https://github.com/psrpsrpsr/KWS.git`（遵循仓库规则，保留 `origin` 指向 NebulaCore，仅在用户显式授权后推送至 `paper-kws`）

## 核心技术主线与代码/证据追溯映射

| 论文章节 | 工程内容 | 关键源码 / 验证入口 | 核心证据文档 |
|---|---|---|---|
| **第 3 章** | 全因果 BC-ResNet、固定 FE 校准、W8A8 ABI2 编译链、VQ01–VQ04 静音模板恢复与冻结骨干换词边界 | `tools/compile_kws_w8a8.py`、`tools/compile_kws_stream_schedule.py`、`spec/abi2/`、`generated/` | `docs/plans/kws_causal_rtl_migration_v1.md`、`docs/overview/KWS_NPU静音检测软硬件实现与研究进展_20261124.docx`、`docs/overview/KWS_VQ04第24轮模型RTL部署与整机验证总结_20261204.docx`、`docs/overview/KWS_VQ04_关键词切换实验交接_20261206.md` |
| **第 4 章** | **全可综合稀疏感知数字存内计算核（SA-SDCIM）**、异构描述符 NPU、NFU/后处理微架构优化、逐列流式引擎与 4,839 拍硬件原子静音恢复 | `rtl/kws/compute/abi2_sdcim_core.sv`、`rtl/kws/compute/abi2_sdcim_csa42_tree.sv`、`rtl/kws/compute/abi2_sdcim_icg.sv`、`rtl/kws/compute/abi2_cim_dense_engine.sv`、`rtl/kws/stream/kws_npu_stream_sdcim_top.sv`、`scripts/run_sdcim_ablation.py` | `docs/verification/sdcim_r2/README.md`、`docs/versioning/versions/kws-paper-sdcim-r2-20261208.md`、`docs/architecture/kws_v3_str1_architecture.md` |
| **第 5 章** | 资源复用连续定点 FE、49-bit 同步读 BRAM+FWFT 异步 FIFO、STR1 1.2 16B 紧凑环、Batch-10+WFI、SYS-I2S + PER 根时钟门控与无 JTAG Flash 冷启动 | `rtl/kws/frontend/`、`rtl/kws/soc/`、`soc/pulp_npu_v2/`、`sw/` | `docs/architecture/kws_soc_clock_prune_r1.md`、`docs/verification/kws_v3_soc_merge_fullsoc_r1_20261117/README.md` |
| **第 6 章** | 标准化 UVM 1.2 + RAL 六维前仿闭环、SpyGlass CDC/RDC 清零、Zero-delay GLS、SA-SDCIM 消融与后续收口实验 | `tb/v1/unit/abi2_sdcim_core_tb.sv`、`tb/v1/stream/kws_npu_stream_tb.sv`、`tb/v3/str1_uvm/` | `docs/plans/kws_verification_signoff_master_plan_20261129.md`、`docs/verification/sdcim_r2/README.md`、`docs/overview/KWS_前仿真验证六维客观闭环标准与项目进度报告_20261203.pdf` |

## 后续工程实现队列（论文收口）

1. **已完成**：
   - 全可综合 `abi2_sdcim_core.sv`（R2）与活跃 K 写剪枝实现、41,016 组单元验证（N32/M4 + N64/M8）、`abi2_cim_dense_engine_tb` 联调、5 档 × 541 帧全 69 算子 KWS 流式逐位回归（9,974,380 字节 0 误差）与 Vivado 2021.1 零黑盒 OOC 综合消融（`docs/verification/sdcim_r2/`）；
   - `abi2_kws_axi_top` 内部集成 `abi2_sdcim_core` 并通过 VQ04 55,360 样本静音模板 AXI SoC 集成测试（`docs/verification/sdcim_vq04_soc/`）；
   - Vivado 2021.1 + XSim 2019.2 100% 标注门级 SAIF 翻转率与 FPGA 功耗消融（`docs/verification/sdcim_saif_power/`）及服务器 ASIC DC + PrimePower 脚本交付（`scripts/asic/`）；
   - 真实 CV32E40P RTL 纯软件 W8A8 69 算子基线实测（`568,736` mcycle，10.54× 同算法硬件加速比 / 1,064.8× 流式+硬件联合加速比，`docs/verification/cv32e40p_sw_baseline/`）；
   - 官方 GSC v0.02 4,890 测试集多 SNR 鲁棒性、W8..W2 权重位宽帕累托与 30 分钟连续流 DET 曲线及 3 张 300-DPI 论文插图（`docs/verification/paper_algo_closure/`）。
2. **待推进（依赖外部服务器工艺库或实体板卡）**：
   - 在课题组 Linux ASIC 服务器导入目标标准单元库运行 `scripts/asic/dc_sdcim_ablation.tcl` 与 `ptpx_sdcim_power.tcl`，补齐 DFF-SCM vs Latch-SCM 工艺面积（µm²）与三工况物理功耗（µW/mW）；
   - 在目标 FPGA 开发板上电验证零黑盒全数字 NPU/SoC 实时音频演示。
