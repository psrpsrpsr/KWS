$ErrorActionPreference = 'Stop'
. E:/bcresnet_runtime/activate_bcresnet.ps1
$runRoot = 'E:/bcresnet_runtime/runs/gscv2_tau1_seed0'
$smoke = Get-Content -Raw E:/bcresnet_runtime/runs/gscv2_original_smoke_seed0/smoke_report.json | ConvertFrom-Json
if ($smoke.result -ne 'PASS') { throw 'V2 smoke check did not pass' }
if (Test-Path -LiteralPath $runRoot) { throw 'Run already exists; inspect before continuing' }
$launchRoot = 'E:/bcresnet_runtime/runs/gscv2_tau1_seed0_launcher'
New-Item -ItemType Directory -Path $launchRoot -ErrorAction Stop | Out-Null
$runner = Join-Path $launchRoot 'train_fp32_v2.py'
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'train_fp32.py') -Destination $runner
$stdout = Join-Path $launchRoot 'training.stdout.log'
$stderr = Join-Path $launchRoot 'training.stderr.log'
$process = Start-Process -FilePath 'E:/bcresnet_runtime/.venv/Scripts/python.exe' `
    -ArgumentList @('-u','-B',$runner,'--dataset-version','2','--mode','train','--run-dir',$runRoot) `
    -WorkingDirectory 'E:/bcresnet_runtime' -WindowStyle Hidden `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru
@{pid=$process.Id; started=(Get-Date).ToString('o'); stdout=$stdout; stderr=$stderr;
  run=$runRoot; runner=$runner} | ConvertTo-Json | Set-Content (Join-Path $launchRoot 'process.json') -Encoding UTF8
Write-Output "V2 original model training PID=$($process.Id)"
