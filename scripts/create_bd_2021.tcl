# ==============================================================================
# create_bd.tcl
# Create Zynq Block Design for KWS deployment on ALINX AC7020
#
# Architecture:
#   PS (ARM) --AXI-HP--> AXI DMA --M_AXIS_MM2S--> kws_system_top_v3
#                                 <--S_AXIS_S2MM--
#   PS UART1 (MIO48/49) for console output
#   PS FCLK_CLK0 = 100 MHz
#
# Audio capture path (AN831/WM8731 mic, added on feature/audio_mic_input):
#   PS FCLK_CLK1 ~12.35 MHz -> i2s_mic_rx (in wrapper) -> 2:1 AXIS mux
#   (EMIO GPIO 54 selects mic/logits) -> the SAME axi_dma_0 S2MM -> DDR.
#   Codec config via PS I2C0 on EMIO (wm8731_i2c port + IOBUFs in wrapper).
#   EMIO GPIO map: 54=mux_sel(O) 55=record_en(O) 56=busy(I) 57=overflow(I)
#
# Usage: vivado -mode batch -source create_bd.tcl
# ==============================================================================

set kws_root   "E:/vivado_pj/KWS"
set proj_dir   "${kws_root}/kws_bd_2021"
set proj_name  "kws_bd_2021"
set src_dir    "${kws_root}/KWS_serial/src"
set script_dir "${kws_root}/KWS_serial/scripts"
set part       "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force

# ==============================================================================
# 1. Create all IPs needed by kws_system_top_v3
# ==============================================================================
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}

# --- Header IPs ---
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

# --- Body + Classifier ROMs ---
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

# --- BN multiplier (DSP) ---
create_ip -name mult_gen -vendor xilinx.com -library ip -version 12.0 \
    -module_name bn_mult -dir ${ip_dir}
set_property -dict [list CONFIG.PortAWidth {34} CONFIG.PortBWidth {16} \
    CONFIG.PortAType {Signed} CONFIG.PortBType {Signed} \
    CONFIG.Multiplier_Construction {Use_Mults} CONFIG.OptGoal {Speed} \
    CONFIG.PipeStages {4}] [get_ips bn_mult]
generate_target all [get_ips bn_mult]

# --- BRAMs ---
create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name res_aux_bram -dir ${ip_dir}
set_property -dict [list CONFIG.Memory_Type {Simple_Dual_Port_RAM} \
    CONFIG.Write_Width_A {24} CONFIG.Write_Depth_A {16384} CONFIG.Read_Width_B {24} \
    CONFIG.Enable_A {Use_ENA_Pin} CONFIG.Enable_B {Use_ENB_Pin} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {false}] [get_ips res_aux_bram]
generate_target all [get_ips res_aux_bram]

create_ip -name blk_mem_gen -vendor xilinx.com -library ip -version 8.4 \
    -module_name body_fmap_bram -dir ${ip_dir}
set_property -dict [list CONFIG.Memory_Type {True_Dual_Port_RAM} \
    CONFIG.Write_Width_A {24} CONFIG.Write_Depth_A {32768} CONFIG.Read_Width_A {24} \
    CONFIG.Write_Width_B {24} CONFIG.Read_Width_B {24} \
    CONFIG.Enable_A {Use_ENA_Pin} CONFIG.Enable_B {Use_ENB_Pin} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {false} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {false}] [get_ips body_fmap_bram]
generate_target all [get_ips body_fmap_bram]

# --- Power spectrum multiplier ---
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

# --- Preprocessor IPs (import from existing projects) ---
set preproc_ips {
    {E:/vivado_pj/KWS/KWS_serial/ip/audio_data_ram_16512_16bit/audio_data_ram_16512_16bit.xci}
    {E:/vivado_pj/KWS/KWS_serial/ip/hamming_window_rom/hamming_window_rom.xci}
    {E:/vivado_pj/KWS/KWS_serial/ip/mutiply_hamming_window/mutiply_hamming_window.xci}
    {E:/vivado_pj/KWS/KWS_serial/ip/fft512/fft512.xci}
    {E:/vivado_pj/KWS/KWS_serial/ip/mult_gen_0/mult_gen_0.xci}
    {E:/vivado_pj/KWS/KWS_serial/ip/mel_rom/mel_rom.xci}
}
foreach xci_path $preproc_ips {
    if {[file exists $xci_path]} {
        import_ip $xci_path
    } else {
        puts "WARNING: IP not found: $xci_path"
    }
}

