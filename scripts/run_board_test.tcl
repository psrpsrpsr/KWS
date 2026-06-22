# run_board_test.tcl - full on-board flow: program PL + ps7_init(DDR) + dow elf + run
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat run_board_test.tcl
# Serial: open the board COM port in PuTTY at 115200 / 8-N-1
#
# Key point vs run_on_board.tcl: kws_app.elf is linked into DDR (0x100000),
# so ps7_init MUST run before dow, otherwise dow writes to uninitialized DDR
# and the program crashes/hangs.
# Tip: power-cycle the board before a batch run for a clean DMA/PL state.

set bit    "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf    "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set psinit "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/_ide/psinit/ps7_init.tcl"

puts ">>> connecting..."
connect
puts ">>> targets seen:"
targets

# 1) program PL (load bitstream)
puts ">>> programming PL ..."
targets -set -filter {name =~ "xc7z*"}
fpga -file $bit
puts ">>> bitstream programmed (board DONE LED should light)"

# 2) select APU core0, reset, init PS (DDR/clocks) -- REQUIRED
targets -set -filter {name =~ "*Cortex-A9*#0" || name =~ "ARM*#0"}
rst -processor
after 300
puts ">>> running ps7_init (DDR/clock init) ..."
source $psinit
ps7_init
ps7_post_config
puts ">>> ps7_init done -- DDR ready"

# 3) download and run the PS app (runs the embedded 30-sample batch)
puts ">>> downloading ELF ..."
dow $elf
after 300
puts ">>> starting execution -- WATCH PuTTY @115200 for 30-sample output!"
con

# let the app free-run on the board; JTAG can detach, UART still prints to PuTTY
after 30000
puts ">>> (waited 30s) results should be on your PuTTY terminal."
