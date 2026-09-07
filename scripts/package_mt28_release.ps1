[CmdletBinding()]
param(
    [string]$OutputDirectory,
    [string]$ReleaseName = ("KWS_RTL_Micron_MT28_Complete_Package_{0}" -f (Get-Date -Format 'yyyyMMdd')),
    [switch]$Overwrite,
    [switch]$DeletePriorPackage
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$repoDir = [System.IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$workspaceDir = [System.IO.Path]::GetFullPath((Split-Path -Parent $repoDir))
if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path $workspaceDir 'output'
}
$OutputDirectory = [System.IO.Path]::GetFullPath($OutputDirectory)
$expectedOutput = [System.IO.Path]::GetFullPath((Join-Path $workspaceDir 'output'))
if ($OutputDirectory -ne $expectedOutput) {
    throw "For safety this release script only writes to $expectedOutput (got $OutputDirectory)"
}

# Keep every generated/deleted target a simple child of output/.  This also
# prevents -Overwrite from deleting the known prior package before the new one
# has completed its extract-and-hash verification.
if ([string]::IsNullOrWhiteSpace($ReleaseName) -or
    $ReleaseName -notmatch '\A[A-Za-z0-9][A-Za-z0-9_-]*\z') {
    throw 'ReleaseName may contain only ASCII letters, digits, underscore, and hyphen.'
}

$stageDir = Join-Path $OutputDirectory $ReleaseName
$zipPath = Join-Path $OutputDirectory ($ReleaseName + '.zip')
$shaPath = $zipPath + '.sha256'
$priorZip = Join-Path $OutputDirectory 'KWS_RTL_NORFlash_Package_20260907.zip'
$priorSha = $priorZip + '.sha256'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

if ($zipPath -ieq $priorZip -or $shaPath -ieq $priorSha -or
    $stageDir -ieq $priorZip -or $stageDir -ieq $priorSha) {
    throw 'The new release name collides with the prior incomplete package.'
}

function Assert-ChildPath {
    param([Parameter(Mandatory=$true)][string]$Path,
          [Parameter(Mandatory=$true)][string]$Parent)
    $full = [System.IO.Path]::GetFullPath($Path)
    $root = [System.IO.Path]::GetFullPath($Parent).TrimEnd('\') + '\'
    if (-not $full.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing path outside expected parent: $full (parent $root)"
    }
    return $full
}

function Copy-TreeFiltered {
    param([Parameter(Mandatory=$true)][string]$Source,
          [Parameter(Mandatory=$true)][string]$Destination,
          [string[]]$ExcludedSegments = @(),
          [string[]]$ExcludedExtensions = @())

    $sourceFull = [System.IO.Path]::GetFullPath($Source).TrimEnd('\')
    foreach ($file in Get-ChildItem -LiteralPath $sourceFull -Recurse -File) {
        $relative = $file.FullName.Substring($sourceFull.Length + 1)
        $segments = $relative -split '[\\/]'
        $skip = $false
        foreach ($segment in $segments) {
            if ($ExcludedSegments -contains $segment) { $skip = $true; break }
        }
        if ($skip -or ($ExcludedExtensions -contains $file.Extension.ToLowerInvariant())) {
            continue
        }
        $target = Join-Path $Destination $relative
        $targetParent = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $targetParent -PathType Container)) {
            New-Item -ItemType Directory -Path $targetParent -Force | Out-Null
        }
        Copy-Item -LiteralPath $file.FullName -Destination $target -Force
    }
}

function Copy-RequiredFile {
    param([Parameter(Mandatory=$true)][string]$Source,
          [Parameter(Mandatory=$true)][string]$Destination)
    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) {
        throw "Required release artifact is missing: $Source"
    }
    $parent = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
}

