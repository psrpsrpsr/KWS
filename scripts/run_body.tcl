# run_body.tcl — body_engine with unified ROMs for Block 0+1
set proj_dir    "E:/vivado_pj/KWS/body_impl"
set proj_name   "body_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# --- Unified ROMs (body_* prefix .coe files) ---
# 1. Transition weight ROM (128x8)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_weight_rom -dir ${ip_dir}
set_property -dict [list CONFIG.depth {128} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_trans_weight.coe"] [get_ips conv1x1_weight_rom]
generate_target all [get_ips conv1x1_weight_rom]

# 2. Transition BN scale (8x16) -- only 8 entries (Block 0 only uses addr 0..7)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_bn_scale -dir ${ip_dir}
set_property -dict [list CONFIG.depth {16} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_trans_bn_scale.coe"] [get_ips conv1x1_bn_scale]
generate_target all [get_ips conv1x1_bn_scale]

# 3. Transition BN bias (8x16)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_bn_bias -dir ${ip_dir}
set_property -dict [list CONFIG.depth {16} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_trans_bn_bias.coe"] [get_ips conv1x1_bn_bias]
generate_target all [get_ips conv1x1_bn_bias]

# 4. DW weight ROM (64x8, unified for 2 blocks)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw_weight_rom -dir ${ip_dir}
set_property -dict [list CONFIG.depth {64} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_dw_weight.coe"] [get_ips dw_weight_rom]
generate_target all [get_ips dw_weight_rom]

# 5. SSN scale (128x16)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw_ssn_scale -dir ${ip_dir}
set_property -dict [list CONFIG.depth {128} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_ssn_scale.coe"] [get_ips dw_ssn_scale]
generate_target all [get_ips dw_ssn_scale]

# 6. SSN bias (128x16)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw_ssn_bias -dir ${ip_dir}
set_property -dict [list CONFIG.depth {128} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_ssn_bias.coe"] [get_ips dw_ssn_bias]
generate_target all [get_ips dw_ssn_bias]

# 7. DW1D weight ROM (64x8)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw1d_weight_rom -dir ${ip_dir}
set_property -dict [list CONFIG.depth {64} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_dw1d_weight.coe"] [get_ips dw1d_weight_rom]
generate_target all [get_ips dw1d_weight_rom]

# 8. DW1D BN scale (16x16)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw1d_bn_scale -dir ${ip_dir}
set_property -dict [list CONFIG.depth {16} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_dw1d_bn_scale.coe"] [get_ips dw1d_bn_scale]
generate_target all [get_ips dw1d_bn_scale]

# 9. DW1D BN bias (16x16)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw1d_bn_bias -dir ${ip_dir}
set_property -dict [list CONFIG.depth {16} CONFIG.data_width {16} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_dw1d_bn_bias.coe"] [get_ips dw1d_bn_bias]
generate_target all [get_ips dw1d_bn_bias]

# 10. Sigmoid LUT (256x8)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name sigmoid_lut -dir ${ip_dir}
set_property -dict [list CONFIG.depth {256} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_sigmoid_lut.coe"] [get_ips sigmoid_lut]
generate_target all [get_ips sigmoid_lut]

# 11. PW weight ROM (128x8)
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name pw_weight_rom -dir ${ip_dir}
set_property -dict [list CONFIG.depth {128} CONFIG.data_width {8} CONFIG.memory_type {rom} \
    CONFIG.coefficient_file "${script_dir}/body_pw_weight.coe"] [get_ips pw_weight_rom]
generate_target all [get_ips pw_weight_rom]

# 12. BN multiplier
create_ip -name mult_gen -vendor xilinx.com -library ip -version 12.0 \
    -module_name bn_mult -dir ${ip_dir}
set_property -dict [list CONFIG.PortAWidth {34} CONFIG.PortBWidth {16} \
    CONFIG.PortAType {Signed} CONFIG.PortBType {Signed} \
    CONFIG.Multiplier_Construction {Use_LUTs} CONFIG.OptGoal {Speed} \
    CONFIG.PipeStages {4}] [get_ips bn_mult]
generate_target all [get_ips bn_mult]

# 13. Residual aux BRAM (16384x24 SDP)
create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name res_aux_bram -dir ${ip_dir}
set_property -dict [list CONFIG.Memory_Type {Simple_Dual_Port_RAM} \
    CONFIG.Write_Width_A {24} CONFIG.Write_Depth_A {16384} CONFIG.Read_Width_B {24} \
    CONFIG.Enable_A {Use_ENA_Pin} CONFIG.Enable_B {Use_ENB_Pin} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {false}] [get_ips res_aux_bram]
generate_target all [get_ips res_aux_bram]

# 14. Body feature map BRAM x2 (32768x24 SDP)
create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name body_fmap_bram -dir ${ip_dir}
set_property -dict [list CONFIG.Memory_Type {Simple_Dual_Port_RAM} \
    CONFIG.Write_Width_A {24} CONFIG.Write_Depth_A {32768} CONFIG.Read_Width_B {24} \
    CONFIG.Enable_A {Use_ENA_Pin} CONFIG.Enable_B {Use_ENB_Pin} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {false}] [get_ips body_fmap_bram]
generate_target all [get_ips body_fmap_bram]
puts ">>> All 14 IPs created."

# --- Sources ---
add_files -norecurse \
    ${src_dir}/body_engine.v \
    ${src_dir}/bcresblock_engine.v \
    ${src_dir}/conv1x1_serial.v \
    ${src_dir}/dw_conv2d_3x1_serial.v \
    ${src_dir}/avg_pool_freq.v \
    ${src_dir}/dw_conv1d_1x3_silu.v \
    ${src_dir}/pw_conv1x1_core.v \
    ${src_dir}/residual_add_relu.v \
    ${src_dir}/stream_fork.v \
    ${src_dir}/axis_fifo_simple.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_body_engine.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_body_engine.v]
set_property top body_engine [get_filesets sources_1]
set_property top tb_body_engine [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]

# --- Copy hex files ---
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {body_test_input.hex body_test_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}

# --- Simulate ---
puts ">>> Launching simulation..."
launch_simulation
run 2s
puts ">>> Simulation complete."
close_sim
close_project
puts ">>> All done."
