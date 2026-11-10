# KWS 版本管理、追溯与恢复

本约定从 2026-10-20 起执行。目标是让每次迭代同时具有：
**可读的变更记录、明确的 Git 提交/标签、能恢复的源码与模型资产、可核实的验证证据**。
文档版本、模型版本、ABI版本和验证状态分别记录，不能互相代替。

当前统一命名及协议兼容性见 [ABI2 NPU V3 / STR1 会话](../architecture/kws_abi2_version_clock_contract.md)。

## 1. 当前入口

| 内容 | 入口 |
|---|---|
| 当前产品 V3 / 数字验收 | [V3 版本记录](versions/kws-v3-20261028.md)、[架构与启停](../architecture/kws_v3_str1_architecture.md) |
| STR1 结果中断 / CPU WFI | [IRQ R1 验收](versions/kws-fullsoc-irq-r1-20261109.md)、[中断接口与软件顺序](../architecture/kws_stream_result_irq_r1.md) |
| Linux 完整 CPU/SoC 流式联调 | [长流与C固件R1](versions/kws-fullsoc-longflow-r1-20261108.md)、[首次CPU联调](versions/kws-v3-fullsoc-cpu-r1-20261102.md)、[LSF运行入口](../../scripts/fullsoc/README.md) |
| V3 总计划及门禁 | [STR1-only + N32/M4 + BN/ReLU](../plans/kws_v3_integrated_migration_v1.md) |
| 历史 V2 / GitHub 发布 | [V2 版本记录](versions/kws-v2-20261027.md)，源 tag 与远端布局 tag 分开 |
| 历史 V3 单项方案 | [仅 STR1](../plans/kws_v3_str1_only_plan.md)、[N32/M4](../plans/kws_macro_n32_m4_migration_v1.md)；实施状态以总计划为准 |
| 当前因果 RTL 架构与功能 | [因果实现](../architecture/kws_causal_rtl_v1.md) |
| 迁移前非因果基线 | [历史基线记录](../architecture/kws_current_rtl_baseline_20261020.md) |
| 全因果迁移门禁与进展 | [迁移计划 v1](../plans/kws_causal_rtl_migration_v1.md) |
| 历次变更总账 | [CHANGELOG](CHANGELOG.md) |
| 当前因果恢复版本 | [kws-causal-fixed-fe-v0.2-20261020](versions/kws-causal-fixed-fe-v0.2-20261020.md) |
| 当前CAF1默认构建入口 | [kws-caf1-default-v0.3-20261023](versions/kws-caf1-default-v0.3-20261023.md)，模型仍使用v0.2资产 |
| NPU侧SoC接入实现 | [kws-soc-npu-v0.4-20261023](versions/kws-soc-npu-v0.4-20261023.md) |
| 当前 SoC + NPU STR1 联合实现 | [STR1 ABI 1.1 架构](../architecture/kws_soc_str1_v1_1.md)，[v0.5 版本](versions/kws-soc-str1-v0.5-20261024.md) |
| 已批准SoC接入方案与剩余工作 | [CAF1 SoC integration](../plans/kws_caf1_soc_integration_v1.md) |
| 历史非因果恢复基线 | [kws-noncausal-baseline-r1-20261020](versions/kws-noncausal-baseline-r1-20261020.md) |
| 首次代码冻结记录 | [kws-noncausal-baseline-20261020](versions/kws-noncausal-baseline-20261020.md) |
| 本次文档版本记录 | [kws-causal-plan-v1.0-20261020](versions/kws-causal-plan-v1.0-20261020.md) |
| 下一次迭代记录模板 | [VERSION_TEMPLATE](VERSION_TEMPLATE.md) |
| 默认远端、分支与目录映射 | [REMOTE_PUBLISH](REMOTE_PUBLISH.md) |
| 模型与历史证据归档 | [release README](../../releases/kws-noncausal-baseline-20261020/README.md) |
| 因果特征域实现与证据 | [characterization v0.1](versions/kws-causal-characterization-v0.1-20261020.md) |
| 固定FE校准与音频适配 | [fixed-FE v0.2](versions/kws-causal-fixed-fe-v0.2-20261020.md) |

