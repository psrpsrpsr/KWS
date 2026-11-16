//-----------------------------------------------------------------------------
// Title         : SoC Interconnect Wrapper
//-----------------------------------------------------------------------------
// File          : soc_interconnect_wrap_v2.sv
// Author        : Manuel Eggimann  <meggimann@iis.ee.ethz.ch>
// Created       : 30.10.2020
//-----------------------------------------------------------------------------
// Description :
// This module instantiates the SoC interconnect and attaches the various SoC
// ports. Furthermore, the wrapper also instantiates the required protocol converters
// (AXI, APB).
//-----------------------------------------------------------------------------
// Copyright (C) 2013-2020 ETH Zurich, University of Bologna
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License. You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.
//-----------------------------------------------------------------------------

`include "soc_mem_map.svh"
`include "tcdm_macros.svh"
`include "axi/assign.svh"

// SOC_CHANGE BEGIN F026_B001 | source lines 28-34 | annotated lines 30-36 | base lines 28-32
// SOC_CHANGE NOTE F026_B001 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.
module soc_interconnect_wrap
  import pkg_soc_interconnect::addr_map_rule_t;
  #(
    parameter bit NPU_CU_ENABLE = 1'b0,
    parameter bit PER_CLK_GATING_ENABLE = 1'b0,
    parameter logic [31:0] PER_CG_MASK = '0,
  parameter bit NPU_AUDIO_TASK_ENABLE = 1'b0,
  parameter bit NPU_I2S_STREAM_ENABLE = 1'b0,
  parameter int unsigned NPU_RECLAIM_TIMEOUT_CYCLES = 65535,
    parameter int NR_HWPE_PORTS = 0,
// SOC_CHANGE END F026_B001 | annotated lines 30-36
    parameter int  NR_L2_PORTS = 4,
    // AXI Input Plug
    localparam int AXI_IN_ADDR_WIDTH = 32, // All addresses in the SoC must be 32-bit
    localparam int AXI_IN_DATA_WIDTH = 64, // The internal AXI->TCDM protocol converter does not support any other
                       // datawidths than 64-bit
    parameter int  AXI_IN_ID_WIDTH = 6,
    parameter int  AXI_USER_WIDTH = 6,
    // Axi Output Plug
    localparam int AXI_OUT_ADDR_WIDTH = 32, // All addresses in the SoC must be 32-bit
    localparam int AXI_OUT_DATA_WIDTH = 32  // The internal TCDM->AXI protocol converter does not support any other
                        // datawidths than 32-bit
  ) (
// SOC_CHANGE BEGIN F026_B002 | source lines 47-57 | annotated lines 52-62 | base insertion anchor after line 44
// SOC_CHANGE NOTE F026_B002 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.
  // Producer-side stream crosses only this transparent adapter boundary.
  output logic i2s_stream_available_o,
  output logic i2s_stream_ready_o,
  input logic i2s_stream_clk_i,
  input logic [31:0] i2s_stream_data_i,
  input logic i2s_stream_valid_i,
  input logic i2s_stream_channel_i,
  input logic [31:0] i2s_stream_seq_i,
  input logic i2s_stream_active_i,
  input logic i2s_stream_fault_i,

// SOC_CHANGE END F026_B002 | annotated lines 52-62
     input logic clk_i,
     input logic rst_ni,
     input logic test_en_i,
     XBAR_TCDM_BUS.Slave      tcdm_fc_data,                       // Data Port of the Fabric Controller
     XBAR_TCDM_BUS.Slave      tcdm_fc_instr,                      // Instruction Port of the Fabric Controller
     XBAR_TCDM_BUS.Slave      tcdm_udma_tx,                       // TX Channel for the uDMA
     XBAR_TCDM_BUS.Slave      tcdm_udma_rx,                       // RX Channel for the uDMA
     XBAR_TCDM_BUS.Slave      tcdm_debug,                         // Debug access port from either the legacy or the riscv-debug unit
     XBAR_TCDM_BUS.Slave      tcdm_hwpe[NR_HWPE_PORTS],           // Hardware Processing Element ports
     AXI_BUS.Slave            axi_master_plug,                    // Normally used for cluster -> SoC communication
     AXI_BUS.Master           axi_slave_plug,                     // Normally used for SoC -> cluster communication
     AXI_LITE.Master          axi_lite_peripheral_bus,            // Connects to all the SoC Peripherals
     XBAR_TCDM_BUS.Master     l2_interleaved_slaves[NR_L2_PORTS], // Connects to the interleaved memory banks
     XBAR_TCDM_BUS.Master     l2_private_slaves[2],               // Connects to core-private memory banks
     XBAR_TCDM_BUS.Master     boot_rom_slave,                     // Connects to the bootrom
     // NPU external Macro-CIM, status and trace boundary (must be wired above).
// SOC_CHANGE BEGIN F026_B003 | source lines 74-96 | annotated lines 82-104 | base insertion anchor after line 60
// SOC_CHANGE NOTE F026_B003 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.

  // CU and I2S endpoints are internal to the NPU top.

  input logic  npu_quiesce_req_i,
  output logic  npu_quiesce_ack_o,
  APB.Slave resource_ctrl,
  input logic per_clk_ready_i,
  input logic per_udma_wake_req_i,
  output logic per_sleep_req_o,
  output logic [3:0] per_debug_flags_o,
  input logic [15:0] resource_present_i,
  input logic [15:0] resource_supported_i,
  input logic [15:0] resource_idle_i,
  input logic [15:0] resource_fault_i,
  input logic [31:0] udma_cg_value_i,
  input logic [31:0] udma_cg_ack_i,
  input logic [159:0] raw_soc_events_i,
  output logic [159:0] suppress_events_o,
  output logic [15:0] resource_stop_req_o,
  output logic [15:0] resource_managed_o,
  output logic  cg_set_valid_o,
  output logic  cg_clr_valid_o,
  output logic [31:0] cg_set_mask_o,
  output logic [31:0] cg_clr_mask_o,
  output logic  udma_global_lock_o,
  output logic  npu_task_irq_o,
  output logic  soc_control_fault_irq_o,
// SOC_CHANGE END F026_B003 | annotated lines 82-104
     output logic npu_irq_o,
     output logic npu_busy_o,
     output logic [3:0] npu_phase_o,
     output logic npu_trace_exec_write_valid_o,
     output abi2_runtime_pkg::abi2_desc_index_t npu_trace_descriptor_index_o,
     output kws_npu_abi2_pkg::abi2_buffer_e npu_trace_buffer_o,
     output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0] npu_trace_lane_valid_o,
     output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0] npu_trace_addr_o,
     output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0] npu_trace_data_o,
     output logic npu_macro_cim_en_o,
     output logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] npu_macro_cim_row_addr_o,
     output logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] npu_macro_xin_o,
     output logic npu_macro_wsignd_cfg_o,
     output logic [7:0] npu_macro_reuse_count_cfg_o,
     input logic npu_macro_compute_ready_i,
     input logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] npu_macro_acc_out_i,
     input logic npu_macro_acc_valid_i,
     output logic npu_macro_global_rw_en_o,
     output logic npu_macro_global_rw_mode_o,
     output logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] npu_macro_global_row_addr_o,
     output logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] npu_macro_global_wdata_o,
     output logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] npu_macro_global_bwen_o,
     input logic npu_macro_global_ready_i,
     input logic npu_macro_global_done_i,
     input logic npu_macro_err_valid_i,
     input logic [3:0] npu_macro_err_code_i
   );

// SOC_CHANGE BEGIN F026_B004 | source lines 125-224 | annotated lines 136-235 | base insertion anchor after line 88
// SOC_CHANGE NOTE F026_B004 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.
  logic [pkg_soc_interconnect::NR_CLUSTER_2_SOC_TCDM_MASTER_PORTS-1:0] axi_bridge_2_interconnect_we;
  logic  cfg_valid;
  logic  cfg_write;
  logic [7:0] cfg_addr;
  logic [31:0] cfg_wdata;
  logic [3:0] cfg_be;
  logic  cfg_ready;
  logic [31:0] cfg_rdata;
  logic  cfg_error;
  logic  backend_ready;
  logic [2:0] backend_cap;
  logic [31:0] model_generation;
  logic  task_active;
  logic  config_protect;
  logic  task_valid;
  logic  task_ready;
  logic [31:0] task_seq;
  logic [31:0] task_id;
  logic [63:0] task_input_addr;
  logic [63:0] task_output_addr;
  logic [31:0] task_input_bytes;
  logic [31:0] task_output_capacity;
  logic [31:0] task_resource_mask;
  logic [31:0] task_flags;
  logic [31:0] task_generation;
  logic  abort_req;
  logic  abort_ack;
  logic  result_valid;
  logic  result_ready;
  logic [31:0] result_seq;
  logic [31:0] result_id;
  logic [31:0] result_error;
  logic [31:0] result_bytes;
  logic [63:0] result_fault_addr;
  logic [15:0] reserved;
  logic [15:0] npu_owned;
  logic [15:0] freeze;
  logic  all_fault;
  logic  quiesce_req;
  logic  mailbox_quiesce_ack;
  logic  control_idle;
  logic  dma_idle;
  logic  backend_idle;
  logic  cu_guard_idle;
  logic [15:0] event_pending;
  logic  backend_quiesce_ack;
  logic  soc_evt_valid;
  logic  soc_evt_ready;
  logic [7:0] soc_evt_id;
  logic  dma_fault;
  logic [63:0] dma_fault_addr;
  logic  control_fault;
  logic [31:0] control_fault_addr;
  logic [15:0] cpu_owned;
  logic [15:0] guard_busy;
  AXI_LITE #(.AXI_ADDR_WIDTH(32), .AXI_DATA_WIDTH(32)) cu_soc_axil();
  XBAR_TCDM_BUS cu_tcdm();
  logic [5:0][15:0] source_busy;
  logic [5:0] source_idle, source_fault;
  logic [5:0][31:0] source_fault_addr;
  logic [5:0][3:0] source_fault_reason;
  logic [15:0] clock_ready;
  logic per_sleep_ok;
  logic per_wake_req;
  logic per_manager_wake_req;
  logic [15:0] per_sleep_resources;
  localparam logic [15:0] PER_RESOURCE_MASK = 16'h0003 |
      ((udma_cfg_pkg::N_I2C > 0) ? 16'h0004 : 16'h0000) |
      (((PER_CG_MASK & udma_cfg_pkg::I2S_SLOT_MASK) != 0) ? 16'h0010 : 16'h0000);
  logic  cpu_cmd_valid;
  logic  cpu_cmd_ready;
  logic [1:0] cpu_cmd_op;
  logic [15:0] cpu_cmd_mask;
  logic  npu_cmd_valid;
  logic  npu_cmd_ready;
  logic  npu_cmd_op;
  logic [15:0] npu_cmd_mask;
  logic [31:0] cpu_seq;
  logic [3:0] cpu_result;
  logic [31:0] npu_seq;
  logic [3:0] npu_result;
  logic [15:0] authorized;
  logic [15:0] fault_mask;
  logic  npu_stop_req;
  logic  manager_irq;
  logic [31:0] fault_addr;
  logic [3:0] fault_source;
  logic [3:0] fault_reason;
  logic  diagnostic_irq;
  logic [7:0] event_index;
  logic [7:0] cpu_event_index;
  logic [31:0] event_status;
  logic [31:0] cpu_event_status;
  logic  event_cmd_valid;
  logic [7:0] event_cmd_id;
  logic [2:0] event_cmd_op;
  logic  event_cmd_error;
  logic  event_overflow;
  logic  plug_idle;
  logic  plug_busy;
  logic  plug_fault;
  logic [31:0] plug_fault_addr;
  logic [15:0] manager_stop_req;
  logic [9:0] fault_levels, fault_levels_q, new_faults;
  logic diag_fault_event;
  wire task_fault = source_fault[5] || ((source_fault[2] || source_fault[3]) && (|task_resource_mask[7:0])) || control_fault || dma_fault || (|((fault_mask | resource_fault_i) & task_resource_mask[15:0])) || event_overflow;

// SOC_CHANGE END F026_B004 | annotated lines 136-235
  //**Do not change these values unles you verified that all downstream IPs are properly parametrized and support it**
  localparam ADDR_WIDTH = 32;
  localparam DATA_WIDTH = 32;
  localparam int AXI_MERGED_ID_WIDTH = AXI_IN_ID_WIDTH + 1;
  // The added mux source bit distinguishes the old plug from the NPU.
  AXI_BUS #(
    .AXI_ADDR_WIDTH(32), .AXI_DATA_WIDTH(64),
    .AXI_ID_WIDTH(AXI_IN_ID_WIDTH), .AXI_USER_WIDTH(AXI_USER_WIDTH)
  ) dma_sources[1:0]();
  AXI_BUS #(
    .AXI_ADDR_WIDTH(32), .AXI_DATA_WIDTH(64),
    .AXI_ID_WIDTH(AXI_MERGED_ID_WIDTH), .AXI_USER_WIDTH(AXI_USER_WIDTH)
  ) dma_merged();
// SOC_CHANGE BEGIN F026_B005 | source lines 238-238 | annotated lines 252-252 | base lines 102-102
// SOC_CHANGE NOTE F026_B005 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.

// SOC_CHANGE END F026_B005 | annotated lines 252-252
  axi_mux_intf #(
    .SLV_AXI_ID_WIDTH(AXI_IN_ID_WIDTH),
    .MST_AXI_ID_WIDTH(AXI_MERGED_ID_WIDTH),
    .AXI_ADDR_WIDTH(32), .AXI_DATA_WIDTH(64),
    .AXI_USER_WIDTH(AXI_USER_WIDTH), .NO_SLV_PORTS(2),
    .MAX_W_TRANS(8), .FALL_THROUGH(1'b0)
  ) i_npu_dma_mux (
    .clk_i, .rst_ni, .test_i(test_en_i),
    .slv(dma_sources), .mst(dma_merged)
  );

// SOC_CHANGE BEGIN F026_B006 | source lines 250-255 | annotated lines 267-272 | base lines 114-121
// SOC_CHANGE NOTE F026_B006 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.
  //////////////////////////////////////////////////////////////
  // 64-bit AXI to TCDM Bridge (Cluster to SoC communication) //
  //////////////////////////////////////////////////////////////
  // We need 4 32-bit TCDM ports to achieve full bandwidth with one 64-bit AXI port
  XBAR_TCDM_BUS axi_bridge_2_interconnect[pkg_soc_interconnect::NR_CLUSTER_2_SOC_TCDM_MASTER_PORTS]();
  `TCDM_EXPLODE_ARRAY_DECLARE(axi_bridge_2_interconnect, pkg_soc_interconnect::NR_CLUSTER_2_SOC_TCDM_MASTER_PORTS)
