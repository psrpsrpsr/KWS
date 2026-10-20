# 固定 FE 因果 KWS v0.2 归档

本版本于 2026-10-20 开始验证，2026-10-21 完成封包。CAF1/CFP1 的特征域
G4 六步、PCM 三种模式以及 GAP/logits/window 三项实际 checker 负例均已通过；
本目录将模型资产与完整验证证据分成三个互斥、联合完整的标准归档。
文件身份与终态见 `selection_audit.json`；ZIP/manifest/清单 SHA 见 `archive_index.json`。
本次归档校验不重新运行 EDA，也不等同于新 checkout 的独立恢复演练。

## 文件与容量

| 子归档 | 文件数 | 原始字节 | ZIP 字节 | ZIP SHA-256 |
|---|---:|---:|---:|---|
| [model-assets](model-assets/README.md) | 860 | 158,322,979 | 66,824,158 (63.73 MiB) | `ccd92e6d25113b702cd9e20b8706168a746f52fb2e7c9e53db6f14baa0e43108` |
| [rtl-evidence](rtl-evidence/README.md) | 1,505 | 247,087,036 | 55,833,663 (53.25 MiB) | `400c413399a2f00ae12275e9bd19cb6acd80f1e52fcb1461526f9c7570055876` |
| [checker-evidence](checker-evidence/README.md) | 1,388 | 212,122,814 | 48,375,271 (46.13 MiB) | `4c76213fff1c59dd94a7a8332e72c3aeb5a5e8d4f0cc392bb93e8f58611e7b96` |

合计 **3,753 文件、617,532,829 B 原始数据、
171,033,092 B ZIP**。每包小于 95 MiB；未更改标准归档工具。
顶层 `asset_selection.json` 等于三包清单的无重复并集，`selection_inventory.json`
记录每个文件的原始字节数/SHA。三份 `verification.log` 均证明
`verify --check-worktree` 成功。ZIP 成员保留原始字节，包括日志换行。

## 保留范围和解释

- `model-assets`：数据索引、960 条训练校准样本及特征、validation/test NPZ cache、
  bundle/program/lowering、模型 banks、两份 stream fixture、PCM r1/r2 原始 fixture、
  有限窗评估输出、数值/边界审计、NPU 综合报告、runner 测试和最终 review/resource ledger。
- `rtl-evidence`：首次 selected-ROM 冻结失败的 campaign/child、成功 G4 campaign 及六个 child、
  PCM MODE1/2/3 及外层报告、组合 FE+NPU STA、最终性能汇总及其生成脚本。
- `checker-evidence`：检查器审核测试 r1/r2/r3、未启动 EDA 就弃用的 checker r1、
  最终 checker r2 的三套 fault fixture、所有 source snapshot、旧 FE 来源和三个真实负例 child。
  原 child 的 `failed` 状态保留：对应预期数值/标签错误，并由外层审核确认正常完成且未超时。
  两版各有两个 manifest 绑定的冻结 `.pyc`，共四文件作为证据例外保留。

审核测试 r1 的两项 Windows 进程清理因沙箱权限失败，r2 为相关 27/27 通过，
r3 为这两项清理测试提权后 2/2 通过。首次 feature r1 是启动 EDA 前的 runner
冻结失败，checker r1 是启动 EDA 前弃用；均不能被解释为 RTL 功能通过或失败。
旧 FE 负例复用经过 19/19 源码相同核对的历史证据，明确不是新 CAF1 仿真。
所有失败和弃用记录均保留。

排除项逐项列于 `excluded_files.json`：仿真/综合缓存、DCP、波形、可执行二进制、
未绑定 Python 缓存及重复临时测试目录。校准/评估 NPZ 是模型输入证据，仍被保留。
外部 GSC WAV 数据集不打包；已有 2 秒和 3 秒生成 fixture `source.wav` 保留。

## 功能结论与限制

CAF1 image SHA-256：
`471da8c85136cfe378605ca193ec355638417b87976414cd76b085f0c76af41f`。
schedule semantic SHA：
`500423b0d59b9b02c6f51ecd397f355fbf75f3b6149d0c26a22d2eb67a612be0`。
当前默认旧模型调度保留；运行 CAF1 必须显式选择配套 ROM。

实时 PCM 在 25 MHz / 16 kHz 下接受 48,000 样本，生成 299 帧及 199 组 logits，
采样 deadline miss 为零；首组 valid 为 1.01920756 秒，稳态间隔约 10 ms。
完整口径与来源见恢复后的
`build/kws_causal_fe_v1/acceptance_summary_r1/summary.json`，
SHA `3b5a7f008f79abd968ef1bede86f1a663be5606b5c1f614ee9e96c8d8a3caff2`。
持续滑窗推理、历史预热和 finite utterance 的边界须分别解释。

有限窗 validation 为 2966/3093（95.893954%），冻结 test 为 2969/3081（96.364817%），
同 FE 浮点 test 为 2970/3081。历史 checkpoint 划分重叠、重复零 silence 与 v0.01
数据协议的限制见版本记录；这些测量不构成连续触发 FAR/FRR 或每小时误唤醒资格认证。
综合结果是 FPGA OOC post-synthesis 估计；组合顶层 WHS = -0.389 ns，存在 1746 个
hold 违例，不声称物理时序或功耗签核。Macro 是行为模型，CPU AXI wrapper 尚待独立实现。

## 外部依赖和版本

