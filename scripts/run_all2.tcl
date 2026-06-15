# run_all2.tcl — Program FPGA + download ELF + run
set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set ps_init  "E:/vivado_pj/KWS/kws_vitis_ws/kws_hw/hw/ps7_init.tcl"

connect

puts ">>> Step 1: Program FPGA..."
targets -set -filter {name =~ "xc7z020"}
fpga -file $bit_file
after 1000
puts ">>> Bitstream loaded."

puts ">>> Step 2: Initialize PS..."
targets -set -filter {name =~ "ARM*#0"}
source $ps_init
ps7_init
after 500
ps7_post_config
after 500
puts ">>> PS initialized."

puts ">>> Step 3: Download ELF..."
dow $elf_file
after 500

puts ">>> Step 4: Run! Check UART (COM15, 115200)..."
con

after 60000
puts ">>> Done."
disconnect
