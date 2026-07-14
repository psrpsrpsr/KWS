# run_i2s_mic_rx.tcl
# Unit sim for i2s_mic_rx (I2S master mic receiver, WM8731 behavioral model in TB)
# Usage (Vivado 2019.2): vivado -mode batch -source run_i2s_mic_rx.tcl
# Self-checks 5 items; expect "=== RESULT: 5/5 PASS" / "ALL TESTS PASSED".

set kws_root    "E:/vivado_pj/KWS"
set proj_dir    "${kws_root}/i2s_mic_rx_impl"
set proj_name   "i2s_mic_rx_impl"
set src_dir     "${kws_root}/KWS_serial/src"
set tb_dir      "${kws_root}/KWS_serial/tb"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force

add_files -norecurse ${src_dir}/i2s_mic_rx.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_i2s_mic_rx.v

set_property top i2s_mic_rx    [get_filesets sources_1]
set_property top tb_i2s_mic_rx [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

launch_simulation
run -all
close_sim
close_project
puts ">>> i2s_mic_rx sim complete."
