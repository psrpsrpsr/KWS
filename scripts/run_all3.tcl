# run_all3.tcl — Complete download flow with proper PS init sequence
set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set ps_init  "E:/vivado_pj/KWS/kws_vitis_ws/kws_hw/hw/ps7_init.tcl"

connect

puts ">>> Targets before programming:"
targets

# Step 1: Program PL
puts ">>> Step 1: Program FPGA..."
targets -set -filter {name =~ "xc7z020"}
fpga -file $bit_file
after 2000
puts ">>> Bitstream loaded."

# Step 2: Initialize PS via DAP
puts ">>> Step 2: Initialize PS via DAP..."
targets -set -filter {name =~ "DAP*" || name =~ "APU*"}
source $ps_init
ps7_init
after 1000
ps7_post_config
after 1000

puts ">>> PS initialized. Rescanning targets..."
targets

# Step 3: Now ARM cores should be visible
puts ">>> Step 3: Select ARM core..."
targets -set -filter {name =~ "*A9*#0" || name =~ "*Cortex*#0" || name =~ "ARM*#0"}
puts ">>> ARM core selected."

# Step 4: Reset and download
rst -processor
after 1000

puts ">>> Step 4: Download ELF..."
dow $elf_file
after 500

puts ">>> Step 5: Run! Check UART (COM15, 115200)..."
con

after 60000
puts ">>> Done."
disconnect
