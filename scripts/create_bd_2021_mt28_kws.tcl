# ==============================================================================
# create_bd_2021_mt28_kws.tcl -- isolated MT28EW256 -> KWS board build
# Create Zynq Block Design for KWS deployment on ALINX AC7020
#
# Adds a read-only Micron MT28EW256 (PPI, x16, A[23:0]) audio source on top of
# the signed-off BD:
#   * axi_ic_gp widened 1->2 MI; M01 -> external AXI4-Lite master M_AXI_NORFLASH
#   * norflash_reader instantiated in the wrapper (per impl_guide §11.3: custom
#     RTL must live in the wrapper, NOT as a BD module-ref); its S_AXI_LITE is
#     driven by M_AXI_NORFLASH, mapped at 0x40410000/64K.
#   * flash_a[23:0]/dq/ce_n/oe_n/we_n/rst_n/wp_n/byte_n exposed as wrapper
#     top ports (pins in constraints/mt28ew256_kws_read.xdc).  MT28 RFU pins
#     A24/A25/A26 are not exported or driven.
#   The DMA + kws_system_top_v3 datapath is BYTE-IDENTICAL (sign-off preserved).
#   Builds into a SEPARATE project dir so the original kws_bd_2021 stays intact.
#
# Architecture:
#   PS (ARM) --AXI-HP--> AXI DMA --M_AXIS_MM2S--> kws_system_top_v3
#                                 <--S_AXIS_S2MM--
#   PS GP0 --> axi_ic_gp --M00--> DMA ctrl ; --M01--> M_AXI_NORFLASH --> norflash_reader
#   PS UART1 (MIO48/49) for console output ; PS FCLK_CLK0 = 100 MHz
#
# Output: project kws_bd_2021_mt28_kws, top kws_mt28_top_wrapper,
#         XSA hw_export/kws_mt28_kws.xsa.
# Usage: vivado -mode batch -source create_bd_2021_mt28_kws.tcl
# ==============================================================================

set kws_root   "E:/vivado_pj/KWS"
set proj_dir   "${kws_root}/kws_bd_2021_mt28_kws"
set proj_name  "kws_bd_2021_mt28_kws"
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

# These vendored XCI files are intentionally kept in Vivado 2019.2 format for
# the RTL/xsim flow.  Vivado 2021.1 imports them into this project as LOCKED;
# generating targets before upgrading can leave only an uncustomized shell and
# later fail OOC synthesis with "module not found".  Upgrade only the imported
# project-local copies -- never rewrite KWS_serial/ip in place.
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
    ${src_dir}/conv1x1_bias.v \
    ${src_dir}/norflash_reader.v

add_files -norecurse \
    E:/vivado_pj/KWS/KWS_serial/src/preproc/until_fft_top.v \
    ${kws_root}/KWS_serial/src/preproc/reflect_paddding.v \
    ${kws_root}/KWS_serial/src/preproc/hamming_window_top.v \
    ${kws_root}/KWS_serial/src/preproc/fft_top.v \
    ${kws_root}/KWS_serial/src/preproc/mel_filter_bank_top.v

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
] [get_bd_cells ps7]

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

# --- NORFLASH: external AXI4-Lite MASTER port. The BD masters transactions out
#     to the off-BD norflash_reader slave (instantiated in the wrapper).
#     64K aperture -> ADDR_WIDTH 16. ---
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 M_AXI_NORFLASH
set_property -dict [list CONFIG.PROTOCOL {AXI4LITE} CONFIG.DATA_WIDTH {32} \
    CONFIG.ADDR_WIDTH {16}] [get_bd_intf_ports M_AXI_NORFLASH]

# --- 3e. AXI Interconnect for DMA control port (2 MI: M00=DMA, M01=norflash) ---
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_ic_gp
set_property CONFIG.NUM_MI {2} [get_bd_cells axi_ic_gp]

# --- 3f. AXI Interconnect for DMA data port (HP) ---
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_ic_hp
set_property CONFIG.NUM_SI {2} [get_bd_cells axi_ic_hp]
set_property CONFIG.NUM_MI {1} [get_bd_cells axi_ic_hp]

# --- 3g. Processor System Reset ---
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_100M

