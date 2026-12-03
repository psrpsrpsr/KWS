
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
 module udma_uart_wrap
    import udma_pkg::udma_evt_t;
    import uart_pkg::uart_to_pad_t;
    import uart_pkg::pad_to_uart_t;
(
// SOC_CHANGE BEGIN F052_B001 | source lines 24-30 | annotated lines 26-32 | base insertion anchor after line 23
// SOC_CHANGE NOTE F052_B001 | Expose UART drain/fault status and retain the RX descriptor bytes cancelled by STOP.
    input  logic         managed_i,
    output logic         cfg_error_o,
    input  logic         stop_req_i,
    output logic         supported_o,
    output logic         idle_o,
    output logic         stop_ack_o,
    output logic         fault_o,
// SOC_CHANGE END F052_B001 | annotated lines 26-32
    input  logic         sys_clk_i,
    input  logic         periph_clk_i,
	input  logic         rstn_i,
    input  logic         periph_rstn_i,

	input  logic  [31:0] cfg_data_i,
	input  logic   [4:0] cfg_addr_i,
	input  logic         cfg_valid_i,
	input  logic         cfg_rwn_i,
	output logic         cfg_ready_o,
    output logic  [31:0] cfg_data_o,

    output udma_evt_t    events_o,
    input  udma_evt_t    events_i,

    // UDMA CHANNEL CONNECTION
    UDMA_LIN_CH.rx_out   rx_ch[0:0],
    UDMA_LIN_CH.tx_in    tx_ch[0:0],

    // PAD SIGNALS CONNECTION
    output  uart_to_pad_t uart_to_pad,
    input   pad_to_uart_t pad_to_uart


);

import udma_pkg::TRANS_SIZE;     
import udma_pkg::L2_AWIDTH_NOAL; 

