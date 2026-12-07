# VQ04 静音模板 AXI SoC 包装层集成 `abi2_sdcim_core` 实测验收报告

- **日期**：2026-12-08
- **分支**：`paper/kws-thesis-sdcim-r1`
- **复现命令**：`python scripts/run_sdcim_vq04_soc_test.py`

## 验证范围与实测结果

在生产态 SoC AXI 包装层 `rtl/kws/soc/abi2_kws_axi_top.sv` 中新增可配置参数 `INTERNAL_SDCIM_EN = 1'b1`（默认 `0`，保留外部宏引脚向后兼容），在包装层内部直接实例化全可综合 `abi2_sdcim_core`（`ARCH_BASELINE_PAR=0`, `SPARSE_OPT_EN=1`, `USE_LATCH_SCM=0`, `K_PRUNE_PROG=1`），彻底移除外部行为宏 `abi2_cim_macro_model`。

在 `tb/v1/soc/kws_soc_top_tb.sv`（启用 `QUIET_ENABLE=1`、门限 `-2200/-2240`、VQ04/PQ04 连续会话模型与配套学习静音模板）上，基于 XSim 2019.2 跑通完整 55,360 样本真实 PCM 音频流：

| 验收项 | 实测结果 | 状态 |
|---|---|---|
| AXI-Lite 模型装载与 SHA 发布（`MODEL_PORTAL`） | `94,474` 周期完成 | **PASS** |
| 真实连续定点 FE 特征逐字节核对 | **13,800 / 13,800 字节**（345 帧） | **PASS** |
| 硬件静音门控跳帧与 4,839 拍原子模板恢复 | `skips = 16`，`restores = 1`（门限 `-2200/-2240`） | **PASS** |
| L2 结果环稀疏记录与批通知逐字段核对 | **229 / 229 条记录**，**3,459 项检查**，0 差异 | **PASS** |
| 总仿真周期与外部行为宏依赖 | `28,066,335` 周期，**0 个行为宏实例** | **PASS** |

原始运行摘要见同目录：`vq04_soc_sdcim_summary.json`。