# The vendored .xci in KWS_serial/ip/ were customized with Vivado 2019.2 —
# 2021.1 imports them LOCKED, generate_target then emits uncustomized shells
# and the OOC synth fails with "module not found". Upgrade the project-local
# copies (import_ip already copied them; the repo files stay 2019.2 for xsim).
set locked_ips {}
foreach ip_name {audio_data_ram_16512_16bit hamming_window_rom mutiply_hamming_window fft512 mult_gen_0 mel_rom} {
    if {[llength [get_ips $ip_name]] > 0} {
        if {[get_property IS_LOCKED [get_ips $ip_name]]} {
            lappend locked_ips [get_ips $ip_name]
        }
    }
}
if {[llength $locked_ips] > 0} {
    puts ">>> Upgrading locked imported IPs: $locked_ips"
    upgrade_ip $locked_ips
}

foreach ip_name {audio_data_ram_16512_16bit hamming_window_rom mutiply_hamming_window fft512 mult_gen_0 mel_rom} {
    if {[llength [get_ips $ip_name]] > 0} { generate_target all [get_ips $ip_name] }
}

puts ">>> All IPs created."

# ==============================================================================
# 2. Add RTL Sources
# ==============================================================================
add_files -norecurse \
    ${src_dir}/kws_system_top_v3.v \
    ${src_dir}/preprocessor_v3.v \
    ${src_dir}/power_spectrum_v2.v \
    ${src_dir}/preproc_to_kws_bridge_v3.v \
    ${kws_root}/KWS_serial/src/preproc/axis_log2.v \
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
    E:/vivado_pj/KWS/KWS_serial/src/preproc/until_fft_top.v \
    ${kws_root}/KWS_serial/src/preproc/reflect_paddding.v \
    ${kws_root}/KWS_serial/src/preproc/hamming_window_top.v \
    ${kws_root}/KWS_serial/src/preproc/fft_top.v \
    ${kws_root}/KWS_serial/src/preproc/mel_filter_bank_top.v

# Audio capture (AN831/WM8731 mic path)
add_files -norecurse ${src_dir}/i2s_mic_rx.v
add_files -fileset constrs_1 -norecurse ${kws_root}/KWS_serial/constraints/audio_an831.xdc

update_compile_order -fileset sources_1
puts ">>> RTL sources added."

# ==============================================================================
# 3. Create Block Design
# ==============================================================================
create_bd_design "kws_bd"

# --- 3a. Zynq PS ---
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7

# Configure PS for AC7020 board
set_property -dict [list \
    CONFIG.PCW_PRESET_BANK1_VOLTAGE {LVCMOS 1.8V} \
    CONFIG.PCW_CRYSTAL_PERIPHERAL_FREQMHZ {33.333333} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
    CONFIG.PCW_USE_FABRIC_INTERRUPT {1} \
    CONFIG.PCW_IRQ_F2P_INTR {1} \
    CONFIG.PCW_USE_S_AXI_HP0 {1} \
    CONFIG.PCW_UIPARAM_DDR_PARTNO {MT41K256M16 RE-125} \
    CONFIG.PCW_UIPARAM_DDR_MEMORY_TYPE {DDR 3} \
    CONFIG.PCW_UIPARAM_DDR_FREQ_MHZ {533.333313} \
    CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH {32 Bit} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_0 {0.0} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_1 {0.0} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_2 {0.0} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_3 {0.0} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY0 {0.25} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY1 {0.25} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY2 {0.25} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY3 {0.25} \
    CONFIG.PCW_EN_UART1 {1} \
    CONFIG.PCW_UART1_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_UART1_UART1_IO {MIO 48 .. 49} \
    CONFIG.PCW_UART1_GRP_FULL_ENABLE {0} \
    CONFIG.PCW_UART1_BAUD_RATE {115200} \
    CONFIG.PCW_EN_CLK1_PORT {1} \
    CONFIG.PCW_FPGA1_PERIPHERAL_FREQMHZ {12.288} \
    CONFIG.PCW_FCLK1_PERIPHERAL_CLKSRC {IO PLL} \
    CONFIG.PCW_I2C0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_I2C0_I2C0_IO {EMIO} \
    CONFIG.PCW_GPIO_EMIO_GPIO_ENABLE {1} \
    CONFIG.PCW_GPIO_EMIO_GPIO_IO {4} \
] [get_bd_cells ps7]

