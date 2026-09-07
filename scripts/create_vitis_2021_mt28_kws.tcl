# create_vitis_2021_mt28_kws.tcl
# Vitis 2021.1 workspace + app for the isolated MT28EW256 -> KWS read path.
# ISOLATED from the deployed app: separate workspace (kws_vitis_ws_mt28_kws),
# separate XSA (kws_bd_2021_mt28_kws), separate source (kws_main_mt28.c).
# The deployed kws_vitis_ws / kws_main.c are never touched.
#
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat create_vitis_2021_mt28_kws.tcl
#
# PREREQ: create_bd_2021_mt28_kws.tcl has exported:
#   ${kws_root}/kws_bd_2021_mt28_kws/hw_export/kws_mt28_kws.xsa

set kws_root   "E:/vivado_pj/KWS"
set ws_dir     "${kws_root}/kws_vitis_ws_mt28_kws"
set xsa_file   "${kws_root}/kws_bd_2021_mt28_kws/hw_export/kws_mt28_kws.xsa"
set app_src    "${kws_root}/KWS_serial/vitis_app"

if {![file exists ${xsa_file}]} {
    puts "ERROR: XSA not found: ${xsa_file}"
    puts "       Run create_bd_2021_mt28_kws.tcl and export the hardware platform first."
    exit 1
}

# Clean ONLY the MT28 KWS workspace (never the deployed kws_vitis_ws)
if {[file exists ${ws_dir}]} { file delete -force ${ws_dir} }
file mkdir ${ws_dir}
setws ${ws_dir}

puts ">>> Creating hardware platform from norflash XSA..."
platform create -name kws_mt28_kws_hw \
    -hw ${xsa_file} \
    -os standalone \
    -proc ps7_cortexa9_0
platform generate
puts ">>> Platform generated."

puts ">>> Creating application..."
app create -name kws_mt28_kws_app \
    -platform kws_mt28_kws_hw \
    -domain standalone_domain \
    -template {Empty Application(C)}

# Copy sources. Use the norflash main, renamed to the app's single .c.
set app_src_dir "${ws_dir}/kws_mt28_kws_app/src"
file copy -force "${app_src}/kws_main_mt28.c"     "${app_src_dir}/kws_main.c"
file copy -force "${app_src}/test_batch.h"        "${app_src_dir}/"
file copy -force "${app_src}/audio_test_data.h"   "${app_src_dir}/"
foreach f [glob -nocomplain "${app_src}/audio_*.h"] {
    file copy -force $f "${app_src_dir}/"
}

puts ">>> Building application..."
app build -name kws_mt28_kws_app

puts ">>> Build complete!"
puts ">>> ELF:       ${ws_dir}/kws_mt28_kws_app/Debug/kws_mt28_kws_app.elf"
puts ">>> Bitstream: ${kws_root}/kws_bd_2021_mt28_kws/kws_bd_2021_mt28_kws.runs/impl_1/kws_mt28_top_wrapper.bit"
puts ">>> NOTE: provision MT28 audio at word 0x010000 + sample_index*16384 before running."
