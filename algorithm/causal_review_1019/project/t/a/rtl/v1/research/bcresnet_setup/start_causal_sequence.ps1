$ErrorActionPreference = 'Stop'
. E:/bcresnet_runtime/activate_bcresnet.ps1
$launch = 'E:/bcresnet_runtime/runs/gscv2_causal_sequence_seed0'
if (Test-Path -LiteralPath $launch) { throw 'Sequence already exists; inspect status before restarting.' }
$check = Get-Content -Raw (Join-Path $PSScriptRoot 'causal_structure_verification.json') | ConvertFrom-Json
if ($check.result -ne 'PASS') { throw 'Causal structural verification must pass first.' }
New-Item -ItemType Directory -Path $launch | Out-Null
foreach ($name in @('causal_bcresnet.py','train_causal.py','run_causal_sequence.py','causal_structure_verification.json')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $launch $name)
}
$process = Start-Process -FilePath 'E:/bcresnet_runtime/.venv/Scripts/python.exe' `
    -ArgumentList @('-u','-B',(Join-Path $launch 'run_causal_sequence.py')) `
    -WorkingDirectory E:/bcresnet_runtime -WindowStyle Hidden `
    -RedirectStandardOutput (Join-Path $launch 'sequence.stdout.log') `
    -RedirectStandardError (Join-Path $launch 'sequence.stderr.log') -PassThru
@{pid=$process.Id; started=(Get-Date).ToString('o'); launcher=$launch} |
    ConvertTo-Json | Set-Content (Join-Path $launch 'process.json') -Encoding UTF8
Write-Output "Causal sequence started PID=$($process.Id); status=$launch/status.json"
