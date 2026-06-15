# run_on_board.tcl — Program FPGA + download ELF + run on AC7020
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat run_on_board.tcl

set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"

puts ">>> Connecting to board..."
connect

# List all targets
puts ">>> Available targets:"
targets

# Step 1: Program FPGA — select the FPGA device (xc7z*)
puts ">>> Programming FPGA..."
targets -set -filter {name =~ "xc7z*"}
fpga -file $bit_file
after 1000
puts ">>> Bitstream loaded."

# Step 2: Select ARM core 0 for PS
targets -set -filter {name =~ "ARM*#0"}
puts ">>> Selected ARM core 0"

# Step 3: Reset processor and initialize
rst -processor
after 500

# Step 4: Download ELF
puts ">>> Downloading ELF..."
dow $elf_file
after 500

# Step 5: Run
puts ">>> Starting execution..."
puts ">>> Check your UART terminal (115200 baud) for output!"
con

# Wait for execution
after 60000
puts ">>> Done. Check UART terminal for KWS results."

disconnect
