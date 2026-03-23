# run_bcresblock.tcl — Create project, all IPs, simulate bcresblock_engine
set proj_dir    "E:/vivado_pj/KWS/bcresblock_impl"
set proj_name   "bcresblock_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# =============================================================
# IP 1: conv1x1_weight_rom (transition) - dist_mem 128x8
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_weight_rom -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {128} \
    CONFIG.data_width     {8} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/conv1x1_weights.coe" \
] [get_ips conv1x1_weight_rom]
generate_target all [get_ips conv1x1_weight_rom]
puts ">>> IP 1: conv1x1_weight_rom"

# =============================================================
# IP 2: conv1x1_bn_scale - dist_mem 16x16
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_bn_scale -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {16} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/conv1x1_bn_scale.coe" \
] [get_ips conv1x1_bn_scale]
generate_target all [get_ips conv1x1_bn_scale]
puts ">>> IP 2: conv1x1_bn_scale"

# =============================================================
# IP 3: conv1x1_bn_bias - dist_mem 16x16
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_bn_bias -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {16} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/conv1x1_bn_bias.coe" \
] [get_ips conv1x1_bn_bias]
generate_target all [get_ips conv1x1_bn_bias]
puts ">>> IP 3: conv1x1_bn_bias"

# =============================================================
# IP 4: dw_weight_rom - dist_mem 32x8
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw_weight_rom -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {32} \
    CONFIG.data_width     {8} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/dw_conv_weights.coe" \
] [get_ips dw_weight_rom]
generate_target all [get_ips dw_weight_rom]
puts ">>> IP 4: dw_weight_rom"

# =============================================================
# IP 5: dw_ssn_scale - dist_mem 64x16
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw_ssn_scale -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {64} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/dw_ssn_scale.coe" \
] [get_ips dw_ssn_scale]
generate_target all [get_ips dw_ssn_scale]
puts ">>> IP 5: dw_ssn_scale"

# =============================================================
# IP 6: dw_ssn_bias - dist_mem 64x16
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw_ssn_bias -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {64} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/dw_ssn_bias.coe" \
] [get_ips dw_ssn_bias]
generate_target all [get_ips dw_ssn_bias]
puts ">>> IP 6: dw_ssn_bias"

# =============================================================
# IP 7: dw1d_weight_rom - dist_mem 32x8
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw1d_weight_rom -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {32} \
    CONFIG.data_width     {8} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/dw1d_weights.coe" \
] [get_ips dw1d_weight_rom]
generate_target all [get_ips dw1d_weight_rom]
puts ">>> IP 7: dw1d_weight_rom"

# =============================================================
# IP 8: dw1d_bn_scale - dist_mem 16x16
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw1d_bn_scale -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {16} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/dw1d_bn_scale.coe" \
] [get_ips dw1d_bn_scale]
generate_target all [get_ips dw1d_bn_scale]
puts ">>> IP 8: dw1d_bn_scale"

# =============================================================
# IP 9: dw1d_bn_bias - dist_mem 16x16
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw1d_bn_bias -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {16} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/dw1d_bn_bias.coe" \
] [get_ips dw1d_bn_bias]
generate_target all [get_ips dw1d_bn_bias]
puts ">>> IP 9: dw1d_bn_bias"

# =============================================================
# IP 10: sigmoid_lut - dist_mem 256x8
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name sigmoid_lut -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {256} \
    CONFIG.data_width     {8} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/sigmoid_lut.coe" \
] [get_ips sigmoid_lut]
generate_target all [get_ips sigmoid_lut]
puts ">>> IP 10: sigmoid_lut"

# =============================================================
# IP 11: pw_weight_rom - dist_mem 64x8 (pointwise weights)
# =============================================================
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name pw_weight_rom -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {64} \
    CONFIG.data_width     {8} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/pw_conv1x1_weights.coe" \
] [get_ips pw_weight_rom]
generate_target all [get_ips pw_weight_rom]
puts ">>> IP 11: pw_weight_rom"

# =============================================================
# IP 12: bn_mult - mult_gen 34x16 signed, 4cc LUT
# =============================================================
create_ip -name mult_gen -vendor xilinx.com -library ip -version 12.0 \
    -module_name bn_mult -dir ${ip_dir}
set_property -dict [list \
    CONFIG.PortAWidth              {34} \
    CONFIG.PortBWidth              {16} \
    CONFIG.PortAType               {Signed} \
    CONFIG.PortBType               {Signed} \
    CONFIG.Multiplier_Construction {Use_LUTs} \
    CONFIG.OptGoal                 {Speed} \
    CONFIG.PipeStages              {4} \
] [get_ips bn_mult]
generate_target all [get_ips bn_mult]
puts ">>> IP 12: bn_mult"

# =============================================================
# IP 13: res_aux_bram - blk_mem_gen SDP 16384x24
# =============================================================
create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name res_aux_bram -dir ${ip_dir}
set_property -dict [list \
    CONFIG.Memory_Type              {Simple_Dual_Port_RAM} \
    CONFIG.Write_Width_A            {24} \
    CONFIG.Write_Depth_A            {16384} \
    CONFIG.Read_Width_B             {24} \
    CONFIG.Enable_A                 {Use_ENA_Pin} \
    CONFIG.Enable_B                 {Use_ENB_Pin} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {false} \
] [get_ips res_aux_bram]
generate_target all [get_ips res_aux_bram]
puts ">>> IP 13: res_aux_bram"

# =============================================================
# Add sources
# =============================================================
add_files -norecurse \
    ${src_dir}/bcresblock_engine.v \
    ${src_dir}/conv1x1_serial.v \
    ${src_dir}/dw_conv2d_3x1_serial.v \
    ${src_dir}/avg_pool_freq.v \
    ${src_dir}/dw_conv1d_1x3_silu.v \
    ${src_dir}/pw_conv1x1_core.v \
    ${src_dir}/residual_add_relu.v \
    ${src_dir}/stream_fork.v \
    ${src_dir}/axis_fifo_simple.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_bcresblock_engine.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_bcresblock_engine.v]
set_property top bcresblock_engine [get_filesets sources_1]
set_property top tb_bcresblock_engine [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]
puts ">>> Sources added."

# =============================================================
# Copy hex files
# =============================================================
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {bcresblock_test_input.hex bcresblock_test_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}
puts ">>> Hex files copied."

# =============================================================
# Simulate
# =============================================================
puts ">>> Launching simulation..."
launch_simulation
run 500ms
puts ">>> Simulation complete."
close_sim
close_project
puts ">>> All done."
