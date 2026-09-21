# ABI2 异常矩阵可执行用例索引

本索引对应统一 runner 的 55 项和独立 configreset runner 的 4 项，共 59 项定向运行。仅列实现与重跑入口，不自行宣称 PASS；实际状态见 [阶段报告](../../output/abi2_exception_matrix_report_20260920.md) 和联合审计。当前默认源码基线为 [recovery-final](abi2_verification_baseline_recovery_final.json)。

在仓库根目录运行，例如：

```powershell
E:/miniconda/python.exe scripts/run_abi2_uvm_exception.py --case prefreset_flush_descriptor
E:/miniconda/python.exe scripts/run_abi2_uvm_exception.py --group reset_flush
```

不指定 case/group 将运行全部 55 项。每次使用独立 build 目录，保留工具版本、完整命令、seed、源码/fixture SHA256、日志与 report.json；不修改正在执行的源码/输入。`--seed` 记录仿真 seed，本清单仍是定向场景，不能把改变 seed 等同于实现随机覆盖。

源码目录：[tests/w3](../../tb/v1/abi2_uvm/tests/w3)、[collectors](../../tb/v1/abi2_uvm/collectors)、[memory agents](../../tb/v1/abi2_uvm/agents/memory)。下面 test 名可直接在 tests 目录检索，plusargs 由 runner 自动配置。

## config（8 项）

| --case | UVM_TESTNAME | 自动场景参数 |
|---|---|---|
| `metadata` | `abi2_uvm_w3_metadata_noop_test` | — |
| `address` | `abi2_uvm_address_edge_test` | — |
| `busy` | `abi2_uvm_busy_config_test` | — |
| `commitreject` | `abi2_uvm_commit_reject_test` | — |
| `config_pre` | `abi2_uvm_config_flush_test` | `ABI2_D08_CASE=pre` |
| `config_post` | `abi2_uvm_config_flush_test` | `ABI2_D08_CASE=post` |
| `config_visible` | `abi2_uvm_config_flush_test` | `ABI2_D08_CASE=visible` |
| `config_metadata` | `abi2_uvm_config_flush_test` | `ABI2_D08_CASE=metadata` |

## abort（8 项）

| --case | UVM_TESTNAME | 自动场景参数 |
|---|---|---|
| `abort_completion` | `abi2_uvm_completion_abort_test` | `ABI2_ABORT_PHASE=completion` |
| `abort_read` | `abi2_uvm_compute_abort_test` | `ABI2_ABORT_PHASE=read` |
| `abort_compute` | `abi2_uvm_compute_abort_test` | `ABI2_ABORT_PHASE=compute` |
| `abort_late` | `abi2_uvm_late_abort_test` | `ABI2_ABORT_PHASE=late` |
| `abort_aw` | `abi2_uvm_write_abort_test` | `ABI2_WRITE_ABORT=aw` |
| `abort_w` | `abi2_uvm_write_abort_test` | `ABI2_WRITE_ABORT=w` |
| `abort_split` | `abi2_uvm_write_abort_test` | `ABI2_WRITE_ABORT=split` |
| `ar_abort` | `abi2_uvm_ar_abort_test` | — |

## ownership（8 项）

| --case | UVM_TESTNAME | 自动场景参数 |
|---|---|---|
| `d10fault` | `abi2_uvm_d10_fault_test` | — |
| `d11fault` | `abi2_uvm_d11_fault_test` | — |
| `d11flush` | `abi2_uvm_d11_flush_test` | — |
| `missinglast` | `abi2_uvm_missing_last_test` | — |
| `missingflush` | `abi2_uvm_missing_flush_test` | — |
| `dualfault` | `abi2_uvm_dual_fault_test` | — |
| `d12_late` | `abi2_uvm_d12_fault_test` | `RECOVERY=late` |
| `d12_flush` | `abi2_uvm_d12_fault_test` | `RECOVERY=flush` |

## input（3 项）

| --case | UVM_TESTNAME | 自动场景参数 |
|---|---|---|
| `paramfault` | `abi2_uvm_paramfault_test` | — |
| `preflight` | `abi2_uvm_preflight_test` | — |
| `readmatrix` | `abi2_uvm_readmatrix_test` | — |

## write（6 项）

| --case | UVM_TESTNAME | 自动场景参数 |
|---|---|---|
| `write_aligned_2` | `abi2_uvm_writematrix_test` | `WRITE_PLACEMENT=aligned` / `WRITE_RESPONSE=2` |
| `write_aligned_3` | `abi2_uvm_writematrix_test` | `WRITE_PLACEMENT=aligned` / `WRITE_RESPONSE=3` |
| `write_first_2` | `abi2_uvm_writematrix_test` | `WRITE_PLACEMENT=first` / `WRITE_RESPONSE=2` |
| `write_first_3` | `abi2_uvm_writematrix_test` | `WRITE_PLACEMENT=first` / `WRITE_RESPONSE=3` |
| `write_last_2` | `abi2_uvm_writematrix_test` | `WRITE_PLACEMENT=last` / `WRITE_RESPONSE=2` |
| `write_last_3` | `abi2_uvm_writematrix_test` | `WRITE_PLACEMENT=last` / `WRITE_RESPONSE=3` |

