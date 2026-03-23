# run_res_add.tcl — Create project, BRAM IP, simulate residual_add_relu
set proj_dir    "E:/vivado_pj/KWS/res_add_impl"
set proj_name   "res_add_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# --- BRAM: Simple Dual Port, 16384 x 24-bit ---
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
puts ">>> IP: res_aux_bram (SDP 16384x24) created"

# --- Add sources ---
add_files -norecurse ${src_dir}/residual_add_relu.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_residual_add_relu.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_residual_add_relu.v]
set_property top residual_add_relu [get_filesets sources_1]
set_property top tb_residual_add_relu [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]
puts ">>> Sources added."

# --- Copy hex files ---
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {res_add_aux_input.hex res_add_f1_input.hex res_add_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}
puts ">>> Hex files copied."

# --- Simulate ---
puts ">>> Launching simulation..."
launch_simulation
run 500ms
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
