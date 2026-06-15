# hw_download.tcl — Program FPGA and run PS application
set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"

# Connect to hardware
open_hw_manager
connect_hw_server
open_hw_target

# Get the Zynq device
set hw_device [lindex [get_hw_devices] 0]
puts ">>> Device: $hw_device"

# Program FPGA with bitstream
set_property PROGRAM.FILE ${bit_file} $hw_device
program_hw_devices $hw_device
puts ">>> Bitstream programmed successfully."

# Now use xsct-style commands to download and run ELF
# Close hw_manager first, then use Vivado's built-in debug to connect
close_hw_manager
puts ">>> FPGA programmed. Use xsct to download ELF and run."
