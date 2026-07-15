@echo off
REM ============================================================
REM mic_demo.bat - one-click live-mic KWS demo (run after power-on)
REM 1) programs the audio bit + ps7_init + downloads kws_audio_app.elf
REM 2) opens an interactive serial console (COM7 @115200)
REM In the console: press r -> speak a keyword when "REC" appears.
REM Other keys: p=record-only  b=mic boost  c=channel  g/G=gain  n=norm  h=help
REM (deploy output scrolls first; press h in the console to reprint the menu)
REM ============================================================
cd /d E:\vivado_pj\KWS
call E:\vivado2021.1\Vitis\2021.1\bin\xsct.bat E:\vivado_pj\KWS\KWS_serial\scripts\run_board_audio.tcl
echo.
echo ==== deploy done, opening serial console (Ctrl+C to exit) ====
powershell -NoProfile -ExecutionPolicy Bypass -File E:\vivado_pj\KWS\KWS_serial\scripts\serial_console.ps1
