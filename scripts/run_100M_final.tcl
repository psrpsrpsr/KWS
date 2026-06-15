# run_100M_final.tcl — Retest 100MHz with improved constraints
open_project "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.xpr"

set proj_dir "E:/vivado_pj/KWS/kws_v3_timing_test"
set xdc_src  "E:/vivado_pj/KWS/KWS_serial/constraints/kws_system_v3_timing.xdc"

# Replace constraint file
foreach f [get_files -of_objects [get_filesets constrs_1] -quiet] { remove_files $f }
add_files -fileset constrs_1 -norecurse $xdc_src

# Synth + Impl
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1

reset_run impl_1
launch_runs impl_1 -jobs 4
wait_on_run impl_1

# Reports
open_run impl_1
report_utilization -file "${proj_dir}/v3_util_100M_final.rpt"
report_timing_summary -file "${proj_dir}/v3_timing_100M_final.rpt"

# Print summary
set rpt [report_timing_summary -return_string -no_header]
if {[regexp {\n\s+([\-\.0-9]+)\s+([\-\.0-9]+)\s+\d+\s+\d+\s+([\-\.0-9]+)} $rpt -> wns tns whs]} {
    puts ">>> 100 MHz (final): WNS=${wns} ns, WHS=${whs} ns"
} else {
    puts ">>> Check v3_timing_100M_final.rpt"
}

# Show top 3 violated paths
report_timing -max_paths 3 -file "${proj_dir}/v3_top3_paths_100M.rpt"

close_project
