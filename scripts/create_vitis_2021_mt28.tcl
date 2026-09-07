# =============================================================================
# create_vitis_2021_mt28.tcl -- Vitis 2021.1 apps for MT28 board bring-up
#
# MT28_MODE must select the matching hardware build and C application:
#
#   test       XSA: mt28_test_bd_2021/hw_export/mt28_test_wrapper.xsa
#              C:   vitis_app/mt28_test_main.c
#              ELF: kws_vitis_ws_mt28_test/mt28_test_app/Debug/
#                   mt28_test_app.elf
#
#   provision  XSA: mt28_provision_bd_2021/hw_export/
#                   mt28_provision_wrapper.xsa
#              C:   vitis_app/mt28_audio_prov_main.c
#              ELF: kws_vitis_ws_mt28_provision/mt28_provision_app/Debug/
#                   mt28_provision_app.elf
#
# Each mode has an independent platform/workspace.  Neither legacy flash nor KWS
# workspaces are modified.
#
# Usage from a Vitis 2021.1 / XSCT command shell:
#   set MT28_MODE=test
#   E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat create_vitis_2021_mt28.tcl
# =============================================================================

set kws_root "E:/vivado_pj/KWS"
set app_src  "${kws_root}/KWS_serial/vitis_app"
set ctrl_header "${app_src}/mt28ew256_ctrl.h"

set mt28_mode "test"
if {[info exists ::env(MT28_MODE)] && $::env(MT28_MODE) ne ""} {
    set mt28_mode [string tolower $::env(MT28_MODE)]
}
if {$mt28_mode ni {test provision}} {
    puts "ERROR: MT28_MODE must be exactly 'test' or 'provision' (got '$mt28_mode')."
    exit 1
}

if {$mt28_mode eq "test"} {
    set hw_proj       "mt28_test_bd_2021"
    set xsa_name      "mt28_test_wrapper.xsa"
    set ws_dir        "${kws_root}/kws_vitis_ws_mt28_test"
    set platform_name "mt28_test_hw"
    set app_name      "mt28_test_app"
    set main_src      "${app_src}/mt28_test_main.c"
} else {
    set hw_proj       "mt28_provision_bd_2021"
    set xsa_name      "mt28_provision_wrapper.xsa"
    set ws_dir        "${kws_root}/kws_vitis_ws_mt28_provision"
    set platform_name "mt28_provision_hw"
    set app_name      "mt28_provision_app"
    set main_src      "${app_src}/mt28_audio_prov_main.c"
}

set xsa_file "${kws_root}/${hw_proj}/hw_export/${xsa_name}"
set bit_file "${kws_root}/${hw_proj}/${hw_proj}.runs/impl_1/mt28_${mt28_mode}_top_wrapper.bit"

puts ">>> MT28_MODE=${mt28_mode}"
if {![file exists ${xsa_file}]} {
    puts "ERROR: matching XSA not found: ${xsa_file}"
    puts "       First run create_bd_2021_mt28.tcl with MT28_MODE=${mt28_mode}."
    exit 1
}
if {![file exists ${main_src}]} {
    puts "ERROR: application source not found: ${main_src}"
    exit 1
}
if {![file exists ${ctrl_header}]} {
    puts "ERROR: shared controller header not found: ${ctrl_header}"
    exit 1
}

# Clean only the selected MT28 workspace.
if {[file exists ${ws_dir}]} { file delete -force ${ws_dir} }
file mkdir ${ws_dir}
setws ${ws_dir}

puts ">>> Creating ${platform_name} from ${xsa_file}..."
platform create -name ${platform_name} \
    -hw ${xsa_file} \
    -os standalone \
    -proc ps7_cortexa9_0
platform generate

puts ">>> Creating ${app_name}..."
app create -name ${app_name} \
    -platform ${platform_name} \
    -domain standalone_domain \
    -template {Empty Application(C)}

set dst_src "${ws_dir}/${app_name}/src"
file copy -force ${main_src} "${dst_src}/main.c"
file copy -force ${ctrl_header} "${dst_src}/"

# The provisioning image embeds the signed-off audio corpus.  Its include tree
# currently consists of test_batch.h plus the generated audio_*.h fragments.
if {$mt28_mode eq "provision"} {
    file copy -force "${app_src}/test_batch.h" "${dst_src}/"
    if {[file exists "${app_src}/audio_test_data.h"]} {
        file copy -force "${app_src}/audio_test_data.h" "${dst_src}/"
    }
    foreach f [glob -nocomplain "${app_src}/audio_*.h"] {
        file copy -force $f "${dst_src}/"
    }
}

puts ">>> Building ${app_name}..."
app build -name ${app_name}

set elf_file "${ws_dir}/${app_name}/Debug/${app_name}.elf"
puts ">>> MT28 ${mt28_mode} application build complete."
puts ">>> ELF: ${elf_file}"
puts ">>> Bit: ${bit_file}"
if {$mt28_mode eq "test"} {
    puts ">>> TEST starts with a non-destructive ID/CFI probe; sector 1 is touched only after the exact UART confirmation phrase."
} else {
    puts ">>> PROVISION mode can erase/program only sectors 1..8 after hardware gates and explicit arm."
}
