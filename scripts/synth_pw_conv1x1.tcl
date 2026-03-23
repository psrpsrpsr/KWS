# synth_pw_conv1x1.tcl — Synthesize pw_conv1x1_wrapper to get resource usage
set proj_dir    "E:/vivado_pj/KWS/pw_conv1x1_impl"
set proj_name   "pw_conv1x1_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"

open_project ${proj_dir}/${proj_name}.xpr

# Add wrapper
add_files -norecurse ${src_dir}/pw_conv1x1_wrapper.v
set_property top pw_conv1x1_wrapper [get_filesets sources_1]
update_compile_order -fileset sources_1

# Reset synth if needed
reset_run synth_1

# Synthesize
puts ">>> Running synthesis with pw_conv1x1_wrapper top..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1
open_run synth_1
report_utilization
close_project
puts ">>> Synthesis done."