最初三个版本含义不同，保持其历史含义：

- `kws-noncausal-baseline-20261020`：冻结迁移前的真实代码、模型与恢复工具。
  对应 commit `acd89c69c34a090307c4e341020157800fbb0e07`。首次恢复演练发现
  该版本缺少29个被忽略的研究日志；保留此版本，不移动标签。
- `kws-noncausal-baseline-r1-20261020`：补齐上述29个原始日志，commit
  `5c02e2def78311d01eae035d32b600bae3703b4b`。**迁移前非因果基线的恢复使用此版本**；
  RTL、模型、调度与release内容和首次冻结完全相同。
- `kws-causal-plan-v1.0-20261020`：在r1上补充架构、迁移计划与版本制度。
  **这是规划与文档版本，不是已经实现因果 RTL。**用标签解析实际提交号，
  避免把一个提交自身的 hash 写回同一个提交形成循环。

之后在 `codex/causal-rtl-v1` 实施因果RTL扩展与固定FE校准。v0.1保存初始因果
characterization模型及特征域证据；v0.2使用独立CAF1/CFP1身份保存用户选定的
固定FE校准路线。按各版记录区分已执行和待完成的门禁，不将计划或历史报告当作新证据。
原分支、提交和标签保持不动；历史迭代未授权远端发布。2026-10-27 用户授权将当前实现作为 V2 发布，详见上表。以实际`git log`/`git status`为准。
CAF1完整资产分为`model-assets`、`rtl-evidence`、`checker-evidence`三个标准子归档；
完整并集与恢复顺序见[CAF1 release README](../../releases/kws-causal-fixed-fe-v0.2-20261020/README.md)。
版本名保留2026-10-20启动日期，最终验证/归档跨至2026-10-21。
CAF1独立恢复已在`58beded`完成：四包6,241文件、12条finite及54份PCM来源身份
检查通过。首次换行失败和修复后的成功证据均保存；最终交接标签只追加文档及证据。

## 2. 三层保存机制

### 2.1 Git 保存源码和受控资料

当前 baseline 收录了此前未提交的 frontend/stream RTL、相关 ABI2 修改、
TB、参考模型、runner、生成 ROM、规格、算法审阅包及既有评估资料。
不能只对旧 HEAD 打标签，然后把工作区中未跟踪的实现称为“已备份”。

今后的每个可交接阶段都提交相关 RTL、软件、schema、generated、TB和文档。
commit 是代码事实；标签是长期定位名。已经发布的版本标签不移动、不覆盖。

`.gitattributes` 对 `algorithm/`、既有 `kws-stream-eval-20261013/` 和
`generated/stream/` 保留原始字节，避免 checkout 换行转换破坏已有哈希。
普通源码继续遵循仓库 LF 约定。历史报告的原始源码快照另在资产归档中保存。
`docs/versioning/evidence/`中的TXT/JSON也保留原字节，以保持恢复演练证据SHA。

### 2.2 Release 归档保存被忽略的必要资产

`build/` 仍是构建目录，不能把它当唯一备份；`make clean` 会删除它。
正式资产保存在受 Git 管理的 `releases/<version>/`：

- `asset_selection.json`：原始相对路径选择；
- `assets.zip`：原始字节；
- `assets_manifest.json`：逐文件大小/SHA-256及压缩包SHA-256；
- `README.md`：用途、恢复命令及未包括的外部依赖。

较大的版本可分为多个互斥子归档，各自使用相同格式；顶层manifest列明并集、
每包大小/SHA及恢复顺序。不要只恢复其中一包就声称证据完整。

本基线归档 1,216 个文件，原始 68,907,485 B，压缩后 8,713,724 B。
包含生产 image/manifest、lowering、full69认证 fixture、stream和连续FE
fixture，以及选定历史报告、日志、冻结源码和必要索引。没有保存完整模拟器
工作库、波形、`test_runs` 或 Python 缓存。Git另保存完整既有评估包及
canonical/golden、FE系数、独立参考源码。

