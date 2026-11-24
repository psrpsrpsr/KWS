# STR1 紧凑记录、UART 与整机覆盖证据

见 [版本记录](../../docs/versioning/versions/kws-str1-compact-uart-cov-r1-20261124.md)。本目录用于恢复测试输入和核对实际结果。

| 归档 | 内容 |
|---|---|
| `fixture_quiet_gap_r1.tar.gz` | 3 s 音频，0.5 s 静音、真实 down、0.5 s 静音、真实 go。保存完整 PCM、独立 golden、来源和模型哈希 |
| `fixture_audio_conditions_r1.tar.gz` | 3 s 音频，低噪声、真实 cat、衰减至 1/8 的真实 left、低噪声。保存原录音和变换参数、完整 PCM 与逐帧 golden |
| `str1_real_fixture_r1.tar.gz` | 门控、短超时、拒绝及硬复位使用的原有真实 down、go、yes fixture。43 个输入与最终报告逐项核对 |
| `str1_evidence_initial_r1.tar.gz` | 紧凑记录定向测试、CPU L2 guard、原有 debug guard、UCDB 0 ns 预检和整机调试阶段失败日志 |
| `str1_compact_units_r3.tar.gz` | 上述最终四项独立测试的冻结代码、绑定和上传清单 |
| `str1_uart_smoke_r7_evidence.tar.gz` | 真实 CPU、I2S 与 UART TX 首测的引脚字节、整数 golden、日志、独立审计报告及覆盖矩阵提交清单 |
| `fullsoc_compact_uart_r9.tar.gz` | 覆盖矩阵的冻结源码和上传哈希清单 |
| `str1_cov_r9_final_evidence.tar.gz` | 最终 12 项整机结果、原始 TX 捕获、逐用例 UCDB、四套合并 UCDB、日志和验收报告。附 154 项哈希清单 |
| `vq01_native_questa_r2.tar.gz`、`vq01_compact_evidence_r1.tar.gz` | 可选 VQ01 的独立执行闭包、真实稀疏帧对照及工具入口失败记录 |
| `vq01_native_questa_r1.tar.gz` | VQ01 首次工具入口故障对应的冻结输入 |
| `software_reports_r1.tar.gz` | 主机、UART 驱动、V3 软件门禁和本地 XSim 启动日志，以原始字节保存 |

UCDB 0 ns 预检只证明原生实例及 23 个 bin 能被保存和读取，正式覆盖范围以有功能激励的 UCDB 与验收摘要为准。本机 XSim 在加载阶段退出，独立及整机仿真使用 Linux Questa。

`SHA256SUMS` 核对本目录所有归档。最终证据解压后可用 `scripts/fullsoc/check_str1_campaign.py` 从日志、UART TX 数据和原生 UCDB 复核验收。
