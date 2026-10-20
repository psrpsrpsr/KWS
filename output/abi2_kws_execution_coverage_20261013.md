# KWS 执行功能覆盖结果（2026-10-13）

真实 DUT 单作业回归与独立审计通过：**138/138 = 100%**。统计范围是认证 sample0 KWS 程序的 69 条 descriptor × 实际接受/成功退休两个事件。

这项指标与 [ABI2 129-bin 结果](abi2_functional_coverage_progress_20261013.md)分别统计，不能相加为完整 NPU 功能覆盖率；原生代码覆盖率仍为 N/A。

| 检查 | 实际结果 |
|---|---|
| 原生 covergroup | instruction_execution：2 个 coverpoint、1 个 cross；原生 100% 与日志重算一致 |
| 指令接受 / 成功退休 | 69 / 69；每条均匹配 job、descriptor、op tag 和输出元素数 |
| 实际执行引擎 | 19 CIM / 50 NFU |
| 执行控制 | 44 barrier / 20 swap，与执行结果计数一致 |
| 完整数值作业 | accepted / expected / actual / matched 各 1；12 logits + 4 padding bytes 匹配 |
| 实际 DMA / Macro | 505 个读 beat、2 个写 beat、1 个 B；16,667 次 Macro compute |
| UVM | error=0、fatal=0、pending=0 |
| 原始来源与产物 | 213 个源码/fixture 输入、8 个安装输入、8 个快照文件及非空原生功能库均已核对哈希 |

| Opcode | Engine | 程序条数 | 实际接受 | 成功退休 |
|---|---|---:|---:|---:|
| CONV2D | CIM | 1 | 1 | 1 |
| PWCONV | CIM | 17 | 17 | 17 |
| FC | CIM | 1 | 1 | 1 |
| DWCONV | NFU | 25 | 25 | 25 |
| AVGPOOL_H | NFU | 12 | 12 | 12 |
| RESADD | NFU | 12 | 12 | 12 |
| GAP_W | NFU | 1 | 1 | 1 |

## 采样方法与边界

新增被动 HDL 顶层只读取已有 DUT；在握手发生的时钟沿采样。认证 fixture 和 ABI JSON 独立解码得到的预期映射只用于比较，不能产生覆盖命中。复位/取消会清除旧 pending 身份。

17 个网络边界标签均观察到对应 descriptor 的成功退休；它们不是 17 层中间 tensor 数值比较，也没有增加覆盖分母。NOP/COPY 不在这份固定程序中；通用算子、数值边界、不同模型及 100 音频覆盖仍不由此指标代表。生产 RTL 没有修改。

## 采样器验证与失败历史

支持性检查为 27 项采样器 host 正负测试、27 项审计门禁 host 测试及 8 组 observer 合成 probe；它们与本次真实 DUT 运行分开，未用于贡献 DUT 覆盖命中。8 组 probe 的原始日志也经独立复核。首次合成 probe 的 PASS 标签误用了事件前缀，被主机解析器拒绝；修正 probe 标签后重跑通过，原失败记录保留。

[27 项 host 检查](../build/abi2-kws-execution-host-tests-20261013.log) · [8 组合成 probe](../build/abi2-kws-execution-probe-20261013-122812-48fa06c7/report.json) · [首次 probe 失败](../build/abi2-kws-execution-probe-20261013-122733-6e377d6d/report.json)

[27 项审计门禁检查](../build/abi2-kws-execution-audit-host-tests-20261013.log) · [8 组 probe 独立复核](../build/abi2-kws-execution-probe-independent-audit-20261013.json)

## 证据与复现

[真实 DUT 报告](../build/abi2-kws-execution-20261013-122936-10b0761c/report.json) · [独立审计](../build/abi2-kws-execution-independent-audit-20261013.json) · [原始仿真日志](../build/abi2-kws-execution-20261013-122936-10b0761c/simulate.log) · [逐 descriptor 映射](../build/abi2-kws-execution-20261013-122936-10b0761c/execution_map/execution_manifest.json)

真实报告 SHA-256：`d75b52377ddec1c3347364505eed0209ea58520cd306db4177ec04a2ada42620`。独立审计 SHA-256：`73392282de554263290697733e89b2bc0b55d9fe07000a7be6709c61128cdf88`。

```powershell
python scripts/run_abi2_kws_execution_coverage.py --execute --seed 1 --jobs 1 --stage-timeout 1800
python scripts/audit_abi2_kws_execution_coverage.py <generated-report.json>
```

