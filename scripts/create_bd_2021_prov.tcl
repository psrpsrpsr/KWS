# ==============================================================================
# LEGACY / TJ-ONLY - DO NOT USE WITH Micron MT28EW256ABA1HJS-0SIT.
# This script builds the historical unsafe-for-MT28 writer. For MT28 use
# create_bd_2021_mt28.tcl and doc/mt28ew256_board_provisioning_guide.md.
#
# create_bd_2021_prov.tcl  --  STANDALONE NOR-FLASH PROVISIONING block design
#
# A run-once Vivado 2021.1 BD that writes the KWS audio corpus into the external
# parallel NOR (TJ28FW02GA, x16). It is INTENTIONALLY MINIMAL and ISOLATED:
#   * NO KWS model, NO DMA, NO HP port, NO preprocessor IPs.
#   * PS7 (DDR + UART1 console + FCLK0 100MHz + M_AXI_GP0) -> axi_interconnect
#     -> external AXI4-Lite master M_AXI_PROV -> norflash_writer (in the wrapper).
#   * Bidirectional flash DQ via 16x IOBUF in the wrapper (dq_i/dq_o/dq_t).
#   * flash_ryby_n tied HIGH in the wrapper (CONFIG.use_ryby defaults 0 -> DQ6
#     toggle done-detection; no RY/BY# pin needed). Shares the read-side pinout.
#
# Builds into its OWN project dir (flash_prov_bd_2021) so kws_bd_2021 and
# kws_bd_2021_norflash stay untouched.
#
#   PS GP0 --> axi_ic_prov --M00--> M_AXI_PROV --> norflash_writer @0x40410000/64K
#   PS UART1 (MIO48/49) console ; PS FCLK_CLK0 = 100 MHz
#
# Usage: vivado -mode batch -source create_bd_2021_prov.tcl
#   (env NORFLASH_BD_ONLY=1 -> assemble+validate+address check, skip synth/impl)
#
# ENVIRONMENT NOTE (verified 2026-06-30): on this machine `create_bd_design` in
# `-mode batch` INTERMITTENTLY fails during IP-Integrator init with a mutating
# error: `couldn't read file "<framework>.tcl": No error` (errno 0) on Vivado
# install files that DO exist (busdef/connect_noc/configure_noc/init/mig_utils/
# clkrst/...). This is NOT a script bug (the proven read BD fails the same way) —
# it is Windows antivirus momentarily LOCKING Vivado's framework Tcl files as
# create_bd_design rapid-sources hundreds of them ("No error" = a Windows
# sharing-violation, not a missing file); a different file each run.
# WORKAROUND THAT WORKS: just RE-RUN. Defender caches clean-scan verdicts, so
# after 1-2 attempts the files stop being locked and the build completes (this
# script built OK on attempt 2-3 -> WNS +3.274ns, bit+XSA produced). For a
# one-shot, wrap the invocation in a retry loop (retry on "couldn't read file
# ...No error"). Permanent fix: exclude E:/vivado2021.1 from real-time AV scan.
# ==============================================================================

set kws_root   "E:/vivado_pj/KWS"
set proj_dir   "${kws_root}/flash_prov_bd_2021"
set proj_name  "flash_prov_bd_2021"
set src_dir    "${kws_root}/KWS_serial/src"
set part       "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force

# Initialize the IP-integrator / bus-definition infrastructure BEFORE the first
# create_bd_design. On a fresh project, create_bd_design sources its busdef
# init.tcl (AXIMM/...) via RELATIVE paths that only resolve after a real
# create_ip has loaded the catalog and set up those paths (the read BD gets this
# for free from its many create_ip calls). One throwaway IP does it; removed
# right after create_bd_design.
set ip_dir "${proj_dir}/${proj_name}.srcs/sources_1/ip"
file mkdir ${ip_dir}
create_ip -name proc_sys_reset -vendor xilinx.com -library ip -version 5.0 \
    -module_name ip_infra_init -dir ${ip_dir}
