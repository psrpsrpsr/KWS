# 版本记录：`kws-paper-closure-r3-20261208`

- **日期**：2026-12-08
- **分支**：`paper/kws-thesis-sdcim-r1`
- **父提交**：`0c54693`
- **远端推送目标**：`paper-kws` → `https://github.com/psrpsrpsr/KWS.git`（分支 `paper/kws-thesis-sdcim-r1`）

## 本轮完成的三大毕业论文工程收口任务

### 任务一：SoC/VQ04 集成与门级 SAIF 功耗评估流
1. 在 `rtl/kws/soc/abi2_kws_axi_top.sv` 中新增可配置参数 `INTERNAL_SDCIM_EN`（默认 `0` 保持兼容；置 `1` 时内部直接绑定 `abi2_sdcim_core` 消除外部行为宏），并扩展 `tb/v1/soc/kws_soc_top_tb.sv` 与 `tb/v1/stream/kws_quiet_h51_stream_tb.sv`。
2. `scripts/run_sdcim_vq04_soc_test.py` 在 XSim 2019.2 上跑通 **VQ04 55,360 样本静音模板 AXI SoC 集成验证**（`INTERNAL_SDCIM_EN=1, K_PRUNE_PROG=1, QUIET_ENABLE=1`）：`MODEL_PORTAL PASS`（94,474 拍）、13,800 FE 字节、16 帧静音跳过、1 次 4,839 拍原子恢复、229/229 稀疏记录、3,459 项检查 0 误差（`28,066,335` 周期，0 行为宏）。见 `docs/verification/sdcim_vq04_soc/README.md`。
3. `scripts/run_sdcim_saif_power.py` 完成 **Vivado 2021.1 门级功能网表（`funcsim`）+ XSim 2019.2 100.0% 网表标注 SAIF 切换率 + Vivado `read_saif` 功耗分析**：
   - 物理门级网表数由 `T0` 27,954 降至 `T1` 7,502（−73.2%）与 `T2/T3` 8,649（−69.1%），四档标注率均为 **100.0%**；
   - `T2` 相对 `T1` 在活跃语音下逻辑门翻转数降 **16.04%**（`2.73M → 2.30M`），在静音稀疏帧下降 **53.44%**（`2.47M → 1.15M`）；
   - 完整零黑盒全数字 NPU 25 MHz FPGA 动态功耗 **12.0 mW**（约 120 µJ/判决，FPGA 口径）。见 `docs/verification/sdcim_saif_power/README.md`。
4. 交付课题组服务器 **ASIC 标准单元库 Synopsys DC + PrimePower 脚本**（`scripts/asic/dc_sdcim_ablation.tcl`、`ptpx_sdcim_power.tcl`、`README.md`），支持含 `USE_LATCH_SCM=1` vs `0` 在内的 7 组全自动综合与三工况 SAIF 功耗签核。

### 任务二：真实 CV32E40P RTL 纯软件 W8A8 推理基线与硬件加速比
- 构建独立 `cv32e40p_core`（`RV32IMC`、`FPU=0`、128 KB 理想单周期 SRAM）测试台 `tb/v1/soc/cv32e40p_kws_bench_tb.sv`、`sw/bench_cv32e40p/` 与自动化编译验证脚本 `scripts/run_cv32e40p_sw_baseline.py`。
- 以 `zig cc -O3` 编译冻结 VB31/VP31 全 69 算子精确 W8A8 因果流式内核（27,574 B），在 Vivado 2021.1 XSim 真实 CV32E40P RTL 上实测帧 `n=216`：
  - **12/12 输出 INT8 logits 逐位一致（`mismatches = 0`）**；
  - 单帧实测 **`568,736` mcycle**（`433,160` 条指令、`CPI = 1.313`；其中稠密 19 层 267,120 拍、DW 25 层 174,926 拍、ResAdd 12 层 104,644 拍、AvgPool 12 层 17,608 拍、GAP 1,779 拍）；
  - 25 MHz 下需 **22.749 ms/帧**（不满足 10 ms 实时预算，需 ≥56.87 MHz）；相较之，本文 T3 NPU（均 `53,945.3` 拍、峰 `54,636` 拍、25 MHz 下 **2.185 ms**、仅需 ≥5.46 MHz）实现 **10.54× 同算法硬件加速比** 与 **1,064.8× 流式+硬件联合加速比**。见 `docs/verification/cv32e40p_sw_baseline/README.md`。

### 任务三：算法侧缺口实验（多 SNR 噪声 / 权重位宽帕累托 / 连续流 DET）
- `scripts/research/paper_algo_closure.py` 在官方 GSC v0.02 4,890 测试集（配 6 条官方环境噪声）与 30 分钟连续流上完成三项完整实验并产出 3 张 300-DPI 插图（`docs/verification/paper_algo_closure/`）：
  - **C1 多 SNR 鲁棒性**：VB31 Top-1 从 Clean **94.27%** → 20 dB **92.29%** → 10 dB **88.42%** → 5 dB **83.33%** → 0 dB **72.66%** → −5 dB **49.47%**；VQ04 十词宏平均召回在 Clean（94.89%）、20 dB（93.40%）、10 dB（89.32%）、0 dB（72.16%）与 −5 dB（51.30%）持续领先或持平。
  - **C2 权重位宽消融（`W8..W2 × A8`）**：VB31 在 **W6A8** 保持 **94.21%**（仅降 0.06%，稠密权重 −25%、SA-SDCIM Booth 拍数 −24.1%）；**W5A8** 达 **94.29%**（权重 −37.5%）；**W4A8** 达 **92.31%**（权重 −50%、Booth 拍数 −48.6%，自动 2 拍模式）；W3A8/W2A8 出现 PTQ 陡降（50.49% / 10.29%）。
  - **C3 连续流 DET 曲线（300 目标词 + 1,000 OOV/h 压测流）**：完整扫描 `sum_margin ∈ [15..200]` 的 FRR–FA/h 与词尾延迟权衡（VQ04 `margin=60` 时 FRR 19.00%、P50 −20.0 ms；VB31 `margin=60` 时 FRR 16.33%、P50 +30.0 ms）。
