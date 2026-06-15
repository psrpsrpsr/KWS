# create_vitis.tcl
# Create Vitis workspace and application for KWS deployment
# Usage: xsct create_vitis.tcl
#
# NOTE: Run with Xilinx Software Command-Line Tool (xsct), not Vivado!
#   E:/vivado/Vitis/2019.2/bin/xsct.bat create_vitis.tcl

set kws_root   "E:/vivado_pj/KWS"
set ws_dir     "${kws_root}/kws_vitis_ws"
set xsa_file   "${kws_root}/kws_bd_deploy/hw_export/kws_bd_wrapper.xsa"
set app_src    "${kws_root}/KWS_serial/vitis_app"

# Clean workspace
if {[file exists ${ws_dir}]} { file delete -force ${ws_dir} }

# Set workspace
setws ${ws_dir}

# Create platform from XSA
puts ">>> Creating hardware platform..."
platform create -name kws_hw \
    -hw ${xsa_file} \
    -os standalone \
    -proc ps7_cortexa9_0

# Configure BSP — enable xaxidma driver
# (auto-included based on hardware)

platform generate
puts ">>> Platform generated."

# Create application project
puts ">>> Creating application..."
app create -name kws_app \
    -platform kws_hw \
    -domain standalone_domain \
    -template {Empty Application}

# Copy source files
file copy -force "${app_src}/kws_main.c" "${ws_dir}/kws_app/src/"
file copy -force "${app_src}/audio_test_data.h" "${ws_dir}/kws_app/src/"

# Build
puts ">>> Building application..."
app build -name kws_app

puts ">>> Build complete!"
puts ">>> ELF file: ${ws_dir}/kws_app/Debug/kws_app.elf"