# NOTE: FCLK1 actual frequency comes out as 12.345679 MHz (IO PLL cannot hit
# 12.288 exactly). Same as the ALINX AN831 reference design — benign 0.47%
# audio time-scale error. Do NOT add an MMCM to chase 12.288.

# --- 3b. AXI DMA ---
# MM2S: PS→DMA→PL (audio input, 16-bit)
# S2MM: PL→DMA→PS (logit output, 24-bit → use 32-bit aligned)
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 axi_dma_0

set_property -dict [list \
    CONFIG.c_include_sg {0} \
    CONFIG.c_sg_include_stscntrl_strm {0} \
    CONFIG.c_include_mm2s {1} \
    CONFIG.c_include_s2mm {1} \
    CONFIG.c_sg_length_width {23} \
    CONFIG.c_mm2s_burst_size {16} \
    CONFIG.c_s2mm_burst_size {16} \
    CONFIG.c_m_axi_mm2s_data_width {32} \
    CONFIG.c_m_axis_mm2s_tdata_width {16} \
    CONFIG.c_m_axi_s2mm_data_width {32} \
    CONFIG.c_s_axis_s2mm_tdata_width {32} \
] [get_bd_cells axi_dma_0]

# --- 3c. KWS connected outside BD (in wrapper) via external ports ---
# Wrapper does 24→32 sign extension, so logit port is 32-bit (no width converter needed)
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:axis_rtl:1.0 M_AXIS_AUDIO
set_property CONFIG.TDATA_NUM_BYTES 2 [get_bd_intf_ports M_AXIS_AUDIO]

create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:axis_rtl:1.0 S_AXIS_LOGIT
set_property CONFIG.TDATA_NUM_BYTES 4 [get_bd_intf_ports S_AXIS_LOGIT]
set_property CONFIG.HAS_TLAST 1 [get_bd_intf_ports S_AXIS_LOGIT]
set_property CONFIG.HAS_TREADY 1 [get_bd_intf_ports S_AXIS_LOGIT]

# External clock and reset for KWS
create_bd_port -dir O -type clk pl_clk
create_bd_port -dir O -type rst pl_resetn

# --- 3e. AXI Interconnect for DMA control port ---
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_ic_gp
set_property CONFIG.NUM_MI {1} [get_bd_cells axi_ic_gp]

# --- 3f. AXI Interconnect for DMA data port (HP) ---
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_ic_hp
set_property CONFIG.NUM_SI {2} [get_bd_cells axi_ic_hp]
set_property CONFIG.NUM_MI {1} [get_bd_cells axi_ic_hp]

# --- 3g. Processor System Reset ---
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_100M

# --- 3h. Concat for interrupts ---
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 xlconcat_0
set_property CONFIG.NUM_PORTS {2} [get_bd_cells xlconcat_0]

# --- 3i. Audio capture support (AN831/WM8731) ---
# Reset synchronizer for the FCLK1 (~12.35 MHz) audio domain
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_12m

# Clock/reset exported for i2s_mic_rx (instantiated in the wrapper)
create_bd_port -dir O -type clk fclk1_12m
create_bd_port -dir O -type rst pl_resetn_12m

# PS I2C0 (EMIO) to the WM8731 — IOBUFs live in the wrapper
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:iic_rtl:1.0 wm8731_i2c

