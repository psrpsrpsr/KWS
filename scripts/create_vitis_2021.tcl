# create_vitis_2021.tcl
# Create Vitis 2021.1 workspace and application for KWS deployment
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat create_vitis_2021.tcl

set kws_root   "E:/vivado_pj/KWS"
set ws_dir     "${kws_root}/kws_vitis_ws"
set xsa_file   "${kws_root}/kws_bd_2021/hw_export/kws_bd_wrapper.xsa"
set app_src    "${kws_root}/KWS_serial/vitis_app"

# Clean workspace
if {[file exists ${ws_dir}]} { file delete -force ${ws_dir} }
file mkdir ${ws_dir}

# Set workspace
setws ${ws_dir}

# Create platform from XSA
puts ">>> Creating hardware platform..."
platform create -name kws_hw \
    -hw ${xsa_file} \
    -os standalone \
    -proc ps7_cortexa9_0

platform generate
puts ">>> Platform generated."

# Create application project
puts ">>> Creating application..."
app create -name kws_app \
    -platform kws_hw \
    -domain standalone_domain \
    -template {Empty Application(C)}

# Copy source files to app src directory
set app_src_dir "${ws_dir}/kws_app/src"
file copy -force "${app_src}/kws_main.c" "${app_src_dir}/"
file copy -force "${app_src}/test_batch.h" "${app_src_dir}/"
file copy -force "${app_src}/audio_test_data.h" "${app_src_dir}/"
foreach f [glob -nocomplain "${app_src}/audio_*.h"] {
    file copy -force $f "${app_src_dir}/"
}

# Build
puts ">>> Building application..."
app build -name kws_app

puts ">>> Build complete!"
puts ">>> ELF file: ${ws_dir}/kws_app/Debug/kws_app.elf"
puts ">>> Bitstream: ${kws_root}/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
