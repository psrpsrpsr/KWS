# run_header_v2.tcl — Create project, IPs, simulate, and synthesize header_conv2d_v2
# Usage: & "E:\vivado\Vivado\2019.2\bin\vivado.bat" -mode batch -source run_header_v2.tcl -nojournal -nolog

set proj_dir    "E:/vivado_pj/KWS/KWS_serial_v2_impl"
set proj_name   "KWS_serial_v2_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"
set part        "xc7z020clg400-2"

# ============================================================================
# 1. Create project (clean)
# ============================================================================
if {[file exists ${proj_dir}]} {
    file delete -force ${proj_dir}
}
create_project ${proj_name} ${proj_dir} -part ${part} -force
puts ">>> Project created: ${proj_dir}"

set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# ============================================================================
# 2. Create IP Cores (same style as CONV2D project: ena=1, no CE on mult)
# ============================================================================

# --- Input RAM: True Dual Port BRAM, 4096 x 21-bit, ena=1 always ---
# Same style as feature_ram_21width_4040depth in CONV2D project
create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name header_v2_input_ram -dir ${ip_dir}
set_property -dict [list \
    CONFIG.Memory_Type            {True_Dual_Port_RAM} \
    CONFIG.Write_Width_A          {21} \
    CONFIG.Write_Depth_A          {4096} \
    CONFIG.Read_Width_A           {21} \
    CONFIG.Write_Width_B          {21} \
    CONFIG.Read_Width_B           {21} \
    CONFIG.Enable_A               {Use_ENA_Pin} \
    CONFIG.Enable_B               {Use_ENB_Pin} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {true} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {true} \
] [get_ips header_v2_input_ram]
generate_target all [get_ips header_v2_input_ram]
puts ">>> IP: header_v2_input_ram created"

# --- Weight ROM A: Dual Port ROM, 256 x 8-bit (even channels) ---
# Same style as rom_channel* in CONV2D project
create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name header_v2_wrom_a -dir ${ip_dir}
set_property -dict [list \
    CONFIG.Memory_Type            {Dual_Port_ROM} \
    CONFIG.Write_Width_A          {8} \
    CONFIG.Write_Depth_A          {256} \
    CONFIG.Read_Width_A           {8} \
    CONFIG.Read_Width_B           {8} \
    CONFIG.Enable_A               {Use_ENA_Pin} \
    CONFIG.Enable_B               {Use_ENB_Pin} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {true} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {true} \
    CONFIG.Load_Init_File         {true} \
    CONFIG.Coe_File               "${script_dir}/header_v2_weight_rom_a.coe" \
] [get_ips header_v2_wrom_a]
generate_target all [get_ips header_v2_wrom_a]
puts ">>> IP: header_v2_wrom_a created"

# --- Weight ROM B: Dual Port ROM, 256 x 8-bit (odd channels) ---
create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name header_v2_wrom_b -dir ${ip_dir}
set_property -dict [list \
    CONFIG.Memory_Type            {Dual_Port_ROM} \
    CONFIG.Write_Width_A          {8} \
    CONFIG.Write_Depth_A          {256} \
    CONFIG.Read_Width_A           {8} \
    CONFIG.Read_Width_B           {8} \
    CONFIG.Enable_A               {Use_ENA_Pin} \
    CONFIG.Enable_B               {Use_ENB_Pin} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {true} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {true} \
    CONFIG.Load_Init_File         {true} \
    CONFIG.Coe_File               "${script_dir}/header_v2_weight_rom_b.coe" \
] [get_ips header_v2_wrom_b]
generate_target all [get_ips header_v2_wrom_b]
puts ">>> IP: header_v2_wrom_b created"

# --- BN Scale ROM: Distributed ROM, 16 x 16-bit ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name header_v2_bn_scale -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {16} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/header_v2_bn_scale.coe" \
] [get_ips header_v2_bn_scale]
generate_target all [get_ips header_v2_bn_scale]
puts ">>> IP: header_v2_bn_scale created"

# --- BN Bias ROM: Distributed ROM, 16 x 16-bit ---
create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
    -module_name header_v2_bn_bias -dir ${ip_dir}
set_property -dict [list \
    CONFIG.depth          {16} \
    CONFIG.data_width     {16} \
    CONFIG.memory_type    {rom} \
    CONFIG.coefficient_file "${script_dir}/header_v2_bn_bias.coe" \
] [get_ips header_v2_bn_bias]
generate_target all [get_ips header_v2_bn_bias]
puts ">>> IP: header_v2_bn_bias created"

# --- Multiplier: 21-bit signed x 8-bit signed, 2-stage pipeline ---
# Same style as conv2d_mult in CONV2D project (no CE)
create_ip -name mult_gen -vendor xilinx.com -library ip -version 12.0 \
    -module_name header_v2_mult -dir ${ip_dir}
set_property -dict [list \
    CONFIG.PortAWidth              {21} \
    CONFIG.PortBWidth              {8} \
    CONFIG.PortAType               {Signed} \
    CONFIG.PortBType               {Signed} \
    CONFIG.Multiplier_Construction {Use_Mults} \
    CONFIG.OptGoal                 {Speed} \
    CONFIG.PipeStages              {2} \
    CONFIG.OutputWidthHigh         {28} \
    CONFIG.OutputWidthLow          {0} \
] [get_ips header_v2_mult]
generate_target all [get_ips header_v2_mult]
puts ">>> IP: header_v2_mult created"

# --- BN Multiplier: 34-bit signed x 16-bit signed, 4-stage LUT pipeline ---
# Use LUTs (not DSP) for BN mult since DSP budget is for conv mults.
# Pipeline stages = 4 (Vivado optimum for Use_LUTs + Speed Optimized).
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

# ============================================================================
# 3. Add source files
# ============================================================================
add_files -norecurse ${src_dir}/header_conv2d_v2.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_header_conv2d_v2.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_header_conv2d_v2.v]

set_property top header_conv2d_v2 [get_filesets sources_1]
set_property top tb_header_conv2d_v2 [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]

puts ">>> Sources added, log_all_signals enabled."

# ============================================================================
# 4. Copy hex files to sim directory
# ============================================================================
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {header_v2_test_input.hex header_v2_test_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}
puts ">>> Hex files copied to ${sim_dir}"

# ============================================================================
# 5. Run simulation
# ============================================================================
puts ">>> Launching simulation..."
launch_simulation
run 50ms
puts ">>> Simulation complete."
close_sim

# ============================================================================
# 6. Run synthesis
# ============================================================================
puts ">>> Running synthesis..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1
open_run synth_1
puts "============================================================"
puts "  Header Conv2D v2 - Synthesis Utilization"
puts "============================================================"
report_utilization
puts "============================================================"

close_project
puts ">>> All done."
