[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$PortName,

    [Parameter(Position = 1)]
    [string]$XsctPath,

    [switch]$ConsoleOnly,
    [switch]$CheckOnly
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$packageDir = Split-Path -Parent $scriptDir
$deployScript = Join-Path $scriptDir 'deploy_audio.tcl'
$manifestPath = Join-Path $packageDir 'manifest.sha256'
$script:serialPort = $null

function Write-Banner {
    Write-Host ''
    Write-Host '============================================================'
    Write-Host ' AC7020 BCResNet-1 Live Microphone Keyword Spotting Demo'
    Write-Host '============================================================'
}

function Assert-PackageIntegrity {
    $required = @(
        $deployScript,
        (Join-Path $packageDir 'payload\kws_top_wrapper.bit'),
        (Join-Path $packageDir 'payload\kws_audio_app.elf'),
        (Join-Path $packageDir 'payload\ps7_init.tcl')
    )

    foreach ($path in $required) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Package file is missing: $path"
        }
    }

    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "Package manifest is missing: $manifestPath"
    }

    Write-Host '[1/4] Verifying package checksums...'
    $failures = New-Object System.Collections.Generic.List[string]
    foreach ($line in Get-Content -LiteralPath $manifestPath) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) {
            continue
        }
        if ($line -notmatch '^([0-9A-Fa-f]{64})\s+\*?(.+)$') {
            $failures.Add("Malformed manifest line: $line")
            continue
        }

        $expected = $matches[1].ToUpperInvariant()
        $relative = $matches[2].Replace('/', '\')
        $path = Join-Path $packageDir $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            $failures.Add("Missing: $relative")
            continue
        }

        $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($actual -ne $expected) {
            $failures.Add("Checksum mismatch: $relative")
        }
    }

    if ($failures.Count -gt 0) {
        throw ("Package integrity check failed:`n  " + ($failures -join "`n  "))
    }
    Write-Host '      Package integrity: OK'
}

function Resolve-XsctCandidate {
    param([string]$Candidate)

    if ([string]::IsNullOrWhiteSpace($Candidate)) {
        return $null
    }

    $expanded = [Environment]::ExpandEnvironmentVariables($Candidate.Trim('"'))
    if (Test-Path -LiteralPath $expanded -PathType Container) {
        $expanded = Join-Path $expanded 'bin\xsct.bat'
    }
    if (Test-Path -LiteralPath $expanded -PathType Leaf) {
        return (Resolve-Path -LiteralPath $expanded).ProviderPath
    }
    return $null
}

function Find-Xsct {
    param([string]$RequestedPath)

    if (-not [string]::IsNullOrWhiteSpace($RequestedPath)) {
        $resolved = Resolve-XsctCandidate $RequestedPath
        if ($null -eq $resolved) {
            throw "The requested XSCT path does not exist: $RequestedPath"
        }
        return $resolved
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($env:KWS_XSCT)) {
        $candidates.Add($env:KWS_XSCT)
    }
    if (-not [string]::IsNullOrWhiteSpace($env:XILINX_VITIS)) {
        $candidates.Add((Join-Path $env:XILINX_VITIS 'bin\xsct.bat'))
    }
    if (-not [string]::IsNullOrWhiteSpace($env:XILINX_SDK)) {
        $candidates.Add((Join-Path $env:XILINX_SDK 'bin\xsct.bat'))
    }

    foreach ($commandName in @('xsct.bat', 'xsct')) {
        $command = Get-Command $commandName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $command) {
            $candidates.Add($command.Source)
        }
    }

    $driveRoots = @(
        Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_.Root) } |
            Select-Object -ExpandProperty Root
    )
    foreach ($root in $driveRoots) {
        $candidates.Add((Join-Path $root 'Xilinx\Vitis\2021.1\bin\xsct.bat'))
        $candidates.Add((Join-Path $root 'vivado2021.1\Vitis\2021.1\bin\xsct.bat'))
        $candidates.Add((Join-Path $root 'Xilinx\SDK\2019.2\bin\xsct.bat'))

        foreach ($productRoot in @(
            (Join-Path $root 'Xilinx\Vitis'),
            (Join-Path $root 'Xilinx\SDK')
        )) {
            if (Test-Path -LiteralPath $productRoot -PathType Container) {
                $versionDirs = @(
                    Get-ChildItem -LiteralPath $productRoot -Directory -ErrorAction SilentlyContinue |
                        Sort-Object Name -Descending
                )
                foreach ($versionDir in $versionDirs) {
                    $candidates.Add((Join-Path $versionDir.FullName 'bin\xsct.bat'))
                }
            }
        }
    }

    foreach ($candidate in $candidates) {
        $resolved = Resolve-XsctCandidate $candidate
        if ($null -ne $resolved) {
            return $resolved
        }
    }

    throw @'
XSCT was not found. Install Xilinx Vitis 2021.1 with the cable drivers,
or run:
  mic_demo.bat COM7 "D:\Xilinx\Vitis\2021.1\bin\xsct.bat"
