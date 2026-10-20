# NebulaCore 远端发布 — 2026-10-20

- 用户指定远端：`https://github.com/CIM-Arch-Lab/NebulaCore.git`。
- 目标分支：`feature/nc-a0-abi2-w8a8-e2e`。
- 开始时远端提交：`ffe0ef2`；源文档版本：`1fdfb2a`。
- 新增交接内容：默认远端、target目录映射、后续发布方法与版本记录。
- 本轮不改变RTL、数值ABI、模型、调度或既有不可变tag。

## 发布身份

发布提交以远端分支原提交为第一父提交，以本轮独立项目提交为第二父提交。
在发布完成后的对应merge commit中，可用`git show -s --format='%H %P' <commit>`
读取精确身份，不向同一个提交写入它自身尚未生成的hash。
本轮发布提交使用消息`feat(nc-a0): 同步持续KWS实现与因果迁移版本档案`定位。
后续分支前进时应从`git log --first-parent`定位该提交，而非将最新HEAD当成本轮。

## 文件映射与保护

独立项目映射到`targets/nc_a0_single_macro/`，远端其他目录保持不变。
保留远端独有`target.yaml`、`docs/e2e_gap_and_next_steps.md`和
`docs/abi2_progress_snapshot_20261003.md`。target README保留已有说明并新增入口；
target-local Git属性用于保持已认证算法与恢复证据的原始字节。

原代码基线、修订基线、文档版本三个tag一并发布。独立项目历史作为第二父链
保留；这些tag仍是原根布局，未重新命名、移动或改写。恢复方法见
[版本指南](../README.md)，后续推送方法见[远端说明](../REMOTE_PUBLISH.md)。

## 验证口径

本次属于目录映射和发布，不重新声称RTL功能或时序签核。
发布前检查文件映射、Git存储字节、算法包SHA、release资产认证和软件入口；
实际命令结果及文件映射身份保存在发布提交的
`docs/versioning/evidence/20261020-nebula/`中。
只有push成功并核对远端refs后，才可称远端发布完成；失败不写成成功。
