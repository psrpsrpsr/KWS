# run_kws_system_v3.tcl
# Full system: preprocessor_v3 (power_spectrum via mult IP) + kws_model (bn_mult DSP)
# Usage: vivado -mode batch -source run_kws_system_v3.tcl

set kws_root    "E:/vivado_pj/KWS"
set proj_dir    "${kws_root}/kws_system_v3_impl"
set proj_name   "kws_system_v3_impl"
set src_dir     "${kws_root}/KWS_serial/src"
set tb_dir      "${kws_root}/KWS_serial/tb"
set script_dir  "${kws_root}/KWS_serial/scripts"
set part        "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# =============================================================
# KWS MODEL IPs (same as v2, bn_mult uses DSP)
# =============================================================

# Header IPs
create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name header_v2_input_ram -dir ${ip_dir}
set_property -dict [list \
    CONFIG.Memory_Type {True_Dual_Port_RAM} \
    CONFIG.Write_Width_A {21} CONFIG.Write_Depth_A {4096} \
    CONFIG.Read_Width_A {21} CONFIG.Write_Width_B {21} CONFIG.Read_Width_B {21} \
    CONFIG.Enable_A {Use_ENA_Pin} CONFIG.Enable_B {Use_ENB_Pin} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {true} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {true} \
] [get_ips header_v2_input_ram]
generate_target all [get_ips header_v2_input_ram]

foreach {name depth width coe} {
    header_v2_wrom_a  256 8 header_v2_weight_rom_a.coe
    header_v2_wrom_b  256 8 header_v2_weight_rom_b.coe
} {
    create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
        -module_name $name -dir ${ip_dir}
    set_property -dict [list CONFIG.Memory_Type {Dual_Port_ROM} \
        CONFIG.Write_Width_A $width CONFIG.Write_Depth_A $depth \
        CONFIG.Read_Width_A $width CONFIG.Read_Width_B $width \
        CONFIG.Enable_A {Use_ENA_Pin} CONFIG.Enable_B {Use_ENB_Pin} \
        CONFIG.Register_PortA_Output_of_Memory_Primitives {true} \
        CONFIG.Register_PortB_Output_of_Memory_Primitives {true} \
        CONFIG.Load_Init_File {true} CONFIG.Coe_File "${script_dir}/${coe}"] [get_ips $name]
    generate_target all [get_ips $name]
}

foreach {name depth width coe} {
    header_v2_bn_scale 16 16 header_v2_bn_scale.coe
    header_v2_bn_bias  16 16 header_v2_bn_bias.coe
} {
    create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
        -module_name $name -dir ${ip_dir}
    set_property -dict [list CONFIG.depth $depth CONFIG.data_width $width CONFIG.memory_type {rom} \
        CONFIG.coefficient_file "${script_dir}/${coe}"] [get_ips $name]
    generate_target all [get_ips $name]
}

create_ip -name mult_gen -vendor xilinx.com -library ip -version 12.0 \
    -module_name header_v2_mult -dir ${ip_dir}
set_property -dict [list CONFIG.PortAWidth {21} CONFIG.PortBWidth {8} \
    CONFIG.PortAType {Signed} CONFIG.PortBType {Signed} \
    CONFIG.Multiplier_Construction {Use_Mults} CONFIG.OptGoal {Speed} \
    CONFIG.PipeStages {2}] [get_ips header_v2_mult]
generate_target all [get_ips header_v2_mult]

