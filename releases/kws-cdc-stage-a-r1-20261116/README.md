# CDC 阶段 A 分析基础 R1

源码和模型契约见 `docs/versioning/versions/kws-cdc-stage-a-r1-20261116.md`。
此归档包含通过的SRAM对比/负向测试、三组完成的静态分析，以及两组主动停止的
完整位展开探索。停止尝试不是通过；整个SoC尚未CDC签核。

- `reports/reset_domains.rpt`：最终148条错误的完整可读报告。
- `reports/optimized.rpt`：DFT/JTAG模式修正后的2266条对照。
- `reports/optimized_base.rpt`：同存储设置、未修正模式的2293条对照。
- `summary.json`：各运行状态、输入哈希、转换记录；停止尝试明确标注。
- `source_comparison.json`：生产输入集合与旧报告比对。
- `manifest.json`、`verification.json`：归档逐文件信息及本地复核。
- `evidence.zip`：4486个冻结源/原始源、日志、约束、运行脚本和报告文件。

ZIP SHA256：`9f68cf0d9039e851d716d55bc68a04a378071c1850b2c308ff6532f48628e03b`。