# EMIO GPIO: 54=mux_sel(O) 55=record_en(O) 56=busy(I) 57=overflow_sticky(I)
create_bd_port -dir O -from 3 -to 0 emio_gpio_o
create_bd_port -dir I -from 3 -to 0 emio_gpio_i

# ==============================================================================
# 4. Connections
# ==============================================================================

# --- Clock and Reset ---
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] \
    [get_bd_pins ps7/M_AXI_GP0_ACLK] \
    [get_bd_pins ps7/S_AXI_HP0_ACLK] \
    [get_bd_pins axi_dma_0/s_axi_lite_aclk] \
    [get_bd_pins axi_dma_0/m_axi_mm2s_aclk] \
    [get_bd_pins axi_dma_0/m_axi_s2mm_aclk] \
    [get_bd_pins axi_ic_gp/ACLK] \
    [get_bd_pins axi_ic_gp/S00_ACLK] \
    [get_bd_pins axi_ic_gp/M00_ACLK] \
    [get_bd_pins axi_ic_hp/ACLK] \
    [get_bd_pins axi_ic_hp/S00_ACLK] \
    [get_bd_pins axi_ic_hp/S01_ACLK] \
    [get_bd_pins axi_ic_hp/M00_ACLK] \
    [get_bd_pins rst_100M/slowest_sync_clk]

# Export clock and reset for KWS (connected in wrapper)
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_ports pl_clk]

connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins rst_100M/ext_reset_in]

connect_bd_net [get_bd_pins rst_100M/peripheral_aresetn] \
    [get_bd_pins axi_dma_0/axi_resetn] \
    [get_bd_pins axi_ic_gp/ARESETN] \
    [get_bd_pins axi_ic_gp/S00_ARESETN] \
    [get_bd_pins axi_ic_gp/M00_ARESETN] \
    [get_bd_pins axi_ic_hp/ARESETN] \
    [get_bd_pins axi_ic_hp/S00_ARESETN] \
    [get_bd_pins axi_ic_hp/S01_ARESETN] \
    [get_bd_pins axi_ic_hp/M00_ARESETN]

connect_bd_net [get_bd_pins rst_100M/peripheral_aresetn] [get_bd_ports pl_resetn]

# --- Audio domain clock/reset + I2C + EMIO GPIO ---
connect_bd_net [get_bd_pins ps7/FCLK_CLK1] \
    [get_bd_pins rst_12m/slowest_sync_clk] \
    [get_bd_ports fclk1_12m]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins rst_12m/ext_reset_in]
connect_bd_net [get_bd_pins rst_12m/peripheral_aresetn] [get_bd_ports pl_resetn_12m]
connect_bd_intf_net [get_bd_intf_pins ps7/IIC_0] [get_bd_intf_ports wm8731_i2c]
connect_bd_net [get_bd_pins ps7/GPIO_O] [get_bd_ports emio_gpio_o]
connect_bd_net [get_bd_ports emio_gpio_i] [get_bd_pins ps7/GPIO_I]

# --- AXI GP: PS → DMA control ---
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins axi_ic_gp/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ic_gp/M00_AXI] [get_bd_intf_pins axi_dma_0/S_AXI_LITE]

# --- AXI HP: DMA data → PS DDR ---
connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXI_MM2S] [get_bd_intf_pins axi_ic_hp/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXI_S2MM] [get_bd_intf_pins axi_ic_hp/S01_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ic_hp/M00_AXI] [get_bd_intf_pins ps7/S_AXI_HP0]

# --- AXI-Stream: DMA MM2S → external port (to KWS in wrapper) ---
connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXIS_MM2S] [get_bd_intf_ports M_AXIS_AUDIO]

# --- AXI-Stream: external logit port (32-bit, sign-extended in wrapper) → DMA S2MM ---
connect_bd_intf_net [get_bd_intf_ports S_AXIS_LOGIT] [get_bd_intf_pins axi_dma_0/S_AXIS_S2MM]