generate_target all [get_ips ip_infra_init]
puts ">>> IP infrastructure initialized."

# ==============================================================================
# 1. RTL source (only the writer; no model IPs)
# ==============================================================================
add_files -norecurse ${src_dir}/norflash_writer.v
update_compile_order -fileset sources_1
puts ">>> RTL source added (norflash_writer.v)."

# ==============================================================================
# 2. Block Design
# ==============================================================================
create_bd_design "prov_bd"

# throwaway init IP no longer needed -> remove so it gets no OOC run
catch { remove_files [get_files -quiet *ip_infra_init.xci] }
catch { file delete -force ${ip_dir}/ip_infra_init }

# --- 2a. Zynq PS (DDR + UART1 console + FCLK0 100MHz; NO HP, NO interrupts) ---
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

# --- 2b. AXI Interconnect: GP0 (AXI3) -> AXI4-Lite (1 SI, 1 MI) ---
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_ic_prov
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] [get_bd_cells axi_ic_prov]

# --- 2c. Processor System Reset ---
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_100M

# --- 2d. External AXI4-Lite MASTER port -> off-BD norflash_writer slave.
#     64K aperture -> ADDR_WIDTH 16 (writer decodes only [5:0]). ---
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 M_AXI_PROV
set_property -dict [list CONFIG.PROTOCOL {AXI4LITE} CONFIG.DATA_WIDTH {32} \
    CONFIG.ADDR_WIDTH {16}] [get_bd_intf_ports M_AXI_PROV]

# --- 2e. Export clock + reset for the wrapper-instantiated writer ---
create_bd_port -dir O -type clk pl_clk
create_bd_port -dir O -type rst pl_resetn

# ==============================================================================
# 3. Connections
# ==============================================================================
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] \
    [get_bd_pins ps7/M_AXI_GP0_ACLK] \
    [get_bd_pins axi_ic_prov/ACLK] \
    [get_bd_pins axi_ic_prov/S00_ACLK] \
    [get_bd_pins axi_ic_prov/M00_ACLK] \
    [get_bd_pins rst_100M/slowest_sync_clk]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_ports pl_clk]

connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins rst_100M/ext_reset_in]
connect_bd_net [get_bd_pins rst_100M/peripheral_aresetn] \
    [get_bd_pins axi_ic_prov/ARESETN] \
    [get_bd_pins axi_ic_prov/S00_ARESETN] \
    [get_bd_pins axi_ic_prov/M00_ARESETN]
connect_bd_net [get_bd_pins rst_100M/peripheral_aresetn] [get_bd_ports pl_resetn]

# GP0 -> interconnect -> external master port
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins axi_ic_prov/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ic_prov/M00_AXI] [get_bd_intf_ports M_AXI_PROV]

# DDR + FIXED_IO external
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR"} [get_bd_cells ps7]

# ==============================================================================
# 4. Address map: norflash_writer @ 0x40410000 / 64K (matches flash_prov_main.c)
# ==============================================================================
assign_bd_address
set _segs [get_bd_addr_segs -of_objects [get_bd_intf_ports M_AXI_PROV]]
if {[llength $_segs] > 0} {
    assign_bd_address -offset 0x40410000 -range 64K [lindex $_segs 0]
    puts ">>> prov mapped at 0x40410000/64K (seg [lindex $_segs 0])"
} elseif {![catch {
            create_bd_addr_seg -range 64K -offset 0x40410000 \
                [get_bd_addr_spaces ps7/Data] \
                [get_bd_addr_segs M_AXI_PROV/Reg] SEG_prov
         } _emsg]} {
    puts ">>> prov mapped at 0x40410000/64K (explicit create_bd_addr_seg)"
} else {
    puts ">>> WARN: auto address-assign for M_AXI_PROV failed ($_emsg)."
    puts ">>> Fix: BD Address Editor -> M_AXI_PROV -> 0x40410000 / 64K, then re-run."
}

