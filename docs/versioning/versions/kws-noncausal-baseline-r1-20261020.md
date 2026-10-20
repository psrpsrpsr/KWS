# kws-noncausal-baseline-r1-20261020

- 类型：恢复完整性修订，不改变硬件行为。
- commit：`5c02e2def78311d01eae035d32b600bae3703b4b`。
- parent：`acd89c69c34a090307c4e341020157800fbb0e07`。
- 标签：`kws-noncausal-baseline-r1-20261020`（annotated，不移动）。
- 状态：推荐的非因果代码/算法证据恢复基线；因果RTL尚未实施。

## 问题与修改

首次从原基线tag提取到独立空目录、恢复release并运行检查时，
`algorithm/causal_review_1019/review_check.py`因缺少
`seed1_smoke.stderr.log`失败。进一步逐项审计发现根`.gitignore`的`*.log`
规则遗漏29个原始研究日志；它们均存在于原工作区、且受原交付包SHA绑定。

本修订精确纳入这些原文件：causal包28个、hw包1个，共2,234,577 B。
包括0字节日志，不删减manifest校验、不放松checker，也不重新生成历史日志。
三份manifest共485项，原基线已保存的456项Git blob逐字节正确，补齐另外29项。

完整缺项路径及SHA见[补齐清单](../evidence/20261020/missing-hashed-files.json)。
初次失败与修复后的恢复检查见[证据记录](../evidence/20261020/README.md)。

## 不变的实现身份

相对原基线，RTL、ABI、规格、模型、schedule、fixture和恢复工具均不变。
继续使用原[release归档](../../../releases/kws-noncausal-baseline-20261020/README.md)，
不复制或改写其1,216项资产。原tag保持可定位，推荐恢复入口切到r1。
详细架构和模型SHA见[原基线记录](kws-noncausal-baseline-20261020.md)。

```powershell
git diff --stat kws-noncausal-baseline-20261020 kws-noncausal-baseline-r1-20261020
git diff --exit-code kws-noncausal-baseline-20261020 kws-noncausal-baseline-r1-20261020 -- rtl generated model spec tools scripts tb releases
```

第二条应无输出且退出码为0。恢复步骤见[版本管理说明](../README.md)；
架构、计划和本条版本记录在后续文档tag中，r1自身不含这些新文档。