## last（6 项）

| --case | UVM_TESTNAME | 自动场景参数 |
|---|---|---|
| `last_early_first` | `abi2_uvm_lastmatrix_test` | `LAST_KIND=early` / `LAST_POSITION=first` |
| `last_early_middle` | `abi2_uvm_lastmatrix_test` | `LAST_KIND=early` / `LAST_POSITION=middle` |
| `last_early_last` | `abi2_uvm_lastmatrix_test` | `LAST_KIND=early` / `LAST_POSITION=last` |
| `last_missing_first` | `abi2_uvm_lastmatrix_test` | `LAST_KIND=missing` / `LAST_POSITION=first` |
| `last_missing_middle` | `abi2_uvm_lastmatrix_test` | `LAST_KIND=missing` / `LAST_POSITION=middle` |
| `last_missing_last` | `abi2_uvm_lastmatrix_test` | `LAST_KIND=missing` / `LAST_POSITION=last` |

## reset_hard（6 项）

| --case | UVM_TESTNAME | 自动场景参数 |
|---|---|---|
| `reset_hard_ar` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=hard` / `RESET_PHASE=ar` |
| `reset_hard_read` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=hard` / `RESET_PHASE=read` |
| `reset_hard_compute` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=hard` / `RESET_PHASE=compute` |
| `reset_hard_aw` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=hard` / `RESET_PHASE=aw` |
| `reset_hard_w` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=hard` / `RESET_PHASE=w` |
| `reset_hard_b` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=hard` / `RESET_PHASE=b` |

## reset_flush（6 项）

| --case | UVM_TESTNAME | 自动场景参数 |
|---|---|---|
| `reset_flush_ar` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=flush` / `RESET_PHASE=ar` |
| `reset_flush_read` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=flush` / `RESET_PHASE=read` |
| `reset_flush_compute` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=flush` / `RESET_PHASE=compute` |
| `reset_flush_aw` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=flush` / `RESET_PHASE=aw` |
| `reset_flush_w` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=flush` / `RESET_PHASE=w` |
| `reset_flush_b` | `abi2_uvm_resetmatrix_test` | `RESET_KIND=flush` / `RESET_PHASE=b` |

## prefreset（4 项）

| --case | UVM_TESTNAME | 自动场景参数 |
|---|---|---|
| `prefreset_hard_descriptor` | `abi2_uvm_prefreset_test` | `RESET_KIND=hard` / `RESET_PHASE=descriptor` |
| `prefreset_hard_parameter` | `abi2_uvm_prefreset_test` | `RESET_KIND=hard` / `RESET_PHASE=parameter` |
| `prefreset_flush_descriptor` | `abi2_uvm_prefreset_test` | `RESET_KIND=flush` / `RESET_PHASE=descriptor` |
| `prefreset_flush_parameter` | `abi2_uvm_prefreset_test` | `RESET_KIND=flush` / `RESET_PHASE=parameter` |

## 并发执行和失败处理

统一 runner 支持 `--workers 1..6`，默认 1；本轮 16 GB 机器采用 `--workers 4`。每个 worker 独立编译、展开、快照及 CWD，任务通过队列分配，避免共享 XSim 生成物。首个失败停止派发后续用例，已运行项完成后保存报告；未跑满所选集合必定整体 FAIL。不要在运行中编辑捕获的 RTL、TB、runner、fixture 或基线文件。一次通过只对应当次 seed=1 的定向集合。

```powershell
E:/miniconda/python.exe scripts/run_abi2_uvm_exception.py --workers 4
E:/miniconda/python.exe scripts/run_abi2_uvm_configreset.py
```

## 单独执行的配套门槛

### 配置在途硬复位（4 项，真实 DUT）

运行 `E:/miniconda/python.exe scripts/run_abi2_uvm_configreset.py`，或加 `--case pre|post|visible|metadata` 选择单项。四个时刻分别是 COMMIT 发布前、发布后响应前、BVALID 背压、metadata 生效后响应前。使用 `abi2_uvm_configreset_test`，复位后检查配置失效/START 拒绝、完整重装及成功推理。它们独立于上述 55 项，分别保留配置事务与运行中 job 的取消账本；最终联合审计同时要求这四项。

- `scripts/run_abi2_exception_units.py`：23 项普通 SV RTL 单测，包含新增 hard cancel 边界。
- `scripts/run_abi2_dma_d10.py` / `run_abi2_dma_d11.py` / `run_abi2_dma_d12.py`：分别 12/10/36 项 DMA-only；指定 `--baseline docs/verification/abi2_verification_baseline_recovery_final.json`。
- `scripts/run_abi2_uvm_paramfault_selftest.py` / `run_abi2_uvm_matrix_selftest.py`：12/9 项 synthetic checker 自测；同样指定当前 `--baseline`，不计作 DUT 推理。
- `scripts/run_abi2_exception_host.py`：28 项 host oracle/证据门槛测试；不计 SV 仿真。
- `scripts/audit_abi2_exception.py`：重新读取原始日志、检查完整场景集合与当前哈希；要求显式提供 UVM、unit、selftest 和 DMA 报告，不使用单纯 PASS 总数替代检查。
