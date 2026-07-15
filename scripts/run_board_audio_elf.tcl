# run_board_audio_elf.tcl - re-download kws_audio_app.elf only (bit unchanged) + run
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat run_board_audio_elf.tcl
# elf is linked into DDR, so ps7_init MUST run before dow.

set elf    "E:/vivado_pj/KWS/kws_vitis_ws_audio/kws_audio_app/Debug/kws_audio_app.elf"
set psinit "E:/vivado_pj/KWS/kws_vitis_ws_audio/kws_audio_app/_ide/psinit/ps7_init.tcl"

puts ">>> connecting..."
connect
targets -set -filter {name =~ "*Cortex-A9*#0" || name =~ "ARM*#0"}
rst -processor
after 300
puts ">>> running ps7_init ..."
source $psinit
ps7_init
ps7_post_config
puts ">>> downloading ELF (bitstream unchanged) ..."
dow $elf
after 300
puts ">>> starting execution -- UART menu live:"
puts ">>>   r = record 2s + infer (speak a keyword when 'REC' appears)"
puts ">>>   p = record 2s only, print ch0/ch1 peak/rms/dc stats (bring-up)"
puts ">>>   b = toggle WM8731 mic boost (+20dB on/off, use off if clipping)"
puts ">>>   c = toggle mic channel select (left/right slot)"
puts ">>>   g/G = normalize target down/up (0.25 / 0.5 / 0.8 full-scale)"
puts ">>>   n = toggle peak normalization on/off"
puts ">>>   h = reprint the help menu"
con
after 1000
puts ">>> app running."
