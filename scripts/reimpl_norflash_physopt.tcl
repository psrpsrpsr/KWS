# reimpl_norflash_physopt.tcl
# Re-run ONLY implementation (reuse existing synthesis) with physical
# optimization enabled, to recover the ~1ps congestion miss (WNS -0.001 ->= 0)
# after integrating the norflash read controller. Model RTL is unchanged.
# Usage (Vivado 2021.1): vivado -mode batch -source reimpl_norflash_physopt.tcl
set proj_dir "E:/vivado_pj/KWS/kws_bd_2021_norflash"

open_project ${proj_dir}/kws_bd_2021_norflash.xpr

reset_run impl_1
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true            [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]

puts ">>> Re-running implementation with phys_opt (reusing synthesis)..."
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

open_run impl_1
report_utilization     -file ${proj_dir}/bd_utilization_physopt.rpt
report_timing_summary  -file ${proj_dir}/bd_timing_physopt.rpt

puts ">>> ===== TIMING AFTER PHYS_OPT ====="
set rpt [report_timing_summary -return_string -no_header]
if {[regexp {\n\s+([\-\.0-9]+)\s+([\-\.0-9]+)\s+\d+\s+\d+\s+([\-\.0-9]+)} $rpt -> wns tns whs]} {
    puts ">>> BD Timing (phys_opt): WNS=${wns} ns, WHS=${whs} ns"
}

# Re-export hardware with the timing-clean bitstream
write_hw_platform -fixed -include_bit -force \
    -file ${proj_dir}/hw_export/kws_bd_wrapper.xsa

close_project
puts ">>> reimpl (phys_opt) complete!"
puts ">>> XSA: ${proj_dir}/hw_export/kws_bd_wrapper.xsa"
