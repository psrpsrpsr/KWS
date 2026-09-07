# =============================================================================
# create_bd_2021_mt28.tcl -- Micron MT28EW256 standalone board-test/provision BD
#
# This build is isolated from the legacy TJ28 provisioning project and from the
# KWS deployment project.  Select one of two independent outputs with MT28_MODE:
#
#   MT28_MODE=test       -> mt28_test_bd_2021
#                           destructive address window: sector 1 only
#   MT28_MODE=provision  -> mt28_provision_bd_2021
#                           destructive address window: sectors 1..8
#
# Both modes use the MT28-specific controller and the same physical interface:
#   * x16 data through 16 IOBUFs
#   * 24-bit x16 WORD address A[23:0]
#   * RY/BY# is not routed (RYBY_PRESENT=0; DQ polling is mandatory)
#   * PS7 GP0 -> AXI4-Lite @ 0x40410000/64K
#
# Usage from a Vivado 2021.1 command shell:
#   set MT28_MODE=test
#   vivado -mode batch -source create_bd_2021_mt28.tcl
#
#   set MT28_MODE=provision
#   vivado -mode batch -source create_bd_2021_mt28.tcl
#
# Optional: MT28_BD_ONLY=1 stops after BD validation and wrapper/XDC assembly.
# =============================================================================

set kws_root  "E:/vivado_pj/KWS"
set src_dir   "${kws_root}/KWS_serial/src"
set part      "xc7z020clg400-2"

set mt28_mode "test"
if {[info exists ::env(MT28_MODE)] && $::env(MT28_MODE) ne ""} {
    set mt28_mode [string tolower $::env(MT28_MODE)]
}
if {$mt28_mode ni {test provision}} {
    puts "ERROR: MT28_MODE must be exactly 'test' or 'provision' (got '$mt28_mode')."
    exit 1
}

if {$mt28_mode eq "test"} {
    set proj_name       "mt28_test_bd_2021"
    set top_name        "mt28_test_top_wrapper"
    set last_sector_hex "01"
} else {
    set proj_name       "mt28_provision_bd_2021"
    set top_name        "mt28_provision_top_wrapper"
    set last_sector_hex "08"
}
set proj_dir "${kws_root}/${proj_name}"
set xsa_file "${proj_dir}/hw_export/mt28_${mt28_mode}_wrapper.xsa"

puts ">>> MT28_MODE=${mt28_mode}"
puts ">>> Project: ${proj_dir}"
puts ">>> Hardware destructive window: sector 1..${last_sector_hex}"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force

# Vivado 2021.1 on this host can require one catalog IP to initialize the IPI
# bus-definition infrastructure before create_bd_design.  Create a throwaway
# reset IP, then remove it after the BD exists.
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}
create_ip -name proc_sys_reset -vendor xilinx.com -library ip -version 5.0 \
    -module_name ip_infra_init -dir ${ip_dir}
generate_target all [get_ips ip_infra_init]

# Only the MT28 controller is authored RTL in this standalone design.
add_files -norecurse ${src_dir}/norflash_mt28ew256_test_ctrl.v
update_compile_order -fileset sources_1

# =============================================================================
# Block design: PS7 GP0 -> AXI interconnect -> external AXI4-Lite master.
# =============================================================================
create_bd_design "mt28_bd"
catch { remove_files [get_files -quiet *ip_infra_init.xci] }
catch { file delete -force ${ip_dir}/ip_infra_init }

create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7
set_property -dict [list \
    CONFIG.PCW_PRESET_BANK1_VOLTAGE {LVCMOS 1.8V} \
    CONFIG.PCW_CRYSTAL_PERIPHERAL_FREQMHZ {33.333333} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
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
    CONFIG.PCW_USE_S_AXI_HP0 {0} \
    CONFIG.PCW_USE_FABRIC_INTERRUPT {0} \
    CONFIG.PCW_IRQ_F2P_INTR {0} \
] [get_bd_cells ps7]

create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_ic_mt28
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] \
    [get_bd_cells axi_ic_mt28]

create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_100M

create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 M_AXI_MT28
set_property -dict [list CONFIG.PROTOCOL {AXI4LITE} CONFIG.DATA_WIDTH {32} \
    CONFIG.ADDR_WIDTH {16}] [get_bd_intf_ports M_AXI_MT28]

create_bd_port -dir O -type clk pl_clk
create_bd_port -dir O -type rst pl_resetn
set_property -dict [list \
    CONFIG.FREQ_HZ {100000000} \
    CONFIG.ASSOCIATED_BUSIF {M_AXI_MT28} \
    CONFIG.ASSOCIATED_RESET {pl_resetn}] [get_bd_ports pl_clk]
set_property CONFIG.POLARITY {ACTIVE_LOW} [get_bd_ports pl_resetn]