// SOC_CHANGE END F026_B006 | annotated lines 267-272
  for (genvar i = 0; i < pkg_soc_interconnect::NR_CLUSTER_2_SOC_TCDM_MASTER_PORTS; i++) begin
    `TCDM_SLAVE_EXPLODE(axi_bridge_2_interconnect[i], axi_bridge_2_interconnect, [i])
    assign axi_bridge_2_interconnect_wen[i] = ~axi_bridge_2_interconnect_we[i];
  end

  axi_to_mem_split_intf #(
    .AXI_ID_WIDTH   ( AXI_MERGED_ID_WIDTH ),
    .AXI_ADDR_WIDTH ( AXI_IN_ADDR_WIDTH),
    .AXI_DATA_WIDTH ( AXI_IN_DATA_WIDTH),
    .AXI_USER_WIDTH ( AXI_USER_WIDTH   ),
    .MEM_DATA_WIDTH ( 32               ),
    .BUF_DEPTH      ( 2                ),
    .HIDE_STRB      ( 1'b1             ),
    .OUT_FIFO_DEPTH ( 2                )
  ) i_axi64_to_lint32 (
    .clk_i,
    .rst_ni,
    .test_i       ( test_en_i                         ),
    .busy_o       (                                   ),
    .axi_bus      ( dma_merged                        ),
    .mem_req_o    ( axi_bridge_2_interconnect_req     ),
    .mem_gnt_i    ( axi_bridge_2_interconnect_gnt     ),
    .mem_addr_o   ( axi_bridge_2_interconnect_add     ),
    .mem_wdata_o  ( axi_bridge_2_interconnect_wdata   ),
    .mem_strb_o   ( axi_bridge_2_interconnect_be      ),
    .mem_atop_o   (                                   ), // unsupported
    .mem_we_o     ( axi_bridge_2_interconnect_we      ),
    .mem_rvalid_i ( axi_bridge_2_interconnect_r_valid ),
    .mem_rdata_i  ( axi_bridge_2_interconnect_r_rdata )
  );

  ////////////////////////////////////////
  // Address Rules for the interconnect //
  ////////////////////////////////////////
  localparam NR_RULES_L2_DEMUX = 3;
  //Everything that is not routed to port 1 or 2 ends up in port 0 by default
  localparam addr_map_rule_t [NR_RULES_L2_DEMUX-1:0] L2_DEMUX_RULES = '{
    '{ idx: 1 , start_addr: `SOC_MEM_MAP_PRIVATE_BANK0_START_ADDR , end_addr: `SOC_MEM_MAP_PRIVATE_BANK1_END_ADDR} , //Both , bank0 and bank1 are in the  same address block
    '{ idx: 1 , start_addr: `SOC_MEM_MAP_BOOT_ROM_START_ADDR      , end_addr: `SOC_MEM_MAP_BOOT_ROM_END_ADDR}      ,
    '{ idx: 2 , start_addr: `SOC_MEM_MAP_TCDM_START_ADDR          , end_addr: `SOC_MEM_MAP_TCDM_END_ADDR }};

  localparam NR_RULES_INTERLEAVED_REGION = 1;
  localparam addr_map_rule_t [NR_RULES_INTERLEAVED_REGION-1:0] INTERLEAVED_ADDR_SPACE = '{
    '{ idx: 1 , start_addr: `SOC_MEM_MAP_TCDM_START_ADDR          , end_addr: `SOC_MEM_MAP_TCDM_END_ADDR }};

  localparam NR_RULES_CONTIG_CROSSBAR = 3;
  localparam addr_map_rule_t [NR_RULES_CONTIG_CROSSBAR-1:0] CONTIGUOUS_CROSSBAR_RULES = '{
    '{ idx: 0 , start_addr: `SOC_MEM_MAP_PRIVATE_BANK0_START_ADDR , end_addr: `SOC_MEM_MAP_PRIVATE_BANK0_END_ADDR} ,
    '{ idx: 1 , start_addr: `SOC_MEM_MAP_PRIVATE_BANK1_START_ADDR , end_addr: `SOC_MEM_MAP_PRIVATE_BANK1_END_ADDR} ,
    '{ idx: 2 , start_addr: `SOC_MEM_MAP_BOOT_ROM_START_ADDR      , end_addr: `SOC_MEM_MAP_BOOT_ROM_END_ADDR}};

  // NPU owns one 4-KiB control page, not a data Slave window.
  localparam logic [31:0] NPU_CTRL_BASE = `SOC_MEM_MAP_AXI_PLUG_START_ADDR;
  localparam logic [31:0] NPU_CTRL_END = NPU_CTRL_BASE + 32'h1000;
  localparam NR_RULES_AXI_CROSSBAR = 3;
  localparam addr_map_rule_t [NR_RULES_AXI_CROSSBAR-1:0] AXI_CROSSBAR_RULES = '{
    '{ idx: 0, start_addr: NPU_CTRL_END, end_addr: `SOC_MEM_MAP_AXI_PLUG_END_ADDR},
    '{ idx: 2, start_addr: NPU_CTRL_BASE, end_addr: NPU_CTRL_END},
    '{ idx: 1, start_addr: `SOC_MEM_MAP_PERIPHERALS_START_ADDR, end_addr: `SOC_MEM_MAP_PERIPHERALS_END_ADDR}};

  //For legacy reasons, the fc_data port can alias the address prefix 0x000 to 0x1c0. E.g. an access to 0x00001234 is
  //mapped to 0x1c001234. The following lines perform this remapping.
  XBAR_TCDM_BUS tcdm_fc_data_addr_remapped();
  assign tcdm_fc_data_addr_remapped.req = tcdm_fc_data.req;
  assign tcdm_fc_data_addr_remapped.wen = tcdm_fc_data.wen;
  assign tcdm_fc_data_addr_remapped.wdata = tcdm_fc_data.wdata;
  assign tcdm_fc_data_addr_remapped.be = tcdm_fc_data.be;
  assign tcdm_fc_data.gnt = tcdm_fc_data_addr_remapped.gnt;
  assign tcdm_fc_data.r_opc = tcdm_fc_data_addr_remapped.r_opc;
  assign tcdm_fc_data.r_rdata = tcdm_fc_data_addr_remapped.r_rdata;
  assign tcdm_fc_data.r_valid = tcdm_fc_data_addr_remapped.r_valid;
  //Remap address prefix 1c0 to 000
  always_comb begin
    tcdm_fc_data_addr_remapped.add = tcdm_fc_data.add;
    if (tcdm_fc_data.add[31:20] == 12'h000)
      tcdm_fc_data_addr_remapped.add[31:20] = 12'h1c0;
  end

  //////////////////////////////
  // Instantiate Interconnect //
  //////////////////////////////

  //Internal wiring to APB protocol converter
  AXI_BUS #(
    .AXI_ADDR_WIDTH ( 32                                     ),
    .AXI_DATA_WIDTH ( 32                                     ),
    .AXI_ID_WIDTH   ( pkg_soc_interconnect::AXI_ID_OUT_WIDTH ),
    .AXI_USER_WIDTH ( AXI_USER_WIDTH                         )
  ) axi_to_axi_lite_bridge();

  //Wiring signals to interconncet. Unfortunately Synopsys-2019.3 does not support assignment patterns in port lists
  //directly
  XBAR_TCDM_BUS master_ports[pkg_soc_interconnect::NR_TCDM_MASTER_PORTS](); //increase the package localparma as well
                //if you want to add new master ports. The parameter is used by other IPs to calcualte
                //the required AXI ID width.

  //Assign Master Ports to array
