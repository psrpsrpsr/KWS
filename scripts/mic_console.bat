@echo off
REM mic_console.bat - serial console only (board already deployed & running).
REM Keys: r=record+infer  p=record-only  b=boost  c=channel  g/G=gain  n=norm  h=help
powershell -NoProfile -ExecutionPolicy Bypass -File E:\vivado_pj\KWS\KWS_serial\scripts\serial_console.ps1
