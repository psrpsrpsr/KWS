# KWS 版本变更总账

总账说明每次改动的目的与范围；Git commit/tag提供实际代码差异和恢复锚点。
最后更新：2026-12-08。论文分支 `paper/kws-thesis-sdcim-r1` 基于 `RTL-Freeze-VQ04-20261206`（`62a45c2`），新增引脚兼容全可综合稀疏感知数字存内计算核（SA-SDCIM R2）与零黑盒全数字流式 NPU 顶层。
ASIC 标准单元库综合、门级 SAIF 功耗与 FPGA 板级实测仍待后续阶段闭环。

## 2026-12-08 — 论文三大工程收口任务完成（SoC/VQ04 集成与 SAIF 功耗、CV32E40P 真实 RTL 软件基线、多 SNR/位宽/DET 算法补齐）

- **任务一（SoC 集成与门级 SAIF 功耗）**：在 `abi2_kws_axi_top.sv` 中新增 `INTERNAL_SDCIM_EN` 内部直连 `abi2_sdcim_core`，`kws_soc_top_tb` 跑通 VQ04 55,360 样本静音模板 PCM 全流（13,800 FE 字节、16 帧休眠、4,839 拍恢复、229 记录、3,459 项检查 0 误差，0 行为宏）；完成 Vivado 2021.1 + XSim 2019.2 100.0% 标注门级 SAIF 翻转率消融（网表数 27,954→7,502/8,649，T2 相对 T1 活跃/静音翻转分降 16.04%/53.44%，25 MHz 全数字 NPU FPGA 动态功耗 12.0 mW）并交付服务器 ASIC DC + PrimePower 全自动脚本（`scripts/asic/`）。见[SAIF 报告](../verification/sdcim_saif_power/README.md)与[VQ04 SoC 报告](../verification/sdcim_vq04_soc/README.md)。
- **任务二（真实 CV32E40P RTL 软件基线）**：编译冻结 VB31 69 算子精确 W8A8 RV32IMC `-O3` 内核（27,574 B）并在真实 `cv32e40p_core` RTL 上实测帧 `n=216`：12/12 logits 逐位一致，实测 **`568,736` mcycle**（`CPI=1.313`，25 MHz 需 22.749 ms/帧、实时门槛 56.87 MHz），相对本文 T3 NPU（均 53,945.3 拍、2.185 ms）给出 **10.54× 同算法硬件加速比** 与 **1,064.8× 流式+硬件联合加速比**。见[基线报告](../verification/cv32e40p_sw_baseline/README.md)。
- **任务三（算法侧多 SNR / 位宽 / 连续流 DET）**：完成官方 GSC v0.02 4,890 测试集 6 档 SNR（VB31 Clean 94.27% → 10 dB 88.42% → 0 dB 72.66%）、W8..W2 权重位宽帕累托（W6A8 94.21%/−25% 权重/−24.1% Booth 拍、W4A8 92.31%/−50% 权重/−48.6% 拍）与 30 分钟连续流 DET 曲线，输出 3 张 300-DPI 论文插图。见[算法报告](../verification/paper_algo_closure/README.md)与[版本记录](versions/kws-paper-closure-r3-20261208.md)。

## 2026-12-08 — 毕业论文工程主线分支建立与全可综合 SA-SDCIM 核心 R2 实现及消融验收

- 基于 `62a45c2` 建立论文专用工程分支 `paper/kws-thesis-sdcim-r1`，配置专用远端 `paper-kws`（`https://github.com/psrpsrpsr/KWS.git`，保留 `origin` 指向 NebulaCore），建立论文章节—源码—证据追溯索引 `docs/paper/README.md`。
- 设计并实现引脚兼容的全可综合稀疏感知数字存内计算核 `abi2_sdcim_core.sv`（R2）及其结构化 4:2 Compressor CSA 树 `abi2_sdcim_csa42_tree.sv`、标准单元 ICG 封装 `abi2_sdcim_icg.sv`、活跃 K 写剪枝参数 `K_PRUNE_PROG` 及零黑盒全数字顶层 `kws_npu_stream_sdcim_top.sv`。
- XSim 2019.2 独立单元 `abi2_sdcim_core_tb` 通过 `N32/M4` 与 `N64/M8` 各 **20,508** 组有符号 W8×A8→ACC24 点积与 **13** 项错码检查（4 档并发：PAR / FOLD / SA-DFF / SA-LATCH，验证 INT4/INT6/Ternary 早退）；`abi2_cim_dense_engine_tb` 替换接入全部通过。
- XSim 2019.2 全 69 算子 KWS V3 541 帧 5 档流式回归（`kws_npu_stream_tb MODE=0`）全绿：每档逐位核对 **1,994,876** 中间字节、**17,312** GAP 和与 **333** 组 logits（0 误差）；T3（`SA_SDCIM_KPRN`）权重编程次数降 **52.01%**（569,968→273,500）、**9.46%** 计算走 1 拍零快路径、Booth 组跳过率 **9.49%**，Session 0 执行周期较 128 乘法器并行基线反降 **3.19%**（单帧峰值 56,402→54,636 拍）。
- Vivado 2021.1 OOC 综合（`xc7a100tcsg324-1`，0 Blackbox）：100 MHz 独立核 `BASELINE_PAR`（10,051 LUT / WNS −2.522 ns）优化至 `SDCIM_FOLD`（**4,082 LUT −59.39% / WNS +0.521 ns**）与 `SA_SDCIM`（**4,892 LUT −51.33% / WNS +0.318 ns**，CARRY4 1,852→64，0 DSP）；25 MHz 全数字零黑盒 NPU 顶层 LUT 由 29,008 降至 **24,266（−16.35%）**、WNS **+20.116 ns**。见[消融报告](../verification/sdcim_r2/README.md)与[版本记录](versions/kws-paper-sdcim-r2-20261208.md)。

## 2026-12-06 — 前仿真正式冻结（`RTL-Freeze-VQ04-20261206`）：双轨唯一 SHA 复跑、VQ04 终极一体化整机、Flash 异常边界与 73-UCDB 精细 Exclusion 闭环

- 在单一冻结分支 `codex/kws-rtl-freeze-vq04-r1` 合并 `dd080f6`（0-Error CDC 生产 RTL 修复）与 `fc5fdb8`（UVM 1.2 + RAL + 8 模块 SVA），确认以 **VQ04/PQ04** 为流片/原型冻结权重，在该唯一 SHA 上全量复跑通过：SpyGlass `pulp_soc`（625 文件）= **0 Errors** & `fifo49` = **0 Errors**（LSF `366882`）、UVM Tier-1（`366889`）、Timeout-Tail & Recovery+BusWait（`366900`）与 VPlan 10 需求簇 / 12 错码 0 过期 SHA 审计。
- 闭环 **`SCN-SOC-01` VQ04 终极一体化整机**（LSF `366891`，`passed=True, production_source_unchanged=True`）：单次整机仿真打通无 JTAG SPI Flash 冷启动 102,088 B（31 笔 SPI 读）+ 4 轮并发异步 JTAG TCK 轮询 + 6 次活跃动态变频（15.0/10.87/12.288 MHz）+ VQ04 55,360 样本 229/229 稀疏记录零差异（16 帧休眠 + 4,839 拍恢复）+ 2 次唤醒 `PER` 经 UART0 输出 `CMD,1,3,166` / `CMD,1,9,311` 并 `34.2 µs` 重关 `PER`。
- 闭环 **`SCN-SOC-04` Flash 启动异常边界**（LSF `366897`，均 `passed=True`）：SPI Flash 搬运第 6 笔读注入异步硬复位（Mid-boot POR）后 Boot 2 完整冷启动并跑通 18,500 样本/15 记录/PER CLOSED IRQ；损坏 Flash 镜像头由 Boot ROM 安全兜底不跳飞。
- 闭环 **73-UCDB 代码覆盖率长尾精审与精细 Waiver（`W-COV-01..09`）**（LSF `366896`）：补写 `kws_v3_exec_fabric_tail_tb` 并应用零告警 `kws_v3_exclusions_freeze.do`，`abi2_execute_fabric` Statements `75.27% -> 92.34%`、Branches `73.52% -> 90.16%`，`kws_soc_resource_ctrl` Statements `100%` / Branches `99.34%` / Conditions `80.95%`；45 活跃 DU 最终达 **`81.18% (sbcef)` / `79.10% (sbceft)`**，可达 FSM States **`265/265 = 100.00%`**，Statements **`94.04%`**，Branches **`89.03%`**，Toggles **`66.63%`**。见[冻结报告](../verification/kws_rtl_freeze_vq04_20261206/README.md)与[版本记录](versions/kws-rtl-freeze-vq04-r1-20261206.md)。

