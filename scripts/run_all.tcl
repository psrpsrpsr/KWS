# run_all.tcl — Complete flow: program FPGA + download ELF + run
# Usage: xsct run_all.tcl

set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"

puts ">>> Connecting..."
connect

puts ">>> Targets:"
targets

# Program FPGA via the ARM DAP (alternative method)
puts ">>> Programming FPGA via JTAG..."
targets -set -nocase -filter {name =~ "*APU*"}
# Use the jtag terminal to program
targets -set -index 0
after 500

# Try to find and program the PL
puts ">>> Loading bitstream..."
targets -set -nocase -filter {name =~ "*PL*" || name =~ "*xc7z*" || name =~ "*Fabric*"}
fpga -file $bit_file
after 2000
puts ">>> Bitstream loaded."

# Select ARM core 0
targets -set -nocase -filter {name =~ "*A9*#0" || name =~ "*ARM*#0" || name =~ "*Cortex*#0"}
puts ">>> Selected ARM core"

# Initialize PS
rst -processor
after 1000

# Download ELF
puts ">>> Downloading ELF..."
dow $elf_file
after 1000

# Run
puts ">>> Starting execution..."
puts ">>> Check UART terminal (COM15, 115200 baud) for output!"
con

after 60000
puts ">>> Done."
disconnect
