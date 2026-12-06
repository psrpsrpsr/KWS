// Copyright 2018 ETH Zurich and University of Bologna.
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.

///////////////////////////////////////////////////////////////////////////////
//
// Description: UART top level
//
///////////////////////////////////////////////////////////////////////////////
//
// Authors    : Antonio Pullini (pullinia@iis.ee.ethz.ch)
//
///////////////////////////////////////////////////////////////////////////////

module udma_uart_top 
    import udma_pkg::*;

    #(
    parameter L2_AWIDTH_NOAL = 12,
    parameter TRANS_SIZE     = 16
) (
    input  logic                      sys_clk_i,
    input  logic                      periph_clk_i,
	input  logic   	                  rstn_i,
    input  logic                      periph_rstn_i,

	input  logic                      uart_rx_i,
	output logic                      uart_tx_o,

// SOC_CHANGE BEGIN F051_B001 | source lines 35-42 | annotated lines 37-44 | base insertion anchor after line 34
// SOC_CHANGE NOTE F051_B001 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
    input  logic                      managed_i,
    output logic                      cfg_error_o,
    input  logic                      stop_req_i,
    output logic                      supported_o,
    output logic                      engine_idle_o,
    output logic                      fifo_empty_o,
    output logic                      stopped_o,
    output logic                      fault_o,
// SOC_CHANGE END F051_B001 | annotated lines 37-44
    output logic                      rx_char_event_o,
    output logic                      err_event_o,

	input  logic               [31:0] cfg_data_i,
	input  logic                [4:0] cfg_addr_i,
	input  logic                      cfg_valid_i,
	input  logic                      cfg_rwn_i,
	output logic                      cfg_ready_o,
    output logic               [31:0] cfg_data_o,

    output logic [L2_AWIDTH_NOAL-1:0] cfg_rx_startaddr_o,
    output logic     [TRANS_SIZE-1:0] cfg_rx_size_o,
    output logic                [1:0] cfg_rx_datasize_o,
    output logic                      cfg_rx_continuous_o,
    output logic                      cfg_rx_en_o,
    output logic                      cfg_rx_clr_o,
    input  logic                      cfg_rx_en_i,
    input  logic                      cfg_rx_pending_i,
    input  logic [L2_AWIDTH_NOAL-1:0] cfg_rx_curr_addr_i,
    input  logic     [TRANS_SIZE-1:0] cfg_rx_bytes_left_i,
    output ch_dest_t                  cfg_rx_dest_o,

    output logic [L2_AWIDTH_NOAL-1:0] cfg_tx_startaddr_o,
    output logic     [TRANS_SIZE-1:0] cfg_tx_size_o,
    output logic                [1:0] cfg_tx_datasize_o,
    output logic                      cfg_tx_continuous_o,
    output logic                      cfg_tx_en_o,
    output logic                      cfg_tx_clr_o,
    input  logic                      cfg_tx_en_i,
    input  logic                      cfg_tx_pending_i,
    input  logic [L2_AWIDTH_NOAL-1:0] cfg_tx_curr_addr_i,
    input  logic     [TRANS_SIZE-1:0] cfg_tx_bytes_left_i,

    output logic                      data_tx_req_o,
    input  logic                      data_tx_gnt_i,
    output logic                [1:0] data_tx_datasize_o,
    input  logic               [31:0] data_tx_i,
    input  logic                      data_tx_valid_i,
    output logic                      data_tx_ready_o,
             
    output logic                [1:0] data_rx_datasize_o,
    output logic               [31:0] data_rx_o,
    output logic                      data_rx_valid_o,
    input  logic                      data_rx_ready_i

);