首先使用**已存在且包含本目录的最终 Git 提交/标签**创建独立 checkout；本说明不填
尚未生成的未来提交 SHA。Git 保存 RTL、Python 工具、schema、固定 FE 表与算法 checkpoint；
本目录只恢复 `build/` 资产。v0.1 characterization 归档用于已有准确率比较的 baseline bundle，
建议一起恢复；旧非因果 baseline 归档仅在重跑旧兼容测试时另行恢复。

检查归档只需 Python 标准库。软件数值复验需要该版本的 NumPy/PyTorch 等依赖，
重新从音频生成索引/特征需要外部
`E:/24212020150/kws soc/qualcomm-kws/bcresnet-main/data_2/speech_commands_v0.01/`。
EDA 重跑依赖原验证使用的 Windows Vivado/XSim 2021.1。历史报告中的绝对路径和命令
保持原样；迁移机器时应另建输入路径和新运行记录，不能修改旧报告继续沿用旧 SHA。

## 在新 checkout 恢复

从当前项目根目录执行；目标必须尚不存在，输入真实的已存在版本引用：

```powershell
$ErrorActionPreference = 'Stop'
function Invoke-ArchiveChecked {
    param([Parameter(Mandatory=$true)][string]$Executable,
          [Parameter(ValueFromRemainingArguments=$true)][string[]]$Arguments)
    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Executable exited with code $LASTEXITCODE" }
}
$restoreRevision = Read-Host '输入已存在且包含此 release 的提交或标签'
if ([string]::IsNullOrWhiteSpace($restoreRevision)) { throw '缺少实际版本' }
$restoreDirectory = Join-Path (Split-Path (Get-Location) -Parent) 'achieve_memory-restore-v02'
if (Test-Path -LiteralPath $restoreDirectory) { throw '恢复目录已存在' }
Invoke-ArchiveChecked git worktree add --detach $restoreDirectory $restoreRevision
Set-Location -LiteralPath $restoreDirectory
Invoke-ArchiveChecked git rev-parse HEAD
$restoreArchives = @(
    'releases/kws-causal-characterization-v0.1-20261020',
    'releases/kws-causal-fixed-fe-v0.2-20261020/model-assets',
    'releases/kws-causal-fixed-fe-v0.2-20261020/rtl-evidence',
    'releases/kws-causal-fixed-fe-v0.2-20261020/checker-evidence'
)
foreach ($archiveDirectory in $restoreArchives) {
    Invoke-ArchiveChecked python -B tools/kws_revision_archive.py verify --archive-dir $archiveDirectory
}
foreach ($archiveDirectory in $restoreArchives) {
    Invoke-ArchiveChecked python -B tools/kws_revision_archive.py restore --archive-dir $archiveDirectory
}
foreach ($archiveDirectory in $restoreArchives) {
    Invoke-ArchiveChecked python -B tools/kws_revision_archive.py verify --archive-dir $archiveDirectory --check-worktree
}
```

工具先校验 ZIP SHA、精确成员集合及逐文件 SHA/大小，再检查全部目标路径和冲突。
它拒绝路径穿越、Windows 盘符/ADS、非 `build/` 路径、符号链接和大小写冲突；
仅独占创建缺失文件，相同文件保留，任意不同字节提前拒绝。多文件或多包恢复不是原子事务；
磁盘故障后可安全重试，相同文件仍保留。不要强制覆盖、reset、clean 或删除原工作区。
单次工具校验会将该包数据读入内存，请预留至少最大包的解压数据及运行余量。

## 不运行 EDA 的软件复验

在上述新 checkout 创建新输出目录，不能覆盖旧报告：

```powershell
$restoreCheckDirectory = Join-Path 'build/restore-checks' ([Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $restoreCheckDirectory | Out-Null
Invoke-ArchiveChecked python -B tools/validate_kws_causal_finite.py --bundle build/kws_causal_fe_v1/bundle_r1 --image build/kws_causal_fe_v1/program_r1/model_image.bin --manifest build/kws_causal_fe_v1/program_r1/manifest.json --report "$restoreCheckDirectory/finite.json"
Invoke-ArchiveChecked python -B tools/validate_kws_causal_stream_boundaries.py --bundle build/kws_causal_fe_v1/bundle_r1 --image build/kws_causal_fe_v1/program_r1/model_image.bin --manifest build/kws_causal_fe_v1/program_r1/manifest.json --lowering build/kws_causal_fe_v1/lowering_r1.json --stream-dir build/kws_causal_fe_v1/stream_r1 --out-dir "$restoreCheckDirectory/boundaries"
```

重做有限窗准确率比较可复用包内 cache，避免再次读取 WAV：

```powershell
Invoke-ArchiveChecked python -B tools/evaluate_kws_fixed_fe.py --index build/kws_causal_fe_v1/data_index/validation.json --cache build/kws_causal_fe_v1/validation_cache_r1/fixed_fe_features.npz --baseline-bundle build/kws_causal_v1/bundle --candidate-bundle build/kws_causal_fe_v1/bundle_r1 --out-dir "$restoreCheckDirectory/validation"
Invoke-ArchiveChecked python -B tools/evaluate_kws_fixed_fe.py --index build/kws_causal_fe_v1/data_index/official_test.json --cache build/kws_causal_fe_v1/test_cache_r1/fixed_fe_features.npz --baseline-bundle build/kws_causal_v1/bundle --candidate-bundle build/kws_causal_fe_v1/bundle_r1 --out-dir "$restoreCheckDirectory/test"
```

这些是复验命令，不表示在封包期间已经重跑。归档/恢复通过证明字节保真；新的软件、
RTL 或 PCM 验收应单独保留来源绑定和运行报告，不能用本归档的历史 PASS 证明新修改。
