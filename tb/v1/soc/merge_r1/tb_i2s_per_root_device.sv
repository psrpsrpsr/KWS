// Adapted from imported SoC v4 directed tests for the current production tree.
`timescale 1ns/1ps
// Test-only microphone + the actual SoC I2S peripheral. No stream-word injection:
// PCM is serialized onto SD; BCLK/WS use the peripheral generator or an
// independent external serial source selected through the actual pad inputs.
module tb_i2s_per_root_device #(
  parameter USE_SOC=1,
  parameter integer PCM_SAMPLES=8192
)(
  input logic sys_clk_i,rst_ni,managed_i,stop_req_i,
  input logic periph_clk,other_per_leaf_en_i,external_i,external_enable_i,
  input logic cfg_valid_i,cfg_rwn_i,input logic [4:0] cfg_addr_i,
  input logic [31:0] cfg_data_i,input logic [3:0] cfg_be_i,
  output logic cfg_ready_o,cfg_error_o,output logic [31:0] cfg_data_o,
  input logic stream_available_i,stream_ready_i,
  output logic stream_clk_o,output logic [31:0] stream_data_o,stream_seq_o,
  output logic stream_valid_o,stream_channel_o,stream_active_o,stream_fault_o,
  output logic idle_o,supported_o,stop_ack_o,fault_o,
  output logic [63:0] serial_word_count_o,output logic [63:0] source_count_o
);
  logic [1:0] core_clocks,core_ack,core_value;
  wire [1:0] gate_target={other_per_leaf_en_i,1'b1};
  i2s_core_clock_fixture #(.USE_SOC(USE_SOC)) u_clock(.sys_clk_i,.per_clk_i(periph_clk),.rst_ni,
  .gate_i(gate_target),.clk_o(core_clocks),.ack_o(core_ack),.value_o(core_value));
  logic ext_bclk=0,ext_ws=1;
  integer ext_slot_bit=0;
  always #137.25 if(external_enable_i) ext_bclk=~ext_bclk;
  always @(negedge ext_bclk or negedge rst_ni) begin
    if(!rst_ni) begin ext_slot_bit=0;ext_ws=1;end
    else if(ext_slot_bit==31) begin ext_slot_bit=0;ext_ws=~ext_ws;end
    else ext_slot_bit++;
  end
  logic pad_bclk,pad_ws,pad_sd=0;
  logic master_bclk,master_ws;
  logic [15:0] pcm_mem[0:PCM_SAMPLES-1];
  string fixture,mempath;
  integer microphone_index=0,bit_index=31;
  logic mic_started=0,word_active=0,ws_previous=0;
  logic [31:0] serial_word=0,monitor_seq=0;
  assign source_count_o=u_i2s.stream_count;
  initial begin
    serial_word_count_o=0;
    for(integer i=0;i<PCM_SAMPLES;i++) pcm_mem[i]=16'(i*257)^16'h5a5a;
  end
  // A fresh source session starts its fixture from PCM[0]. Receiver waits for
  // a complete left frame, so the microphone does the same on the WS pins.
  always @(posedge stream_active_o)begin
    microphone_index=0;bit_index=31;mic_started=0;word_active=0;
    ws_previous=pad_ws;serial_word_count_o=0;pad_sd=0;monitor_seq=0;
  end
  always @(negedge pad_bclk)begin
    // WS is updated by an NBA on this same falling edge. A 1 ps drive skew
    // observes it and still leaves nearly half a bit period before sampling.
    #0.001;
    if(rst_ni&&stream_active_o)begin
      if(word_active)begin
        pad_sd=serial_word[bit_index];
        if(bit_index==0)word_active=0;else bit_index--;
      end else pad_sd=0;
      if(pad_ws!=ws_previous)begin
        if(mic_started||!pad_ws)begin
          if(!pad_ws)begin
            if(microphone_index>=PCM_SAMPLES)$fatal(1,"microphone fixture exhausted");
            serial_word={16'd0,pcm_mem[microphone_index]};microphone_index++;
          end else serial_word=32'habcd1234;
          // WS changes one bit before the new MSB. Above we still drove the
          // old LSB; the new bit31 is driven on the next falling edge.
          mic_started=1;word_active=1;bit_index=31;
        end
        ws_previous=pad_ws;
      end
    end
  end
  always @(posedge stream_clk_o)begin
    if(rst_ni&&stream_valid_o&&stream_ready_i)begin
      if(serial_word_count_o==0)monitor_seq=stream_seq_o;
      if(stream_seq_o!==monitor_seq||stream_channel_o!==serial_word_count_o[0])
        $fatal(1,"I2S source sequence/channel changed word=%0d seq=%h channel=%b",serial_word_count_o,stream_seq_o,stream_channel_o);
      if(!stream_channel_o)begin
        if(serial_word_count_o/2>=PCM_SAMPLES||stream_data_o!=={16'd0,pcm_mem[serial_word_count_o/2]})
          $fatal(1,"serial I2S left mismatch word=%0d got=%h expected=%h",serial_word_count_o,stream_data_o,pcm_mem[serial_word_count_o/2]);
      end else if(stream_data_o!==32'habcd1234)$fatal(1,"serial I2S right mismatch %h",stream_data_o);
      serial_word_count_o++;
    end
  end
  udma_i2s_top #(.L2_AWIDTH_NOAL(21),.TRANS_SIZE(16)) u_i2s(
    .stream_available_i,.stream_ready_i,.stream_data_o,.stream_seq_o,.stream_clk_o,
    .stream_valid_o,.stream_channel_o,.stream_active_o,.stream_fault_o,
    .managed_i,.cfg_be_i,.rx_window_done_i(1'b0),.rx_window_error_i(1'b0),
    .rx_path_idle_i(1'b1),.rx_cancel_ack_i(1'b1),.rx_commit_count_i(32'd0),.rx_cancel_req_o(),
    .cfg_error_o,.stop_req_i,.supported_o,.idle_o,.stop_ack_o,.fault_o,
    .sys_clk_i,.periph_clk_i(core_clocks[0]),.rstn_i(rst_ni),.dft_test_mode_i(1'b0),.dft_cg_enable_i(1'b0),
    .pad_slave_sd0_i(pad_sd),.pad_slave_sd1_i(1'b0),.pad_slave_sck_i(external_i&&ext_bclk),
    .pad_slave_sck_o(pad_bclk),.pad_slave_sck_oe(),.pad_slave_ws_i(external_i&&ext_ws),.pad_slave_ws_o(pad_ws),.pad_slave_ws_oe(),
    .pad_master_sd0_o(),.pad_master_sd1_o(),.pad_master_sck_i(1'b0),.pad_master_sck_o(master_bclk),.pad_master_sck_oe(),
    .pad_master_ws_i(1'b0),.pad_master_ws_o(master_ws),.pad_master_ws_oe(),
    .cfg_data_i,.cfg_addr_i,.cfg_valid_i,.cfg_rwn_i,.cfg_ready_o,.cfg_data_o,
    .cfg_rx_startaddr_o(),.cfg_rx_size_o(),.cfg_rx_continuous_o(),.cfg_rx_en_o(),.cfg_rx_clr_o(),
    .cfg_rx_en_i(1'b0),.cfg_rx_pending_i(1'b0),.cfg_rx_curr_addr_i(21'd0),.cfg_rx_bytes_left_i(16'd0),
    .cfg_tx_startaddr_o(),.cfg_tx_size_o(),.cfg_tx_continuous_o(),.cfg_tx_en_o(),.cfg_tx_clr_o(),
    .cfg_tx_en_i(1'b0),.cfg_tx_pending_i(1'b0),.cfg_tx_curr_addr_i(21'd0),.cfg_tx_bytes_left_i(16'd0),
    .data_rx_datasize_o(),.data_rx_o(),.data_rx_valid_o(),.data_rx_ready_i(1'b0),
    .data_tx_req_o(),.data_tx_gnt_i(1'b0),.data_tx_datasize_o(),.data_tx_i(32'd0),
    .data_tx_valid_i(1'b0),.data_tx_ready_o()
  );
endmodule
