@echo off
setlocal EnableExtensions
title KWS Live Microphone Demo

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\launch_mic_demo.ps1" %*
set "KWS_EXIT_CODE=%ERRORLEVEL%"

if not "%KWS_EXIT_CODE%"=="0" (
    echo.
    echo KWS demo failed. Read the error above, then press any key to close.
    pause >nul
)

exit /b %KWS_EXIT_CODE%
