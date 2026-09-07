# create_vitis_2021_prov.tcl
# LEGACY / TJ-ONLY - DO NOT USE WITH Micron MT28EW256ABA1HJS-0SIT.
# For MT28 run create_vitis_2021_mt28.tcl with MT28_MODE=test|provision.
if {[info exists ::env(MT28_MODE)]} {
    error "Refusing legacy TJ Vitis flow while MT28_MODE is set; use create_vitis_2021_mt28.tcl"
}
# Vitis 2021.1 workspace + app for the one-shot NOR-flash PROVISIONING bitstream.
# ISOLATED: own workspace (kws_vitis_ws_prov), own XSA (flash_prov_bd_2021), own
# source (flash_prov_main.c). Deployed/read workspaces are never touched.
#
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat create_vitis_2021_prov.tcl
#
# PREREQ: create_bd_2021_prov.tcl must have exported its XSA:
#   ${kws_root}/flash_prov_bd_2021/hw_export/flash_prov_wrapper.xsa

set kws_root   "E:/vivado_pj/KWS"
set ws_dir     "${kws_root}/kws_vitis_ws_prov"
set xsa_file   "${kws_root}/flash_prov_bd_2021/hw_export/flash_prov_wrapper.xsa"
set app_src    "${kws_root}/KWS_serial/vitis_app"

if {![file exists ${xsa_file}]} {
    puts "ERROR: XSA not found: ${xsa_file}"
    puts "       Run create_bd_2021_prov.tcl (full build) first."
    exit 1
}

if {[file exists ${ws_dir}]} { file delete -force ${ws_dir} }
file mkdir ${ws_dir}
setws ${ws_dir}

puts ">>> Creating hardware platform from provisioning XSA..."
platform create -name prov_hw \
    -hw ${xsa_file} \
    -os standalone \
    -proc ps7_cortexa9_0
platform generate
puts ">>> Platform generated."

puts ">>> Creating application..."
app create -name flash_prov_app \
    -platform prov_hw \
    -domain standalone_domain \
    -template {Empty Application(C)}

# flash_prov_main.c is the app's single .c; test_batch.h supplies the corpus.
set app_src_dir "${ws_dir}/flash_prov_app/src"
file copy -force "${app_src}/flash_prov_main.c" "${app_src_dir}/flash_prov_main.c"
file copy -force "${app_src}/test_batch.h"      "${app_src_dir}/"
file copy -force "${app_src}/audio_test_data.h" "${app_src_dir}/"
foreach f [glob -nocomplain "${app_src}/audio_*.h"] {
    file copy -force $f "${app_src_dir}/"
}

puts ">>> Building application..."
app build -name flash_prov_app

puts ">>> Build complete!"
puts ">>> ELF:       ${ws_dir}/flash_prov_app/Debug/flash_prov_app.elf"
puts ">>> Bitstream: ${kws_root}/flash_prov_bd_2021/flash_prov_bd_2021.runs/impl_1/flash_prov_top_wrapper.bit"
puts ">>> Run order on board: program bit -> ps7_init -> dow ELF -> con (PuTTY @115200 first)."
puts ">>> NOTE: GATED on autoselect ID; nothing is erased unless mfr=0x89 matches."
