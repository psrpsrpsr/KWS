# KWS 前处理 G2-E：本地硬件整任务

日期：2026-09-26。**节点完成：本地硬件单次 START 自动执行101帧，全部正式回归及证据审计通过。**

## 1. 相比上一节点完成了什么

G2-D 由测试台发出每个算子命令并切换 SRAM。G2-E 新增可综合硬件总控：**配置五条合法描述符、装满 16,000 个 PCM16 后，一次 START 自动完成 101 帧，产生 4,040 个 INT8 特征字节**。

硬件路径：

`PCM/sample store → FRAME_WIN → FFT512 → POWER → Mel → log/requant → feature SRAM`

每帧五个算子、全任务 505 次成功退休；算子发令、帧循环、存储端口归属和完成排空都在 RTL 内完成。测试台只负责装载、提交一次任务、提供同步存储服务及比对结果。

模型仍为 `hw_qat_e2e_w8a8/deploy_best.pth`，SHA256 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。未训练、未改权重、未重新评估识别率。

## 2. 代码和接口

| 文件 | 作用 |
|---|---|
| [kws_fe_sequencer.sv](../rtl/v1/frontend/kws_fe_sequencer.sv) | 描述符存储与预检查、505 次算子退休、任务异常/完成控制 |
| [kws_fe_local_top.sv](../rtl/v1/frontend/kws_fe_local_top.sv) | PCM 有序装载、算子例化、存储所有权与完整 tag 检查、特征发布 |
| [kws_fe_sequencer_tb.sv](../tb/v1/frontend/kws_fe_sequencer_tb.sv) | mock 算子的快速控制异常矩阵 |
| [kws_fe_local_top_tb.sv](../tb/v1/frontend/kws_fe_local_top_tb.sv) | 所有真实算子与同步 SRAM 的完整任务验证 |
| [prepare_kws_fe_job.py](../scripts/prepare_kws_fe_job.py) | 冻结 tensor 参考、全部101帧的 POWER/Mel/log/feature fixture |
| [run_kws_fe_job.py](../scripts/run_kws_fe_job.py) | 版本、哈希、仿真计数、负例和原有代码保护 |
| [audit_kws_fe_job.py](../scripts/audit_kws_fe_job.py) | 汇总两套测试两个 seed，复核源码、fixture、日志、历史及保护文件 |

完整接口与 corner-case 规则见 [G2-E 合同](../spec/frontend/kws_fe_job_g2e_contract.md)。关键边界：

- 五条描述符全部合法后才发出第一条算子，不能边执行边发现后续非法配置。
- 当前只支持 FE-v0.1 冻结 canonical 程序，不是任意可编程算子引擎。
- PCM 顺序装载完整性检查防止读未装载数据；reset 清装载有效性，flush 保留装载内容/进度但撤销输出发布。
- 单 outstanding 本地存储接口；复杂数/POWER/Mel 使用64-bit字地址，特征使用字节地址。48-bit tag 包含原算子身份。
- 端口切换必须等待前算子的存储和 sample-store 响应排空。错误 tag 始终返回原所有者处理，不按被破坏的 tag 重新路由。
- 最后一个字节写应答被接收后才能成功 DONE；`feature_valid` 同时发布，DONE 被接收后仍保持，直到下一次装载/配置/START/reset/flush。
- soft abort 不撤回已展示请求，等待子算子排空；存储错误/响应身份错误优先于同时 abort。没有硬件 watchdog。

流水设计与时序优化技能在本轮落实为 FETCH/CHECK 分拍、算子退休后再推进所有者，以及显式 pending/tag/epoch 边界；没有移动原数值舍入点，没有靠 MCP 放宽约束。本轮没有综合/STA/PPA 结论。

## 3. 验收矩阵

使用 **XSim 2021.1，seed=1、7**。真实任务与 mock 总控分别编译/仿真，避免把 mock 运行冒称数值 RTL 通过。

最终共 **4个正常运行（2套测试×2个seed）通过、4个故意破坏 fixture 的反例按预期失败**。编译/展开及正常运行日志无 warning/error/Fatal，源码与 fixture 审计通过。Python 部署合同测试另有4/4通过。

| 检查 | 每 seed 的验收计数 |
|---|---:|
| 真实算子完整任务 | 5 |
| 真实完整帧 | 505 |
| 完整特征读回 | 20,200 字节 |
| 单次完整任务外部请求与响应 | 各 1,096,355 |
| 五种 opcode 下 soft abort | 5 |
| 五种 opcode 下存储 error / 错误 owner-tag，并同时 abort | 10 |
| 未装满 PCM / reset 后未重装而 START | 2 |
| common flush / reset | 各 1 |
| 最后字节写应答人为延迟32周期 | 5 |
| mock 完整任务 | 19 |
| descriptor 单比特破坏 | 640（5×128），均须在发算子前拒绝 |
| mock 任务完成结果检查 | 677 |

两个种子的正式真实回归合计 **10 次完整任务、1,010 帧、40,400 字节读回**；每个成功任务还逐次核对全部 POWER/Mel/INT8 写出值，以及地址/owner/tag/请求响应守恒。上述计数不含故意中止任务中的部分输出，不重复相加历史试跑。

