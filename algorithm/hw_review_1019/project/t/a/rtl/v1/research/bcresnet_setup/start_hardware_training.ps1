$ErrorActionPreference='Stop'
. E:/bcresnet_runtime/activate_bcresnet.ps1
$launch='E:/bcresnet_runtime/runs/gscv2_hardware_sequence_seed0'
if(Test-Path -LiteralPath $launch){throw 'Hardware candidate sequence already exists; inspect before relaunch.'}
$check=Get-Content -Raw (Join-Path $PSScriptRoot 'hardware_candidate_verification.json') | ConvertFrom-Json
if($check.result -ne 'PASS'){throw 'Training model verification must pass first'}
New-Item -ItemType Directory -Path $launch | Out-Null
foreach($name in @('train_hardware_candidates.py','hardware_candidate_model.py','performance_preprocess.py',
                  'train_slim_channels.py','train_w1_channel_candidate.py','causal_bcresnet.py',
                  'run_hardware_training.py','hardware_candidate_verification.json')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $launch $name)
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'hardware_screening/candidate_costs.json') -Destination (Join-Path $launch 'screening_costs.json')
$hashes=@{}
Get-ChildItem -LiteralPath $launch -File | ForEach-Object { $hashes[$_.Name]=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }
$hashes | ConvertTo-Json | Set-Content (Join-Path $launch 'source_sha256.json') -Encoding UTF8
$process=Start-Process -FilePath E:/bcresnet_runtime/.venv/Scripts/python.exe `
    -ArgumentList @('-u','-B',(Join-Path $launch 'run_hardware_training.py')) `
    -WorkingDirectory E:/bcresnet_runtime -WindowStyle Hidden `
    -RedirectStandardOutput (Join-Path $launch 'sequence.stdout.log') `
    -RedirectStandardError (Join-Path $launch 'sequence.stderr.log') -PassThru
@{pid=$process.Id;started=(Get-Date).ToString('o');launcher=$launch} | ConvertTo-Json |
    Set-Content (Join-Path $launch 'process.json') -Encoding UTF8
Write-Output "Hardware candidate sequence started PID=$($process.Id)"
