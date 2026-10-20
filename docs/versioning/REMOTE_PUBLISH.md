# 默认远端与发布操作

用户于2026-10-20指定：今后说“提交远程仓库”，默认提交到：

- 仓库：<https://github.com/CIM-Arch-Lab/NebulaCore>
- Git URL：`https://github.com/CIM-Arch-Lab/NebulaCore.git`
- 分支：`feature/nc-a0-abi2-w8a8-e2e`
- 项目目录：`targets/nc_a0_single_macro/`

本地`origin`已指向该仓库；旧`psrpsrpsr/NPU`保留为`legacy-npu`。
用户是在设置目标，不是在授权以后没有请求时自动推送。

## 两种检出布局

1. **当前独立项目工作区**：`rtl/`、`tools/`、`docs/`等直接位于根目录。
   `codex/causal-migration-plan`保存该布局的源码与完整历史。
2. **NebulaCore目标分支**：相同项目位于`targets/nc_a0_single_macro/`。
   先进入该目录再执行计划中的Python/Make命令。不要将独立项目覆盖到NebulaCore根目录。

因果部署主文档在远端目标分支中的路径：
`targets/nc_a0_single_macro/docs/plans/kws_causal_rtl_migration_v1.md`。
当前架构说明同理位于该target下的`docs/architecture/`。

原3个版本tag保持独立项目根布局。检出这些tag时直接在检出根目录运行恢复命令；
检出NebulaCore分支时先进入target目录。tag、分支布局不同，不要混用工作目录。

## 后续发布步骤

1. 查看工作区状态，按版本制度提交本轮源码、测试、文档、模型及必要归档。
2. `git fetch origin feature/nc-a0-abi2-w8a8-e2e`，确认远端最新提交。
3. 在独立worktree中从远端最新分支建立发布分支，或继续上次已同步的发布分支。
   第一次发布使用`codex/nebula-causal-handoff`；不要覆盖其他会话的未提交工作。
4. 将本地已提交项目内容映射到`targets/nc_a0_single_macro/`。
   保留远端独有的`target.yaml`、历史文档和其他目标；根治理文件不能覆盖。
   target README应保留NebulaCore说明并增加当前入口。受SHA绑定的资产保留原字节，
   target内Git属性必须确保不会被仓库根级`*.json text`等规则转换换行。
5. 比较上次发布源与本轮源，明确处理删除/重命名；不得用“删除整个target再复制”
   的方式丢掉远端独有文件。远端同名文件若包含本地未吸收的新改动，先做三方比较。
6. 初次发布把源历史作为发布提交的第二父提交保留；目录迁移不能用普通不相关
   根目录自动merge。使用`ours --no-commit`仅保留远端初始树，随后必须实际映射
   并验证文件，再完成merge commit；只有`ours`而未同步内容不算发布。
   后续发布仍需显式完成target映射，不能假定Git能自动识别两种布局。
7. 验证源文件与target文件一致性、算法SHA、资产认证、必要的软件检查和
   `git diff --check`。记录特意保留/合并的文件；本轮未跑RTL仿真不能写为新PASS。
8. 在发布worktree内明确推送目标：

   ```powershell
   git push origin HEAD:refs/heads/feature/nc-a0-abi2-w8a8-e2e
   ```

   指定需要发布的版本tag，禁止`--force`、`--mirror`或无差别`--tags`。
   若远端前进或保护规则拒绝，保留本地成果，先吸收远端更新或走PR流程；
   不绕过分支保护。当前用户已明确授权本次直接提交该feature分支。
9. 用`git ls-remote`核对远端branch/tag的实际对象ID，并记录发布提交。

首次发布的源码与远端历史通过两父提交连接，原版本tag可以正常恢复。
本机Git配置不是受版本管理的文件；在新电脑clone后需要重新核对`origin`。
