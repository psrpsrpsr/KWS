`timescale 1ns/1ps

// Directed Normal-BCResBlock NFU chain.
//
// The testbench models the architectural shared-postop/SPAD-commit boundary
// between commands while directly testing nfu_core's raw ACC40 interface:
//   DW 3x1 + identity SSN : ACT_SRC -> ACT_DST
//   AVGPOOL_H             : ACT_DST -> F1_P0
//   DW 1x3, dilation=2    : F1_P0   -> F1_P1
//   PW 1x1                : F1_P1   -> F1_P0
//   RESADD + ReLU         : ACT_DST + broadcast(P0) + ACT_SRC -> ACT_DST
// A final COPY after a TB-driven quiescent role transition proves that the
// completed physical-B tensor is visible as logical ACT_SRC after the
// architecturally required barrier/swap point.  Sequencer barrier behavior is
// covered separately by job_sequencer_tb.
module nfu_bcresblock_tb;

  import kws_npu_pkg::*;

  localparam int TEST_W       = 5;
  localparam int TEST_H       = 5;
  localparam int TEST_C       = 6;
  localparam int TEST_CGROUPS = 2;
  localparam int FULL_ELEMS   = TEST_W * TEST_H * TEST_C;
  localparam int F1_ELEMS     = TEST_W * TEST_C;
  localparam int FULL_PACKETS = TEST_W * TEST_H * TEST_CGROUPS;
  localparam int F1_PACKETS   = TEST_W * TEST_CGROUPS;

  // The same bank-local base is intentional.  RESADD's auxiliary tensor has
  // no independent base in the v1 descriptor, while each logical buffer has
  // independent physical storage.
  localparam int BLOCK_BASE       = 100;
  localparam int ROLE_PROBE_BASE  = 1000;
  localparam int DW_H_WEIGHT_BASE = 0;
  localparam int DW_W_WEIGHT_BASE = 32;
  localparam int PW_WEIGHT_BASE   = 64;
  localparam int SSN_PARAM_BASE   = 2018;
  localparam int POOL_PARAM_BASE  = 40;
  localparam int DW_W_PARAM_BASE  = 80;
  localparam int PW_PARAM_BASE    = 96;
  localparam int RES_PARAM_BASE   = 112;

  localparam int PH_NONE  = 0;
  localparam int PH_DW_H  = 1;
  localparam int PH_POOL  = 2;
  localparam int PH_DW_W  = 3;
  localparam int PH_PW    = 4;
  localparam int PH_RES   = 5;
  localparam int PH_PROBE = 6;

  localparam int COMMIT_NONE = 0;
  localparam int COMMIT_ID   = 1;
  localparam int COMMIT_AVG5 = 2;
  localparam int COMMIT_RELU = 3;
  localparam int WAIT_TIMEOUT = 200_000;

  logic clk;
  logic rst_n;
  logic flush;
  integer failures;
  integer error_count;
  integer active_phase;
  integer result_packets;
  integer result_elements;
  integer last_results;
  integer role_transition_count;
  integer read_act_src_count;
  integer read_act_dst_count;
  integer read_p0_count;
  integer read_p1_count;
  integer weight_read_count;
  logic   accepted_last_result;
  logic   previous_spad_role;

  integer signed input_golden [0:FULL_ELEMS-1];
  integer signed dw_h_raw     [0:FULL_ELEMS-1];
  integer signed dw_h_arch    [0:FULL_ELEMS-1];
  integer signed pool_raw     [0:F1_ELEMS-1];
  integer signed pool_arch    [0:F1_ELEMS-1];
  integer signed dw_w_raw     [0:F1_ELEMS-1];
  integer signed dw_w_arch    [0:F1_ELEMS-1];
  integer signed pw_raw       [0:F1_ELEMS-1];
  integer signed pw_arch      [0:F1_ELEMS-1];
  integer signed res_raw      [0:FULL_ELEMS-1];
  integer signed final_arch   [0:FULL_ELEMS-1];
  integer signed dw_h_weight [0:3*TEST_C-1];
  integer signed dw_w_weight [0:3*TEST_C-1];
  integer signed pw_weight   [0:TEST_C*TEST_C-1];

  logic             busy;
  logic             op_valid;
  logic             op_ready;
  op_cmd_t          op_cmd;
  logic             result_valid;
  logic             result_ready;
  eng_result_t      result;
  logic             rsp_valid;
  logic             rsp_ready;
  engine_rsp_t      rsp;
  logic             err_valid;
  logic             err_ready;
  npu_error_event_t err;

  logic             spad_role;
  logic             spad_rd_req_valid;
  logic             spad_rd_req_ready;
  npu_buffer_e      spad_rd_buffer;
  logic [3:0]       spad_rd_lane_valid;
  logic [3:0][12:0] spad_rd_addr;
  logic             spad_rd_rsp_valid;
  logic             spad_rd_rsp_ready;
  logic [3:0]       spad_rd_rsp_lane_valid;
  logic [3:0][23:0] spad_rd_rsp_data;
  logic             spad_rd_rsp_bounds_error;
  logic             spad_mem_rd_req_valid;
  logic             spad_mem_rd_req_ready;

  logic             spad_wr_valid;
  logic             spad_wr_ready;
  npu_buffer_e      spad_wr_buffer;
  logic [3:0]       spad_wr_lane_valid;
  logic [3:0][12:0] spad_wr_addr;
  logic [3:0][23:0] spad_wr_data;
  logic             spad_wr_commit;
  logic             spad_wr_bounds_error;
  logic             spad_bounds_error;

  logic             stall_enable;
  logic [15:0]      stall_lfsr;
  logic             spad_req_allow;
  logic             weight_req_allow;

  logic             weight_req_valid;
  logic             weight_req_ready;
  logic [8:0]       weight_req_row;
  logic             weight_rsp_valid;
  logic             weight_rsp_ready;
  logic [127:0]     weight_rsp_data;
  logic [127:0]     weight_mem [0:511];
  logic             weight_rsp_pending_q;
  logic [127:0]     weight_rsp_data_q;
  integer           weight_rsp_delay_q;

  logic             spad_stalled_q;
  npu_buffer_e      stalled_spad_buffer_q;
  logic [3:0]       stalled_spad_lane_valid_q;
  logic [3:0][12:0] stalled_spad_addr_q;
  logic             weight_stalled_q;
  logic [8:0]       stalled_weight_row_q;

  nfu_core u_dut (
    .clk_i                         (clk),
    .rst_ni                        (rst_n),
    .flush_i                       (flush),
    .busy_o                        (busy),
    .op_cmd_valid_i                (op_valid),
    .op_cmd_ready_o                (op_ready),
    .op_cmd_i                      (op_cmd),
    .eng_result_valid_o            (result_valid),
    .eng_result_ready_i            (result_ready),
    .eng_result_o                  (result),
    .engine_rsp_valid_o            (rsp_valid),
    .engine_rsp_ready_i            (rsp_ready),
    .engine_rsp_o                  (rsp),
    .err_valid_o                   (err_valid),
    .err_ready_i                   (err_ready),
    .err_o                         (err),
    .spad_src_role_is_b_o          (spad_role),
    .spad_rd_req_valid_o           (spad_rd_req_valid),
    .spad_rd_req_ready_i           (spad_rd_req_ready),
    .spad_rd_buffer_o              (spad_rd_buffer),
    .spad_rd_lane_valid_o          (spad_rd_lane_valid),
    .spad_rd_addr_o                (spad_rd_addr),
    .spad_rd_rsp_valid_i           (spad_rd_rsp_valid),
    .spad_rd_rsp_ready_o           (spad_rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i      (spad_rd_rsp_lane_valid),
    .spad_rd_rsp_data_i            (spad_rd_rsp_data),
    .spad_rd_rsp_bounds_error_i    (spad_rd_rsp_bounds_error),
    .weight_req_valid_o            (weight_req_valid),
    .weight_req_ready_i            (weight_req_ready),
    .weight_req_row_o              (weight_req_row),
    .weight_rsp_valid_i            (weight_rsp_valid),
    .weight_rsp_ready_o            (weight_rsp_ready),
    .weight_rsp_data_i             (weight_rsp_data)
  );

  activation_spad u_spad (
    .clk_i                    (clk),
    .rst_ni                   (rst_n),
    .src_role_is_b_i          (spad_role),
    .rd_req_valid_i           (spad_mem_rd_req_valid),
    .rd_req_ready_o           (spad_mem_rd_req_ready),
    .rd_buffer_i              (spad_rd_buffer),
    .rd_lane_valid_i          (spad_rd_lane_valid),
    .rd_addr_i                (spad_rd_addr),
    .rd_rsp_valid_o           (spad_rd_rsp_valid),
    .rd_rsp_ready_i           (spad_rd_rsp_ready),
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
    .wr_bounds_error_o        (spad_wr_bounds_error),
    .bounds_error_o           (spad_bounds_error)
  );

  assign spad_req_allow = !stall_enable || stall_lfsr[0] ||
                          stall_lfsr[3];
  assign weight_req_allow = !stall_enable || stall_lfsr[1] ||
                            stall_lfsr[5];
  assign spad_mem_rd_req_valid = spad_rd_req_valid && spad_req_allow;
  assign spad_rd_req_ready = spad_mem_rd_req_ready && spad_req_allow;

  assign weight_req_ready = rst_n && weight_req_allow &&
                            !weight_rsp_pending_q;
  assign weight_rsp_valid = weight_rsp_pending_q &&
                            (weight_rsp_delay_q == 0);
  assign weight_rsp_data = weight_rsp_data_q;

  always #5 clk = ~clk;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      stall_lfsr <= 16'h1d0f;
    end else begin
      stall_lfsr <= {stall_lfsr[14:0],
                     stall_lfsr[15] ^ stall_lfsr[13] ^
                     stall_lfsr[12] ^ stall_lfsr[10]};
    end
  end

  // One held response slot models the common-row/four-bank Weight SRAM.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      weight_rsp_pending_q <= 1'b0;
      weight_rsp_data_q    <= '0;
      weight_rsp_delay_q   <= 0;
    end else begin
      if (weight_rsp_pending_q && (weight_rsp_delay_q > 0)) begin
        weight_rsp_delay_q <= weight_rsp_delay_q - 1;
      end
      if (weight_rsp_valid && weight_rsp_ready) begin
        weight_rsp_pending_q <= 1'b0;
      end
      if (weight_req_valid && weight_req_ready) begin
        weight_rsp_pending_q <= 1'b1;
        weight_rsp_data_q    <= weight_mem[weight_req_row];
        weight_rsp_delay_q   <= stall_enable ? stall_lfsr[7:6] : 0;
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

  function automatic integer full_index(
    input integer w,
    input integer h,
    input integer c
  );
    return ((w * TEST_H + h) * TEST_C) + c;
  endfunction

  function automatic integer f1_index(
    input integer w,
    input integer c
  );
    return (w * TEST_C) + c;
  endfunction

  function automatic integer signed avg5_q16(input integer signed value);
    longint signed product;
    begin
      product = value;
      product = product * 13107;
      return product >>> 16;
    end
  endfunction

  function automatic integer signed expected_raw(
    input integer phase,
    input integer w,
    input integer h,
    input integer c
  );
    case (phase)
      PH_DW_H:  return dw_h_raw[full_index(w, h, c)];
      PH_POOL:  return pool_raw[f1_index(w, c)];
      PH_DW_W:  return dw_w_raw[f1_index(w, c)];
      PH_PW:    return pw_raw[f1_index(w, c)];
      PH_RES:   return res_raw[full_index(w, h, c)];
      PH_PROBE: return final_arch[full_index(w, h, c)];
      default:  return 0;
    endcase
  endfunction

  function automatic integer signed postop_value(
    input integer mode,
    input integer signed raw_value
  );
    case (mode)
      COMMIT_AVG5: return avg5_q16(raw_value);
      COMMIT_RELU: return (raw_value < 0) ? 0 : raw_value;
      default:     return raw_value;
    endcase
  endfunction

  task automatic set_weight_byte(
    input integer byte_address,
    input integer signed value
  );
    integer row_index;
    integer byte_index;
    begin
      row_index  = byte_address >> 4;
      byte_index = byte_address & 15;
      weight_mem[row_index][byte_index*8 +: 8] = value[7:0];
    end
  endtask

  task automatic write_spad_group(
    input npu_buffer_e buffer,
    input logic [3:0] lane_mask,
    input logic [12:0] address,
    input logic [3:0][23:0] data
  );
    integer lane;
    begin
      @(negedge clk);
      spad_wr_buffer     = buffer;
      spad_wr_lane_valid = lane_mask;
      for (lane = 0; lane < 4; lane = lane + 1) begin
        spad_wr_addr[lane] = address;
      end
      spad_wr_data  = data;
      spad_wr_valid = 1'b1;
      do begin
        @(posedge clk);
      end while (!spad_wr_ready);
      #1;
      check(spad_wr_commit, "SPAD write did not commit");
      check(!spad_wr_bounds_error && !spad_bounds_error,
            "SPAD write reported a bounds error");
      @(negedge clk);
      spad_wr_valid = 1'b0;
    end
  endtask

  function automatic op_cmd_t make_base_cmd(
    input npu_opcode_e opcode,
    input logic [6:0] tag,
    input npu_buffer_e src_sel,
    input npu_buffer_e dst_sel,
    input npu_buffer_e aux_sel,
    input integer cin,
    input integer cout,
    input integer hin,
    input integer hout,
    input integer width,
    input integer count
  );
    op_cmd_t value;
    begin
      value = '0;
      value.job_id                = 16'hbc01;
      value.op_tag                = tag;
      value.desc_index            = tag;
      value.src_role_is_b         = 1'b0;
      value.desc.opcode           = opcode;
      value.desc.engine           = ENG_NFU;
      value.desc.kernel_h         = 3'd1;
      value.desc.kernel_w         = 3'd1;
      value.desc.pad_mode         = PAD_VALID;
      value.desc.cin              = cin;
      value.desc.cout             = cout;
      value.desc.hin              = hin;
      value.desc.hout             = hout;
      value.desc.width            = width;
      value.desc.src_sel          = src_sel;
      value.desc.dst_sel          = dst_sel;
      value.desc.aux_sel          = aux_sel;
      value.desc.src_base         = BLOCK_BASE;
      value.desc.dst_base         = BLOCK_BASE;
      value.expected_output_count = count;
      return value;
    end
  endfunction

  function automatic op_cmd_t make_dw_h_cmd;
    op_cmd_t value;
    begin
      value = make_base_cmd(OP_DWCONV, 7'd1, BUF_ACT_SRC, BUF_ACT_DST,
                            BUF_ACT_SRC, TEST_C, TEST_C, TEST_H, TEST_H,
                            TEST_W, FULL_ELEMS);
      value.desc.kernel_h    = 3'd3;
      value.desc.kernel_w    = 3'd1;
      value.desc.pad_mode    = PAD_SAME_ZERO;
      value.desc.weight_base = DW_H_WEIGHT_BASE;
      value.desc.param_base  = SSN_PARAM_BASE;
      value.desc.fuse_ssn    = 1'b1;
      return value;
    end
  endfunction

  function automatic op_cmd_t make_pool_cmd;
    op_cmd_t value;
    begin
      value = make_base_cmd(OP_AVGPOOL_H, 7'd2, BUF_ACT_DST, BUF_F1_P0,
                            BUF_ACT_SRC, TEST_C, TEST_C, TEST_H, 1,
                            TEST_W, F1_ELEMS);
      value.desc.param_base = POOL_PARAM_BASE;
      return value;
    end
  endfunction

  function automatic op_cmd_t make_dw_w_cmd;
    op_cmd_t value;
    begin
      value = make_base_cmd(OP_DWCONV, 7'd3, BUF_F1_P0, BUF_F1_P1,
                            BUF_ACT_SRC, TEST_C, TEST_C, 1, 1,
                            TEST_W, F1_ELEMS);
      value.desc.kernel_h      = 3'd1;
      value.desc.kernel_w      = 3'd3;
      value.desc.dilation_log2 = 2'd1;
      value.desc.pad_mode      = PAD_SAME_ZERO;
      value.desc.weight_base   = DW_W_WEIGHT_BASE;
      value.desc.param_base    = DW_W_PARAM_BASE;
      return value;
    end
  endfunction

  function automatic op_cmd_t make_pw_cmd;
    op_cmd_t value;
    begin
      value = make_base_cmd(OP_PWCONV, 7'd4, BUF_F1_P1, BUF_F1_P0,
                            BUF_ACT_SRC, TEST_C, TEST_C, 1, 1,
                            TEST_W, F1_ELEMS);
      value.desc.weight_base = PW_WEIGHT_BASE;
      value.desc.param_base  = PW_PARAM_BASE;
      return value;
    end
  endfunction

  function automatic op_cmd_t make_res_cmd;
    op_cmd_t value;
    begin
      value = make_base_cmd(OP_RESADD, 7'd5, BUF_ACT_DST, BUF_ACT_DST,
                            BUF_F1_P0, TEST_C, TEST_C, TEST_H, TEST_H,
                            TEST_W, FULL_ELEMS);
      value.desc.has_shortcut = 1'b1;
      value.desc.fuse_relu    = 1'b1;
      value.desc.phase_barrier = 1'b1;
      value.desc.swap_on_done = 1'b1;
      value.desc.last         = 1'b1;
      value.desc.param_base   = RES_PARAM_BASE;
      return value;
    end
  endfunction

  function automatic op_cmd_t make_probe_cmd;
    op_cmd_t value;
    begin
      value = make_base_cmd(OP_COPY, 7'd6, BUF_ACT_SRC, BUF_ACT_DST,
                            BUF_ACT_SRC, TEST_C, TEST_C, TEST_H, TEST_H,
                            TEST_W, FULL_ELEMS);
      value.src_role_is_b = 1'b1;
      value.desc.dst_base = ROLE_PROBE_BASE;
      value.desc.param_base = RES_PARAM_BASE;
      return value;
    end
  endfunction

  task automatic send_command(input op_cmd_t command);
    begin
      @(negedge clk);
      op_cmd   = command;
      op_valid = 1'b1;
      do begin
        @(posedge clk);
      end while (!op_ready);
      #1;
      op_valid = 1'b0;
      check(busy && !op_ready,
            "NFU did not become exclusively busy after command accept");
      check(spad_role == command.src_role_is_b,
            "command did not select the requested logical A/B role");
    end
  endtask

  task automatic wait_result;
    integer timeout;
    begin
      timeout = 0;
      while (!result_valid && (timeout < WAIT_TIMEOUT) &&
             (error_count == 0)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      if (!result_valid || (error_count != 0)) begin
        $fatal(1, "NFU phase %0d result timeout/error", active_phase);
      end
      check(!rsp_valid, "engine response overlapped an unaccepted result");
    end
  endtask

  task automatic accept_result;
    begin
      @(negedge clk);
      result_ready = 1'b1;
      @(posedge clk);
      #1;
      result_ready = 1'b0;
    end
  endtask

  task automatic commit_pending_result(
    input npu_buffer_e buffer,
    input integer mode
  );
    logic [3:0][23:0] commit_data;
    integer lane;
    integer signed converted;
    begin
      commit_data = '0;
      for (lane = 0; lane < 4; lane = lane + 1) begin
        if (result.lane_valid[lane]) begin
          converted = postop_value(mode, $signed(result.lane_data[lane]));
          check((converted <= 8_388_607) && (converted >= -8_388_608),
                "TB shared-postop value did not fit A24");
          commit_data[lane] = converted[23:0];
        end
      end
      write_spad_group(buffer, result.lane_valid,
                       result.dst_addr[0], commit_data);
    end
  endtask

  task automatic expect_response(
    input op_cmd_t command,
    input integer expected_packets
  );
    engine_rsp_t snapshot;
    integer timeout;
    integer hold_cycles;
    begin
      timeout = 0;
      while (!rsp_valid && (timeout < WAIT_TIMEOUT) &&
             (error_count == 0)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      if (!rsp_valid || (error_count != 0)) begin
        $fatal(1, "NFU phase %0d response timeout/error", active_phase);
      end
      snapshot = rsp;
      check((rsp.status == NPU_ERR_NONE) &&
            (rsp.job_id == command.job_id) &&
            (rsp.op_tag == command.op_tag) &&
            (rsp.desc_index == command.desc_index) &&
            (rsp.produced_count == command.expected_output_count),
            "response tag/status/produced_count mismatch");
      check(result_packets == expected_packets,
            "result packet count mismatch");
      check(result_elements == command.expected_output_count,
            "result element handshake count mismatch");
      check(last_results == 1,
            "last_elem was not unique for the operation");

      hold_cycles = 2 + int'(stall_lfsr[1:0]);
      repeat (hold_cycles) begin
        @(posedge clk);
        #1;
        check(rsp_valid && (rsp === snapshot),
              "engine response changed under backpressure");
      end
      @(negedge clk);
      rsp_ready = 1'b1;
      @(posedge clk);
      #1;
      rsp_ready = 1'b0;
      check(!busy && op_ready,
            "NFU did not return idle after response acceptance");
    end
  endtask

  task automatic wait_storage_drain;
    integer timeout;
    begin
      timeout = 0;
      while ((busy || spad_rd_rsp_valid || weight_rsp_pending_q ||
              spad_rd_req_valid || weight_req_valid) &&
             (timeout < WAIT_TIMEOUT)) begin
        @(posedge clk);
        timeout = timeout + 1;
      end
      check(timeout < WAIT_TIMEOUT,
            "operator boundary did not reach storage quiescence");
      repeat (2) begin
        @(posedge clk);
        #1;
        check(!busy && !spad_rd_rsp_valid && !weight_rsp_pending_q &&
              !spad_rd_req_valid && !weight_req_valid,
              "operator boundary was not stably quiescent");
      end
    end
  endtask

  task automatic run_operation(
    input op_cmd_t command,
    input integer phase,
    input integer commit_mode
  );
    eng_result_t held_result;
    integer w;
    integer h;
    integer group;
    integer lane;
    integer c;
    integer expected_address;
    integer expected_parameter;
    integer expected_packets;
    integer hold_cycles;
    logic [3:0] expected_mask;
    begin
      active_phase = phase;
      stall_enable = 1'b1;
      send_command(command);
      expected_packets = int'(command.desc.width) *
                         int'(command.desc.hout) * TEST_CGROUPS;

      for (w = 0; w < int'(command.desc.width); w = w + 1) begin
        for (h = 0; h < int'(command.desc.hout); h = h + 1) begin
          for (group = 0; group < TEST_CGROUPS; group = group + 1) begin
            wait_result();
            held_result = result;
            expected_mask = group ? 4'b0011 : 4'b1111;
            expected_address = int'(command.desc.dst_base) +
                ((w * int'(command.desc.hout) + h) * TEST_CGROUPS) + group;
            check((result.job_id == command.job_id) &&
                  (result.op_tag == command.op_tag) &&
                  (result.desc_index == command.desc_index),
                  $sformatf("phase %0d result tag mismatch", phase));
            check(result.lane_valid == expected_mask,
                  $sformatf("phase %0d Cout-tail mask mismatch", phase));
            check(result.last_elem ==
                  ((w == int'(command.desc.width)-1) &&
                   (h == int'(command.desc.hout)-1) &&
                   (group == TEST_CGROUPS-1)),
                  $sformatf("phase %0d last_elem position mismatch", phase));

            for (lane = 0; lane < 4; lane = lane + 1) begin
              c = group*4 + lane;
              if (c < TEST_C) begin
                check(result.dst_addr[lane] == expected_address,
                      $sformatf("phase %0d result was not WHC ordered", phase));
                check($signed(result.lane_data[lane]) ==
                      expected_raw(phase, w, h, c),
                      $sformatf("phase %0d golden mismatch w=%0d h=%0d c=%0d",
                                phase, w, h, c));
                if (phase == PH_POOL) begin
                  expected_parameter = command.desc.param_base;
                end else if (phase == PH_DW_H) begin
                  expected_parameter = int'(command.desc.param_base) +
                                       c*5 + ((5*h) /
                                       int'(command.desc.hout));
                end else begin
                  expected_parameter = int'(command.desc.param_base) + c;
                end
                check(result.param_index[lane] == expected_parameter,
                      $sformatf("phase %0d parameter index mismatch", phase));
                check(result.param_index[lane] < PARAM_RECORDS,
                      "parameter index exceeded Parameter SRAM");
              end
            end

            if ((phase == PH_DW_H) && (w == TEST_W-1) &&
                (h == TEST_H-1) && (group == TEST_CGROUPS-1)) begin
              check(result.param_index[1] == PARAM_RECORDS-1,
                    "SSN boundary case did not select the final parameter record");
            end

            hold_cycles = 1 + int'(stall_lfsr[9:8]);
            repeat (hold_cycles) begin
              @(posedge clk);
              #1;
              check(result_valid && (result === held_result),
                    $sformatf("phase %0d result changed under backpressure",
                              phase));
            end
            if (commit_mode != COMMIT_NONE) begin
              commit_pending_result(command.desc.dst_sel, commit_mode);
            end
            accept_result();
          end
        end
      end

      expect_response(command, expected_packets);
      case (phase)
        PH_POOL: begin
          check(read_act_dst_count == TEST_W*TEST_H*TEST_CGROUPS,
                "AVGPOOL_H did not read every H input group");
          check(weight_read_count == 0,
                "AVGPOOL_H unexpectedly read Weight SRAM");
        end
        PH_PW: begin
          check(read_p1_count == TEST_W*TEST_CGROUPS*TEST_CGROUPS,
                "PW input-group read count mismatch");
          check(weight_read_count > 0, "PW did not read Weight SRAM");
        end
        PH_RES: begin
          check((read_act_dst_count == FULL_PACKETS) &&
                (read_p0_count == FULL_PACKETS) &&
                (read_act_src_count == FULL_PACKETS),
                "RESADD did not capture src+aux+shortcut before commit");
          check(weight_read_count == 0,
                "RESADD unexpectedly read Weight SRAM");
        end
        PH_PROBE: begin
          check(read_act_src_count == FULL_PACKETS,
                "role-probe COPY read count mismatch");
          check(weight_read_count == 0,
                "role-probe COPY unexpectedly read Weight SRAM");
        end
        default: begin
          check(weight_read_count > 0,
                "spatial DW did not read its tap-major weight image");
        end
      endcase
      wait_storage_drain();
      active_phase = PH_NONE;
    end
  endtask

  // Protocol, address-space, backpressure and accounting monitors.
  always @(posedge clk or negedge rst_n) begin : p_monitors
    integer line_start;
    integer line_end;
    if (!rst_n) begin
      result_packets            <= 0;
      result_elements           <= 0;
      last_results              <= 0;
      error_count               <= 0;
      accepted_last_result      <= 1'b0;
      previous_spad_role        <= 1'b0;
      role_transition_count     <= 0;
      read_act_src_count        <= 0;
      read_act_dst_count        <= 0;
      read_p0_count             <= 0;
      read_p1_count             <= 0;
      weight_read_count         <= 0;
      spad_stalled_q            <= 1'b0;
      stalled_spad_buffer_q     <= BUF_ACT_SRC;
      stalled_spad_lane_valid_q <= '0;
      stalled_spad_addr_q       <= '0;
      weight_stalled_q          <= 1'b0;
      stalled_weight_row_q      <= '0;
    end else begin
      if (spad_role != previous_spad_role) begin
        role_transition_count <= role_transition_count + 1;
      end
      previous_spad_role <= spad_role;

      if (op_valid && op_ready) begin
        result_packets        <= 0;
        result_elements       <= 0;
        last_results          <= 0;
        accepted_last_result  <= 1'b0;
        read_act_src_count    <= 0;
        read_act_dst_count    <= 0;
        read_p0_count         <= 0;
        read_p1_count         <= 0;
        weight_read_count     <= 0;
      end

      if (result_valid && result_ready) begin
        result_packets  <= result_packets + 1;
        result_elements <= result_elements + popcount4(result.lane_valid);
        if (result.last_elem) begin
          last_results         <= last_results + 1;
          accepted_last_result <= 1'b1;
        end
      end
      if (rsp_valid && !accepted_last_result) begin
        $error("engine response preceded accepted last result");
        failures = failures + 1;
      end
      if ((result_valid || rsp_valid || err_valid) && !busy) begin
        $error("NFU busy dropped with an architectural item pending");
        failures = failures + 1;
      end
      if (err_valid && err_ready) begin
        error_count <= error_count + 1;
        $error("unexpected NFU error phase=%0d code=%02h detail=%02h addr=%016h",
               active_phase, err.code, err.detail, err.address);
        failures = failures + 1;
      end

      if (spad_stalled_q) begin
        if (!spad_rd_req_valid ||
            (spad_rd_buffer != stalled_spad_buffer_q) ||
            (spad_rd_lane_valid != stalled_spad_lane_valid_q) ||
            (spad_rd_addr != stalled_spad_addr_q)) begin
          $error("SPAD request changed while ready was low");
          failures = failures + 1;
        end
      end
      spad_stalled_q <= spad_rd_req_valid && !spad_rd_req_ready;
      if (spad_rd_req_valid && !spad_rd_req_ready) begin
        stalled_spad_buffer_q     <= spad_rd_buffer;
        stalled_spad_lane_valid_q <= spad_rd_lane_valid;
        stalled_spad_addr_q       <= spad_rd_addr;
      end

      if (weight_stalled_q) begin
        if (!weight_req_valid || (weight_req_row != stalled_weight_row_q)) begin
          $error("Weight request changed while ready was low");
          failures = failures + 1;
        end
      end
      weight_stalled_q <= weight_req_valid && !weight_req_ready;
      if (weight_req_valid && !weight_req_ready) begin
        stalled_weight_row_q <= weight_req_row;
      end

      if (spad_rd_req_valid && spad_rd_req_ready) begin
        case (spad_rd_buffer)
          BUF_ACT_SRC: read_act_src_count <= read_act_src_count + 1;
          BUF_ACT_DST: read_act_dst_count <= read_act_dst_count + 1;
          BUF_F1_P0:   read_p0_count      <= read_p0_count + 1;
          BUF_F1_P1:   read_p1_count      <= read_p1_count + 1;
          default: begin
          end
        endcase
        case (active_phase)
          PH_DW_H:  check(spad_rd_buffer == BUF_ACT_SRC,
                          "DW3x1 read the wrong logical buffer");
          PH_POOL:  check(spad_rd_buffer == BUF_ACT_DST,
                          "AVGPOOL_H read the wrong logical buffer");
          PH_DW_W:  check(spad_rd_buffer == BUF_F1_P0,
                          "DW1x3 read the wrong logical buffer");
          PH_PW:    check(spad_rd_buffer == BUF_F1_P1,
                          "PW read the wrong logical buffer");
          PH_RES:   check((spad_rd_buffer == BUF_ACT_DST) ||
                          (spad_rd_buffer == BUF_F1_P0) ||
                          (spad_rd_buffer == BUF_ACT_SRC),
                          "RESADD read an unexpected logical buffer");
          PH_PROBE: check(spad_rd_buffer == BUF_ACT_SRC,
                          "role-probe COPY read the wrong logical buffer");
          default:  check(1'b0,
                          "SPAD read occurred outside an active operation");
        endcase
      end

      if (weight_req_valid && weight_req_ready) begin
        weight_read_count <= weight_read_count + 1;
        line_start = int'(weight_req_row) << 4;
        line_end   = line_start + 16;
        case (active_phase)
          PH_DW_H: check((line_start < DW_H_WEIGHT_BASE + 3*TEST_C) &&
                         (line_end > DW_H_WEIGHT_BASE),
                         "DW3x1 weight request escaped tap-major image");
          PH_DW_W: check((line_start < DW_W_WEIGHT_BASE + 3*TEST_C) &&
                         (line_end > DW_W_WEIGHT_BASE),
                         "DW1x3 weight request escaped tap-major image");
          PH_PW:   check((line_start < PW_WEIGHT_BASE + TEST_C*TEST_C) &&
                         (line_end > PW_WEIGHT_BASE),
                         "PW weight request escaped W[oc][ic] image");
          default: check(1'b0,
                         "Weight request occurred in a weightless operation");
        endcase
      end
    end
  end

  initial begin : p_test
    op_cmd_t command;
    logic [3:0][23:0] preload_data;
    integer w;
    integer h;
    integer c;
    integer group;
    integer lane;
    integer tap;
    integer ic;
    integer oc;
    integer ih;
    integer iw;
    integer index;
    integer signed acc;

    clk                = 1'b0;
    rst_n              = 1'b0;
    flush              = 1'b0;
    failures           = 0;
    active_phase       = PH_NONE;
    stall_enable       = 1'b0;
    op_valid           = 1'b0;
    op_cmd             = '0;
    result_ready       = 1'b0;
    rsp_ready          = 1'b0;
    err_ready          = 1'b1;
    spad_wr_valid      = 1'b0;
    spad_wr_buffer     = BUF_ACT_SRC;
    spad_wr_lane_valid = '0;
    spad_wr_addr       = '0;
    spad_wr_data       = '0;

    for (index = 0; index < 512; index = index + 1) begin
      weight_mem[index] = '0;
    end

    // Input and independent golden model use architectural WHC ordering.
    for (w = 0; w < TEST_W; w = w + 1) begin
      for (h = 0; h < TEST_H; h = h + 1) begin
        for (c = 0; c < TEST_C; c = c + 1) begin
          input_golden[full_index(w, h, c)] =
              ((w*31 + h*11 + c*5 + 3) % 19) - 9;
        end
      end
    end

    // Both DW images are tap-major: base + tap*Cin + channel.
    for (tap = 0; tap < 3; tap = tap + 1) begin
      for (c = 0; c < TEST_C; c = c + 1) begin
        index = tap*TEST_C + c;
        dw_h_weight[index] = ((tap*13 + c*7 + 5) % 5) - 2;
        dw_w_weight[index] = ((tap*5 + c*3 + 2) % 7) - 3;
        set_weight_byte(DW_H_WEIGHT_BASE + index, dw_h_weight[index]);
        set_weight_byte(DW_W_WEIGHT_BASE + index, dw_w_weight[index]);
      end
    end

    for (w = 0; w < TEST_W; w = w + 1) begin
      for (h = 0; h < TEST_H; h = h + 1) begin
        for (c = 0; c < TEST_C; c = c + 1) begin
          acc = 0;
          for (tap = 0; tap < 3; tap = tap + 1) begin
            ih = h - 1 + tap;
            if ((ih >= 0) && (ih < TEST_H)) begin
              acc = acc + input_golden[full_index(w, ih, c)] *
                          dw_h_weight[tap*TEST_C+c];
            end
          end
          index = full_index(w, h, c);
          dw_h_raw[index]  = acc;
          dw_h_arch[index] = acc; // identity SSN record in shared post-op
        end
      end
    end

    for (w = 0; w < TEST_W; w = w + 1) begin
      for (c = 0; c < TEST_C; c = c + 1) begin
        acc = 0;
        for (h = 0; h < TEST_H; h = h + 1) begin
          acc = acc + dw_h_arch[full_index(w, h, c)];
        end
        pool_raw[f1_index(w, c)]  = acc;
        pool_arch[f1_index(w, c)] = avg5_q16(acc);
      end
    end

    // SAME DW1x3 with dilation=2 has effective width five and pad two.
    for (w = 0; w < TEST_W; w = w + 1) begin
      for (c = 0; c < TEST_C; c = c + 1) begin
        acc = 0;
        for (tap = 0; tap < 3; tap = tap + 1) begin
          iw = w - 2 + tap*2;
          if ((iw >= 0) && (iw < TEST_W)) begin
            acc = acc + pool_arch[f1_index(iw, c)] *
                        dw_w_weight[tap*TEST_C+c];
          end
        end
        dw_w_raw[f1_index(w, c)]  = acc;
        dw_w_arch[f1_index(w, c)] = acc;
      end
    end

    // PW is output-major: base + oc*Cin + ic.
    for (oc = 0; oc < TEST_C; oc = oc + 1) begin
      for (ic = 0; ic < TEST_C; ic = ic + 1) begin
        index = oc*TEST_C + ic;
        pw_weight[index] = ((oc*11 + ic*3 + 1) % 7) - 3;
        set_weight_byte(PW_WEIGHT_BASE + index, pw_weight[index]);
      end
    end
    for (w = 0; w < TEST_W; w = w + 1) begin
      for (oc = 0; oc < TEST_C; oc = oc + 1) begin
        acc = 0;
        for (ic = 0; ic < TEST_C; ic = ic + 1) begin
          acc = acc + dw_w_arch[f1_index(w, ic)] *
                      pw_weight[oc*TEST_C+ic];
        end
        pw_raw[f1_index(w, oc)]  = acc;
        pw_arch[f1_index(w, oc)] = acc;
      end
    end

    for (w = 0; w < TEST_W; w = w + 1) begin
      for (h = 0; h < TEST_H; h = h + 1) begin
        for (c = 0; c < TEST_C; c = c + 1) begin
          index = full_index(w, h, c);
          res_raw[index] = dw_h_arch[index] + pw_arch[f1_index(w, c)] +
                           input_golden[index];
          final_arch[index] = (res_raw[index] < 0) ? 0 : res_raw[index];
        end
      end
    end

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // Preload logical ACT_SRC/physical A at the block's common base.
    for (w = 0; w < TEST_W; w = w + 1) begin
      for (h = 0; h < TEST_H; h = h + 1) begin
        for (group = 0; group < TEST_CGROUPS; group = group + 1) begin
          preload_data = '0;
          for (lane = 0; lane < 4; lane = lane + 1) begin
            c = group*4 + lane;
            if (c < TEST_C) begin
              preload_data[lane] = input_golden[full_index(w, h, c)];
            end
          end
          write_spad_group(BUF_ACT_SRC,
                           group ? 4'b0011 : 4'b1111,
                           BLOCK_BASE + ((w*TEST_H+h)*TEST_CGROUPS)+group,
                           preload_data);
        end
      end
    end

    command = make_dw_h_cmd();
    check((command.desc.kernel_h == 3) && (command.desc.kernel_w == 1) &&
          (command.desc.pad_mode == PAD_SAME_ZERO) &&
          (command.desc.param_base + TEST_C*5 == PARAM_RECORDS),
          "DW3x1/SSN descriptor or parameter range is wrong");
    run_operation(command, PH_DW_H, COMMIT_ID);

    command = make_pool_cmd();
    check((command.desc.hin == TEST_H) && (command.desc.hout == 1) &&
          (command.expected_output_count == F1_ELEMS),
          "AVGPOOL_H descriptor geometry/count is wrong");
    run_operation(command, PH_POOL, COMMIT_AVG5);

    command = make_dw_w_cmd();
    check((command.desc.src_sel == BUF_F1_P0) &&
          (command.desc.dst_sel == BUF_F1_P1) &&
          (command.desc.kernel_h == 1) && (command.desc.kernel_w == 3) &&
          (command.desc.dilation_log2 == 1) &&
          (command.desc.pad_mode == PAD_SAME_ZERO),
          "DW1x3 dilation/P0-to-P1 descriptor is wrong");
    run_operation(command, PH_DW_W, COMMIT_ID);

    command = make_pw_cmd();
    check((command.desc.weight_base[3:0] == 0) &&
          (command.desc.src_sel == BUF_F1_P1) &&
          (command.desc.dst_sel == BUF_F1_P0),
          "PW alignment or P1-to-P0 descriptor is wrong");
    run_operation(command, PH_PW, COMMIT_ID);

    command = make_res_cmd();
    check(command.desc.has_shortcut && command.desc.fuse_relu &&
          command.desc.phase_barrier && command.desc.swap_on_done &&
          (command.desc.src_sel == BUF_ACT_DST) &&
          (command.desc.aux_sel == BUF_F1_P0) &&
          (command.desc.src_base == command.desc.dst_base),
          "RESADD/barrier descriptor is wrong");
    run_operation(command, PH_RES, COMMIT_RELU);

    // The role must remain unchanged for the five-operation block and change
    // only after the last response plus all storage responses have drained.
    check(role_transition_count == 0,
          "A/B role changed before the BCResBlock barrier completed");
    command = make_probe_cmd();
    run_operation(command, PH_PROBE, COMMIT_NONE);
    check(role_transition_count == 1,
          "barrier role swap did not occur exactly once");
    check(error_count == 0,
          "Normal BCResBlock sequence completed with an NFU error");

    stall_enable = 1'b0;
    repeat (5) @(posedge clk);
    if (failures == 0) begin
      $display("PASS: NFU Normal BCResBlock five-op core chain and quiescent role-swap emulation");
      $finish;
    end
    $fatal(1, "FAIL: %0d Normal BCResBlock checks failed", failures);
  end

  initial begin : p_global_deadlock_watchdog
    #5_000_000;
    $fatal(1, "FAIL: Normal BCResBlock global deadlock timeout");
  end

endmodule