// SOC_CHANGE BEGIN F026_B007 | source lines 353-359 | annotated lines 373-379 | base lines 219-230
// SOC_CHANGE NOTE F026_B007 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.

  //Assign the 4 master ports from the AXI plug to the interface array

  //Synopsys 2019.3 has a bug; It doesn't handle expressions for array indices on the left-hand side of assignments.
  // Using a macro instead of a package parameter is an ugly but necessary workaround.
  // E.g. assign a[param+i] = b[i] doesn't work, but assign a[i] = b[i-param] does.
  `define NR_SOC_TCDM_MASTER_PORTS 6
// SOC_CHANGE END F026_B007 | annotated lines 373-379
  for (genvar i = 0; i < 4; i++) begin
    `TCDM_ASSIGN_INTF(master_ports[`NR_SOC_TCDM_MASTER_PORTS + i], axi_bridge_2_interconnect[i])
  end

  XBAR_TCDM_BUS contiguous_slaves[3]();
  `TCDM_ASSIGN_INTF(l2_private_slaves[0], contiguous_slaves[0])
  `TCDM_ASSIGN_INTF(l2_private_slaves[1], contiguous_slaves[1])
  `TCDM_ASSIGN_INTF(boot_rom_slave, contiguous_slaves[2])

  AXI_BUS #(
    .AXI_ADDR_WIDTH ( 32                                     ),
    .AXI_DATA_WIDTH ( 32                                     ),
    .AXI_ID_WIDTH   ( pkg_soc_interconnect::AXI_ID_OUT_WIDTH ),
    .AXI_USER_WIDTH ( AXI_USER_WIDTH                         )
  ) axi_slaves[3]();

  `AXI_ASSIGN(axi_slave_plug, axi_slaves[0])
  `AXI_ASSIGN(axi_to_axi_lite_bridge, axi_slaves[1])

  //Interconnect instantiation
  soc_interconnect #(
    // FC instructions, FC data, uDMA RX, uDMA TX, debug access, 4 four 64-bit
    // axi plug
    .NR_MASTER_PORTS                  ( pkg_soc_interconnect::NR_TCDM_MASTER_PORTS ),
    // HWPEs ( PULP accelerators ) only have access to the interleaved memory
    // region
    .NR_MASTER_PORTS_INTERLEAVED_ONLY ( NR_HWPE_PORTS                              ),
    .NR_ADDR_RULES_L2_DEMUX           ( NR_RULES_L2_DEMUX                          ),
    // Number of interleaved memory banks
    .NR_SLAVE_PORTS_INTERLEAVED       ( NR_L2_PORTS                                ),
    .NR_ADDR_RULES_SLAVE_PORTS_INTLVD ( NR_RULES_INTERLEAVED_REGION                ),
    // Bootrom + number of private memory banks
    // ( normally 1 for programm instructions and 1 for programm stack )
    .NR_SLAVE_PORTS_CONTIG            ( 3                                          ),
    .NR_ADDR_RULES_SLAVE_PORTS_CONTIG ( NR_RULES_CONTIG_CROSSBAR                   ),
    // Original AXI plug, original peripherals, and NPU CSR.
    .NR_AXI_SLAVE_PORTS               ( 3                                          ),
    .NR_ADDR_RULES_AXI_SLAVE_PORTS    ( NR_RULES_AXI_CROSSBAR                      ),
    // Doesn't need to be changed. All axi masters in the current interconnect
    // come from a TCDM protocol converter and thus do not have and AXI ID.
    // However, the unerlaying IPs do not support an ID lenght of 0, thus we
    // use 1.
    .AXI_MASTER_ID_WIDTH              ( 1                                          ),
    .AXI_USER_WIDTH                   ( AXI_USER_WIDTH                             )
  ) i_soc_interconnect (
    .clk_i,
    .rst_ni,
    .test_en_i,
    .master_ports                  ( master_ports              ),
    .master_ports_interleaved_only ( tcdm_hwpe                 ),
    .addr_space_l2_demux           ( L2_DEMUX_RULES            ),
    .addr_space_interleaved        ( INTERLEAVED_ADDR_SPACE    ),
    .interleaved_slaves            ( l2_interleaved_slaves     ),
    .addr_space_contiguous         ( CONTIGUOUS_CROSSBAR_RULES ),
    .contiguous_slaves             ( contiguous_slaves         ),
    .addr_space_axi                ( AXI_CROSSBAR_RULES        ),
    .axi_slaves                    ( axi_slaves                )
  );