复制历史报告不等于新版本验证通过。记录中的源哈希和日期保持原值；新运行
使用新目录，并在版本记录中明确其源码、模型、调度和工具身份。

### 2.3 Git bundle 提供独立本地历史备份

最初基线冻结时生成 `build/version-backups/kws-history-20261020.bundle`。
它保存创建时的 Git 分支、标签和历史，不会自动纳入之后的CAF1提交与标签；
可在原 `.git` 丢失时用于恢复其已保存的历史。
它不是远端备份，且位于本机被忽略的目录；清理前应复制到用户管理的独立磁盘。
未复制出本机之前，不宣称能抵御磁盘损坏。

创建新的 bundle 时使用新文件名，避免覆盖唯一历史备份：

```powershell
New-Item -ItemType Directory -Force build/version-backups | Out-Null
git bundle create build/version-backups/kws-history-YYYYMMDD-N.bundle --all
git bundle verify build/version-backups/kws-history-YYYYMMDD-N.bundle
```

日期只是版本名，不能由日期推断代码内容；以 bundle 内 commit/tag 为准。

## 3. 如何查“某次改了什么”

```powershell
# 已有版本、分支和提交图
git tag --list 'kws-*'
git log --oneline --decorate --graph --all

# 基线保存的变化（相对原先最后一次已提交版本）
git diff --stat 6d52906 kws-noncausal-baseline-20261020
git diff 6d52906 kws-noncausal-baseline-20261020 -- rtl/v1

# 文档版本相对代码基线的变化
git diff --stat kws-noncausal-baseline-r1-20261020 kws-causal-plan-v1.0-20261020

# 恢复演练发现的归档缺项及其修订
git diff --stat kws-noncausal-baseline-20261020 kws-noncausal-baseline-r1-20261020

# 查看某个历史文件，不修改工作区
git show kws-noncausal-baseline-20261020:rtl/v1/stream/kws_stream_ctrl.sv
git log --follow --oneline -- rtl/v1/stream/kws_stream_ctrl.sv
git show --stat kws-causal-plan-v1.0-20261020
```

先读 CHANGELOG 的目的和证据，再用 `git diff <old> <new> -- <path>` 查看实现。
不能只凭文件日期、报告标题或同名 `best.pth` 判断模型身份。

## 4. 如何恢复以前的代码

### 4.1 推荐：在另一目录恢复，不改动当前工作区

当前CAF1版本：

```powershell
git worktree add --detach build/recovery-caf1-user kws-causal-fixed-fe-v0.2-20261020
Set-Location build/recovery-caf1-user
$restoreParts = @(
    'releases/kws-causal-characterization-v0.1-20261020',
    'releases/kws-causal-fixed-fe-v0.2-20261020/model-assets',
    'releases/kws-causal-fixed-fe-v0.2-20261020/rtl-evidence',
    'releases/kws-causal-fixed-fe-v0.2-20261020/checker-evidence'
)
foreach ($restorePart in $restoreParts) {
    python -B tools/kws_revision_archive.py verify --archive-dir $restorePart
    if ($LASTEXITCODE -ne 0) { throw "Archive verification failed: $restorePart" }
    python -B tools/kws_revision_archive.py restore --archive-dir $restorePart
    if ($LASTEXITCODE -ne 0) { throw "Archive restore failed: $restorePart" }
    python -B tools/kws_revision_archive.py verify --archive-dir $restorePart --check-worktree
    if ($LASTEXITCODE -ne 0) { throw "Restored file verification failed: $restorePart" }
}
```

先恢复v0.1是为了保留本版校准比较的历史参数来源；实际CAF1运行参数始终指向
`build/kws_causal_fe_v1/`，不以CAU1代替CAF1。目标目录必须不存在，已有版本不覆盖。
更详细的独立恢复结果、finite复验和真实PCM命令见v0.2记录。

以下是历史非因果r1恢复示例：

在现有仓库根目录执行，目标目录必须尚不存在：

```powershell
git status --short
git worktree add --detach ../NPU-noncausal-20261020 kws-noncausal-baseline-r1-20261020
Set-Location ../NPU-noncausal-20261020
python -B tools/kws_revision_archive.py verify --archive-dir releases/kws-noncausal-baseline-20261020
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-noncausal-baseline-20261020
python -B tools/kws_revision_archive.py verify --archive-dir releases/kws-noncausal-baseline-20261020 --check-worktree
```