validate_bd_design
save_bd_design

# ==============================================================================
# 5. Custom top wrapper: BD + norflash_writer + DQ IOBUFs
# ==============================================================================
make_wrapper -files [get_files ${proj_dir}/${proj_name}.srcs/sources_1/bd/prov_bd/prov_bd.bd] -top

set wrapper_file "${proj_dir}/flash_prov_top_wrapper.v"
set fp [open $wrapper_file w]
puts $fp {`timescale 1ns / 1ps
module flash_prov_top_wrapper (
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
    // --- NORFLASH (PPI) bus to J11/J12 (LVCMOS33); pins in norflash_writer.xdc ---
    output [26:0] flash_a,
    inout  [15:0] flash_dq,        // bidirectional (program drives, read/poll samples)
    output        flash_ce_n,
    output        flash_oe_n,
    output        flash_we_n,
    output        flash_rst_n,
    output        flash_wp_n,
    output        flash_byte_n
);
    wire pl_clk, pl_resetn;

    // BD M_AXI_PROV (AXI4-Lite master) <-> norflash_writer S_AXI (addr[5:0])
    wire [15:0] p_awaddr;  wire p_awvalid, p_awready;
    wire [31:0] p_wdata;   wire [3:0] p_wstrb; wire p_wvalid, p_wready;
    wire [1:0]  p_bresp;   wire p_bvalid, p_bready;
    wire [15:0] p_araddr;  wire p_arvalid, p_arready;
    wire [31:0] p_rdata;   wire [1:0] p_rresp; wire p_rvalid, p_rready;
    wire [2:0]  p_awprot, p_arprot;

    // Bidirectional DQ: norflash_writer drives nf_dq_o when nf_dq_t=0 (program/
    // command), samples nf_dq_i on reads/poll. T=1 -> Hi-Z (input).
    wire [15:0] nf_dq_i, nf_dq_o;
    wire        nf_dq_t;
    genvar gi;
    generate
        for (gi = 0; gi < 16; gi = gi + 1) begin : dq_iobuf
            IOBUF u_iobuf (.IO(flash_dq[gi]), .I(nf_dq_o[gi]),
                           .O(nf_dq_i[gi]),   .T(nf_dq_t));
        end
    endgenerate

    prov_bd u_bd (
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
        .pl_clk            (pl_clk),
        .pl_resetn         (pl_resetn),
        .M_AXI_PROV_awaddr  (p_awaddr),
        .M_AXI_PROV_awprot  (p_awprot),
        .M_AXI_PROV_awvalid (p_awvalid),
        .M_AXI_PROV_awready (p_awready),
        .M_AXI_PROV_wdata   (p_wdata),
        .M_AXI_PROV_wstrb   (p_wstrb),
        .M_AXI_PROV_wvalid  (p_wvalid),
        .M_AXI_PROV_wready  (p_wready),
        .M_AXI_PROV_bresp   (p_bresp),
        .M_AXI_PROV_bvalid  (p_bvalid),
        .M_AXI_PROV_bready  (p_bready),
        .M_AXI_PROV_araddr  (p_araddr),
        .M_AXI_PROV_arprot  (p_arprot),
        .M_AXI_PROV_arvalid (p_arvalid),
        .M_AXI_PROV_arready (p_arready),
        .M_AXI_PROV_rdata   (p_rdata),
        .M_AXI_PROV_rresp   (p_rresp),
        .M_AXI_PROV_rvalid  (p_rvalid),
        .M_AXI_PROV_rready  (p_rready)
    );

    // Program/erase parallel-NOR controller (AXI-Lite slave). Flash bus -> top
    // ports (DQ via the IOBUFs above). RY/BY# tied ready (use_ryby defaults 0).
    norflash_writer u_norflash (
        .s_axi_aclk    (pl_clk),
        .s_axi_aresetn (pl_resetn),
        .s_axi_awaddr  (p_awaddr[5:0]),
        .s_axi_awvalid (p_awvalid),
        .s_axi_awready (p_awready),
        .s_axi_wdata   (p_wdata),
        .s_axi_wstrb   (p_wstrb),
        .s_axi_wvalid  (p_wvalid),
        .s_axi_wready  (p_wready),
        .s_axi_bresp   (p_bresp),
        .s_axi_bvalid  (p_bvalid),
        .s_axi_bready  (p_bready),
        .s_axi_araddr  (p_araddr[5:0]),
        .s_axi_arvalid (p_arvalid),
        .s_axi_arready (p_arready),
        .s_axi_rdata   (p_rdata),
        .s_axi_rresp   (p_rresp),
        .s_axi_rvalid  (p_rvalid),
        .s_axi_rready  (p_rready),
        .flash_a       (flash_a),
        .flash_dq_i    (nf_dq_i),
        .flash_dq_o    (nf_dq_o),
        .flash_dq_t    (nf_dq_t),
        .flash_ce_n    (flash_ce_n),
        .flash_oe_n    (flash_oe_n),
        .flash_we_n    (flash_we_n),
        .flash_rst_n   (flash_rst_n),
        .flash_wp_n    (flash_wp_n),
        .flash_byte_n  (flash_byte_n),
        .flash_ryby_n  (1'b1)
    );

endmodule}
close $fp

add_files -norecurse $wrapper_file
update_compile_order -fileset sources_1
set_property top flash_prov_top_wrapper [get_filesets sources_1]

# Constraints: shared flash pinout (DQ bidirectional) + async false-paths
add_files -fileset constrs_1 -norecurse ${kws_root}/KWS_serial/constraints/norflash_writer.xdc

puts ">>> Block Design + wrapper + XDC ready."

# --- staged checkpoint: env NORFLASH_BD_ONLY=1 -> stop after validate/address ---
if {[info exists ::env(NORFLASH_BD_ONLY)] && $::env(NORFLASH_BD_ONLY) ne ""} {
    puts ">>> NORFLASH_BD_ONLY: BD assembled+validated; wrapper+XDC added."
    catch { foreach s [get_bd_addr_segs] { puts "      $s" } }
    puts ">>> Stopping before synth/impl. Re-run without the env var for the full build."
    close_project
    return
}

# ==============================================================================
# 6. Generate, synth, impl, bitstream, XSA
# ==============================================================================
generate_target all [get_files prov_bd.bd]
export_ip_user_files -of_objects [get_files prov_bd.bd] -no_script -sync -force -quiet
create_ip_run [get_files prov_bd.bd]
puts ">>> BD targets generated."

puts ">>> Running synthesis..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1

puts ">>> Running implementation..."
launch_runs impl_1 -jobs 4
wait_on_run impl_1

puts ">>> Generating bitstream..."
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

puts ">>> Exporting hardware..."
file mkdir ${proj_dir}/hw_export
write_hw_platform -fixed -include_bit \
    -file ${proj_dir}/hw_export/flash_prov_wrapper.xsa

open_run impl_1
report_utilization -file "${proj_dir}/prov_utilization.rpt"
report_timing_summary -file "${proj_dir}/prov_timing.rpt"
set rpt [report_timing_summary -return_string -no_header]
if {[regexp {\n\s+([\-\.0-9]+)\s+([\-\.0-9]+)\s+\d+\s+\d+\s+([\-\.0-9]+)} $rpt -> wns tns whs]} {
    puts ">>> PROV Timing: WNS=${wns} ns, WHS=${whs} ns"
}

close_project
puts ">>> Provisioning BD build complete!"
puts ">>> XSA: ${proj_dir}/hw_export/flash_prov_wrapper.xsa"
puts ">>> Bit: ${proj_dir}/${proj_name}.runs/impl_1/flash_prov_top_wrapper.bit"
