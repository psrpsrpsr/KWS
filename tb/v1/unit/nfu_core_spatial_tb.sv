`timescale 1ns/1ps

// Directed two-op spatial-NFU test.
//
// The first command is a small Header-like dense 5x5 CONV2D:
//   Cin=1, Cout=6, Hin=9, Hout=5, W=3, SAME, stride-H=2.
// Cout=6 deliberately exercises the four-lane output tail.  Accepted raw
// ACC40 results are committed by this testbench to logical ACT_DST exactly as
// shared_postop/spad_commit would do for an identity post-op.
//
// After the Header response and all memory traffic are quiescent, the second
// command changes src_role_is_b from zero to one.  It therefore reads the
// Header tensor back from physical B through logical ACT_SRC and runs a
// dilated DW 3x1 with SSN metadata.  param_base=2018 makes
//   param_base + channel*5 + floor(5*h/Hout)
// reach record 2047 exactly for channel 5 / h 4.
//
// This is intentionally a unit-level substitute for the much heavier fixed
// 4040-element top/DMA test.  It covers the same NFU/SPAD role boundary and
// the engine result/response contracts, but it does not claim to test the
// sequencer's barrier FSM or the external completion IRQ.
module nfu_core_spatial_tb;

  import kws_npu_pkg::*;

  localparam int HEADER_HIN   = 9;
  localparam int HEADER_HOUT  = 5;
  localparam int TEST_WIDTH   = 3;
  localparam int TEST_COUT    = 6;
  localparam int TEST_CGROUPS = 2;
  localparam int HEADER_TAPS  = 25;
  localparam int DW_TAPS      = 3;
  localparam int TEST_OUTPUTS = TEST_WIDTH * HEADER_HOUT * TEST_COUT;

  localparam int HEADER_SRC_BASE    = 0;
  localparam int HEADER_DST_BASE    = 200;
  localparam int DW_DST_BASE        = 400;
  localparam int HEADER_WEIGHT_BASE = 0;
  localparam int DW_WEIGHT_BASE     = 160;
  localparam int HEADER_PARAM_BASE  = 40;
  localparam int DW_PARAM_BASE      = 2018;

  localparam int PHASE_NONE   = 0;
  localparam int PHASE_HEADER = 1;
  localparam int PHASE_DW     = 2;
  localparam int RESULT_TIMEOUT = 200_000;

  logic clk;
  logic rst_n;
  logic flush;
  integer failures;
  integer error_count;
  integer active_phase;
  integer result_packets;
  integer result_elements;
  integer last_results;
  integer spad_read_count;
  integer weight_read_count;
  integer role_transition_count;
  logic   accepted_last_result;
  logic   previous_spad_role;

  integer signed header_input  [0:HEADER_HIN*TEST_WIDTH-1];
  integer signed header_weight [0:TEST_COUT*HEADER_TAPS-1];
  integer signed header_golden [0:TEST_OUTPUTS-1];
  integer signed dw_weight     [0:TEST_COUT*DW_TAPS-1];
  integer signed dw_golden     [0:TEST_OUTPUTS-1];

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
  logic             spad_req_allow;
  logic             stall_enable;
  logic [7:0]       stall_lfsr;

  logic             spad_wr_valid;
  logic             spad_wr_ready;
  npu_buffer_e      spad_wr_buffer;
  logic [3:0]       spad_wr_lane_valid;
  logic [3:0][12:0] spad_wr_addr;
  logic [3:0][23:0] spad_wr_data;
  logic             spad_wr_commit;
  logic             spad_wr_bounds_error;
  logic             spad_bounds_error;

  logic             weight_req_valid;
  logic             weight_req_ready;
  logic [8:0]       weight_req_row;
  logic             weight_rsp_valid;
  logic             weight_rsp_ready;
  logic [127:0]     weight_rsp_data;
  logic [127:0]     weight_mem [0:511];
  logic             weight_req_allow;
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
    .spad_rd_req_valid_o          (spad_rd_req_valid),
    .spad_rd_req_ready_i          (spad_rd_req_ready),
    .spad_rd_buffer_o             (spad_rd_buffer),
    .spad_rd_lane_valid_o         (spad_rd_lane_valid),
    .spad_rd_addr_o               (spad_rd_addr),
    .spad_rd_rsp_valid_i          (spad_rd_rsp_valid),
    .spad_rd_rsp_ready_o          (spad_rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i     (spad_rd_rsp_lane_valid),
    .spad_rd_rsp_data_i           (spad_rd_rsp_data),
    .spad_rd_rsp_bounds_error_i   (spad_rd_rsp_bounds_error),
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

  assign spad_req_allow        = !stall_enable || stall_lfsr[0] ||
                                 stall_lfsr[2];
  assign weight_req_allow      = !stall_enable || stall_lfsr[1] ||
                                 stall_lfsr[4];
  assign spad_mem_rd_req_valid = spad_rd_req_valid && spad_req_allow;
  assign spad_rd_req_ready     = spad_mem_rd_req_ready && spad_req_allow;

  assign weight_req_ready = rst_n && weight_req_allow &&
                            !weight_rsp_pending_q;
  assign weight_rsp_valid = weight_rsp_pending_q &&
                            (weight_rsp_delay_q == 0);
  assign weight_rsp_data  = weight_rsp_data_q;

  always #5 clk = ~clk;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      stall_lfsr <= 8'h5a;
    end else begin
      stall_lfsr <= {stall_lfsr[6:0],
                     stall_lfsr[7] ^ stall_lfsr[5] ^
                     stall_lfsr[4] ^ stall_lfsr[3]};
    end
  end

  // One-entry, held-response model for the four-bank/common-row Weight SRAM.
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
        weight_rsp_delay_q   <= stall_enable ? stall_lfsr[1:0] : 0;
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

  function automatic integer output_index(
    input integer w,
    input integer h,
    input integer c
  );
    return ((w * HEADER_HOUT + h) * TEST_COUT) + c;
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

  function automatic op_cmd_t make_header_cmd;
    op_cmd_t value;
    begin
      value = '0;
      value.job_id                = 16'h5101;
      value.op_tag                = 7'd1;
      value.desc_index            = 7'd1;
      value.src_role_is_b         = 1'b0;
      value.desc.opcode           = OP_CONV2D;
      value.desc.engine           = ENG_NFU;
      value.desc.phase_barrier    = 1'b1;
      value.desc.swap_on_done     = 1'b1;
      value.desc.kernel_h         = 3'd5;
      value.desc.kernel_w         = 3'd5;
      value.desc.dilation_log2    = 2'd0;
      value.desc.pad_mode         = PAD_SAME_ZERO;
      value.desc.stride_h_2       = 1'b1;
      value.desc.stride_w_2       = 1'b0;
      value.desc.cin              = 6'd1;
      value.desc.cout             = TEST_COUT;
      value.desc.hin              = HEADER_HIN;
      value.desc.hout             = HEADER_HOUT;
      value.desc.width            = TEST_WIDTH;
      value.desc.src_sel          = BUF_ACT_SRC;
      value.desc.dst_sel          = BUF_ACT_DST;
      value.desc.aux_sel          = BUF_ACT_SRC;
      value.desc.src_base         = HEADER_SRC_BASE;
      value.desc.dst_base         = HEADER_DST_BASE;
      value.desc.weight_base      = HEADER_WEIGHT_BASE;
      value.desc.param_base       = HEADER_PARAM_BASE;
      value.expected_output_count = TEST_OUTPUTS;
      return value;
    end
  endfunction

  function automatic op_cmd_t make_dw_cmd;
    op_cmd_t value;
    begin
      value = '0;
      value.job_id                = 16'h5101;
      value.op_tag                = 7'd2;
      value.desc_index            = 7'd2;
      value.src_role_is_b         = 1'b1;
      value.desc.opcode           = OP_DWCONV;
      value.desc.engine           = ENG_NFU;
      value.desc.last             = 1'b1;
      value.desc.phase_barrier    = 1'b1;
      value.desc.fuse_ssn         = 1'b1;
      value.desc.kernel_h         = 3'd3;
      value.desc.kernel_w         = 3'd1;
      value.desc.dilation_log2    = 2'd1; // dilation=2
      value.desc.pad_mode         = PAD_SAME_ZERO;
      value.desc.stride_h_2       = 1'b0;
      value.desc.stride_w_2       = 1'b0;
      value.desc.cin              = TEST_COUT;
      value.desc.cout             = TEST_COUT;
      value.desc.hin              = HEADER_HOUT;
      value.desc.hout             = HEADER_HOUT;
      value.desc.width            = TEST_WIDTH;
      value.desc.src_sel          = BUF_ACT_SRC;
      value.desc.dst_sel          = BUF_ACT_DST;
      value.desc.aux_sel          = BUF_ACT_SRC;
      value.desc.src_base         = HEADER_DST_BASE;
      value.desc.dst_base         = DW_DST_BASE;
      value.desc.weight_base      = DW_WEIGHT_BASE;
      value.desc.param_base       = DW_PARAM_BASE;
      value.expected_output_count = TEST_OUTPUTS;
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
    end
  endtask

  task automatic wait_result;
    integer timeout;
    begin
      timeout = 0;
      while (!result_valid && (timeout < RESULT_TIMEOUT) &&
             (error_count == 0)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(result_valid, "spatial NFU result timed out");
      check(error_count == 0, "spatial NFU raised an error before result");
      check(!rsp_valid, "engine response overlapped an unaccepted result");
    end
  endtask

  task automatic commit_pending_result;
    logic [3:0][23:0] commit_data;
    integer lane;
    begin
      commit_data = '0;
      for (lane = 0; lane < 4; lane = lane + 1) begin
        if (result.lane_valid[lane]) begin
          check(($signed(result.lane_data[lane]) <= 40'sd8_388_607) &&
                ($signed(result.lane_data[lane]) >= -40'sd8_388_608),
                "Header raw result did not fit the identity A24 commit");
          commit_data[lane] = result.lane_data[lane][23:0];
        end
      end
      write_spad_group(BUF_ACT_DST, result.lane_valid,
                       result.dst_addr[0], commit_data);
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

  task automatic expect_response(
    input logic [6:0] expected_tag,
    input integer expected_count
  );
    engine_rsp_t snapshot;
    integer timeout;
    begin
      timeout = 0;
      while (!rsp_valid && (timeout < RESULT_TIMEOUT) &&
             (error_count == 0)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(rsp_valid, "spatial NFU response timed out");
      snapshot = rsp;
      check((rsp.status == NPU_ERR_NONE) &&
            (rsp.op_tag == expected_tag) &&
            (rsp.desc_index == expected_tag) &&
            (rsp.produced_count == expected_count),
            "spatial NFU response/tag/produced_count mismatch");
      check(result_elements == expected_count,
            "result handshakes did not produce the expected element count");
      check(last_results == 1,
            "last_elem was not unique for the spatial operation");
      repeat (2) begin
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

  // Protocol, bounds and stable-under-stall monitors.
  always @(posedge clk or negedge rst_n) begin : p_monitors
    integer lane;
    integer line_start;
    integer line_end;
    if (!rst_n) begin
      result_packets            <= 0;
      result_elements           <= 0;
      last_results              <= 0;
      spad_read_count           <= 0;
      weight_read_count         <= 0;
      error_count               <= 0;
      accepted_last_result      <= 1'b0;
      previous_spad_role        <= 1'b0;
      role_transition_count     <= 0;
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
        result_packets       <= 0;
        result_elements      <= 0;
        last_results         <= 0;
        accepted_last_result <= 1'b0;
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
        $error("engine response preceded the accepted last result");
        failures = failures + 1;
      end
      if ((result_valid || rsp_valid || err_valid) && !busy) begin
        $error("NFU busy dropped while an architectural item was pending");
        failures = failures + 1;
      end
      if (err_valid && err_ready) begin
        error_count <= error_count + 1;
        $error("unexpected NFU error code=%02h detail=%02h addr=%016h",
               err.code, err.detail, err.address);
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
        spad_read_count <= spad_read_count + 1;
        check(spad_rd_buffer == BUF_ACT_SRC,
              "spatial engine read a non-source logical buffer");
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if (spad_rd_lane_valid[lane]) begin
            if (active_phase == PHASE_HEADER) begin
              check(lane == 0,
                    "Cin=1 Header read a nonzero activation bank");
              check((spad_rd_addr[lane] >= HEADER_SRC_BASE) &&
                    (spad_rd_addr[lane] <
                     HEADER_SRC_BASE + HEADER_HIN*TEST_WIDTH),
                    "Header issued an SPAD read for a padding/out-of-range tap");
            end else if (active_phase == PHASE_DW) begin
              check((spad_rd_addr[lane] >= HEADER_DST_BASE) &&
                    (spad_rd_addr[lane] <
                     HEADER_DST_BASE +
                     TEST_WIDTH*HEADER_HOUT*TEST_CGROUPS),
                    "DW issued an SPAD read for a padding/out-of-range tap");
            end else begin
              check(1'b0, "SPAD read occurred outside an active command");
            end
          end
        end
      end

      if (weight_req_valid && weight_req_ready) begin
        weight_read_count <= weight_read_count + 1;
        line_start = int'(weight_req_row) << 4;
        line_end   = line_start + 16;
        if (active_phase == PHASE_HEADER) begin
          check((line_start < HEADER_WEIGHT_BASE +
                              TEST_COUT*HEADER_TAPS) &&
                (line_end > HEADER_WEIGHT_BASE),
                "Header requested a Weight line outside its W[oc][tap] image");
        end else if (active_phase == PHASE_DW) begin
          check((line_start < DW_WEIGHT_BASE + TEST_COUT*DW_TAPS) &&
                (line_end > DW_WEIGHT_BASE),
                "DW requested a Weight line outside its W[tap][channel] image");
        end else begin
          check(1'b0, "Weight read occurred outside an active command");
        end
      end
    end
  end

  initial begin : p_test
    op_cmd_t command;
    eng_result_t held_result;
    logic [3:0][23:0] preload_data;
    integer w;
    integer h;
    integer c;
    integer kh;
    integer kw;
    integer tap;
    integer group;
    integer lane;
    integer ih;
    integer iw;
    integer index;
    integer expected_index;
    integer expected_param;
    integer signed acc;
    integer initial_weight_reads;

    clk              = 1'b0;
    rst_n            = 1'b0;
    flush            = 1'b0;
    failures         = 0;
    active_phase     = PHASE_NONE;
    stall_enable     = 1'b0;
    op_valid         = 1'b0;
    op_cmd           = '0;
    result_ready     = 1'b0;
    rsp_ready        = 1'b0;
    err_ready        = 1'b1;
    spad_wr_valid    = 1'b0;
    spad_wr_buffer   = BUF_ACT_SRC;
    spad_wr_lane_valid = '0;
    spad_wr_addr     = '0;
    spad_wr_data     = '0;

    for (index = 0; index < 512; index = index + 1) begin
      weight_mem[index] = '0;
    end

    // Generate the independent Header input/weights and golden tensor.
    for (w = 0; w < TEST_WIDTH; w = w + 1) begin
      for (h = 0; h < HEADER_HIN; h = h + 1) begin
        index = w*HEADER_HIN+h;
        header_input[index] = ((w*17 + h*5) % 31) - 15;
      end
    end
    for (c = 0; c < TEST_COUT; c = c + 1) begin
      for (tap = 0; tap < HEADER_TAPS; tap = tap + 1) begin
        index = c*HEADER_TAPS+tap;
        header_weight[index] = ((c*11 + tap*7 + 3) % 7) - 3;
        // Dense layout: base + oc*(Kh*Kw*Cin) + tap*Cin + ic.
        set_weight_byte(HEADER_WEIGHT_BASE + index,
                        header_weight[index]);
      end
    end

    for (w = 0; w < TEST_WIDTH; w = w + 1) begin
      for (h = 0; h < HEADER_HOUT; h = h + 1) begin
        for (c = 0; c < TEST_COUT; c = c + 1) begin
          acc = 0;
          for (kh = 0; kh < 5; kh = kh + 1) begin
            for (kw = 0; kw < 5; kw = kw + 1) begin
              ih = h*2 - 2 + kh;
              iw = w - 2 + kw;
              if ((ih >= 0) && (ih < HEADER_HIN) &&
                  (iw >= 0) && (iw < TEST_WIDTH)) begin
                tap = kh*5+kw;
                acc = acc +
                      header_input[iw*HEADER_HIN+ih] *
                      header_weight[c*HEADER_TAPS+tap];
              end
            end
          end
          header_golden[output_index(w, h, c)] = acc;
        end
      end
    end

    // DW layout is tap-major: base + tap*Cin + channel.
    for (tap = 0; tap < DW_TAPS; tap = tap + 1) begin
      for (c = 0; c < TEST_COUT; c = c + 1) begin
        index = tap*TEST_COUT+c;
        dw_weight[index] = ((tap*5 + c*3 + 1) % 5) - 2;
        set_weight_byte(DW_WEIGHT_BASE + index, dw_weight[index]);
      end
    end
    for (w = 0; w < TEST_WIDTH; w = w + 1) begin
      for (h = 0; h < HEADER_HOUT; h = h + 1) begin
        for (c = 0; c < TEST_COUT; c = c + 1) begin
          acc = 0;
          for (kh = 0; kh < 3; kh = kh + 1) begin
            ih = h - 2 + kh*2;
            if ((ih >= 0) && (ih < HEADER_HOUT)) begin
              acc = acc +
                    header_golden[output_index(w, ih, c)] *
                    dw_weight[kh*TEST_COUT+c];
            end
          end
          dw_golden[output_index(w, h, c)] = acc;
        end
      end
    end

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // Preload logical ACT_SRC/physical A using WHC, C4=1 mapping.
    for (w = 0; w < TEST_WIDTH; w = w + 1) begin
      for (h = 0; h < HEADER_HIN; h = h + 1) begin
        preload_data = '0;
        preload_data[0] = header_input[w*HEADER_HIN+h];
        write_spad_group(BUF_ACT_SRC, 4'b0001,
                         HEADER_SRC_BASE + w*HEADER_HIN+h,
                         preload_data);
      end
    end

    command = make_header_cmd();
    check((command.desc.width == 3) && (command.desc.hin == 9) &&
          (command.desc.hout == 5) && command.desc.stride_h_2 &&
          !command.desc.stride_w_2 &&
          (command.desc.pad_mode == PAD_SAME_ZERO) &&
          (command.expected_output_count == TEST_OUTPUTS),
          "Header descriptor geometry/count was not the intended profile");
    active_phase        = PHASE_HEADER;
    stall_enable        = 1'b1;
    initial_weight_reads = weight_read_count;
    send_command(command);

    for (w = 0; w < TEST_WIDTH; w = w + 1) begin
      for (h = 0; h < HEADER_HOUT; h = h + 1) begin
        for (group = 0; group < TEST_CGROUPS; group = group + 1) begin
          wait_result();
          held_result = result;
          check((result.job_id == command.job_id) &&
                (result.op_tag == command.op_tag) &&
                (result.desc_index == command.desc_index),
                "Header result tag mismatch");
          check(result.lane_valid == (group ? 4'b0011 : 4'b1111),
                "Header Cout-tail lane mask mismatch");
          check(result.dst_addr[0] ==
                HEADER_DST_BASE + ((w*HEADER_HOUT+h)*TEST_CGROUPS)+group,
                "Header result was not emitted in WHC row order");
          check(result.last_elem ==
                ((w == TEST_WIDTH-1) && (h == HEADER_HOUT-1) &&
                 (group == TEST_CGROUPS-1)),
                "Header last_elem position mismatch");
          for (lane = 0; lane < 4; lane = lane + 1) begin
            c = group*4+lane;
            if (c < TEST_COUT) begin
              expected_index = output_index(w, h, c);
              check($signed(result.lane_data[lane]) ==
                    header_golden[expected_index],
                    "Header 5x5 SAME golden mismatch");
              check(result.param_index[lane] == HEADER_PARAM_BASE+c,
                    "Header parameter index mismatch");
            end
          end
          repeat (2) begin
            @(posedge clk);
            #1;
            check(result_valid && (result === held_result),
                  "Header result changed while post-op was blocked");
          end
          commit_pending_result();
          accept_result();
        end
      end
    end
    expect_response(command.op_tag, TEST_OUTPUTS);
    check(weight_read_count > initial_weight_reads,
          "Header did not read its weight image");

    // Unit-level barrier: do not change the logical A/B role until the engine,
    // SPAD response slot and weight response slot have all drained.
    active_phase = PHASE_NONE;
    repeat (2) @(posedge clk);
    check(!busy && !spad_rd_rsp_valid && !weight_rsp_pending_q,
          "Header phase was not quiescent at the role-swap boundary");

    command = make_dw_cmd();
    check((command.desc.width == 3) && (command.desc.hin == 5) &&
          (command.desc.hout == 5) &&
          (command.desc.dilation_log2 == 1) &&
          (command.desc.pad_mode == PAD_SAME_ZERO) &&
          !command.desc.stride_h_2 && !command.desc.stride_w_2 &&
          (command.desc.param_base + TEST_COUT*5 == PARAM_RECORDS) &&
          (command.expected_output_count == TEST_OUTPUTS),
          "DW descriptor geometry/SSN range/count was not the intended profile");
    active_phase         = PHASE_DW;
    initial_weight_reads = weight_read_count;
    send_command(command);
    check(spad_role, "DW command did not select physical B as ACT_SRC");

    for (w = 0; w < TEST_WIDTH; w = w + 1) begin
      for (h = 0; h < HEADER_HOUT; h = h + 1) begin
        for (group = 0; group < TEST_CGROUPS; group = group + 1) begin
          wait_result();
          held_result = result;
          check((result.job_id == command.job_id) &&
                (result.op_tag == command.op_tag) &&
                (result.desc_index == command.desc_index),
                "DW result tag mismatch");
          check(result.lane_valid == (group ? 4'b0011 : 4'b1111),
                "DW Cout-tail lane mask mismatch");
          check(result.dst_addr[0] ==
                DW_DST_BASE + ((w*HEADER_HOUT+h)*TEST_CGROUPS)+group,
                "DW result was not emitted in WHC row order");
          check(result.last_elem ==
                ((w == TEST_WIDTH-1) && (h == HEADER_HOUT-1) &&
                 (group == TEST_CGROUPS-1)),
                "DW last_elem position mismatch");
          for (lane = 0; lane < 4; lane = lane + 1) begin
            c = group*4+lane;
            if (c < TEST_COUT) begin
              expected_index = output_index(w, h, c);
              expected_param = DW_PARAM_BASE + c*5 + ((5*h)/HEADER_HOUT);
              check($signed(result.lane_data[lane]) ==
                    dw_golden[expected_index],
                    "dilated DW 3x1 golden mismatch");
              check(result.param_index[lane] == expected_param,
                    "DW SSN five-subband parameter index mismatch");
              check(result.param_index[lane] < PARAM_RECORDS,
                    "DW SSN parameter index exceeded Parameter SRAM");
            end
          end
          if ((h == HEADER_HOUT-1) && (group == 1)) begin
            check(result.param_index[1] == PARAM_RECORDS-1,
                  "DW SSN boundary case did not reach the final parameter record");
          end
          repeat (2) begin
            @(posedge clk);
            #1;
            check(result_valid && (result === held_result),
                  "DW result changed while downstream was blocked");
          end
          accept_result();
        end
      end
    end
    expect_response(command.op_tag, TEST_OUTPUTS);
    check(weight_read_count > initial_weight_reads,
          "DW did not read its tap-major weight image");
    check(role_transition_count == 1,
          "Header-to-DW boundary changed the A/B role more than once");
    check(error_count == 0,
          "spatial two-op program completed with an NFU error");
    check(spad_read_count > 0 && weight_read_count > 0,
          "spatial test did not exercise both activation and weight ports");

    active_phase = PHASE_NONE;
    stall_enable = 1'b0;
    repeat (5) @(posedge clk);
    if (failures == 0) begin
      $display("PASS: NFU Header5x5 -> role swap -> DW3x1+SSN spatial chain");
      $finish;
    end
    $fatal(1, "FAIL: %0d spatial NFU checks failed", failures);
  end

endmodule
