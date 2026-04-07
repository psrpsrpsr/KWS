# run_power_spectrum_test.tcl — Standalone test for power_spectrum_v2
# Usage: vivado -mode batch -source run_power_spectrum_test.tcl
set kws_root    "E:/vivado_pj/KWS"
set proj_dir    "${kws_root}/power_spectrum_test_impl"
set proj_name   "power_spectrum_test_impl"
set src_dir     "${kws_root}/KWS_serial/src"
set tb_dir      "${kws_root}/KWS_serial/tb"
set script_dir  "${kws_root}/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# Create power_sq_mult IP: 26x26 signed, 6-cycle pipeline, Use_Mults
create_ip -name mult_gen -vendor xilinx.com -library ip -version 12.0 \
    -module_name power_sq_mult -dir ${ip_dir}
set_property -dict [list \
    CONFIG.PortAWidth {26} CONFIG.PortBWidth {26} \
    CONFIG.PortAType {Signed} CONFIG.PortBType {Signed} \
    CONFIG.Multiplier_Construction {Use_Mults} \
    CONFIG.OptGoal {Speed} \
    CONFIG.PipeStages {6} \
] [get_ips power_sq_mult]
generate_target all [get_ips power_sq_mult]

# Add sources
add_files -norecurse ${src_dir}/power_spectrum_v2.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_power_spectrum_v2.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_power_spectrum_v2.v]

set_property top power_spectrum_v2 [get_filesets sources_1]
set_property top tb_power_spectrum_v2 [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

# Generate sim scripts only (avoid Broken pipe from launch_simulation)
launch_simulation -scripts_only
puts ">>> Sim scripts generated. Use compile.bat + elaborate.bat + xsim manually."
close_project
