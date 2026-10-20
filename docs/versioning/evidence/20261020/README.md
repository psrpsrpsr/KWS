# 2026-10-20 版本恢复演练证据

这些是本轮实际运行的日志与报告，不是历史RTL验收报告。运行环境为本机
Windows、Python 3.13.9（Anaconda）。两次均从Git tag通过`git archive`
提取到各自新的空目录，然后只使用该目录中的源码、算法包、release和恢复工具。
没有从原工作区的`build/`手动复制缺失输入。

## 初次演练：保留失败

- 基线：`kws-noncausal-baseline-20261020`，commit `acd89c6`。
- 独立目录：`build/versioning-20261020/restored-baseline`。
- [完整命令、耗时与返回码](recovery_report.json)。
- [失败日志](recovery-10.txt)：causal checker因缺少一个空stderr日志报错；
  后续hw checker当时未执行，不能记为通过。
- 原始`recovery-01.log`至`recovery-10.log`原字节保存为同序号`.txt`文件，
  以避免被仓库`*.log`规则忽略。报告保留原运行路径，不将其误写成新运行。
- [完整缺项清单](missing-hashed-files.json)：29个文件、2,234,577 B及原SHA。

修复是将原有29个文件纳入新增Git提交，不改manifest/checker、不移动原tag。

## r1演练

- 基线：`kws-noncausal-baseline-r1-20261020`，commit
  `5c02e2def78311d01eae035d32b600bae3703b4b`。
- 新独立目录：`build/versioning-20261020/restored-baseline-r1`。
- [完整命令、耗时与返回码](recovery_r1_report.json)及
  `recovery-r1-01.txt`至`recovery-r1-11.txt`记录实际结果。
- 11条命令均返回0：首次恢复`created=1216 identical=0`，再次恢复
  `created=0 identical=1216`；5项保护测试通过；stream相关34项中33项通过、
  1项按下述原因SKIP；三份算法包合计485项哈希均通过。
- 日志与JSON原字节的[SHA清单](evidence_sha256.json)也随文档保存。

| 序号 | 检查范围 |
|---|---|
| 01 | ZIP身份与逐文件SHA |
| 02 | 恢复1,216项资产 |
| 03 | 第二次恢复，验证幂等 |
| 04 | 恢复后工作区文件SHA |
| 05 | 恢复工具5项保护测试 |
| 06 | ABI生成文件一致性 |
| 07 | RTL静态策略检查 |
| 08 | stream schedule/reference/assets及continuous FE软件测试 |
| 09 | 原算法优化包205项哈希和结果统计 |
| 10 | 因果包182项哈希、结果统计及8次训练记录一致性 |
| 11 | 硬件候选包98项哈希和结果统计 |

第08项的独立旧job golden测试依赖
`build/kws-fe-job-fixture-20260926-004157/`，该目录不在本次选择性release中，
因此应明确记录SKIP，不能声称34项全通过。当前保留的连续FE、stream和full69
fixture范围见release manifest。需要执行该旧job用例时，应另外冻结其完整
输入和身份，或按相应历史契约重建后再运行。

没有重新训练、运行Vivado/XSim或完成新RTL时序签核。软件/恢复校验不能替代
这些验证。本次文档交付的最终检查状态见[版本记录](../../versions/kws-causal-plan-v1.0-20261020.md)。