// SOC_CHANGE BEGIN F026_B008 | source deletion anchor after line 418 | annotated lines empty before line 442 | base lines 290-290
// SOC_CHANGE NOTE F026_B008 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.
// SOC_CHANGE END F026_B008 | annotated lines empty before line 442
  ////////////////////////
  // AXI4 to APB Bridge //
  //////////////////////////////////////////////////////////////////////////////
  // We do the conversion in two steps: We convert AXI4 to AXI4 lite and from //
  // there to APB within the soc_peripherals module                           //
  //////////////////////////////////////////////////////////////////////////////

  axi_to_axi_lite_intf #(
    .AXI_ADDR_WIDTH     ( 32                                     ),
    .AXI_DATA_WIDTH     ( 32                                     ),
    .AXI_ID_WIDTH       ( pkg_soc_interconnect::AXI_ID_OUT_WIDTH ),
    .AXI_USER_WIDTH     ( AXI_USER_WIDTH                         ),
    .AXI_MAX_WRITE_TXNS ( 1                                      ),
    .AXI_MAX_READ_TXNS  ( 1                                      ),
    .FALL_THROUGH       ( 1                                      )
  ) i_axi_to_axi_lite (
    .clk_i,
    .rst_ni,
    .testmode_i ( test_en_i               ),
    .slv        ( axi_to_axi_lite_bridge  ),
    .mst        ( axi_lite_peripheral_bus )
  );

// SOC_CHANGE BEGIN F026_B009 | source deletion anchor after line 441 | annotated lines empty before line 468 | base lines 314-314
// SOC_CHANGE NOTE F026_B009 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.
// SOC_CHANGE END F026_B009 | annotated lines empty before line 468
  AXI_LITE #(.AXI_ADDR_WIDTH(32),.AXI_DATA_WIDTH(32)) npu_ctrl_lite();
  axi_to_axi_lite_intf #(
    .AXI_ADDR_WIDTH(32),.AXI_DATA_WIDTH(32),
    .AXI_ID_WIDTH(pkg_soc_interconnect::AXI_ID_OUT_WIDTH),
    .AXI_USER_WIDTH(AXI_USER_WIDTH),
    .AXI_MAX_WRITE_TXNS(1),.AXI_MAX_READ_TXNS(1),.FALL_THROUGH(1)
  ) i_npu_ctrl_bridge (
    .clk_i,.rst_ni,.testmode_i(test_en_i),
    .slv(axi_slaves[2]),.mst(npu_ctrl_lite)
  );
