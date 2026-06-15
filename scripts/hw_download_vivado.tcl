# hw_download_vivado.tcl — Program FPGA via Vivado hw_manager
set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"

open_hw_manager
connect_hw_server
open_hw_target

# Get xc7z020 device
set hw_dev [get_hw_devices xc7z020_1]
current_hw_device $hw_dev
puts ">>> Device: $hw_dev"

# Program bitstream
set_property PROGRAM.FILE $bit_file $hw_dev
program_hw_devices $hw_dev
puts ">>> Bitstream programmed successfully!"
puts ">>> DONE LED on board should be lit."

close_hw_manager