完整定义、信号与范围见 [方法文档](../docs/verification/abi2_kws_execution_coverage.md)。build 链接是本机保留的原始证据，未声称已发布到 GitHub。

## 逐 descriptor 覆盖

| Index | Opcode | Engine | 接受次数 | 成功退休次数 |
|---:|---|---|---:|---:|
| 0 | CONV2D | CIM | 1 | 1 |
| 1 | PWCONV | CIM | 1 | 1 |
| 2 | DWCONV | NFU | 1 | 1 |
| 3 | AVGPOOL_H | NFU | 1 | 1 |
| 4 | DWCONV | NFU | 1 | 1 |
| 5 | PWCONV | CIM | 1 | 1 |
| 6 | RESADD | NFU | 1 | 1 |
| 7 | DWCONV | NFU | 1 | 1 |
| 8 | AVGPOOL_H | NFU | 1 | 1 |
| 9 | DWCONV | NFU | 1 | 1 |
| 10 | PWCONV | CIM | 1 | 1 |
| 11 | RESADD | NFU | 1 | 1 |
| 12 | PWCONV | CIM | 1 | 1 |
| 13 | DWCONV | NFU | 1 | 1 |
| 14 | AVGPOOL_H | NFU | 1 | 1 |
| 15 | DWCONV | NFU | 1 | 1 |
| 16 | PWCONV | CIM | 1 | 1 |
| 17 | RESADD | NFU | 1 | 1 |
| 18 | DWCONV | NFU | 1 | 1 |
| 19 | AVGPOOL_H | NFU | 1 | 1 |
| 20 | DWCONV | NFU | 1 | 1 |
| 21 | PWCONV | CIM | 1 | 1 |
| 22 | RESADD | NFU | 1 | 1 |
| 23 | PWCONV | CIM | 1 | 1 |
| 24 | DWCONV | NFU | 1 | 1 |
| 25 | AVGPOOL_H | NFU | 1 | 1 |
| 26 | DWCONV | NFU | 1 | 1 |
| 27 | PWCONV | CIM | 1 | 1 |
| 28 | RESADD | NFU | 1 | 1 |
| 29 | DWCONV | NFU | 1 | 1 |
| 30 | AVGPOOL_H | NFU | 1 | 1 |
| 31 | DWCONV | NFU | 1 | 1 |
| 32 | PWCONV | CIM | 1 | 1 |
| 33 | RESADD | NFU | 1 | 1 |
| 34 | DWCONV | NFU | 1 | 1 |
| 35 | AVGPOOL_H | NFU | 1 | 1 |
| 36 | DWCONV | NFU | 1 | 1 |
| 37 | PWCONV | CIM | 1 | 1 |
| 38 | RESADD | NFU | 1 | 1 |
| 39 | DWCONV | NFU | 1 | 1 |
| 40 | AVGPOOL_H | NFU | 1 | 1 |
| 41 | DWCONV | NFU | 1 | 1 |
| 42 | PWCONV | CIM | 1 | 1 |
| 43 | RESADD | NFU | 1 | 1 |
| 44 | PWCONV | CIM | 1 | 1 |
| 45 | DWCONV | NFU | 1 | 1 |
| 46 | AVGPOOL_H | NFU | 1 | 1 |
| 47 | DWCONV | NFU | 1 | 1 |
| 48 | PWCONV | CIM | 1 | 1 |
| 49 | RESADD | NFU | 1 | 1 |
| 50 | DWCONV | NFU | 1 | 1 |
| 51 | AVGPOOL_H | NFU | 1 | 1 |
| 52 | DWCONV | NFU | 1 | 1 |
| 53 | PWCONV | CIM | 1 | 1 |
| 54 | RESADD | NFU | 1 | 1 |
| 55 | DWCONV | NFU | 1 | 1 |
| 56 | AVGPOOL_H | NFU | 1 | 1 |
| 57 | DWCONV | NFU | 1 | 1 |
| 58 | PWCONV | CIM | 1 | 1 |
| 59 | RESADD | NFU | 1 | 1 |
| 60 | DWCONV | NFU | 1 | 1 |
| 61 | AVGPOOL_H | NFU | 1 | 1 |
| 62 | DWCONV | NFU | 1 | 1 |
| 63 | PWCONV | CIM | 1 | 1 |
| 64 | RESADD | NFU | 1 | 1 |
| 65 | DWCONV | NFU | 1 | 1 |
| 66 | PWCONV | CIM | 1 | 1 |
| 67 | GAP_W | NFU | 1 | 1 |
| 68 | FC | CIM | 1 | 1 |