## 2026-12-05 — 标准化 KWS V3 STR1 UVM 1.2 重构、全补洞 Pattern、32 种子 CRV 与 71-UCDB `+cover=sbceft` 全库合并 R1

- 基于 `409770c` 同步纳入 `a7a9a61` 的 `VQ04/PQ04` 模型配置、适配器白名单与 `kws_command.h`，在 `tb/v3/str1_uvm/` 重构建成面向生产 `rtl/kws/soc/abi2_kws_axi_top.sv`（`N32/M4`, `STR1 1.2`）的标准化 UVM 1.2 环境（可复用 `kws_v3_str1_env`、6 套 V3 接口 Agent、Virtual Sequencer、Schema 自动生成 RAL `kws_v3_uvm_ral_pkg`、流式 Reference Model、Ring Scoreboard 与多维 Cross Collector）。
- 将 `kws_str1_sva_binds.sv` 扩充至 8 大核心模块，为 `str1_crv_cross_tb` 补挂 Gen1/Gen2 逐字节 A8 Logits Golden 比对与 `cg_wrapper_multicross`，新增 `kws_v3_corner_closure_tb`（205 checks）与 `kws_v3_cim_fabric_closure_tb`（15 checks）。
- 在 Linux LSF Questa 2021.4_2 计算节点全量跑通：UVM Tier-1（含 Scoreboard 负向自检捕获 `SB_REC_LOGIT`）+ **32/32 随机种子 CRV**（192 个并发会话，`pending=0 uvm_errors=0`，0 新 RTL Bug）+ **4/4 `VQ04` `QUIET_ENABLE=1`**（55,360 样本 **229/229** 稀疏记录逐字节核对 + 第 283 帧 4,839 拍恢复中途 `abort/flush_i/i2s_fault` 免重装恢复）+ 25/26 既有单元/流式/SoC TB + `SOC_AUX`（12 组 FIFO + JTAG + Subword Guard）+ **3/3 干净 Full-SoC 整机**（`Flash-P2`、`Timeout-Tail`、`Recovery+BusWait`，均 `passed=True` 且 `production_source_unchanged=True`）。
- 71 个同源 `+cover=sbceft` UCDB 合并并应用 `W-COV-01/02` 后：全部 8 组功能覆盖与多维 Cross 达 **100.00%**；45 个活跃生产 DU 视图总覆盖升至 **80.07% (`sbcef`) / 77.69% (`sbceft`)**，**可达 FSM States 265/265 = 100.00%（23/23 FSM 模块全满贯，含 `W-COV-04`）**，Statements **92.50%**，Branches **87.81%**，实测 Toggles **63.43%**（算术核心 90%–99.86%）；10 大需求簇 VPlan 与 12 错码 100% 绑定最新 SHA。见[验证报告](../verification/kws_v3_uvm_signoff_20261204/README.md)与[版本记录](versions/kws-v3-uvm-signoff-r1-20261205.md)。

## 2026-12-04 — CDC 0-Error 核签、VC SpyGlass RDC 首通与 M-A2 三大前仿盲区闭环 R1

- 在分支 `codex/kws-cdc-ma2-vq04-r1` 合流 VQ04 第 24 轮部署（`a7a9a61`）与 `B-01`～`B-05` / `Flash-P2` 基线（`409770c`），彻底修复 `udma_spim_top` / `udma_core` 复位域与 `udma_uart_top` 6 处源域寄存毛刺并修正 `W-CDC-04`/`W-FIFO-01..02`，SpyGlass `pulp_soc`（625 文件）与 `kws_i2s_async_fifo` 均达成 **`cdc_verify_struct` = 0 Errors**（`193 -> 12 -> 0`）；首次跑通 VC SpyGlass RDC（`rtl/kws/` 0 条 RDC 错误），并在洁净快照上复验整机 `Flash-P2`（455 B UART0）与 FIFO12+JTAG 全通过。
- 补齐 `M-A2` 三大前仿盲区：① `str1_crv_cross_tb` 为 `u_top` 补挂跨 `n=100` 逐帧 A8 Logits/`window_end`/`startup` 比对器并通过 `+SB_NEG_TEST=1` 1-bit 注错自检；② 新增 `kws_resctrl_race_tb`（46/46 Cross 100%，FSM 状态 33.33%→100%、语句 100%、条件 19.04%→70.23%）与 VQ04 `kws_quiet_restore_exc_tb`（4,839 拍恢复在途 6 类异常 + 免重装续跑 229/229 黄金全过）；③ Questa 升级 `+cover=sbceft`（纳入 Toggle）、全回归 100% 挂载 SVA 并完成 **30 种子 CRV** 扩跑（168/168 Covergroup Bins 100%，0 新 Bug，0 SVA 违例）。见[实测报告](../verification/kws_cdc_ma2_closure_20261204/README.md)与[版本记录](versions/kws-cdc-ma2-vq04-r1-20261204.md)。

## 2026-12-04 — VQ04 连续会话模型部署（合入 `a7a9a61`）

- 连续会话 full/e24 权重与学习模板成套发布为 VQ04/PQ04。CPU 使用 R2 固件的十帧累计确认，STR1 按十条通知。模型选择、恢复表、真实整机事件和 SRAM 计数见[部署验收](../verification/kws_e24_rtl/README.md)。

## 2026-12-03 — 统一合流与 Sign-off 收口 R1（B-05 覆盖率去污染、次级 CDC 清零、单一快照整机 Flash-P2 复验）

- 在统一合流分支 `codex/kws-signoff-merge-r1` 合并 `a88ac6c`（`B-01`～`B-04`）与 `d141908`（Flash 冷启动 + PER 唤醒 UART）。
- 实施 `B-05` 覆盖率去污染（`kws_stream_profile.svh` `pragma coverage off/on` + `kws_v3_codecov_waivers_20261203.json`），全 44 模块语句覆盖率由 `53.89%` 跃升至 **`90.87%`**（活跃 V3 模块 **`93.07%`**，`kws_npu_stream_top` / `kws_i2s_async_fifo` 均 **100%**）。
- 修复 `udma_uart_top.sv`（`s_uart_rx_clean_fifo` 2-FF 同步至 `periph_clk_i`）与 `udma_spim_top.sv`（`periph_rstn_i` 透传）并加载受控 `pulp_soc_signoff_waivers.swl`，SpyGlass `pulp_soc` Error 由 **193→12（-93.8%）**。
- 单一源码快照下通过全套子系统回归 + 12 组 FIFO 压力 + `tb_jtag_diag`（85 checks）+ 整机 `Flash-P2`（31 笔 SPI 读 / 99,430 B / 31 记录 / 455 B UART0 引脚 / `60.1 us` 重关 PER，`passed = True`）。见[版本记录](versions/kws-signoff-merge-r1-20261203.md)。

## 2026-12-03 — 修复 B-03（CDC/RDC 核心缺陷）与 B-04（I2S FIFO 同步读 BRAM/SRAM 化）R1