You may also set the KWS_XSCT environment variable.
'@
}

function Get-SerialCandidates {
    $friendlyByPort = @{}
    $pnpByPort = @{}
    $deviceByPort = @{}
    try {
        foreach ($device in Get-CimInstance Win32_PnPEntity -ErrorAction Stop) {
            if ($null -ne $device.Name -and $device.Name -match '\((COM\d+)\)') {
                $key = $matches[1].ToUpperInvariant()
                $friendlyByPort[$key] = [string]$device.Name
                $pnpByPort[$key] = [string]$device.PNPDeviceID
            }
        }
    } catch {
        # Port enumeration still works without friendly PnP names.
    }
    try {
        foreach ($device in Get-CimInstance Win32_SerialPort -ErrorAction Stop) {
            if ($null -ne $device.DeviceID -and $device.DeviceID -match '^COM\d+$') {
                $key = ([string]$device.DeviceID).ToUpperInvariant()
                if (-not $friendlyByPort.ContainsKey($key)) {
                    $friendlyByPort[$key] = [string]$device.Name
                }
                if (-not $pnpByPort.ContainsKey($key)) {
                    $pnpByPort[$key] = [string]$device.PNPDeviceID
                }
            }
        }
    } catch {
        # Some USB-UART drivers do not populate Win32_SerialPort.
    }
    try {
        $serialMap = Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DEVICEMAP\SERIALCOMM' -ErrorAction Stop
        foreach ($property in $serialMap.PSObject.Properties) {
            if ($property.Name -notmatch '^PS' -and
                $null -ne $property.Value -and
                ([string]$property.Value) -match '^COM\d+$') {
                $deviceByPort[([string]$property.Value).ToUpperInvariant()] = [string]$property.Name
            }
        }
    } catch {
        # Registry metadata is optional; GetPortNames remains authoritative.
    }

    $result = foreach ($port in [System.IO.Ports.SerialPort]::GetPortNames()) {
        $upperPort = $port.ToUpperInvariant()
        $friendly = if ($friendlyByPort.ContainsKey($upperPort)) {
            $friendlyByPort[$upperPort]
        } else {
            $upperPort
        }
        $pnpId = if ($pnpByPort.ContainsKey($upperPort)) {
            $pnpByPort[$upperPort]
        } else {
            ''
        }
        $deviceName = if ($deviceByPort.ContainsKey($upperPort)) {
            $deviceByPort[$upperPort]
        } else {
            ''
        }

        $score = 0
        if ($pnpId -match '^USB' -or $deviceName -match '(?i)USB|VCP|Silab|FTDI') {
            $score += 30
        }
        if ($friendly -match '(?i)USB|UART|Serial|CP210|CH340|FTDI|Prolific|Silicon Labs') {
            $score += 50
        }
        if ($friendly -match '(?i)Bluetooth|BTHENUM' -or
            $pnpId -match '(?i)Bluetooth|BTHENUM' -or
            $deviceName -match '(?i)BthModem|Bluetooth') {
            $score -= 100
        }
        $number = if ($upperPort -match '^COM(\d+)$') {
            [int]$matches[1]
        } else {
            9999
        }

        [pscustomobject]@{
            Port = $upperPort
            FriendlyName = $friendly
            Score = $score
            Number = $number
        }
    }

    return @($result | Sort-Object @{ Expression = 'Score'; Descending = $true }, Number)
}

function Resolve-SerialPort {
    param([string]$RequestedPort)

    if ([string]::IsNullOrWhiteSpace($RequestedPort) -and
        -not [string]::IsNullOrWhiteSpace($env:KWS_COM_PORT)) {
        $RequestedPort = $env:KWS_COM_PORT
    }

    if (-not [string]::IsNullOrWhiteSpace($RequestedPort)) {
        $normalized = $RequestedPort.Trim().ToUpperInvariant()
        if ($normalized -match '^\d+$') {
            $normalized = "COM$normalized"
        }
        if ($normalized -notmatch '^COM\d+$') {
            throw "Invalid serial port '$RequestedPort'. Use a name such as COM7."
        }
        return $normalized
    }

    $candidates = @(Get-SerialCandidates)
    if ($candidates.Count -eq 0) {
        throw 'No serial port was found. Connect the AC7020 USB-UART cable and install its driver.'
    }

    if ($candidates.Count -gt 1) {
        Write-Host '      Serial-port candidates (override with: mic_demo.bat COM7):'
        foreach ($candidate in $candidates) {
            Write-Host ("        {0,-7} {1}" -f $candidate.Port, $candidate.FriendlyName)
        }
    }
    return $candidates[0].Port
}

function Open-SerialPort {
    param([string]$ResolvedPort)

    $port = New-Object System.IO.Ports.SerialPort
    $port.PortName = $ResolvedPort
    $port.BaudRate = 115200
    $port.Parity = [System.IO.Ports.Parity]::None
    $port.DataBits = 8
    $port.StopBits = [System.IO.Ports.StopBits]::One
    $port.Handshake = [System.IO.Ports.Handshake]::None
    $port.ReadTimeout = 50
    $port.WriteTimeout = 1000
    $port.DtrEnable = $false
    $port.RtsEnable = $false
    try {
        $port.Open()
    } catch {
        $port.Dispose()
        throw "Cannot open ${ResolvedPort}: $($_.Exception.Message). Close PuTTY or any other serial console and retry."
    }
    return $port
}

