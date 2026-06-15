# Generate sim scripts from V3 timing test project and prepare for simulation
open_project "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.xpr"

# Add testbench
set tb_dir "E:/vivado_pj/KWS/KWS_serial/tb"
if {[llength [get_files -of_objects [get_filesets sim_1] -quiet]] == 0} {
    add_files -fileset sim_1 -norecurse ${tb_dir}/tb_kws_system_v3.v
    set_property file_type SystemVerilog [get_files ${tb_dir}/tb_kws_system_v3.v]
    set_property top tb_kws_system_v3 [get_filesets sim_1]
    update_compile_order -fileset sim_1
}

launch_simulation -scripts_only
close_project
