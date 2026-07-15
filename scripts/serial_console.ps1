# serial_console.ps1 - interactive serial console for the KWS mic demo.
# Keystrokes go straight to the board (r/p/b/c/g/G/n/h), board output prints
# here. Ctrl+C to exit. Stops the file-driven automation bridge first if one
# is holding the port.
param([string]$PortName = 'COM7', [int]$Baud = 115200)

$stopf = 'E:\vivado_pj\KWS\uart_stop.flag'
New-Item -ItemType File $stopf -Force | Out-Null
Start-Sleep -Milliseconds 1500
Remove-Item $stopf -Force -ErrorAction SilentlyContinue

$sp = New-Object System.IO.Ports.SerialPort $PortName, $Baud, 'None', 8, 'One'
$sp.ReadTimeout = 50
try {
    $sp.Open()
} catch {
    Write-Host "cannot open ${PortName}: $($_.Exception.Message)"
    Write-Host "(close PuTTY / other consoles on the port and retry)"
    exit 1
}
Write-Host "=== KWS serial console $PortName @$Baud ==="
Write-Host "=== keys: r=record+infer  p=record-only  b=boost  c=channel  g/G=gain  n=norm  h=help ==="
Write-Host "=== speak AFTER 'REC (speak now...)' appears; Ctrl+C exits ==="
try {
    while ($true) {
        $d = $sp.ReadExisting()
        if ($d) { Write-Host -NoNewline $d }
        while ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            $sp.Write($k.KeyChar)
        }
        Start-Sleep -Milliseconds 30
    }
} finally {
    $sp.Close()
    Write-Host "`n=== console closed ==="
}