function Pump-SerialOutput {
    param([System.IO.Ports.SerialPort]$Port)

    if ($null -eq $Port -or -not $Port.IsOpen) {
        return
    }
    $data = $Port.ReadExisting()
    if (-not [string]::IsNullOrEmpty($data)) {
        [Console]::Write($data)
    }
}

function Invoke-Xsct {
    param(
        [string]$ResolvedXsct,
        [string[]]$ExtraArguments,
        [System.IO.Ports.SerialPort]$Port
    )

    $arguments = @($deployScript) + @($ExtraArguments)
    $quotedArguments = @(
        foreach ($argument in $arguments) {
            '"' + $argument.Replace('"', '""') + '"'
        }
    )
    $commandLine = '""' + $ResolvedXsct.Replace('"', '""') + '" ' +
        ($quotedArguments -join ' ') + '"'

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $env:ComSpec
    $startInfo.Arguments = '/d /s /c ' + $commandLine
    $startInfo.WorkingDirectory = $packageDir
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    if (-not $process.Start()) {
        throw 'Failed to start XSCT.'
    }

    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    while (-not $process.WaitForExit(30)) {
        Pump-SerialOutput $Port
    }
    $process.WaitForExit()
    Pump-SerialOutput $Port

    $stdout = $stdoutTask.Result
    $stderr = $stderrTask.Result
    if (-not [string]::IsNullOrWhiteSpace($stdout)) {
        Write-Host $stdout.TrimEnd()
    }
    if (-not [string]::IsNullOrWhiteSpace($stderr)) {
        Write-Host $stderr.TrimEnd() -ForegroundColor Yellow
    }
    $exitCode = $process.ExitCode
    $process.Dispose()
    return $exitCode
}

function Start-InteractiveConsole {
    param([System.IO.Ports.SerialPort]$Port)

    Write-Host ''
    Write-Host '=== KWS serial console is ready ===' -ForegroundColor Green
    Write-Host 'Press r, then speak a keyword only after REC appears.'
    Write-Host 'Board keys: r=infer p=record b=boost c=channel g/G=gain n=norm h=help'
    Write-Host 'Local key: Esc closes this console. Ctrl+C also exits.'
    Write-Host ''

    while ($true) {
        Pump-SerialOutput $Port
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq [ConsoleKey]::Escape) {
                return
            }
            if ([int]$key.KeyChar -ne 0) {
                $Port.Write([string]$key.KeyChar)
            }
        }
        Start-Sleep -Milliseconds 20
    }
}

Write-Banner
try {
    Assert-PackageIntegrity

    $resolvedXsct = $null
    if (-not $ConsoleOnly) {
        Write-Host '[2/4] Locating Xilinx XSCT...'
        $resolvedXsct = Find-Xsct $XsctPath
        Write-Host "      XSCT: $resolvedXsct"
    } else {
        Write-Host '[2/4] Deployment skipped (console-only mode).'
    }

    if ($CheckOnly) {
        if (-not $ConsoleOnly) {
            Write-Host '[3/4] Checking the portable Tcl deployment script...'
            $checkResult = Invoke-Xsct $resolvedXsct @('--check') $null
            if ($checkResult -ne 0) {
                throw "XSCT portable-script check failed with exit code $checkResult."
            }
        }
        $ports = @(Get-SerialCandidates)
        if ($ports.Count -eq 0) {
            Write-Host '[4/4] Package check passed. No serial port is currently connected.'
        } else {
            Write-Host ("[4/4] Package check passed. Detected ports: {0}" -f (($ports | ForEach-Object Port) -join ', '))
        }
        exit 0
    }

    Write-Host '[3/4] Opening the AC7020 serial port...'
    $resolvedPort = Resolve-SerialPort $PortName
    $script:serialPort = Open-SerialPort $resolvedPort
    Write-Host "      Serial: $resolvedPort @ 115200 baud"

    if (-not $ConsoleOnly) {
        Write-Host '[4/4] Programming the FPGA and starting the KWS application...'
        $deployResult = Invoke-Xsct $resolvedXsct @() $script:serialPort
        if ($deployResult -ne 0) {
            throw "XSCT deployment failed with exit code $deployResult."
        }
    } else {
        Write-Host '[4/4] Attached to the running KWS application.'
    }

    Start-InteractiveConsole $script:serialPort
} catch {
    Write-Host ''
    Write-Host ("[ERROR] " + $_.Exception.Message) -ForegroundColor Red
    exit 1
} finally {
    if ($null -ne $script:serialPort) {
        if ($script:serialPort.IsOpen) {
            $script:serialPort.Close()
        }
        $script:serialPort.Dispose()
    }
}
