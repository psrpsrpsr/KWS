# ASIC 标准单元库综合与门级 SAIF 功耗签核脚本（SA-SDCIM 全数字主线）

本目录提供面向课题组 Linux ASIC 服务器的 Synopsys Design Compiler + PrimePower（PTPX）标准全流程脚本，用于开展 **SA-SDCIM 5 档（含 DFF-SCM 与 Latch-SCM 对比）** 与 **完整零黑盒全数字流式 NPU（`kws_npu_stream_sdcim_top`）** 的真实工艺面积、时序与三工况门级功耗签核。

## 1. 标准单元库综合（Design Compiler）

```bash
export TARGET_LIB="/path/to/foundry_stdcell_tt.db"
export CLK_PERIOD_CORE=10.0   # 100 MHz 独立核对比
export CLK_PERIOD_NPU=40.0    # 25 MHz 完整 NPU 实时对比
dc_shell-t -f scripts/asic/dc_sdcim_ablation.tcl | tee dc_sdcim.log
```

脚本自动综合以下 7 组配置并开启 `compile_ultra -gate_clock` 自动 ICG 插入：
- `CORE_T0_BASELINE_PAR`：32×4 全并行 8×8 乘法器基线
- `CORE_T1_SDCIM_FOLD`：Radix-4 Booth 2 级折叠无乘法器 CSA 树（DFF-SCM）
- `CORE_T2_SA_SDCIM_DFF`：+ 双维稀疏隔离与早退（DFF-SCM）
- `CORE_T2_SA_SDCIM_LTCH`：+ 双维稀疏隔离与早退（**Latch-SCM**，将 `abi2_sdcim_icg` 映射至工艺库 ICG 单元）
- `NPU_T0_BASELINE_PAR`、`NPU_T3_SA_SDCIM_KPRN`、`NPU_T4_SA_LATCH_KPRN`

## 2. 门级 SAIF 功耗签核（PrimePower / PrimeTime PX）

使用综合后网表（`${TOP}_netlist.v`）在 Questa/VCS 中跑真实音频激励导出 `.saif`（覆盖活跃关键词、背景噪声、静音休眠三类工况），再执行：

```bash
export TARGET_LIB="/path/to/foundry_stdcell_tt.db"
export TIER_DIR="build/asic_dc_sdcim_ablation/NPU_T3_SA_SDCIM_KPRN"
export TOP_NAME="kws_npu_stream_sdcim_top"
export SAIF_FILE="/path/to/active_speech.saif"
export STRIP_PATH="tb/u_dut"
pt_shell -f scripts/asic/ptpx_sdcim_power.tcl
```

## 3. 口径说明
- 本机无工艺库 `.db` 时，可先运行 `python scripts/run_sdcim_saif_power.py` 获得 Vivado `xc7a100tcsg324-1` 门级网表真实 SAIF 切换率 FPGA 功耗对比；
- 论文中 FPGA 门级功耗与 ASIC 标准单元库功耗必须严格分口径报告，不可混用。