实际请求背压命中：真实 top seed1=1,117,507 cycle，seed7=1,119,253 cycle；mock 总控 seed1=3,352、seed7=3,445。所有正常 PASS 的 pending=0。两种子是独立进程，不冒称跨进程连续执行十个任务。

输入为四个不同 PCM：零、随机、两条真实语音；随机在 reset 后再跑一次。**不是10条不同真实语音，也不是分类准确率。** fixture 包含12个 PCM 的全帧期望值，但本轮只对以上四种输入执行完整 RTL 任务，其余边界输入的算子级证据沿用 G2-A～D。

真实异常后继续提交任务，并在异常批次后完成一轮完整数值恢复任务；reset 后重装配置/PCM 再完整成功。flush 后确认无旧响应/DONE、保留 PCM，并继续执行到 Mel 再测试 reset；不将它表述为 flush 后已经单独完成一轮完整任务。mock 层每个 abort/flush/响应故障后另跑完整控制任务。

本轮直接检查 POWER、Mel 和最终 INT8；Q20 log 的逐值 RTL 检查沿用 G2-D，不将本轮未消费的 job_log fixture 算作新增比对。

## 4. 检查器与问题收尾

四个独立 build 副本分别故意改错 feature、POWER、canonical program 或把 counts 清零，要求精确出现对应 Fatal、无 PASS。XSim 的 Fatal 可能退出码为0，因此不以退出码0作为通过标准。

收尾发现并处理两处测试台问题，未因此修改旧算子或生产 RTL：

1. 快速总控测试最终预期计数写成678，实际用例设计合计677；保留 [首次失败报告](../build/kws-fe-job-20260926-004851/report.json)，修正计数后重跑。
2. 首轮真实任务测试的 PCM loader valid 多保持一拍，额外触发重复地址拒绝，不影响已正确写入的样本。修正为每个样本一次握手，同时新增逐样本 complete/feature-valid 检查，以及 DONE 接受后和全部读回期间的 feature-valid 保持检查。首轮日志保留，但正式结论使用修正后的 TB 回归。

旧 G2-A/B/C/D 记录的源码未变；现有生产 NPU RTL、AXI wrapper 和 UVM 共283个文件受哈希保护。本次不改原 UVM，不将 standalone SV 测试宣称为 UVM 覆盖率，不提交或推送 Git。

最终独立审计再次核对上述283个文件一致，以及 G2-A/B/C/D 分别记录的12/14/17/20个源文件一致。审计脚本自身也试验过拒绝缺少 suite/seed 的不完整报告，以及测试台更新后已不匹配当前源码的首次真实任务报告。

## 5. 证据与复现

- [全101帧 fixture 报告](../build/kws-fe-job-fixture-20260926-004157/report.json)
- [总控两 seed 与程序负例报告](../build/kws-fe-job-20260926-005327/report.json)
- [真实任务 seed1 与三个负例报告](../build/kws-fe-job-20260926-005843/report.json)
- [真实任务 seed7 报告](../build/kws-fe-job-20260926-005854/report.json)
- [真实任务 seed1 日志](../build/kws-fe-job-20260926-005843/job_1.log)
- [真实任务 seed7 日志](../build/kws-fe-job-20260926-005854/job_7.log)
- [最终源码/fixture/日志及历史保护审计](../build/kws-fe-job-audit-20260926-010525/report.json)
- [G2-D 历史算子链报告](kws_fe_g2d_pcm_int8_report_20260926.md)

```powershell
E:/miniconda/python.exe -B scripts/prepare_kws_fe_job.py --base build/kws-fe-log-fixture-20260926-001741
E:/miniconda/python.exe -B scripts/run_kws_fe_job.py --fixture build/kws-fe-job-fixture-20260926-004157 --seeds 1 7 --audit
E:/miniconda/python.exe -B -m unittest tools.test_kws_fe_deployment -v
E:/miniconda/python.exe -B scripts/audit_kws_fe_job.py --reports build/kws-fe-job-20260926-005327/report.json build/kws-fe-job-20260926-005843/report.json build/kws-fe-job-20260926-005854/report.json
```

生成 fixture 会创建新的时间戳目录，重新生成后请使用实际输出路径。runner 默认同时跑 sequencer/job，也可按 `--suite`、`--seeds` 分开执行，互不共用仿真目录。证据审计用 `--reports` 传入合计包含两个 suite×两个 seed 的 report.json。

## 6. 下一阶段

下一步是 **PCM AXI 读入 → 本地 FE job → INT8 紧凑打包/AXI 写回**，重点是4040字节对应505个64-bit beat，外部 FE_DONE 必须等待最后 B 响应退休，并验证背压/错误/abort 的全链路收尾。再之后将特征输入冻结 checkpoint 的 NPU 模型任务，形成 PCM→分类结果。

当前已实现的是本地硬件 PCM→特征整任务；尚未实现 FE AXI/CSR/DMA、与 NPU 的硬件任务联动或新增 FE UVM 闭环。10ns 功能仿真时钟不是100MHz STA通过证明，算术实例也尚未跨算子物理共享。
