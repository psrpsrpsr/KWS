# create_vitis_2021_norflash.tcl
# LEGACY / TJ-ONLY - DO NOT USE WITH Micron MT28EW256ABA1HJS-0SIT.
# For MT28 KWS read use create_vitis_2021_mt28_kws.tcl.
if {[info exists ::env(MT28_MODE)]} {
    error "Refusing legacy TJ Vitis read flow while MT28_MODE is set; use create_vitis_2021_mt28_kws.tcl"
}
# Vitis 2021.1 workspace + app for the IN-DEVELOPMENT norflash-read feature.
# ISOLATED from the deployed app: separate workspace (kws_vitis_ws_norflash),
# separate XSA (kws_bd_2021_norflash), separate source (kws_main_norflash.c).
# The deployed kws_vitis_ws / kws_main.c are never touched.
#
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat create_vitis_2021_norflash.tcl
#
# PREREQ: kws_bd_2021_norflash must have exported its XSA (M5 write_hw_platform):
#   ${kws_root}/kws_bd_2021_norflash/hw_export/kws_bd_wrapper.xsa

set kws_root   "E:/vivado_pj/KWS"
set ws_dir     "${kws_root}/kws_vitis_ws_norflash"
set xsa_file   "${kws_root}/kws_bd_2021_norflash/hw_export/kws_bd_wrapper.xsa"
set app_src    "${kws_root}/KWS_serial/vitis_app"

if {![file exists ${xsa_file}]} {
    puts "ERROR: XSA not found: ${xsa_file}"
    puts "       Run the norflash build (create_bd_2021_norflash.tcl / reimpl_norflash_physopt.tcl)"
    puts "       and export the hw platform first."
    exit 1
}

# Clean ONLY the norflash workspace (never the deployed kws_vitis_ws)
if {[file exists ${ws_dir}]} { file delete -force ${ws_dir} }
file mkdir ${ws_dir}
setws ${ws_dir}

puts ">>> Creating hardware platform from norflash XSA..."
platform create -name kws_nf_hw \
    -hw ${xsa_file} \
    -os standalone \
    -proc ps7_cortexa9_0
platform generate
puts ">>> Platform generated."

puts ">>> Creating application..."
app create -name kws_nf_app \
    -platform kws_nf_hw \
    -domain standalone_domain \
    -template {Empty Application(C)}

# Copy sources. Use the norflash main, renamed to the app's single .c.
set app_src_dir "${ws_dir}/kws_nf_app/src"
file copy -force "${app_src}/kws_main_norflash.c" "${app_src_dir}/kws_main.c"
file copy -force "${app_src}/test_batch.h"        "${app_src_dir}/"
file copy -force "${app_src}/audio_test_data.h"   "${app_src_dir}/"
foreach f [glob -nocomplain "${app_src}/audio_*.h"] {
    file copy -force $f "${app_src_dir}/"
}

puts ">>> Building application..."
app build -name kws_nf_app

puts ">>> Build complete!"
puts ">>> ELF:       ${ws_dir}/kws_nf_app/Debug/kws_nf_app.elf"
puts ">>> Bitstream: ${kws_root}/kws_bd_2021_norflash/kws_bd_2021_norflash.runs/impl_1/kws_top_wrapper.bit"
puts ">>> NOTE: provision flash (sample t -> word offset t*16384, LE int16) before on-board run."