// SOC_CHANGE BEGIN F026_B010 | source lines 452-535 | annotated lines 481-564 | base lines 325-327
// SOC_CHANGE NOTE F026_B010 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.
  logic backend_audio_ready;
  logic [31:0] backend_audio_cap;
  logic task_audio_valid;
  logic [63:0] task_audio_desc_addr;
  logic [31:0] task_audio_desc_bytes;
  wire audio_build_available = NPU_CU_ENABLE && NPU_AUDIO_TASK_ENABLE && (udma_cfg_pkg::N_I2S > 0);
  wire audio_resources_supported = resource_supported_i[4] && resource_supported_i[0];
  logic [31:0] available_audio_cap;

  localparam bit I2S_STREAM_BUILD_AVAILABLE = NPU_I2S_STREAM_ENABLE && NPU_CU_ENABLE && (udma_cfg_pkg::N_I2S > 0);
  logic npu_top_i2s_attached;
  assign i2s_stream_available_o = I2S_STREAM_BUILD_AVAILABLE && npu_top_i2s_attached;
  // The legacy finite audio path needs UART and I2S. STR1 owns only I2S.
  assign available_audio_cap = {30'b0,
      backend_audio_cap[1] && audio_build_available && I2S_STREAM_BUILD_AVAILABLE &&
        resource_supported_i[4] && npu_top_i2s_attached,
      backend_audio_cap[0] && audio_build_available && audio_resources_supported};

  abi2_kws_pulp_adapter #(
    .NPU_CU_ENABLE(NPU_CU_ENABLE),
    .PER_CLK_GATING_ENABLE(PER_CLK_GATING_ENABLE),
    // Use the concrete populated slots and clock/resource ownership from this build.
    .PER_ATTR_CONFIG_VALID(1'b1),
    .PER_CG_MASK(PER_CG_MASK),
    .PER_RESOURCE_MASK(PER_RESOURCE_MASK),
    .UDMA_ACTIVE_SLOT_MASK(udma_cfg_pkg::ACTIVE_SLOT_MASK),
    .N_UDMA_PERIPHS(udma_cfg_pkg::N_PERIPHS),
    .NPU_I2S_STREAM_ENABLE(I2S_STREAM_BUILD_AVAILABLE),
    .NPU_AUDIO_TASK_ENABLE(NPU_AUDIO_TASK_ENABLE),
    .I2S_PER_ID(udma_cfg_pkg::PER_ID_I2S),
    .SOC_ID_W(AXI_IN_ID_WIDTH)
  ) i_npu (
    .per_clk_ready_i(per_clk_ready_i),
    .per_sleep_ok_o(per_sleep_ok),
    .per_wake_req_o(per_wake_req),
    .i2s_attached_o(npu_top_i2s_attached),
    .soc_i2s_ready_o(i2s_stream_ready_o),

    .soc_i2s_clk_i(i2s_stream_clk_i),

    .soc_i2s_data_i(i2s_stream_data_i),

    .soc_i2s_valid_i(i2s_stream_valid_i),

    .soc_i2s_channel_i(i2s_stream_channel_i),

    .soc_i2s_seq_i(i2s_stream_seq_i),

    .soc_i2s_active_i(i2s_stream_active_i),

    .soc_i2s_fault_i(i2s_stream_fault_i),

    .quiesce_req_i(quiesce_req),
    .reclaim_req_i(npu_stop_req),

    .quiesce_ack_o(backend_quiesce_ack),

    .backend_idle_o(backend_idle),

    .backend_audio_ready_o(backend_audio_ready),
    .backend_audio_cap_o(backend_audio_cap),
    .task_audio_valid_i(task_audio_valid),
    .task_audio_desc_addr_i(task_audio_desc_addr),
    .task_audio_desc_bytes_i(task_audio_desc_bytes),

    .backend_ready_o(backend_ready),
    .backend_cap_o(backend_cap),
    .model_generation_o(model_generation),
    .task_active_i(task_active),

    .task_valid_i(task_valid),
    .task_ready_o(task_ready),
    .task_seq_i(task_seq),
    .task_id_i(task_id),
    .task_input_addr_i(task_input_addr),
    .task_output_addr_i(task_output_addr),
    .task_input_bytes_i(task_input_bytes),
    .task_output_capacity_i(task_output_capacity),
    .task_resource_mask_i(task_resource_mask),
    .task_flags_i(task_flags),
    .task_generation_i(task_generation),

    .abort_req_i(abort_req),
    .abort_ack_o(abort_ack),

    .result_valid_o(result_valid),
    .result_ready_i(result_ready),
    .result_seq_o(result_seq),
    .result_id_o(result_id),
    .result_error_o(result_error),
    .result_bytes_o(result_bytes),
    .result_fault_addr_o(result_fault_addr),
    .soc_evt_valid_i(soc_evt_valid),
    .soc_evt_ready_o(soc_evt_ready),
    .soc_evt_id_i(soc_evt_id),

    .soc_fault_i(task_fault),

    .dma_idle_o(dma_idle),
    .dma_fault_o(dma_fault),
    .dma_fault_addr_o(dma_fault_addr),
    .soc_ctrl(cu_soc_axil),
// SOC_CHANGE END F026_B010 | annotated lines 481-564
    .clk_i,.rst_ni,.ctrl(npu_ctrl_lite),.data(dma_sources[1]),
    .irq_o(npu_irq_o),
    .busy_o(npu_busy_o),
    .phase_o(npu_phase_o),
    .trace_exec_write_valid_o(npu_trace_exec_write_valid_o),
    .trace_descriptor_index_o(npu_trace_descriptor_index_o),
    .trace_buffer_o(npu_trace_buffer_o),
    .trace_lane_valid_o(npu_trace_lane_valid_o),
    .trace_addr_o(npu_trace_addr_o),
    .trace_data_o(npu_trace_data_o),
    .macro_cim_en_o(npu_macro_cim_en_o),
    .macro_cim_row_addr_o(npu_macro_cim_row_addr_o),
    .macro_xin_o(npu_macro_xin_o),
    .macro_wsignd_cfg_o(npu_macro_wsignd_cfg_o),
    .macro_reuse_count_cfg_o(npu_macro_reuse_count_cfg_o),
    .macro_compute_ready_i(npu_macro_compute_ready_i),
    .macro_acc_out_i(npu_macro_acc_out_i),
    .macro_acc_valid_i(npu_macro_acc_valid_i),
    .macro_global_rw_en_o(npu_macro_global_rw_en_o),
    .macro_global_rw_mode_o(npu_macro_global_rw_mode_o),
    .macro_global_row_addr_o(npu_macro_global_row_addr_o),
    .macro_global_wdata_o(npu_macro_global_wdata_o),
    .macro_global_bwen_o(npu_macro_global_bwen_o),
    .macro_global_ready_i(npu_macro_global_ready_i),
    .macro_global_done_i(npu_macro_global_done_i),
    .macro_err_valid_i(npu_macro_err_valid_i),
    .macro_err_code_i(npu_macro_err_code_i)
  );