- 修复 `soc_debug_controller.v`（新增 `soc_clk_i` 域 `trst_sync_q` 同步释放与纯 2-FF 同步器）、`udma_uart_top.sv` 链路（`per_rstn_synced_i` 透传至 UART `periph_clk_i` 域）以及 `jtag_diag_transport.v` / `kws_i2s_async_fifo.sv`（剥离同步器首级同步清零门控）。SpyGlass 复扫 `kws_i2s_async_fifo` `Ac_unsync02` 4→0，`pulp_soc` 报错 193→116（-39.9%），`tb_jtag_diag` 85 项检查通过。
- 重构 `kws_i2s_async_fifo.sv` 为同步读双口 RAM + 1-word FWFT 预取寄存器：Vivado OOC 实测精准映射 +1 `RAMB36E1`，FF 59,427→34,436（-42.1%），LUT 65,055→57,947（91.40%），`i2s_clk` 扇出 25,141→48（-99.81%），0 违例；12 组跨频压力矩阵与全套 Questa 回归（61.18%）全通过。见[版本记录](versions/kws-b03-b04-fix-r1-20261203.md)。

## 2026-12-03 — 修复 B-01 同拍 Macro 报错死锁与 B-02 运行期 flush_i 身份保留 R1

- 在 `abi2_cim_dense_engine` 用 `!macro_err_valid_i` 门控计算/编程发射，并在 `abi2_execute_fabric` 令 `macro_err_valid_i` 清零具最高优先级，消除单周期同拍报错导致的 `ST_DRAIN` 永久死锁（`B-01`）。
- 对齐 D08 契约修改 `abi2_kws_axi_top` 与 `kws_soc_identity_csr`，使运行期协作 `flush_i` 保留已发布模型与 `generation`（仅清在途响应与未完成 `loading_q`，`B-02`）。
- Questa 2021.4_2 完成旧源死锁复现及新源 11 项回归全通过（23,324 项检查，90/90 多维交叉 bin 100%，总覆盖升至 61.13%）。见[版本记录](versions/kws-b01-b02-fix-r1-20261203.md)。

## VQ03 固定模型的首次响应与 SRAM 访问验证

沿用 220 步模型、配套模板、R2 固件和十条通知。两组留出录音在词尾后一秒内首次认对 338/400 和 828/1,000，均低于 85% 目标。分母、逐词统计、整机失败复验与同音频门控访问计数见 `docs/verification/vq03_phase35/`，版本记录见 `docs/versioning/versions/kws-vq03-phase35-r1.md`。

## VQ03 整机 CPU 与关键词上报

2026-12-03，修订对齐的 32 位固件访问后，持续监听与有限验收固件均通过真实 CV32E40P 整机仿真。相同 PCM 得到 go/178 与 stop/321；完整计时与构建记录见[整机验证](../verification/vq03_fullsoc_cpu_r2/README.md)。

## 220 步模型与 CPU 确认固件

2026-12-03 将扩充录音训练的 220 步模型和学习静音模板成套部署为 VQ03/PQ03。NPU 按源帧输出 12 个整数分数，每十条通知 CPU，固件跨批次完成关键词确认。构建产物、PCM 唤醒比对以及按真实帧间隔驱动的 IRQ 测量见[第一阶段验收](../verification/kws_220_cpu_r1/README.md)。

## 二十五轮连续会话训练

以 220 步模型为起点，比较完整单词会话与裁剪片段，冻结十帧确认规则。在新录音和前轮回归集上验证开发集锁定的候选，见[二十五轮实验](../verification/firstword_session25/README.md)。

## 二十轮首次确认训练

从 220 步模型及静音模板出发，在固定十帧 CPU 确认规则下逐轮验证序列级首次提交损失。训练曲线、开发集选点和同录音对照见[二十轮实验报告](../verification/firstword_epoch20/README.md)。

## 分原因首报续训

在 220 步模型上使用不同源录音、固定确认器和等预算 A/B 训练。[对照与独立录音](../verification/firstword_r6/README.md)。

## 扩充录音的首次确认

从配对 +60 步整数模型继续全网训练，保持 R4 延迟确认规则并在新录音上验证 85% 首次正确目标。[实测及公开基准](../verification/vq01_expanded_r5/README.md)。

## 一秒首次确认

在最新 +60 步模型固定后评估分时段输出、累计与延迟读出，从开发集选定规则再继续训练。[独立验收结果](../verification/vq01_readout_r4/README.md)。

## 低分差漏报配对续训

以 R2 偏召回 360 步为父模型，固定三帧/27 和同词冷却期，验证低分差漏报与同关键词词表外样本的配对监督。[独立录音的逐条比较](../verification/vq01_margin_pairs_r3/README.md)。

## 2026-11-29 — 并行验证推进 R1：代码与交叉覆盖、合并态 CDC、活跃期变频及零延时门级后仿

- 在独立分支 `codex/kws-parallel-verif-r1` 零修改生产 RTL，完成 Questa 44 模块原生代码覆盖率（`-cover sbcef`）、非侵入式 `bind` SVA（含负向变异自检）及 `str1_crv_cross_tb`（90/90 多维交叉 bin 100% 命中，34,758 项检查）。
- 完成合并版 `pulp_soc` 与 49-bit FIFO 的 SpyGlass CDC 扫描（确认 NPU/I2S 跨域归零，定位 V4 JTAG 诊断与 UART 共 193 条待清零项）、整机输出活跃期 6 次动态变频（49 条记录、3 次环回绕）及 `abi2_kws_axi_top` OOC 综合与首轮纯引脚零延时门级后仿（11,446 项检查零 X 态）。
- 记录 5 项新发现问题（`abi2_execute_fabric` 同拍报错死锁、`flush_i` 失效非对称、JTAG/UART 跨复位域、`kws_i2s_async_fifo` 组合读退化 2.5 万 FF、头文件函数稀释覆盖分母）。见[实测报告](../verification/kws_parallel_verif_20261129/README.md)与[版本记录](versions/kws-parallel-verif-r1-20261129.md)。

## 2026-11-29 — Flash 冷启动与 UART 唤醒 PER 整机验收

- F1–F3、P1–P4 及 Flash-P2 全部通过。修复 RUN 期间重复写 UART TX pad mux 引发的访问保护故障。见[逐项结果与修复记录](versions/kws-flash-uart-wake-r1-20261129.md)。

## 2026-11-29 — 逐词覆盖续训

- 从上一轮 120 步模型与静音模板继续全网微调，三帧/27 和原始 VQ01 对照固定，追加 120/300/600 步。新验证十词等量，按录音核对首次正确、词表外误报、重复和延迟。见[结果](../verification/vq01_three27_tune_r2/README.md)与[版本](versions/vq01-three27-tune-r2.md)。

## 2026-11-29 — 三帧/27 微调

- 后续软件微调统一从 VQ01 三帧/27 衡量首个动作，训练全网和静音恢复模板，按同门限复核新录音及词表外误报。见[结果](../verification/vq01_three27_tune_r1/README.md)及[复现记录](versions/vq01-three27-tune-r1.md)。

## 2026-11-29 — VQ01 三帧门限细扫

- 4 至 32 的 29 个整数门限使用相同的 500 ms 时限和开发选点口径，再用新源录音验证。见[逐档结果与代价](../verification/kws_vq01_three_sweep/README.md)及[复现说明](versions/kws-vq01-three-sweep.md)。

## 2026-11-29 — 冻结模型的命令上报对照 R1

- VQ01 与 R5 配对、打散共比较 108 个开发配置。新留出 116 名说话人、163 个目标、297 个词表外片段。严格预算预选中 R5 配对单帧/48 按时正确 18/163，全负零误报。R5 打散五帧/32 正确 38/163，全负误报一次。两套留出 30 条 on/off 反向录音均有逐例复核。见[软件结果](../verification/kws_quiet_events_r1_20261129/README.md)及[复验与归档](versions/kws-quiet-events-r1-20261129.md)。

## 2026-11-24 — STR1 紧凑记录、UART 与整机功能覆盖 R1

