# run_kws_multi.tcl � Multi-sample KWS simulation (reuse existing project)
set proj_dir    "E:/vivado_pj/KWS/kws_top_impl"
set proj_name   "kws_top_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"

open_project ${proj_dir}/${proj_name}.xpr

# Swap testbench
remove_files [get_files -quiet "*tb_kws_top*"]
remove_files [get_files -quiet "*tb_kws_multi*"]
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_kws_multi.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_kws_multi.v]
set_property top tb_kws_multi [get_filesets sim_1]
update_compile_order -fileset sim_1

# Copy hex files
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {kws_multi_input.hex kws_multi_expected.hex kws_multi_labels.hex kws_multi_argmax.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}

puts ">>> Launching multi-sample simulation (10 frames)..."
launch_simulation
run 300s
puts ">>> Simulation complete."
close_sim
close_project
