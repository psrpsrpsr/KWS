# run_dw_conv.tcl — Create project, IPs, simulate dw_conv2d_3x1_serial
set proj_dir    "E:/vivado_pj/KWS/dw_conv_serial_impl"
set proj_name   "dw_conv_serial_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# --- Weight ROM: Distributed ROM, 32 x 8-bit (C*3=24, padded to 32) ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw_weight_rom -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {32} \
    CONFIG.data_width     {8} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/dw_conv_weights.coe" \
] [get_ips dw_weight_rom]
generate_target all [get_ips dw_weight_rom]
puts ">>> IP: dw_weight_rom created"

# --- SSN Scale ROM: Distributed ROM, 64 x 16-bit ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw_ssn_scale -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {64} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/dw_ssn_scale.coe" \
] [get_ips dw_ssn_scale]
generate_target all [get_ips dw_ssn_scale]
puts ">>> IP: dw_ssn_scale created"

# --- SSN Bias ROM: Distributed ROM, 64 x 16-bit ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name dw_ssn_bias -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {64} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/dw_ssn_bias.coe" \
] [get_ips dw_ssn_bias]
generate_target all [get_ips dw_ssn_bias]
puts ">>> IP: dw_ssn_bias created"

# --- BN Multiplier (34x16 signed, 4cc LUT pipeline) ---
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
puts ">>> IP: bn_mult created"

# --- Add sources ---
add_files -norecurse ${src_dir}/dw_conv2d_3x1_serial.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_dw_conv2d_3x1_serial.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_dw_conv2d_3x1_serial.v]
set_property top dw_conv2d_3x1_serial [get_filesets sources_1]
set_property top tb_dw_conv2d_3x1_serial [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]
puts ">>> Sources added."

# --- Copy hex files ---
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {dw_conv_test_input.hex dw_conv_test_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}
puts ">>> Hex files copied."

# --- Simulate ---
puts ">>> Launching simulation..."
launch_simulation
run 200ms
puts ">>> Simulation complete."
close_sim

# --- Synthesize ---
puts ">>> Running synthesis..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1
open_run synth_1
report_utilization
close_project
puts ">>> All done."