connect_bd_net [get_bd_pins ps7/FCLK_CLK0] \
    [get_bd_pins ps7/M_AXI_GP0_ACLK] \
    [get_bd_pins axi_ic_mt28/ACLK] \
    [get_bd_pins axi_ic_mt28/S00_ACLK] \
    [get_bd_pins axi_ic_mt28/M00_ACLK] \
    [get_bd_pins rst_100M/slowest_sync_clk]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_ports pl_clk]

connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins rst_100M/ext_reset_in]
connect_bd_net [get_bd_pins rst_100M/peripheral_aresetn] \
    [get_bd_pins axi_ic_mt28/ARESETN] \
    [get_bd_pins axi_ic_mt28/S00_ARESETN] \
    [get_bd_pins axi_ic_mt28/M00_ARESETN]
connect_bd_net [get_bd_pins rst_100M/peripheral_aresetn] [get_bd_ports pl_resetn]

connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] \
    [get_bd_intf_pins axi_ic_mt28/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ic_mt28/M00_AXI] \
    [get_bd_intf_ports M_AXI_MT28]

apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR"} [get_bd_cells ps7]

# AXI address must agree with both MT28 bare-metal applications.
assign_bd_address
set _mt28_segs [get_bd_addr_segs -of_objects [get_bd_intf_ports M_AXI_MT28]]
if {[llength $_mt28_segs] > 0} {
    assign_bd_address -offset 0x40410000 -range 64K [lindex $_mt28_segs 0]
    puts ">>> MT28 controller mapped at 0x40410000/64K."
} elseif {![catch {
            create_bd_addr_seg -range 64K -offset 0x40410000 \
                [get_bd_addr_spaces ps7/Data] \
                [get_bd_addr_segs M_AXI_MT28/Reg] SEG_mt28
         } _mt28_addr_err]} {
    puts ">>> MT28 controller mapped at 0x40410000/64K (explicit segment)."
} else {
    error "FATAL: cannot map M_AXI_MT28 at 0x40410000/64K: $_mt28_addr_err"
}

# A bitstream whose address map differs from the fixed software constant is
# unsafe to ship.  OFFSET belongs to the master's mapping segment under the PS
# address space (/ps7/Data/SEG_M_AXI_MT28_Reg), not to the external slave
# segment M_AXI_MT28/Reg (which has RANGE but deliberately has no OFFSET in
# Vivado 2021.1).  Require the PS Data space to contain exactly this one map.
set _mt28_spaces [get_bd_addr_spaces -quiet ps7/Data]
if {[llength $_mt28_spaces] != 1} {
    error "FATAL: expected PS address space ps7/Data, got [llength $_mt28_spaces] matches"
}
set _mt28_mapped [get_bd_addr_segs -quiet -of_objects [lindex $_mt28_spaces 0]]
if {[llength $_mt28_mapped] != 1} {
    error "FATAL: expected exactly one segment in ps7/Data, got [llength $_mt28_mapped]"
}
set _mt28_map [lindex $_mt28_mapped 0]
set _mt28_name [get_property NAME $_mt28_map]
if {$_mt28_name ne "SEG_M_AXI_MT28_Reg"} {
    error "FATAL: unexpected ps7/Data segment $_mt28_map (NAME=$_mt28_name)"
}
set _mt28_offset [get_property OFFSET $_mt28_map]
set _mt28_range  [get_property RANGE  $_mt28_map]
if {[catch {set _mt28_offset_num [expr {wide($_mt28_offset)}]}] ||
    $_mt28_offset_num != 0x40410000} {
    error "FATAL: M_AXI_MT28 offset is '$_mt28_offset', expected 0x40410000"
}
if {[catch {set _mt28_range_num [expr {wide($_mt28_range)}]}] ||
    $_mt28_range_num != 0x00010000} {
    error "FATAL: M_AXI_MT28 range is '$_mt28_range', expected 64K"
}
puts ">>> Address assertion PASS: $_mt28_map OFFSET=$_mt28_offset RANGE=$_mt28_range"

validate_bd_design
save_bd_design

# =============================================================================
# Custom top: BD + MT28 controller + one IOBUF per DQ bit.
# No RY/BY# top-level port exists by design.
# =============================================================================
make_wrapper -files \
    [get_files ${proj_dir}/${proj_name}.srcs/sources_1/bd/mt28_bd/mt28_bd.bd] -top

