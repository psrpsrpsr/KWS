# run_board_elf_only.tcl - re-download ELF only (bitstream UNCHANGED) + run
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat run_board_elf_only.tcl
# Serial: open the board COM port in PuTTY at 115200 / 8-N-1
#
# Use this when the PL bitstream is already loaded and unchanged (e.g. only
# kws_main.c changed). It skips "fpga -file" so you can re-run repeatedly
# WITHOUT power-cycling -- this is how we test the cold-start warm-up fix:
# if sample [0] passes and results are stable across back-to-back re-runs
# (no power-cycle), the dirty-state fix works.
#
# kws_app.elf is linked into DDR (0x100000), so ps7_init MUST run before dow.

set elf    "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set psinit "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/_ide/psinit/ps7_init.tcl"

puts ">>> connecting..."
connect

# select APU core0, reset, init PS (DDR/clocks) -- REQUIRED, bit NOT reprogrammed
puts ">>> selecting APU core0 ..."
targets -set -filter {name =~ "*Cortex-A9*#0" || name =~ "ARM*#0"}
rst -processor
after 300
puts ">>> running ps7_init (DDR/clock init) ..."
source $psinit
ps7_init
ps7_post_config
puts ">>> ps7_init done -- DDR ready"

# download and run the PS app (runs the embedded 30-sample batch)
puts ">>> downloading ELF (bitstream unchanged) ..."
dow $elf
after 300
puts ">>> starting execution -- WATCH PuTTY @115200 for warm-up + 30-sample output!"
con

after 30000
puts ">>> (waited 30s) results should be on your PuTTY terminal."