# Body + Classifier shared IPs
foreach {name depth width coe} {
    conv1x1_weight_rom 2048  8 kws_conv1x1_weight.coe
    conv1x1_bn_scale    128 16 kws_bn_scale.coe
    conv1x1_bn_bias     128 16 kws_bn_bias.coe
    dw_weight_rom      1024  8 body_full_dw_weight.coe
    dw_ssn_scale       1024 16 body_full_ssn_scale.coe
    dw_ssn_bias        1024 16 body_full_ssn_bias.coe
    dw1d_weight_rom    1024  8 body_full_dw1d_weight.coe
    dw1d_bn_scale       256 16 body_full_dw1d_bn_scale.coe
    dw1d_bn_bias        256 16 body_full_dw1d_bn_bias.coe
    sigmoid_lut         256  8 body_full_sigmoid_lut.coe
    pw_weight_rom      4096  8 body_full_pw_weight.coe
    cls_dw5x5_weight_rom 512 8 cls_dw5x5_weights.coe
    cls_fc_weight_rom    512 8 cls_fc_weights.coe
    cls_fc_bias_rom       16 24 cls_fc_bias.coe
} {
    create_ip -name dist_mem_gen -vendor xilinx.com -library ip -version 8.0 \
        -module_name $name -dir ${ip_dir}
    set_property -dict [list CONFIG.depth $depth CONFIG.data_width $width CONFIG.memory_type {rom} \
        CONFIG.coefficient_file "${script_dir}/${coe}"] [get_ips $name]
    generate_target all [get_ips $name]
}

# BN multiplier (DSP mode — key optimization)
create_ip -name mult_gen -vendor xilinx.com -library ip -version 12.0 \
    -module_name bn_mult -dir ${ip_dir}
set_property -dict [list CONFIG.PortAWidth {34} CONFIG.PortBWidth {16} \
    CONFIG.PortAType {Signed} CONFIG.PortBType {Signed} \
    CONFIG.Multiplier_Construction {Use_Mults} CONFIG.OptGoal {Speed} \
    CONFIG.PipeStages {4}] [get_ips bn_mult]
generate_target all [get_ips bn_mult]

# BRAMs
create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name res_aux_bram -dir ${ip_dir}
set_property -dict [list CONFIG.Memory_Type {Simple_Dual_Port_RAM} \
    CONFIG.Write_Width_A {24} CONFIG.Write_Depth_A {16384} CONFIG.Read_Width_B {24} \
    CONFIG.Enable_A {Use_ENA_Pin} CONFIG.Enable_B {Use_ENB_Pin} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {false}] [get_ips res_aux_bram]
generate_target all [get_ips res_aux_bram]

# res_aux_bram_small removed — not used by dual-engine (_rt) modules

create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name body_fmap_bram -dir ${ip_dir}
set_property -dict [list CONFIG.Memory_Type {True_Dual_Port_RAM} \
    CONFIG.Write_Width_A {24} CONFIG.Write_Depth_A {32768} CONFIG.Read_Width_A {24} \
    CONFIG.Write_Width_B {24} CONFIG.Read_Width_B {24} \
    CONFIG.Enable_A {Use_ENA_Pin} CONFIG.Enable_B {Use_ENB_Pin} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {false} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {false}] [get_ips body_fmap_bram]
generate_target all [get_ips body_fmap_bram]

# =============================================================
# NEW: Power spectrum squaring multiplier IP
# 26-bit signed x 26-bit signed -> 52-bit, Use_Mults (DSP), 6-cycle pipeline
# =============================================================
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

puts ">>> All IPs created."

# =============================================================
# PREPROCESSOR IPs (from existing projects, NO CORDIC)
# =============================================================
set preproc_ips {
    {E:/vivado_pj/KWS/reflect_padding/reflect_padding.srcs/sources_1/ip/audio_data_ram_16512_16bit/audio_data_ram_16512_16bit.xci}
    {E:/vivado_pj/KWS/hamming_window/hamming_window.srcs/sources_1/ip/hamming_window_rom/hamming_window_rom.xci}
    {E:/vivado_pj/KWS/hamming_window/hamming_window.srcs/sources_1/ip/mutiply_hamming_window/mutiply_hamming_window.xci}
    {E:/vivado_pj/KWS/fft512_Useip/fft512_Useip.srcs/sources_1/ip/fft512/fft512.xci}
    {E:/vivado_pj/KWS/mel_fliter/mel_fliter.srcs/sources_1/ip/mult_gen_0/mult_gen_0.xci}
    {E:/vivado_pj/KWS/mel_fliter/mel_fliter.srcs/sources_1/ip/mel_rom/mel_rom.xci}
}

