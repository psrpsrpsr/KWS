# serial_bridge.ps1 - file-driven serial console for the KWS board UART.
# RX: appends everything received to uart_rx.log
# TX: if uart_tx.cmd appears, sends its raw content to the port and deletes it
# Self-healing: if the port closes underneath us (USB glitch), reopen it.
# Stop: create uart_stop.flag
param([string]$PortName = 'COM7', [int]$Baud = 115200)

$dir   = 'E:\vivado_pj\KWS'
$rxlog = Join-Path $dir 'uart_rx.log'
$txcmd = Join-Path $dir 'uart_tx.cmd'
$stopf = Join-Path $dir 'uart_stop.flag'
$errf  = Join-Path $dir 'uart_bridge_err.txt'

$sp = $null

function Open-Port {
    param()
    try {
        $p = New-Object System.IO.Ports.SerialPort $script:PortName, $script:Baud, 'None', 8, 'One'
        $p.ReadTimeout  = 200
        $p.WriteTimeout = 1000
        $p.Open()
        [System.IO.File]::AppendAllText($script:rxlog,
            "`n=== bridge open $($script:PortName) @$($script:Baud) $(Get-Date -Format o) ===`n")
        return $p
    } catch {
        [System.IO.File]::AppendAllText($script:errf, "OPEN FAILED: $($_.Exception.Message)`n")
        return $null
    }
}

while (-not (Test-Path $stopf)) {
    if ($null -eq $sp -or -not $sp.IsOpen) {
        if ($null -ne $sp) { try { $sp.Dispose() } catch {} }
        $sp = Open-Port
        if ($null -eq $sp) { Start-Sleep -Seconds 1; continue }
    }
    try {
        $d = $sp.ReadExisting()
        if ($d) { [System.IO.File]::AppendAllText($rxlog, $d) }
    } catch {
        [System.IO.File]::AppendAllText($errf, "RX FAILED: $($_.Exception.Message)`n")
        try { $sp.Dispose() } catch {}
        $sp = $null
        continue
    }
    if (Test-Path $txcmd) {
        $t = [System.IO.File]::ReadAllText($txcmd)
        Remove-Item $txcmd -Force
        try {
            $sp.Write($t)
            [System.IO.File]::AppendAllText($rxlog, "`n=== TX: $t ===`n")
        } catch {
            [System.IO.File]::AppendAllText($errf, "TX FAILED ($t): $($_.Exception.Message)`n")
            try { $sp.Dispose() } catch {}
            $sp = $null
        }
    }
    Start-Sleep -Milliseconds 100
}
if ($null -ne $sp) { try { $sp.Close() } catch {} }
[System.IO.File]::AppendAllText($rxlog, "`n=== bridge closed ===`n")
