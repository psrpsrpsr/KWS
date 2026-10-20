# kws-noncausal-baseline-20261020

- 类型：迁移前代码与资产冻结。
- commit：`acd89c69c34a090307c4e341020157800fbb0e07`。
- parent：`6d52906`，原main/origin基线。
- 分支：`codex/causal-migration-plan`。
- 标签：`kws-noncausal-baseline-20261020`（annotated，不移动）。
- 状态：现有非因果实现已保存；本次未实施因果RTL。

**恢复完整性说明：**首次独立恢复演练发现本tag缺少29个算法manifest要求的
原始日志，生产RTL和release已完整保存。旧tag不移动；完整算法证据已在
[r1修订](kws-noncausal-baseline-r1-20261020.md)补齐。新恢复与实施优先使用r1。

## 保存的变化

此前工作区已积累连续PCM前端、stream controller/state store/top、相关ABI2
engine/model-memory/runtime扩展、UVM及单元验证、生成调度和实验资料。
本次把它们与原有tracked修改一起提交，没有重新编写这些RTL。

相对`6d52906`，提交涉及2,296个文件。大量新增行来自既有模型、fixture、
算法JSON和十六进制评估资料，不代表本轮编写了等量新代码。

本轮新增的功能仅为资产恢复辅助工具及其测试：逐文件SHA认证、不覆盖不同
内容、父路径冲突提前拒绝、路径越界拒绝、重复恢复幂等。修改`.gitattributes`
保护交付包的原始字节；不改变RTL算术或控制功能。

## 功能与模型身份

- ABI2/W8A8整窗推理及持续特征流/PCM流；69条descriptor，19 CIM/50 NFU。
- 非因果58-hop前视；101帧滑动GAP；保留SSN、SiLU、RNE和A8边界。
- 生产image：`0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f`。
- schedule语义SHA：`09f5eed7dde67f8b2f9fb594d2fd7491662a4d7d908578745d44ea58b005ca27`。
- 生成ROM SHA：`f4959a58f4a3ba5fd8eecf714dbdd06c20191834133ec62a99146542414cdcc3`。

完整功能说明在后续文档提交中的[架构基线](../../architecture/kws_current_rtl_baseline_20261020.md)。
该文档不是代码基线tag自身的文件；恢复后如需文档，可从文档版本tag读取。

## 保存资产与恢复

[release目录](../../../releases/kws-noncausal-baseline-20261020/README.md)中
ZIP/manifest保存1,216个原`build/`文件。恢复工具也位于本tag中，可在无原工作区
的情况下使用。原始WAV、虚拟环境、EDA和物理Macro文件不在此基线中。

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-noncausal-baseline-20261020
python -B tools/kws_revision_archive.py verify --archive-dir releases/kws-noncausal-baseline-20261020 --check-worktree
```

## 本次核验及边界

- 恢复工具5项测试通过：原字节、幂等、叶子冲突、父路径冲突、非法路径和损坏包。
  路径与损坏包在相应测试函数中独立覆盖，共5个测试函数。
- 1,216项资产SHA与当前原文件核验通过。
- 当前canonical+golden重新编译，在内存核对image、manifest、program_report均与
  生产资产逐字节一致；当前schedule重新计算与磁盘内容一致。
- full69认证fixture `--check`通过69个post边界、12个pre-LUT及17个文件。
- 历史RTL和综合证据来自已有2026-10-15运行；本轮没有重新运行这些长回归。
- 干净检出恢复演练及文档核验记录见
  [文档版本记录](kws-causal-plan-v1.0-20261020.md)。

## 差异与回退

`git diff 6d52906 kws-noncausal-baseline-20261020 -- rtl/v1`查看真实RTL差异。
按[版本管理说明](../README.md)在新目录检出tag并恢复资产；不覆盖当前工作区。
