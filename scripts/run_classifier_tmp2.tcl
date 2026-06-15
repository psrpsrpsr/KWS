# run_classifier.tcl â€?classifier: DW5x5 + Conv1x1+BN+ReLU + GAP + FC+bias
set proj_dir    "E:/vivado_pj/KWS/classifier_tmp2_impl"
set proj_name   "classifier_tmp2_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# 1. DW5x5 weight ROM (512x8)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name cls_dw5x5_weight_rom -dir ${ip_dir}
set_property -dict [list CONFIG.depth {512} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/cls_dw5x5_weights.coe"] [get_ips cls_dw5x5_weight_rom]
generate_target all [get_ips cls_dw5x5_weight_rom]

# 2. Conv1x1 weight ROM (1024x8) â€?uses conv1x1_weight_rom name for conv1x1_serial
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_weight_rom -dir ${ip_dir}
set_property -dict [list CONFIG.depth {1024} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/cls_conv1x1_weights.coe"] [get_ips conv1x1_weight_rom]
generate_target all [get_ips conv1x1_weight_rom]

# 3. BN scale ROM (32x16)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_bn_scale -dir ${ip_dir}
set_property -dict [list CONFIG.depth {32} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/cls_bn_scale.coe"] [get_ips conv1x1_bn_scale]
generate_target all [get_ips conv1x1_bn_scale]

# 4. BN bias ROM (32x16)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_bn_bias -dir ${ip_dir}
set_property -dict [list CONFIG.depth {32} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/cls_bn_bias.coe"] [get_ips conv1x1_bn_bias]
generate_target all [get_ips conv1x1_bn_bias]

# 5. BN mult (34x16 signed, 4cc LUT)
create_ip -name mult_gen -vendor xilinx.com -library ip -version 12.0 \
    -module_name bn_mult -dir ${ip_dir}
set_property -dict [list CONFIG.PortAWidth {34} CONFIG.PortBWidth {16} \
    CONFIG.PortAType {Signed} CONFIG.PortBType {Signed} \
    CONFIG.Multiplier_Construction {Use_LUTs} CONFIG.OptGoal {Speed} \
    CONFIG.PipeStages {4}] [get_ips bn_mult]
generate_target all [get_ips bn_mult]

# 6. FC weight ROM (512x8)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name cls_fc_weight_rom -dir ${ip_dir}
set_property -dict [list CONFIG.depth {512} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/cls_fc_weights.coe"] [get_ips cls_fc_weight_rom]
generate_target all [get_ips cls_fc_weight_rom]

# 7. FC bias ROM (16x24)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name cls_fc_bias_rom -dir ${ip_dir}
set_property -dict [list CONFIG.depth {16} CONFIG.data_width {24} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/cls_fc_bias.coe"] [get_ips cls_fc_bias_rom]
generate_target all [get_ips cls_fc_bias_rom]
puts ">>> All 7 IPs created."

# --- Sources ---
add_files -norecurse \
    ${src_dir}/classifier.v \
    ${src_dir}/dw_conv2d_5x5.v \
    ${src_dir}/conv1x1_serial.v \
    ${src_dir}/global_avg_pool_w.v \
    ${src_dir}/conv1x1_bias.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_classifier.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_classifier.v]
set_property top classifier [get_filesets sources_1]
set_property top tb_classifier [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]

# --- Copy hex ---
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {cls_test_input.hex cls_test_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}

# --- Simulate ---
puts ">>> Launching simulation..."
launch_simulation
run 500ms
puts ">>> Simulation complete."
close_sim
close_project
puts ">>> All done."
