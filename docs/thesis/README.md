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

1. **已完成**：全可综合 `abi2_sdcim_core.sv`（R2）与活跃 K 写剪枝实现、41,016 组单元验证（N32/M4 + N64/M8）、`abi2_cim_dense_engine_tb` 联调、5 档 × 541 帧全 69 算子 KWS 流式逐位回归（9,974,380 字节 0 误差）与 Vivado 2021.1 零黑盒 OOC 综合消融。
2. **待推进**：
   - 将 `abi2_sdcim_core` 接入 `abi2_kws_axi_top` / PULPissimo 整机与 UVM 1.2 复验，并导出门级网表 SAIF 功耗分析脚本（FPGA + ASIC 标准单元库）；
   - 补齐同平台 CV32E40P 纯软件 W8A8 推理周期基线（测算 NPU 硬件加速比）；
   - 补齐多 SNR 噪声鲁棒性（MUSAN/DEMAND）、连续流 FRR–FA/h 曲线与 W8/W6/W4 位宽精度消融；
   - 基于零黑盒全数字 NPU/SoC 推进 FPGA 原型板级验证。
