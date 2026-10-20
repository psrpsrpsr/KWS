$ErrorActionPreference='Stop'
. E:/bcresnet_runtime/activate_bcresnet.ps1
$launch='E:/bcresnet_runtime/runs/gscv2_causal_full_multiseed'
if(Test-Path -LiteralPath $launch){throw 'Multiseed launcher exists; inspect before relaunch.'}
foreach($seed in @(1,2)){
    if(Test-Path -LiteralPath "E:/bcresnet_runtime/runs/gscv2_causal_full_seed$seed"){throw 'Seed run exists; refusing overwrite.'}
}
New-Item -ItemType Directory -Path $launch | Out-Null
foreach($name in @('train_causal.py','causal_bcresnet.py','performance_preprocess.py','full_multiseed_worker.py','run_full_multiseed.py','causal_performance_report.json')){
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $launch $name)
}
$hashes=@{}
Get-ChildItem -LiteralPath $launch -File | ForEach-Object {$hashes[$_.Name]=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash}
$hashes | ConvertTo-Json | Set-Content -Encoding UTF8 (Join-Path $launch 'source_sha256.json')
$process=Start-Process -FilePath E:/bcresnet_runtime/.venv/Scripts/python.exe -ArgumentList @('-u','-B',(Join-Path $launch 'run_full_multiseed.py')) -WorkingDirectory E:/bcresnet_runtime -WindowStyle Hidden -RedirectStandardOutput (Join-Path $launch 'sequence.stdout.log') -RedirectStandardError (Join-Path $launch 'sequence.stderr.log') -PassThru
@{pid=$process.Id;started=(Get-Date).ToString('o');launcher=$launch} | ConvertTo-Json | Set-Content -Encoding UTF8 (Join-Path $launch 'process.json')
Write-Output "Full causal multiseed started PID=$($process.Id)"
