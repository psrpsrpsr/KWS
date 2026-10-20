$ErrorActionPreference = 'Stop'
. E:/bcresnet_runtime/activate_bcresnet.ps1
$launch = 'E:/bcresnet_runtime/runs/gscv2_causal_sequence_seed0/performance_v1'
if (Test-Path -LiteralPath $launch) { throw 'Performance launcher exists; inspect before relaunch.' }
$report = Get-Content -Raw (Join-Path $PSScriptRoot 'causal_performance_report.json') | ConvertFrom-Json
if ($report.result -ne 'PASS') { throw 'Performance equivalence verification did not pass' }
New-Item -ItemType Directory -Path $launch | Out-Null
foreach ($name in @('performance_preprocess.py','causal_optimized_worker.py','resume_causal_optimized.py','causal_performance_report.json')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $launch $name)
}
$process = Start-Process -FilePath 'E:/bcresnet_runtime/.venv/Scripts/python.exe' `
    -ArgumentList @('-u','-B',(Join-Path $launch 'resume_causal_optimized.py')) `
    -WorkingDirectory E:/bcresnet_runtime -WindowStyle Hidden `
    -RedirectStandardOutput (Join-Path $launch 'sequence.stdout.log') `
    -RedirectStandardError (Join-Path $launch 'sequence.stderr.log') -PassThru
@{pid=$process.Id; started=(Get-Date).ToString('o'); launcher=$launch} |
    ConvertTo-Json | Set-Content (Join-Path $launch 'process.json') -Encoding UTF8
Write-Output "Optimized continuation PID=$($process.Id)"