- 结果记录由 32 B 改为 16 B，默认 32 槽 L2 环为 512 B。保留全部 12 个原始分数、startup、真实 31 位帧号和 control 中的会话身份。每 10 条发布结果通知 CPU，超时、尾批和压力通知沿用原契约。
- 新增 UART0 uDMA 逐帧 CSV，标称 115200 baud、8N1，最长数据行 74 B。补齐 CPU L2 字节车道和自然对齐半字支持。按裁剪版能力和 I2S 资源就绪顺序启动。
- LabServer Questa 整机 12/12 通过，功能 bin 23/23，CPU 核对 1,386 条记录。真实 TX 引脚逐帧核对 940 条，共 44,935 B，最长数据行 49 B。同录音的 batch1/batch10 串口捕获逐字节一致。见 [验收报告](versions/kws-str1-compact-uart-cov-r1-20261124.md)。

## 2026-11-24 — 全网与学习模板的 on/off 配对实验 R5

- 两种子、两组同预算训练、八个整数检查点。最终训练覆盖 1,035 条不同目标录音，独立盲测覆盖 705 次真实 B 唤醒。
- 同预算打散组首词正确 522/705，配对组 501/705。配对比打散少漏 5/1,000 个目标，OOV 误词帧率从 5.70% 升到 7.34%。当前硬件继续采用 VQ01。见[逐帧结果](../verification/kws_quiet_r5_20261124/README.md)与[版本记录](versions/kws-quiet-pairs-r5-20261124.md)。

## 2026-11-24 — 全网与学习模板的首词顺序及训练时长实验 R4

- 逐例复盘 R3 首词回退的十次实际唤醒，用新说话人录音比较两种训练目标、两个种子及 240/480/720 步，共 12 个整数检查点。
- 锁定专项候选相对 R3 首词正确 71→72/94，漏检 9→7/174，OOV 误词 6.45%→5.80%，首次正确中位数 200→220 ms。官方单段 94.26%→92.89%。保留原联调基线。见 [R4 实验报告](../verification/kws_quiet_r4_20261124/README.md)及[恢复记录](versions/kws-quiet-onset-r4-20261124.md)。

## 2026-11-24 — 静音恢复逐帧评分与全网微调 R3

- 以 STR1 对应的 12 类 A8 分数评估唤醒后的首词、词表外误识和漏检，完成 7 次阶段训练及 9 个整数检查点。
- 锁定全网学习模板在 268 段盲测上达到 84/113 次唤醒首词正确、23/266 次目标漏检、7.00% 词表外主体误词帧；VQ01 分别为 91/113、26/266、9.07%。保留原部署与 RTL。见[逐帧报告](../verification/kws_quiet_r3_20261124/README.md)及[复验版本](versions/kws-quiet-frames-r3-20261124.md)。

## 2026-11-23 — VQ02 静音唤醒联合微调 R2

- 在 VQ01 基础上完成后段三层、全网 44 个带参数层的固定模板与学习模板对照。共 12 次训练。学习起点是 40 维 A8 静音向量，整数导出重建与候选网络相符的模板。
- 预锁定候选在 106 组实际唤醒上复验。后段固定模板首报从 92 增至 94，负例触发从 8 增至 15。后段学习模板为 87，全网候选为 79 至 87。保留 VQ01 RTL 联调基线。
- 12 个整数导出通过逐节点与恢复后续流比对，46 项软件回归通过。见 [实验报告](../verification/kws_quiet_joint_r2_20261123/README.md) 和 [复现版本](versions/kws-quiet-joint-r2-20261123.md)。

## 2026-11-23 — VQ01 静音模板加 50 帧收尾实验版 R1

- 固定当前 ABI2 数值和前端，完成分类头和同预算冻结对照各 9 组微调。VQ01/PQ01 官方有限分类由 2,906/3,081 提升至 2,908/3,081。
- 在开发集选定固定门限 `-2200/-2240`。VQ01 留出集 A/B 检出为 70/71，连续流为 71/71。NN 更新减少 13.36%，B 窗错误事件由 19 次减至 12 次。
- 将模板状态恢复、真实帧号、GAP 原子提交和静音组帧接入生产 RTL。最终特征流与录音背景 PCM 分别通过 307 和 229 组逐位检查。模板装入实测 4,839 周期，支持显式 PULP 实验构建。
- 生产 AXI 包装层通过 229 条稀疏 STR1 结果环检查。默认 VB31 回归、模型身份、协议故障注入及 C 绑定检查通过。质量、完整 CPU/I2S 及物理能耗仍需进一步验收。见 [实验报告](../verification/kws_quiet_h51_vq01_r1_20261122/README.md) 和 [版本与恢复](versions/kws-quiet-h51-vq01-r1-20261122.md)。

## 2026-11-22 — 静音模板微调与 RTL 落地目标交接 R2

- 按交接目标重组：以模板加完整50低帧为微调主候选，经同预算对照研究优选，再冻结接口并推进RTL实现和能耗验证；历史“仅软件”不作为后续限制。
- 新增S0至H2任务书与研究配置草案，写明可微流式/69部署边界、模板随权重更新、公平训练、帧号、安全暂停、完整GAP恢复、唤醒缓存和两条生产路径。
- 补入37项可训练模型源/权重、G1与固定FE缓存、生产NPU RTL、TB/runner及46项PCM fixture；508项单ZIP为613224516 B，旧包不改。
- 新目录恢复9704项并识别1302项重复；QAT加载、960/3093/3081缓存身份、29项软件测试、11个filelist闭包及独立字节一致重建通过。本次未训练、未改RTL或运行EDA。
- 见[任务书](../plans/kws_quiet_template_sw_to_rtl_20261122.md)、[目标版说明](../../releases/kws-silence-handoff-r2-20261122/README.md)和[版本与验证](versions/kws-silence-handoff-r2-20261122.md)。未推送远端。

## 2026-11-22 — 静音门控软件研究交接包 R1

- 打包R1/R2代码、测试、九页Word、报告、FE/ABI依赖、93项fixture及26个原始证据分卷；旧训练工程和用户在研改动未混入。
- 单ZIP为530235172 B，共322项；321个payload逐SHA通过，在新解压目录恢复8763项、识别767项重复字节，29项定向测试通过。
- 仅用包内内容重新生成ZIP，与交付包逐字节一致；清单、打包脚本和原始输入受版本管理，外层ZIP按既有约定位于output/delivery。
- 附目的、结论和后续交接摘要；不新增训练、全量NN实验、RTL修改或物理功耗结论。见[版本记录](versions/kws-silence-handoff-r1-20261122.md)和[包说明](../../releases/kws-silence-handoff-r1-20261122/README.md)。未推送远端。

## 2026-11-22 — STR1 I2S FIFO 载荷缩为 49 位

- FIFO 每槽仅保存会话号低 16 位，保留声道和 32 位原始槽。软件可见编号继续使用完整 32 位。512 槽逻辑存储减少 1 KiB。
- Linux Questa 定向回归覆盖真实 I2S 回绕、前一会话槽拦截、非空启动门控及终态编号字段。12 组 FIFO 压力及 3 项故障注入符合预期。
- [版本与证据](versions/kws-str1-fifo49-r1-20261122.md)。

## 2026-11-17 — V3 SoC 合并整机验收与总结 R1

- 修复启动sanity中串行PULP TAP首次L2写触发的级联仲裁零时间循环；保留五态、优先级、未grant取消和X/Z语义，真实串行旧FAIL/新PASS及两配置2220项差分通过。
- 最终源75组原生Questa编译、六组真实CPU全部通过：9会话、705条逐记录检查；48k门控开/关各199条/20次结果IRQ，batch1为199次；短超时、拒绝/327等待和24→18→18满环恢复通过。
- 开启组CLOSED内95999个串行word及19次IRQ ACK，关闭组CLOSED计数为0；共同golden和同SREC对照通过，无独立payload总线转储或物理节能结论。
- 冻结输入、严格库身份与37项软件门禁、新失败/中止及最终证据均保存；[总结报告](../verification/kws_v3_soc_merge_fullsoc_r1_20261117/README.md)、[Word](../overview/KWS_V3_SoC_merge_fullsoc_report_20261117_R1.docx)及[版本与恢复](versions/kws-v3-soc-merge-fullsoc-r1-20261117.md)。旧release保持，未推送远端。