foreach xci_path $preproc_ips {
    if {[file exists $xci_path]} {
        puts ">>> Importing IP: $xci_path"
        import_ip $xci_path
    } else {
        puts "WARNING: IP not found: $xci_path"
    }
}
foreach ip_name {audio_data_ram_16512_16bit hamming_window_rom mutiply_hamming_window fft512 mult_gen_0 mel_rom} {
    if {[llength [get_ips $ip_name]] > 0} { generate_target all [get_ips $ip_name] }
}
puts ">>> Preprocessor IPs imported (NO CORDIC — replaced by power_sq_mult)."

# =============================================================
# RTL SOURCES
# =============================================================
add_files -norecurse \
    ${src_dir}/kws_system_top_v3.v \
    ${src_dir}/preprocessor_v3.v \
    ${src_dir}/power_spectrum_v2.v \
    ${src_dir}/preproc_to_kws_bridge_v3.v \
    ${kws_root}/Logarithmic_Transformation/axis_log2.v \
    ${src_dir}/kws_top.v \
    ${src_dir}/header_conv2d_v2.v \
    ${src_dir}/body_engine_full.v \
    ${src_dir}/conv1x1_serial.v \
    ${src_dir}/bcresblock_engine_rt.v \
    ${src_dir}/conv1x1_serial_rt.v \
    ${src_dir}/dw_conv2d_3x1_serial_rt.v \
    ${src_dir}/avg_pool_freq_rt.v \
    ${src_dir}/dw_conv1d_1x3_silu_rt.v \
    ${src_dir}/pw_conv1x1_core_rt.v \
    ${src_dir}/residual_add_relu_rt.v \
    ${src_dir}/stream_fork.v \
    ${src_dir}/axis_fifo_bram.v \
    ${src_dir}/classifier.v \
    ${src_dir}/dw_conv2d_5x5.v \
    ${src_dir}/global_avg_pool_w.v \
    ${src_dir}/conv1x1_bias.v

add_files -norecurse \
    E:/vivado_pj/TEST_UNTIL_FFT/until_fft_top.v \
    ${kws_root}/reflect_padding/reflect_padding.srcs/sources_1/new/reflect_paddding.v \
    ${kws_root}/hamming_window/hamming_window.srcs/sources_1/new/hamming_window_top.v \
    ${kws_root}/fft512_Useip/fft512_Useip.srcs/sources_1/new/fft_top.v \
    ${kws_root}/mel_fliter/mel_filter_bank_top.v

add_files -fileset sim_1 -norecurse ${tb_dir}/tb_kws_system_v3.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_kws_system_v3.v]

set_property top kws_system_top_v3 [get_filesets sources_1]
set_property top tb_kws_system_v3  [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]

# Copy test vectors
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {system_audio_input.hex system_expected_logits.hex} {
    if {[file exists "${script_dir}/${f}"]} {
        file copy -force "${script_dir}/${f}" "${sim_dir}/"
    }
}

# =============================================================
# IP OOC SYNTHESIS + TOP SYNTHESIS + IMPLEMENTATION
# =============================================================
puts ">>> Synthesizing IPs..."
set ip_runs {}
foreach ip [get_ips] {
    set r [get_runs "${ip}_synth_1" -quiet]
    if {$r ne ""} { lappend ip_runs $r }
}
if {[llength $ip_runs] > 0} {
    launch_runs $ip_runs -jobs 4
    foreach r $ip_runs { wait_on_run $r }
}

puts ">>> Running top synthesis..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1
open_run synth_1
report_utilization -hierarchical -file "${proj_dir}/v3_hier_util.rpt"
report_utilization -file "${proj_dir}/v3_synth_util.rpt"
puts ">>> Synthesis utilization:"
report_utilization
close_design

puts ">>> Running implementation..."
launch_runs impl_1 -jobs 4
wait_on_run impl_1
open_run impl_1
report_utilization -file "${proj_dir}/v3_impl_util.rpt"
report_timing_summary -file "${proj_dir}/v3_timing.rpt"
puts ">>> Implementation utilization:"
report_utilization

close_project
puts ">>> V3 build complete. Check ${proj_dir}/ for reports."
