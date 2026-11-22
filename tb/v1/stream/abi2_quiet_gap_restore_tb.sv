`timescale 1ns/1ps

module abi2_quiet_gap_restore_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam int CHANNELS = 32;
  localparam int GROUPS = CHANNELS / 4;
  localparam abi2_spad_addr_t NEW_BASE = 13'd100;
  localparam abi2_spad_addr_t OLD_BASE = 13'd200;
  localparam logic [31:0] FIRST_GENERATION = 32'h0123_4567;
  localparam logic [31:0] NEXT_GENERATION = 32'h89ab_cdef;

  logic clk = 0, rst_n = 0, flush = 0, hard_flush = 0;
  always #5 clk = ~clk;
  abi2_op_command_t cmd = '0;
  abi2_stream_context_t ctx = '0;
  logic cmd_valid = 0, cmd_ready, busy;
  logic restore_valid = 0, restore_ready;
  logic [31:0][31:0] restore_sum = '0;
  logic [31:0] restore_generation = '0;
  logic packet_valid, done_valid;
  abi2_acc32_packet_t packet;
  abi2_engine_completion_t done;
  logic spad_req, spad_rsp_ready;
  logic response_pending = 0, hold_response = 0;
  abi2_buffer_e spad_buffer;
  logic [3:0] spad_lanes, response_lanes = '0;
  logic [3:0][12:0] spad_addr;
  logic [3:0][7:0] response_data = '0;
  integer expected [CHANNELS];
  logic [CHANNELS-1:0] seen = '0;
  integer restores = 0, commands = 0, reads = 0, packets = 0;

  abi2_nfu_engine #(.STREAM_SUPPORT(1'b1), .QUIET_RESTORE_SUPPORT(1'b1)) dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush), .hard_flush_i(hard_flush),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd), .stream_context_i(ctx),
    .quiet_gap_restore_valid_i(restore_valid), .quiet_gap_restore_ready_o(restore_ready),
    .quiet_gap_restore_sum_i(restore_sum), .quiet_gap_restore_generation_i(restore_generation),
    .packet_valid_o(packet_valid), .packet_ready_i(1'b1), .packet_o(packet),
    .resadd_branch0_o(), .resadd_branch1_o(), .resadd_branch2_o(),
    .completion_valid_o(done_valid), .completion_ready_i(1'b1), .completion_o(done), .busy_o(busy),
    .weight_req_valid_o(), .weight_req_ready_i(1'b0), .weight_req_row_o(),
    .weight_rsp_valid_i(1'b0), .weight_rsp_ready_o(), .weight_rsp_data_i('0),
    .weight_rsp_error_i(1'b0), .spad_rd_req_valid_o(spad_req),
    .spad_rd_req_ready_i(!response_pending), .spad_rd_buffer_o(spad_buffer),
    .spad_rd_lane_valid_o(spad_lanes), .spad_rd_addr_o(spad_addr),
    .spad_rd_rsp_valid_i(response_pending && !hold_response),
    .spad_rd_rsp_ready_o(spad_rsp_ready), .spad_rd_rsp_lane_valid_i(response_lanes),
    .spad_rd_rsp_data_i(response_data), .spad_rd_rsp_bounds_error_i(1'b0)
  );

  function automatic integer new_sample(input integer channel);
    return 3 * channel - 45;
  endfunction
  function automatic integer old_sample(input integer channel);
    return 49 - 2 * channel;
  endfunction
  function automatic integer template_sum(input integer channel, input integer offset);
    return (channel - 15) * 512 + offset;
  endfunction

  always @(posedge clk) begin : scoreboard
    integer base, group, channel;
    if (!rst_n || hard_flush) begin
      response_pending <= 0;
    end else begin
      if (restore_valid && restore_ready) restores = restores + 1;
      if (cmd_valid && cmd_ready) commands = commands + 1;
      if (response_pending && !hold_response && spad_rsp_ready) response_pending <= 0;
      if (spad_req && !response_pending) begin
        if (spad_buffer !== ABI2_BUFFER_ACT_SRC || spad_lanes !== 4'b1111)
          $fatal(1, "GAP source buffer or lane mask");
        base = (reads % 2 == 0) ? int'(NEW_BASE) : int'(OLD_BASE);
        group = reads / 2;
        for (integer lane = 0; lane < 4; lane = lane + 1) begin
          if (int'(spad_addr[lane]) != base + group) $fatal(1, "GAP source address");
          channel = group * 4 + lane;
          response_data[lane] <= (reads % 2 == 0) ? new_sample(channel) : old_sample(channel);
        end
        response_lanes <= spad_lanes;
        response_pending <= 1;
        reads = reads + 1;
      end
      if (packet_valid) begin
        if (packet.lane_valid !== 4'b1111 || packet.h !== '0 ||
            packet.last_elem !== (packets == GROUPS - 1)) $fatal(1, "GAP packet geometry");
        for (integer lane = 0; lane < 4; lane = lane + 1) begin
          channel = 4 * packets + lane;
          if (int'(packet.oc[lane]) != channel || seen[channel] ||
              $signed(packet.lane_data[lane]) !== expected[channel])
            $fatal(1, "GAP channel=%0d got=%0d expected=%0d",
                   channel, $signed(packet.lane_data[lane]), expected[channel]);
          seen[channel] = 1;
        end
        packets = packets + 1;
      end
    end
  end

  task automatic prepare_gap(input logic [31:0] generation);
    cmd = '0;
    cmd.descriptor.opcode = ABI2_OPCODE_GAP_W;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.cin = CHANNELS;
    cmd.descriptor.cout = CHANNELS;
    cmd.descriptor.hin = 1;
    cmd.descriptor.hout = 1;
    cmd.descriptor.width = 101;
    cmd.descriptor.kernel_h = 1;
    cmd.descriptor.kernel_w = 1;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.dst_base = 13'd400;
    cmd.descriptor.expected_output_count = CHANNELS;
    ctx = '0;
    ctx.enable = 1;
    ctx.generation = generation;
    ctx.gap_old_base = OLD_BASE;
    ctx.gap_new_base = NEW_BASE;
  endtask

  task automatic load_template(input logic [31:0] generation, input integer offset);
    restore_generation = generation;
    for (integer channel = 0; channel < CHANNELS; channel = channel + 1)
      restore_sum[channel] = template_sum(channel, offset);
    restore_valid = 1;
  endtask

  task automatic start_gap(input logic [31:0] generation, input integer offset,
                           input integer shifts);
    if (cmd_ready !== 1'b1) $fatal(1, "GAP command was not ready");
    prepare_gap(generation);
    for (integer channel = 0; channel < CHANNELS; channel = channel + 1)
      expected[channel] = template_sum(channel, offset) +
                          shifts * (new_sample(channel) - old_sample(channel));
    seen = '0;
    reads = 0;
    packets = 0;
    cmd_valid = 1;
    @(negedge clk);
    cmd_valid = 0;
  endtask

  task automatic finish_gap(input bit expect_error);
    while (!done_valid) @(negedge clk);
    if (expect_error) begin
      if (done.error_class !== ABI2_RUNTIME_ERROR_NFU || reads != 0 || packets != 0)
        $fatal(1, "GAP used invalid template state");
    end else begin
      if (done.error_class !== ABI2_RUNTIME_ERROR_NONE || done.produced_count != CHANNELS ||
          reads != 2 * GROUPS || packets != GROUPS || seen !== '1)
        $fatal(1, "incomplete GAP output or incorrect request count");
    end
    @(negedge clk);
  endtask

  initial begin
    restore_valid = 1;
    #1;
    if (restore_ready !== 1'b0) $fatal(1, "restore ready during reset");
    repeat (3) @(negedge clk);
    rst_n = 1;
    load_template(FIRST_GENERATION, 5);
    prepare_gap(FIRST_GENERATION);
    cmd_valid = 1;
    #1;
    if (restore_ready !== 1'b1 || cmd_ready !== 1'b0)
      $fatal(1, "restore must take priority over command launch");
    @(negedge clk);
    restore_valid = 0;
    cmd_valid = 0;
    #1;
    if (restores != 1 || commands != 0) $fatal(1, "restore and launch handshakes collided");

    @(negedge clk);
    start_gap(FIRST_GENERATION, 5, 1);
    load_template(NEXT_GENERATION, 1234);
    repeat (3) begin
      #1;
      if (busy !== 1'b1 || restore_ready !== 1'b0) $fatal(1, "restore ready during GAP");
      @(negedge clk);
    end
    restore_valid = 0;
    finish_gap(0);
    start_gap(FIRST_GENERATION, 5, 2);
    finish_gap(0);

    hold_response = 1;
    start_gap(FIRST_GENERATION, 5, 3);
    while (!response_pending) @(negedge clk);
    load_template(FIRST_GENERATION, 1234);
    flush = 1;
    #1;
    if (restore_ready !== 1'b0 || cmd_ready !== 1'b0) $fatal(1, "ready during flush");
    @(negedge clk);
    flush = 0;
    #1;
    if (busy !== 1'b1 || restore_ready !== 1'b0) $fatal(1, "restore ready during abort drain");
    @(negedge clk);
    restore_valid = 0;
    hold_response = 0;
    while (busy) @(negedge clk);
    start_gap(FIRST_GENERATION, 0, 0);
    finish_gap(1);

    load_template(NEXT_GENERATION, -7);
    #1;
    if (restore_ready !== 1'b1) $fatal(1, "restore not ready after abort drain");
    @(negedge clk);
    restore_valid = 0;
    @(negedge clk);
    start_gap(NEXT_GENERATION, -7, 1);
    finish_gap(0);
    start_gap(FIRST_GENERATION, 0, 0);
    finish_gap(1);

    load_template(FIRST_GENERATION, 4);
    hard_flush = 1;
    #1;
    if (restore_ready !== 1'b0) $fatal(1, "restore ready during idle hard flush");
    @(negedge clk);
    restore_valid = 0;
    hard_flush = 0;
    @(negedge clk);
    start_gap(FIRST_GENERATION, 0, 0);
    finish_gap(1);
    if (restores != 2 || commands != 7) $fatal(1, "unexpected transaction count");
    $display("abi2_quiet_gap_restore_tb PASS restores=%0d GAP_launches=%0d", restores, commands);
    $finish;
  end

  initial begin
    #100000;
    $fatal(1, "GAP restore watchdog");
  end
endmodule