// SOC_CHANGE BEGIN F052_B002 | source lines 59-87 | annotated lines 64-92 | base lines 52-52
// SOC_CHANGE NOTE F052_B002 | Expose UART drain/fault status and retain the RX descriptor bytes cancelled by STOP.
logic [31:0] uart_cfg_data;
logic engine_idle, fifo_empty, stopped;
logic [udma_pkg::TRANS_SIZE-1:0] stopped_rx_remaining;
logic r_stopped;
// Offset 0x3c retains the RX descriptor bytes cancelled by the last STOP.
assign cfg_data_o = (cfg_addr_i == 5'h0f && cfg_rwn_i) ?
                    {{(32-udma_pkg::TRANS_SIZE){1'b0}}, stopped_rx_remaining} : uart_cfg_data;
always_ff @(posedge sys_clk_i or negedge rstn_i) begin
  if (!rstn_i) begin
    stopped_rx_remaining <= '0;
    r_stopped <= 1'b0;
  end else begin
    r_stopped <= stopped;
    if (stopped && !r_stopped) stopped_rx_remaining <= rx_ch[0].bytes_left;
  end
end
// FIFO/event CDC closure precedes cancellation of the unfilled RX tail.
assign idle_o = stopped && !rx_ch[0].en && !rx_ch[0].pending &&
                !tx_ch[0].en && !tx_ch[0].pending && !tx_ch[0].valid;
assign stop_ack_o = stop_req_i && idle_o;
udma_uart_top #(.L2_AWIDTH_NOAL(L2_AWIDTH_NOAL), .TRANS_SIZE(TRANS_SIZE)) i_udma_uart_top (
    .managed_i(managed_i),
    .cfg_error_o(cfg_error_o),
    .stop_req_i(stop_req_i),
    .supported_o(supported_o),
    .engine_idle_o(engine_idle),
    .fifo_empty_o(fifo_empty),
    .stopped_o(stopped),
    .fault_o(fault_o),
// SOC_CHANGE END F052_B002 | annotated lines 64-92
    .sys_clk_i          (sys_clk_i       ),
    .periph_clk_i       (periph_clk_i    ),
    .rstn_i             (rstn_i          ),
    .periph_rstn_i      (periph_rstn_i   ),
    .uart_rx_i          (pad_to_uart.rx_i),
    .uart_tx_o          (uart_to_pad.tx_o),
    .rx_char_event_o    (events_o[2]     ),
    .err_event_o        (events_o[3]     ),
    
    .cfg_data_i         (cfg_data_i      ),
    .cfg_addr_i         (cfg_addr_i      ),
    .cfg_valid_i        (cfg_valid_i     ),
    .cfg_rwn_i          (cfg_rwn_i       ),
    .cfg_ready_o        (cfg_ready_o     ),
// SOC_CHANGE BEGIN F052_B003 | source lines 101-101 | annotated lines 109-109 | base lines 66-66
// SOC_CHANGE NOTE F052_B003 | Expose UART drain/fault status and retain the RX descriptor bytes cancelled by STOP.
    .cfg_data_o         (uart_cfg_data   ),
// SOC_CHANGE END F052_B003 | annotated lines 109-109
    
    .cfg_rx_startaddr_o (rx_ch[0].startaddr  ),
    .cfg_rx_size_o      (rx_ch[0].size       ), 
    .cfg_rx_datasize_o  (                    ),
    .cfg_rx_continuous_o(rx_ch[0].continuous ),
    .cfg_rx_en_o        (rx_ch[0].cen        ),
    .cfg_rx_clr_o       (rx_ch[0].clr        ),
    .cfg_rx_en_i        (rx_ch[0].en         ),
    .cfg_rx_pending_i   (rx_ch[0].pending    ),
    .cfg_rx_curr_addr_i (rx_ch[0].curr_addr  ),
    .cfg_rx_bytes_left_i(rx_ch[0].bytes_left ), 
    .cfg_rx_dest_o      (rx_ch[0].destination),
    
    .cfg_tx_startaddr_o (tx_ch[0].startaddr ),
    .cfg_tx_size_o      (tx_ch[0].size      ), 
    .cfg_tx_datasize_o  (                   ),
    .cfg_tx_continuous_o(tx_ch[0].continuous),
    .cfg_tx_en_o        (tx_ch[0].cen       ),
    .cfg_tx_clr_o       (tx_ch[0].clr       ),
    .cfg_tx_en_i        (tx_ch[0].en        ),
    .cfg_tx_pending_i   (tx_ch[0].pending   ),
    .cfg_tx_curr_addr_i (tx_ch[0].curr_addr ),
    .cfg_tx_bytes_left_i(tx_ch[0].bytes_left), 
    
    .data_tx_req_o      (tx_ch[0].req       ),
    .data_tx_gnt_i      (tx_ch[0].gnt       ),
    .data_tx_datasize_o (tx_ch[0].datasize  ),
    .data_tx_i          (tx_ch[0].data      ),
    .data_tx_valid_i    (tx_ch[0].valid     ),
    .data_tx_ready_o    (tx_ch[0].ready     ),
    
    .data_rx_datasize_o (rx_ch[0].datasize  ),
    .data_rx_o          (rx_ch[0].data      ),
    .data_rx_valid_o    (rx_ch[0].valid     ),
    .data_rx_ready_i    (rx_ch[0].ready     )
);

// padding unused events
assign events_o[0] = rx_ch[0].events;
assign events_o[1] = tx_ch[0].events;

// assigning unused signals
// SOC_CHANGE BEGIN F052_B004 | source lines 144-144 | annotated lines 155-155 | base insertion anchor after line 108
// SOC_CHANGE NOTE F052_B004 | Expose UART drain/fault status and retain the RX descriptor bytes cancelled by STOP.
assign rx_ch[0].req = 1'b0;
// SOC_CHANGE END F052_B004 | annotated lines 155-155
assign rx_ch[0].stream = '0;
assign rx_ch[0].stream_id = '0;
//assign rx_ch[0].destination = '0;
assign tx_ch[0].destination = '0;

assign uart_to_pad.tx_oe = 1'b1;
endmodule : udma_uart_wrap
