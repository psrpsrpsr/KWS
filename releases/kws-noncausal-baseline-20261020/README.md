# 非因果流式 KWS 基线资产：2026-10-20

对应不可移动的 Git 标签：`kws-noncausal-baseline-20261020`。

这是当前代码与既有实验资产的冻结，不是新的训练、RTL 仿真或物理签核。
此版本仍使用非因果模型、58-hop 前视、101 帧滑动 GAP，以及当前 ABI2
W8A8 算术规则。因果迁移尚未实施。

## 保存范围

- Git 保存当前源码、生成的调度 ROM、测试、规范、算法审阅包和既有评估包。
- `assets.zip` 保存原来被 `build/` 忽略的生产镜像、lowering IR、认证的
  full69 fixture、流式 fixture、连续前端 fixture。
- 同时保存 2026-10-15 关键验收的报告、日志、冻结源码及必要索引。历史
  报告中的绝对路径保留原样；不代表另一台机器上的路径仍然有效。
- `asset_selection.json` 给出归档文件选择；`assets_manifest.json` 给出每个
  文件的原始仓库路径、字节数、SHA-256 和压缩包 SHA-256。
- 不收录模拟器工作库、波形、`test_runs` 临时目录或 Python 缓存。
  原始 WAV 数据、Vivado 安装与 Python 环境不随归档分发。

## 在恢复出的旧代码中使用

先在新目录检出上述 Git 标签，再在新目录执行：

```powershell
python -B tools/kws_revision_archive.py verify --archive-dir releases/kws-noncausal-baseline-20261020
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-noncausal-baseline-20261020
python -B tools/kws_revision_archive.py verify --archive-dir releases/kws-noncausal-baseline-20261020 --check-worktree
```

恢复工具只创建缺失的 `build/` 文件。已有文件相同则保留；发现任意冲突，
会在写入任何文件前退出，不覆盖用户数据。不要用删除整个 `build/` 的方式
处理冲突，应使用独立检出目录。

恢复后可执行软件契约检查：

```powershell
python -B -m unittest -v tools.test_kws_stream_schedule tools.test_kws_stream_reference tools.test_kws_stream_assets tools.test_kws_continuous_fe_reference
```

RTL 回归和综合仍需要兼容的本地 Vivado/XSim。命令、工具版本、证据范围以
`spec/abi2/kws_stream_execution_plan.md` 为准。此归档保证资产可查与可恢复，
不把重新运行的前置条件自动视为通过。
