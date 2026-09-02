`timescale 1ns/1ps

// Exact, deliberately conservative spatial-convolution back end for the NFU.
//
// Architectural order is WHC (channel changes fastest).  nfu_agu owns that
// output-group order while nfu_tap_window translates one output coordinate,
// spatial tap and input-channel group into legal SPAD addresses.  Arithmetic
// is output-stationary in four signed ACC40 registers:
//
//   DWCONV : four independent channels, tap-major W[tap][c]
//   CONV2D : four output channels, W[oc][tap*Cin+ic]
//
// This first implementation consumes at most one scalar K contribution per
// MAC cycle.  It is intended as the bit-exact/reference RTL on top of which a
// wider tap RF or multi-MAC datapath can later be substituted without changing
// the command/result contract.
module nfu_spatial_engine (
  input  logic                          clk_i,
  input  logic                          rst_ni,
  input  logic                          flush_i,

  output logic                          busy_o,

  input  logic                          op_cmd_valid_i,
  output logic                          op_cmd_ready_o,
  input  kws_npu_pkg::op_cmd_t          op_cmd_i,

  output logic                          eng_result_valid_o,
  input  logic                          eng_result_ready_i,
  output kws_npu_pkg::eng_result_t      eng_result_o,

  output logic                          engine_rsp_valid_o,
  input  logic                          engine_rsp_ready_i,
  output kws_npu_pkg::engine_rsp_t      engine_rsp_o,

  output logic                          err_valid_o,
  input  logic                          err_ready_i,
  output kws_npu_pkg::npu_error_event_t err_o,

  output logic                          spad_src_role_is_b_o,
  output logic                          spad_rd_req_valid_o,
  input  logic                          spad_rd_req_ready_i,
  output kws_npu_pkg::npu_buffer_e      spad_rd_buffer_o,
  output logic [3:0]                    spad_rd_lane_valid_o,
  output logic [3:0][12:0]              spad_rd_addr_o,
  input  logic                          spad_rd_rsp_valid_i,
  output logic                          spad_rd_rsp_ready_o,
  input  logic [3:0]                    spad_rd_rsp_lane_valid_i,
  input  logic [3:0][23:0]              spad_rd_rsp_data_i,
  input  logic                          spad_rd_rsp_bounds_error_i,

  output logic                          weight_req_valid_o,
  input  logic                          weight_req_ready_i,
  output logic [8:0]                    weight_req_row_o,
  input  logic                          weight_rsp_valid_i,
  output logic                          weight_rsp_ready_o,
  input  logic [127:0]                  weight_rsp_data_i
);

  import kws_npu_pkg::*;

  localparam logic signed [40:0] ACC40_MAX_EXT = 41'sd549_755_813_887;
  localparam logic signed [40:0] ACC40_MIN_EXT = -41'sd549_755_813_888;

  localparam logic [7:0] DETAIL_BAD_COMMAND   = 8'h30;
  localparam logic [7:0] DETAIL_CHILD_TAG     = 8'h31;
  localparam logic [7:0] DETAIL_SPAD_RESPONSE = 8'h32;
  localparam logic [7:0] DETAIL_WEIGHT_BOUNDS = 8'h33;
  localparam logic [7:0] DETAIL_ACC_OVERFLOW  = 8'h34;
  localparam logic [7:0] DETAIL_RESULT_COUNT  = 8'h35;

  typedef enum logic [3:0] {
    ST_IDLE,
    ST_AGU_LAUNCH,
    ST_AGU_META,
    ST_TAP_REQ,
    ST_TAP_RSP,
    ST_SPAD_REQ,
    ST_SPAD_RSP,
    ST_WEIGHT_SELECT,
    ST_WEIGHT_REQ,
    ST_WEIGHT_RSP,
    ST_MAC,
    ST_RESULT,
    ST_ENGINE_RSP,
    ST_ERROR
  } state_e;

  state_e  state_q;
  op_cmd_t cmd_q;

  logic       dense_q;
  logic [4:0] tap_count_q;
  logic [9:0] k_total_q;
  logic [3:0] cin_groups_q;

  logic [31:0] produced_count_q;
  engine_rsp_t engine_rsp_q;
  eng_result_t result_q;
  npu_error_event_t err_q;

  // Frozen output-group metadata from nfu_agu.
  logic [6:0]       meta_w_q;
  logic [5:0]       meta_h_q;
  logic [5:0]       meta_c_base_q;
  logic [3:0]       meta_lane_valid_q;
  logic [3:0][12:0] meta_dst_addr_q;
  logic             meta_last_q;

  // Inner K/tap traversal.
  logic [4:0] tap_index_q;
  logic [3:0] input_group_q;
  logic [1:0] input_lane_q;
  logic [1:0] weight_lane_q;

  // Frozen nfu_tap_window response.
  logic [3:0]       tap_lane_valid_q;
  logic [3:0]       tap_padding_zero_q;
  logic [3:0]       tap_spad_mask_q;
  logic [3:0][12:0] tap_src_addr_q;
  logic [3:0][12:0] tap_weight_index_q;

  logic [3:0][23:0] tap_input_q;
  logic [3:0][7:0]  weight_data_q;
  logic [3:0][39:0] acc_q;

  // A one-line cache is enough to remove most repeated requests for adjacent
  // INT8 weights while retaining a simple, fully backpressured SRAM protocol.
  logic         weight_cache_valid_q;
  logic [8:0]   weight_cache_row_q;
  logic [127:0] weight_cache_data_q;

  // Command validation is intentionally repeated here even though the normal
  // descriptor path validates first.  The standalone engine is therefore safe
  // to unit-test or reuse without relying on an upstream side effect barrier.
  logic command_supported_c;
  logic command_shape_ok_c;
  logic command_dense_c;
  logic command_source_is_f1_c;
  logic command_destination_is_f1_c;
  logic command_source_ok_c;
  logic [4:0] command_tap_count_c;
  logic [9:0] command_k_total_c;
  logic [3:0] command_cin_groups_c;
  logic [16:0] command_expected_count_c;
  integer command_dilation;
  integer command_effective_h;
  integer command_effective_w;
  integer command_pad_h;
  integer command_pad_w;
  integer command_calc_hout;
  integer command_calc_wout;
  integer command_count_wide;
  integer command_weight_end;
  integer command_param_end;
  integer command_src_end;
  integer command_dst_end;

  // AGU interface.
  logic             agu_cmd_valid;
  logic             agu_cmd_ready;
  logic             agu_meta_valid;
  logic             agu_meta_ready;
  logic [15:0]      agu_meta_job_id;
  logic [6:0]       agu_meta_op_tag;
  logic [6:0]       agu_meta_desc_index;
  logic [6:0]       agu_meta_w;
  logic [5:0]       agu_meta_h;
  logic [5:0]       agu_meta_c_base;
  logic [3:0]       agu_lane_valid;
  logic             agu_group_last;
  logic [3:0][12:0] agu_dst_addr;
  logic             agu_err_valid;
  logic             agu_err_ready;
  npu_error_event_t agu_err;

  // Tap/window interface.
  logic             tap_req_valid;
  logic             tap_req_ready;
  logic [3:0]       tap_req_channel_group;
  logic             tap_rsp_valid;
  logic             tap_rsp_ready;
  logic [15:0]      tap_rsp_job_id;
  logic [6:0]       tap_rsp_op_tag;
  logic [6:0]       tap_rsp_desc_index;
  npu_buffer_e      tap_src_buffer;
  logic [3:0]       tap_rsp_lane_valid;
  logic [3:0]       tap_rsp_padding_zero;
  logic [3:0]       tap_rsp_spad_mask;
  logic [3:0][12:0] tap_rsp_src_addr;
  logic [3:0][12:0] tap_rsp_weight_index;
  logic             tap_err_valid;
  logic             tap_err_ready;
  npu_error_event_t tap_err;

  logic child_flush_c;

  // Current weight byte selection.
  integer weight_byte_addr_c;
  logic   weight_output_lane_valid_c;
  logic   weight_zero_contribution_c;
  logic   weight_cache_hit_c;

  // MAC candidates and traversal predicates.
  logic [5:0] dense_input_index_c;
  logic [3:0][23:0] mac_input_c;
  logic signed [31:0] mac_product_c [0:3];
  logic signed [40:0] mac_candidate_c [0:3];
  logic mac_overflow_c;
  logic [1:0] mac_overflow_lane_c;
  logic mac_final_c;
  logic [31:0] produced_next_c;

  // Result packet parameter addressing.
  logic [7:0] ssn_h_times5_c;
  logic [7:0] ssn_hout_times2_c;
  logic [7:0] ssn_hout_times3_c;
  logic [7:0] ssn_hout_times4_c;
  logic [2:0] ssn_group_c;

  integer comb_lane;
  integer seq_lane;

  assign child_flush_c = flush_i || (state_q == ST_ERROR);

  nfu_agu u_agu (
    .clk_i                    (clk_i),
    .rst_ni                   (rst_ni),
    .flush_i                  (child_flush_c),
    .cmd_valid_i              (agu_cmd_valid),
    .cmd_ready_o              (agu_cmd_ready),
    .cmd_i                    (cmd_q),
    .meta_valid_o             (agu_meta_valid),
    .meta_ready_i             (agu_meta_ready),
    .meta_job_id_o            (agu_meta_job_id),
    .meta_op_tag_o            (agu_meta_op_tag),
    .meta_desc_index_o        (agu_meta_desc_index),
    .meta_w_o                 (agu_meta_w),
    .meta_h_o                 (agu_meta_h),
    .meta_c_base_o            (agu_meta_c_base),
    .lane_valid_o             (agu_lane_valid),
    .group_start_o            (),
    .group_last_o             (agu_group_last),
    .src_buffer_o             (),
    .src_bank_o               (),
    .src_addr_o               (),
    .src_in_bounds_o          (),
    .dst_buffer_o             (),
    .dst_bank_o               (),
    .dst_addr_o               (agu_dst_addr),
    .aux_buffer_o             (),
    .aux_bank_o               (),
    .aux_addr_o               (),
    .tap_origin_h_o           (),
    .tap_origin_w_o           (),
    .tap_kernel_h_o           (),
    .tap_kernel_w_o           (),
    .tap_dilation_log2_o      (),
    .err_valid_o              (agu_err_valid),
    .err_ready_i              (agu_err_ready),
    .err_o                    (agu_err)
  );

  nfu_tap_window u_tap_window (
    .clk_i                    (clk_i),
    .rst_ni                   (rst_ni),
    .flush_i                  (child_flush_c),
    .req_valid_i              (tap_req_valid),
    .req_ready_o              (tap_req_ready),
    .cmd_i                    (cmd_q),
    .output_w_i               (meta_w_q),
    .output_h_i               (meta_h_q),
    .channel_group_i          (tap_req_channel_group),
    .tap_index_i              (tap_index_q),
    .rsp_valid_o              (tap_rsp_valid),
    .rsp_ready_i              (tap_rsp_ready),
    .rsp_job_id_o             (tap_rsp_job_id),
    .rsp_op_tag_o             (tap_rsp_op_tag),
    .rsp_desc_index_o         (tap_rsp_desc_index),
    .src_buffer_o             (tap_src_buffer),
    .lane_valid_o             (tap_rsp_lane_valid),
    .padding_zero_o           (tap_rsp_padding_zero),
    .spad_read_mask_o         (tap_rsp_spad_mask),
    .src_bank_o               (),
    .src_addr_o               (tap_rsp_src_addr),
    .weight_byte_index_o      (tap_rsp_weight_index),
    .tap_h_o                  (),
    .tap_w_o                  (),
    .input_h_o                (),
    .input_w_o                (),
    .tap_last_o               (),
    .err_valid_o              (tap_err_valid),
    .err_ready_i              (tap_err_ready),
    .err_o                    (tap_err)
  );

  always_comb begin
    command_dense_c = (op_cmd_i.desc.opcode == OP_CONV2D);
    command_source_is_f1_c =
        (op_cmd_i.desc.src_sel == BUF_F1_P0) ||
        (op_cmd_i.desc.src_sel == BUF_F1_P1);
    command_destination_is_f1_c =
        (op_cmd_i.desc.dst_sel == BUF_F1_P0) ||
        (op_cmd_i.desc.dst_sel == BUF_F1_P1);
    command_source_ok_c =
        (op_cmd_i.desc.src_sel == BUF_ACT_SRC) ||
        (op_cmd_i.desc.src_sel == BUF_ACT_DST) ||
        (command_source_is_f1_c &&
         (op_cmd_i.desc.hin == 1) && (op_cmd_i.desc.hout == 1));
    command_supported_c = (op_cmd_i.desc.engine == ENG_NFU) &&
        ((op_cmd_i.desc.opcode == OP_DWCONV) ||
         (command_dense_c &&
          ((op_cmd_i.desc.kernel_h != 3'd1) ||
           (op_cmd_i.desc.kernel_w != 3'd1))));

    command_tap_count_c = '0;
    unique case ({op_cmd_i.desc.kernel_h, op_cmd_i.desc.kernel_w})
      6'b001_001: command_tap_count_c = 5'd1;
      6'b011_001,
      6'b001_011: command_tap_count_c = 5'd3;
      6'b101_001,
      6'b001_101: command_tap_count_c = 5'd5;
      6'b011_011: command_tap_count_c = 5'd9;
      6'b011_101,
      6'b101_011: command_tap_count_c = 5'd15;
      6'b101_101: command_tap_count_c = 5'd25;
      default:    command_tap_count_c = '0;
    endcase

    command_cin_groups_c = (op_cmd_i.desc.cin + 3) >> 2;
    command_k_total_c = command_tap_count_c * op_cmd_i.desc.cin;
    command_dilation = 1 << op_cmd_i.desc.dilation_log2;
    command_effective_h = ((int'(op_cmd_i.desc.kernel_h) - 1) *
                           command_dilation) + 1;
    command_effective_w = ((int'(op_cmd_i.desc.kernel_w) - 1) *
                           command_dilation) + 1;
    command_pad_h = (op_cmd_i.desc.pad_mode == PAD_SAME_ZERO) ?
                    ((command_effective_h - 1) >> 1) : 0;
    command_pad_w = ((op_cmd_i.desc.pad_mode == PAD_SAME_ZERO) ||
                     (op_cmd_i.desc.pad_mode == PAD_VALID_H_SAME_W)) ?
                    ((command_effective_w - 1) >> 1) : 0;
    command_calc_hout = (int'(op_cmd_i.desc.hin) +
                         (command_pad_h << 1) - command_effective_h);
    command_calc_hout = (command_calc_hout >= 0) ?
        ((command_calc_hout >> op_cmd_i.desc.stride_h_2) + 1) : 0;
    command_calc_wout = (int'(op_cmd_i.desc.width) +
                         (command_pad_w << 1) - command_effective_w);
    command_calc_wout = (command_calc_wout >= 0) ?
        ((command_calc_wout >> op_cmd_i.desc.stride_w_2) + 1) : 0;

    command_count_wide = int'(op_cmd_i.desc.width) *
                         int'(op_cmd_i.desc.hout) *
                         int'(op_cmd_i.desc.cout);
    command_expected_count_c = command_count_wide[16:0];
    command_weight_end = int'(op_cmd_i.desc.weight_base) +
        (command_dense_c ?
         (int'(op_cmd_i.desc.cout) * int'(command_k_total_c)) :
         int'(command_k_total_c));
    command_param_end = int'(op_cmd_i.desc.param_base) +
        (op_cmd_i.desc.fuse_ssn ?
         (5 * int'(op_cmd_i.desc.cout)) : int'(op_cmd_i.desc.cout));
    command_src_end = int'(op_cmd_i.desc.src_base) +
        (int'(op_cmd_i.desc.width) * int'(op_cmd_i.desc.hin) *
         int'(command_cin_groups_c));
    command_dst_end = int'(op_cmd_i.desc.dst_base) +
        (int'(op_cmd_i.desc.width) * int'(op_cmd_i.desc.hout) *
         ((int'(op_cmd_i.desc.cout) + 3) >> 2));

    command_shape_ok_c = command_supported_c &&
        (command_tap_count_c != 0) &&
        (op_cmd_i.desc.pad_mode inside {
            PAD_VALID, PAD_SAME_ZERO, PAD_VALID_H_SAME_W}) &&
        ((op_cmd_i.desc.pad_mode != PAD_VALID_H_SAME_W) ||
         ((op_cmd_i.desc.engine == ENG_NFU) &&
          ((op_cmd_i.desc.opcode == OP_CONV2D) ||
           (op_cmd_i.desc.opcode == OP_DWCONV)))) &&
        // The frozen v1 ABI has one W field and the model keeps stride-W=1.
        !op_cmd_i.desc.stride_w_2 &&
        (op_cmd_i.desc.cin != 0) && (op_cmd_i.desc.cin <= 32) &&
        (op_cmd_i.desc.cout != 0) && (op_cmd_i.desc.cout <= 32) &&
        (op_cmd_i.desc.hin != 0) && (op_cmd_i.desc.hin <= 40) &&
        (op_cmd_i.desc.hout != 0) && (op_cmd_i.desc.hout <= 40) &&
        (op_cmd_i.desc.width != 0) && (op_cmd_i.desc.width <= 101) &&
        (command_calc_hout == int'(op_cmd_i.desc.hout)) &&
        (command_calc_wout == int'(op_cmd_i.desc.width)) &&
        command_source_ok_c &&
        (!command_destination_is_f1_c || (op_cmd_i.desc.hout == 1)) &&
        (command_dense_c || (op_cmd_i.desc.cin == op_cmd_i.desc.cout)) &&
        !op_cmd_i.desc.has_shortcut &&
        (op_cmd_i.desc.aux_sel == BUF_ACT_SRC) &&
        (command_count_wide > 0) && (command_count_wide <= 17'h1ffff) &&
        (op_cmd_i.expected_output_count == command_expected_count_c) &&
        (command_dense_c ? (op_cmd_i.desc.weight_base[3:0] == 0) :
                           (op_cmd_i.desc.weight_base[1:0] == 0)) &&
        (command_weight_end <= 8192) &&
        (command_param_end <= PARAM_RECORDS) &&
        (command_src_end <= int'(buffer_depth(op_cmd_i.desc.src_sel))) &&
        (command_dst_end <= int'(buffer_depth(op_cmd_i.desc.dst_sel)));
  end

  assign dense_input_index_c = {input_group_q, 2'b00} + input_lane_q;

  always_comb begin
    weight_output_lane_valid_c = dense_q ?
        meta_lane_valid_q[weight_lane_q] :
        tap_lane_valid_q[weight_lane_q];
    weight_zero_contribution_c = dense_q ?
        tap_padding_zero_q[input_lane_q] :
        tap_padding_zero_q[weight_lane_q];
    if (dense_q) begin
      weight_byte_addr_c = int'(cmd_q.desc.weight_base) +
          ((int'(meta_c_base_q) + int'(weight_lane_q)) *
           int'(k_total_q)) + int'(tap_weight_index_q[input_lane_q]);
    end else begin
      weight_byte_addr_c = int'(cmd_q.desc.weight_base) +
                           int'(tap_weight_index_q[weight_lane_q]);
    end
    weight_cache_hit_c = weight_cache_valid_q &&
                         (weight_cache_row_q == weight_byte_addr_c[12:4]);
  end

  always_comb begin
    for (comb_lane = 0; comb_lane < 4; comb_lane = comb_lane + 1) begin
      mac_input_c[comb_lane] = dense_q ? tap_input_q[input_lane_q] :
                                         tap_input_q[comb_lane];
      mac_product_c[comb_lane] = $signed(mac_input_c[comb_lane]) *
                                 $signed(weight_data_q[comb_lane]);
      mac_candidate_c[comb_lane] =
          $signed({acc_q[comb_lane][39], acc_q[comb_lane]}) +
          {{9{mac_product_c[comb_lane][31]}},
            mac_product_c[comb_lane]};
    end

    mac_overflow_c = 1'b0;
    mac_overflow_lane_c = '0;
    for (comb_lane = 0; comb_lane < 4; comb_lane = comb_lane + 1) begin
      if (meta_lane_valid_q[comb_lane] &&
          ((mac_candidate_c[comb_lane] > ACC40_MAX_EXT) ||
           (mac_candidate_c[comb_lane] < ACC40_MIN_EXT))) begin
        if (!mac_overflow_c) begin
          mac_overflow_lane_c = comb_lane[1:0];
        end
        mac_overflow_c = 1'b1;
      end
    end

    mac_final_c = dense_q ?
        ((tap_index_q == (tap_count_q - 1'b1)) &&
         (dense_input_index_c == (cmd_q.desc.cin - 1'b1))) :
        (tap_index_q == (tap_count_q - 1'b1));
    produced_next_c = produced_count_q + popcount4(meta_lane_valid_q);
  end

  always_comb begin
    ssn_h_times5_c    = {2'b0, meta_h_q} + ({2'b0, meta_h_q} << 2);
    ssn_hout_times2_c = {2'b0, cmd_q.desc.hout} << 1;
    ssn_hout_times3_c = {2'b0, cmd_q.desc.hout} + ssn_hout_times2_c;
    ssn_hout_times4_c = {2'b0, cmd_q.desc.hout} << 2;
    if (ssn_h_times5_c >= ssn_hout_times4_c) begin
      ssn_group_c = 3'd4;
    end else if (ssn_h_times5_c >= ssn_hout_times3_c) begin
      ssn_group_c = 3'd3;
    end else if (ssn_h_times5_c >= ssn_hout_times2_c) begin
      ssn_group_c = 3'd2;
    end else if (ssn_h_times5_c >= {2'b0, cmd_q.desc.hout}) begin
      ssn_group_c = 3'd1;
    end else begin
      ssn_group_c = 3'd0;
    end
  end

  always_comb begin
    op_cmd_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
    busy_o = rst_ni && !flush_i && (state_q != ST_IDLE);

    agu_cmd_valid = !flush_i && (state_q == ST_AGU_LAUNCH);
    agu_meta_ready = !flush_i && (state_q == ST_AGU_META) &&
                     !agu_err_valid;
    agu_err_ready = !flush_i && (state_q == ST_AGU_META);

    tap_req_channel_group = dense_q ? input_group_q : meta_c_base_q[5:2];
    tap_req_valid = !flush_i && (state_q == ST_TAP_REQ);
    tap_rsp_ready = !flush_i && (state_q == ST_TAP_RSP) && !tap_err_valid;
    tap_err_ready = !flush_i && (state_q == ST_TAP_RSP);

    spad_src_role_is_b_o = cmd_q.src_role_is_b;
    spad_rd_req_valid_o = !flush_i && (state_q == ST_SPAD_REQ);
    spad_rd_buffer_o = cmd_q.desc.src_sel;
    spad_rd_lane_valid_o = tap_spad_mask_q;
    spad_rd_addr_o = tap_src_addr_q;
    spad_rd_rsp_ready_o = !flush_i && (state_q == ST_SPAD_RSP);

    weight_req_valid_o = !flush_i && (state_q == ST_WEIGHT_REQ);
    weight_req_row_o = weight_byte_addr_c[12:4];
    weight_rsp_ready_o = !flush_i && (state_q == ST_WEIGHT_RSP);

    eng_result_valid_o = rst_ni && !flush_i && (state_q == ST_RESULT);
    eng_result_o = result_q;
    engine_rsp_valid_o = rst_ni && !flush_i && (state_q == ST_ENGINE_RSP);
    engine_rsp_o = engine_rsp_q;
    err_valid_o = rst_ni && !flush_i && (state_q == ST_ERROR);
    err_o = err_q;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q                <= ST_IDLE;
      cmd_q                  <= '0;
      dense_q                <= 1'b0;
      tap_count_q            <= '0;
      k_total_q              <= '0;
      cin_groups_q           <= '0;
      produced_count_q       <= '0;
      engine_rsp_q           <= '0;
      result_q               <= '0;
      err_q                  <= '0;
      meta_w_q               <= '0;
      meta_h_q               <= '0;
      meta_c_base_q          <= '0;
      meta_lane_valid_q      <= '0;
      meta_dst_addr_q        <= '0;
      meta_last_q            <= 1'b0;
      tap_index_q            <= '0;
      input_group_q          <= '0;
      input_lane_q           <= '0;
      weight_lane_q          <= '0;
      tap_lane_valid_q       <= '0;
      tap_padding_zero_q     <= '0;
      tap_spad_mask_q        <= '0;
      tap_src_addr_q         <= '0;
      tap_weight_index_q     <= '0;
      tap_input_q            <= '0;
      weight_data_q          <= '0;
      acc_q                  <= '0;
      weight_cache_valid_q   <= 1'b0;
      weight_cache_row_q     <= '0;
      weight_cache_data_q    <= '0;
    end else if (flush_i) begin
      state_q                <= ST_IDLE;
      cmd_q                  <= '0;
      dense_q                <= 1'b0;
      tap_count_q            <= '0;
      k_total_q              <= '0;
      cin_groups_q           <= '0;
      produced_count_q       <= '0;
      engine_rsp_q           <= '0;
      result_q               <= '0;
      err_q                  <= '0;
      meta_w_q               <= '0;
      meta_h_q               <= '0;
      meta_c_base_q          <= '0;
      meta_lane_valid_q      <= '0;
      meta_dst_addr_q        <= '0;
      meta_last_q            <= 1'b0;
      tap_index_q            <= '0;
      input_group_q          <= '0;
      input_lane_q           <= '0;
      weight_lane_q          <= '0;
      tap_lane_valid_q       <= '0;
      tap_padding_zero_q     <= '0;
      tap_spad_mask_q        <= '0;
      tap_src_addr_q         <= '0;
      tap_weight_index_q     <= '0;
      tap_input_q            <= '0;
      weight_data_q          <= '0;
      acc_q                  <= '0;
      weight_cache_valid_q   <= 1'b0;
      weight_cache_row_q     <= '0;
      weight_cache_data_q    <= '0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (op_cmd_valid_i && op_cmd_ready_o) begin
            cmd_q                <= op_cmd_i;
            dense_q              <= command_dense_c;
            tap_count_q          <= command_tap_count_c;
            k_total_q            <= command_k_total_c;
            cin_groups_q         <= command_cin_groups_c;
            produced_count_q     <= '0;
            weight_cache_valid_q <= 1'b0;
            if (!command_shape_ok_c) begin
              err_q.code             <= NPU_ERR_NFU;
              err_q.desc_index       <= op_cmd_i.desc_index;
              err_q.controller_state <= CTRL_RUN;
              err_q.detail           <= DETAIL_BAD_COMMAND;
              err_q.address          <= {32'd0,
                  command_weight_end[15:0], command_count_wide[15:0]};
              state_q <= ST_ERROR;
            end else begin
              state_q <= ST_AGU_LAUNCH;
            end
          end
        end

        ST_AGU_LAUNCH: begin
          if (agu_cmd_valid && agu_cmd_ready) begin
            state_q <= ST_AGU_META;
          end
        end

        ST_AGU_META: begin
          if (agu_err_valid && agu_err_ready) begin
            err_q   <= agu_err;
            state_q <= ST_ERROR;
          end else if (agu_meta_valid && agu_meta_ready) begin
            if ((agu_meta_job_id != cmd_q.job_id) ||
                (agu_meta_op_tag != cmd_q.op_tag) ||
                (agu_meta_desc_index != cmd_q.desc_index)) begin
              err_q.code             <= NPU_ERR_NFU;
              err_q.desc_index       <= cmd_q.desc_index;
              err_q.controller_state <= CTRL_RUN;
              err_q.detail           <= DETAIL_CHILD_TAG;
              err_q.address          <= {34'd0, agu_meta_job_id,
                                         agu_meta_op_tag,
                                         agu_meta_desc_index};
              state_q <= ST_ERROR;
            end else begin
              meta_w_q          <= agu_meta_w;
              meta_h_q          <= agu_meta_h;
              meta_c_base_q     <= agu_meta_c_base;
              meta_lane_valid_q <= agu_lane_valid;
              meta_dst_addr_q   <= agu_dst_addr;
              meta_last_q       <= agu_group_last;
              tap_index_q       <= '0;
              input_group_q     <= '0;
              input_lane_q      <= '0;
              weight_lane_q     <= '0;
              acc_q             <= '0;
              state_q           <= ST_TAP_REQ;
            end
          end
        end

        ST_TAP_REQ: begin
          if (tap_req_valid && tap_req_ready) begin
            state_q <= ST_TAP_RSP;
          end
        end

        ST_TAP_RSP: begin
          if (tap_err_valid && tap_err_ready) begin
            err_q   <= tap_err;
            state_q <= ST_ERROR;
          end else if (tap_rsp_valid && tap_rsp_ready) begin
            if ((tap_rsp_job_id != cmd_q.job_id) ||
                (tap_rsp_op_tag != cmd_q.op_tag) ||
                (tap_rsp_desc_index != cmd_q.desc_index) ||
                (tap_src_buffer != cmd_q.desc.src_sel)) begin
              err_q.code             <= NPU_ERR_NFU;
              err_q.desc_index       <= cmd_q.desc_index;
              err_q.controller_state <= CTRL_RUN;
              err_q.detail           <= DETAIL_CHILD_TAG;
              err_q.address          <= {34'd0, tap_rsp_job_id,
                                         tap_rsp_op_tag,
                                         tap_rsp_desc_index};
              state_q <= ST_ERROR;
            end else begin
              tap_lane_valid_q   <= tap_rsp_lane_valid;
              tap_padding_zero_q <= tap_rsp_padding_zero;
              tap_spad_mask_q    <= tap_rsp_spad_mask;
              tap_src_addr_q     <= tap_rsp_src_addr;
              tap_weight_index_q <= tap_rsp_weight_index;
              tap_input_q        <= '0;
              weight_data_q      <= '0;
              weight_lane_q      <= '0;
              if (tap_rsp_spad_mask == 0) begin
                state_q <= ST_WEIGHT_SELECT;
              end else begin
                state_q <= ST_SPAD_REQ;
              end
            end
          end
        end

        ST_SPAD_REQ: begin
          if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
            state_q <= ST_SPAD_RSP;
          end
        end

        ST_SPAD_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            if (spad_rd_rsp_bounds_error_i ||
                (spad_rd_rsp_lane_valid_i != tap_spad_mask_q)) begin
              err_q.code             <= spad_rd_rsp_bounds_error_i ?
                                         NPU_ERR_SPAD_BOUNDS : NPU_ERR_NFU;
              err_q.desc_index       <= cmd_q.desc_index;
              err_q.controller_state <= CTRL_RUN;
              err_q.detail           <= DETAIL_SPAD_RESPONSE;
              err_q.address          <= tap_src_addr_q[0];
              state_q <= ST_ERROR;
            end else begin
              for (seq_lane = 0; seq_lane < 4; seq_lane = seq_lane + 1) begin
                tap_input_q[seq_lane] <= tap_spad_mask_q[seq_lane] ?
                                         spad_rd_rsp_data_i[seq_lane] : 24'd0;
              end
              weight_data_q <= '0;
              weight_lane_q <= '0;
              state_q       <= ST_WEIGHT_SELECT;
            end
          end
        end

        ST_WEIGHT_SELECT: begin
          if (!weight_output_lane_valid_c ||
              weight_zero_contribution_c) begin
            weight_data_q[weight_lane_q] <= '0;
            if (weight_lane_q == 3) begin
              state_q <= ST_MAC;
            end else begin
              weight_lane_q <= weight_lane_q + 1'b1;
            end
          end else if ((weight_byte_addr_c < 0) ||
                       (weight_byte_addr_c >= 8192)) begin
            err_q.code             <= NPU_ERR_NFU;
            err_q.desc_index       <= cmd_q.desc_index;
            err_q.controller_state <= CTRL_RUN;
            err_q.detail           <= DETAIL_WEIGHT_BOUNDS;
            err_q.address          <= $unsigned(weight_byte_addr_c);
            state_q <= ST_ERROR;
          end else if (weight_cache_hit_c) begin
            weight_data_q[weight_lane_q] <=
                weight_cache_data_q[weight_byte_addr_c[3:0]*8 +: 8];
            if (weight_lane_q == 3) begin
              state_q <= ST_MAC;
            end else begin
              weight_lane_q <= weight_lane_q + 1'b1;
            end
          end else begin
            state_q <= ST_WEIGHT_REQ;
          end
        end

        ST_WEIGHT_REQ: begin
          if (weight_req_valid_o && weight_req_ready_i) begin
            state_q <= ST_WEIGHT_RSP;
          end
        end

        ST_WEIGHT_RSP: begin
          if (weight_rsp_valid_i && weight_rsp_ready_o) begin
            weight_cache_valid_q <= 1'b1;
            weight_cache_row_q   <= weight_byte_addr_c[12:4];
            weight_cache_data_q  <= weight_rsp_data_i;
            weight_data_q[weight_lane_q] <=
                weight_rsp_data_i[weight_byte_addr_c[3:0]*8 +: 8];
            if (weight_lane_q == 3) begin
              state_q <= ST_MAC;
            end else begin
              weight_lane_q <= weight_lane_q + 1'b1;
              state_q       <= ST_WEIGHT_SELECT;
            end
          end
        end

        ST_MAC: begin
          if (mac_overflow_c) begin
            err_q.code             <= NPU_ERR_NFU;
            err_q.desc_index       <= cmd_q.desc_index;
            err_q.controller_state <= CTRL_RUN;
            err_q.detail           <= DETAIL_ACC_OVERFLOW;
            err_q.address          <= {62'd0, mac_overflow_lane_c};
            state_q <= ST_ERROR;
          end else if (mac_final_c) begin
            result_q.job_id       <= cmd_q.job_id;
            result_q.op_tag       <= cmd_q.op_tag;
            result_q.desc_index   <= cmd_q.desc_index;
            result_q.lane_valid   <= meta_lane_valid_q;
            result_q.dst_addr     <= meta_dst_addr_q;
            result_q.last_elem    <= meta_last_q;
            for (seq_lane = 0; seq_lane < 4; seq_lane = seq_lane + 1) begin
              result_q.lane_data[seq_lane] <=
                  mac_candidate_c[seq_lane][39:0];
              if (!meta_lane_valid_q[seq_lane]) begin
                result_q.param_index[seq_lane] <= '0;
              end else if (cmd_q.desc.fuse_ssn) begin
                result_q.param_index[seq_lane] <= cmd_q.desc.param_base +
                    ((int'(meta_c_base_q) + seq_lane) * 5) + ssn_group_c;
              end else begin
                result_q.param_index[seq_lane] <= cmd_q.desc.param_base +
                                                  int'(meta_c_base_q) +
                                                  seq_lane;
              end
            end
            state_q <= ST_RESULT;
          end else begin
            for (seq_lane = 0; seq_lane < 4; seq_lane = seq_lane + 1) begin
              acc_q[seq_lane] <= mac_candidate_c[seq_lane][39:0];
            end
            weight_data_q <= '0;
            weight_lane_q <= '0;
            if (!dense_q) begin
              tap_index_q <= tap_index_q + 1'b1;
              state_q     <= ST_TAP_REQ;
            end else if (dense_input_index_c < (cmd_q.desc.cin - 1'b1)) begin
              if ((input_lane_q != 3) &&
                  ((dense_input_index_c + 1'b1) < cmd_q.desc.cin)) begin
                input_lane_q <= input_lane_q + 1'b1;
                state_q      <= ST_WEIGHT_SELECT;
              end else begin
                input_group_q <= input_group_q + 1'b1;
                input_lane_q  <= '0;
                state_q       <= ST_TAP_REQ;
              end
            end else begin
              tap_index_q   <= tap_index_q + 1'b1;
              input_group_q <= '0;
              input_lane_q  <= '0;
              state_q       <= ST_TAP_REQ;
            end
          end
        end

        ST_RESULT: begin
          if (eng_result_valid_o && eng_result_ready_i) begin
            if ((produced_next_c > cmd_q.expected_output_count) ||
                (meta_last_q &&
                 (produced_next_c != cmd_q.expected_output_count))) begin
              err_q.code             <= NPU_ERR_NFU;
              err_q.desc_index       <= cmd_q.desc_index;
              err_q.controller_state <= CTRL_RUN;
              err_q.detail           <= DETAIL_RESULT_COUNT;
              err_q.address          <= {15'd0,
                                         cmd_q.expected_output_count,
                                         produced_next_c};
              state_q <= ST_ERROR;
            end else begin
              produced_count_q <= produced_next_c;
              if (meta_last_q) begin
                engine_rsp_q.job_id         <= cmd_q.job_id;
                engine_rsp_q.op_tag         <= cmd_q.op_tag;
                engine_rsp_q.desc_index     <= cmd_q.desc_index;
                engine_rsp_q.status         <= NPU_ERR_NONE;
                engine_rsp_q.produced_count <= produced_next_c;
                state_q <= ST_ENGINE_RSP;
              end else begin
                state_q <= ST_AGU_META;
              end
            end
          end
        end

        ST_ENGINE_RSP: begin
          if (engine_rsp_valid_o && engine_rsp_ready_i) begin
            state_q <= ST_IDLE;
          end
        end

        ST_ERROR: begin
          if (err_valid_o && err_ready_i) begin
            state_q <= ST_IDLE;
          end
        end

        default: state_q <= ST_IDLE;
      endcase
    end
  end

endmodule