若恢复后要继续修改，先新建分支，例如：

```powershell
git switch -c codex/revisit-noncausal
```

每个历史阶段使用其对应 tag、release 和版本记录，不要将旧代码和新模型混用。
不要用 `git reset --hard` 或 `git clean -fdx` 作为日常“切回旧版”的操作；
它们会丢弃未提交工作或删除被忽略的资产。

### 4.2 从 bundle 恢复

下面示例从独立保存的 bundle 克隆到一个不存在的新目录：

```powershell
git clone X:/backups/kws-history-20261020.bundle NPU-restored
Set-Location NPU-restored
git switch --detach kws-noncausal-baseline-r1-20261020
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-noncausal-baseline-20261020
```

`X:/backups/...` 是用户保存备份后的示例路径，不是本次已经创建的外部备份。
bundle不会包含未提交文件和外部WAV/EDA安装；Git中的release压缩包则包含在bundle内。

### 4.3 恢复工具的边界

[kws_revision_archive.py](../../tools/kws_revision_archive.py) 在读取时校验完整ZIP与
逐文件SHA，只允许规范化的仓库 `build/` 相对路径，拒绝越界路径。
恢复先检查所有目标及已存在父目录：相同文件保留，任意不同文件或父路径
冲突提前报错；之后仅以独占创建方式补齐缺失文件，无强制覆盖选项。
磁盘故障等运行期I/O错误仍可能留下部分已创建文件，解决故障后可重复执行。

## 5. 每轮迭代必须完成的记录

1. 开始前记录 `git status`、起始 commit/tag、现用模型与调度SHA。不要覆盖
   上一轮release、fixture或报告；为本轮新建目录。
2. 使用 `codex/<topic>` 分支；读当前架构和迁移计划，确认修改的是根仓库实现，
   而非 `algorithm/.../project` 中的交付快照。
3. 从 [模板](VERSION_TEMPLATE.md) 创建 `versions/<version>.md`：
   写明问题、最终行为、文件清单、接口/ABI/数值/时序/存储变化及兼容策略。
4. 运行与修改相关的检查。分别写出实际PASS、FAIL、SKIP和未执行项；记录
   命令、工具版本、源/模型哈希、日志、非零比较数、适用范围。
5. 更新架构文档受影响段落；更新迁移计划阶段状态；在CHANGELOG新增条目。
   保留旧报告，不用新结论改写旧实验。模型参数和调度改变时冻结新资产。
6. 检查 `git diff --check` 和待提交清单，提交源码、测试、文档及所需资产。
   在达到该阶段的明确门禁后创建 annotated tag。文档规划可以单独打tag，
   但名称与状态必须表明它不是硬件完成版本。
7. 用新检出目录验证恢复步骤、资产哈希和必要软件检查；重要节点保存新的
   Git bundle。需要共享时按用户授权推送指定分支及指定tag，不自动推送所有refs。

建议因果迁移阶段使用 `kws-causal-g0-YYYYMMDD` 至 `kws-causal-g6-YYYYMMDD`
一类名称，具体门禁以[迁移计划](../plans/kws_causal_rtl_migration_v1.md)为准。
这些名称目前是建议，不能提前创建成“已完成”标签。

## 6. 新对话接手顺序

1. 读[总账](CHANGELOG.md)，解析当前版本tag，查看实际工作区是否有未提交修改。
2. 读[架构基线](../architecture/kws_current_rtl_baseline_20261020.md)，区分已实现与历史限制。
3. 读[因果迁移计划](../plans/kws_causal_rtl_migration_v1.md)的交接入口和当前阶段。
4. 先确认旧版本可恢复、旧模型与fixture身份正确，再从第一个未完成阶段推进。
5. 不因为读到计划就自动启动训练或长回归；以当前用户授权的任务范围为准。
   已获实现授权时按阶段连续执行，只有真正缺失的模型数据或产品指标才需提问。
