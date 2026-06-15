open_project "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.xpr"

set proj_dir "E:/vivado_pj/KWS/kws_v3_timing_test"
set xdc_file "${proj_dir}/timing_50M.xdc"
set fp [open $xdc_file w]
puts $fp "create_clock -period 20.000 -name sys_clk \[get_ports aclk\]"
close $fp

foreach f [get_files -of_objects [get_filesets constrs_1] -quiet] { remove_files $f }
add_files -fileset constrs_1 -norecurse $xdc_file

reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1

reset_run impl_1
launch_runs impl_1 -jobs 4
wait_on_run impl_1

open_run impl_1
report_timing_summary -file "${proj_dir}/v3_timing_50M.rpt"
report_utilization -file "${proj_dir}/v3_util_50M.rpt"

set rpt [report_timing_summary -return_string -no_header]
if {[regexp {\n\s+([\-\.0-9]+)\s+([\-\.0-9]+)\s+\d+\s+\d+\s+([\-\.0-9]+)} $rpt -> wns tns whs]} {
    puts ">>> 50 MHz: WNS=${wns} ns, WHS=${whs} ns"
} else {
    puts ">>> 50 MHz: Check v3_timing_50M.rpt"
}
close_project