# --- 3h. Concat for interrupts ---
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 xlconcat_0
set_property CONFIG.NUM_PORTS {2} [get_bd_cells xlconcat_0]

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
    [get_bd_pins axi_ic_gp/M01_ACLK] \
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
    [get_bd_pins axi_ic_gp/M01_ARESETN] \
    [get_bd_pins axi_ic_hp/ARESETN] \
    [get_bd_pins axi_ic_hp/S00_ARESETN] \
    [get_bd_pins axi_ic_hp/S01_ARESETN] \
    [get_bd_pins axi_ic_hp/M00_ARESETN]

connect_bd_net [get_bd_pins rst_100M/peripheral_aresetn] [get_bd_ports pl_resetn]

# --- AXI GP: PS → DMA control ---
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins axi_ic_gp/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ic_gp/M00_AXI] [get_bd_intf_pins axi_dma_0/S_AXI_LITE]
# --- AXI GP: PS → norflash_reader control (M01 → external port, wired in wrapper) ---
connect_bd_intf_net [get_bd_intf_pins axi_ic_gp/M01_AXI] [get_bd_intf_ports M_AXI_NORFLASH]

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
# --- norflash AXI-Lite @ 0x40410000 / 64K (external master port).
#     NOTE(M5-VALIDATE): IPI external-master address-segment naming is tool-version
#     sensitive. We assign to whatever segment the external port exposes. If none is
#     auto-created, assign 0x40410000/64K in the Address Editor, OR convert
#     M_AXI_NORFLASH to an external SLAVE-mode port (which assign_bd_address maps
#     like an internal slave). ---
set _nf_segs [get_bd_addr_segs -of_objects [get_bd_intf_ports M_AXI_NORFLASH]]
if {[llength $_nf_segs] > 0} {
    # Path 1: external port exposes a segment -> assign it.
    assign_bd_address -offset 0x40410000 -range 64K [lindex $_nf_segs 0]
    puts ">>> norflash mapped at 0x40410000/64K (seg [lindex $_nf_segs 0])"
} elseif {![catch {
            # Path 2: explicitly create the master->external segment.
            create_bd_addr_seg -range 64K -offset 0x40410000 \
                [get_bd_addr_spaces ps7/Data] \
                [get_bd_addr_segs M_AXI_NORFLASH/Reg] SEG_norflash
         } _emsg]} {
    puts ">>> norflash mapped at 0x40410000/64K (explicit create_bd_addr_seg)"
} else {
    error "FATAL: cannot map M_AXI_NORFLASH at 0x40410000/64K: $_emsg"
}

# Software fixes NORFLASH_BASE at 0x40410000.  OFFSET belongs to the mapping
# segment under ps7/Data; the external slave segment itself has no OFFSET.
# ps7/Data also contains the DMA segment, so select only the NOR mapping by
# its generated (or explicit-fallback) name and require exactly one match.
set _nf_spaces [get_bd_addr_spaces -quiet ps7/Data]
if {[llength $_nf_spaces] != 1} {
    error "FATAL: expected PS address space ps7/Data, got [llength $_nf_spaces] matches"
}
set _nf_mapped {}
foreach _seg [get_bd_addr_segs -quiet -of_objects [lindex $_nf_spaces 0]] {
    set _seg_name [get_property NAME $_seg]
    if {[string match "*M_AXI_NORFLASH*" $_seg_name] ||
        $_seg_name eq "SEG_norflash"} {
        lappend _nf_mapped $_seg
    }
}
if {[llength $_nf_mapped] != 1} {
    error "FATAL: expected exactly one NOR mapping in ps7/Data, got [llength $_nf_mapped]"
}
set _nf_map [lindex $_nf_mapped 0]
set _nf_offset [get_property OFFSET $_nf_map]
set _nf_range  [get_property RANGE  $_nf_map]
if {[catch {set _nf_offset_num [expr {wide($_nf_offset)}]}] ||
    $_nf_offset_num != 0x40410000} {
    error "FATAL: M_AXI_NORFLASH offset is '$_nf_offset', expected 0x40410000"
}
if {[catch {set _nf_range_num [expr {wide($_nf_range)}]}] ||
    $_nf_range_num != 0x00010000} {
    error "FATAL: M_AXI_NORFLASH range is '$_nf_range', expected 64K"
}
puts ">>> Address assertion PASS: $_nf_map OFFSET=$_nf_offset RANGE=$_nf_range"

# ==============================================================================
# 6. Validate, Generate, Synthesize, Implement, Bitstream
# ==============================================================================
validate_bd_design
save_bd_design

