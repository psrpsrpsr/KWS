# create_vitis_2021_audio.tcl
# Vitis 2021.1 workspace + app for the live-mic KWS demo (kws_audio_main.c).
# Requires the XSA built by create_bd_2021.tcl (audio-enabled BD: I2C0 EMIO,
# EMIO GPIO, FCLK1, i2s_mic_rx in the wrapper).
# Usage: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat create_vitis_2021_audio.tcl

set kws_root   "E:/vivado_pj/KWS"
set ws_dir     "${kws_root}/kws_vitis_ws_audio"
set xsa_file   "${kws_root}/kws_bd_2021/hw_export/kws_bd_wrapper.xsa"
set app_src    "${kws_root}/KWS_serial/vitis_app"

# Clean workspace
if {[file exists ${ws_dir}]} { file delete -force ${ws_dir} }
file mkdir ${ws_dir}

setws ${ws_dir}

puts ">>> Creating hardware platform..."
platform create -name kws_hw \
    -hw ${xsa_file} \
    -os standalone \
    -proc ps7_cortexa9_0

platform generate
puts ">>> Platform generated."

puts ">>> Creating application..."
app create -name kws_audio_app \
    -platform kws_hw \
    -domain standalone_domain \
    -template {Empty Application(C)}

set app_src_dir "${ws_dir}/kws_audio_app/src"
file copy -force "${app_src}/kws_audio_main.c" "${app_src_dir}/"
file copy -force "${app_src}/decim_fir_coeffs.h" "${app_src_dir}/"

puts ">>> Building application..."
app build -name kws_audio_app

puts ">>> Build complete!"
puts ">>> ELF file: ${ws_dir}/kws_audio_app/Debug/kws_audio_app.elf"
puts ">>> Bitstream: ${kws_root}/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
