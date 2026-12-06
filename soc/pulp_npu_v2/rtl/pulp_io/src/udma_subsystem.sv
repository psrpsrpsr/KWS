/*
 * Copyright (C) 2018-2020 ETH Zurich, University of Bologna
 * Copyright and related rights are licensed under the Solderpad Hardware
 * License, Version 0.51 (the "License"); you may not use this file except in
 * compliance with the License.  You may obtain a copy of the License at
 *
 *                http://solderpad.org/licenses/SHL-0.51.
 *
 * Unless required by applicable law
 * or agreed to in writing, software, hardware and materials distributed under
 * this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
 * CONDITIONS OF ANY KIND, either express or implied. See the License for the
 * specific language governing permissions and limitations under the License.
 *
 * Alfio Di Mauro <adimauro@iis.ee.ethz.ch>
 *
 */

`define EXPORT_UDMA_STREAM(str_ch,port) \
    assign ``port``_req.addr = str_ch.addr; \
    assign ``port``_req.datasize = str_ch.datasize; \
    assign ``port``_req.data = str_ch.data; \
    assign ``port``_req.valid = str_ch.valid; \
    assign  str_ch.ready = ``port``_rsp.ready;

module udma_subsystem

    // signal bitwidths
    import udma_pkg::*;
    import uart_pkg::*;
    import qspi_pkg::*;
    import i2c_pkg::*;
    import i2s_pkg::*;
    // peripherals and channels configuration
    import udma_cfg_pkg::*;

#(
// SOC_CHANGE BEGIN F015_B001 | source lines 42-70 | annotated lines 44-72 | base lines 42-43
// SOC_CHANGE NOTE F015_B001 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
    parameter bit NPU_I2S_STREAM_ENABLE = 1'b0,
    // Select the SoC SYS root for the entire I2S peripheral clock domain.
    parameter bit I2S_USE_SOC_CLK = 1'b1,
    parameter APB_ADDR_WIDTH = 12  //APB slaves are 4KB by default
) (

  // Direct payload/ready use source stream_clk; active/fault are system-domain status.
  input logic i2s_stream_available_i,
  input logic i2s_stream_ready_i,
  output logic i2s_stream_clk_o,
  output logic [31:0] i2s_stream_data_o,
  output logic i2s_stream_valid_o,
  output logic i2s_stream_channel_o,
  output logic [31:0] i2s_stream_seq_o,
  output logic i2s_stream_active_o,
  output logic i2s_stream_fault_o,

    input  logic [15:0] resource_managed_i,
    input  logic [15:0] resource_stop_req_i,
    output logic [15:0] resource_present_o,
    output logic [15:0] resource_idle_o,
    output logic [15:0] resource_stop_ack_o,
    output logic [15:0] resource_supported_o,
    output logic [15:0] resource_fault_o,
    input  logic cg_set_valid_i,
    input  logic cg_clr_valid_i,
    input  logic [31:0] cg_set_mask_i,
    input  logic [31:0] cg_clr_mask_i,
    input  logic udma_global_lock_i,
    output logic [31:0] udma_cg_value_o,
    output logic [31:0] udma_cg_ack_o,
// SOC_CHANGE END F015_B001 | annotated lines 44-72

    // udma reset
    input  logic                       sys_resetn_i   ,
    input  logic                       periph_resetn_i,
    // udma core clock
    input  logic                       sys_clk_i      ,
    // peripheral clock
    input  logic                       periph_clk_i   ,

    // memory ports
    // read only port
    output logic                       L2_ro_wen_o    ,
    output logic                       L2_ro_req_o    ,
    input  logic                       L2_ro_gnt_i    ,
    output logic                [31:0] L2_ro_addr_o   ,
    output logic [L2_DATA_WIDTH/8-1:0] L2_ro_be_o     ,
    output logic   [L2_DATA_WIDTH-1:0] L2_ro_wdata_o  ,
    input  logic                       L2_ro_rvalid_i ,
    input  logic   [L2_DATA_WIDTH-1:0] L2_ro_rdata_i  ,

    // write only port
    output logic                       L2_wo_wen_o    ,
    output logic                       L2_wo_req_o    ,
    input  logic                       L2_wo_gnt_i    ,
    output logic                [31:0] L2_wo_addr_o   ,
    output logic   [L2_DATA_WIDTH-1:0] L2_wo_wdata_o  ,
    output logic [L2_DATA_WIDTH/8-1:0] L2_wo_be_o     ,
    input  logic                       L2_wo_rvalid_i ,
// SOC_CHANGE BEGIN F015_B002 | source lines 98-98 | annotated lines 103-103 | base insertion anchor after line 70
// SOC_CHANGE NOTE F015_B002 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
    input  logic                       L2_wo_error_i  ,
// SOC_CHANGE END F015_B002 | annotated lines 103-103
    input  logic   [L2_DATA_WIDTH-1:0] L2_wo_rdata_i  ,

    input  logic                       dft_test_mode_i,
    input  logic                       dft_cg_enable_i,


    input  logic  [APB_ADDR_WIDTH-1:0] udma_apb_paddr,
    input  logic                [31:0] udma_apb_pwdata,
    input  logic                       udma_apb_pwrite,
    input  logic                       udma_apb_psel,
    input  logic                       udma_apb_penable,
    output logic                [31:0] udma_apb_prdata,
    output logic                       udma_apb_pready,
    output logic                       udma_apb_pslverr,

    output logic           [31:0][3:0] events_o,
    input  logic                       event_valid_i,
    input  logic                 [7:0] event_data_i,
    output logic                       event_ready_o,

    //--- IO peripheral pads
    // UART
    output  uart_to_pad_t [N_UART-1:0] uart_to_pad,
    input   pad_to_uart_t [N_UART-1:0] pad_to_uart,
    // I2C
// SOC_CHANGE BEGIN F015_B003 | source lines 124-131 | annotated lines 132-139 | base lines 96-103
// SOC_CHANGE NOTE F015_B003 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
    output  i2c_to_pad_t  [ N_I2C_PAD-1:0] i2c_to_pad,
    input   pad_to_i2c_t  [ N_I2C_PAD-1:0] pad_to_i2c,
    // I2S
    output  i2s_to_pad_t  [ N_I2S_PAD-1:0]    i2s_to_pad,
    input   pad_to_i2s_t  [ N_I2S_PAD-1:0]    pad_to_i2s,
// SOC_CHANGE END F015_B003 | annotated lines 132-139
    // QSPI
    output  qspi_to_pad_t [ N_QSPIM-1:0] qspi_to_pad,
    input   pad_to_qspi_t [ N_QSPIM-1:0] pad_to_qspi
);

    // max 32 peripherals
    udma_evt_t [31:0] s_events;
    logic [1:0] s_rf_event;

    logic [N_PERIPHS-1:0]        s_clk_periphs_core;
    logic [N_PERIPHS-1:0]        s_clk_periphs_per;

    logic                 [31:0] s_periph_data_to;
    logic                  [4:0] s_periph_addr;
    logic                        s_periph_rwn;
    logic [N_PERIPHS-1:0] [31:0] s_periph_data_from;
    logic [N_PERIPHS-1:0]        s_periph_valid;
    logic [N_PERIPHS-1:0]        s_periph_ready;

    logic            [N_QSPIM-1:0] s_spi_eot;

    logic         [3:0] s_trigger_events;



// SOC_CHANGE BEGIN F015_B004 | source lines 181-189 | annotated lines 192-200 | base insertion anchor after line 152
// SOC_CHANGE NOTE F015_B004 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
    logic uart_idle, uart_stop_ack, uart_supported;
    logic i2s_supported;
    logic i2s_leaf_idle, i2s_leaf_stop_ack;
    logic [N_RX_LIN_CHANNELS-1:0] rx_managed, rx_cancel_req, rx_cancel_ack;
    logic [N_RX_LIN_CHANNELS-1:0] rx_window_done, rx_window_error, rx_path_idle;
    logic [N_RX_LIN_CHANNELS-1:0][31:0] rx_commit_count;
    logic [N_PERIPHS-1:0] s_periph_error;
    logic rx_pipeline_idle;
    logic [3:0] rx_writes_outstanding;
// SOC_CHANGE END F015_B004 | annotated lines 192-200
    assign L2_ro_wen_o   = 1'b1;
    assign L2_wo_wen_o   = 1'b0;

    assign L2_ro_be_o    =  'h0;
    assign L2_ro_wdata_o =  'h0;

    // udma channel declaration
    UDMA_LIN_CH lin_ch_rx[N_RX_LIN_CHANNELS-1:0](.clk_i(s_clk_periphs_core[0]));
    UDMA_LIN_CH lin_ch_tx[N_TX_LIN_CHANNELS-1:0](.clk_i(s_clk_periphs_core[0]));
    UDMA_EXT_CH ext_ch_rx[((N_RX_EXT_CHANNELS > 0) ? N_RX_EXT_CHANNELS : 1)-1:0](.clk_i(s_clk_periphs_core[0]));
    UDMA_EXT_CH ext_ch_tx[((N_TX_EXT_CHANNELS > 0) ? N_TX_EXT_CHANNELS : 1)-1:0](.clk_i(s_clk_periphs_core[0]));
    UDMA_EXT_CH str_ch_tx[        ((N_STREAMS > 0) ? N_STREAMS : 1)-1:0](.clk_i(s_clk_periphs_core[0]));

    // The interface declarations need one element even when no channels exist.
    if (N_RX_EXT_CHANNELS == 0) begin : gen_no_rx_ext
      assign ext_ch_rx[0].addr = '0;
      assign ext_ch_rx[0].datasize = '0;
      assign ext_ch_rx[0].destination = '0;
      assign ext_ch_rx[0].stream = '0;
      assign ext_ch_rx[0].stream_id = '0;
      assign ext_ch_rx[0].sot = 1'b0;
      assign ext_ch_rx[0].eot = 1'b0;
      assign ext_ch_rx[0].valid = 1'b0;
      assign ext_ch_rx[0].data = '0;
    end
    if (N_TX_EXT_CHANNELS == 0) begin : gen_no_tx_ext
      assign ext_ch_tx[0].req = 1'b0;
      assign ext_ch_tx[0].addr = '0;
      assign ext_ch_tx[0].datasize = '0;
      assign ext_ch_tx[0].destination = '0;
      assign ext_ch_tx[0].stream = '0;
      assign ext_ch_tx[0].stream_id = '0;
      assign ext_ch_tx[0].ready = 1'b0;
    end
    if (N_STREAMS == 0) begin : gen_no_stream_sink
      assign str_ch_tx[0].ready = 1'b0;
    end

    localparam logic [N_PERIPHS-1:0] PERIPH_SYS_CLK_MASK =
        I2S_USE_SOC_CLK ? I2S_SLOT_MASK[N_PERIPHS-1:0] : '0;

    udma_core #(
        .PERIPH_ACTIVE           ( ACTIVE_SLOT_MASK[N_PERIPHS-1:0] ),
        .PERIPH_USE_SYS_CLK      ( PERIPH_SYS_CLK_MASK  ),

        .N_RX_LIN_CHANNELS       ( N_RX_LIN_CHANNELS    ),
        .N_TX_LIN_CHANNELS       ( N_TX_LIN_CHANNELS    ),

        .N_RX_EXT_CHANNELS       ( N_RX_EXT_CHANNELS    ),
        .N_TX_EXT_CHANNELS       ( N_TX_EXT_CHANNELS    ),

        .N_STREAMS               ( N_STREAMS            ),
        .N_PERIPHS               ( N_PERIPHS            ),
        .APB_ADDR_WIDTH          ( APB_ADDR_WIDTH       )

    ) i_udmacore (

        .sys_clk_i               ( sys_clk_i            ),
        .per_clk_i               ( periph_clk_i         ),

        .dft_cg_enable_i         ( dft_cg_enable_i      ),

// SOC_CHANGE BEGIN F015_B005 | source lines 222-228 | annotated lines 236-242 | base insertion anchor after line 184
// SOC_CHANGE NOTE F015_B005 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
        .global_lock_i(udma_global_lock_i),
        .cg_set_valid_i(cg_set_valid_i),
        .cg_clr_valid_i(cg_clr_valid_i),
        .cg_set_mask_i(cg_set_mask_i[N_PERIPHS-1:0]),
        .cg_clr_mask_i(cg_clr_mask_i[N_PERIPHS-1:0]),
        .cg_value_o(udma_cg_value_o[N_PERIPHS-1:0]),
        .cg_ack_o(udma_cg_ack_o[N_PERIPHS-1:0]),
// SOC_CHANGE END F015_B005 | annotated lines 236-242
        .HRESETn                 ( sys_resetn_i         ),
        .per_rstn_i              ( periph_resetn_i      ),

        .PADDR                   ( udma_apb_paddr       ),
        .PWDATA                  ( udma_apb_pwdata      ),
        .PWRITE                  ( udma_apb_pwrite      ),
        .PSEL                    ( udma_apb_psel        ),
        .PENABLE                 ( udma_apb_penable     ),
        .PRDATA                  ( udma_apb_prdata      ),
        .PREADY                  ( udma_apb_pready      ),
        .PSLVERR                 ( udma_apb_pslverr     ),

        .periph_per_clk_o        ( s_clk_periphs_per    ),
        .periph_sys_clk_o        ( s_clk_periphs_core   ),

        .event_valid_i           ( event_valid_i        ),
        .event_data_i            ( event_data_i         ),
        .event_ready_o           ( event_ready_o        ),

        .event_o                 ( s_trigger_events     ),

        .periph_data_to_o        ( s_periph_data_to     ),
        .periph_addr_o           ( s_periph_addr        ),
        .periph_data_from_i      ( s_periph_data_from   ),
// SOC_CHANGE BEGIN F015_B006 | source lines 252-252 | annotated lines 269-269 | base insertion anchor after line 207
// SOC_CHANGE NOTE F015_B006 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
        .periph_error_i          ( s_periph_error        ),
// SOC_CHANGE END F015_B006 | annotated lines 269-269
        .periph_ready_i          ( s_periph_ready       ),
        .periph_valid_o          ( s_periph_valid       ),
        .periph_rwn_o            ( s_periph_rwn         ),

        .tx_l2_req_o             ( L2_ro_req_o          ),
        .tx_l2_gnt_i             ( L2_ro_gnt_i          ),
        .tx_l2_addr_o            ( L2_ro_addr_o         ),
        .tx_l2_rdata_i           ( L2_ro_rdata_i        ),
        .tx_l2_rvalid_i          ( L2_ro_rvalid_i       ),

// SOC_CHANGE BEGIN F015_B007 | source lines 263-272 | annotated lines 283-292 | base insertion anchor after line 217
// SOC_CHANGE NOTE F015_B007 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
        .rx_pipeline_idle_o(rx_pipeline_idle),
        .rx_l2_rvalid_i(L2_wo_rvalid_i),
        .rx_l2_error_i(L2_wo_error_i),
        .rx_managed_i(rx_managed),
        .rx_cancel_req_i(rx_cancel_req),
        .rx_cancel_ack_o(rx_cancel_ack),
        .rx_window_done_o(rx_window_done),
        .rx_window_error_o(rx_window_error),
        .rx_path_idle_o(rx_path_idle),
        .rx_commit_count_o(rx_commit_count),
// SOC_CHANGE END F015_B007 | annotated lines 283-292
        .rx_l2_req_o             ( L2_wo_req_o          ),
        .rx_l2_gnt_i             ( L2_wo_gnt_i          ),
        .rx_l2_addr_o            ( L2_wo_addr_o         ),
        .rx_l2_be_o              ( L2_wo_be_o           ),
        .rx_l2_wdata_o           ( L2_wo_wdata_o        ),

        //--- stream channels connections
        .str_ch_tx               ( str_ch_tx            ),
        //--- Tx lin channels connections
        .lin_ch_tx               ( lin_ch_tx            ),
        //--- Rx lin channels connections
        .lin_ch_rx               ( lin_ch_rx            ),
        //--- Rx ext channels connections
        .ext_ch_rx               ( ext_ch_rx            ),
        //--- Tx ext channels connections
        .ext_ch_tx               ( ext_ch_tx            )

    );

// SOC_CHANGE BEGIN F015_B008 | source lines 292-332 | annotated lines 315-355 | base lines 237-240
// SOC_CHANGE NOTE F015_B008 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
    assign udma_cg_value_o[31:N_PERIPHS] = '0;
    assign udma_cg_ack_o[31:N_PERIPHS] = '0;
    assign resource_present_o = {5'b0, 3'b111, 3'b000,
        (N_I2S > 0), 1'b0, (N_I2C > 0), (N_QSPIM > 0), (N_UART > 0)};
    // Only resources with a complete drain contract advertise support.
    assign resource_supported_o = ((N_UART > 0 && uart_supported) ? 16'h0001 : 16'h0000) |
                                  ((N_I2S > 0 && i2s_supported) ? 16'h0010 : 16'h0000);
    assign resource_idle_o[15:5] = '0;
    assign resource_idle_o[3:1] = '0;
    assign resource_stop_ack_o[15:5] = '0;
    assign resource_stop_ack_o[3:1] = '0;
    assign resource_fault_o[15:5] = '0;
    assign resource_fault_o[3:1] = '0;

    always_ff @(posedge sys_clk_i or negedge sys_resetn_i) begin
      if (!sys_resetn_i) rx_writes_outstanding <= '0;
      else case ({L2_wo_req_o && L2_wo_gnt_i, L2_wo_rvalid_i})
        2'b10: rx_writes_outstanding <= rx_writes_outstanding + 1'b1;
        2'b01: rx_writes_outstanding <= rx_writes_outstanding - 1'b1;
        default: ;
      endcase
    end
    // Shared RX queue draining is deliberately conservative across CPU resources.
    assign resource_idle_o[0] = uart_idle && rx_pipeline_idle && (rx_writes_outstanding == 0);
    assign resource_stop_ack_o[0] = uart_stop_ack && resource_idle_o[0];

    for (genvar slot = 0; slot < N_PERIPHS; slot++) begin : gen_periph_slots
      if (!ACTIVE_SLOT_MASK[slot]) begin : gen_unpopulated
        assign s_periph_data_from[slot] = '0;
        assign s_periph_ready[slot] = 1'b1;
        assign s_periph_error[slot] = 1'b1;
        assign s_events[slot] = '0;
      end else if (slot != PER_ID_UART &&
                   !(slot >= PER_ID_I2S && slot < PER_ID_I2S + N_I2S)) begin : gen_no_cfg_error
        assign s_periph_error[slot] = 1'b0;
      end
    end

    for (genvar slot = N_PERIPHS; slot < 32; slot++) begin : gen_extra_events
      if (!(slot >= I2C_EXTRA_EVENT_BASE && slot < I2C_EXTRA_EVENT_BASE + N_I2C)) begin : gen_unpopulated
        assign s_events[slot] = '0;
      end
    end

    // UART Peripheral
    udma_evt_t [N_UART-1:0] s_evt_uart;
    for (genvar g_uart=0;g_uart<N_UART;g_uart++) begin: uart
        udma_uart_wrap i_udma_uart_wrap (
            .managed_i (resource_managed_i[0]),
            .cfg_error_o (s_periph_error[PER_ID_UART + g_uart]),
            .stop_req_i (resource_stop_req_i[0]),
            .supported_o (uart_supported),
            .idle_o (uart_idle),
            .stop_ack_o (uart_stop_ack),
            .fault_o (resource_fault_o[0]),
// SOC_CHANGE END F015_B008 | annotated lines 315-355
            .sys_clk_i   ( s_clk_periphs_core[PER_ID_UART + g_uart] ),
            .periph_clk_i( s_clk_periphs_per[ PER_ID_UART + g_uart] ),
            .rstn_i      ( sys_resetn_i                             ),
            .periph_rstn_i( periph_resetn_i                         ),
            .cfg_data_i  ( s_periph_data_to                         ),
            .cfg_addr_i  ( s_periph_addr                            ),
            .cfg_valid_i ( s_periph_valid[    PER_ID_UART + g_uart] ),
            .cfg_rwn_i   ( s_periph_rwn                             ),
            .cfg_ready_o ( s_periph_ready[    PER_ID_UART + g_uart] ),
            .cfg_data_o  ( s_periph_data_from[PER_ID_UART + g_uart] ),
            .events_i    ( 4'b0000                                  ), // UART do not receive events
            .events_o    ( s_evt_uart[                      g_uart] ),
            // pads
            .uart_to_pad ( uart_to_pad[                     g_uart] ),
            .pad_to_uart ( pad_to_uart[                     g_uart] ),
            // data channels
            .rx_ch       ( lin_ch_rx[CH_ID_LIN_RX_UART + g_uart:CH_ID_LIN_RX_UART + g_uart] ),
            .tx_ch       ( lin_ch_tx[CH_ID_LIN_TX_UART + g_uart:CH_ID_LIN_TX_UART + g_uart] )
        );
        // bind uart events
        assign s_events[PER_ID_UART + g_uart] = s_evt_uart[g_uart];
    end: uart

    // I2C Peripheral
// SOC_CHANGE BEGIN F015_B009 | source lines 356-361 | annotated lines 382-387 | base lines 264-269
// SOC_CHANGE NOTE F015_B009 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
    udma_evt_t [N_I2C_PAD-1:0] s_evt_i2c;
    logic s_evt_i2c_nack[N_I2C_PAD-1:0]; // The original structure of the udma
                                     // reserved 4 events for each peripheral.
                                     // The I2C uses more so we create extra
                                     // signals for them
    logic s_evt_i2c_err[N_I2C_PAD-1:0];
// SOC_CHANGE END F015_B009 | annotated lines 382-387
    for (genvar g_i2c = 0; g_i2c < N_I2C; g_i2c++) begin: i2c
      udma_i2c_wrap i_udma_i2c_wrap (
        .sys_clk_i   ( s_clk_periphs_core[PER_ID_I2C + g_i2c] ),
        .periph_clk_i( s_clk_periphs_per[ PER_ID_I2C + g_i2c] ),
        .rstn_i      ( sys_resetn_i                           ),
        .cfg_data_i  ( s_periph_data_to                       ),
        .cfg_addr_i  ( s_periph_addr                          ),
        .cfg_valid_i ( s_periph_valid[    PER_ID_I2C + g_i2c] ),
        .cfg_rwn_i   ( s_periph_rwn                           ),
        .cfg_ready_o ( s_periph_ready[    PER_ID_I2C + g_i2c] ),
        .cfg_data_o  ( s_periph_data_from[PER_ID_I2C + g_i2c] ),
        .events_o    ( s_evt_i2c[                      g_i2c] ),
        .err_o       ( s_evt_i2c_err[g_i2c]                   ),
        .nack_o      ( s_evt_i2c_nack[g_i2c]                  ),
        .events_i    ( s_trigger_events                       ),
        //pads
        .i2c_to_pad ( i2c_to_pad[ g_i2c]                      ),
        .pad_to_i2c ( pad_to_i2c[ g_i2c]                      ),
        // data channels
        .rx_ch       ( lin_ch_rx[    CH_ID_LIN_RX_I2C + g_i2c:    CH_ID_LIN_RX_I2C + g_i2c] ),
        .tx_ch       ( lin_ch_tx[    CH_ID_LIN_TX_I2C + g_i2c:    CH_ID_LIN_TX_I2C + g_i2c] ),
        .cmd_ch      ( lin_ch_tx[CH_ID_LIN_TX_CMD_I2C + g_i2c:CH_ID_LIN_TX_CMD_I2C + g_i2c] )
      );
      // bind i2c events
      assign s_events[PER_ID_I2C + g_i2c] = s_evt_i2c[g_i2c];
      // bind the additional i2c events to the end of the events array to not
      // alter the existing ID assignment of all other peripherals
      assign s_events[I2C_EXTRA_EVENT_BASE + g_i2c] = {2'b0, s_evt_i2c_nack[g_i2c], s_evt_i2c_err[g_i2c]};
    end: i2c


// SOC_CHANGE BEGIN F015_B010 | source lines 415-463 | annotated lines 444-492 | base lines 323-329
// SOC_CHANGE NOTE F015_B010 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
    // Only actual I2S channels use the finite-window commit/cancel contract.
    for (genvar channel = 0; channel < N_RX_LIN_CHANNELS; channel++) begin : gen_rx_management
      if (N_I2S > 0 && channel >= CH_ID_LIN_RX_I2S && channel < CH_ID_LIN_RX_I2S + N_I2S) begin
        assign rx_managed[channel] = resource_managed_i[4];
      end else begin
        assign rx_managed[channel] = 1'b0;
        assign rx_cancel_req[channel] = 1'b0;
      end
    end

    // I2S Peripheral
    udma_evt_t [N_I2S_PAD-1:0] s_evt_i2s;
    for (genvar g_i2s = 0; g_i2s < N_I2S; g_i2s++) begin :gen_i2s
      logic stream_clk;
      logic [31:0] stream_data;
      logic stream_valid;
      logic stream_channel;
      logic [31:0] stream_seq;
      logic stream_active;
      logic stream_fault;
      udma_i2s_wrap i_udma_i2s_wrap (
          .stream_available_i(NPU_I2S_STREAM_ENABLE && (g_i2s == 0) && i2s_stream_available_i),
          .stream_ready_i(NPU_I2S_STREAM_ENABLE && (g_i2s == 0) && i2s_stream_ready_i),
          .stream_clk_o(stream_clk),
          .stream_data_o(stream_data),
          .stream_valid_o(stream_valid),
          .stream_channel_o(stream_channel),
          .stream_seq_o(stream_seq),
          .stream_active_o(stream_active),
          .stream_fault_o(stream_fault),
          .managed_i(resource_managed_i[4]),
          .cfg_error_o(s_periph_error[PER_ID_I2S + g_i2s]),
          .stop_req_i(resource_stop_req_i[4]),
          .supported_o(i2s_supported),
          .idle_o(i2s_leaf_idle),
          .stop_ack_o(i2s_leaf_stop_ack),
          .rx_window_done_i(rx_window_done[CH_ID_LIN_RX_I2S + g_i2s]),
          .rx_window_error_i(rx_window_error[CH_ID_LIN_RX_I2S + g_i2s]),
          .rx_path_idle_i(rx_path_idle[CH_ID_LIN_RX_I2S + g_i2s]),
          .rx_commit_count_i(rx_commit_count[CH_ID_LIN_RX_I2S + g_i2s]),
          .rx_cancel_ack_i(rx_cancel_ack[CH_ID_LIN_RX_I2S + g_i2s]),
          .rx_cancel_req_o(rx_cancel_req[CH_ID_LIN_RX_I2S + g_i2s]),
          // soc_peripherals rejects partial APB writes before asserting PSEL.
          .cfg_be_i(4'hf),
          .fault_o(resource_fault_o[4]),
// SOC_CHANGE END F015_B010 | annotated lines 444-492
          .sys_clk_i   ( s_clk_periphs_core[PER_ID_I2S + g_i2s] ),
          .periph_clk_i( s_clk_periphs_per[ PER_ID_I2S + g_i2s] ),
          .rstn_i      ( sys_resetn_i                           ),
          .dft_test_mode_i(dft_test_mode_i                      ),
          .dft_cg_enable_i(dft_cg_enable_i                      ),
          .cfg_data_i  ( s_periph_data_to                       ),
          .cfg_addr_i  ( s_periph_addr                          ),
          .cfg_valid_i ( s_periph_valid[PER_ID_I2S + g_i2s]     ),
          .cfg_rwn_i   ( s_periph_rwn                           ),
          .cfg_ready_o ( s_periph_ready[PER_ID_I2S + g_i2s]     ),
          .cfg_data_o  ( s_periph_data_from[PER_ID_I2S + g_i2s] ),
          .events_o    ( s_evt_i2s[g_i2s]                       ),
          .events_i    ( s_trigger_events                       ),
          // pads
          .i2s_to_pad ( i2s_to_pad[g_i2s]                       ),
          .pad_to_i2s ( pad_to_i2s[g_i2s]                       ),
          // channels
          .tx_ch       ( lin_ch_tx[CH_ID_LIN_TX_I2S + g_i2s:    CH_ID_LIN_TX_I2S + g_i2s]     ),
          .rx_ch       ( lin_ch_rx[CH_ID_LIN_RX_I2S + g_i2s:    CH_ID_LIN_RX_I2S + g_i2s]     )
      );
// SOC_CHANGE BEGIN F015_B011 | source lines 484-498 | annotated lines 516-530 | base insertion anchor after line 349
// SOC_CHANGE NOTE F015_B011 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
      assign s_events[PER_ID_I2S + g_i2s] = s_evt_i2s[g_i2s];
      if (g_i2s == 0) begin : gen_stream_output
        assign i2s_stream_clk_o = NPU_I2S_STREAM_ENABLE ? stream_clk : '0;
        assign i2s_stream_data_o = NPU_I2S_STREAM_ENABLE ? stream_data : '0;
        assign i2s_stream_valid_o = NPU_I2S_STREAM_ENABLE ? stream_valid : '0;
        assign i2s_stream_channel_o = NPU_I2S_STREAM_ENABLE ? stream_channel : '0;
        assign i2s_stream_seq_o = NPU_I2S_STREAM_ENABLE ? stream_seq : '0;
        assign i2s_stream_active_o = NPU_I2S_STREAM_ENABLE ? stream_active : '0;
        assign i2s_stream_fault_o = NPU_I2S_STREAM_ENABLE ? stream_fault : '0;
      end

      assign resource_idle_o[4] = i2s_leaf_idle && rx_path_idle[CH_ID_LIN_RX_I2S + g_i2s] &&
                                      !lin_ch_rx[CH_ID_LIN_RX_I2S + g_i2s].en &&
                                      !lin_ch_rx[CH_ID_LIN_RX_I2S + g_i2s].pending;
      assign resource_stop_ack_o[4] = i2s_leaf_stop_ack && resource_idle_o[4];
// SOC_CHANGE END F015_B011 | annotated lines 516-530
    end

    // QSPI Peripheral
    udma_evt_t [N_QSPIM-1:0] s_evt_qspi;
    for (genvar g_qspi = 0; g_qspi < N_QSPIM; g_qspi++) begin: qspi
        udma_qspi_wrap i_udma_qspi_wrap (
            .sys_clk_i   ( s_clk_periphs_core[PER_ID_QSPIM + g_qspi] ),
            .periph_clk_i( s_clk_periphs_per[ PER_ID_QSPIM + g_qspi] ),
            .rstn_i      ( sys_resetn_i                              ),
            .periph_rstn_i( periph_resetn_i                          ),
            .dft_test_mode_i(dft_test_mode_i                         ),
            .dft_cg_enable_i(dft_cg_enable_i                         ),
            .cfg_data_i  ( s_periph_data_to                          ),
            .cfg_addr_i  ( s_periph_addr                             ),
            .cfg_valid_i ( s_periph_valid[    PER_ID_QSPIM + g_qspi] ),
            .cfg_rwn_i   ( s_periph_rwn                              ),
            .cfg_ready_o ( s_periph_ready[    PER_ID_QSPIM + g_qspi] ),
            .cfg_data_o  ( s_periph_data_from[PER_ID_QSPIM + g_qspi] ),
            .events_o    ( s_evt_qspi[                       g_qspi] ),
            .events_i    ( s_trigger_events                          ),
            // pads
            .qspi_to_pad ( qspi_to_pad[                      g_qspi] ),
            .pad_to_qspi ( pad_to_qspi[                      g_qspi] ),
            // channels
            .tx_ch       ( lin_ch_tx[    CH_ID_LIN_TX_QSPIM + g_qspi:    CH_ID_LIN_TX_QSPIM + g_qspi] ),
            .rx_ch       ( lin_ch_rx[    CH_ID_LIN_RX_QSPIM + g_qspi:    CH_ID_LIN_RX_QSPIM + g_qspi] ),
            .cmd_ch      ( lin_ch_tx[CH_ID_LIN_TX_CMD_QSPIM + g_qspi:CH_ID_LIN_TX_CMD_QSPIM + g_qspi] )

        );
        // bind qspi events
        assign s_events[PER_ID_QSPIM + g_qspi] = s_evt_qspi[g_qspi];
    end: qspi

// SOC_CHANGE BEGIN F015_B013 | source lines 649-668 | annotated lines 687-706 | base insertion anchor after line 499
// SOC_CHANGE NOTE F015_B013 | Integrate managed UART/I2S lifecycle, RX commit feedback and direct stream routing.
    if (N_I2C == 0) begin : gen_no_i2c
      assign i2c_to_pad = '0;
    end
    if (N_I2S == 0) begin : gen_no_i2s
      assign i2s_stream_clk_o = '0;
      assign i2s_stream_data_o = '0;
      assign i2s_stream_valid_o = '0;
      assign i2s_stream_channel_o = '0;
      assign i2s_stream_seq_o = '0;
      assign i2s_stream_active_o = '0;
      assign i2s_stream_fault_o = '0;
      assign i2s_to_pad = '0;
      assign i2s_supported = 1'b0;
      assign i2s_leaf_idle = 1'b0;
      assign i2s_leaf_stop_ack = 1'b0;
      assign resource_idle_o[4] = 1'b0;
      assign resource_stop_ack_o[4] = 1'b0;
      assign resource_fault_o[4] = 1'b0;
    end

// SOC_CHANGE END F015_B013 | annotated lines 687-706
    // assign output events
    assign events_o  = s_events;

endmodule
