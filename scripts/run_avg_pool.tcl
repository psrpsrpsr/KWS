# run_avg_pool.tcl — Create project, simulate avg_pool_freq (no IP cores needed)
set proj_dir    "E:/vivado_pj/KWS/avg_pool_impl"
set proj_name   "avg_pool_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force

# No IP cores needed for avg_pool_freq

add_files -norecurse ${src_dir}/avg_pool_freq.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_avg_pool_freq.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_avg_pool_freq.v]
set_property top avg_pool_freq [get_filesets sources_1]
set_property top tb_avg_pool_freq [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]
puts ">>> Sources added."

set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {avg_pool_test_input.hex avg_pool_test_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}
puts ">>> Hex files copied."

puts ">>> Launching simulation..."
launch_simulation
run 10ms
puts ">>> Simulation complete."
close_sim

puts ">>> Running synthesis..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1
open_run synth_1
report_utilization
close_project
puts ">>> All done."
