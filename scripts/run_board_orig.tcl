# run_board_orig.tcl — flash the ORIGINAL (pre-timing-fix) bit + run, for A/B compare.
# Same flow as run_board_test.tcl but programs the original kws_vitis_ws bit.
set bit    "E:/vivado_pj/KWS/kws_vitis_ws/kws_hw/hw/kws_bd_wrapper.bit"
set elf    "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set psinit "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/_ide/psinit/ps7_init.tcl"

puts ">>> connecting..."; connect
puts ">>> targets:"; targets
puts ">>> programming PL with ORIGINAL bit ..."
targets -set -filter {name =~ "xc7z*"}
fpga -file $bit
puts ">>> ORIGINAL bitstream programmed"
targets -set -filter {name =~ "*Cortex-A9*#0" || name =~ "ARM*#0"}
rst -processor
after 300
source $psinit; ps7_init; ps7_post_config
puts ">>> ps7_init done"
dow $elf
after 300
puts ">>> running ORIGINAL -- WATCH PuTTY @115200"
con
after 30000
puts ">>> done."
