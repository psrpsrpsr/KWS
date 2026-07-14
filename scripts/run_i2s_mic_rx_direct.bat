@echo off
rem Direct-xsim fallback for tb_i2s_mic_rx (no project, no IP needed).
rem Vivado 2019.2 xsim (2021.1 xsim has the IPv4/IPv6 loopback bug).
set BIN=E:\vivado\Vivado\2019.2\bin
set WORK=E:\vivado_pj\KWS\i2s_mic_rx_xsim
if exist %WORK% rmdir /s /q %WORK%
mkdir %WORK%
cd /d %WORK%
call %BIN%\xvlog.bat E:\vivado_pj\KWS\KWS_serial\src\i2s_mic_rx.v E:\vivado_pj\KWS\KWS_serial\tb\tb_i2s_mic_rx.v > sim_result.log 2>&1
call %BIN%\xelab.bat tb_i2s_mic_rx -s i2s_mic_rx_snap >> sim_result.log 2>&1
call %BIN%\xsim.bat i2s_mic_rx_snap -runall >> sim_result.log 2>&1
echo DONE> sim_done.flag
