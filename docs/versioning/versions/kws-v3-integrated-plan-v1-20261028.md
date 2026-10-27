# V3 综合方案 v1 — 文档与模型审计记录

- 日期：2026-10-28；起点提交 `4de7fc5`，分支 `codex/causal-rtl-v1`。
- 状态：方案完成，未实施 V3 RTL/新 ABI2 镜像/Macro 配置；无新实现标签、无远端推送。
- 总入口：[V3 统一迁移计划](../../plans/kws_v3_integrated_migration_v1.md)。
- 用户范围：结合旧 STR1-only、Macro N32/M4 方案和新模型提出全面 V3 计划；新模型优先适配既有架构。

## 本轮新增与调整

新计划说明模型真实结构、Q20→ABI2 数值边界、Hamming FE 对齐、BN折叠/ReLU、CAF1硬编码适配、
Macro与finite裁剪的顺序、容量/事务预算、有效执行使能、功耗对照及质量/数据门禁。
旧两个计划、架构、版本导航和 CHANGELOG 增加统一入口，保留旧方案原有证据与范围。
新增 `tools/audit_kws_v3_candidate.py`，只读审计包SHA/图结构/旧ROM，保存可复核推导。

## 实际检查与证据

| 检查 | 本轮结果 |
|---|---|
| 包 `verify_package.py` | PASS：37 文件 SHA，8 条 golden逐位一致，5319次整数张量调用 |
| 包 `load_model.py` | PASS：6380参数、14因果卷积、无SSN/SiLU、8×12输出 |
| 图/旧ROM静态审计 | PASS：44conv、19CIM、最大K32；新21840/旧24956 MAC每帧 |
| N32M4名义事务 | 新模型67组/1072写/271compute；仅公式推导，不是RTL性能 |
| 前端/精度审阅 | 源前端center=True且硬件未对齐；Q20参考非ABI2；4890条结果仅历史证据 |
| 文档链接、围栏、字段和diff | 提交前检查；结果保存在本轮检查记录 |
| 新部署导出、全量准确率、RTL/综合/STA、功耗 | 未执行 |

来源及逐卷积推导见 [model-and-baseline-audit.json](../evidence/kws-v3-integrated-plan-20261028/model-and-baseline-audit.json)。
`model-audit.json` 为增加旧ROM对照之前的初次审计，保留它，最终使用带baseline文件。

新模型 manifest SHA：`80ca5622f9f7cc316fd8da0172b6885bc956886e11860eb4604e3a3ec4f8dda2`。
checkpoint SHA：`8c7f4a5a7f47d2dd33bad4328209b4bdec7cdc9c83a526dc633c89b53af09613`。
37项源文件SHA保存在审计JSON；本轮没有把未跟踪模型目录或ZIP纳入提交，未来执行G0必须冻结来源归档。
未跟踪 `VAD/`、旧 wrapper 草稿和用户模型文件全部保留。旧 V2 tags/releases 不变。

## 后续工作

用户授权实施后按 G0–G6 推进；不同模型不能要求logits互等，换Macro/删finite则必须保持同一模型逐位一致。
完整SoC、真实Macro/物理功耗、准确率数据可用性分别标注，不用任一通过替代另一门禁。
