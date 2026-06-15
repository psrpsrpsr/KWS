@echo off
REM Direct xsim flow — avoids Vivado launch_simulation broken pipe issue
set VIVADO_BIN=E:\vivado\Vivado\2019.2\bin
set SIM_DIR=E:\vivado_pj\KWS\kws_v3_timing_test\kws_v3_timing_test.sim\sim_1\behav\xsim
cd /d %SIM_DIR%

echo === COMPILE ===
call "%VIVADO_BIN%\xvlog.bat" --incr --relax -prj tb_kws_system_v3_vlog.prj -log xvlog.log 2>&1
if errorlevel 1 (echo COMPILE FAILED & exit /b 1)

echo === ELABORATE ===
call "%VIVADO_BIN%\xelab.bat" --incr --relax --debug typical --mt auto -L xil_defaultlib -L dist_mem_gen_v8_0_13 -L blk_mem_gen_v8_4_4 -L mult_gen_v12_0_16 -L xfast_fft_v9_1_2 -L unisims_ver -L unimacro_ver -L secureip --snapshot tb_kws_system_v3_behav xil_defaultlib.tb_kws_system_v3 xil_defaultlib.glbl -log elaborate.log 2>&1
if errorlevel 1 (echo ELABORATE FAILED & exit /b 1)

echo === SIMULATE ===
call "%VIVADO_BIN%\xsim.bat" tb_kws_system_v3_behav -tclbatch sim_run.tcl -log simulate.log 2>&1

echo === DONE ===
