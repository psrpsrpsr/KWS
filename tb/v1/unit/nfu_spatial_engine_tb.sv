`timescale 1ns/1ps

module nfu_spatial_engine_tb;

  import kws_npu_pkg::*;

  // The production Classifier DW5x5 emits 101*ceil(20/4)=505 packets.
  localparam integer MAX_PACKETS = 512;

  logic clk;
  logic rst_n;
  logic flush;
  integer failures;
  integer cycle_count;
  integer case_number;
  integer result_index;
  integer expected_packets;
  integer spad_reads;
  integer weight_reads;
  integer accepted_results_total;

  logic        op_valid;
  logic        op_ready;
  op_cmd_t     op_cmd;
  logic        busy;
  logic        result_valid;
  logic        result_ready;
  eng_result_t result;
  logic        rsp_valid;
  logic        rsp_ready;
  engine_rsp_t rsp;
  logic        err_valid;
  logic        err_ready;
  npu_error_event_t err;

  logic             spad_role;
  logic             spad_req_valid;
  logic             spad_req_ready;
  npu_buffer_e      spad_req_buffer;
  logic [3:0]       spad_req_mask;
  logic [3:0][12:0] spad_req_addr;
  logic             spad_rsp_valid;
  logic             spad_rsp_ready;
  logic [3:0]       spad_rsp_mask;
  logic [3:0][23:0] spad_rsp_data;
  logic             spad_rsp_bounds;

  logic             spad_mem_req_valid;
  logic             spad_mem_req_ready;
  logic             spad_allow;

  logic             weight_req_valid;
  logic             weight_req_ready;
  logic [8:0]       weight_req_row;
  logic             weight_rsp_valid;
  logic             weight_rsp_ready;
  logic [127:0]     weight_rsp_data;
  logic [127:0]     weight_mem [0:511];
  logic             weight_pending_q;
  logic [127:0]     weight_data_q;
  integer           weight_delay_q;
  logic             weight_allow;

  logic             stall_enable;
  logic             force_result_block;
  logic             force_rsp_block;
  logic             expect_error;
  npu_buffer_e      case_src_sel;

  logic [3:0]        expected_mask [0:MAX_PACKETS-1];
  logic signed [39:0] expected_data [0:MAX_PACKETS-1][0:3];
  logic [3:0][12:0] expected_addr [0:MAX_PACKETS-1];
  logic [3:0][PARAM_INDEX_W-1:0] expected_param [0:MAX_PACKETS-1];
  logic              expected_last [0:MAX_PACKETS-1];

  logic        held_result_valid_q;
  eng_result_t held_result_q;

  nfu_spatial_engine u_dut (
    .clk_i                        (clk),
    .rst_ni                       (rst_n),
    .flush_i                      (flush),
    .busy_o                       (busy),
    .op_cmd_valid_i               (op_valid),
    .op_cmd_ready_o               (op_ready),
    .op_cmd_i                     (op_cmd),
    .eng_result_valid_o           (result_valid),
    .eng_result_ready_i           (result_ready),
    .eng_result_o                 (result),
    .engine_rsp_valid_o           (rsp_valid),
    .engine_rsp_ready_i           (rsp_ready),
    .engine_rsp_o                 (rsp),
    .err_valid_o                  (err_valid),
    .err_ready_i                  (err_ready),
    .err_o                        (err),
    .spad_src_role_is_b_o         (spad_role),
    .spad_rd_req_valid_o          (spad_req_valid),
    .spad_rd_req_ready_i          (spad_req_ready),
    .spad_rd_buffer_o             (spad_req_buffer),
    .spad_rd_lane_valid_o         (spad_req_mask),
    .spad_rd_addr_o               (spad_req_addr),
    .spad_rd_rsp_valid_i          (spad_rsp_valid),
    .spad_rd_rsp_ready_o          (spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i     (spad_rsp_mask),
    .spad_rd_rsp_data_i           (spad_rsp_data),
    .spad_rd_rsp_bounds_error_i   (spad_rsp_bounds),
    .weight_req_valid_o           (weight_req_valid),
    .weight_req_ready_i           (weight_req_ready),
    .weight_req_row_o             (weight_req_row),
    .weight_rsp_valid_i           (weight_rsp_valid),
    .weight_rsp_ready_o           (weight_rsp_ready),
    .weight_rsp_data_i            (weight_rsp_data)
  );

  activation_spad u_spad (
    .clk_i                    (clk),
    .rst_ni                   (rst_n),
    .src_role_is_b_i          (spad_role),
    .rd_req_valid_i           (spad_mem_req_valid),
    .rd_req_ready_o           (spad_mem_req_ready),
    .rd_buffer_i              (spad_req_buffer),
    .rd_lane_valid_i          (spad_req_mask),
    .rd_addr_i                (spad_req_addr),
    .rd_rsp_valid_o           (spad_rsp_valid),
    .rd_rsp_ready_i           (spad_rsp_ready),
    .rd_rsp_lane_valid_o      (spad_rsp_mask),
    .rd_rsp_data_o            (spad_rsp_data),
    .rd_rsp_bounds_error_o    (spad_rsp_bounds),
    .wr_valid_i               (1'b0),
    .wr_ready_o               (),
    .wr_buffer_i              (BUF_ACT_SRC),
    .wr_lane_valid_i          (4'b0),
    .wr_addr_i                ('0),
    .wr_data_i                ('0),
    .wr_commit_o              (),
    .wr_bounds_error_o        (),
    .bounds_error_o           ()
  );

  assign spad_allow = !stall_enable || (cycle_count[1:0] != 2'b01);
  assign spad_mem_req_valid = spad_req_valid && spad_allow;
  assign spad_req_ready = spad_mem_req_ready && spad_allow;

  assign weight_allow = !stall_enable || (cycle_count[2:0] != 3'b011);
  assign weight_req_ready = rst_n && weight_allow && !weight_pending_q;
  assign weight_rsp_valid = weight_pending_q && (weight_delay_q == 0);
  assign weight_rsp_data = weight_data_q;

  assign result_ready = !force_result_block &&
                        (!stall_enable || (cycle_count[2:0] != 3'b101));
  assign rsp_ready = !force_rsp_block;

  always #5 clk = ~clk;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cycle_count <= 0;
    end else begin
      cycle_count <= cycle_count + 1;
    end
  end

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      weight_pending_q <= 1'b0;
      weight_data_q    <= '0;
      weight_delay_q   <= 0;
    end else if (flush) begin
      weight_pending_q <= 1'b0;
      weight_data_q    <= '0;
      weight_delay_q   <= 0;
    end else begin
      if (weight_pending_q && (weight_delay_q > 0)) begin
        weight_delay_q <= weight_delay_q - 1;
      end
      if (weight_rsp_valid && weight_rsp_ready) begin
        weight_pending_q <= 1'b0;
      end
      if (weight_req_valid && weight_req_ready) begin
        weight_pending_q <= 1'b1;
        weight_data_q    <= weight_mem[weight_req_row];
        weight_delay_q   <= stall_enable ? 1 : 0;
      end
    end
  end

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $error("CHECK FAILED: %s", message);
        failures = failures + 1;
      end
    end
  endtask

  // Every accepted result is checked at the architectural interface.  The
  // held-payload check separately proves the whole packed result is stable
  // while downstream post-op applies backpressure.
  always @(posedge clk or negedge rst_n) begin : p_result_scoreboard
    integer monitor_lane;
    if (!rst_n || flush) begin
      held_result_valid_q <= 1'b0;
      held_result_q       <= '0;
    end else begin
      if (result_valid && !result_ready) begin
        if (held_result_valid_q) begin
          check(result === held_result_q,
                "eng_result payload changed under backpressure");
        end
        held_result_valid_q <= 1'b1;
        held_result_q       <= result;
      end else begin
        held_result_valid_q <= 1'b0;
      end

      if (result_valid && result_ready) begin
        check(!expect_error, "result produced during expected-error test");
        check(result_index < expected_packets,
              "more result packets than golden model");
        if (result_index < expected_packets) begin
          check(result.job_id == op_cmd.job_id, "result job_id mismatch");
          check(result.op_tag == op_cmd.op_tag, "result op_tag mismatch");
          check(result.desc_index == op_cmd.desc_index,
                "result desc_index mismatch");
          check(result.lane_valid == expected_mask[result_index],
                "result lane mask mismatch");
          check(result.dst_addr == expected_addr[result_index],
                "result destination address mismatch");
          check(result.param_index == expected_param[result_index],
                "result parameter index mismatch");
          check(result.last_elem == expected_last[result_index],
                "result last flag mismatch");
          for (monitor_lane = 0; monitor_lane < 4;
               monitor_lane = monitor_lane + 1) begin
            if (expected_mask[result_index][monitor_lane]) begin
              if ($signed(result.lane_data[monitor_lane]) !==
                  $signed(expected_data[result_index][monitor_lane])) begin
                $error("DATA mismatch packet=%0d lane=%0d got=%0d expected=%0d",
                       result_index, monitor_lane,
                       $signed(result.lane_data[monitor_lane]),
                       $signed(expected_data[result_index][monitor_lane]));
                failures = failures + 1;
              end
            end
          end
        end
        result_index = result_index + 1;
        accepted_results_total = accepted_results_total + 1;
      end

      if (err_valid && !expect_error) begin
        $error("Unexpected engine error code=%0h detail=%0h address=%0h",
               err.code, err.detail, err.address);
        failures = failures + 1;
      end
      if (rsp_valid && expect_error) begin
        $error("engine_rsp must not be emitted for failed command");
        failures = failures + 1;
      end
      if (spad_req_valid && spad_req_ready) begin
        spad_reads = spad_reads + 1;
        check(spad_req_mask != 0, "padding generated a zero-mask SPAD read");
      end
      if (weight_req_valid && weight_req_ready) begin
        weight_reads = weight_reads + 1;
      end
    end
  end

  function automatic integer signed activation_value(
    input integer test_id,
    input integer in_w,
    input integer in_h,
    input integer in_c
  );
    activation_value = ((test_id * 11 + in_w * 7 + in_h * 5 + in_c * 3)
                        % 23) - 11;
  endfunction

  function automatic integer signed depthwise_weight_value(
    input integer test_id,
    input integer tap,
    input integer channel
  );
    depthwise_weight_value = ((test_id * 3 + tap * 5 + channel * 2) % 9) - 4;
  endfunction

  function automatic integer signed dense_weight_value(
    input integer test_id,
    input integer output_channel,
    input integer tap,
    input integer input_channel
  );
    dense_weight_value =
        ((test_id * 5 + output_channel * 3 + tap * 2 + input_channel) % 11) - 5;
  endfunction

  task automatic set_weight_byte(
    input integer byte_address,
    input integer signed value
  );
    integer row_index;
    integer byte_index;
    begin
      row_index = byte_address >> 4;
      byte_index = byte_address & 15;
      weight_mem[row_index][byte_index*8 +: 8] = value[7:0];
    end
  endtask

  // Build both SRAM images and a packet-level golden result stream.  The same
  // WHC/tap-major equations are intentionally written independently of DUT
  // internals so an AGU or loop-order defect cannot self-mask in the checker.
  task automatic prepare_case(
    input npu_opcode_e opcode,
    input integer kernel_h,
    input integer kernel_w,
    input integer dilation_log2,
    input npu_pad_e pad_mode,
    input logic stride_h_2,
    input integer cin,
    input integer cout,
    input integer hin,
    input integer hout,
    input integer width,
    input integer src_base,
    input integer dst_base,
    input integer weight_base,
    input integer param_base,
    input logic fuse_ssn
  );
    integer cin_groups;
    integer cout_groups;
    integer tap_count;
    integer dilation;
    integer pad_h;
    integer pad_w;
    integer in_w;
    integer in_h;
    integer in_c;
    integer out_w;
    integer out_h;
    integer out_group;
    integer out_c;
    integer tap_h;
    integer tap_w;
    integer tap;
    integer input_h;
    integer input_w;
    integer address;
    integer weight_address;
    integer packet;
    integer lane_index;
    integer ssn_group;
    integer signed act_value;
    integer signed weight_value;
    logic signed [63:0] accum;
    begin
      case_number = case_number + 1;
      cin_groups = (cin + 3) >> 2;
      cout_groups = (cout + 3) >> 2;
      tap_count = kernel_h * kernel_w;
      dilation = 1 << dilation_log2;
      pad_h = (pad_mode == PAD_SAME_ZERO) ?
              ((dilation * (kernel_h - 1)) >> 1) : 0;
      pad_w = ((pad_mode == PAD_SAME_ZERO) ||
               (pad_mode == PAD_VALID_H_SAME_W)) ?
              ((dilation * (kernel_w - 1)) >> 1) : 0;

      op_cmd = '0;
      op_cmd.job_id = 16'h5100 + case_number;
      op_cmd.op_tag = case_number[6:0];
      op_cmd.desc_index = (7'd40 + case_number[6:0]);
      op_cmd.src_role_is_b = 1'b0;
      op_cmd.desc.opcode = opcode;
      op_cmd.desc.engine = ENG_NFU;
      op_cmd.desc.pad_mode = pad_mode;
      op_cmd.desc.stride_h_2 = stride_h_2;
      op_cmd.desc.stride_w_2 = 1'b0;
      op_cmd.desc.kernel_h = kernel_h[2:0];
      op_cmd.desc.kernel_w = kernel_w[2:0];
      op_cmd.desc.dilation_log2 = dilation_log2[1:0];
      op_cmd.desc.cin = cin[5:0];
      op_cmd.desc.cout = cout[5:0];
      op_cmd.desc.hin = hin[5:0];
      op_cmd.desc.hout = hout[5:0];
      op_cmd.desc.width = width[6:0];
      op_cmd.desc.src_base = src_base[12:0];
      op_cmd.desc.dst_base = dst_base[12:0];
      op_cmd.desc.src_sel = case_src_sel;
      op_cmd.desc.dst_sel = BUF_ACT_DST;
      op_cmd.desc.aux_sel = BUF_ACT_SRC;
      op_cmd.desc.weight_base = weight_base[12:0];
      op_cmd.desc.param_base = param_base[PARAM_INDEX_W-1:0];
      op_cmd.desc.fuse_ssn = fuse_ssn;
      op_cmd.expected_output_count = (width * hout * cout);

      // Source tensor preload, with lane n permanently mapped to bank n.
      for (in_w = 0; in_w < width; in_w = in_w + 1) begin
        for (in_h = 0; in_h < hin; in_h = in_h + 1) begin
          for (in_c = 0; in_c < cin; in_c = in_c + 1) begin
            address = src_base + ((in_w * hin + in_h) * cin_groups) +
                      (in_c >> 2);
            act_value = activation_value(case_number, in_w, in_h, in_c);
            if (case_src_sel == BUF_F1_P0) begin
              u_spad.f1_p0_mem[in_c & 3][address] = act_value[23:0];
            end else if (case_src_sel == BUF_F1_P1) begin
              u_spad.f1_p1_mem[in_c & 3][address] = act_value[23:0];
            end else begin
              u_spad.act_a_mem[in_c & 3][address] = act_value[23:0];
            end
          end
        end
      end

      // Weight preload in the frozen v1 layouts.
      if (opcode == OP_DWCONV) begin
        for (tap = 0; tap < tap_count; tap = tap + 1) begin
          for (in_c = 0; in_c < cin; in_c = in_c + 1) begin
            weight_address = weight_base + tap * cin + in_c;
            weight_value = depthwise_weight_value(case_number, tap, in_c);
            set_weight_byte(weight_address, weight_value);
          end
        end
      end else begin
        for (out_c = 0; out_c < cout; out_c = out_c + 1) begin
          for (tap = 0; tap < tap_count; tap = tap + 1) begin
            for (in_c = 0; in_c < cin; in_c = in_c + 1) begin
              weight_address = weight_base +
                  out_c * tap_count * cin + tap * cin + in_c;
              weight_value = dense_weight_value(case_number, out_c,
                                                tap, in_c);
              set_weight_byte(weight_address, weight_value);
            end
          end
        end
      end

      packet = 0;
      for (out_w = 0; out_w < width; out_w = out_w + 1) begin
        for (out_h = 0; out_h < hout; out_h = out_h + 1) begin
          for (out_group = 0; out_group < cout_groups;
               out_group = out_group + 1) begin
            expected_mask[packet] = '0;
            expected_addr[packet] = '0;
            expected_param[packet] = '0;
            expected_last[packet] = 1'b0;
            ssn_group = (out_h * 5) / hout;
            if (ssn_group > 4) ssn_group = 4;
            for (lane_index = 0; lane_index < 4;
                 lane_index = lane_index + 1) begin
              out_c = out_group * 4 + lane_index;
              expected_addr[packet][lane_index] = dst_base +
                  ((out_w * hout + out_h) * cout_groups) + out_group;
              expected_data[packet][lane_index] = '0;
              if (out_c < cout) begin
                expected_mask[packet][lane_index] = 1'b1;
                expected_param[packet][lane_index] = fuse_ssn ?
                    (param_base + out_c * 5 + ssn_group) :
                    (param_base + out_c);
                accum = 0;
                for (tap_h = 0; tap_h < kernel_h;
                     tap_h = tap_h + 1) begin
                  for (tap_w = 0; tap_w < kernel_w;
                       tap_w = tap_w + 1) begin
                    tap = tap_h * kernel_w + tap_w;
                    input_h = out_h * (stride_h_2 ? 2 : 1) +
                              tap_h * dilation - pad_h;
                    input_w = out_w + tap_w * dilation - pad_w;
                    if ((input_h >= 0) && (input_h < hin) &&
                        (input_w >= 0) && (input_w < width)) begin
                      if (opcode == OP_DWCONV) begin
                        act_value = activation_value(case_number, input_w,
                                                     input_h, out_c);
                        weight_value = depthwise_weight_value(case_number,
                                                              tap, out_c);
                        accum = accum + act_value * weight_value;
                      end else begin
                        for (in_c = 0; in_c < cin; in_c = in_c + 1) begin
                          act_value = activation_value(case_number, input_w,
                                                       input_h, in_c);
                          weight_value = dense_weight_value(case_number, out_c,
                                                            tap, in_c);
                          accum = accum + act_value * weight_value;
                        end
                      end
                    end
                  end
                end
                expected_data[packet][lane_index] = accum[39:0];
              end
            end
            packet = packet + 1;
          end
        end
      end
      expected_packets = packet;
      expected_last[expected_packets-1] = 1'b1;
      result_index = 0;
    end
  endtask

  task automatic send_command;
    integer timeout;
    begin
      @(negedge clk);
      op_valid = 1'b1;
      timeout = 0;
      while (!op_ready && (timeout < 50)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(op_ready, "command ready timeout");
      @(posedge clk);
      #1;
      op_valid = 1'b0;
      check(busy, "busy did not assert after command accept");
    end
  endtask

  task automatic run_prepared_case(input string case_name);
    integer timeout;
    engine_rsp_t held_rsp;
    begin
      $display("Running %s", case_name);
      send_command();
      timeout = 0;
      while (!rsp_valid && (timeout < 300000)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(rsp_valid, "successful command response timeout");
      if (rsp_valid) begin
        check(rsp.job_id == op_cmd.job_id, "response job_id mismatch");
        check(rsp.op_tag == op_cmd.op_tag, "response op_tag mismatch");
        check(rsp.desc_index == op_cmd.desc_index,
              "response desc_index mismatch");
        check(rsp.status == NPU_ERR_NONE, "response status not OK");
        check(rsp.produced_count == op_cmd.expected_output_count,
              "response produced_count mismatch");
      end
      if (force_rsp_block) begin
        held_rsp = rsp;
        repeat (4) begin
          @(posedge clk);
          #1;
          check(rsp_valid && (rsp === held_rsp),
                "engine response changed under backpressure");
          check(busy, "busy dropped before response acceptance");
        end
        force_rsp_block = 1'b0;
      end
      @(posedge clk);
      #1;
      check(!busy, "engine stayed busy after successful response");
      check(result_index == expected_packets,
            "not all golden result packets were accepted");
      check(!err_valid, "error visible after successful command");
    end
  endtask

  task automatic run_bad_command(input string case_name);
    integer timeout;
    npu_error_event_t held_error;
    begin
      $display("Running %s", case_name);
      expect_error = 1'b1;
      err_ready = 1'b0;
      send_command();
      timeout = 0;
      while (!err_valid && (timeout < 100)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(err_valid, "invalid command did not raise error");
      check(err.code == NPU_ERR_NFU, "invalid command error code mismatch");
      check(err.detail == 8'h30, "invalid command detail mismatch");
      held_error = err;
      repeat (4) begin
        @(posedge clk);
        #1;
        check(err_valid && (err === held_error),
              "error payload changed under backpressure");
        check(!result_valid && !rsp_valid,
              "failed command emitted result or response");
      end
      err_ready = 1'b1;
      @(posedge clk);
      #1;
      expect_error = 1'b0;
      check(!busy && op_ready, "engine did not recover after error handshake");
    end
  endtask

  task automatic pulse_flush;
    begin
      @(negedge clk);
      flush = 1'b1;
      @(posedge clk);
      #1;
      flush = 1'b0;
      check(!busy && !result_valid && !rsp_valid && !err_valid,
            "flush did not synchronously clear spatial engine");
    end
  endtask

  initial begin
    integer row;
    integer timeout;

    clk = 1'b0;
    rst_n = 1'b0;
    flush = 1'b0;
    failures = 0;
    cycle_count = 0;
    case_number = 0;
    result_index = 0;
    expected_packets = 0;
    spad_reads = 0;
    weight_reads = 0;
    accepted_results_total = 0;
    op_valid = 1'b0;
    op_cmd = '0;
    err_ready = 1'b1;
    stall_enable = 1'b1;
    force_result_block = 1'b0;
    force_rsp_block = 1'b0;
    expect_error = 1'b0;
    case_src_sel = BUF_ACT_SRC;
    held_result_valid_q = 1'b0;
    held_result_q = '0;
    weight_pending_q = 1'b0;
    weight_data_q = '0;
    weight_delay_q = 0;
    for (row = 0; row < 512; row = row + 1) begin
      weight_mem[row] = '0;
    end

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // Production-size Classifier frontend: DW5x5 over C20,H5,W101 reduces
    // height to one while preserving width through horizontal zero padding.
    prepare_case(OP_DWCONV, 5, 5, 0, PAD_VALID_H_SAME_W, 1'b0,
                 20, 20, 5, 1, 101, 13'h000, 13'h1000,
                 13'h000, 9'd0, 1'b0);
    run_prepared_case("Classifier DW5x5 VALID-H/SAME-W C20 H5xW101");

    // Even with otherwise legal geometry, code 2 must never enter the CIM
    // route; code 3 remains reserved.
    op_cmd.desc.engine = ENG_CIM;
    run_bad_command("VALID-H/SAME-W rejected on CIM route");
    op_cmd.desc.engine = ENG_NFU;
    op_cmd.desc.pad_mode = PAD_ILLEGAL3;
    run_bad_command("reserved padding code rejected");

    prepare_case(OP_DWCONV, 3, 1, 1, PAD_SAME_ZERO, 1'b0,
                 5, 5, 6, 6, 2, 13'h010, 13'h500, 13'h020, 9'd10, 1'b0);
    run_prepared_case("DW 3x1 SAME dilation=2 Cin=5 tail");

    prepare_case(OP_DWCONV, 5, 5, 0, PAD_SAME_ZERO, 1'b0,
                 3, 3, 5, 5, 3, 13'h080, 13'h600, 13'h100, 9'd20, 1'b0);
    run_prepared_case("DW 5x5 SAME Cin=3 tail");

    prepare_case(OP_CONV2D, 5, 5, 0, PAD_SAME_ZERO, 1'b1,
                 3, 5, 5, 3, 3, 13'h100, 13'h700, 13'h200, 9'd30, 1'b1);
    run_prepared_case("dense 5x5 SAME stride-H=2 Cin=3 Cout=5 SSN");

    // Full kernel matrix coverage beyond the KWS-specialized 3x1/1x3/5x5
    // paths.  Cin=6 forces an input-channel-group transition inside one tap.
    prepare_case(OP_CONV2D, 3, 3, 0, PAD_SAME_ZERO, 1'b0,
                 6, 3, 4, 4, 3, 13'h140, 13'h780, 13'h600, 9'd40, 1'b0);
    run_prepared_case("dense 3x3 SAME Cin=6 input-group transition");

    prepare_case(OP_CONV2D, 5, 3, 0, PAD_SAME_ZERO, 1'b0,
                 2, 4, 5, 5, 4, 13'h1a0, 13'h840, 13'h700, 9'd50, 1'b0);
    run_prepared_case("dense asymmetric 5x3 SAME");

    // DW+SSN checks height-band parameter indexing on a tail channel group.
    prepare_case(OP_DWCONV, 3, 3, 0, PAD_SAME_ZERO, 1'b0,
                 5, 5, 5, 5, 3, 13'h240, 13'h980, 13'h800, 9'd60, 1'b1);
    force_rsp_block = 1'b1;
    run_prepared_case("DW 3x3 SAME Cin=5 SSN and rsp stall");

    prepare_case(OP_DWCONV, 1, 3, 3, PAD_SAME_ZERO, 1'b0,
                 4, 4, 1, 1, 17, 13'h300, 13'ha80, 13'h880, 9'd90, 1'b0);
    run_prepared_case("DW 1x3 SAME dilation=8");

    // Real Normal BCResBlock temporal DW reads the H=1 branch from F1.
    case_src_sel = BUF_F1_P1;
    prepare_case(OP_DWCONV, 1, 3, 1, PAD_SAME_ZERO, 1'b0,
                 5, 5, 1, 1, 9, 13'h064, 13'hb00, 13'h900, 9'd120, 1'b0);
    run_prepared_case("F1 DW 1x3 SAME dilation=2 Cin=5");
    case_src_sel = BUF_ACT_SRC;

    prepare_case(OP_DWCONV, 3, 1, 0, PAD_VALID, 1'b0,
                 4, 4, 5, 3, 2, 13'h180, 13'h800, 13'h400, 9'd60, 1'b0);
    run_prepared_case("DW 3x1 VALID");

    // Hold a real result, prove payload stability, then synchronously cancel.
    prepare_case(OP_DWCONV, 3, 1, 0, PAD_SAME_ZERO, 1'b0,
                 4, 4, 5, 5, 1, 13'h1c0, 13'h900, 13'h480, 9'd70, 1'b0);
    force_result_block = 1'b1;
    send_command();
    timeout = 0;
    while (!result_valid && (timeout < 20000)) begin
      @(negedge clk);
      timeout = timeout + 1;
    end
    check(result_valid, "flush test never reached a held result");
    repeat (4) @(posedge clk);
    pulse_flush();
    force_result_block = 1'b0;

    // A fresh tag after flush must not observe a stale result or accumulator.
    prepare_case(OP_DWCONV, 3, 1, 0, PAD_VALID, 1'b0,
                 2, 2, 3, 1, 1, 13'h200, 13'ha00, 13'h500, 9'd80, 1'b0);
    run_prepared_case("post-flush recovery command");

    // Invalid expected count and both frozen weight-alignment rules.  Errors
    // are held stable and failed commands never emit engine_rsp.
    prepare_case(OP_DWCONV, 3, 1, 0, PAD_VALID, 1'b0,
                 2, 2, 3, 1, 1, 13'h220, 13'hb00, 13'h520, 9'd90, 1'b0);
    op_cmd.expected_output_count = op_cmd.expected_output_count + 1'b1;
    run_bad_command("bad expected output count");

    prepare_case(OP_DWCONV, 3, 1, 0, PAD_VALID, 1'b0,
                 2, 2, 3, 1, 1, 13'h320, 13'hb20, 13'h900, 9'd100, 1'b0);
    op_cmd.desc.weight_base = op_cmd.desc.weight_base + 1'b1;
    run_bad_command("DW misaligned weight base");

    prepare_case(OP_CONV2D, 3, 3, 0, PAD_SAME_ZERO, 1'b0,
                 2, 2, 3, 3, 1, 13'h340, 13'hb40, 13'h940, 9'd110, 1'b0);
    op_cmd.desc.weight_base = op_cmd.desc.weight_base + 3'd4;
    run_bad_command("dense misaligned weight base");

    prepare_case(OP_DWCONV, 3, 1, 0, PAD_SAME_ZERO, 1'b0,
                 4, 4, 3, 3, 1, 13'h080, 13'hb60, 13'h980, 9'd130, 1'b0);
    op_cmd.desc.src_sel = BUF_F1_P0;
    run_bad_command("F1 spatial source with Hin greater than one");

    if (failures == 0) begin
      $display("nfu_spatial_engine_tb PASS packets=%0d spad_reads=%0d weight_reads=%0d",
               accepted_results_total, spad_reads, weight_reads);
      $finish;
    end
    $fatal(1, "nfu_spatial_engine_tb FAIL failures=%0d", failures);
  end

endmodule
