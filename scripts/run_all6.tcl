# run_all6.tcl — Use rst -srst to properly reset Zynq and reveal ARM cores
set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set ps_init  "E:/vivado_pj/KWS/kws_vitis_ws/kws_hw/hw/ps7_init.tcl"

connect

puts ">>> Initial targets:"
targets

# First: select DAP and do system reset to clear error state
puts "\n>>> Resetting system via DAP..."
target 1
rst -system
after 3000

puts ">>> Targets after system reset:"
targets

# Now program PL
puts "\n>>> Programming FPGA..."
target 2
fpga -file $bit_file
after 2000
puts ">>> Bitstream loaded."

puts ">>> Targets after bitstream:"
targets

# Select ARM Cortex-A9 #0 (should be target 2 after reset reveals cores)
# After system reset, target layout should be:
# 1 APU
#   2 ARM Cortex-A9 #0
#   3 ARM Cortex-A9 #1
# 4 xc7z020
puts "\n>>> Selecting ARM core..."
target 2
stop
after 500

puts ">>> Running ps7_init..."
source $ps_init
ps7_init
after 1000
ps7_post_config
after 1000
puts ">>> PS initialized."

# Re-program PL after PS init (PS init may reset PL)
puts "\n>>> Re-programming FPGA after PS init..."
target 4
fpga -file $bit_file
after 2000

# Back to ARM
target 2
after 500

puts "\n>>> Downloading ELF..."
dow $elf_file
after 500

puts "\n>>> Starting! Check UART (COM15, 115200)..."
con

after 60000
puts ">>> Done."
disconnect
