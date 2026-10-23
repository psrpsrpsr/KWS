# CAF1默认入口 v0.3 证据归档

本版不改变CAF1模型和数值调度；保存2026-10-23默认选择检查及SoC只读审查输入。
895文件、108,793,483 B原始字节、22,689,074 B ZIP。
ZIP SHA256：`0e902a571c5e462b08b050fe2e59ca9908bc56e7ec3132a14afe84e5d542f498`。

- 包括单元测试失败复现/通过日志、六步限定验收、child source/fixture/报告/命令日志。
- 包括21份原样SoC/旧计划输入，定位于恢复后的`build/kws_caf1_default_v03/soc_inputs/`。
  这是方案依据快照，不是修改后的SoC实现，不覆盖用户原文件。
- 不包含EDA工作库、波形、Python缓存；模型原资产继续依赖不可变v0.2。
- 不包含完整SoC编译清单、外部音频库或工具安装。

在新的检出目录中恢复，禁止清理当前用户工作区：

```powershell
git worktree add --detach build/recovery-caf1-default-user kws-caf1-default-v0.3-20261023
Set-Location build/recovery-caf1-default-user
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-noncausal-baseline-20261020
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-causal-characterization-v0.1-20261020
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-causal-fixed-fe-v0.2-20261020/model-assets
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-caf1-default-v0.3-20261023
python -B tools/kws_revision_archive.py verify --archive-dir releases/kws-caf1-default-v0.3-20261023 --check-worktree
python -B -m unittest -v scripts.test_kws_default_profile
```

单独运行默认CAF1只需CAF1模型资产；以上恢复旧包是为完整运行5项选择/兼容测试。
重新执行EDA使用架构文档中的命令，产生新报告目录，不覆盖归档内原始报告。
本版未重跑完整PCM及综合；详细限界见[版本记录](../../docs/versioning/versions/kws-caf1-default-v0.3-20261023.md)。
