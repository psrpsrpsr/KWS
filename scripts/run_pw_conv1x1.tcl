# run_pw_conv1x1.tcl — Create project, IPs, simulate conv1x1_serial with BN_ENABLE=0
set proj_dir    "E:/vivado_pj/KWS/pw_conv1x1_impl"
set proj_name   "pw_conv1x1_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# --- Weight ROM: Distributed ROM, 64 x 8-bit (C_OUT*C_IN = 8*8 = 64) ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name conv1x1_weight_rom -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth              {64} \
    CONFIG.data_width         {8} \
    CONFIG.memory_type        {rom} \
    CONFIG.coefficient_file   "${script_dir}/pw_conv1x1_weights.coe" \
] [get_ips conv1x1_weight_rom]
generate_target all [get_ips conv1x1_weight_rom]
puts ">>> IP: conv1x1_weight_rom (64x8) created"

# --- BN Multiplier (still instantiated in RTL even with BN_ENABLE=0) ---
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
add_files -norecurse ${src_dir}/conv1x1_serial.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_pw_conv1x1.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_pw_conv1x1.v]
set_property top conv1x1_serial [get_filesets sources_1]
set_property top tb_pw_conv1x1 [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]
puts ">>> Sources added."

# --- Copy hex files ---
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {pw_conv1x1_test_input.hex pw_conv1x1_test_expected.hex} {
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
