# kws-v3-uvm-signoff-r1-20261205

- **日期**：2026-12-05
- **分支**：`codex/kws-v3-uvm-signoff-r1`（基于 `409770c`，并合入 `a7a9a61` 的 `VQ04/PQ04` ABI2/STR1 配置、`abi2_kws_pulp_adapter` 白名单与 `kws_command.h`）
- **实测报告**：`docs/verification/kws_v3_uvm_signoff_20261204/README.md`
- **机器可读证据**：`docs/verification/kws_v3_uvm_signoff_20261204/campaign_ledger.json`、`v3_vplan_traceability_20261205.json`、`docs/verification/kws_v3_codecov_waivers_20261204.json`

## 变更与交付摘要

1. **标准化 KWS V3 STR1 UVM 1.2 验证环境重构（`tb/v3/str1_uvm/` + `tools/gen_kws_v3_uvm_ral.py`）**
   - 严格区分 `uvm_component` 树与 `uvm_object` 配置/事务/RAL/冻结 Golden 容器，新建可复用 `kws_v3_str1_env`、`kws_v3_virtual_sequencer`、6 套 V3 接口 Agent（AXIL / L2 Reactive AXI4 + 16B Ring Monitor / CU Task + Reactive RM Slave / PER 4-Phase Gate / Async I2S / N32M4 CIM Macro）、Schema 自动生成的 `kws_v3_uvm_ral_pkg`、`kws_v3_session_collector`、`kws_v3_stream_ref_model`、`kws_v3_ring_scoreboard`、`kws_v3_protocol_checker`、`kws_v3_coverage_collector`。
2. **新增补洞 Pattern 与增强 SVA（`SCN-SUB-01~05`、`SCN-SOC-01~04`）**
   - `tb/v1/soc/sva/kws_str1_sva_binds.sv` 扩展至 8 大核心模块（新增 `abi2_execute_fabric` B-01 守恒、`kws_soc_resource_ctrl` step-29 隔离静默、`kws_soc_stream_session` `per_sleep_ok_o` 安全断言）。
   - `tb/v1/soc/str1_crv_cross_tb.sv` 补齐 `u_top` Gen1/Gen2 16,600 样本逐字节 A8 Logits Golden 比对与 `cg_wrapper_multicross`。
   - 新增 `tb/v3/directed/kws_v3_corner_closure_tb.sv`（205 项检查）与 `tb/v3/directed/kws_v3_cim_fabric_closure_tb.sv`（15 项检查），补齐资源控制器 34 步、`kws_soc_pcm_session` 全状态、FE 极值与错误、`B-04` FWFT FIFO 边角及 `abi2_cim_dense_engine` 4 个 `ST_ABORT_*` 状态。
3. **LSF 集群大规模回归与 71-UCDB `+cover=sbceft` 全库合并**
   - UVM Tier-1（RAL+E2E、Scoreboard 负测自证、资源竞态、故障与 Macro 背压、3 象限 Cross 闭合）+ **32/32 随机种子 CRV**（192 个会话，0 新 RTL Bug，0 SVA 违例）+ **4/4 `VQ04` `QUIET_ENABLE=1`**（229 条稀疏流逐字节核对 + 第 283 帧 4,839 拍恢复中途 `abort/flush_i/i2s_fault` + 免重装恢复）+ 25/26 既有单元/流式/SoC TB + `SOC_AUX`（12 组 FIFO + JTAG + Subword Guard）+ **3/3 干净 Full-SoC 整机**（`Flash-P2`、`Timeout-Tail`、`Recovery+BusWait`，均 `passed=True` 且 `production_source_unchanged=True`）全部通过。
   - 71 个同源 `+cover=sbceft` UCDB 合并并应用 `W-COV-01/02` 后：全部 8 组功能覆盖与多维 Cross 达 **100.00%**；45 个活跃生产 DU 视图总覆盖达 **80.07% (`sbcef`) / 77.69% (`sbceft`)**，**可达 FSM States 265/265 = 100.00%（23/23 FSM 模块满贯，含 `W-COV-04`）**，Statements **92.50%**，Branches **87.81%**，实测 Toggles **63.43%**（算术核心 90%–99.86%）。
   - VPlan 审计 `v3_vplan_traceability_20261205.json` 覆盖 10 大需求簇、12/12 `ERR_*` 错误码，0 漏测。