set wrapper_file "${proj_dir}/${top_name}.v"
set wrapper_template {`timescale 1ns / 1ps
module @TOP_NAME@ (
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
    output [23:0] flash_a,
    inout  [15:0] flash_dq,
    output        flash_ce_n,
    output        flash_oe_n,
    output        flash_we_n,
    output        flash_rst_n,
    output        flash_wp_n,
    output        flash_byte_n
);
    wire pl_clk;
    wire pl_resetn;

    // Vivado exposes PS GP0 addresses as 32 bits even though the external
    // AXI-Lite aperture is configured as 64K.  The controller decodes [5:0].
    wire [31:0] mt_awaddr;
    wire [2:0]  mt_awprot;
    wire        mt_awvalid;
    wire        mt_awready;
    wire [31:0] mt_wdata;
    wire [3:0]  mt_wstrb;
    wire        mt_wvalid;
    wire        mt_wready;
    wire [1:0]  mt_bresp;
    wire        mt_bvalid;
    wire        mt_bready;
    wire [31:0] mt_araddr;
    wire [2:0]  mt_arprot;
    wire        mt_arvalid;
    wire        mt_arready;
    wire [31:0] mt_rdata;
    wire [1:0]  mt_rresp;
    wire        mt_rvalid;
    wire        mt_rready;

    wire [15:0] flash_dq_i;
    wire [15:0] flash_dq_o;
    wire        flash_dq_t;

    genvar gi;
    generate
        for (gi = 0; gi < 16; gi = gi + 1) begin : g_flash_dq_iobuf
            IOBUF u_iobuf (
                .IO (flash_dq[gi]),
                .I  (flash_dq_o[gi]),
                .O  (flash_dq_i[gi]),
                .T  (flash_dq_t)
            );
        end
    endgenerate

    mt28_bd u_bd (
        .DDR_addr           (DDR_addr),
        .DDR_ba             (DDR_ba),
        .DDR_cas_n          (DDR_cas_n),
        .DDR_ck_n           (DDR_ck_n),
        .DDR_ck_p           (DDR_ck_p),
        .DDR_cke            (DDR_cke),
        .DDR_cs_n           (DDR_cs_n),
        .DDR_dm             (DDR_dm),
        .DDR_dq             (DDR_dq),
        .DDR_dqs_n          (DDR_dqs_n),
        .DDR_dqs_p          (DDR_dqs_p),
        .DDR_odt            (DDR_odt),
        .DDR_ras_n          (DDR_ras_n),
        .DDR_reset_n        (DDR_reset_n),
        .DDR_we_n           (DDR_we_n),
        .FIXED_IO_ddr_vrn   (FIXED_IO_ddr_vrn),
        .FIXED_IO_ddr_vrp   (FIXED_IO_ddr_vrp),
        .FIXED_IO_mio       (FIXED_IO_mio),
        .FIXED_IO_ps_clk    (FIXED_IO_ps_clk),
        .FIXED_IO_ps_porb   (FIXED_IO_ps_porb),
        .FIXED_IO_ps_srstb  (FIXED_IO_ps_srstb),
        .pl_clk             (pl_clk),
        .pl_resetn          (pl_resetn),
        .M_AXI_MT28_awaddr  (mt_awaddr),
        .M_AXI_MT28_awprot  (mt_awprot),
        .M_AXI_MT28_awvalid (mt_awvalid),
        .M_AXI_MT28_awready (mt_awready),
        .M_AXI_MT28_wdata   (mt_wdata),
        .M_AXI_MT28_wstrb   (mt_wstrb),
        .M_AXI_MT28_wvalid  (mt_wvalid),
        .M_AXI_MT28_wready  (mt_wready),
        .M_AXI_MT28_bresp   (mt_bresp),
        .M_AXI_MT28_bvalid  (mt_bvalid),
        .M_AXI_MT28_bready  (mt_bready),
        .M_AXI_MT28_araddr  (mt_araddr),
        .M_AXI_MT28_arprot  (mt_arprot),
        .M_AXI_MT28_arvalid (mt_arvalid),
        .M_AXI_MT28_arready (mt_arready),
        .M_AXI_MT28_rdata   (mt_rdata),
        .M_AXI_MT28_rresp   (mt_rresp),
        .M_AXI_MT28_rvalid  (mt_rvalid),
        .M_AXI_MT28_rready  (mt_rready)
    );

    norflash_mt28ew256_test_ctrl #(
        .A_WIDTH             (24),
        .RYBY_PRESENT        (0),
        .LIMIT_TO_SCRATCH    (1),
        .SCRATCH_SECTOR      (8'h01),
        .LAST_SCRATCH_SECTOR (8'h@LAST_SECTOR@)
    ) u_mt28 (
        .s_axi_aclk     (pl_clk),
        .s_axi_aresetn  (pl_resetn),
        .s_axi_awaddr   (mt_awaddr[5:0]),
        .s_axi_awvalid  (mt_awvalid),
        .s_axi_awready  (mt_awready),
        .s_axi_wdata    (mt_wdata),
        .s_axi_wstrb    (mt_wstrb),
        .s_axi_wvalid   (mt_wvalid),
        .s_axi_wready   (mt_wready),
        .s_axi_bresp    (mt_bresp),
        .s_axi_bvalid   (mt_bvalid),
        .s_axi_bready   (mt_bready),
        .s_axi_araddr   (mt_araddr[5:0]),
        .s_axi_arvalid  (mt_arvalid),
        .s_axi_arready  (mt_arready),
        .s_axi_rdata    (mt_rdata),
        .s_axi_rresp    (mt_rresp),
        .s_axi_rvalid   (mt_rvalid),
        .s_axi_rready   (mt_rready),
        .flash_a        (flash_a),
        .flash_dq_i     (flash_dq_i),
        .flash_dq_o     (flash_dq_o),
        .flash_dq_t     (flash_dq_t),
        .flash_ce_n     (flash_ce_n),
        .flash_oe_n     (flash_oe_n),
        .flash_we_n     (flash_we_n),
        .flash_rst_n    (flash_rst_n),
        .flash_wp_n     (flash_wp_n),
        .flash_byte_n   (flash_byte_n),
        .flash_ryby_n   (1'b1)
    );
endmodule
}

set wrapper_text [string map [list \
    @TOP_NAME@    ${top_name} \
    @LAST_SECTOR@ ${last_sector_hex}] ${wrapper_template}]
set fp [open ${wrapper_file} w]
puts -nonewline $fp ${wrapper_text}
close $fp

add_files -norecurse ${wrapper_file}
update_compile_order -fileset sources_1
set_property top ${top_name} [get_filesets sources_1]

add_files -fileset constrs_1 -norecurse \
    ${kws_root}/KWS_serial/constraints/mt28ew256.xdc

puts ">>> MT28 BD validated; custom wrapper and XDC added."

if {[info exists ::env(MT28_BD_ONLY)] && $::env(MT28_BD_ONLY) ne ""} {
    puts ">>> MT28_BD_ONLY: stopping before synthesis/implementation."
    catch { foreach s [get_bd_addr_segs] { puts "      $s" } }
    close_project
    return
}

# =============================================================================
# Generate the selected mode's independent bitstream and XSA.
# =============================================================================
generate_target all [get_files mt28_bd.bd]
export_ip_user_files -of_objects [get_files mt28_bd.bd] \
    -no_script -sync -force -quiet
create_ip_run [get_files mt28_bd.bd]

puts ">>> Running synthesis (${mt28_mode})..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1

puts ">>> Running implementation (${mt28_mode})..."
launch_runs impl_1 -jobs 4
wait_on_run impl_1

puts ">>> Generating bitstream (${mt28_mode})..."
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

open_run impl_1
report_utilization -file "${proj_dir}/mt28_${mt28_mode}_utilization.rpt"
report_timing_summary -file "${proj_dir}/mt28_${mt28_mode}_timing.rpt"
report_drc -file "${proj_dir}/mt28_${mt28_mode}_drc.rpt"

# Fail before exporting an XSA if timing cannot be proved non-negative or an
# implementation DRC error remains. A generated .bit alone is not acceptance.
set _setup_paths [get_timing_paths -quiet -setup -max_paths 1 -nworst 1]
set _hold_paths  [get_timing_paths -quiet -hold  -max_paths 1 -nworst 1]
if {[llength $_setup_paths] != 1 || [llength $_hold_paths] != 1} {
    error "FATAL: unable to obtain setup/hold timing paths for ${mt28_mode}"
}
set _wns [get_property SLACK [lindex $_setup_paths 0]]
set _whs [get_property SLACK [lindex $_hold_paths 0]]
if {[catch {set _wns_num [expr {double($_wns)}]}] ||
    [catch {set _whs_num [expr {double($_whs)}]}]} {
    error "FATAL: unable to parse timing slack WNS='$_wns' WHS='$_whs'"
}
if {$_wns_num < 0.0 || $_whs_num < 0.0} {
    error "FATAL: timing failed for ${mt28_mode}: WNS=$_wns ns WHS=$_whs ns"
}
set _drc_errors [get_drc_violations -quiet -filter {SEVERITY == Error}]
if {[llength $_drc_errors] != 0} {
    error "FATAL: ${mt28_mode} has [llength $_drc_errors] DRC error(s)"
}
puts ">>> Acceptance PASS: WNS=${_wns} ns WHS=${_whs} ns, DRC errors=0"

file mkdir ${proj_dir}/hw_export
write_hw_platform -fixed -include_bit -file ${xsa_file}

set bit_file "${proj_dir}/${proj_name}.runs/impl_1/${top_name}.bit"
close_project

puts ">>> MT28 ${mt28_mode} hardware build complete."
puts ">>> XSA: ${xsa_file}"
puts ">>> Bit: ${bit_file}"
