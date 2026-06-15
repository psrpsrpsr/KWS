# synth_v2_fix.tcl — Properly synthesize with all IP OOC runs first
set proj_dir "E:/vivado_pj/KWS/kws_system_v2_impl"
set proj_name "kws_system_v2_impl"

open_project "${proj_dir}/${proj_name}.xpr"

# Step 1: Generate all IP synthesis runs
puts ">>> Synthesizing all IPs (OOC)..."
foreach ip [get_ips] {
    set ip_run [get_runs "${ip}_synth_1" -quiet]
    if {$ip_run ne ""} {
        reset_run $ip_run
    }
}

# Launch all IP OOC synth runs in parallel
set ip_runs {}
foreach ip [get_ips] {
    set ip_run [get_runs "${ip}_synth_1" -quiet]
    if {$ip_run ne ""} {
        lappend ip_runs $ip_run
    }
}

if {[llength $ip_runs] > 0} {
    launch_runs $ip_runs -jobs 4
    foreach r $ip_runs {
        wait_on_run $r
    }
}
puts ">>> All IP OOC synthesis done."

# Step 2: Top-level synthesis
puts ">>> Running top-level synthesis..."
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1

open_run synth_1
report_utilization -hierarchical -file "${proj_dir}/system_v2_hier_util.rpt"
report_utilization -file "${proj_dir}/system_v2_util.rpt"

puts "============================================"
puts "  Synthesis utilization (V2 optimized):"
puts "============================================"
report_utilization
close_design

# Step 3: Implementation
puts ">>> Running implementation..."
launch_runs impl_1 -jobs 4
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
puts ">>> All done."
