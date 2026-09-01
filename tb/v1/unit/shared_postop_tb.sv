`timescale 1ns/1ps

module shared_postop_tb;
  import kws_npu_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;

  logic       cfg_valid;
  logic       postop_cfg_ready;
  logic       commit_cfg_ready;
  op_cmd_t    op_cfg;

  logic       eng_valid;
  logic       eng_ready;
  eng_result_t eng_result;
  logic [3:0][127:0] param_raw;

  logic       lut_req_valid;
  logic       lut_req_ready;
  logic [3:0][7:0] lut_req_addr;
  logic [3:0] lut_req_lane_valid;
  logic       lut_rsp_valid;
  logic       lut_rsp_ready;
  logic [3:0][7:0] lut_rsp_data;

  logic         postop_valid;
  logic         postop_ready;
  post_result_t postop_result;
  logic         postop_busy;
  logic         post_gate;

  logic         commit_post_valid;
  logic         commit_post_ready;

  logic         spad_wr_valid;
  logic         spad_wr_ready;
  npu_buffer_e  spad_wr_buffer;
  logic [3:0]   spad_wr_lane_valid;
  logic [3:0][12:0] spad_wr_addr;
  logic [3:0][23:0] spad_wr_data;
  logic         spad_wr_commit;
  logic         spad_bounds_error;

  logic         commit_rsp_valid;
  logic         commit_rsp_ready;
  commit_rsp_t  commit_rsp;
  logic         commit_busy;

  logic         spad_rd_req_ready;
  logic         spad_rd_rsp_valid;
  logic [3:0]   spad_rd_rsp_lane_valid;
  logic [3:0][23:0] spad_rd_rsp_data;
  logic         spad_rd_rsp_bounds_error;

  logic         lut_model_valid_q;
  logic [3:0][7:0] lut_model_data_q;
  logic [3:0][7:0] last_lut_addr_q;
  logic [3:0]   last_lut_lane_valid_q;
  integer       lut_request_count;
  integer       current_tag;

  shared_postop dut_postop (
    .clk_i                  (clk),
    .rst_ni                 (rst_n),
    .flush_i                (flush),
    .op_cfg_valid_i         (cfg_valid),
    .op_cfg_ready_o         (postop_cfg_ready),
    .op_cfg_i               (op_cfg),
    .eng_valid_i            (eng_valid),
    .eng_ready_o            (eng_ready),
    .eng_result_i           (eng_result),
    .param_raw_i            (param_raw),
    .lut_req_valid_o        (lut_req_valid),
    .lut_req_ready_i        (lut_req_ready),
    .lut_req_addr_o         (lut_req_addr),
    .lut_req_lane_valid_o   (lut_req_lane_valid),
    .lut_rsp_valid_i        (lut_rsp_valid),
    .lut_rsp_ready_o        (lut_rsp_ready),
    .lut_rsp_data_i         (lut_rsp_data),
    .post_valid_o           (postop_valid),
    .post_ready_i           (postop_ready),
    .post_result_o          (postop_result),
    .busy_o                 (postop_busy)
  );

  assign commit_post_valid = postop_valid && post_gate;
  assign postop_ready      = commit_post_ready && post_gate;

  spad_commit dut_commit (
    .clk_i                  (clk),
    .rst_ni                 (rst_n),
    .flush_i                (flush),
    .op_cfg_valid_i         (cfg_valid),
    .op_cfg_ready_o         (commit_cfg_ready),
    .op_cfg_i               (op_cfg),
    .post_valid_i           (commit_post_valid),
    .post_ready_o           (commit_post_ready),
    .post_result_i          (postop_result),
    .spad_wr_valid_o        (spad_wr_valid),
    .spad_wr_ready_i        (spad_wr_ready),
    .spad_wr_buffer_o       (spad_wr_buffer),
    .spad_wr_lane_valid_o   (spad_wr_lane_valid),
    .spad_wr_addr_o         (spad_wr_addr),
    .spad_wr_data_o         (spad_wr_data),
    .spad_wr_commit_i       (spad_wr_commit),
    .spad_bounds_error_i    (spad_bounds_error),
    .commit_rsp_valid_o     (commit_rsp_valid),
    .commit_rsp_ready_i     (commit_rsp_ready),
    .commit_rsp_o           (commit_rsp),
    .busy_o                 (commit_busy)
  );

  activation_spad dut_spad (
    .clk_i                    (clk),
    .rst_ni                   (rst_n),
    .src_role_is_b_i          (1'b0),
    .rd_req_valid_i           (1'b0),
    .rd_req_ready_o           (spad_rd_req_ready),
    .rd_buffer_i              (BUF_ACT_SRC),
    .rd_lane_valid_i          (4'b0000),
    .rd_addr_i                ('0),
    .rd_rsp_valid_o           (spad_rd_rsp_valid),
    .rd_rsp_ready_i           (1'b1),
    .rd_rsp_lane_valid_o      (spad_rd_rsp_lane_valid),
    .rd_rsp_data_o            (spad_rd_rsp_data),
    .rd_rsp_bounds_error_o    (spad_rd_rsp_bounds_error),
    .wr_valid_i               (spad_wr_valid),
    .wr_ready_o               (spad_wr_ready),
    .wr_buffer_i              (spad_wr_buffer),
    .wr_lane_valid_i          (spad_wr_lane_valid),
    .wr_addr_i                (spad_wr_addr),
    .wr_data_i                (spad_wr_data),
    .wr_commit_o              (spad_wr_commit),
    .bounds_error_o           (spad_bounds_error)
  );

  always #5 clk = ~clk;

  // Deterministic LUT model: value equals address.  This makes address clamp
  // and SiLU multiply/shift independently visible in expected results.
  assign lut_req_ready = rst_n && (!lut_model_valid_q || lut_rsp_ready);
  assign lut_rsp_valid = lut_model_valid_q;
  assign lut_rsp_data  = lut_model_data_q;

  always_ff @(posedge clk or negedge rst_n) begin : p_lut_model
    integer lane;
    if (!rst_n) begin
      lut_model_valid_q       <= 1'b0;
      lut_model_data_q        <= '0;
      last_lut_addr_q         <= '0;
      last_lut_lane_valid_q   <= '0;
      lut_request_count       <= 0;
    end else begin
      if (lut_model_valid_q && lut_rsp_ready) begin
        lut_model_valid_q <= 1'b0;
      end
      if (lut_req_valid && lut_req_ready) begin
        lut_model_valid_q     <= 1'b1;
        last_lut_addr_q       <= lut_req_addr;
        last_lut_lane_valid_q <= lut_req_lane_valid;
        lut_request_count     <= lut_request_count + 1;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          lut_model_data_q[lane] <= lut_req_addr[lane];
        end
      end
    end
  end

  function automatic logic [127:0] make_param(
    input logic signed [15:0] mult,
    input logic [5:0]         shift,
    input npu_round_e         round_mode,
    input logic signed [23:0] addend
  );
    logic [127:0] value;
    begin
      value = '0;
      value[15:0]  = mult;
      value[21:16] = shift;
      value[23:22] = round_mode;
      value[55:32] = addend;
      return value;
    end
  endfunction

  task automatic load_config(
    input logic        fuse_bias,
    input logic        fuse_bn,
    input logic        fuse_ssn,
    input logic        fuse_relu,
    input logic        fuse_silu,
    input npu_buffer_e dst_buffer,
    input logic [16:0] expected_count,
    input string       case_name
  );
    begin
      while (!(postop_cfg_ready && commit_cfg_ready)) begin
        @(negedge clk);
      end
      @(negedge clk);
      current_tag = current_tag + 1;
      op_cfg = '0;
      op_cfg.job_id                 = 16'h5a01;
      op_cfg.op_tag                 = current_tag[6:0];
      op_cfg.desc_index             = current_tag[6:0];
      op_cfg.desc.fuse_bias         = fuse_bias;
      op_cfg.desc.fuse_bn           = fuse_bn;
      op_cfg.desc.fuse_ssn          = fuse_ssn;
      op_cfg.desc.fuse_relu         = fuse_relu;
      op_cfg.desc.fuse_silu         = fuse_silu;
      op_cfg.desc.dst_sel           = dst_buffer;
      op_cfg.expected_output_count  = expected_count;
      cfg_valid = 1'b1;
      if (!postop_cfg_ready || !commit_cfg_ready) begin
        $fatal(1, "%s: configuration ports were not simultaneously ready",
               case_name);
      end
      @(posedge clk);
      @(negedge clk);
      cfg_valid = 1'b0;
      if (!postop_busy || !commit_busy || !eng_ready) begin
        $fatal(1, "%s: configuration was not retained", case_name);
      end
    end
  endtask

  task automatic send_packet(
    input logic [3:0]         lane_valid,
    input logic [3:0][39:0]   lane_acc,
    input logic [3:0][127:0]  lane_param,
    input logic [3:0][12:0]   dst_addr,
    input logic               last_elem,
    input logic [3:0][23:0]   expected_data,
    input integer             output_stall_cycles,
    input string              case_name
  );
    post_result_t held_result;
    integer cycle;
    begin
      while (!eng_ready) begin
        @(negedge clk);
      end
      @(negedge clk);
      post_gate                 = (output_stall_cycles == 0);
      eng_result               = '0;
      eng_result.job_id        = 16'h5a01;
      eng_result.op_tag        = current_tag[6:0];
      eng_result.desc_index    = current_tag[6:0];
      eng_result.lane_valid    = lane_valid;
      eng_result.lane_data     = lane_acc;
      eng_result.dst_addr      = dst_addr;
      eng_result.last_elem     = last_elem;
      param_raw                = lane_param;
      eng_valid               = 1'b1;
      if (!eng_ready) begin
        $fatal(1, "%s: engine packet was not accepted", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      eng_valid = 1'b0;

      while (!postop_valid) begin
        @(negedge clk);
      end
      if ((postop_result.job_id != 16'h5a01) ||
          (postop_result.op_tag != current_tag[6:0]) ||
          (postop_result.desc_index != current_tag[6:0]) ||
          (postop_result.lane_valid !== lane_valid) ||
          (postop_result.dst_addr !== dst_addr) ||
          (postop_result.last_elem !== last_elem) ||
          (postop_result.lane_data !== expected_data)) begin
        $fatal(1, "%s: post-op result mismatch data=%h expected=%h",
               case_name, postop_result.lane_data, expected_data);
      end

      held_result = postop_result;
      for (cycle = 0; cycle < output_stall_cycles; cycle = cycle + 1) begin
        if (!postop_valid || postop_ready ||
            (postop_result !== held_result)) begin
          $fatal(1, "%s: post-op payload changed under backpressure",
                 case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end

      post_gate = 1'b1;
      @(posedge clk);
      @(negedge clk);
      if (postop_valid) begin
        $fatal(1, "%s: post-op output did not handshake", case_name);
      end
    end
  endtask

  task automatic wait_commit_response(
    input npu_error_e expected_status,
    input logic [31:0] expected_count,
    input integer      hold_cycles,
    input string       case_name
  );
    commit_rsp_t held_rsp;
    integer cycle;
    begin
      commit_rsp_ready = 1'b0;
      while (!commit_rsp_valid) begin
        @(negedge clk);
      end
      if ((commit_rsp.job_id != 16'h5a01) ||
          (commit_rsp.op_tag != current_tag[6:0]) ||
          (commit_rsp.desc_index != current_tag[6:0]) ||
          (commit_rsp.status != expected_status) ||
          (commit_rsp.committed_count != expected_count)) begin
        $fatal(1,
               "%s: commit response mismatch status=%h/%h count=%0d/%0d",
               case_name, commit_rsp.status, expected_status,
               commit_rsp.committed_count, expected_count);
      end
      held_rsp = commit_rsp;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        if (!commit_rsp_valid || (commit_rsp !== held_rsp)) begin
          $fatal(1, "%s: commit response changed under backpressure",
                 case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      commit_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      commit_rsp_ready = 1'b0;
      if (commit_rsp_valid) begin
        $fatal(1, "%s: commit response did not retire", case_name);
      end
    end
  endtask

  task automatic check_spad(
    input npu_buffer_e        buffer,
    input logic [3:0]         lane_valid,
    input logic [3:0][12:0]   addr,
    input logic [3:0][23:0]   expected,
    input string              case_name
  );
    integer lane;
    logic [23:0] actual;
    begin
      for (lane = 0; lane < 4; lane = lane + 1) begin
        if (lane_valid[lane]) begin
          case (buffer)
            BUF_ACT_SRC: actual = dut_spad.act_a_mem[lane][addr[lane]];
            BUF_ACT_DST: actual = dut_spad.act_b_mem[lane][addr[lane]];
            BUF_F1_P0:   actual = dut_spad.f1_p0_mem[lane][addr[lane]];
            BUF_F1_P1:   actual = dut_spad.f1_p1_mem[lane][addr[lane]];
            default:     actual = 'x;
          endcase
          if (actual !== expected[lane]) begin
            $fatal(1, "%s: bank %0d SPAD=%h expected=%h",
                   case_name, lane, actual, expected[lane]);
          end
        end
      end
    end
  endtask

  initial begin : p_test
    logic [3:0][39:0]  acc4;
    logic [3:0][127:0] params4;
    logic [3:0][12:0]  addr4;
    logic [3:0][23:0]  expected4;

    clk              = 1'b0;
    rst_n            = 1'b0;
    flush            = 1'b0;
    cfg_valid        = 1'b0;
    op_cfg           = '0;
    eng_valid        = 1'b0;
    eng_result       = '0;
    param_raw        = '0;
    post_gate        = 1'b1;
    commit_rsp_ready = 1'b0;
    current_tag      = 0;

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;
    #1;
    if (!postop_cfg_ready || !commit_cfg_ready) begin
      $fatal(1, "post-op/commit configuration ports not ready after reset");
    end

    // One descriptor, two packets: covers four-lane commit, tail-lane commit,
    // shift 0/1/39/40, positive/negative exact ties and output backpressure.
    load_config(1'b0, 1'b0, 1'b0, 1'b0, 1'b0,
                BUF_ACT_DST, 17'd6, "shift and tail configuration");
    acc4 = '0;
    params4 = '0;
    addr4 = '{13'd10, 13'd10, 13'd10, 13'd10};
    expected4 = '0;
    acc4[0] = 40'sd3;
    params4[0] = make_param(16'sd1, 6'd1, ROUND_TIES_AWAY, 24'sd0);
    expected4[0] = 24'sd2;
    acc4[1] = -40'sd3;
    params4[1] = make_param(16'sd1, 6'd1, ROUND_TIES_AWAY, 24'sd0);
    expected4[1] = -24'sd2;
    acc4[2] = 40'sh7f_ffff_ffff;
    params4[2] = make_param(16'sd1, 6'd39, ROUND_TIES_AWAY, 24'sd0);
    expected4[2] = 24'sd1;
    acc4[3] = 40'sh80_0000_0000;
    params4[3] = make_param(16'sd1, 6'd40, ROUND_ARSHIFT, 24'sd0);
    expected4[3] = -24'sd1;
    send_packet(4'b1111, acc4, params4, addr4, 1'b0, expected4, 4,
                "shift/ties four-lane packet");
    repeat (2) @(posedge clk);
    check_spad(BUF_ACT_DST, 4'b1111, addr4, expected4,
               "shift/ties four-lane commit");

    acc4 = '0;
    params4 = '0;
    addr4 = '{13'd11, 13'd11, 13'd11, 13'd11};
    expected4 = '0;
    acc4[0] = 40'sd11;
    acc4[1] = -40'sd11;
    params4[0] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    params4[1] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    expected4[0] = 24'sd11;
    expected4[1] = -24'sd11;
    send_packet(4'b0011, acc4, params4, addr4, 1'b1, expected4, 0,
                "shift-zero tail packet");
    wait_commit_response(NPU_ERR_NONE, 32'd6, 3,
                         "six-element atomic completion");
    check_spad(BUF_ACT_DST, 4'b0011, addr4, expected4,
               "tail-lane commit");

    // Bias and both signed A24 saturation endpoints.
    load_config(1'b1, 1'b0, 1'b0, 1'b0, 1'b0,
                BUF_ACT_SRC, 17'd4, "bias/saturation configuration");
    acc4 = '0;
    params4 = '0;
    addr4 = '{13'd20, 13'd20, 13'd20, 13'd20};
    expected4 = '0;
    acc4[0] = 40'sd5;
    params4[0] = make_param(16'sd2, 6'd0, ROUND_ARSHIFT, -24'sd3);
    expected4[0] = 24'sd7;
    acc4[1] = 40'sd8_388_608;
    params4[1] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    expected4[1] = 24'sh7f_ffff;
    acc4[2] = -40'sd8_388_609;
    params4[2] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    expected4[2] = 24'sh80_0000;
    acc4[3] = -40'sd4;
    params4[3] = make_param(-16'sd2, 6'd0, ROUND_ARSHIFT, 24'sd0);
    expected4[3] = 24'sd8;
    send_packet(4'b1111, acc4, params4, addr4, 1'b1, expected4, 0,
                "bias and A24 saturation");
    wait_commit_response(NPU_ERR_NONE, 32'd4, 0,
                         "bias/saturation completion");
    check_spad(BUF_ACT_SRC, 4'b1111, addr4, expected4,
               "bias/saturation commit");

    // ReLU is after affine and before saturation; invalid tail lanes remain 0.
    load_config(1'b0, 1'b0, 1'b0, 1'b1, 1'b0,
                BUF_F1_P1, 17'd2, "ReLU configuration");
    acc4 = '0;
    params4 = '0;
    addr4 = '{13'd40, 13'd40, 13'd40, 13'd40};
    expected4 = '0;
    acc4[0] = -40'sd12;
    acc4[1] = 40'sd23;
    params4[0] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    params4[1] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    expected4[0] = 24'sd0;
    expected4[1] = 24'sd23;
    send_packet(4'b0011, acc4, params4, addr4, 1'b1, expected4, 0,
                "ReLU tail packet");
    wait_commit_response(NPU_ERR_NONE, 32'd2, 0, "ReLU completion");
    check_spad(BUF_F1_P1, 4'b0011, addr4, expected4, "ReLU commit");

    // Identity LUT exposes clamp addresses 0, 255 and an in-range address 129.
    load_config(1'b0, 1'b0, 1'b0, 1'b0, 1'b1,
                BUF_ACT_DST, 17'd3, "SiLU configuration");
    acc4 = '0;
    params4 = '0;
    addr4 = '{13'd50, 13'd50, 13'd50, 13'd50};
    expected4 = '0;
    acc4[0] = -40'sd8_454_144; // (-129) << 16 -> clamp low.
    acc4[1] =  40'sd8_388_608; // 128 << 16 -> clamp high.
    acc4[2] =  40'sd65_536;    // 1 << 16 -> LUT address 129.
    params4[0] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    params4[1] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    params4[2] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    expected4[0] = 24'sd0;
    expected4[1] = 24'h7f_8000;
    expected4[2] = 24'h00_8100;
    send_packet(4'b0111, acc4, params4, addr4, 1'b1, expected4, 2,
                "SiLU clamp and multiply");
    if ((last_lut_addr_q[0] != 8'd0) ||
        (last_lut_addr_q[1] != 8'd255) ||
        (last_lut_addr_q[2] != 8'd129) ||
        (last_lut_lane_valid_q != 4'b0111) ||
        (lut_request_count != 1)) begin
      $fatal(1, "SiLU LUT address clamp mismatch addr=%h mask=%h requests=%0d",
             last_lut_addr_q, last_lut_lane_valid_q, lut_request_count);
    end
    wait_commit_response(NPU_ERR_NONE, 32'd3, 1, "SiLU completion");
    check_spad(BUF_ACT_DST, 4'b0111, addr4, expected4, "SiLU commit");

    // Early last/count mismatch is POSTOP and must have no SPAD write.
    load_config(1'b0, 1'b0, 1'b0, 1'b0, 1'b0,
                BUF_ACT_SRC, 17'd4, "early-last error configuration");
    acc4 = '0;
    params4 = '0;
    addr4 = '{13'd60, 13'd60, 13'd60, 13'd60};
    expected4 = '0;
    params4[0] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    params4[1] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    params4[2] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    send_packet(4'b0111, acc4, params4, addr4, 1'b1, expected4, 0,
                "early-last error packet");
    wait_commit_response(NPU_ERR_POSTOP, 32'd0, 2,
                         "early-last POSTOP response");

    // SPAD rejects the whole vector if only one selected bank is out of range.
    dut_spad.f1_p0_mem[0][30] = 24'h12_3456;
    load_config(1'b0, 1'b0, 1'b0, 1'b0, 1'b0,
                BUF_F1_P0, 17'd2, "atomic bounds configuration");
    acc4 = '0;
    params4 = '0;
    addr4 = '0;
    expected4 = '0;
    acc4[0] = 40'sd9;
    acc4[1] = 40'sd10;
    params4[0] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    params4[1] = make_param(16'sd1, 6'd0, ROUND_ARSHIFT, 24'sd0);
    addr4[0] = 13'd30;
    addr4[1] = 13'd512;
    expected4[0] = 24'sd9;
    expected4[1] = 24'sd10;
    send_packet(4'b0011, acc4, params4, addr4, 1'b1, expected4, 0,
                "atomic bounds packet");
    wait_commit_response(NPU_ERR_SPAD_BOUNDS, 32'd0, 1,
                         "atomic SPAD bounds response");
    if (dut_spad.f1_p0_mem[0][30] !== 24'h12_3456) begin
      $fatal(1, "atomic SPAD rejection partially modified legal bank");
    end

    if (postop_busy || commit_busy || !postop_cfg_ready ||
        !commit_cfg_ready) begin
      $fatal(1, "post-op/commit did not return to idle");
    end

    $display("PASS: shared post-op arithmetic, elastic stalls and atomic SPAD commit");
    $finish;
  end

endmodule