// SOC_CHANGE BEGIN F051_B002 | source lines 90-103 | annotated lines 95-108 | base insertion anchor after line 81
// SOC_CHANGE NOTE F051_B002 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
    logic tx_fifo_empty, tx_dc_empty_sys, tx_dc_empty_per;
    logic rx_dc_empty_per, rx_dc_empty_sys;
    logic [1:0] stop_sync;
    logic [1:0] tx_fifo_empty_sync;
    logic [1:0] per_empty_sync;
    logic [1:0] per_stopped_sync;
    logic per_empty, per_stopped;
    logic r_per_empty_q, r_per_stopped_q, r_event_idle_per_q;
    logic [1:0] r_uart_status_q;
    logic r_stop_req_sys_q, r_tx_fifo_empty_sys_q;
    logic [2:0] event_pending;
    logic [1:0] event_idle_sync;
    logic event_idle_per;
    logic rx_continuous, tx_continuous, rx_enable, tx_enable, rx_clear;
    logic rx_cancel;
    logic r_fault;
    logic r_receive_stopped;
// SOC_CHANGE END F051_B002 | annotated lines 95-108
    logic               [1:0]  s_uart_status;
    logic                      s_uart_stop_bits;
    logic                      s_uart_parity_en;
    logic              [15:0]  s_uart_div;
    logic               [1:0]  s_uart_bits;
    logic                      s_uart_rx_clean_fifo;
    (* ASYNC_REG = "TRUE" *) logic [1:0] r_rx_clean_per_sync;
    logic                      s_rx_src_rstn;
    logic                      s_uart_rx_polling_en;
    logic                      s_uart_rx_irq_en;
    logic                      s_uart_err_irq_en;
    logic                      s_uart_en_rx;
    logic                      s_uart_en_tx;
    logic                      s_data_rx_ready_mux;
    logic                      s_data_rx_ready;

    logic         s_data_tx_valid;
    logic         s_data_tx_ready;
    logic   [7:0] s_data_tx;
    logic         s_data_tx_dc_valid;
    logic         s_data_tx_dc_ready;
    logic   [7:0] s_data_tx_dc;
    logic         s_data_rx_dc_valid;
    logic         s_data_rx_dc_ready;
    logic   [7:0] s_data_rx_dc;

    logic         r_uart_stop_bits;
    logic         r_uart_parity_en;
    logic [15:0]  r_uart_div;
    logic  [1:0]  r_uart_bits;

    logic  [2:0]  r_uart_en_rx_sync;
    logic  [2:0]  r_uart_en_tx_sync;

    logic         s_uart_tx_sample;
    logic         s_uart_rx_sample;

    logic [1:0] [1:0] r_status_sync;

    logic         s_err_rx_overflow;
    logic         s_err_rx_overflow_sync;
    logic         s_err_rx_parity;
    logic         s_err_rx_parity_sync;
    logic         s_rx_char_event;
    logic         s_rx_char_event_sync;

