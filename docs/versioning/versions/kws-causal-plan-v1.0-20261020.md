# kws-causal-plan-v1.0-20261020

- 类型：架构记录、迁移计划与版本制度。
- 父代码基线：`kws-noncausal-baseline-r1-20261020`（`5c02e2d`）。
- 标签：`kws-causal-plan-v1.0-20261020`（annotated，不移动）。
- 状态：规划文档已交付；G0–G6因果实现阶段尚未宣称完成。
- 实际提交号：`git rev-parse 'kws-causal-plan-v1.0-20261020^{commit}'`。

## 文档变化

- [当前RTL架构](../../architecture/kws_current_rtl_baseline_20261020.md)：
  模块、三种执行入口、69指令、存储、数值ABI、前端、时间、恢复、证据和限制。
- [全因果迁移计划](../../plans/kws_causal_rtl_migration_v1.md)：
  模型及输入域、ABI扩展、逐文件修改、tap/lag、残差、ring/GAP、首判决与
  预热、独立oracle、RTL/TB、兼容回归和G0–G6门禁。
- [版本制度](../README.md)、[总账](../CHANGELOG.md)、[模板](../VERSION_TEMPLATE.md)
  及本版/基线记录。
- 根README、docs索引、当前进展文档和根AGENTS提供后续对话入口。
- `.gitattributes`为恢复证据的TXT/JSON保留原字节，防止换行转换破坏证据SHA。

本版相对父基线只修改文档、交接说明及其字节保存属性，没有改变RTL、model image、ABI或调度。
不把软件整数模型96.2372%的识别率称为当前RTL识别率。

## 本次验证记录

本次用独立目录从基线Git快照提取代码，随后恢复资产，检查能否脱离原工作区
中的未跟踪文件和原`build/`运行。初次失败、补齐29项日志的原因、r1复验
命令/返回码/原始日志见[恢复演练证据](../evidence/20261020/README.md)。
没有重新训练或运行Vivado/XSim长仿真。

| 检查 | 状态与范围 |
|---|---|
| 两份技术文档代码复审 | 已完成；修正ABORT/错误按状态优先级、golden依赖及恢复工具父路径冲突 |
| ZIP/逐文件资产认证 | 已通过，1,216文件 |
| 恢复工具保护测试 | 已通过，5 tests |
| 干净Git快照恢复及幂等 | r1独立新目录恢复1,216项，重复执行幂等、恢复后逐文件SHA通过 |
| ABI生成与RTL静态策略 | r1恢复目录内两个检查通过；这是静态检查，不是仿真 |
| 恢复目录中的stream软件契约 | 34项中33 PASS、1 SKIP；被跳过的旧job golden不在选择性release中，见证据说明 |
| 恢复目录中的算法包一致性 | 三包205/182/98项、合计485个哈希通过；96/47/32组结果统计及因果8次训练记录一致性通过 |
| 文档复审、链接与diff | 三人交叉检查；新文档本地链接存在性及`git diff --check`通过 |
| 版本身份 | 原基线及r1均为独立annotated tag；本版文档tag随提交创建，用本页首部命令解析 |

修订后的11条恢复检查命令均正常完成，但有上述1项SKIP，不能解释为全部
旧FE测试通过。r1相对原基线的`rtl/generated/model/spec/tools/scripts/tb/releases`
差异为空；本版相对r1只增加文档、交接入口、恢复演练证据及其Git字节保存属性。

## 继续执行

新对话先读[版本入口](../README.md)，核对工作区与基线，再按迁移计划G0开始。
模型FE输入域、目标数值精度、真实连续KWS指标等未决项在计划中分别设置门禁，
不允许在问题未验证时仅修改`lag=0`后宣称迁移完成。