## 2026-11-17 — 静音门控研究总结报告 R1

- 新增九页Word总结，汇总FE活动信息、三种状态、延迟入睡、R1/R2矩阵、逻辑成本及后续软件顺序；原报告、模型与硬件保持不变。
- 复核252次B错误事件来自170条样本，其中103条也检出正确B；与原3081条有限分类94.32%分开解释，建议先对齐基线再决定微调。
- 明确数值前缀模拟、独立快照验证与预存模板成本三个口径；两张12行矩阵与冻结JSON一致，全部九页已渲染检查。
- 见[版本记录](versions/kws-silence-summary-r1-20261117.md)与[报告](../overview/KWS_NPU静音门控研究总结_20261117_R1.docx)。本次未训练、未运行新的NN/RTL实验、未推送远端。

## 2026-11-17 — CDC 检查与研究总结报告

- 汇总11月11日动态／分层静态检查与11月16日SRAM、复位边界研究，明确2313→148的含义、负向漏检和未完成探索。
- 补齐剩余类别、下一阶段完成判据、服务器报告与冻结证据位置；本次仅整理文档，没有修改RTL或重新运行EDA。
- [总结报告](../overview/KWS_SoC_NPU_CDC检查与研究总结_20261117.md)。

## 2026-11-16 — V3 SoC 门控、裁剪与 JTAG 合并 R1

- 以当前 V3 为主线选择合并 SoC V4 增量；保持 VB31/VP31、N32/M4、STR1、batch10/timeout/尾批/压力、writer 和 CPU ISR/WFI。
- 新增 SYS-I2S 静态供钟、PER 根门控与 APB 联锁，实现 CU 按实际构建掩码准确分类；裁剪四类外设及14个 HyperBus 专用管脚，I2S 地址/事件保持。
- 新增 SoC JTAG 诊断，保留旧调试；NPU 暂停/单步/注入仍未实现。生产清单改由受控输入生成，历史清单归档保持。
- 新源码的定向、层级、完整 CPU 及工具兼容结果和未完成项以[版本记录](versions/kws-v3-soc-merge-r1-20261116.md)为准；不继承 donor 历史 PASS。

## 2026-11-16 — 静音门控状态与收尾成本公平对照 R2

- 固定当前VB31/VP31、BN/ReLU881616、整数FE与ABI2，完成300验证/1000测试关联case；对齐同一门控mask比较冻结、合法重置、预存静音模板与四档收尾。
- 纯零三秒间隔、理想边界下，模板约半秒收尾保留基线检出及错误事件，NN帧减少39.37%；含背景仍新增9个B漏检，实际FE门控也未达到全条件无损。
- 完整静音周期模板比约一秒冻结少49次NN更新，另需一次9804 B源读/目标写；仅逻辑成本证据，未测物理功耗。
- 20项测试、6900列快照证明、21卷5521项归档恢复与四策略逐位重放通过；保留721条弃用数据及123条验证中断记录。未训练、未改硬件、未推送。
- 见[研究报告](../verification/kws_silence_gate_fair_r2_20261116/README.md)、[计划状态](../plans/kws_silence_gate_fair_r2_20261116.md)、[版本与恢复](versions/kws-silence-gate-fair-r2-20261116.md)。

## 2026-11-16 — CDC 分析基础阶段 A R1

- SRAM分析副本通过九组四态差分及两个负向门禁；生产RTL/模型不变。
- 使用官方存储建模，并补齐真实DFT/JTAG及父级复位来源域，静态诊断从旧2313条到当前148条；不是硬件修复数量，也不是CDC签核。
- 两组逐位展开探索主动停止，未计作通过；完整日志与冻结输入均归档。
- 4486个证据文件核验通过；[版本记录](versions/kws-cdc-stage-a-r1-20261116.md)、[架构与后续](../architecture/kws_cdc_stage_a_20261116.md)。仅本地提交，不推送。

## 2026-11-11 — 当前部署模型静音门控软件研究 R1

- 固定VB31/VP31 BN/ReLU881616与ABI2整数FE，完成300条源语音、连续PCM门控/状态恢复及背景/unknown软件评估；未训练、未改RTL/部署模型。
- 固定门限未兼顾弱声与背景休眠；冻结旧词残留、重置冷启动均有风险。相对背景core减少21.04%实帧更新，但未证明无损或物理节能。
- 长静音延迟入睡有小样本候选；保存分卷归档、逐例SHA和失败记录，5项执行器及4项门控测试通过。
- 见[研究与限制](../verification/kws_silence_gate_sw_r1_20261111/README.md)、[版本与恢复](versions/kws-silence-gate-sw-r1-20261111.md)。仅本地提交，不推送远端。

## 2026-11-11 — FIFO 压力、分层 CDC 与整机变频 R1

- 4/8/512槽四种种子压力矩阵及数据/指针负向用例通过；消费valid正反向测试通过。
- 冻结后的真实CPU整机6次变频、20k PCM、24条logits、批量通知与327周期总线等待通过。
- FIFO、会话、wrapper及数字SoC静态诊断已推进；发现静态配置漏检删除valid的变异，未采用整体豁免，未声称CDC签核。
- 生产RTL/模型不变，失败证据保留；[版本记录](versions/kws-fifo-cdc-r1-20261111.md)。

## 2026-11-11 — 硬件复位默认十条通知

- stream_batch_q复位改32'd10，保留软件配置及其他IRQ语义。
- Linux LSF 106864四组定向回归通过，IRQ组233项；新增不配置时第十条触发检查。未重跑整机或静态CDC。
- [版本记录](versions/kws-batch-reset10-r1-20261111.md)；[FIFO/SoC CDC下一步方案](../plans/kws_fifo_soc_cdc_closure_20261111.md)。

## 2026-11-10 — 可配置批量结果通知 R1

- 新增发布数量门槛和SYS周期超时；终态尾批/环压力提前通知，C默认10条、32槽。
- 48k真实CPU对照均199条逐字段正确，结果IRQ从199降至20；20k拒绝恢复/AXI等待、16槽满环后两次STOP恢复通过。
- 218项CSR、writer/guard、四组I2S时钟比、FIFO停钟/复位边界通过；静态SpyGlass已运行但CDC报告未关闭，不能宣称静态签核。
- 1545项证据大小/SHA/CRC复核通过；[版本记录](versions/kws-fullsoc-batch-irq-r1-20261110.md)。未部署VAD、未测功耗、未推送远端。

## 2026-11-10 — 架构与调试进度 Word R3

- 在用户编辑的 R2 基础上生成 10 页 R3，保留原文件及算法、RAM、计算量对比。
- 更新真实 CPU/C 启动、结果中断与 WFI、完整历史真实音频、环满两次恢复，以及后续平台边界；逐页渲染检查通过。
- 仅文档更新，未修改 RTL、未重新运行仿真；见 [文档版本记录](versions/kws-overview-doc-r3-20261110.md)。

## 2026-11-10 — STR1 结果中断与 CPU WFI 验收 R1

- 结果与 producer 的 AXI B 成功退休后置位新 IRQ bit1，经现有 SoC IRQ16 通知；屏蔽保留pending、同拍置位优先。
- 裸机 C 默认短 ISR＋前台排空＋WFI；NPU wrapper/SoC guard 允许必要的运行中 IRQ 服务写，保留其他配置保护。
- 修正 Debug WhereTo 高半部与 ROM 尾部预取的虚假访问故障；共享故障仍显式检查，不屏蔽绕过。
- 四项完整 SoC 回归通过：24条/AXI等待/拒绝恢复、真实48k/199条、环满后两次恢复24＋18＋18条、轮询兼容24条。实际 CPU 睡眠与中断响应已观察。
- 2211项证据校验通过；未改模型/数值/环满策略，没有物理功耗百分比或板级签核结论。见 [版本记录](versions/kws-fullsoc-irq-r1-20261109.md)。
- 实现标签保持不动；被通用ignore排除的校验日志另行显式纳入，完整回执标签为 `kws-fullsoc-irq-r1-verified-20261110`。

