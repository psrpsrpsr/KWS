[CmdletBinding()]
param(
    [string]$OutputDirectory,
    [string]$ReleaseName = ("KWS_mic_demo_AC7020_{0}" -f (Get-Date -Format 'yyyyMMdd')),
    [switch]$Overwrite
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$repoDir = Split-Path -Parent $PSScriptRoot
$workspaceDir = Split-Path -Parent $repoDir
$templateDir = Join-Path $PSScriptRoot 'mic_demo_portable'

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path $workspaceDir 'output'
}
$OutputDirectory = [System.IO.Path]::GetFullPath($OutputDirectory)

$bitSource = Join-Path $workspaceDir 'kws_bd_2021\kws_bd_2021.runs\impl_1\kws_top_wrapper.bit'
$elfSource = Join-Path $workspaceDir 'kws_vitis_ws_audio\kws_audio_app\Debug\kws_audio_app.elf'
$psinitSource = Join-Path $workspaceDir 'kws_vitis_ws_audio\kws_audio_app\_ide\psinit\ps7_init.tcl'

$sources = @(
    [pscustomobject]@{ Label = 'BIT'; Path = $bitSource; Target = 'kws_top_wrapper.bit' },
    [pscustomobject]@{ Label = 'ELF'; Path = $elfSource; Target = 'kws_audio_app.elf' },
    [pscustomobject]@{ Label = 'PS_INIT'; Path = $psinitSource; Target = 'ps7_init.tcl' }
)
foreach ($source in $sources) {
    if (-not (Test-Path -LiteralPath $source.Path -PathType Leaf)) {
        throw "$($source.Label) source artifact is missing: $($source.Path)"
    }
}
if (-not (Test-Path -LiteralPath $templateDir -PathType Container)) {
    throw "Portable-demo template directory is missing: $templateDir"
}

New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$stageDir = Join-Path $OutputDirectory $ReleaseName
$zipPath = Join-Path $OutputDirectory ($ReleaseName + '.zip')

foreach ($target in @($stageDir, $zipPath)) {
    if (Test-Path -LiteralPath $target) {
        if (-not $Overwrite) {
            throw "Output already exists: $target (use -Overwrite to replace it)"
        }
        Remove-Item -LiteralPath $target -Recurse -Force
    }
}

New-Item -ItemType Directory -Path $stageDir | Out-Null
Copy-Item -Path (Join-Path $templateDir '*') -Destination $stageDir -Recurse -Force
$payloadDir = Join-Path $stageDir 'payload'
New-Item -ItemType Directory -Path $payloadDir | Out-Null
foreach ($source in $sources) {
    Copy-Item -LiteralPath $source.Path -Destination (Join-Path $payloadDir $source.Target)
}

$commit = 'unavailable'
$branch = 'unavailable'
$dirty = 'unavailable'
try {
    $commit = (& git -C $repoDir rev-parse HEAD).Trim()
    $branch = (& git -C $repoDir branch --show-current).Trim()
    $dirtyLines = @(& git -C $repoDir status --porcelain)
    $dirty = if ($dirtyLines.Count -eq 0) { 'no' } else { 'yes' }
} catch {
    # Packaging remains possible on a copied source tree without git.
}

$infoLines = New-Object System.Collections.Generic.List[string]
$infoLines.Add('AC7020 BCResNet-1 live-microphone KWS portable deployment package')
$infoLines.Add("Release name: $ReleaseName")
$infoLines.Add("Packaged at: $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz'))")
$infoLines.Add("Source branch: $branch")
$infoLines.Add("Source commit: $commit")
$infoLines.Add("Source worktree dirty during packaging: $dirty")
$infoLines.Add('Required host tool: Xilinx XSCT (Vitis 2021.1 recommended)')
$infoLines.Add('')
$infoLines.Add('Payload source artifacts:')
foreach ($source in $sources) {
    $item = Get-Item -LiteralPath $source.Path
    $hash = (Get-FileHash -LiteralPath $source.Path -Algorithm SHA256).Hash
    $infoLines.Add("  $($source.Label): $($source.Path)")
    $infoLines.Add("    size=$($item.Length) bytes")
    $infoLines.Add("    modified=$($item.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss zzz'))")
    $infoLines.Add("    sha256=$hash")
}
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllLines(
    (Join-Path $stageDir 'package_info.txt'),
    $infoLines,
    $utf8NoBom
)

$manifestLines = New-Object System.Collections.Generic.List[string]
$manifestFiles = @(
    Get-ChildItem -LiteralPath $stageDir -Recurse -File |
        Where-Object { $_.Name -ne 'manifest.sha256' } |
        Sort-Object FullName
)
foreach ($file in $manifestFiles) {
    $relative = $file.FullName.Substring($stageDir.Length + 1).Replace('\', '/')
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    $manifestLines.Add("$hash *$relative")
}
[System.IO.File]::WriteAllLines(
    (Join-Path $stageDir 'manifest.sha256'),
    $manifestLines,
    $utf8NoBom
)

Compress-Archive -LiteralPath $stageDir -DestinationPath $zipPath -CompressionLevel Optimal
$zip = Get-Item -LiteralPath $zipPath
$zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash

Write-Host 'Portable KWS microphone demo package created:'
Write-Host "  Directory: $stageDir"
Write-Host "  ZIP:       $zipPath"
Write-Host "  ZIP size:  $($zip.Length) bytes"
Write-Host "  SHA256:    $zipHash"
