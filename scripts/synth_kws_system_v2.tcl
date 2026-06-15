# synth_kws_system_v2.tcl — Synthesis + Implementation only (skip sim)
# Usage: vivado -mode batch -source synth_kws_system_v2.tcl

set kws_root    "E:/vivado_pj/KWS"
set proj_dir    "${kws_root}/kws_system_v2_impl"
set proj_name   "kws_system_v2_impl"

# Reopen existing project (IPs already generated)
open_project "${proj_dir}/${proj_name}.xpr"

puts ">>> Running synthesis..."
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1

open_run synth_1
report_utilization -hierarchical -file "${proj_dir}/system_v2_hier_util.rpt"
report_utilization -file "${proj_dir}/system_v2_util.rpt"

puts "============================================"
puts "  Synthesis utilization:"
puts "============================================"
report_utilization
close_design

puts ">>> Running implementation..."
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

open_run impl_1
report_utilization -file "${proj_dir}/system_v2_impl_util.rpt"
report_timing_summary -file "${proj_dir}/system_v2_timing.rpt"

puts "============================================"
puts "  Implementation utilization:"
puts "============================================"
report_utilization

puts "============================================"
puts "  Timing summary:"
puts "============================================"
report_timing_summary

close_project
puts ">>> Synthesis + Implementation done."
