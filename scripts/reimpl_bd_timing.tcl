# reimpl_bd_timing.tcl — re-synthesize + implement kws_bd_2021 with the
# conv1x1_serial timing fix, then report routed WNS. (Vivado 2021.1)
# BD references KWS_serial/src by path, so changed conv1x1_serial.v is picked up.
open_project E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.xpr

reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1

open_run impl_1
report_timing_summary -file E:/vivado_pj/KWS/_sim_cls/timing_after_fix.rpt

set wns [get_property STATS.WNS [get_runs impl_1]]
set ths [get_property STATS.WHS [get_runs impl_1]]
set tns [get_property STATS.TNS [get_runs impl_1]]
puts ">>> ============================================"
puts ">>> TIMING_AFTER_FIX  WNS=$wns  WHS=$ths  TNS=$tns"
if {$wns >= 0} {
    puts ">>> RESULT: SETUP TIMING MET (WNS >= 0)"
} else {
    puts ">>> RESULT: SETUP STILL VIOLATED (WNS < 0)"
}
puts ">>> ============================================"
close_project
