// SOC_CHANGE BEGIN F049_B001 | source lines 1-122 | annotated lines 3-124 | base insertion anchor after line 0
// SOC_CHANGE NOTE F049_B001 | Adapt managed I2S control, commit feedback and source-clock stream to uDMA and pads.
// Copyright 2026. Licensed under Solderpad Hardware License, Version 0.51.
// Adapt the existing serial engine to the PULP uDMA channels and pad structures.
module udma_i2s_wrap
  import udma_pkg::*;
  import i2s_pkg::*;
(
  input logic stream_available_i, stream_ready_i,
  output logic [31:0] stream_data_o, stream_seq_o,
  output logic stream_clk_o,
  output logic stream_valid_o, stream_channel_o, stream_active_o, stream_fault_o,
  input logic managed_i,
  input logic [3:0] cfg_be_i,
  input logic rx_window_done_i, rx_window_error_i, rx_path_idle_i, rx_cancel_ack_i,
  input logic [31:0] rx_commit_count_i,
  output logic rx_cancel_req_o,
  output logic cfg_error_o,
  input logic stop_req_i,
  output logic supported_o,
  output logic idle_o,
  output logic stop_ack_o,
  output logic fault_o,
  input logic sys_clk_i,
  input logic periph_clk_i,
  input logic rstn_i,
  input logic dft_test_mode_i,
  input logic dft_cg_enable_i,
  input logic [31:0] cfg_data_i,
  input logic [4:0] cfg_addr_i,
  input logic cfg_valid_i,
  input logic cfg_rwn_i,
  output logic cfg_ready_o,
  output logic [31:0] cfg_data_o,
  input udma_evt_t events_i,
  output udma_evt_t events_o,
  UDMA_LIN_CH.rx_out rx_ch[0:0],
  UDMA_LIN_CH.tx_in tx_ch[0:0],
  output i2s_to_pad_t i2s_to_pad,
  input pad_to_i2s_t pad_to_i2s
);
  // These are DMA completion events; they do not claim serial frame completion.
  assign events_o = {2'b00, tx_ch[0].events, managed_i ? rx_window_done_i : rx_ch[0].events};
  assign rx_ch[0].destination = '0;
  assign tx_ch[0].destination = '0;
  assign rx_ch[0].stream = '0;
  assign rx_ch[0].stream_id = '0;
  assign rx_ch[0].req = 1'b0;

  udma_i2s_top #(
    .L2_AWIDTH_NOAL(L2_AWIDTH_NOAL),
    .TRANS_SIZE(TRANS_SIZE)
  ) i_udma_i2s_top (
    .stream_available_i(stream_available_i), .stream_ready_i(stream_ready_i),
    .stream_data_o(stream_data_o), .stream_seq_o(stream_seq_o),
    .stream_clk_o(stream_clk_o), .stream_valid_o(stream_valid_o), .stream_channel_o(stream_channel_o),
    .stream_active_o(stream_active_o), .stream_fault_o(stream_fault_o),
    .managed_i(managed_i), .cfg_be_i(cfg_be_i),
    .rx_window_done_i(rx_window_done_i), .rx_window_error_i(rx_window_error_i),
    .rx_path_idle_i(rx_path_idle_i), .rx_cancel_ack_i(rx_cancel_ack_i),
    .rx_commit_count_i(rx_commit_count_i), .rx_cancel_req_o(rx_cancel_req_o),
    .cfg_error_o(cfg_error_o),
    .stop_req_i(stop_req_i),
    .supported_o(supported_o),
    .idle_o(idle_o),
    .stop_ack_o(stop_ack_o),
    .fault_o(fault_o),
    .sys_clk_i(sys_clk_i),
    .periph_clk_i(periph_clk_i),
    .rstn_i(rstn_i),
    .dft_test_mode_i(dft_test_mode_i),
    .dft_cg_enable_i(dft_cg_enable_i),
    .cfg_data_i(cfg_data_i),
    .cfg_addr_i(cfg_addr_i),
    .cfg_valid_i(cfg_valid_i),
    .cfg_rwn_i(cfg_rwn_i),
    .cfg_ready_o(cfg_ready_o),
    .cfg_data_o(cfg_data_o),
    .cfg_rx_startaddr_o(rx_ch[0].startaddr),
    .cfg_rx_size_o(rx_ch[0].size),
    .cfg_rx_continuous_o(rx_ch[0].continuous),
    .cfg_rx_en_o(rx_ch[0].cen),
    .cfg_rx_clr_o(rx_ch[0].clr),
    .cfg_rx_en_i(rx_ch[0].en),
    .cfg_rx_pending_i(rx_ch[0].pending),
    .cfg_rx_curr_addr_i(rx_ch[0].curr_addr),
    .cfg_rx_bytes_left_i(rx_ch[0].bytes_left),
    .cfg_tx_startaddr_o(tx_ch[0].startaddr),
    .cfg_tx_size_o(tx_ch[0].size),
    .cfg_tx_continuous_o(tx_ch[0].continuous),
    .cfg_tx_en_o(tx_ch[0].cen),
    .cfg_tx_clr_o(tx_ch[0].clr),
    .cfg_tx_en_i(tx_ch[0].en),
    .cfg_tx_pending_i(tx_ch[0].pending),
    .cfg_tx_curr_addr_i(tx_ch[0].curr_addr),
    .cfg_tx_bytes_left_i(tx_ch[0].bytes_left),
    .data_rx_o(rx_ch[0].data),
    .data_rx_datasize_o(rx_ch[0].datasize),
    .data_rx_valid_o(rx_ch[0].valid),
    .data_rx_ready_i(rx_ch[0].ready),
    .data_tx_req_o(tx_ch[0].req),
    .data_tx_gnt_i(tx_ch[0].gnt),
    .data_tx_i(tx_ch[0].data),
    .data_tx_datasize_o(tx_ch[0].datasize),
    .data_tx_valid_i(tx_ch[0].valid),
    .data_tx_ready_o(tx_ch[0].ready),
    .pad_slave_sd0_i(pad_to_i2s.slave_sd0_in),
    .pad_slave_sd1_i(pad_to_i2s.slave_sd1_in),
    .pad_slave_sck_i(pad_to_i2s.slave_sck_in),
    .pad_slave_sck_o(i2s_to_pad.slave_sck_out),
    .pad_slave_sck_oe(i2s_to_pad.slave_sck_oe),
    .pad_slave_ws_i(pad_to_i2s.slave_ws_in),
    .pad_slave_ws_o(i2s_to_pad.slave_ws_out),
    .pad_slave_ws_oe(i2s_to_pad.slave_ws_oe),
    .pad_master_sd0_o(i2s_to_pad.master_sd0_out),
    .pad_master_sd1_o(i2s_to_pad.master_sd1_out),
    .pad_master_sck_i(pad_to_i2s.master_sck_in),
    .pad_master_sck_o(i2s_to_pad.master_sck_out),
    .pad_master_sck_oe(i2s_to_pad.master_sck_oe),
    .pad_master_ws_i(pad_to_i2s.master_ws_in),
    .pad_master_ws_o(i2s_to_pad.master_ws_out),
    .pad_master_ws_oe(i2s_to_pad.master_ws_oe)
  );
endmodule
// SOC_CHANGE END F049_B001 | annotated lines 3-124