## 2026-11-09 — 完整 SoC 长流与裸机 C 验收 R1

- 合成及真实48k音频各199条结果逐项通过，包含各83条完整历史输出；真实音频经I2S pad输入。
- 两会话24+24条及10+10条积压通过；C固件完成非法descriptor恢复、24条结果及327周期AXI等待。
- C运行时环满0x104经正确释放/ACK后重启成功，恢复任务主动STOP并排空15条；保留正常慢消费与环满故障的不同判据。
- 修正验收固件的重复OFFER和completion/producer排空竞态，生产RTL、模型与调度不变。证据2,033文件均校验通过。
- 见 [版本记录与边界](versions/kws-fullsoc-longflow-r1-20261108.md)；唤醒策略按用户决定暂不加入。

## 2026-11-08 — L2 BRAM 临时替代及完整 SoC 综合通过 R1

- 仅在独立试验 filelist 替换 tc_sram；原/新 SRAM 随机及复位对照通过，正式 RTL 不变。
- Vivado 2021.1 整机 OOC 综合成功：157081 LUT、103353 寄存器资源、110.5 BRAM36 等效块、107 DSP；无黑盒。
- L2 实际映射80 RAMB36。仍有47条 pad 三态转换 critical warnings，未做板级时序/布局布线或替代后CPU回归。
- 见 [记录与证据](versions/kws-fullsoc-bram-probe-r1-20261108.md)。

## 2026-11-08 — 完整 SoC KC705 综合试验 R1

- 以 Linux 当前源为基线，实际运行 Vivado 2021.1 / 2023.1.2 全顶层综合，保留 CPU/FPU 与 Macro 数字行为模型。
- 两版本均发现 L2 SRAM 不匹配 BRAM 模板；2023.1.2 后续段错误，没有整机资源或容量通过结论。
- 只在隔离副本进行构建适配，归档失败日志和源哈希；正式 RTL 不变。见 [试验记录](versions/kws-fullsoc-kc705-probe-r1-20261108.md)。

## 2026-11-05 — ABI2 NPU V3 / STR1 时钟扩展 R1

- 统一协议名称与明确的会话版本字段；保留模型 ABI2 和会话 1.1 的兼容线上编码。
- 默认 SoC 内部供钟不变，补齐外部 I2S 配置及失钟报错/隔离/恢复路径。
- 以 Linux 当前仿真工程为准；pulp_npu_v3 仅作参考，不发布其内嵌旧模型。
- 接口与失钟恢复回归通过，Linux 完整 CPU/SoC 正常结束及 STOP 重验均通过；见 [本轮记录](versions/kws-str1-ext-r1-20261105.md)。

## 2026-11-05 — V3 stream_r1 fixture 直接检出交付

- 纳入 93 项冻结 fixture（20,316,796 B），全部与既有 release 清单原字节匹配；不修改 RTL/模型/旧发布。
- 添加 SHA-256 清单和恢复/运行说明；验证文件与模型调度绑定，未重跑 RTL 或门级 SAIF。
- 见 [本轮记录](versions/kws-v3-stream-fixture-r1-20261105.md)。

## 2026-11-03 — 架构说明 R2 补充算法收益与唤醒判定

- 保留原 Word，新增 9 页 R2：解释通道/BN/ReLU、STR1-only、Macro 改配各自的收益。
- 用 V2 冻结源码与当前源码重算 RAM，明确 73952 B 节省中 72704 B 来自有限通路裁剪；保存带源 SHA 的账本。
- 区分有效模型数据下降47.09%、MAC下降12.49%、同N32/M4执行忙周期下降13.05%，不将其写成物理功耗结果。
- 新增 logits 到唤醒事件的阈值、连续命中、重复抑制解释；示例参数不是已实现或已校准策略。
- 见 [R2 记录](versions/kws-v3-overview-doc-r2-20261103.md)。未改 RTL 或模型。

## 2026-11-03 — 面向读者的 NPU 架构与 SoC 进度说明

- 新增 Word 说明，按音频流、因果计算、执行与存储、CPU 会话管理、SoC 调试、后续工作组织。
- 依据 `8b3ae5a` 和历史冻结证据撰写，区分首输出/完整历史、模型数据/预留 RAM、子系统/整芯片验收。
- 仅新增文档和生成脚本，没有修改 RTL、模型或验证状态。见 [文档记录](versions/kws-v3-overview-doc-r1-20261103.md)。

## 2026-11-02 — V3 完整 SoC CPU 流式联调 R1

- 修复 CPU 指令 guard 对调试代码区的误拒绝，显式声明 uDMA stream valid；保留 FPU/fpnew。
- CPU 完成模型装载、I2S 时钟准备、资源申请、STR1 提交、逐 logits 比较、停止、排空和 ACK。
- LSF/Questa 完整清单编译展开通过；20k PCM/24 records 与 CPU STOP/9 records 均 PASS。
- 新增 Linux/LSF runner、RV32I 验收固件和串行音频测试台，保存失败及成功证据。
- 仅为合成 PCM 数字功能验收，实体 Macro、板级时钟/麦克风、FLL、STA/功耗门禁保留。
- 见 [完整记录](versions/kws-v3-fullsoc-cpu-r1-20261102.md)。本轮未推送远端。

## 2026-10-28 — V3 生产 RTL 目录整理 R1

- 55 个生产/共享文件迁入 `rtl/kws/`，同步 filelist、include、脚本和 SoC 699/798 清单；旧 finite/A24 留在 `rtl/v1/`。
- 159 项 HDL/规格/生成文件内容等价检查、77 份 filelist、73 项软件、57 项 FE 审计、完整特征流和7个SoC生命周期回归通过。
- 连续FE/ring与SoC分组编译通过；原fpnew展开限制和旧initial政策诊断保留，失败日志已归档。
- 产品仍为V3，新建目录整理标签，不移动已有发布标签。见 [R1 记录](versions/kws-rtl-layout-r1-20261028.md)。

## 2026-10-28 — V3 G5/G6 活动量、长流与交付归档

- 48000 PCM产生299帧/199条record，逐位比较、多次ring回绕和最终源码7个生命周期场景通过。
- 同N32M4的真实静音/关键词活动对照显示执行周期约下降13.3%；不将proxy宣称为mW。
- 17份RTL报告认证；保留失败、综合与完整SoC fpnew展开失败记录。8个新分卷及G1模型归档支持恢复。
- 独立导出43e2c29并恢复7610项资产；软件、packed和identity RTL复验通过。3项旧回归输入单独补包，首次失败保留。
- 逻辑RAM66300B；示例FPGA综合完成但临时IO hold仍为负，未做物理签核。见 [V3 交付记录](versions/kws-v3-20261028.md)。
- 已发布并经ls-remote核对：feature分支与`kws-v3-20261028`为`deadf01`，源码标签为`d702076`；
  保留31项远端适配，无target外改动。见[本地发布回执](evidence/kws-v3-remote-receipt-20261028.json)，冻结标签不移动。

## 2026-10-28 — V3 G2—G4 数字 RTL 与 STR1-only 接入

- 实现 VB31 默认、N32/M4 profile 和全 SoC 宽度传播；生产顶层删除 finite 实例并拒绝旧入口。
- 四种模型/Macro组合逐位比较通过；K边界、取消、零LUT发布负向检查、真实SoC生命周期通过。
- 36000 PCM 连续测试通过；48k、活动量、恢复与最终发布继续由G5/G6收口。
- RAM声明容量66300B；完整SoC仍受原fpnew展开问题限制。见 [RTL阶段记录](versions/kws-v3-rtl-g4-20261028.md)。