# Create standard BD wrapper first (for reference)
make_wrapper -files [get_files ${proj_dir}/${proj_name}.srcs/sources_1/bd/kws_bd/kws_bd.bd] -top

# Create custom top-level wrapper that connects BD + KWS
set wrapper_file "${proj_dir}/kws_mt28_top_wrapper.v"
set fp [open $wrapper_file w]
puts $fp {`timescale 1ns / 1ps
module kws_mt28_top_wrapper (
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
    // --- MT28EW256 PPI bus; x16 word address A[23:0], RFU pins left NC ---
    output [23:0] flash_a,
    input  [15:0] flash_dq,
    output        flash_ce_n,
    output        flash_oe_n,
    output        flash_we_n,
    output        flash_rst_n,
    output        flash_wp_n,
    output        flash_byte_n
);

    // BD outputs
    wire        pl_clk;
    wire        pl_resetn;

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

    // BD M_AXI_NORFLASH (AXI4-Lite master) <-> norflash_reader S_AXI_LITE
    wire [31:0] nf_awaddr;  wire nf_awvalid, nf_awready;
    wire [31:0] nf_wdata;   wire [3:0] nf_wstrb; wire nf_wvalid, nf_wready;
    wire [1:0]  nf_bresp;   wire nf_bvalid, nf_bready;
    wire [31:0] nf_araddr;  wire nf_arvalid, nf_arready;
    wire [31:0] nf_rdata;   wire [1:0] nf_rresp; wire nf_rvalid, nf_rready;
    wire [2:0]  nf_awprot, nf_arprot;  // driven by interconnect; unused by slave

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
        // Logit input → DMA S2MM (32-bit sign-extended)
        .S_AXIS_LOGIT_tdata  (logit_tdata_32),
        .S_AXIS_LOGIT_tvalid (logit_tvalid),
        .S_AXIS_LOGIT_tready (logit_tready),
        .S_AXIS_LOGIT_tlast  (logit_tlast),
        .S_AXIS_LOGIT_tkeep  (4'b1111),
        // AXI4-Lite master out to off-BD norflash_reader
        .M_AXI_NORFLASH_awaddr  (nf_awaddr),
        .M_AXI_NORFLASH_awprot  (nf_awprot),
        .M_AXI_NORFLASH_awvalid (nf_awvalid),
        .M_AXI_NORFLASH_awready (nf_awready),
        .M_AXI_NORFLASH_wdata   (nf_wdata),
        .M_AXI_NORFLASH_wstrb   (nf_wstrb),
        .M_AXI_NORFLASH_wvalid  (nf_wvalid),
        .M_AXI_NORFLASH_wready  (nf_wready),
        .M_AXI_NORFLASH_bresp   (nf_bresp),
        .M_AXI_NORFLASH_bvalid  (nf_bvalid),
        .M_AXI_NORFLASH_bready  (nf_bready),
        .M_AXI_NORFLASH_araddr  (nf_araddr),
        .M_AXI_NORFLASH_arprot  (nf_arprot),
        .M_AXI_NORFLASH_arvalid (nf_arvalid),
        .M_AXI_NORFLASH_arready (nf_arready),
        .M_AXI_NORFLASH_rdata   (nf_rdata),
        .M_AXI_NORFLASH_rresp   (nf_rresp),
        .M_AXI_NORFLASH_rvalid  (nf_rvalid),
        .M_AXI_NORFLASH_rready  (nf_rready)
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

    // Read-only parallel-NOR (PPI) controller: AXI-Lite slave fed by BD M_AXI_NORFLASH;
    // flash bus goes straight to wrapper top-level ports (never enters the BD).
    norflash_reader #(
        .A_WIDTH     (24),
        .RST_LOW_CYC (16),
        .INIT_CYC    (48)
    ) u_norflash (
        .s_axi_aclk    (pl_clk),
        .s_axi_aresetn (pl_resetn),
        .s_axi_awaddr  (nf_awaddr[4:0]),
        .s_axi_awvalid (nf_awvalid),
        .s_axi_awready (nf_awready),
        .s_axi_wdata   (nf_wdata),
        .s_axi_wstrb   (nf_wstrb),
        .s_axi_wvalid  (nf_wvalid),
        .s_axi_wready  (nf_wready),
        .s_axi_bresp   (nf_bresp),
        .s_axi_bvalid  (nf_bvalid),
        .s_axi_bready  (nf_bready),
        .s_axi_araddr  (nf_araddr[4:0]),
        .s_axi_arvalid (nf_arvalid),
        .s_axi_arready (nf_arready),
        .s_axi_rdata   (nf_rdata),
        .s_axi_rresp   (nf_rresp),
        .s_axi_rvalid  (nf_rvalid),
        .s_axi_rready  (nf_rready),
        .flash_a       (flash_a),
        .flash_dq      (flash_dq),
        .flash_ce_n    (flash_ce_n),
        .flash_oe_n    (flash_oe_n),
        .flash_we_n    (flash_we_n),
        .flash_rst_n   (flash_rst_n),
        .flash_wp_n    (flash_wp_n),
        .flash_byte_n  (flash_byte_n)
    );

endmodule}
close $fp

add_files -norecurse $wrapper_file
update_compile_order -fileset sources_1
set_property top kws_mt28_top_wrapper [get_filesets sources_1]

# --- MT28 KWS-read constraints: 24 address bits, input-only DQ, reset and Pblock.
add_files -fileset constrs_1 -norecurse \
    ${kws_root}/KWS_serial/constraints/mt28ew256_kws_read.xdc

puts ">>> Block Design created and validated."

# --- Staged checkpoint: set env MT28_KWS_BD_ONLY=1 for a fast
#     assemble+validate+address check (stops before the long synth/impl). ---
if {[info exists ::env(MT28_KWS_BD_ONLY)] && $::env(MT28_KWS_BD_ONLY) ne ""} {
    puts ">>> MT28_KWS_BD_ONLY: BD assembled+validated; wrapper+XDC added."
    puts ">>> PS address segments:"
    catch { foreach s [get_bd_addr_segs] { puts "      $s" } }
    puts ">>> Stopping before synth/impl (BD-only check). Re-run without the env var for the full build."
    close_project
    return
}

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
# Enable physical optimization (post-place + post-route): the added norflash
# logic (+188 LUT) + 49 IOBs + M01 port perturb placement at ~90% LUT, stretching
# the model's near-critical route (u_body/.../u_dw1d). phys_opt absorbs it so WNS
# stays >= 0 (default strategy alone lands at ~-0.001 ns). Model RTL is unchanged.
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
puts ">>> Running implementation (with phys_opt)..."
launch_runs impl_1 -jobs 4
wait_on_run impl_1

# Bitstream
puts ">>> Generating bitstream..."
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

# Reports
open_run impl_1
report_utilization -file "${proj_dir}/bd_utilization.rpt"
report_timing_summary -file "${proj_dir}/bd_timing.rpt"
report_drc -file "${proj_dir}/bd_drc.rpt"
puts ">>> Implementation utilization:"
report_utilization

# Fail closed on missing/unparseable paths, negative slack, or DRC errors.
# Only an accepted implemented design may be exported to Vitis.
set _setup_paths [get_timing_paths -quiet -setup -max_paths 1 -nworst 1]
set _hold_paths  [get_timing_paths -quiet -hold  -max_paths 1 -nworst 1]
if {[llength $_setup_paths] != 1 || [llength $_hold_paths] != 1} {
    error "FATAL: unable to obtain MT28 KWS setup/hold timing paths"
}
set wns [get_property SLACK [lindex $_setup_paths 0]]
set whs [get_property SLACK [lindex $_hold_paths 0]]
if {[catch {set _wns_num [expr {double($wns)}]}] ||
    [catch {set _whs_num [expr {double($whs)}]}]} {
    error "FATAL: unable to parse MT28 KWS timing WNS='$wns' WHS='$whs'"
}
if {$_wns_num < 0.0 || $_whs_num < 0.0} {
    error "FATAL: MT28 KWS timing failed: WNS=$wns ns WHS=$whs ns"
}
set _drc_errors [get_drc_violations -quiet -filter {SEVERITY == Error}]
if {[llength $_drc_errors] != 0} {
    error "FATAL: MT28 KWS has [llength $_drc_errors] DRC error(s)"
}
puts ">>> Acceptance PASS: WNS=${wns} ns WHS=${whs} ns, DRC errors=0"

puts ">>> Exporting accepted hardware..."
file mkdir ${proj_dir}/hw_export
write_hw_platform -fixed -include_bit \
    -file ${proj_dir}/hw_export/kws_mt28_kws.xsa

close_project
puts ">>> BD build complete!"
puts ">>> XSA file: ${proj_dir}/hw_export/kws_mt28_kws.xsa"
