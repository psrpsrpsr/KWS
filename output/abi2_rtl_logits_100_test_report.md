# ABI2/W8A8 100 条真实语音 RTL 测试报告

- 测试日期：2026-09-09
- 结果：PASS
- RTL logits：100/100 样本通过，1200/1200 byte 与整数 golden bit-exact
- 模型分类统计：97/100，准确率 97.0%（不作为 RTL PASS 门槛）
- XSim：Vivado Simulator 2021.1
- RTL commit：`cb8cdb62f58ebfdc1bd1b66b03c2fae8eaf78a0b`，测试时工作树为 dirty
- 实际编译的 27 个 RTL/TB 文件聚合 SHA-256：`1a98ec25e1d5c3f4a1533cd539d155d087bd470af572fe7930136dc5b4e7fad9`
- fixture manifest SHA-256：`f5fb38cc143a9a5e18dbc3e934e9ea9270fbaaee7bcaba8b501967714437e5f6`

## 如何测试

1. 对 production image、manifest、ABI schema、checkpoint、数据集 deterministic index、前端源码和 100 个源 WAV 做 SHA-256/provenance 校验。
2. 从每个源 WAV 重新计算 4,040-byte signed-A8 WHC 输入，并与 compact fixture 逐字节复核。
3. 从固定 production image 重新展开四个 Weight bank、四个 Parameter bank、LUT 和 69 条 descriptor，并用独立 packed integer reference 复算 100 组 12-byte logits。
4. `xvlog` 编译一次、`xelab` 展开一次。复用同一个 snapshot，以两个 50-job XSim 批次执行 fixture index 0--49 和 50--99；这是为规避 Windows XSim 2021.1 单进程约 70-job 后出现的资源泄漏。每批仅 reset、装载 program/model、staging/COMMIT 一次，批内 job 之间不 reset、不 flush、不重载 model、不重新 COMMIT。
5. 每个 job 检查 12 个 logits、两个 64-bit 输出 beat、`KEEP/LAST`、4 个零 padding 字节、completion job ID、69/19/50 descriptor/CIM/NFU 计数、44 barriers、20 swaps、Macro-CIM compute 次数，以及 ACK 后 core/child idle 状态。

实际运行命令：

```powershell
python scripts/run_abi2_rtl_logits.py `
  --fixture-dir build/w8a8_rtl_logits_fixture_100 `
  --xsim-bin E:\vivado2021.1\Vivado\2021.1\bin `
  --simulation-batch-size 50 `
  --timeout-seconds 3600 `
  --report build/abi2_rtl_logits_100_report.json `
  --keep
```

## 结果明细

- `xvlog` 调用 1 次，1.26 秒；`xelab` 调用 1 次，6.59 秒。
- XSim 调用 2 次，总仿真墙钟时间 3338.33 秒。
- 100 个 job 总计 187,478,904 cycles；单样本为 1,874,789--1,874,791 cycles。
- 三个 top-1 分类差异：fixture 14（label 1，prediction 3）、20（label 1，prediction 7）、60（label 9，prediction 8）。三者 12-byte RTL logits 均与 golden 完全一致，故仍为 RTL PASS。

## 报告与证据

- 机器可读报告：`build/abi2_rtl_logits_100_report.json`
- 完整 XSim transcript：`build/abi2_rtl_logits_100_report.json.xsim.log`
- 本次保留的 XSim 工作目录：`build/abi2-rtl-logits-c52e75e89f664849a121d92431553854`
- compact fixture：`build/w8a8_rtl_logits_fixture_100`
- 回填实测结果的实施指南：`output/pdf/kws_npu_abi2_architecture_implementation_guide_v1_1.pdf`

JSON 报告中的 `result` 为 `PASS`、`failure` 为 `null`、`completed_samples` 为 100、`logits_bytes_bit_exact` 为 1200；`samples` 数组保留每条 WAV 来源、标签、预测和 cycles，XSim transcript 保留 100 条 `ABI2_LOGITS_SAMPLE PASS` 记录及两个批次的最终 PASS 标志。
