# KWS V3 目录整理 R1 — 2026-10-28

## 范围与版本

从 `e015b2b61b24ced23ebad9bc30a8c82ef4522837` 整理生产 RTL 至 `rtl/kws/`。
产品仍为 V3：VB31/VP31、N32/M4/R18、STR1-only；没有改变模型、硬件功能、RAM 容量或延迟契约。
源码分支 `codex/kws-rtl-layout-r1`；新标签 `kws-rtl-layout-r1-source-final-20261028`（独立布局）和
`kws-rtl-layout-r1-20261028`（NebulaCore 布局），不移动既有 V2/V3 标签。

55 个文件迁移到 compute / stream / frontend / control / soc；旧 finite/A24 源码及测试名保留。
filelist、include、运行/综合脚本、FE 表生成路径、SoC JSON/TXT、清单生成器、审计入口与当前文档已更新。
历史研究副本、发布包和受旧 SHA 约束的历史报告不重写。参见[目录指南](../../architecture/kws_rtl_layout_r1.md)。

## 本轮实际验收

| 检查 | 结果 |
| --- | --- |
| 路径/内容证明 | PASS：55 项移动；77 份 filelist 引用有效；159 项 HDL/规格/生成文件经路径和 EOL 归一后与基线相同；生产 SoC 清单成员和顺序不变 |
| V3 软件入口 | PASS：schema、SoC 清单、73 项 Python、RAM ledger、C model loader、67 项 host driver 检查 |
| FE 审计单测 | PASS：修改后的 57 项；原测试内容加载到新审计工具的 57 项也通过，覆盖新旧路径兼容 |
| 完整特征流 RTL | PASS：360 + 173 + 8 帧，333 次分类，1,994,876 项数值比较，991 次输出停顿 |
| 连续 FE / PCM ring RTL | PASS：两个独立 testbench，包含背压、停止、终止、恢复 |
| 实际 SoC STR1 子系统 | PASS：restart、abort、cpu_reclaim、stop、quiesce、early_reclaim_restart、active_reclaim 七场景 |
| 完整 SoC 源码编译 | PASS：57 个硬件分组；总 58 组中跳过未使用的 tbtools DPI 组 |
| 完整 SoC 展开 | FAIL（已知）：XSim 2021.1 `fpnew_pkg.sv:340 FP_ENCODINGS[fmt].exp_bits`，43-3254 / 43-4542 |

实际 RTL 报告保存冻结 source/fixture 哈希、命令与日志；本轮没有重新跑 48k PCM 长流，
其历史通过结果仍属于 V3 发布验收，不冒充本轮结果。此次内容等价证明加上述回归用于目录变更验收。
SoC 当前 699 RTL / 798 SIM 条目，路径存在、TXT 与 JSON 同序；SIM 沿用原一项重复条目。

## 发现的问题及处理

- NebulaCore 子目录复核发现 Git 相对路径导致基线清单为空；检查器改用 `--full-tree`，空基线直接失败，发布布局复验必须实际比较全部 159 项。

- FE 审计的硬编码路径、同目录 Hamming include 模拟夹具及跨报告源码比较遗漏新 control 路径：已修复，57 项回归通过；历史路径仍可审计。
- 开发过程中错误的 unittest 启动方式及两次历史测试加载方式导致失败，已使用正确入口复验；初次失败日志一并保留。
- D04/D07 历史 UVM 证据单测曾被批量替换路径，11 项尝试中 2 项失败。已撤销这两份历史测试的路径修改，保持其旧基线语义；它们需要旧版本检出，不纳入本轮 V3 通过结论。
- `check_abi2_rtl_policy.py` 的旧初始化政策与 V3 profile 检查不一致：基线复现 2 个诊断（generated/hw 路径和 `initial`），更新路径后剩 1 个 `initial` 诊断。该 RTL 检查在本轮前已存在，未修改或放宽该规则。
- 完整 CPU 启动、真实麦克风时序、Macro 实体、物理时序与功耗仍不在本轮签核范围。

## 证据与恢复

摘要报告位于 `docs/versioning/evidence/kws-rtl-layout-r1-20261028/`。
完整新旧失败日志、冻结源码、fixture、软件检查共 1828 项，保存在
`releases/kws-rtl-layout-r1-20261028/evidence.zip`，逐项 SHA 见同目录 `manifest.json`。
清单包 `soc/pulp_npu_v2/filelists_v3_layout_r1.zip` 为新建文件，旧清单包保持不变。
GitHub 发布遵循 `REMOTE_PUBLISH.md`，保留远端独有适配与其他 target，使用新标签且不强推。
