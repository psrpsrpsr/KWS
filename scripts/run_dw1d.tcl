# run_dw1d.tcl — Create project, IPs, simulate dw_conv1d_1x3_silu
set proj_dir    "E:/vivado_pj/KWS/dw1d_impl2"
set proj_name   "dw1d_impl2"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# --- Weight ROM: Distributed ROM, 32 x 8-bit ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw1d_weight_rom -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth {32} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/dw1d_weights.coe" \
] [get_ips dw1d_weight_rom]
generate_target all [get_ips dw1d_weight_rom]
puts ">>> IP: dw1d_weight_rom"

# --- BN Scale ROM ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw1d_bn_scale -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth {16} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/dw1d_bn_scale.coe" \
] [get_ips dw1d_bn_scale]
generate_target all [get_ips dw1d_bn_scale]
puts ">>> IP: dw1d_bn_scale"

# --- BN Bias ROM ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw1d_bn_bias -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth {16} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/dw1d_bn_bias.coe" \
] [get_ips dw1d_bn_bias]
generate_target all [get_ips dw1d_bn_bias]
puts ">>> IP: dw1d_bn_bias"

# --- Sigmoid LUT: Distributed ROM, 256 x 8-bit ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name sigmoid_lut -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth {256} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/sigmoid_lut.coe" \
] [get_ips sigmoid_lut]
generate_target all [get_ips sigmoid_lut]
puts ">>> IP: sigmoid_lut"

# --- BN Multiplier ---
create_ip -name mult_gen -vendor xilinx.com -library ip -version 12.0 \
    -module_name bn_mult -dir ${ip_dir}
set_property -dict [list \
    CONFIG.PortAWidth {34} CONFIG.PortBWidth {16} \
    CONFIG.PortAType {Signed} CONFIG.PortBType {Signed} \
    CONFIG.Multiplier_Construction {Use_LUTs} CONFIG.OptGoal {Speed} \
    CONFIG.PipeStages {4} \
] [get_ips bn_mult]
generate_target all [get_ips bn_mult]
puts ">>> IP: bn_mult"

# --- Add sources ---
add_files -norecurse ${src_dir}/dw_conv1d_1x3_silu.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_dw_conv1d_1x3_silu.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_dw_conv1d_1x3_silu.v]
set_property top dw_conv1d_1x3_silu [get_filesets sources_1]
set_property top tb_dw_conv1d_1x3_silu [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]
puts ">>> Sources added."

set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {dw1d_test_input.hex dw1d_test_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}
puts ">>> Hex files copied."

puts ">>> Launching simulation..."
launch_simulation
run 10ms
puts ">>> Simulation complete."
close_sim

puts ">>> Running synthesis..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1
open_run synth_1
report_utilization
close_project
puts ">>> All done."