# --- Interrupts ---
connect_bd_net [get_bd_pins axi_dma_0/mm2s_introut] [get_bd_pins xlconcat_0/In0]
connect_bd_net [get_bd_pins axi_dma_0/s2mm_introut] [get_bd_pins xlconcat_0/In1]
connect_bd_net [get_bd_pins xlconcat_0/dout] [get_bd_pins ps7/IRQ_F2P]

# --- DDR and FIXED_IO external ports ---
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR"} [get_bd_cells ps7]

# ==============================================================================
# 5. Address Map
# ==============================================================================
assign_bd_address
set_property offset 0x40400000 [get_bd_addr_segs {ps7/Data/SEG_axi_dma_0_Reg}]
set_property range 64K [get_bd_addr_segs {ps7/Data/SEG_axi_dma_0_Reg}]

# ==============================================================================
# 6. Validate, Generate, Synthesize, Implement, Bitstream
# ==============================================================================
validate_bd_design
save_bd_design

# Create standard BD wrapper first (for reference)
make_wrapper -files [get_files ${proj_dir}/${proj_name}.srcs/sources_1/bd/kws_bd/kws_bd.bd] -top

# Create custom top-level wrapper that connects BD + KWS
set wrapper_file "${proj_dir}/kws_top_wrapper.v"
set fp [open $wrapper_file w]
puts $fp {`timescale 1ns / 1ps
module kws_top_wrapper (
    inout  [14:0] DDR_addr,
    inout  [2:0]  DDR_ba,
    inout         DDR_cas_n,
    inout         DDR_ck_n,
    inout         DDR_ck_p,
    inout         DDR_cke,
    inout         DDR_cs_n,
    inout  [3:0]  DDR_dm,
    inout  [31:0] DDR_dq,
    inout  [3:0]  DDR_dqs_n,
    inout  [3:0]  DDR_dqs_p,
    inout         DDR_odt,
    inout         DDR_ras_n,
    inout         DDR_reset_n,
    inout         DDR_we_n,
    inout         FIXED_IO_ddr_vrn,
    inout         FIXED_IO_ddr_vrp,
    inout  [53:0] FIXED_IO_mio,
    inout         FIXED_IO_ps_clk,
    inout         FIXED_IO_ps_porb,
    inout         FIXED_IO_ps_srstb,
    // AN831 / WM8731 audio module (pins in constraints/audio_an831.xdc)
    inout         wm8731_scl,
    inout         wm8731_sda,
    output        wm8731_bclk,
    output        wm8731_adclrc,
    output        wm8731_daclrc,
    output        wm8731_dacdat,
    input         wm8731_adcdat
);

    // BD outputs
    wire        pl_clk;
    wire        pl_resetn;
    wire        fclk1_12m;      // ~12.35 MHz audio clock (PS FCLK_CLK1)
    wire        pl_resetn_12m;

    // DMA MM2S → KWS audio input (16-bit AXI-Stream)
    wire [15:0] audio_tdata;
    wire        audio_tvalid;
    wire        audio_tready;
    wire        audio_tlast;
    wire [1:0]  audio_tkeep;

    // KWS logit output (24-bit) → sign-extend to 32-bit → BD S2MM
    wire [23:0] logit_tdata_24;
    wire [31:0] logit_tdata_32;
    wire        logit_tvalid;
    wire        logit_tready;
    wire        logit_tlast;

    // Sign-extend 24-bit logit to 32-bit for DMA
    assign logit_tdata_32 = {{8{logit_tdata_24[23]}}, logit_tdata_24};

    // EMIO GPIO: 54=mux_sel(O) 55=record_en(O) 56=busy(I) 57=overflow(I)
    wire [3:0]  emio_gpio_o;
    wire [3:0]  emio_gpio_i;

    // PS I2C0 (EMIO) tri-state breakout to the WM8731
    wire        scl_i, scl_o, scl_t;
    wire        sda_i, sda_o, sda_t;

    // Mic capture stream from i2s_mic_rx (instantiated below)
    wire [31:0] mic_tdata;
    wire        mic_tvalid, mic_tready, mic_tlast;
    wire        mic_busy, mic_ovf;
    wire        lrclk_int;

    // 2:1 AXIS mux into the single DMA S2MM channel: logits (default) or
    // mic samples during record. sel is quasi-static — software only flips
    // it while both streams are idle (see kws_audio_main.c).
    wire        sel_mic = emio_gpio_o[0];
    wire [31:0] s2mm_tdata  = sel_mic ? mic_tdata  : logit_tdata_32;
    wire        s2mm_tvalid = sel_mic ? mic_tvalid : logit_tvalid;
    wire        s2mm_tlast  = sel_mic ? mic_tlast  : logit_tlast;
    wire        s2mm_tready;
    assign logit_tready = s2mm_tready & ~sel_mic;
    assign mic_tready   = s2mm_tready &  sel_mic;

    // Block Design instance
    kws_bd u_bd (
        .DDR_addr          (DDR_addr),
        .DDR_ba            (DDR_ba),
        .DDR_cas_n         (DDR_cas_n),
        .DDR_ck_n          (DDR_ck_n),
        .DDR_ck_p          (DDR_ck_p),
        .DDR_cke           (DDR_cke),
        .DDR_cs_n          (DDR_cs_n),
        .DDR_dm            (DDR_dm),
        .DDR_dq            (DDR_dq),
        .DDR_dqs_n         (DDR_dqs_n),
        .DDR_dqs_p         (DDR_dqs_p),
        .DDR_odt           (DDR_odt),
        .DDR_ras_n         (DDR_ras_n),
        .DDR_reset_n       (DDR_reset_n),
        .DDR_we_n          (DDR_we_n),
        .FIXED_IO_ddr_vrn  (FIXED_IO_ddr_vrn),
        .FIXED_IO_ddr_vrp  (FIXED_IO_ddr_vrp),
        .FIXED_IO_mio      (FIXED_IO_mio),
        .FIXED_IO_ps_clk   (FIXED_IO_ps_clk),
        .FIXED_IO_ps_porb  (FIXED_IO_ps_porb),
        .FIXED_IO_ps_srstb (FIXED_IO_ps_srstb),
        // Clock and reset
        .pl_clk            (pl_clk),
        .pl_resetn         (pl_resetn),
        // DMA MM2S → audio output
        .M_AXIS_AUDIO_tdata  (audio_tdata),
        .M_AXIS_AUDIO_tvalid (audio_tvalid),
        .M_AXIS_AUDIO_tready (audio_tready),
        .M_AXIS_AUDIO_tlast  (audio_tlast),
        .M_AXIS_AUDIO_tkeep  (audio_tkeep),
        // S2MM input via mux: logits (default) or mic samples
        .S_AXIS_LOGIT_tdata  (s2mm_tdata),
        .S_AXIS_LOGIT_tvalid (s2mm_tvalid),
        .S_AXIS_LOGIT_tready (s2mm_tready),
        .S_AXIS_LOGIT_tlast  (s2mm_tlast),
        .S_AXIS_LOGIT_tkeep  (4'b1111),
        // Audio capture support
        .fclk1_12m           (fclk1_12m),
        .pl_resetn_12m       (pl_resetn_12m),
        .emio_gpio_o         (emio_gpio_o),
        .emio_gpio_i         (emio_gpio_i),
        .wm8731_i2c_scl_i    (scl_i),
        .wm8731_i2c_scl_o    (scl_o),
        .wm8731_i2c_scl_t    (scl_t),
        .wm8731_i2c_sda_i    (sda_i),
        .wm8731_i2c_sda_o    (sda_o),
        .wm8731_i2c_sda_t    (sda_t)
    );

    // KWS system (audio in → logit out)
    kws_system_top_v3 u_kws (
        .aclk               (pl_clk),
        .aresetn             (pl_resetn),
        // Audio input from DMA
        .s_axis_audio_tdata  (audio_tdata),
        .s_axis_audio_tvalid (audio_tvalid),
        .s_axis_audio_tready (audio_tready),
        .s_axis_audio_tlast  (audio_tlast),
        // Logit output (24-bit from KWS)
        .m_axis_logit_tdata  (logit_tdata_24),
        .m_axis_logit_tvalid (logit_tvalid),
        .m_axis_logit_tready (logit_tready),
        .m_axis_logit_tlast  (logit_tlast)
    );

    // I2C pads (custom wrapper replaces make_wrapper, so IOBUFs by hand)
    IOBUF u_iobuf_scl (.I(scl_o), .T(scl_t), .O(scl_i), .IO(wm8731_scl));
    IOBUF u_iobuf_sda (.I(sda_o), .T(sda_t), .O(sda_i), .IO(wm8731_sda));

    // I2S mic receiver. BURST_WORDS must equal REC_WORDS in
    // vitis_app/kws_audio_main.c (S2MM simple transfer ends on its tlast).
    i2s_mic_rx #(.BURST_WORDS(192000)) u_i2s_mic (
        .clk_12m         (fclk1_12m),
        .rstn_12m        (pl_resetn_12m),
        .i2s_bclk        (wm8731_bclk),
        .i2s_lrclk       (lrclk_int),
        .i2s_adcdat      (wm8731_adcdat),
        .record_en       (emio_gpio_o[1]),
        .busy            (mic_busy),
        .overflow_sticky (mic_ovf),
        .m_axis_aclk     (pl_clk),
        .m_axis_aresetn  (pl_resetn),
        .m_axis_tdata    (mic_tdata),
        .m_axis_tvalid   (mic_tvalid),
        .m_axis_tready   (mic_tready),
        .m_axis_tlast    (mic_tlast)
    );

    assign wm8731_adclrc = lrclk_int;
    assign wm8731_daclrc = lrclk_int;   // tied to the same LRCK, like the ALINX reference
    assign wm8731_dacdat = 1'b0;        // playback unused
    // GPIO_I map: bit3=ovf(pin57) bit2=busy(pin56) — matches the software
    // defines — plus fabric debug sniffs on the input path of the two
    // output pins: bit1=s2mm_tready(pin55 RO) bit0=sel_mic(pin54 RO).
    assign emio_gpio_i   = {mic_ovf, mic_busy, s2mm_tready, sel_mic};

endmodule}
close $fp

add_files -norecurse $wrapper_file
update_compile_order -fileset sources_1
set_property top kws_top_wrapper [get_filesets sources_1]

puts ">>> Block Design created and validated."

# Generate all targets for BD (including synthesis for BD-internal IPs)
generate_target all [get_files kws_bd.bd]
# Export simulation/synthesis for BD
export_ip_user_files -of_objects [get_files kws_bd.bd] -no_script -sync -force -quiet
# Create OOC runs for BD wrapper IPs
create_ip_run [get_files kws_bd.bd]
puts ">>> BD targets generated."

puts ">>> Next: run synthesis + implementation + bitstream generation."

# Synthesis — use -jobs 4, Vivado auto-handles BD IP OOC
puts ">>> Running synthesis (includes BD IP OOC)..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1

# Implementation
puts ">>> Running implementation..."
launch_runs impl_1 -jobs 4
wait_on_run impl_1

# Bitstream
puts ">>> Generating bitstream..."
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

# Export hardware (for Vitis)
puts ">>> Exporting hardware..."
file mkdir ${proj_dir}/hw_export
write_hw_platform -fixed -include_bit \
    -file ${proj_dir}/hw_export/kws_bd_wrapper.xsa

# Reports
open_run impl_1
report_utilization -file "${proj_dir}/bd_utilization.rpt"
report_timing_summary -file "${proj_dir}/bd_timing.rpt"
puts ">>> Implementation utilization:"
report_utilization

set rpt [report_timing_summary -return_string -no_header]
if {[regexp {\n\s+([\-\.0-9]+)\s+([\-\.0-9]+)\s+\d+\s+\d+\s+([\-\.0-9]+)} $rpt -> wns tns whs]} {
    puts ">>> BD Timing: WNS=${wns} ns, WHS=${whs} ns"
}

close_project
puts ">>> BD build complete!"
puts ">>> XSA file: ${proj_dir}/hw_export/kws_bd_wrapper.xsa"
