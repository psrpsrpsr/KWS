# KWS 固定 69 条指令的执行功能覆盖

本范围独立于 ABI2 控制/异常恢复的 **129 bins**。它检查冻结 sample0 KWS 程序的真实执行事件，分母固定为 **69 descriptor × {accept, successful_retire} = 138 bins**。不得把两种分母混算，也不得把此指标称为完整网络数值或所有算术 corner case 的覆盖率。

## 采样与身份

新增 HDL passive module [abi2_kws_execution_observer.sv](../../tb/v1/abi2_uvm/execution/abi2_kws_execution_observer.sv)，通过额外根顶层 [abi2_kws_execution_coverage_top.sv](../../tb/v1/abi2_uvm/execution/abi2_kws_execution_coverage_top.sv) 读取现有单个 DUT。没有新驱动、没有新 DUT、没有修改生产 RTL，也没有使用 `bind`。

实际层次是 `abi2_uvm_exception_top.harness.dut.u_core`。在与 DUT 相同的时钟上升沿、NBA 更新之前读取握手；复位或 `child_flush` 优先取消上下文。

| 事件 | 真实信号 | 校验与计数 |
|---|---|---|
| 开始执行 | `sequencer_start_valid_to_sequencer && sequencer_start_ready` | 绑定本地 epoch/submission、实际 job ID、69 条指令及 model/program/profile 身份 |
| 指令接收 | `sequencer_command_valid && sequencer_command_ready` | 保存实际 command；校验 job/descriptor/op_tag、顺序、opcode、engine、flags 和 output count；命中 bin `2*descriptor_index` |
| 成功退休 | `fabric_retire_valid && fabric_retire_ready` | 必须匹配同一条 pending command，error=0，produced_count 正确；命中 bin `2*descriptor_index+1` |
| 执行结果 | `sequencer_result_valid && sequencer_result_ready` | 逐作业检查完整 69 次接收/退休、19 CIM/50 NFU、44 barrier/20 swap |
| 取消 | reset / `child_flush` | 清除 pending，生成新 epoch；后续相同 job ID 不能完成旧指令 |

`abi2_job_sequencer` 的 ST_ISSUE/ST_WAIT_RETIRE 状态互斥，每次只有一条指令在途。使用 fabric retirement 而非单个 engine done，因为 fabric 还要等待输出提交和资源静止。握手停顿不会重复采样。

原生 covergroup `instruction_execution` 包含 `cp_descriptor` 的 69 bins、`cp_event` 的 2 bins 及 `descriptor_event` cross。两个维度的独立权重为 0，cross 的 138 个组合构成分母。每个实际事件同时生成审计日志，主机重新检查事件顺序、身份、计数和原生百分比。

## 独立预期映射及合法分母

[abi2_kws_execution_coverage.py](../../tools/abi2_kws_execution_coverage.py) 验证冻结 fixture manifest、model image、program sidecar 和 descriptor/index 文件的 SHA-256；用 [ABI2 JSON specification](../../spec/abi2/kws_npu_abi2.json) 的 word/lsb/width 独立解码指令。spec SHA 必须等于认证 sidecar 中的 ABI schema SHA，descriptor payload 必须与 model image 中的 descriptor section 完全一致。

预期 map **只用于比较，不调用 coverage sample**。任何观察到的 opcode/engine/flags/output count 不一致都会失败。生成的 `execution_manifest.json` 保存来源哈希、逐 descriptor 解码、source tensor 标签和 scope；`execution_map.mem` 只是观察器的比较输入。

| Opcode | 当前程序的条数 | Engine |
|---|---:|---|
| CONV2D | 1 | CIM |
| PWCONV | 17 | CIM |
| FC | 1 | CIM |
| DWCONV | 25 | NFU |
| AVGPOOL_H | 12 | NFU |
| RESADD | 12 | NFU |
| GAP_W | 1 | NFU |

NOP/COPY 没有出现在该认证固定程序内，因此不属于这 138 bins；这不是对通用 NPU NOP/COPY 验证义务的豁免。

认证 post-descriptor index 提供 17 个可读网络边界标签：head（index 0）；12 个 residual（6、11、17、22、28、33、38、43、49、54、59、64）；classifier depthwise/project/pool/logits（65–68）。它们只是相应 descriptor 成功退休的投影，**不是 17 层中间 tensor 的数值比较，也不额外增加分母**。原图 81 个节点经过 12 次 DW+SiLU 融合得到 69 条指令，不能声称独立执行了 81 层。

最终 DUT 通过还要求已有 W3 fixture reference、job scoreboard 和独立 host packed-reference 重放通过，包括最终 12 logits + DMA padding、DMA 计数和零 pending。执行覆盖本身不取代这些数值检查；已有 full69 单元回归的逐 SPAD 写入/descriptor tensor 比较也不是由此新增观察器实现。

## 运行与证据

```powershell
python -m unittest tools.test_abi2_kws_execution_coverage -v
python scripts/probe_abi2_kws_execution_coverage.py --stage-timeout 600
python scripts/run_abi2_kws_execution_coverage.py
python scripts/run_abi2_kws_execution_coverage.py --execute --seed 1 --jobs 1 --stage-timeout 1800
python scripts/audit_abi2_kws_execution_coverage.py <generated-report.json>
```

主 runner 默认仅准备和认证；`--execute` 才在新 build 目录编译/展开/运行一个 worker。原有 exception filelist 不变，只追加两个新文件，并把原顶层与 passive 顶层共同交给 xelab。输出保留工具命令/退出状态、源码/依赖/fixture/snapshot 哈希、原始事件日志、独立 UVM 数值检查、native coverage database 和 138 bins 的逐事件见证。运行期间 source hash 有变化则不得通过。

2026-10-13 真实 DUT 单作业运行及独立审计均已通过，**138/138 = 100%**；最终 logits/padding、505 R/2 W、UVM error/fatal/pending=0 均通过。见[结果与逐 descriptor 证据](../../output/abi2_kws_execution_coverage_20261013.md)。独立审计还重新核对编译快照的完整文件集合与哈希、fixture 的独立数值重放、实际命令/seed/jobs 和原始日志，不能仅依据 runner 的 passed 字段验收。

已完成的支持性验证如下，均不能计作 DUT 覆盖命中：

| 检查 | 结果与保留位置 |
|---|---|
| Host 正负测试 | 27/27 PASS；`build/abi2-kws-execution-host-tests-20261013.log` |
| 独立审计门禁测试 | 27/27 PASS；`build/abi2-kws-execution-audit-host-tests-20261013.log` |
| Observer 合成 probe | 8/8 PASS；`build/abi2-kws-execution-probe-20261013-122812-48fa06c7/report.json`；compile/elaborate exit 0，源码哈希未变化 |
| Probe 原始日志独立复核 | 8/8 PASS；`build/abi2-kws-execution-probe-independent-audit-20261013.json`；逐项检查指定拒绝消息及额外异常 |
| 首次 probe 尝试 | 保留于 `build/abi2-kws-execution-probe-20261013-122733-6e377d6d/report.json`；SV 编译/展开/仿真完成，但 unit PASS 标记误用事件前缀，被严格主机解析器拒绝；修改 unit 标记后重跑 |

8 组 observer probe 包括普通带停顿执行、reset 后复用 job ID、abort 后复用 job ID，以及错误退休 job identity、错误 opcode、失败退休、无 pending 的退休和错误 produced count。XSim 对部分 `$fatal` 仍返回 exit 0，因此负测还核对指定失败消息；完整 DUT runner 同时检查 simulator/UVM 错误日志，不凭退出码判定成功。