## 2026-10-28 — V3 G0/G1 部署模型数值验收

- 用户批准实施；冻结新模型来源，完成固定 FE 训练校准与 69 算子 ABI2 编译，身份 VB31/VP31。
- 新镜像 5536 B 权重、880 条参数、无 LUT；12 样本全层 packed 比较及连续参考通过。
- v0.01 测试集 2906/3081，较同 FE 浮点下降 0.162285 个百分点，通过用户确认的 0.5 门槛。
- 56 项旧工具回归通过；RTL/SoC 改造仍在推进，尚未发布完整 V3。见 [G1 记录](versions/kws-v3-model-g1-20261028.md)。

## 2026-10-28 — V3 统一计划与新模型来源审计

- 新增[统一迁移计划](../plans/kws_v3_integrated_migration_v1.md)，整合 STR1-only、N32/M4/R18
  与新 6380 参数 BN/ReLU 881616 模型；明确复用计算架构、重新生成 ABI2 部署图和模型身份。
- 新源包 37 项 SHA、8 条整数 golden 与独立 QAT 加载通过；完整 4890 条精度仅引用包内报告，未重跑。
- 审计工具推导新图 21840 MAC/帧、19 CIM、最大 K32；N32M4 下 1072 次编程/271 次compute每帧，
  非 RTL 周期/功耗测量。原始权重 6804→5536，不将训练参数数量当成硬件存储容量。
- 明确 Q20 与 ABI2 非逐位等价、固定FE需要对齐、编译器及SoC身份存在CAF1硬编码；保留准确率/功耗门禁。
- 本轮不修改生产 RTL、模型、ROM，不推送远端；新模型目录仍未跟踪，实施 G0 须独立归档来源。
  详见[本轮版本记录](versions/kws-v3-integrated-plan-v1-20261028.md)。

## 2026-10-28 — N32/M4/R18 Macro 改配方案 v1

- 新增[完整实施方案](../plans/kws_macro_n32_m4_migration_v1.md)，覆盖 profile 单一事实源、
  接口宽度、engine 缓存/编程/M4 分包、模型准入、SoC 全链路、验证与独立恢复。
- 以当前 V2 双模式为起点，R18/row0 和现有数值保持为目标；V3 删除 finite 独立验收。
- 解码 CAF1 69 条 ROM，确认 19 个 CIM descriptor 的最大 K32；稳态事务推导为
  OC组42→75、编程1344→1200、compute167→302，均不是新 RTL 周期实测。
- 本轮只修改文档；N32/M4 RTL、仿真、性能和物理验收均未实施。详见
  [本版文档记录](versions/kws-macro-n32-m4-plan-v1-20261028.md)。未推送远端。

## 2026-10-27 — 产品 V2 冻结发布与 V3 计划

- 用户授权当前实现上传 NebulaCore；新增 [V2 发布记录](versions/kws-v2-20261027.md)，
  区分产品 V2、历史 v0.5、数值 ABI2 和 STR1 1.1，不移动旧 tag/release。
- 修正根 README 的“因果尚未实现”过时入口，整理版本导航；生产 RTL、模型与 ROM 不变。
- 新增 [V3 STR1-only 计划](../plans/kws_v3_str1_only_plan.md)，明确删除 finite 专用 RAM/控制路径，
  保留持续 I2S、可控停机、模型检查和资源回收；67548 B 是待实施目标，不是现有容量。
- 本次发布映射与检查见发布证据；不以文档更新或历史报告声称新 RTL/全芯片验证通过。
- 发布完成：远端分支及 `kws-v2-20261027` 均核对为 `8094bd7`，源 tag 为 `1323dfa`；
  [本地发布回执](evidence/kws-v2-remote-receipt-20261027.json)追加事实，不移动冻结标签。

## 2026-10-26 — 当前源码与SoC交接说明打包

- 新增根目录`SOC_INTEGRATION_HANDOFF_20261026.md`，说明SoC逐文件改动、架构、启动/结束流程、
  已有测试数据、已修复问题、剩余边界及解压后的复验入口。
- 完整受控源码、文档/PDF、模型资料和历史release打为ZIP，加入逐文件SHA清单及校验工具。
  本次不修改RTL、不重跑硬件仿真、不提升原有验收结论；详见[交付记录](versions/kws-source-delivery-20261026.md)。
- ZIP固定提交`754c75a`，4530个文件及根清单，527.37 MiB；逐项SHA、完整Git树和RTL705/SIM804依赖存在性检查通过。

## 2026-10-24 — STR1 1.1 SoC 联合实现 v0.5

- 用户批准整体实施，并明确暂缓麦克风/时钟、CPU启动工具链和Macro实体参数。
- 正式清单选择根目录CAF1，默认开启三使能，保留原SoC快照；补入原清单漏列的GPIO和CPU wrapper。
- 修改mailbox流式准入、能力bit1、audio-ready、DMA停机顺序，区分外部quiesce与CPU reclaim。
  处理CLAIM/RELEASE回收竞争，真实I2S配置和串行接收，64位计数、错误发布及ring消费。
- 新增C11会话驱动；7个模块top、7个SoC子系统场景、67项C mock和26项Python测试通过。
  连续20640 PCM生成28条记录并完成ring回绕，后续两条finite通过；首输出约1.0192秒、间隔约10ms。
  全SoC源编译完成，但完整展开仍被原fpnew包的XSim兼容问题阻挡，不宣称整芯片demo。
  8页PDF、失败保留和独立恢复结果见[本版记录](versions/kws-soc-str1-v0.5-20261024.md)。
- 模型/Hamming FE/算术/ROM不变；不宣称CPU boot、实体Macro或物理签核；未推送远端。
- 交付提交`65e3834`独立恢复通过：8包14492资产、21份报告来源SHA、1176项源码/集成资料原字节，
  schema/清单生成和67项C主机mock复验均通过；完整展开的failed状态保持不变。
  `kws-soc-str1-v0.5-r1-20261024`追加被通用ignore排除的恢复日志；原标签、RTL和归档不变。

## 2026-10-23 — NPU侧SoC wrapper v0.4与实际SoC边界检查

- 用户批准实施，先完成NPU；随后提供SoC filelist并授权简单运行。
  新增147端口wrapper，有限窗/流式共用执行fabric、模型存储和Macro接口。
- 新增STR1 schema及生成绑定、模型发布/generation、CU资源生命周期、异步I2S FIFO、
  显式PCM格式、L2结果ring、AXI事务仲裁和C侧装载/描述符辅助函数。
- 顶层混合任务通过真实PCM特征/logits逐字节比较；补充ABORT、quiesce、错误seq检查。
  修正第二条邮箱有限任务被旧CSR结果保持阻塞，以及完成后残留cancel状态。
- 真实SoC mailbox/adapter/DMA guard组合通过两条4040/16普通任务；负例证明旧mailbox
  拒绝STR1、能力位被截断。审计677项RTL/778项SIM清单，无源文件缺失。
- SoC原文件未修改；默认仍选旧NPU且开关关闭，不宣称完整CPU/I2S系统demo通过。
  软件/工具26项单元测试通过，详细证据和限制见[本版记录](versions/kws-soc-npu-v0.4-20261023.md)。
  模型/ROM数值不变；新release保存本轮成功及失败证据。未推送远端。
- 实现提交`58933dd`独立恢复通过：9包3625资产、23份报告来源哈希，61份生产文件
  与最终mixed仿真原字节一致；schema、嵌套include单测和C语法复验通过。

## 2026-10-23 — CAF1默认构建 v0.3与SoC接入方案

- 默认流式profile、RTL/STA runner选CAF1/CFP1；提交已认证CAF1 ROM原字节，
  不改变模型/FE/算术。旧ROM保持原样，用`--legacy-profile`显式回归。
- 25项单元测试通过；默认及legacy控制器仿真、默认特征短测、默认PCM编译/展开、
  默认及legacy STA输入冻结共6步通过。未重跑完整PCM或综合，不借用历史报告证明新构建。