function Assert-ArtifactFresh {
    param([Parameter(Mandatory=$true)][string]$Artifact,
          [Parameter(Mandatory=$true)][string[]]$Inputs,
          [Parameter(Mandatory=$true)][string]$Label)
    if (-not (Test-Path -LiteralPath $Artifact -PathType Leaf)) {
        throw "Required release artifact is missing: $Artifact"
    }
    $artifactItem = Get-Item -LiteralPath $Artifact
    foreach ($inputPath in $Inputs) {
        if (-not (Test-Path -LiteralPath $inputPath -PathType Leaf)) {
            throw "Freshness input for $Label is missing: $inputPath"
        }
        $inputItem = Get-Item -LiteralPath $inputPath
        if ($artifactItem.LastWriteTimeUtc -lt $inputItem.LastWriteTimeUtc) {
            throw ("Stale {0}: {1} ({2:o}) is older than {3} ({4:o})" -f `
                $Label, $Artifact, $artifactItem.LastWriteTimeUtc,
                $inputPath, $inputItem.LastWriteTimeUtc)
        }
    }
}

# A complete artifact set is necessary but not sufficient.  Require the
# human-readable verification record to have been deliberately released after
# all three hardware and software builds; board execution remains a separate
# and explicitly unfinished gate.
$verificationSource = Join-Path $repoDir 'doc\mt28ew256_build_verification_2026_09_07.md'
if (-not (Test-Path -LiteralPath $verificationSource -PathType Leaf)) {
    throw "Required build verification record is missing: $verificationSource"
}
$verificationText = Get-Content -LiteralPath $verificationSource -Raw
if ($verificationText -notmatch '当前交付状态：BUILD VERIFIED / BOARD NOT RUN' -or
    $verificationText -match '当前交付状态：RELEASE HOLD') {
    throw 'Build verification is not released: complete all three Vivado/Vitis builds and update BUILD_VERIFICATION before packaging.'
}

New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
foreach ($target in @($stageDir, $zipPath, $shaPath)) {
    if (Test-Path -LiteralPath $target) {
        if (-not $Overwrite) {
            throw "Output already exists: $target (use -Overwrite to replace this new release)"
        }
        $safeTarget = Assert-ChildPath -Path $target -Parent $OutputDirectory
        Remove-Item -LiteralPath $safeTarget -Recurse -Force
    }
}
New-Item -ItemType Directory -Path $stageDir | Out-Null

# Current authored repository, including the caller's uncommitted working-tree
# material. Generated dependency trees and stale backup/cache files are omitted.
$repoTarget = Join-Path $stageDir 'KWS_serial'
New-Item -ItemType Directory -Path $repoTarget | Out-Null
Copy-TreeFiltered -Source $repoDir -Destination $repoTarget `
    -ExcludedSegments @('.git', '.Xil', '__pycache__', 'node_modules', 'deck_build', '_chk', 'xsim_norflash') `
    -ExcludedExtensions @('.pyc', '.pyo', '.bak')

# Upstream/reference model and useful platform manuals that live beside the
# repository. Invalid anti-bot HTML files named *.pdf are intentionally absent.
$referenceTarget = Join-Path $stageDir 'reference_model\bcresnet-main'
New-Item -ItemType Directory -Path $referenceTarget -Force | Out-Null
Copy-TreeFiltered -Source (Join-Path $workspaceDir 'bcresnet-main') `
    -Destination $referenceTarget -ExcludedSegments @('.git', '__pycache__') `
    -ExcludedExtensions @('.pyc', '.pyo')

Copy-RequiredFile -Source (Join-Path $workspaceDir 'AN831_UG.pdf') `
    -Destination (Join-Path $stageDir 'external_manuals\AN831_UG.pdf')
Copy-RequiredFile -Source (Join-Path $workspaceDir 'cource_s1_ALINX_ZYNQ(AC7010_AC7020)开发平台基础教程V1.06.pdf') `
    -Destination (Join-Path $stageDir 'external_manuals\cource_s1_ALINX_ZYNQ(AC7010_AC7020)开发平台基础教程V1.06.pdf')
Copy-RequiredFile -Source (Join-Path $workspaceDir 'ALINX黑金AC7010_AC7020核心板用户手册V1.2.pdf') `
    -Destination (Join-Path $stageDir 'external_manuals\ALINX黑金AC7010_AC7020核心板用户手册V1.2.pdf')
Copy-RequiredFile -Source (Join-Path $workspaceDir 'qualcomm-kws模型解析V2.docx') `
    -Destination (Join-Path $stageDir 'legacy_reference\qualcomm-kws模型解析V2.docx')
Copy-RequiredFile -Source (Join-Path $workspaceDir 'AGENTS.md') `
    -Destination (Join-Path $stageDir 'supplementary_docs\AGENTS.md')

# Keep the three small source-audio examples used for quick host-side checks.
# The workspace test/ directory is a 216-MB raw Speech Commands corpus subset;
# it is intentionally not duplicated because it is test data, not authored RTL
# or documentation.  This exclusion is stated explicitly in the manifest.
$audioTarget = Join-Path $stageDir 'sample_audio'
New-Item -ItemType Directory -Path $audioTarget -Force | Out-Null
Copy-TreeFiltered -Source (Join-Path $workspaceDir 'audio') -Destination $audioTarget

# Board-ready artifacts. Requiring every file prevents a stale/partial release
# from being emitted when one of the three isolated builds failed.
$artifacts = @(
    [pscustomobject]@{ Source = "$workspaceDir\mt28_test_bd_2021\mt28_test_bd_2021.runs\impl_1\mt28_test_top_wrapper.bit"; Target = 'prebuilt_mt28\test\mt28_test_top_wrapper.bit' },
    [pscustomobject]@{ Source = "$workspaceDir\mt28_test_bd_2021\hw_export\mt28_test_wrapper.xsa"; Target = 'prebuilt_mt28\test\mt28_test_wrapper.xsa' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_vitis_ws_mt28_test\mt28_test_app\Debug\mt28_test_app.elf"; Target = 'prebuilt_mt28\test\mt28_test_app.elf' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_vitis_ws_mt28_test\mt28_test_app\_ide\psinit\ps7_init.tcl"; Target = 'prebuilt_mt28\test\ps7_init.tcl' },

    [pscustomobject]@{ Source = "$workspaceDir\mt28_provision_bd_2021\mt28_provision_bd_2021.runs\impl_1\mt28_provision_top_wrapper.bit"; Target = 'prebuilt_mt28\provision\mt28_provision_top_wrapper.bit' },
    [pscustomobject]@{ Source = "$workspaceDir\mt28_provision_bd_2021\hw_export\mt28_provision_wrapper.xsa"; Target = 'prebuilt_mt28\provision\mt28_provision_wrapper.xsa' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_vitis_ws_mt28_provision\mt28_provision_app\Debug\mt28_provision_app.elf"; Target = 'prebuilt_mt28\provision\mt28_provision_app.elf' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_vitis_ws_mt28_provision\mt28_provision_app\_ide\psinit\ps7_init.tcl"; Target = 'prebuilt_mt28\provision\ps7_init.tcl' },

    [pscustomobject]@{ Source = "$workspaceDir\kws_bd_2021_mt28_kws\kws_bd_2021_mt28_kws.runs\impl_1\kws_mt28_top_wrapper.bit"; Target = 'prebuilt_mt28\kws_read\kws_mt28_top_wrapper.bit' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_bd_2021_mt28_kws\hw_export\kws_mt28_kws.xsa"; Target = 'prebuilt_mt28\kws_read\kws_mt28_kws.xsa' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_vitis_ws_mt28_kws\kws_mt28_kws_app\Debug\kws_mt28_kws_app.elf"; Target = 'prebuilt_mt28\kws_read\kws_mt28_kws_app.elf' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_vitis_ws_mt28_kws\kws_mt28_kws_app\_ide\psinit\ps7_init.tcl"; Target = 'prebuilt_mt28\kws_read\ps7_init.tcl' },

    [pscustomobject]@{ Source = "$workspaceDir\mt28_test_bd_2021\mt28_test_utilization.rpt"; Target = 'prebuilt_mt28\test\utilization.rpt' },
    [pscustomobject]@{ Source = "$workspaceDir\mt28_test_bd_2021\mt28_test_timing.rpt"; Target = 'prebuilt_mt28\test\timing.rpt' },
    [pscustomobject]@{ Source = "$workspaceDir\mt28_test_bd_2021\mt28_test_drc.rpt"; Target = 'prebuilt_mt28\test\drc.rpt' },
    [pscustomobject]@{ Source = "$workspaceDir\mt28_provision_bd_2021\mt28_provision_utilization.rpt"; Target = 'prebuilt_mt28\provision\utilization.rpt' },
    [pscustomobject]@{ Source = "$workspaceDir\mt28_provision_bd_2021\mt28_provision_timing.rpt"; Target = 'prebuilt_mt28\provision\timing.rpt' },
    [pscustomobject]@{ Source = "$workspaceDir\mt28_provision_bd_2021\mt28_provision_drc.rpt"; Target = 'prebuilt_mt28\provision\drc.rpt' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_bd_2021_mt28_kws\bd_utilization.rpt"; Target = 'prebuilt_mt28\kws_read\utilization.rpt' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_bd_2021_mt28_kws\bd_timing.rpt"; Target = 'prebuilt_mt28\kws_read\timing.rpt' },
    [pscustomobject]@{ Source = "$workspaceDir\kws_bd_2021_mt28_kws\bd_drc.rpt"; Target = 'prebuilt_mt28\kws_read\drc.rpt' }
)

# Refuse mixed-generation releases.  Existence is insufficient: a prior bit
# or ELF may remain after a source edit.  These conservative timestamp gates
# force all three hardware exports and their matching applications to be
# rebuilt from the currently packaged inputs.
$testBit = $artifacts[0].Source;  $testXsa = $artifacts[1].Source
$testElf = $artifacts[2].Source;  $testInit = $artifacts[3].Source
$provBit = $artifacts[4].Source;  $provXsa = $artifacts[5].Source
$provElf = $artifacts[6].Source;  $provInit = $artifacts[7].Source
$kwsBit  = $artifacts[8].Source;  $kwsXsa  = $artifacts[9].Source
$kwsElf  = $artifacts[10].Source; $kwsInit = $artifacts[11].Source

$mt28HwInputs = @(
    (Join-Path $repoDir 'src\norflash_mt28ew256_test_ctrl.v'),
    (Join-Path $repoDir 'constraints\mt28ew256.xdc'),
    (Join-Path $repoDir 'scripts\create_bd_2021_mt28.tcl')
)
$kwsHwInputs = @(
    @(Get-ChildItem -LiteralPath (Join-Path $repoDir 'src') -Recurse -File -Filter '*.v' |
        ForEach-Object { $_.FullName })
    @(Get-ChildItem -LiteralPath (Join-Path $repoDir 'ip') -Recurse -File |
        Where-Object { $_.Extension -in @('.xci', '.coe') } |
        ForEach-Object { $_.FullName })
    @(Get-ChildItem -LiteralPath (Join-Path $repoDir 'scripts') -File |
        Where-Object { $_.Extension -in @('.coe', '.hex') } |
        ForEach-Object { $_.FullName })
    (Join-Path $repoDir 'constraints\mt28ew256_kws_read.xdc')
    (Join-Path $repoDir 'scripts\create_bd_2021_mt28_kws.tcl')
)
$audioHeaders = @(Get-ChildItem -LiteralPath (Join-Path $repoDir 'vitis_app') -File |
    Where-Object { $_.Name -eq 'test_batch.h' -or $_.Name -like 'audio_*.h' } |
    ForEach-Object { $_.FullName })
Assert-ArtifactFresh -Artifact $testBit -Inputs $mt28HwInputs -Label 'MT28 test bitstream'
Assert-ArtifactFresh -Artifact $testXsa -Inputs ($mt28HwInputs + $testBit) -Label 'MT28 test XSA'
Assert-ArtifactFresh -Artifact $provBit -Inputs $mt28HwInputs -Label 'MT28 provision bitstream'
Assert-ArtifactFresh -Artifact $provXsa -Inputs ($mt28HwInputs + $provBit) -Label 'MT28 provision XSA'
Assert-ArtifactFresh -Artifact $kwsBit -Inputs $kwsHwInputs -Label 'MT28 KWS bitstream'
Assert-ArtifactFresh -Artifact $kwsXsa -Inputs ($kwsHwInputs + $kwsBit) -Label 'MT28 KWS XSA'

Assert-ArtifactFresh -Artifact $testElf -Inputs @(
    $testXsa, (Join-Path $repoDir 'vitis_app\mt28_test_main.c'),
    (Join-Path $repoDir 'vitis_app\mt28ew256_ctrl.h'),
    (Join-Path $repoDir 'scripts\create_vitis_2021_mt28.tcl')) -Label 'MT28 test ELF'
Assert-ArtifactFresh -Artifact $testInit -Inputs @($testXsa) -Label 'MT28 test ps7_init'
Assert-ArtifactFresh -Artifact $provElf -Inputs (@(
    $provXsa, (Join-Path $repoDir 'vitis_app\mt28_audio_prov_main.c'),
    (Join-Path $repoDir 'vitis_app\mt28ew256_ctrl.h'),
    (Join-Path $repoDir 'scripts\create_vitis_2021_mt28.tcl')) + $audioHeaders) -Label 'MT28 provision ELF'
Assert-ArtifactFresh -Artifact $provInit -Inputs @($provXsa) -Label 'MT28 provision ps7_init'
Assert-ArtifactFresh -Artifact $kwsElf -Inputs (@(
    $kwsXsa, (Join-Path $repoDir 'vitis_app\kws_main_mt28.c'),
    (Join-Path $repoDir 'scripts\create_vitis_2021_mt28_kws.tcl')) +
    $audioHeaders) -Label 'MT28 KWS ELF'
Assert-ArtifactFresh -Artifact $kwsInit -Inputs @($kwsXsa) -Label 'MT28 KWS ps7_init'

foreach ($report in $artifacts[12..20]) {
    $modeBit = if ($report.Target -like 'prebuilt_mt28\test\*') { $testBit } `
               elseif ($report.Target -like 'prebuilt_mt28\provision\*') { $provBit } `
               else { $kwsBit }
    Assert-ArtifactFresh -Artifact $report.Source -Inputs @($modeBit) `
        -Label ("implementation report {0}" -f $report.Target)
}

foreach ($artifact in $artifacts) {
    Copy-RequiredFile -Source $artifact.Source -Destination (Join-Path $stageDir $artifact.Target)
}

Copy-RequiredFile -Source (Join-Path $repoDir 'doc\mt28ew256_board_provisioning_guide.md') `
    -Destination (Join-Path $stageDir 'QUICK_START_MT28.md')
Copy-RequiredFile -Source (Join-Path $repoDir 'doc\mt28ew256_build_verification_2026_09_07.md') `
    -Destination (Join-Path $stageDir 'BUILD_VERIFICATION.md')

$branch = (& git -C $repoDir branch --show-current).Trim()
$commit = (& git -C $repoDir rev-parse HEAD).Trim()
$describe = (& git -C $repoDir describe --tags --always --dirty).Trim()
$dirtyLines = @(& git -C $repoDir status --porcelain)
$versionLines = @(
    "Package: $ReleaseName",
    "Created: $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz'))",
    "Source workspace: $workspaceDir",
    "Source repository: $repoDir",
    "Branch: $branch",
    "HEAD: $commit",
    "Describe: $describe",
    'Snapshot type: current working tree (includes uncommitted user and MT28 delivery files)',
    'Target flash: Micron MT28EW256ABA1HJS-0SIT',
    'Board hardware verification: not implied by build artifacts; see BUILD_VERIFICATION.md'
)
if ($dirtyLines.Count -eq 0) {
    $versionLines += 'Working tree status: clean'
} else {
    $versionLines += "Working tree status: $($dirtyLines.Count) changed/untracked entries"
    $versionLines += '--- git status --porcelain ---'
    $versionLines += $dirtyLines
}
[System.IO.File]::WriteAllLines((Join-Path $stageDir 'VERSION_INFO.txt'), $versionLines, $utf8NoBom)

$manifest = @'
# KWS RTL / Micron MT28EW256 完整交付包

本包包含当前工作树中的完整 KWS RTL、测试平台、量化参数生成与参考模型、麦克风输入实现、
Micron `MT28EW256ABA1HJS-0SIT` 专用读写测试与安全 provisioning、KWS Flash 输入集成、
板卡/音频模块手册，以及本次构建生成的三套 bit/XSA/ELF。

## 首先阅读

1. `QUICK_START_MT28.md`：接线、安全门禁、构建、首次探测、scratch 测试、正式烧录和 KWS 验证。
2. `BUILD_VERIFICATION.md`：本次仿真/综合/实现/软件构建证据，以及仍需实体硬件完成的项目。
3. `KWS_serial/doc/mt28ew256_vs_tj25fw02ga.md`：器件规格、命令和时序依据。
4. `KWS_serial/doc/implementation_guide.md`：完整 KWS RTL/接口/FSM/PS 集成说明。

## 目录

| 目录 | 内容 |
|---|---|
| `KWS_serial/src` | KWS、预处理、I2S 麦克风、NOR reader、旧 writer 和 Micron 安全控制器 RTL |
| `KWS_serial/tb` | 算子/系统/麦克风/NOR 自检 testbench 与 Flash 行为模型 |
| `KWS_serial/scripts` | 仿真、综合、BD、Vitis、参数/向量生成和交付打包脚本 |
| `KWS_serial/vitis_app` | KWS、麦克风、NOR 读取、Micron test/provision 的裸机 C 和测试音频 |
| `KWS_serial/constraints` | 系统时序、AN831、旧 NOR 和 MT28 专用双向/只读 XDC |
| `KWS_serial/ip` | Vivado IP `.xci` 与 ROM 系数 |
| `KWS_serial/model` | BCResNet/QAT Python、checkpoint 与位精确参考材料 |
| `KWS_serial/doc` | 设计、实现、进度、板测、产品概览、Flash 规格与安全操作文档 |
| `prebuilt_mt28/test` | 只允许 sector 1 的首次探测/scratch 测试 bit、XSA、ELF、PS init、实现报告 |
| `prebuilt_mt28/provision` | 只允许 sector 1–8 的音频烧录 bit、XSA、ELF、PS init、实现报告 |
| `prebuilt_mt28/kws_read` | 24-bit 地址、从 sector 1 起读的 KWS bit、XSA、ELF、PS init、实现报告 |
| `reference_model` | Qualcomm BCResNet 参考实现及许可证 |
| `sample_audio` | `go.wav`、`on.wav`、`yes.wav` 三个小型主机侧输入示例 |
| `external_manuals` | AC7020、AN831 与开发平台参考手册 |
| `legacy_reference` | 历史算法解析材料，仅供追溯 |

## 最重要的安全边界

- 旧 `norflash_writer.v` / `flash_prov_main.c` / `kws_main_norflash.c` 仅作历史参考，禁止用其旧 bit/ELF 连接或擦写 Micron 实物。
- 新 test bitstream 的硬件范围是 sector 1；新 provision bitstream 是 sector 1–8；均无 chip erase。
- 软件必须精确通过 ID + CFI + POLICY，写入硬件 arm magic，并收到串口完整确认口令，才会擦写。
- scratch 测试会擦除 sector 1，必须在正式写入音频之前执行。
- 音频 word 区间是 `0x010000..0x087FFF`；sector 0 与 sector 9 以上均不写。
- 本包的“构建通过”不等于“实体 Flash 已验证”；上板结果必须按 QUICK_START 保存串口和波形证据。

工作区 `test/` 下的 6835 个原始 Speech Commands WAV（约 216 MB）属于外部测试数据集，
不属于本次 RTL/代码/文档交付，因此未重复打包；向量生成脚本、已生成 `.hex`/`.coe`、
模型 checkpoint 和三个快速检查 WAV 均已包含。

`KWS_serial/doc/deck_build` 和 `KWS_serial/scripts/xsim_norflash` 是可再生的文档/仿真构建缓存，
不属于源文件或验证证据，未纳入压缩包；成品 PPT/架构图及所有 testbench 均已包含。

逐文件 SHA-256、相对路径和大小见 `FILELIST_SHA256.tsv`。该清单不包含其自身，以避免循环哈希。
'@
[System.IO.File]::WriteAllText((Join-Path $stageDir 'PACKAGE_MANIFEST.md'), $manifest.TrimStart(), $utf8NoBom)

# Hash every payload file except the list itself.
$fileListPath = Join-Path $stageDir 'FILELIST_SHA256.tsv'
$hashLines = New-Object System.Collections.Generic.List[string]
$hashLines.Add("SHA256`tBytes`tPath")
foreach ($file in Get-ChildItem -LiteralPath $stageDir -Recurse -File | Sort-Object FullName) {
    if ($file.FullName -eq $fileListPath) { continue }
    $relative = $file.FullName.Substring($stageDir.Length + 1).Replace('\', '/')
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $hashLines.Add("$hash`t$($file.Length)`t$relative")
}
[System.IO.File]::WriteAllLines($fileListPath, $hashLines, $utf8NoBom)

Compress-Archive -LiteralPath $stageDir -DestinationPath $zipPath -CompressionLevel Optimal

# Extract and verify every manifest entry before deleting any previous package.
$verifyDir = Join-Path $OutputDirectory ("_verify_" + $ReleaseName + '_' + [guid]::NewGuid().ToString('N'))
$verifyDir = Assert-ChildPath -Path $verifyDir -Parent $OutputDirectory
New-Item -ItemType Directory -Path $verifyDir | Out-Null
try {
    Expand-Archive -LiteralPath $zipPath -DestinationPath $verifyDir
    $verifyRoot = Join-Path $verifyDir $ReleaseName
    $verifyList = Join-Path $verifyRoot 'FILELIST_SHA256.tsv'
    if (-not (Test-Path -LiteralPath $verifyList -PathType Leaf)) {
        throw 'ZIP verification failed: FILELIST_SHA256.tsv is missing'
    }
    $rows = Import-Csv -LiteralPath $verifyList -Delimiter "`t"
    foreach ($row in $rows) {
        $candidate = Join-Path $verifyRoot $row.Path.Replace('/', '\')
        $safeCandidate = Assert-ChildPath -Path $candidate -Parent $verifyRoot
        if (-not (Test-Path -LiteralPath $safeCandidate -PathType Leaf)) {
            throw "ZIP verification failed: missing $($row.Path)"
        }
        $item = Get-Item -LiteralPath $safeCandidate
        $actual = (Get-FileHash -LiteralPath $safeCandidate -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($item.Length -ne [int64]$row.Bytes -or $actual -ne $row.SHA256) {
            throw "ZIP verification failed: hash/size mismatch for $($row.Path)"
        }
    }
} finally {
    if (Test-Path -LiteralPath $verifyDir) {
        Remove-Item -LiteralPath $verifyDir -Recurse -Force
    }
}

$zipItem = Get-Item -LiteralPath $zipPath
$zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
[System.IO.File]::WriteAllText($shaPath, "$zipHash  $($zipItem.Name)`r`n", $utf8NoBom)

# The user explicitly requested removal of the known incomplete 2026-09-07
# package. It is removed only after the replacement ZIP has passed extraction,
# size, and SHA-256 verification. No wildcard or computed recursive deletion is
# used for the prior package.
$deletedPrior = New-Object System.Collections.Generic.List[string]
if ($DeletePriorPackage) {
    foreach ($old in @($priorZip, $priorSha)) {
        $oldFull = [System.IO.Path]::GetFullPath($old)
        if ([System.IO.Path]::GetDirectoryName($oldFull) -ne $OutputDirectory) {
            throw "Prior-package path escaped output directory: $oldFull"
        }
        if ($oldFull -eq $zipPath -or $oldFull -eq $shaPath) {
            throw "Refusing to identify the new release as a prior package: $oldFull"
        }
        if (Test-Path -LiteralPath $oldFull -PathType Leaf) {
            Remove-Item -LiteralPath $oldFull -Force
            $deletedPrior.Add($oldFull)
        }
    }
}

# The stage is a generated duplicate. Keep only the validated ZIP and sidecar.
$safeStage = Assert-ChildPath -Path $stageDir -Parent $OutputDirectory
Remove-Item -LiteralPath $safeStage -Recurse -Force

Write-Host 'Verified Micron MT28 complete release created:'
Write-Host "  ZIP:      $zipPath"
Write-Host "  Bytes:    $($zipItem.Length)"
Write-Host "  SHA-256:  $zipHash"
Write-Host "  Entries:  $($rows.Count + 1) (including FILELIST_SHA256.tsv)"
if ($deletedPrior.Count -gt 0) {
    Write-Host '  Deleted prior incomplete files:'
    foreach ($old in $deletedPrior) { Write-Host "    $old" }
}
