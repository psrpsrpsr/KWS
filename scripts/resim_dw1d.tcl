# resim_dw1d.tcl — Rerun simulation on existing project
set proj_dir    "E:/vivado_pj/KWS/dw1d_impl"
set proj_name   "dw1d_impl"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"

open_project ${proj_dir}/${proj_name}.xpr
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
foreach f {dw1d_test_input.hex dw1d_test_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}

catch {file delete -force "${sim_dir}/xsim.dir"}
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]

launch_simulation
run 10ms
close_sim
close_project
puts ">>> Done."
