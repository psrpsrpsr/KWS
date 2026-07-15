# run_board_audio.tcl - on-board flow for the live-mic demo:
# program PL (audio-enabled bit) + ps7_init(DDR) + dow kws_audio_app.elf + run
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat run_board_audio.tcl
# Serial: board COM port at 115200/8-N-1 (interactive UART menu: r/p/b/c/g/G/n)
#
# Same discipline as run_board_test.tcl: the elf is linked into DDR, so
# ps7_init MUST run before dow.

set bit    "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf    "E:/vivado_pj/KWS/kws_vitis_ws_audio/kws_audio_app/Debug/kws_audio_app.elf"
set psinit "E:/vivado_pj/KWS/kws_vitis_ws_audio/kws_audio_app/_ide/psinit/ps7_init.tcl"

puts ">>> connecting..."
connect
puts ">>> targets seen:"
targets

# 1) program PL
puts ">>> programming PL ..."
targets -set -filter {name =~ "xc7z*"}
fpga -file $bit
puts ">>> bitstream programmed (DONE LED should light)"

# 2) APU core0, reset, PS init (DDR/clocks) -- REQUIRED before dow
targets -set -filter {name =~ "*Cortex-A9*#0" || name =~ "ARM*#0"}
rst -processor
after 300
puts ">>> running ps7_init (DDR/clock init) ..."
source $psinit
ps7_init
ps7_post_config
puts ">>> ps7_init done -- DDR ready"

# 3) download and run
puts ">>> downloading ELF ..."
dow $elf
after 300
puts ">>> starting execution -- UART menu is live now:"
puts ">>>   r = record 2s + infer (speak a keyword when 'REC' appears)"
puts ">>>   p = record 2s only, print ch0/ch1 peak/rms/dc stats (bring-up)"
puts ">>>   b = toggle WM8731 mic boost (+20dB on/off, use off if clipping)"
puts ">>>   c = toggle mic channel select (left/right slot)"
puts ">>>   g/G = normalize target down/up (0.25 / 0.5 / 0.8 full-scale)"
puts ">>>   n = toggle peak normalization on/off"
puts ">>>   h = reprint the help menu"
con
after 2000
puts ">>> app is free-running; JTAG can stay attached for mrd dumps."
