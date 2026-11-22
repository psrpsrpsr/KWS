`timescale 1ns/1ps

module kws_str1_seq_payload_tb;
  logic sys_clk = 1'b0;
  logic audio_clk = 1'b0;
  always #5 sys_clk = ~sys_clk;
  always #7 audio_clk = ~audio_clk;

  logic rst_n = 1'b0;
  logic start_valid = 1'b0;
  logic slot_valid = 1'b0;
  logic [31:0] slot_seq = 32'hABCD_FFFF;
  logic [31:0] slot_data = 32'hFEDC_9876;
  logic start_ready, slot_ready, attached, busy, req_valid;

  kws_soc_stream_session dut (
    .clk_i(sys_clk), .rst_ni(rst_n),
    .start_valid_i(start_valid), .start_ready_o(start_ready),
    .descriptor_addr_i(64'h1c01_0000), .task_seq_i(32'd1), .generation_i(32'd1),
    .model_ready_i(1'b1), .model_sha_i(256'd0),
    .abort_i(1'b0), .quiesce_i(1'b0), .reclaim_i(1'b0), .soc_fault_i(1'b0),
    .busy_o(busy), .done_ready_i(1'b0),
    .i2s_clk_i(audio_clk), .i2s_data_i(slot_data), .i2s_seq_i(slot_seq),
    .i2s_channel_i(1'b1), .i2s_valid_i(slot_valid), .i2s_active_i(1'b0),
    .i2s_fault_i(1'b0), .i2s_ready_o(slot_ready), .i2s_attached_o(attached),
    .ctrl_req_ready_i(1'b0), .ctrl_rsp_valid_i(1'b0), .ctrl_rsp_data_i(32'd0),
    .ctrl_rsp_resp_i(2'd0),
    .req_valid_o(req_valid), .req_ready_i(1'b0), .rsp_valid_i(1'b0),
    .rsp_data_i(1024'd0), .rsp_resp_i(2'd0),
    .logits_valid_i(1'b0), .logits_data_i(64'd0), .logits_last_i(1'b0),
    .logits_window_i(32'd0), .logits_startup_i(1'b0),
    .backend_start_ready_i(1'b0), .backend_busy_i(1'b0), .backend_phase_i(6'd0),
    .backend_done_valid_i(1'b0), .backend_status_i(8'd0), .backend_session_id_i(32'd0),
    .backend_frames_i(32'd0), .backend_decisions_i(32'd0), .backend_max_cycles_i(32'd0),
    .backend_input_ready_i(1'b0)
  );

  initial begin
    repeat (4) @(negedge sys_clk);
    rst_n = 1'b1;
    wait (attached && slot_ready);
    @(negedge sys_clk);
    if ({start_ready, busy, dut.fifo_empty, dut.fmt_idle} !== 4'b1011)
      $fatal(1, "initial idle session was not ready with an empty FIFO");

    // Model an old slot arriving while the controller is idle. Use the real
    // write handshake and let the write pointer propagate to SYS normally.
    @(negedge audio_clk);
    slot_valid = 1'b1;
    do @(posedge audio_clk); while (!slot_ready);
    @(negedge audio_clk);
    slot_valid = 1'b0;
    wait (dut.fifo_valid);
    @(negedge sys_clk);
    if ($bits(dut.fifo_data) != 49 || dut.fifo_data !== {16'hFFFF, 1'b1, 32'hFEDC_9876})
      $fatal(1, "expected 49-bit {seq[15:0], channel, slot}, got %h (%0d bits)",
             dut.fifo_data, $bits(dut.fifo_data));

    start_valid = 1'b1;
    repeat (8) begin
      @(negedge sys_clk);
      if ({dut.fifo_empty, dut.fmt_idle, start_ready, busy, req_valid} !== 5'b01000)
        $fatal(1, "nonempty start guard failed empty=%b fmt_idle=%b ready=%b busy=%b req=%b",
               dut.fifo_empty, dut.fmt_idle, start_ready, busy, req_valid);
    end
    start_valid = 1'b0;

    // Common reset clears this artificially injected residue. An otherwise
    // identical start request must handshake and issue a descriptor read.
    rst_n = 1'b0;
    repeat (4) @(negedge sys_clk);
    rst_n = 1'b1;
    wait (attached && slot_ready);
    @(negedge sys_clk);
    if ({start_ready, busy, dut.fifo_empty, dut.fmt_idle} !== 4'b1011)
      $fatal(1, "start guard did not reopen with an empty FIFO");
    start_valid = 1'b1;
    @(negedge sys_clk);
    if ({start_ready, busy, req_valid} !== 3'b011)
      $fatal(1, "start did not issue a descriptor request after the FIFO cleared");

    $display("KWS_STR1_SEQ_PAYLOAD_PASS width=%0d nonempty_bypass_blocked=1 empty_start_accepted=1",
             $bits(dut.fifo_data));
    $finish;
  end

  initial begin
    #10000;
    $fatal(1, "sequence payload test watchdog");
  end
endmodule
