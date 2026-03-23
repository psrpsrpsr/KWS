# resim_v2.tcl — Rerun simulation on existing project (no IP rebuild)
# Usage: & "E:\vivado\Vivado\2019.2\bin\vivado.bat" -mode batch -source resim_v2.tcl -nojournal -nolog

set proj_dir    "E:/vivado_pj/KWS/KWS_serial_v2_impl"
set proj_name   "KWS_serial_v2g"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"

open_project ${proj_dir}/${proj_name}.xpr

# Update source (Vivado auto-detects file changes)
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

# Copy hex files
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
foreach f {header_v2_test_input.hex header_v2_test_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}

# Delete old sim artifacts to force recompile
catch {file delete -force "${sim_dir}/xsim.dir"}
catch {file delete -force "${sim_dir}/simulate.log"}

set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]

puts ">>> Launching simulation..."
launch_simulation
run 50ms
puts ">>> Simulation complete."
close_sim
close_project
puts ">>> Done."
