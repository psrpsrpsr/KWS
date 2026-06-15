# run_all4.tcl — Correct Zynq boot sequence
set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set ps_init  "E:/vivado_pj/KWS/kws_vitis_ws/kws_hw/hw/ps7_init.tcl"

connect

puts ">>> Targets:"
targets

# Step 1: Select the ARM DAP and enable cores
puts ">>> Step 1: Enable ARM cores..."
# On Zynq, target 1 is typically the APU/DAP
targets -set -index 1
# Stop the core first
stop
after 500

puts ">>> Targets after stop:"
targets

# Try to select ARM core now
puts ">>> Step 2: Program FPGA..."
targets -set -filter {name =~ "xc7z020"}
fpga -file $bit_file
after 2000
puts ">>> Bitstream loaded."

# Select ARM #0 (should be available now)
puts ">>> Step 3: Select ARM and init PS..."
targets -set -index 2
stop
after 500

source $ps_init
ps7_init
after 1000
ps7_post_config
after 1000
puts ">>> PS initialized."

# Download
puts ">>> Step 4: Download ELF..."
dow $elf_file
after 500

puts ">>> Step 5: Run! Check UART..."
con

after 60000
puts ">>> Done."
disconnect
