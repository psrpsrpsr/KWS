# run_norflash_mt28ew256.tcl
# Standalone Vivado 2019.2/xsim regression for the disposable MT28EW256 PPI
# read/write-test controller.  No generated IP is required.
#
# Usage from a Vivado 2019.2 command prompt:
#   vivado -mode batch -source run_norflash_mt28ew256.tcl
# Optional: set MT28_SIM_DIR to select another disposable project directory.

set proj_dir  "E:/vivado_pj/KWS/norflash_mt28ew256_test_impl"
if {[info exists ::env(MT28_SIM_DIR)] && $::env(MT28_SIM_DIR) ne ""} {
    set proj_dir $::env(MT28_SIM_DIR)
}
set proj_name "norflash_mt28ew256_test_impl"
set src_dir   "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir    "E:/vivado_pj/KWS/KWS_serial/tb"
set part      "xc7z020clg400-2"

if {[file exists ${proj_dir}]} {
    file delete -force ${proj_dir}
}
create_project ${proj_name} ${proj_dir} -part ${part} -force

add_files -norecurse ${src_dir}/norflash_mt28ew256_test_ctrl.v
add_files -fileset sim_1 -norecurse \
    ${tb_dir}/flash_model_mt28ew256_prog.v \
    ${tb_dir}/tb_norflash_mt28ew256_test_ctrl.v

set_property top norflash_mt28ew256_test_ctrl [get_filesets sources_1]
set_property top tb_norflash_mt28ew256_test_ctrl [get_filesets sim_1]
set_property target_language Verilog [current_project]
if {[info exists ::env(MT28_SIM_LAST_SECTOR)] &&
    $::env(MT28_SIM_LAST_SECTOR) ne ""} {
    set_property generic "DUT_LAST_SCRATCH_SECTOR=$::env(MT28_SIM_LAST_SECTOR)" \
        [get_filesets sim_1]
    puts ">>> Simulating POLICY sectors 1..$::env(MT28_SIM_LAST_SECTOR)"
}
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

puts ">>> Launching MT28EW256 controller simulation..."
launch_simulation
run 100ms
puts ">>> MT28EW256 controller simulation complete."
close_sim
close_project
puts ">>> All done."