// SOC_CHANGE BEGIN F026_B011 | source lines 564-1021 | annotated lines 596-1053 | base insertion anchor after line 355
// SOC_CHANGE NOTE F026_B011 | Insert CU, resource and DMA guards and connect the fixed NPU adapter boundary.

  // v2 autonomous-control infrastructure.
  soc_task_mailbox #(.NPU_AUDIO_TASK_ENABLE(NPU_AUDIO_TASK_ENABLE)) i_soc_task_mailbox (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .cfg_valid_i(cfg_valid),
    .cfg_write_i(cfg_write),
    .cfg_addr_i(cfg_addr),
    .cfg_wdata_i(cfg_wdata),
    .cfg_be_i(cfg_be),
    .cfg_ready_o(cfg_ready),
    .cfg_rdata_o(cfg_rdata),
    .cfg_error_o(cfg_error),
    .backend_audio_ready_i(backend_audio_ready && (|available_audio_cap[1:0])),
    .backend_audio_cap_i(available_audio_cap),
    .task_audio_valid_o(task_audio_valid),
    .task_audio_desc_addr_o(task_audio_desc_addr),
    .task_audio_desc_bytes_o(task_audio_desc_bytes),
    .backend_ready_i(backend_ready),
    .backend_cap_i(backend_cap),
    .supported_resources_i(resource_supported_i),
    .offered_resources_i(reserved),
    .model_generation_i(model_generation),
    .drain_done_i(control_idle && dma_idle && backend_idle && !npu_busy_o && cu_guard_idle && ((event_pending & task_resource_mask[15:0]) == 0)),
    .resources_released_i(((npu_owned & task_resource_mask[15:0]) == 0) && ((freeze & task_resource_mask[15:0]) == 0)),
    .external_fault_i(task_fault),
    .external_fault_addr_i(dma_fault ? dma_fault_addr : {32'b0, source_fault[5] ? source_fault_addr[5] : ((source_fault[2] && (|task_resource_mask[7:0])) ? source_fault_addr[2] : ((source_fault[3] && (|task_resource_mask[7:0])) ? source_fault_addr[3] : (control_fault ? control_fault_addr : 32'b0)))}),
    .quiesce_req_i(quiesce_req),
    .quiesce_ack_o(mailbox_quiesce_ack),
    .task_active_o(task_active),
    .config_protect_o(config_protect),
    .irq_o(npu_task_irq_o),
    .task_valid_o(task_valid),
    .task_ready_i(task_ready),
    .task_seq_o(task_seq),
    .task_id_o(task_id),
    .task_input_addr_o(task_input_addr),
    .task_output_addr_o(task_output_addr),
    .task_input_bytes_o(task_input_bytes),
    .task_output_capacity_o(task_output_capacity),
    .task_resource_mask_o(task_resource_mask),
    .task_flags_o(task_flags),
    .task_generation_o(task_generation),
    .abort_req_o(abort_req),
    .abort_ack_i(abort_ack),
    .result_valid_i(result_valid),
    .result_ready_o(result_ready),
    .result_seq_i(result_seq),
    .result_id_i(result_id),
    .result_error_i(result_error),
    .result_bytes_i(result_bytes),
    .result_fault_addr_i(result_fault_addr)
  );

  npu_soc_ctrl_bridge i_cu_control_bridge (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .quiesce_i(quiesce_req && backend_idle),
    .s_awvalid_i(cu_soc_axil.aw_valid),
    .s_awaddr_i(cu_soc_axil.aw_addr),
    .s_awready_o(cu_soc_axil.aw_ready),
    .s_wvalid_i(cu_soc_axil.w_valid),
    .s_wdata_i(cu_soc_axil.w_data),
    .s_wstrb_i(cu_soc_axil.w_strb),
    .s_wready_o(cu_soc_axil.w_ready),
    .s_bvalid_o(cu_soc_axil.b_valid),
    .s_bresp_o(cu_soc_axil.b_resp),
    .s_bready_i(cu_soc_axil.b_ready),
    .s_arvalid_i(cu_soc_axil.ar_valid),
    .s_araddr_i(cu_soc_axil.ar_addr),
    .s_arready_o(cu_soc_axil.ar_ready),
    .s_rvalid_o(cu_soc_axil.r_valid),
    .s_rdata_o(cu_soc_axil.r_data),
    .s_rresp_o(cu_soc_axil.r_resp),
    .s_rready_i(cu_soc_axil.r_ready),
    .m_req_o(cu_tcdm.req),
    .m_add_o(cu_tcdm.add),
    .m_wen_o(cu_tcdm.wen),
    .m_wdata_o(cu_tcdm.wdata),
    .m_be_o(cu_tcdm.be),
    .m_gnt_i(cu_tcdm.gnt),
    .m_r_valid_i(cu_tcdm.r_valid),
    .m_r_rdata_i(cu_tcdm.r_rdata),
    .m_r_opc_i(cu_tcdm.r_opc),
    .idle_o(control_idle),
    .fault_o(control_fault),
    .fault_addr_o(control_fault_addr)
  );
  soc_access_guard #(.SOURCE_ID(0), .PULP_N_I2C(udma_cfg_pkg::N_I2C), .PULP_N_I2S(udma_cfg_pkg::N_I2S)) i_source_guard_0 (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .task_active_i(task_active),
    .s_req_i(tcdm_fc_data_addr_remapped.req),
    .s_add_i(tcdm_fc_data_addr_remapped.add),
    .s_wen_i(tcdm_fc_data_addr_remapped.wen),
    .s_wdata_i(tcdm_fc_data_addr_remapped.wdata),
    .s_be_i(tcdm_fc_data_addr_remapped.be),
    .s_gnt_o(tcdm_fc_data_addr_remapped.gnt),
    .s_r_valid_o(tcdm_fc_data_addr_remapped.r_valid),
    .s_r_rdata_o(tcdm_fc_data_addr_remapped.r_rdata),
    .s_r_opc_o(tcdm_fc_data_addr_remapped.r_opc),
    .m_req_o(master_ports[0].req),
    .m_add_o(master_ports[0].add),
    .m_wen_o(master_ports[0].wen),
    .m_wdata_o(master_ports[0].wdata),
    .m_be_o(master_ports[0].be),
    .m_gnt_i(master_ports[0].gnt),
    .m_r_valid_i(master_ports[0].r_valid),
    .m_r_rdata_i(master_ports[0].r_rdata),
    .m_r_opc_i(master_ports[0].r_opc),
    .cpu_owned_i(cpu_owned),
    .npu_owned_i(npu_owned),
    .reserved_i(reserved),
    .freeze_i(freeze | fault_mask),
    .supported_i(resource_supported_i),
    .resource_busy_o(source_busy[0]),
    .idle_o(source_idle[0]),
    .fault_o(source_fault[0]),
    .fault_addr_o(source_fault_addr[0]),
    .fault_reason_o(source_fault_reason[0])
  );
  soc_access_guard #(.SOURCE_ID(3), .PULP_N_I2C(udma_cfg_pkg::N_I2C), .PULP_N_I2S(udma_cfg_pkg::N_I2S)) i_source_guard_1 (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .task_active_i(task_active),
    .s_req_i(tcdm_fc_instr.req),
    .s_add_i(tcdm_fc_instr.add),
    .s_wen_i(tcdm_fc_instr.wen),
    .s_wdata_i(tcdm_fc_instr.wdata),
    .s_be_i(tcdm_fc_instr.be),
    .s_gnt_o(tcdm_fc_instr.gnt),
    .s_r_valid_o(tcdm_fc_instr.r_valid),
    .s_r_rdata_o(tcdm_fc_instr.r_rdata),
    .s_r_opc_o(tcdm_fc_instr.r_opc),
    .m_req_o(master_ports[1].req),
    .m_add_o(master_ports[1].add),
    .m_wen_o(master_ports[1].wen),
    .m_wdata_o(master_ports[1].wdata),
    .m_be_o(master_ports[1].be),
    .m_gnt_i(master_ports[1].gnt),
    .m_r_valid_i(master_ports[1].r_valid),
    .m_r_rdata_i(master_ports[1].r_rdata),
    .m_r_opc_i(master_ports[1].r_opc),
    .cpu_owned_i(cpu_owned),
    .npu_owned_i(npu_owned),
    .reserved_i(reserved),
    .freeze_i(freeze | fault_mask),
    .supported_i(resource_supported_i),
    .resource_busy_o(source_busy[1]),
    .idle_o(source_idle[1]),
    .fault_o(source_fault[1]),
    .fault_addr_o(source_fault_addr[1]),
    .fault_reason_o(source_fault_reason[1])
  );
  soc_access_guard #(.SOURCE_ID(4), .PULP_N_I2C(udma_cfg_pkg::N_I2C), .PULP_N_I2S(udma_cfg_pkg::N_I2S)) i_source_guard_2 (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .task_active_i(task_active),
    .s_req_i(tcdm_udma_tx.req),
    .s_add_i(tcdm_udma_tx.add),
    .s_wen_i(tcdm_udma_tx.wen),
    .s_wdata_i(tcdm_udma_tx.wdata),
    .s_be_i(tcdm_udma_tx.be),
    .s_gnt_o(tcdm_udma_tx.gnt),
    .s_r_valid_o(tcdm_udma_tx.r_valid),
    .s_r_rdata_o(tcdm_udma_tx.r_rdata),
    .s_r_opc_o(tcdm_udma_tx.r_opc),
    .m_req_o(master_ports[2].req),
    .m_add_o(master_ports[2].add),
    .m_wen_o(master_ports[2].wen),
    .m_wdata_o(master_ports[2].wdata),
    .m_be_o(master_ports[2].be),
    .m_gnt_i(master_ports[2].gnt),
    .m_r_valid_i(master_ports[2].r_valid),
    .m_r_rdata_i(master_ports[2].r_rdata),
    .m_r_opc_i(master_ports[2].r_opc),
    .cpu_owned_i(cpu_owned),
    .npu_owned_i(npu_owned),
    .reserved_i(reserved),
    .freeze_i(freeze | fault_mask),
    .supported_i(resource_supported_i),
    .resource_busy_o(source_busy[2]),
    .idle_o(source_idle[2]),
    .fault_o(source_fault[2]),
    .fault_addr_o(source_fault_addr[2]),
    .fault_reason_o(source_fault_reason[2])
  );
  soc_access_guard #(.SOURCE_ID(4), .PULP_N_I2C(udma_cfg_pkg::N_I2C), .PULP_N_I2S(udma_cfg_pkg::N_I2S)) i_source_guard_3 (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .task_active_i(task_active),
    .s_req_i(tcdm_udma_rx.req),
    .s_add_i(tcdm_udma_rx.add),
    .s_wen_i(tcdm_udma_rx.wen),
    .s_wdata_i(tcdm_udma_rx.wdata),
    .s_be_i(tcdm_udma_rx.be),
    .s_gnt_o(tcdm_udma_rx.gnt),
    .s_r_valid_o(tcdm_udma_rx.r_valid),
    .s_r_rdata_o(tcdm_udma_rx.r_rdata),
    .s_r_opc_o(tcdm_udma_rx.r_opc),
    .m_req_o(master_ports[3].req),
    .m_add_o(master_ports[3].add),
    .m_wen_o(master_ports[3].wen),
    .m_wdata_o(master_ports[3].wdata),
    .m_be_o(master_ports[3].be),
    .m_gnt_i(master_ports[3].gnt),
    .m_r_valid_i(master_ports[3].r_valid),
    .m_r_rdata_i(master_ports[3].r_rdata),
    .m_r_opc_i(master_ports[3].r_opc),
    .cpu_owned_i(cpu_owned),
    .npu_owned_i(npu_owned),
    .reserved_i(reserved),
    .freeze_i(freeze | fault_mask),
    .supported_i(resource_supported_i),
    .resource_busy_o(source_busy[3]),
    .idle_o(source_idle[3]),
    .fault_o(source_fault[3]),
    .fault_addr_o(source_fault_addr[3]),
    .fault_reason_o(source_fault_reason[3])
  );
  soc_access_guard #(.SOURCE_ID(2), .PULP_N_I2C(udma_cfg_pkg::N_I2C), .PULP_N_I2S(udma_cfg_pkg::N_I2S)) i_source_guard_4 (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .task_active_i(task_active),
    .s_req_i(tcdm_debug.req),
    .s_add_i(tcdm_debug.add),
    .s_wen_i(tcdm_debug.wen),
    .s_wdata_i(tcdm_debug.wdata),
    .s_be_i(tcdm_debug.be),
    .s_gnt_o(tcdm_debug.gnt),
    .s_r_valid_o(tcdm_debug.r_valid),
    .s_r_rdata_o(tcdm_debug.r_rdata),
    .s_r_opc_o(tcdm_debug.r_opc),
    .m_req_o(master_ports[4].req),
    .m_add_o(master_ports[4].add),
    .m_wen_o(master_ports[4].wen),
    .m_wdata_o(master_ports[4].wdata),
    .m_be_o(master_ports[4].be),
    .m_gnt_i(master_ports[4].gnt),
    .m_r_valid_i(master_ports[4].r_valid),
    .m_r_rdata_i(master_ports[4].r_rdata),
    .m_r_opc_i(master_ports[4].r_opc),
    .cpu_owned_i(cpu_owned),
    .npu_owned_i(npu_owned),
    .reserved_i(reserved),
    .freeze_i(freeze | fault_mask),
    .supported_i(resource_supported_i),
    .resource_busy_o(source_busy[4]),
    .idle_o(source_idle[4]),
    .fault_o(source_fault[4]),
    .fault_addr_o(source_fault_addr[4]),
    .fault_reason_o(source_fault_reason[4])
  );
  soc_access_guard #(.SOURCE_ID(1), .PULP_N_I2C(udma_cfg_pkg::N_I2C), .PULP_N_I2S(udma_cfg_pkg::N_I2S)) i_source_guard_5 (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .task_active_i(task_active),
    .s_req_i(cu_tcdm.req),
    .s_add_i(cu_tcdm.add),
    .s_wen_i(cu_tcdm.wen),
    .s_wdata_i(cu_tcdm.wdata),
    .s_be_i(cu_tcdm.be),
    .s_gnt_o(cu_tcdm.gnt),
    .s_r_valid_o(cu_tcdm.r_valid),
    .s_r_rdata_o(cu_tcdm.r_rdata),
    .s_r_opc_o(cu_tcdm.r_opc),
    .m_req_o(master_ports[5].req),
    .m_add_o(master_ports[5].add),
    .m_wen_o(master_ports[5].wen),
    .m_wdata_o(master_ports[5].wdata),
    .m_be_o(master_ports[5].be),
    .m_gnt_i(master_ports[5].gnt),
    .m_r_valid_i(master_ports[5].r_valid),
    .m_r_rdata_i(master_ports[5].r_rdata),
    .m_r_opc_i(master_ports[5].r_opc),
    .cpu_owned_i(cpu_owned),
    .npu_owned_i(npu_owned),
    .reserved_i(reserved),
    .freeze_i(freeze | fault_mask),
    .supported_i(resource_supported_i),
    .resource_busy_o(source_busy[5]),
    .idle_o(source_idle[5]),
    .fault_o(source_fault[5]),
    .fault_addr_o(source_fault_addr[5]),
    .fault_reason_o(source_fault_reason[5])
  );
  assign cu_guard_idle = source_idle[5];
  assign guard_busy = source_busy[0] | source_busy[1] | source_busy[2] | source_busy[3] | source_busy[4] | source_busy[5] | {16{plug_busy}};
  // This is a platform cycle budget; it must cover the configured backend drain latency.
  soc_resource_mgr #(.TIMEOUT_CYCLES(NPU_RECLAIM_TIMEOUT_CYCLES)) i_resource_mgr (
    // CPU reclaim waits for backend drain before clearing the grant. Do not gate this
    // acknowledgement with npu_owned/freeze or with the mailbox completion ACK.
    .task_stop_ack_i(backend_quiesce_ack && control_idle && dma_idle && backend_idle && cu_guard_idle && !npu_busy_o),
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .present_i(resource_present_i),
    .supported_i(resource_supported_i),
    .periph_idle_i(resource_idle_i),
    .periph_fault_i(resource_fault_i | (resource_present_i & 16'h00ff & {16{source_fault[2] || source_fault[3]}})),
    .clock_ready_i(clock_ready),
    .guard_busy_i(guard_busy),
    .event_pending_i(event_pending),
    .task_active_i(task_active),
    .cpu_cmd_valid_i(cpu_cmd_valid),
    .cpu_cmd_ready_o(cpu_cmd_ready),
    .cpu_cmd_op_i(cpu_cmd_op),
    .cpu_cmd_mask_i(cpu_cmd_mask),
    .npu_cmd_valid_i(npu_cmd_valid),
    .npu_cmd_ready_o(npu_cmd_ready),
    .npu_cmd_op_i(npu_cmd_op),
    .npu_cmd_mask_i(npu_cmd_mask),
    .cpu_seq_o(cpu_seq),
    .cpu_result_o(cpu_result),
    .npu_seq_o(npu_seq),
    .npu_result_o(npu_result),
    .authorized_o(authorized),
    .cpu_owned_o(cpu_owned),
    .npu_owned_o(npu_owned),
    .reserved_o(reserved),
    .freeze_o(freeze),
    .stop_req_o(manager_stop_req),
    .fault_mask_o(fault_mask),
    .npu_stop_req_o(npu_stop_req),
    .fault_irq_o(manager_irq)
  );
  soc_resource_apb #(
    .PULP_N_I2C(udma_cfg_pkg::N_I2C),
    .PULP_N_I2S(udma_cfg_pkg::N_I2S),
    .PER_RESOURCE_MASK(PER_CLK_GATING_ENABLE ? PER_RESOURCE_MASK : 16'b0),
    .PER_CG_MASK(PER_CLK_GATING_ENABLE ? PER_CG_MASK : 32'b0)
  ) i_resource_apb (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .per_clk_ready_i(per_clk_ready_i),
    .per_wake_req_o(per_manager_wake_req),
    .psel_i(resource_ctrl.psel),
    .penable_i(resource_ctrl.penable),
    .pwrite_i(resource_ctrl.pwrite),
    .paddr_i(resource_ctrl.paddr[11:0]),
    .pwdata_i(resource_ctrl.pwdata),
    .pstrb_i(resource_ctrl.pstrb),
    .prdata_o(resource_ctrl.prdata),
    .pready_o(resource_ctrl.pready),
    .pslverr_o(resource_ctrl.pslverr),
    .cpu_cmd_valid_o(cpu_cmd_valid),
    .cpu_cmd_ready_i(cpu_cmd_ready),
    .cpu_cmd_op_o(cpu_cmd_op),
    .cpu_cmd_mask_o(cpu_cmd_mask),
    .npu_cmd_valid_o(npu_cmd_valid),
    .npu_cmd_ready_i(npu_cmd_ready),
    .npu_reclaim_i(npu_stop_req),
    .npu_cmd_op_o(npu_cmd_op),
    .npu_cmd_mask_o(npu_cmd_mask),
    .cpu_seq_i(cpu_seq),
    .cpu_result_i(cpu_result),
    .npu_seq_i(npu_seq),
    .npu_result_i(npu_result),
    .present_i(resource_present_i),
    .supported_i(resource_supported_i),
    .authorized_i(authorized),
    .cpu_owned_i(cpu_owned),
    .npu_owned_i(npu_owned),
    .reserved_i(reserved),
    .freeze_i(freeze | fault_mask),
    .periph_idle_i(resource_idle_i),
    .guard_busy_i(guard_busy),
    .event_pending_i(event_pending),
    .fault_mask_i(fault_mask),
    .fault_i(diag_fault_event),
    .fault_addr_i(fault_addr),
    .fault_source_i(fault_source),
    .fault_reason_i(fault_reason),
    .fault_irq_o(diagnostic_irq),
    .event_index_o(event_index),
    .cpu_event_index_o(cpu_event_index),
    .event_status_i(event_status),
    .cpu_event_status_i(cpu_event_status),
    .event_cmd_valid_o(event_cmd_valid),
    .event_cmd_id_o(event_cmd_id),
    .event_cmd_op_o(event_cmd_op),
    .event_cmd_error_i(event_cmd_error),
    .cg_set_valid_o(cg_set_valid_o),
    .cg_clr_valid_o(cg_clr_valid_o),
    .cg_set_mask_o(cg_set_mask_o),
    .cg_clr_mask_o(cg_clr_mask_o),
    .cg_value_i(udma_cg_value_i),
    .cg_ack_i(udma_cg_ack_i),
    .cfg_valid_o(cfg_valid),
    .cfg_write_o(cfg_write),
    .cfg_addr_o(cfg_addr),
    .cfg_wdata_o(cfg_wdata),
    .cfg_wstrb_o(cfg_be),
    .cfg_ready_i(cfg_ready),
    .cfg_rdata_i(cfg_rdata),
    .cfg_error_i(cfg_error)
  );
  // A disabled leaf and its low acknowledgement permit the shared root to stop.
  // Ungoverned leaves have no separate idle proof and keep PER on while enabled.
  assign per_sleep_resources = guard_busy | freeze | npu_owned | fault_mask |
                               resource_fault_i | event_pending;
  assign per_debug_flags_o = {|(per_sleep_resources & PER_RESOURCE_MASK),
                              per_sleep_ok, per_manager_wake_req, per_wake_req};
  soc_per_sleep_guard #(
    .PER_CG_MASK(PER_CG_MASK),
    .PER_RESOURCE_MASK(PER_RESOURCE_MASK)
  ) i_per_sleep_guard (
    .sleep_ok_i(PER_CLK_GATING_ENABLE && per_sleep_ok),
    .wake_req_i(per_wake_req || per_udma_wake_req_i || per_manager_wake_req),
    .cg_value_i(udma_cg_value_i),
    .cg_ack_i(udma_cg_ack_i),
    .resource_busy_i(per_sleep_resources),
    .sleep_req_o(per_sleep_req_o)
  );
  npu_event_collector #(.PULP_N_I2C(udma_cfg_pkg::N_I2C), .PULP_N_I2S(udma_cfg_pkg::N_I2S), .EVENT_SUPPORTED(160'hf | ((udma_cfg_pkg::N_I2S > 0) ? (160'h3 << (udma_cfg_pkg::PER_ID_I2S*4)) : 160'h0)), .EVENT_LEVEL(160'h0)) i_event_collector (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .raw_events_i(raw_soc_events_i),
    .npu_owned_i(npu_owned),
    .reserved_i(reserved),
    .freeze_i(freeze),
    .source_idle_i(resource_idle_i),
    .event_valid_o(soc_evt_valid),
    .event_id_o(soc_evt_id),
    .event_ready_i(soc_evt_ready),
    .resource_pending_o(event_pending),
    .suppress_events_o(suppress_events_o),
    .overflow_o(event_overflow),
    .command_error_o(event_cmd_error),
    .event_index_i(event_index),
    .cpu_event_index_i(cpu_event_index),
    .event_status_o(event_status),
    .cpu_event_status_o(cpu_event_status),
    .event_cmd_valid_i(event_cmd_valid),
    .event_cmd_id_i(event_cmd_id),
    .event_cmd_op_i(event_cmd_op)
  );
  // An original AXI master has no CU identity and cannot access management commands.
  soc_axi_ingress_guard #(.ID_WIDTH(AXI_IN_ID_WIDTH), .USER_WIDTH(AXI_USER_WIDTH)) i_original_axi_guard (
    .clk_i, .rst_ni, .autonomy_lock_i(udma_global_lock_o),
    .upstream(axi_master_plug), .downstream(dma_sources[0]),
    .peripheral_busy_o(plug_busy), .idle_o(plug_idle),
    .fault_o(plug_fault), .fault_addr_o(plug_fault_addr)
  );
  assign quiesce_req = (NPU_CU_ENABLE && npu_quiesce_req_i) || npu_stop_req;
  assign npu_quiesce_ack_o = mailbox_quiesce_ack && backend_quiesce_ack &&
      control_idle && dma_idle && backend_idle && npu_owned == 0 && freeze == 0;
  assign resource_stop_req_o = manager_stop_req | fault_mask;
  // A fault keeps the resource isolated and its drain clocks alive until reset.
  assign resource_managed_o = npu_owned | reserved | freeze | fault_mask;
  assign udma_global_lock_o = task_active || (|npu_owned) || (|reserved) || (|freeze) || (|fault_mask);
  assign all_fault = (|source_fault) || control_fault || dma_fault || plug_fault ||
      manager_irq || event_overflow;
  assign soc_control_fault_irq_o = diagnostic_irq || manager_irq || event_overflow;
  // Polling by a nonowner may return an error without aborting the owner's task.
  assign fault_levels = {event_overflow, manager_irq, plug_fault, control_fault, source_fault};
  assign new_faults = fault_levels & ~fault_levels_q;
  assign diag_fault_event = (|new_faults) || dma_fault;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) fault_levels_q <= 0;
    else fault_levels_q <= fault_levels;
  end
  always_comb begin
    fault_addr = 0; fault_source = 0; fault_reason = 0;
    if (dma_fault) begin fault_addr = dma_fault_addr[31:0]; fault_source = 6; fault_reason = 9; end
    else if (new_faults[6]) begin fault_addr = control_fault_addr; fault_source = 5; fault_reason = 10; end
    else if (new_faults[7]) begin fault_addr = plug_fault_addr; fault_source = 7; fault_reason = 9; end
    else begin
      for (int source_index = 5; source_index >= 0; source_index--) begin
        if (new_faults[source_index]) begin
          fault_addr = source_fault_addr[source_index]; fault_source = 4'(source_index);
          fault_reason = source_fault_reason[source_index];
        end
      end
    end
  end
  always_comb begin
    clock_ready = 16'hff00;
    clock_ready[0] = udma_cg_ack_i[udma_cfg_pkg::PER_ID_UART];
    clock_ready[1] = udma_cg_ack_i[udma_cfg_pkg::PER_ID_QSPIM];
    if (udma_cfg_pkg::N_I2C != 0) clock_ready[2] = udma_cg_ack_i[udma_cfg_pkg::PER_ID_I2C];
    if (udma_cfg_pkg::N_I2S != 0) clock_ready[4] = udma_cg_ack_i[udma_cfg_pkg::PER_ID_I2S];
    if (PER_CLK_GATING_ENABLE && !per_clk_ready_i) clock_ready &= ~PER_RESOURCE_MASK;
  end
// SOC_CHANGE END F026_B011 | annotated lines 596-1053
  // synthesis translate_off
  initial begin
    assert(NPU_CTRL_BASE[11:0]==0 &&
           NPU_CTRL_END>NPU_CTRL_BASE &&
           NPU_CTRL_END<`SOC_MEM_MAP_AXI_PLUG_END_ADDR)
      else $fatal(1,"Invalid NPU control window");
  end
  // synthesis translate_on

endmodule : soc_interconnect_wrap