- 初次测试的Windows临时目录ACL失败与修复后的通过日志均保留；新证据另立归档。
- 独立检出`8114089`恢复四包、本版895项资产SHA与5项profile测试通过；
  认证ROM保留CRLF原字节，Git诊断属性单独修正，完整差异检查通过。
- 核对用户提供的SoC RTL：旧内置NPU为schema 7，扩展CU/I2S输出绑0；
  mailbox固定4040/16、两层能力屏蔽、活动task写保护和DMA停机协调已纳入方案。
  DMA guard实际是L2区间保护，无需仅为结果ring扩大地址白名单。
- SoC RTL本轮保持原样；实施须用户认可。未推送远端。
- 详见[本版记录](versions/kws-caf1-default-v0.3-20261023.md)及
  [SoC接入方案](../plans/kws_caf1_soc_integration_v1.md)。

## 2026-10-20启动，2026-10-21收尾 — 固定FE校准 v0.2

- 按用户选择保留现有Hamming固定FE，使用v0.01训练划分960条样本校准81个边界。
- CAF1/CFP1使用独立模型、image与schedule身份；权重、BN及FE不变，本轮不微调。
- 完整validation为2966/3093，冻结后的test为2969/3081；同FE浮点test为2970/3081。
- 新模型实际G4六步、PCM三种模式通过；三秒48,000采样→299帧→199组logits，
  25MHz/16kHz零采样deadline miss。首logits有效1.01920756秒，结果间隔约10ms。
- RAM数组62,364 B，稳态24,956 MAC/帧；组合顶层综合和逐位仿真绑定同一DUT源码。
  保留负hold slack及未进行物理签核的限制，不用有效写payload假充总内部带宽。
- 增加独立GAP/logit/窗口标签checker负例；修复负例审核的超时误通过风险，
  相关27项测试通过，Windows进程清理两项沙箱失败与权限复测均保留。
- 首次独立恢复数值检查通过，但发现PCM filelist的Git换行转换导致原字节身份不符；
  保留失败和54项诊断，仅为该文件增加原字节保留属性。修复提交`58beded`的独立复验
  25步全部通过，四包6,241文件恢复、12条finite零差异、54份PCM来源原字节匹配。
- 本地标签`kws-causal-fixed-fe-v0.2-20261020`保存本轮交接状态；未推送远端，
  不包含尚未实施的流式SoC wrapper、连续触发指标或物理签核。
- 详见[固定FE v0.2记录](versions/kws-causal-fixed-fe-v0.2-20261020.md)。

## 2026-10-20 — 全因果 characterization v0.1（特征域完成）

- 新增显式 causal_w/ABI2.1 能力；修改时间寻址与流式上下文，并保留旧模型路径。
- 新 full seed0 硬件 W8A8 characterization 镜像及独立图/packed 软件闭环已形成。
- 360/173帧真实RTL分别输出260/73组结果；逐列/PRE_LUT/GAP/logits零差异，
  背压、abort/restart及两个真实数值故障注入通过。旧ABI 32项与旧ROM控制器通过。
- 新归档保存2,488文件及成功/失败运行，ZIP SHA和恢复命令见版本记录。
- v0.1精度/PCM未验收，另建v0.2完成用户选定的固定FE适配；综合估计不构成物理签核。
- 详见[阶段记录](versions/kws-causal-characterization-v0.1-20261020.md)。

## 2026-10-20 — 默认远端切换与 NebulaCore 发布

- 用户指定 `CIM-Arch-Lab/NebulaCore` 的 `feature/nc-a0-abi2-w8a8-e2e`
  为后续“提交远程仓库”的默认目的地；`origin`切换到该仓库，旧远端保留为`legacy-npu`。
- 沿用远端 `targets/nc_a0_single_macro/` 布局；保留其他target、远端独有文件和历史。
- 当前独立项目的代码、文档、算法证据及版本归档一起纳入发布；原3个版本tag保持不动。
- 不改变RTL、ABI、模型或调度。发布流程与验收范围见
  [远端发布记录](versions/kws-nebulacore-publication-20261020.md)及[操作说明](REMOTE_PUBLISH.md)。

## 2026-10-20 — 迁移计划与架构文档 v1.0

- 标签：`kws-causal-plan-v1.0-20261020`；父基线：
  `kws-noncausal-baseline-r1-20261020`（`5c02e2d`）。
- 新增当前RTL架构记录、全因果迁移计划、版本制度、逐版记录模板和新对话入口。
- 恢复演练原始TXT/JSON证据与SHA一起保存，Git属性禁止改写其换行。
- 迁移计划覆盖模型/前端/整数域适配、ABI、导出编译、时间调度、状态存储、
  RTL控制、独立参考、TB、恢复、性能测量和G0–G6门禁。
- 明确首判决与历史预热是不同边界；有限语句状态不能代替持续滑窗容量。
- 本版未改变RTL、生产模型、调度或ABI。详细内容与实际检查见
  [本版记录](versions/kws-causal-plan-v1.0-20261020.md)。

## 2026-10-20 — 基线恢复完整性修订 r1

- 标签：`kws-noncausal-baseline-r1-20261020`；
  commit：`5c02e2def78311d01eae035d32b600bae3703b4b`；父提交：`acd89c6`。
- 首次独立恢复演练发现29个算法manifest要求的原始日志被`*.log`规则忽略。
  精确补齐29个原文件，合计2,234,577 B，包括必须存在的空日志。
- 不修改交付manifest/checker，不移动旧标签；RTL、模型、调度、release均不变。
- 推荐恢复与因果迁移以r1为基线。失败记录与修复后复验同时保留，见
  [r1记录](versions/kws-noncausal-baseline-r1-20261020.md)。

## 2026-10-20 — 冻结现有非因果RTL与恢复资产

- 标签：`kws-noncausal-baseline-20261020`；
  commit：`acd89c69c34a090307c4e341020157800fbb0e07`；父提交：`6d52906`。
- 将工作区已有但尚未提交的连续FE、stream NPU、ABI2相关优化、TB、脚本、
  规范和实验交付资料纳入Git。**这些是此前已完成工作的冻结，不是本次重新实现。**
- 保存生产镜像、认证fixture、流式fixture和关键历史证据；新增按SHA校验、
  不覆盖冲突文件的恢复工具及5项保护测试。
- 为哈希认证的交付包和生成ROM设置保留原始字节的Git属性。
- 此版本仍为58-hop前视、101帧滑动GAP的非因果模型。详细范围见
  [基线记录](versions/kws-noncausal-baseline-20261020.md)。

## 既有 Git 历史索引

以下日期和标题来自本仓库已有提交，保留其原始历史，不倒填未存在的细分提交。
2026-09-21之后到本次冻结前的工作，部分有逐日实验文档但没有独立Git提交；
因此不能凭文档日期声称能恢复每一天的完整代码。部分历史runner保留了局部
源快照，可用于定位对应仿真版本，覆盖范围以其manifest为准。

| 日期 | commit | 原始提交内容 |
|---|---|---|
| 2026-08-05 | `2bea439` | Initial single-Macro NPU RTL scaffold |
| 2026-08-05 | `0d0ddb9` | Add XSIM regression and VCS-ready flow |
| 2026-08-10 | `6dfa04f` | complete provisional single-macro data path |
| 2026-09-01 | `e4806b4` | descriptor-driven KWS NPU v1.1 N64/M8 baseline |
| 2026-09-02 | `e23e64b` | full69 RTL trace and ABI2 W8A8 toolchain |
| 2026-09-07 | `cb8cdb6` | complete ABI2 W8A8 69-op RTL E2E |
| 2026-09-21 | `6d52906` | current ABI2 RTL, UVM verification and interface docs |

查看任一旧提交：`git show --stat <commit>`。恢复代码与资产的步骤见
[版本管理说明](README.md)；本次新增release不能自动补齐所有更早版本当时的
未保存外部模型、数据和EDA环境。