// SOC_CHANGE BEGIN F051_B003 | source lines 148-207 | annotated lines 156-215 | base insertion anchor after line 125
// SOC_CHANGE NOTE F051_B003 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
    // A producer acknowledges STOP only after its character and event queues settle.
    assign per_empty = tx_fifo_empty_sync[1] && tx_dc_empty_per && rx_dc_empty_per;
    assign event_idle_per = !(|event_pending) && !s_rx_char_event &&
                            !s_err_rx_overflow && !s_err_rx_parity;
    assign per_stopped = (stop_sync[1] || !r_uart_en_rx_sync[2]) && !(|s_uart_status) &&
                         !s_data_rx_dc_valid && event_idle_per;
    assign engine_idle_o = per_stopped_sync[1] && event_idle_sync[1];
    assign fifo_empty_o = tx_fifo_empty && tx_dc_empty_sys && rx_dc_empty_sys && per_empty_sync[1];
    // The managed contract uses DMA reception; polling data needs CPU consumption.
    assign supported_o = !s_uart_rx_polling_en && !s_uart_rx_irq_en;
    assign stopped_o = supported_o && engine_idle_o && fifo_empty_o;
    // A managed owner cannot discard data, change routing, or leave DMA mode.
    always_comb begin
      cfg_error_o = 1'b0;
      if (managed_i && !cfg_rwn_i) begin
        case (cfg_addr_i)
          5'h00, 5'h01, 5'h04, 5'h05: ;
          5'h02, 5'h06: cfg_error_o = cfg_data_i[6];
          5'h09: cfg_error_o = cfg_data_i[5] || cfg_data_i[4] || !stopped_o ||
                              cfg_rx_en_i || cfg_rx_pending_i || cfg_tx_en_i || cfg_tx_pending_i;
          5'h0b: cfg_error_o = cfg_data_i[0];
          5'h0e: cfg_error_o = (cfg_data_i != 0);
          default: cfg_error_o = 1'b1;
        endcase
      end
    end
    assign rx_cancel = stop_req_i && stopped_o;
    assign cfg_rx_clr_o = rx_clear || rx_cancel;
    assign cfg_rx_continuous_o = rx_continuous && !stop_req_i;
    assign cfg_tx_continuous_o = tx_continuous && !stop_req_i;
    assign cfg_rx_en_o = rx_enable && !stop_req_i;
    assign cfg_tx_en_o = tx_enable && !stop_req_i;
    assign fault_o = r_fault;
    always_ff @(posedge sys_clk_i or negedge rstn_i) begin
      if (!rstn_i) begin
        per_empty_sync <= '0;
        per_stopped_sync <= '0;
        event_idle_sync <= '0;
        r_fault <= 1'b0;
        r_receive_stopped <= 1'b0;
        r_stop_req_sys_q <= 1'b0;
        r_tx_fifo_empty_sys_q <= 1'b0;
      end else begin
        if (stop_req_i) r_receive_stopped <= 1'b1;
        else if (cfg_valid_i && !cfg_error_o && !cfg_rwn_i && (cfg_addr_i == 5'h09))
          r_receive_stopped <= 1'b0;
        r_stop_req_sys_q <= stop_req_i || r_receive_stopped;
        r_tx_fifo_empty_sys_q <= tx_fifo_empty;
        per_empty_sync <= {per_empty_sync[0], r_per_empty_q};
        per_stopped_sync <= {per_stopped_sync[0], r_per_stopped_q};
        event_idle_sync <= {event_idle_sync[0], r_event_idle_per_q};
        if (s_err_rx_overflow_sync || s_err_rx_parity_sync) r_fault <= 1'b1;
      end
    end
    always_ff @(posedge periph_clk_i or negedge periph_rstn_i) begin
      if (!periph_rstn_i) begin
        stop_sync <= '0;
        tx_fifo_empty_sync <= '0;
        r_rx_clean_per_sync <= '0;
        r_per_empty_q <= 1'b0;
        r_per_stopped_q <= 1'b0;
        r_event_idle_per_q <= 1'b0;
        r_uart_status_q <= 2'b00;
      end else begin
        stop_sync <= {stop_sync[0], r_stop_req_sys_q};
        tx_fifo_empty_sync <= {tx_fifo_empty_sync[0], r_tx_fifo_empty_sys_q};
        r_rx_clean_per_sync <= {r_rx_clean_per_sync[0], s_uart_rx_clean_fifo};
        r_per_empty_q <= per_empty;
        r_per_stopped_q <= per_stopped;
        r_event_idle_per_q <= event_idle_per;
        r_uart_status_q <= s_uart_status;
      end
    end
    assign s_rx_src_rstn = periph_rstn_i & ~r_rx_clean_per_sync[1];

// SOC_CHANGE END F051_B003 | annotated lines 156-215
    assign cfg_tx_datasize_o  = 2'b00;
    assign cfg_rx_datasize_o  = 2'b00;
    assign data_tx_datasize_o = 2'b00;
    assign data_rx_datasize_o = 2'b00;

    assign err_event_o = (s_err_rx_overflow_sync | s_err_rx_parity_sync) & s_uart_err_irq_en;
    assign rx_char_event_o = s_rx_char_event_sync & s_uart_rx_irq_en & ~s_uart_rx_polling_en;

    udma_uart_reg_if #(
        .L2_AWIDTH_NOAL(L2_AWIDTH_NOAL),
        .TRANS_SIZE(TRANS_SIZE)
    ) u_reg_if (
        .clk_i              ( sys_clk_i           ),
        .rstn_i             ( rstn_i              ),

        .cfg_data_i         ( cfg_data_i          ),
        .cfg_addr_i         ( cfg_addr_i          ),
// SOC_CHANGE BEGIN F051_B004 | source lines 225-234 | annotated lines 236-245 | base lines 143-152
// SOC_CHANGE NOTE F051_B004 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
        .cfg_valid_i        ( cfg_valid_i && !cfg_error_o && (!stop_req_i || cfg_rwn_i) ),
        .cfg_rwn_i          ( cfg_rwn_i           ),
        .cfg_ready_o        ( cfg_ready_o         ),
        .cfg_data_o         ( cfg_data_o          ),

        .cfg_rx_startaddr_o ( cfg_rx_startaddr_o  ),
        .cfg_rx_size_o      ( cfg_rx_size_o       ),
        .cfg_rx_continuous_o( rx_continuous ),
        .cfg_rx_en_o        ( rx_enable ),
        .cfg_rx_clr_o       ( rx_clear ),
// SOC_CHANGE END F051_B004 | annotated lines 236-245
        .cfg_rx_en_i        ( cfg_rx_en_i         ),
        .cfg_rx_pending_i   ( cfg_rx_pending_i    ),
        .cfg_rx_curr_addr_i ( cfg_rx_curr_addr_i  ),
        .cfg_rx_bytes_left_i( cfg_rx_bytes_left_i ),
        .cfg_rx_dest_o      ( cfg_rx_dest_o       ),

        .cfg_tx_startaddr_o ( cfg_tx_startaddr_o  ),
        .cfg_tx_size_o      ( cfg_tx_size_o       ),
// SOC_CHANGE BEGIN F051_B005 | source lines 243-244 | annotated lines 257-258 | base lines 161-162
// SOC_CHANGE NOTE F051_B005 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
        .cfg_tx_continuous_o( tx_continuous ),
        .cfg_tx_en_o        ( tx_enable ),
// SOC_CHANGE END F051_B005 | annotated lines 257-258
        .cfg_tx_clr_o       ( cfg_tx_clr_o        ),
        .cfg_tx_en_i        ( cfg_tx_en_i         ),
        .cfg_tx_pending_i   ( cfg_tx_pending_i    ),
        .cfg_tx_curr_addr_i ( cfg_tx_curr_addr_i  ),
        .cfg_tx_bytes_left_i( cfg_tx_bytes_left_i ),

        .rx_data_i          ( data_rx_o[7:0]      ),
        .rx_valid_i         ( data_rx_valid_o     ), // Pay attention to clock domain
        .rx_ready_o         ( s_data_rx_ready     ), // Pay attention to clock domain

        .status_i           ( r_status_sync[1]    ),
        .err_parity_i       ( s_err_rx_parity_sync   ),
        .err_overflow_i     ( s_err_rx_overflow_sync ),
        .stop_bits_o        ( s_uart_stop_bits    ),
        .parity_en_o        ( s_uart_parity_en    ),
        .divider_o          ( s_uart_div          ),
        .num_bits_o         ( s_uart_bits         ),
        .rx_clean_fifo_o    ( s_uart_rx_clean_fifo ),
        .rx_polling_en_o    ( s_uart_rx_polling_en ),
        .rx_irq_en_o        ( s_uart_rx_irq_en    ),
        .err_irq_en_o       ( s_uart_err_irq_en   ),
        .en_rx_o			( s_uart_en_rx        ),
        .en_tx_o			( s_uart_en_tx        )
    );


    io_tx_fifo #(
      .DATA_WIDTH(8),
      .BUFFER_DEPTH(2)
      ) u_fifo (
        .clk_i   ( sys_clk_i       ),
        .rstn_i  ( rstn_i          ),
        .clr_i   ( 1'b0            ),
// SOC_CHANGE BEGIN F051_B006 | source lines 278-278 | annotated lines 295-295 | base insertion anchor after line 195
// SOC_CHANGE NOTE F051_B006 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
        .empty_o ( tx_fifo_empty   ),
// SOC_CHANGE END F051_B006 | annotated lines 295-295
        .data_o  ( s_data_tx       ),
        .valid_o ( s_data_tx_valid ),
        .ready_i ( s_data_tx_ready ),
        .req_o   ( data_tx_req_o   ),
        .gnt_i   ( data_tx_gnt_i   ),
        .valid_i ( data_tx_valid_i ),
        .data_i  ( data_tx_i[7:0]  ),
        .ready_o ( data_tx_ready_o )
    );

    udma_dc_fifo #(8,4) u_dc_fifo_tx
    (
        .src_clk_i    ( sys_clk_i          ),  
        .src_rstn_i   ( rstn_i             ),  
// SOC_CHANGE BEGIN F051_B007 | source lines 293-294 | annotated lines 313-314 | base insertion anchor after line 209
// SOC_CHANGE NOTE F051_B007 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
        .src_empty_o (tx_dc_empty_sys),
        .dst_empty_o (tx_dc_empty_per),
// SOC_CHANGE END F051_B007 | annotated lines 313-314
        .src_data_i   ( s_data_tx          ),
        .src_valid_i  ( s_data_tx_valid    ),
        .src_ready_o  ( s_data_tx_ready    ),
        .dst_clk_i    ( periph_clk_i       ),
        .dst_rstn_i   ( periph_rstn_i      ),
        .dst_data_o   ( s_data_tx_dc       ),
        .dst_valid_o  ( s_data_tx_dc_valid ),
        .dst_ready_i  ( s_data_tx_dc_ready )
    );

    udma_uart_tx u_uart_tx(
        .clk_i           ( periph_clk_i       ),
        .rstn_i          ( periph_rstn_i      ),
		.tx_o            ( uart_tx_o          ),
        .busy_o          ( s_uart_status[0]   ),
        .cfg_en_i        ( r_uart_en_tx_sync[2] ),
		.cfg_div_i       ( r_uart_div         ),
		.cfg_parity_en_i ( r_uart_parity_en   ),
		.cfg_bits_i      ( r_uart_bits        ),
		.cfg_stop_bits_i ( r_uart_stop_bits   ),
		.tx_data_i       ( s_data_tx_dc       ),
		.tx_valid_i      ( s_data_tx_dc_valid ),
		.tx_ready_o      ( s_data_tx_dc_ready )
    );


    udma_dc_fifo #(8,4) u_dc_fifo_rx
    (
        .src_clk_i    ( periph_clk_i       ),  
        .src_rstn_i   ( s_rx_src_rstn      ),  
// SOC_CHANGE BEGIN F051_B008 | source lines 325-326 | annotated lines 348-349 | base insertion anchor after line 239
// SOC_CHANGE NOTE F051_B008 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
        .src_empty_o (rx_dc_empty_per),
        .dst_empty_o (rx_dc_empty_sys),
// SOC_CHANGE END F051_B008 | annotated lines 348-349
        .src_data_i   ( s_data_rx_dc       ),
        .src_valid_i  ( s_data_rx_dc_valid ),
        .src_ready_o  ( s_data_rx_dc_ready ),
        .dst_clk_i    ( sys_clk_i          ),
        .dst_rstn_i   ( rstn_i & ~s_uart_rx_clean_fifo ),
        .dst_data_o   ( data_rx_o[7:0]     ),
        .dst_valid_o  ( data_rx_valid_o    ),
        .dst_ready_i  ( s_data_rx_ready_mux    )
    );

   assign s_data_rx_ready_mux = (s_uart_rx_irq_en | s_uart_rx_polling_en) ? s_data_rx_ready : data_rx_ready_i;

    udma_uart_rx u_uart_rx(
        .clk_i           ( periph_clk_i       ),
        .rstn_i          ( periph_rstn_i      ),
		.rx_i            ( uart_rx_i          ),
        .busy_o          ( s_uart_status[1]   ),
// SOC_CHANGE BEGIN F051_B009 | source lines 344-344 | annotated lines 370-370 | base insertion anchor after line 256
// SOC_CHANGE NOTE F051_B009 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
        .stop_req_i      ( stop_sync[1] ),
// SOC_CHANGE END F051_B009 | annotated lines 370-370
        .cfg_en_i        ( r_uart_en_rx_sync[2] ),
		.cfg_div_i       ( r_uart_div         ),
		.cfg_parity_en_i ( r_uart_parity_en   ),
		.cfg_bits_i      ( r_uart_bits        ),
		.cfg_stop_bits_i ( r_uart_stop_bits   ),
        .err_parity_o    ( s_err_rx_parity    ),
        .err_overflow_o  ( s_err_rx_overflow  ),
        .char_event_o    ( s_rx_char_event    ),
		.rx_data_o       ( s_data_rx_dc       ),
		.rx_valid_o      ( s_data_rx_dc_valid ),
		.rx_ready_i      ( s_data_rx_dc_ready )
    );

// SOC_CHANGE BEGIN F051_B010 | source lines 358-385 | annotated lines 387-414 | base lines 270-291
// SOC_CHANGE NOTE F051_B010 | Track UART engine/FIFO/event drain state and reject unsafe managed configuration.
    edge_propagator_ack i_ep_err_overflow (
        .clk_tx_i(periph_clk_i),
        .rstn_tx_i(periph_rstn_i),
        .edge_i(s_err_rx_overflow),
        .pending_tx_o(event_pending[0]),
        .ack_tx_o(),
        .clk_rx_i(sys_clk_i),
        .rstn_rx_i(rstn_i),
        .edge_o(s_err_rx_overflow_sync)
    );

    edge_propagator_ack i_ep_err_parity (
        .clk_tx_i(periph_clk_i),
        .rstn_tx_i(periph_rstn_i),
        .edge_i(s_err_rx_parity),
        .pending_tx_o(event_pending[1]),
        .ack_tx_o(),
        .clk_rx_i(sys_clk_i),
        .rstn_rx_i(rstn_i),
        .edge_o(s_err_rx_parity_sync)
    );

    edge_propagator_ack i_ep_event (
        .clk_tx_i(periph_clk_i),
        .rstn_tx_i(periph_rstn_i),
        .edge_i(s_rx_char_event),
        .pending_tx_o(event_pending[2]),
        .ack_tx_o(),
// SOC_CHANGE END F051_B010 | annotated lines 387-414
        .clk_rx_i(sys_clk_i),
        .rstn_rx_i(rstn_i),
        .edge_o(s_rx_char_event_sync)
    );


    assign s_uart_tx_sample = r_uart_en_tx_sync[1] & ! r_uart_en_tx_sync[2];
    assign s_uart_rx_sample = r_uart_en_rx_sync[1] & ! r_uart_en_rx_sync[2];

    always_ff @(posedge sys_clk_i or negedge rstn_i) 
    begin
        if(~rstn_i) 
        begin
            r_status_sync <= 0;
        end 
        else 
        begin
            r_status_sync[0] <= r_uart_status_q;
            r_status_sync[1] <= r_status_sync[0];
        end
    end

    always_ff @(posedge periph_clk_i or negedge periph_rstn_i) 
    begin
        if(~periph_rstn_i) begin
            r_uart_en_tx_sync <= 0;
            r_uart_en_rx_sync <= 0;
            r_uart_div        <= 0;
            r_uart_parity_en  <= 0;
            r_uart_bits       <= 0;
            r_uart_stop_bits  <= 0;
        end else begin
            r_uart_en_tx_sync <= {r_uart_en_tx_sync[1:0],s_uart_en_tx};
            r_uart_en_rx_sync <= {r_uart_en_rx_sync[1:0],s_uart_en_rx};
            if(s_uart_tx_sample || s_uart_rx_sample)
            begin
                r_uart_div        <= s_uart_div;
                r_uart_parity_en  <= s_uart_parity_en;
                r_uart_bits       <= s_uart_bits;
                r_uart_stop_bits  <= s_uart_stop_bits;
            end
        end
    end

    assign data_rx_o[31:8] = 'h0;

endmodule // udma_uart_top
