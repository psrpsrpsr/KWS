`timescale 1ns/1ps

// NFU v1 functional core. COPY/RESADD, AVGPOOL_H/GAP_W and PWCONV/FC fallback
// perform real SRAM reads and signed arithmetic through vector_reduce_alu.
// DWCONV and non-1x1 CONV2D are delegated to nfu_spatial_engine, which keeps
// the same architectural result/error/flush contract while adding exact
// tap/window gathering. The scalar spatial engine is the reference path for a
// later wider DOT4/DW_TAP4 datapath; the external NFU interface will not need
// to change for that performance upgrade.
module nfu_core (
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

  // Logical selector SPAD read port.  A/B role is resolved exactly once by
  // activation_spad through spad_src_role_is_b_o.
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

  // Weight SRAM exposes the four common-row banks as one 128-bit line.
  // Linear byte n maps to row=n[12:4], byte=n[3:0] in the response.
  output logic                          weight_req_valid_o,
  input  logic                          weight_req_ready_i,
  output logic [8:0]                    weight_req_row_o,
  input  logic                          weight_rsp_valid_i,
  output logic                          weight_rsp_ready_o,
  input  logic [127:0]                  weight_rsp_data_i
);

  import kws_npu_pkg::*;

  localparam logic [2:0] MODE_DOT_MAC     = 3'd0;
  localparam logic [2:0] MODE_VECTOR_ADD  = 3'd1;
  localparam logic [2:0] MODE_VECTOR_COPY = 3'd3;
  localparam logic [2:0] MODE_REDUCE_AVG  = 3'd5;

  localparam logic [7:0] DETAIL_UNSUPPORTED   = 8'h20;
  localparam logic [7:0] DETAIL_BAD_COMMAND   = 8'h21;
  localparam logic [7:0] DETAIL_SPAD_RESPONSE = 8'h22;
  localparam logic [7:0] DETAIL_RESULT_TAG    = 8'h23;
  localparam logic [7:0] DETAIL_RESULT_COUNT  = 8'h24;
  localparam logic [7:0] DETAIL_WEIGHT_BOUNDS = 8'h25;

  typedef enum logic [4:0] {
    ST_IDLE,
    ST_AGU_LAUNCH,
    ST_AGU_META,
    ST_VEC_SRC_REQ,
    ST_VEC_SRC_RSP,
    ST_VEC_AUX_REQ,
    ST_VEC_AUX_RSP,
    ST_VEC_SHORT_REQ,
    ST_VEC_SHORT_RSP,
    ST_RED_REQ,
    ST_RED_RSP,
    ST_DOT_SRC_REQ,
    ST_DOT_SRC_RSP,
    ST_DOT_WEIGHT_REQ,
    ST_DOT_WEIGHT_RSP,
    ST_DOT_ALU_ISSUE,
    ST_ALU_ISSUE,
    ST_RESULT,
    ST_ENGINE_RSP,
    ST_ERROR
  } state_e;

  state_e  state_q;
  op_cmd_t cmd_q;

  logic [31:0] produced_count_q;
  engine_rsp_t engine_rsp_q;
  logic        engine_rsp_valid_q;
  npu_error_event_t err_q;
  logic             err_valid_q;
  logic             error_reported_q;

  // Current vector output-group metadata captured atomically from nfu_agu.
  logic [3:0]       meta_lane_valid_q;
  logic [5:0]       meta_h_q;
  logic [5:0]       meta_c_base_q;
  logic [3:0][12:0] meta_src_addr_q;
  logic [3:0][12:0] meta_dst_addr_q;
  logic [3:0][12:0] meta_aux_addr_q;
  logic             meta_last_q;
  logic             agu_active_q;

  logic [3:0][23:0] src_data_q;
  logic [3:0][23:0] aux_data_q;
  logic [3:0][23:0] shortcut_data_q;

  // Reduction-loop state. AVGPOOL_H emits W*C groups and reduces H;
  // GAP_W emits C groups and reduces W.
  logic [6:0]       red_out_w_q;
  logic [3:0]       red_channel_group_q;
  logic [6:0]       red_index_q;
  logic [3:0]       red_cin_groups_q;
  logic [3:0]       red_cout_groups_q;
  logic [13:0]      red_group_src_base_q;
  logic [13:0]      red_src_addr_q;
  logic [13:0]      red_dst_addr_q;
  logic [13:0]      red_next_w_delta_q;

  // Dense DOT fallback.  Four output lanes remain output-stationary in the
  // ALU ACC40 registers.  A SPAD request stages four K values; the four K
  // values are then consumed one at a time, with four W[oc][k] bytes fetched
  // for each scalar K.  This is deliberately simple but fully architectural.
  logic [3:0][23:0] dot_input_q;
  logic [3:0][7:0]  dot_weight_q;
  logic [3:0]       dot_k_group_q;
  logic [1:0]       dot_k_lane_q;
  logic [1:0]       dot_oc_lane_q;
  logic [3:0]       dot_out_group_q;
  logic [3:0]       dot_out_groups_q;
  logic [13:0]      dot_src_group_base_q;
  logic [13:0]      dot_dst_group_addr_q;
  logic             weight_line_valid_q;
  logic [8:0]       weight_line_row_q;
  logic [127:0]     weight_line_data_q;

  logic command_supported_c;
  logic command_shape_ok_c;
  logic command_source_is_f1_c;
  logic command_destination_is_f1_c;
  logic command_ssn_coordinate_ok_c;
  logic [16:0] command_expected_count_c;
  logic [3:0] dot_input_lane_valid_c;
  logic [3:0] dot_first_input_lane_valid_c;
  logic [5:0] dot_k_index_c;
  logic       dot_final_k_c;
  logic       dot_opcode_c;
  logic       dot_meta_opcode_c;
  integer unsigned command_weight_end_wide;
  integer unsigned command_ssn_param_end_wide;
  integer unsigned dot_weight_byte_addr_wide;

  // AGU wires. Physical-buffer outputs are intentionally ignored: this core
  // sends cmd_q.desc's logical selector to activation_spad.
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
  logic             agu_group_start;
  logic             agu_group_last;
  logic [3:0][12:0] agu_src_addr;
  logic [3:0]       agu_src_in_bounds;
  logic [3:0][12:0] agu_dst_addr;
  logic [3:0][12:0] agu_aux_addr;
  logic             agu_err_valid;
  logic             agu_err_ready;
  npu_error_event_t agu_err;

  // Arithmetic primitive wires.
  logic             alu_cmd_valid;
  logic             alu_cmd_ready;
  logic [2:0]       alu_cmd_mode;
  logic             alu_cmd_group_start;
  logic             alu_cmd_group_last;
  logic [3:0]       alu_cmd_lane_valid;
  logic [3:0][23:0] alu_cmd_a;
  logic [3:0][7:0]  alu_cmd_weight;
  logic [3:0][23:0] alu_cmd_b;
  logic [3:0][23:0] alu_cmd_c;
  logic             alu_cmd_use_c;
  logic             alu_result_valid;
  logic             alu_result_ready;
  logic [15:0]      alu_result_job_id;
  logic [6:0]       alu_result_op_tag;
  logic [6:0]       alu_result_desc_index;
  logic [2:0]       alu_result_mode;
  logic [3:0]       alu_result_lane_valid;
  logic [3:0][39:0] alu_result_data;
  logic             alu_err_valid;
  logic             alu_err_ready;
  npu_error_event_t alu_err;

  logic [3:0] current_lane_valid_c;
  logic [5:0] current_h_c;
  logic [5:0] current_c_base_c;
  logic       current_last_c;
  logic [7:0] ssn_h_times5_c;
  logic [7:0] ssn_hout_times2_c;
  logic [7:0] ssn_hout_times3_c;
  logic [7:0] ssn_hout_times4_c;
  logic [2:0] ssn_group_c;
  logic       reduction_last_input_c;
  logic       result_context_ok_c;
  logic [2:0] expected_result_mode_c;
  logic [31:0] produced_next_c;

  // Spatial-convolution sub-engine. The legacy FSM remains the owner for
  // vector/reduction/PW/FC/CONV1x1 commands; DW and non-1x1 CONV2D are routed
  // here without changing any top-level NFU port.
  logic             spatial_select_c;
  logic             spatial_owner_c;
  logic             spatial_busy;
  logic             spatial_cmd_valid;
  logic             spatial_cmd_ready;
  logic             spatial_result_valid;
  eng_result_t      spatial_result;
  logic             spatial_rsp_valid;
  engine_rsp_t      spatial_rsp;
  logic             spatial_err_valid;
  npu_error_event_t spatial_err;
  logic             spatial_spad_src_role_is_b;
  logic             spatial_spad_req_valid;
  npu_buffer_e      spatial_spad_buffer;
  logic [3:0]       spatial_spad_lane_valid;
  logic [3:0][12:0] spatial_spad_addr;
  logic             spatial_spad_rsp_ready;
  logic             spatial_weight_req_valid;
  logic [8:0]       spatial_weight_req_row;
  logic             spatial_weight_rsp_ready;

  integer lane;
  integer current_lane;
  integer channel_index;
  integer unsigned command_count_wide;

  nfu_agu u_agu (
    .clk_i                    (clk_i),
    .rst_ni                   (rst_ni),
    .flush_i                  (flush_i),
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
    .group_start_o            (agu_group_start),
    .group_last_o             (agu_group_last),
    .src_buffer_o             (),
    .src_bank_o               (),
    .src_addr_o               (agu_src_addr),
    .src_in_bounds_o          (agu_src_in_bounds),
    .dst_buffer_o             (),
    .dst_bank_o               (),
    .dst_addr_o               (agu_dst_addr),
    .aux_buffer_o             (),
    .aux_bank_o               (),
    .aux_addr_o               (agu_aux_addr),
    .tap_origin_h_o           (),
    .tap_origin_w_o           (),
    .tap_kernel_h_o           (),
    .tap_kernel_w_o           (),
    .tap_dilation_log2_o      (),
    .err_valid_o              (agu_err_valid),
    .err_ready_i              (agu_err_ready),
    .err_o                    (agu_err)
  );

  vector_reduce_alu u_alu (
    .clk_i                    (clk_i),
    .rst_ni                   (rst_ni),
    .flush_i                  (flush_i),
    .cmd_valid_i              (alu_cmd_valid),
    .cmd_ready_o              (alu_cmd_ready),
    .cmd_job_id_i             (cmd_q.job_id),
    .cmd_op_tag_i             (cmd_q.op_tag),
    .cmd_desc_index_i         (cmd_q.desc_index),
    .cmd_mode_i               (alu_cmd_mode),
    .cmd_group_start_i        (alu_cmd_group_start),
    .cmd_group_last_i         (alu_cmd_group_last),
    .cmd_lane_valid_i         (alu_cmd_lane_valid),
    .cmd_a_i                  (alu_cmd_a),
    .cmd_weight_i             (alu_cmd_weight),
    .cmd_b_i                  (alu_cmd_b),
    .cmd_c_i                  (alu_cmd_c),
    .cmd_use_c_i              (alu_cmd_use_c),
    .result_valid_o           (alu_result_valid),
    .result_ready_i           (alu_result_ready),
    .result_job_id_o          (alu_result_job_id),
    .result_op_tag_o          (alu_result_op_tag),
    .result_desc_index_o      (alu_result_desc_index),
    .result_mode_o            (alu_result_mode),
    .result_lane_valid_o      (alu_result_lane_valid),
    .result_data_o            (alu_result_data),
    .err_valid_o              (alu_err_valid),
    .err_ready_i              (alu_err_ready),
    .err_o                    (alu_err)
  );

  nfu_spatial_engine u_spatial (
    .clk_i                    (clk_i),
    .rst_ni                   (rst_ni),
    .flush_i                  (flush_i),
    .busy_o                   (spatial_busy),
    .op_cmd_valid_i           (spatial_cmd_valid),
    .op_cmd_ready_o           (spatial_cmd_ready),
    .op_cmd_i                 (op_cmd_i),
    .eng_result_valid_o       (spatial_result_valid),
    .eng_result_ready_i       (eng_result_ready_i),
    .eng_result_o             (spatial_result),
    .engine_rsp_valid_o       (spatial_rsp_valid),
    .engine_rsp_ready_i       (engine_rsp_ready_i),
    .engine_rsp_o             (spatial_rsp),
    .err_valid_o              (spatial_err_valid),
    .err_ready_i              (err_ready_i),
    .err_o                    (spatial_err),
    .spad_src_role_is_b_o     (spatial_spad_src_role_is_b),
    .spad_rd_req_valid_o      (spatial_spad_req_valid),
    .spad_rd_req_ready_i      (spad_rd_req_ready_i),
    .spad_rd_buffer_o         (spatial_spad_buffer),
    .spad_rd_lane_valid_o     (spatial_spad_lane_valid),
    .spad_rd_addr_o           (spatial_spad_addr),
    .spad_rd_rsp_valid_i      (spad_rd_rsp_valid_i),
    .spad_rd_rsp_ready_o      (spatial_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i (spad_rd_rsp_lane_valid_i),
    .spad_rd_rsp_data_i       (spad_rd_rsp_data_i),
    .spad_rd_rsp_bounds_error_i(spad_rd_rsp_bounds_error_i),
    .weight_req_valid_o       (spatial_weight_req_valid),
    .weight_req_ready_i       (weight_req_ready_i),
    .weight_req_row_o         (spatial_weight_req_row),
    .weight_rsp_valid_i       (weight_rsp_valid_i),
    .weight_rsp_ready_o       (spatial_weight_rsp_ready),
    .weight_rsp_data_i        (weight_rsp_data_i)
  );

  assign spatial_select_c =
      (op_cmd_i.desc.opcode == OP_DWCONV) ||
      ((op_cmd_i.desc.opcode == OP_CONV2D) &&
       ((op_cmd_i.desc.kernel_h != 3'd1) ||
        (op_cmd_i.desc.kernel_w != 3'd1)));
  assign spatial_cmd_valid = rst_ni && !flush_i &&
                             (state_q == ST_IDLE) &&
                             op_cmd_valid_i && spatial_select_c;
  // spatial_busy owns every response/memory port after command acceptance.
  // The request-cycle term selects its ready before busy rises on the edge.
  assign spatial_owner_c = spatial_busy ||
                           ((state_q == ST_IDLE) && op_cmd_valid_i &&
                            spatial_select_c);

  always_comb begin
    command_supported_c = (op_cmd_i.desc.opcode == OP_COPY) ||
                          (op_cmd_i.desc.opcode == OP_RESADD) ||
                          (op_cmd_i.desc.opcode == OP_AVGPOOL_H) ||
                          (op_cmd_i.desc.opcode == OP_GAP_W) ||
                          (op_cmd_i.desc.opcode == OP_PWCONV) ||
                          (op_cmd_i.desc.opcode == OP_FC) ||
                          // CONV2D is a DOT fallback only when it is exactly
                          // the PW geometry. General KxK remains unsupported.
                          ((op_cmd_i.desc.opcode == OP_CONV2D) &&
                           (op_cmd_i.desc.kernel_h == 1) &&
                           (op_cmd_i.desc.kernel_w == 1) &&
                           (op_cmd_i.desc.dilation_log2 == 0) &&
                           !op_cmd_i.desc.stride_h_2 &&
                           !op_cmd_i.desc.stride_w_2 &&
                           (op_cmd_i.desc.hin == op_cmd_i.desc.hout));
    command_source_is_f1_c =
        (op_cmd_i.desc.src_sel == BUF_F1_P0) ||
        (op_cmd_i.desc.src_sel == BUF_F1_P1);
    command_destination_is_f1_c =
        (op_cmd_i.desc.dst_sel == BUF_F1_P0) ||
        (op_cmd_i.desc.dst_sel == BUF_F1_P1);
    command_count_wide = 0;
    unique case (op_cmd_i.desc.opcode)
      OP_COPY,
      OP_RESADD,
      OP_PWCONV,
      OP_CONV2D:    command_count_wide = int'(op_cmd_i.desc.width) *
                                         int'(op_cmd_i.desc.hout) *
                                         int'(op_cmd_i.desc.cout);
      OP_AVGPOOL_H: command_count_wide = int'(op_cmd_i.desc.width) *
                                         int'(op_cmd_i.desc.cout);
      OP_GAP_W,
      OP_FC:        command_count_wide = int'(op_cmd_i.desc.cout);
      default:      command_count_wide = 0;
    endcase
    command_weight_end_wide = int'(op_cmd_i.desc.weight_base) +
                              (int'(op_cmd_i.desc.cin) *
                               int'(op_cmd_i.desc.cout));
    command_ssn_param_end_wide = int'(op_cmd_i.desc.param_base) +
                                 (5 * int'(op_cmd_i.desc.cout));
    // These schedules carry the architectural output-H coordinate from the
    // AGU all the way to result packetization.  Reduction/FC schedules do not
    // expose such a coordinate and therefore cannot select an SSN subband.
    command_ssn_coordinate_ok_c =
        (op_cmd_i.desc.opcode == OP_COPY) ||
        (op_cmd_i.desc.opcode == OP_RESADD) ||
        (op_cmd_i.desc.opcode == OP_PWCONV) ||
        (op_cmd_i.desc.opcode == OP_CONV2D);
    command_expected_count_c = command_count_wide[16:0];
    command_shape_ok_c = command_supported_c &&
                         (op_cmd_i.desc.engine == ENG_NFU) &&
                         (op_cmd_i.desc.cin != 0) &&
                         (op_cmd_i.desc.cin <= 32) &&
                         (op_cmd_i.desc.cout != 0) &&
                         (op_cmd_i.desc.cout <= 32) &&
                         (op_cmd_i.desc.hin != 0) &&
                         (op_cmd_i.desc.hin <= 40) &&
                         (op_cmd_i.desc.hout != 0) &&
                         (op_cmd_i.desc.hout <= 40) &&
                         (op_cmd_i.desc.width != 0) &&
                         (op_cmd_i.desc.width <= 101) &&
                         (!command_source_is_f1_c ||
                          (op_cmd_i.desc.hin == 1)) &&
                         (!command_destination_is_f1_c ||
                          (op_cmd_i.desc.hout == 1)) &&
                         (!op_cmd_i.desc.fuse_ssn ||
                          (command_ssn_coordinate_ok_c &&
                           (command_ssn_param_end_wide <= PARAM_RECORDS))) &&
                         (command_count_wide <= 17'h1ffff) &&
                         (op_cmd_i.expected_output_count ==
                          command_expected_count_c) &&
                         (((op_cmd_i.desc.opcode == OP_COPY) ||
                           (op_cmd_i.desc.opcode == OP_RESADD)) ?
                          ((op_cmd_i.desc.cin == op_cmd_i.desc.cout) &&
                           (op_cmd_i.desc.hin == op_cmd_i.desc.hout)) : 1'b1) &&
                         ((op_cmd_i.desc.opcode == OP_AVGPOOL_H) ?
                          ((op_cmd_i.desc.cin == op_cmd_i.desc.cout) &&
                           (op_cmd_i.desc.hout == 1) &&
                           ((op_cmd_i.desc.src_sel == BUF_ACT_SRC) ||
                            (op_cmd_i.desc.src_sel == BUF_ACT_DST))) : 1'b1) &&
                         ((op_cmd_i.desc.opcode == OP_GAP_W) ?
                          ((op_cmd_i.desc.cin == op_cmd_i.desc.cout) &&
                           (op_cmd_i.desc.hin == 1) &&
                           (op_cmd_i.desc.hout == 1)) : 1'b1) &&
                         ((op_cmd_i.desc.opcode == OP_RESADD) ?
                          ((op_cmd_i.desc.src_sel == BUF_ACT_SRC) ||
                           (op_cmd_i.desc.src_sel == BUF_ACT_DST)) : 1'b1);

    if (command_shape_ok_c &&
        ((op_cmd_i.desc.opcode == OP_PWCONV) ||
         (op_cmd_i.desc.opcode == OP_CONV2D) ||
         (op_cmd_i.desc.opcode == OP_FC))) begin
      command_shape_ok_c = !op_cmd_i.desc.has_shortcut &&
                           (op_cmd_i.desc.weight_base[3:0] == 0) &&
                           (command_weight_end_wide <= 8192) &&
                           (op_cmd_i.desc.kernel_h == 1) &&
                           (op_cmd_i.desc.kernel_w == 1) &&
                           (op_cmd_i.desc.dilation_log2 == 0) &&
                           !op_cmd_i.desc.stride_h_2 &&
                           !op_cmd_i.desc.stride_w_2 &&
                           (((op_cmd_i.desc.opcode == OP_PWCONV) ||
                             (op_cmd_i.desc.opcode == OP_CONV2D)) ?
                            ((op_cmd_i.desc.hin == op_cmd_i.desc.hout) &&
                             ((op_cmd_i.desc.src_sel == BUF_ACT_SRC) ||
                              (op_cmd_i.desc.src_sel == BUF_ACT_DST) ||
                              (((op_cmd_i.desc.src_sel == BUF_F1_P0) ||
                                (op_cmd_i.desc.src_sel == BUF_F1_P1)) &&
                               (op_cmd_i.desc.hin == 1)))) :
                            ((op_cmd_i.desc.hin == 1) &&
                             (op_cmd_i.desc.hout == 1) &&
                             (op_cmd_i.desc.width == 1)));
    end
  end

  always_comb begin
    dot_opcode_c = (cmd_q.desc.opcode == OP_PWCONV) ||
                   (cmd_q.desc.opcode == OP_CONV2D) ||
                   (cmd_q.desc.opcode == OP_FC);
    dot_meta_opcode_c = (cmd_q.desc.opcode == OP_PWCONV) ||
                        (cmd_q.desc.opcode == OP_CONV2D);

    current_lane_valid_c = '0;
    current_h_c          = '0;
    current_c_base_c     = '0;
    current_last_c       = 1'b0;
    if ((cmd_q.desc.opcode == OP_COPY) ||
        (cmd_q.desc.opcode == OP_RESADD) || dot_meta_opcode_c) begin
      current_lane_valid_c = meta_lane_valid_q;
      current_h_c          = meta_h_q;
      current_c_base_c     = meta_c_base_q;
      current_last_c       = meta_last_q;
    end else if (cmd_q.desc.opcode == OP_FC) begin
      current_c_base_c = {dot_out_group_q, 2'b00};
      for (current_lane = 0; current_lane < 4;
           current_lane = current_lane + 1) begin
        current_lane_valid_c[current_lane] =
            ((int'(dot_out_group_q) * 4 + current_lane) <
             int'(cmd_q.desc.cout));
      end
      current_last_c = (dot_out_group_q == (dot_out_groups_q - 1'b1));
    end else begin
      current_c_base_c = {red_channel_group_q, 2'b00};
      for (current_lane = 0; current_lane < 4;
           current_lane = current_lane + 1) begin
        current_lane_valid_c[current_lane] =
            ((int'(red_channel_group_q) * 4 + current_lane) <
             int'(cmd_q.desc.cout));
      end
      current_last_c = (cmd_q.desc.opcode == OP_AVGPOOL_H) ?
                       ((red_out_w_q == (cmd_q.desc.width - 1'b1)) &&
                        (red_channel_group_q ==
                         (red_cout_groups_q - 1'b1))) :
                       (red_channel_group_q ==
                        (red_cout_groups_q - 1'b1));
    end

    dot_input_lane_valid_c       = '0;
    dot_first_input_lane_valid_c = '0;
    for (current_lane = 0; current_lane < 4;
         current_lane = current_lane + 1) begin
      dot_input_lane_valid_c[current_lane] =
          ((int'(dot_k_group_q) * 4 + current_lane) <
           int'(cmd_q.desc.cin));
      dot_first_input_lane_valid_c[current_lane] =
          (current_lane < int'(cmd_q.desc.cin));
    end
    dot_k_index_c = {dot_k_group_q, 2'b00} + dot_k_lane_q;
    dot_final_k_c = (dot_k_index_c == (cmd_q.desc.cin - 1'b1));
    dot_weight_byte_addr_wide = int'(cmd_q.desc.weight_base) +
        ((int'(current_c_base_c) + int'(dot_oc_lane_q)) *
         int'(cmd_q.desc.cin)) + int'(dot_k_index_c);

    reduction_last_input_c = (cmd_q.desc.opcode == OP_AVGPOOL_H) ?
                             (red_index_q == (cmd_q.desc.hin - 1'b1)) :
                             (red_index_q == (cmd_q.desc.width - 1'b1));
    expected_result_mode_c = dot_opcode_c ? MODE_DOT_MAC :
                             (cmd_q.desc.opcode == OP_RESADD) ?
                             MODE_VECTOR_ADD :
                             ((cmd_q.desc.opcode == OP_AVGPOOL_H) ||
                              (cmd_q.desc.opcode == OP_GAP_W)) ?
                             MODE_REDUCE_AVG : MODE_VECTOR_COPY;
    result_context_ok_c = (alu_result_job_id == cmd_q.job_id) &&
                          (alu_result_op_tag == cmd_q.op_tag) &&
                          (alu_result_desc_index == cmd_q.desc_index) &&
                          (alu_result_mode == expected_result_mode_c) &&
                          (alu_result_lane_valid == current_lane_valid_c);
    produced_next_c = produced_count_q + popcount4(current_lane_valid_c);

    // SSN splits the architectural output-height axis into five subbands:
    //   group = min(floor(h*5/Hout), 4).
    // Hout is non-zero for every accepted command.  Threshold comparisons
    // implement the quotient without a variable divider; all products are
    // shifts/adds and fit in eight bits for the frozen Hout<=40 envelope.
    ssn_h_times5_c     = {2'b0, current_h_c} +
                         ({2'b0, current_h_c} << 2);
    ssn_hout_times2_c  = {2'b0, cmd_q.desc.hout} << 1;
    ssn_hout_times3_c  = {2'b0, cmd_q.desc.hout} +
                         ssn_hout_times2_c;
    ssn_hout_times4_c  = {2'b0, cmd_q.desc.hout} << 2;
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
    op_cmd_ready_o       = rst_ni && !flush_i && (state_q == ST_IDLE);
    busy_o               = rst_ni && !flush_i && (state_q != ST_IDLE);
    spad_src_role_is_b_o = cmd_q.src_role_is_b;

    agu_cmd_valid = !flush_i && (state_q == ST_AGU_LAUNCH);
    agu_meta_ready = !flush_i &&
                     (((state_q == ST_AGU_META) && !err_valid_q) ||
                      ((state_q == ST_ERROR) && agu_active_q));
    // An AGU may already be presenting the next group's bounds error while the
    // current accepted group is still being read/computed.  Do not let that
    // look-ahead error preempt a real current result; consume it only when the
    // core returns to the metadata boundary.
    agu_err_ready = !flush_i &&
                    (((state_q == ST_AGU_META) && !err_valid_q) ||
                     ((state_q == ST_ERROR) && agu_active_q));

    spad_rd_req_valid_o = 1'b0;
    spad_rd_buffer_o    = BUF_ACT_SRC;
    spad_rd_lane_valid_o = '0;
    spad_rd_addr_o      = '0;
    spad_rd_rsp_ready_o = 1'b0;

    unique case (state_q)
      ST_VEC_SRC_REQ: begin
        spad_rd_req_valid_o  = 1'b1;
        spad_rd_buffer_o     = cmd_q.desc.src_sel;
        spad_rd_lane_valid_o = meta_lane_valid_q;
        spad_rd_addr_o       = meta_src_addr_q;
      end
      ST_VEC_AUX_REQ: begin
        spad_rd_req_valid_o  = 1'b1;
        spad_rd_buffer_o     = cmd_q.desc.aux_sel;
        spad_rd_lane_valid_o = meta_lane_valid_q;
        spad_rd_addr_o       = meta_aux_addr_q;
      end
      ST_VEC_SHORT_REQ: begin
        spad_rd_req_valid_o  = 1'b1;
        spad_rd_buffer_o     = BUF_ACT_SRC;
        spad_rd_lane_valid_o = meta_lane_valid_q;
        spad_rd_addr_o       = meta_src_addr_q;
      end
      ST_RED_REQ: begin
        spad_rd_req_valid_o  = 1'b1;
        spad_rd_buffer_o     = cmd_q.desc.src_sel;
        spad_rd_lane_valid_o = current_lane_valid_c;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          spad_rd_addr_o[lane] = red_src_addr_q[12:0];
        end
      end
      ST_DOT_SRC_REQ: begin
        spad_rd_req_valid_o  = 1'b1;
        spad_rd_buffer_o     = cmd_q.desc.src_sel;
        spad_rd_lane_valid_o = dot_input_lane_valid_c;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          spad_rd_addr_o[lane] = dot_src_group_base_q + dot_k_group_q;
        end
      end
      default: begin
      end
    endcase

    if ((state_q == ST_VEC_SRC_RSP) || (state_q == ST_VEC_AUX_RSP) ||
        (state_q == ST_VEC_SHORT_RSP) || (state_q == ST_RED_RSP) ||
        (state_q == ST_DOT_SRC_RSP)) begin
      spad_rd_rsp_ready_o = !flush_i && !err_valid_q;
    end
    // An ALU overflow/protocol error becomes visible one cycle after command
    // acceptance. Suppress any speculative next read in that cycle so error
    // entry cannot strand a memory response.
    if (flush_i || alu_err_valid || err_valid_q) begin
      spad_rd_req_valid_o = 1'b0;
    end

    alu_cmd_valid       = !flush_i &&
                          ((state_q == ST_ALU_ISSUE) ||
                           (state_q == ST_DOT_ALU_ISSUE)) &&
                          !alu_err_valid && !err_valid_q;
    alu_cmd_mode        = MODE_VECTOR_COPY;
    alu_cmd_group_start = 1'b1;
    alu_cmd_group_last  = 1'b1;
    alu_cmd_lane_valid  = current_lane_valid_c;
    alu_cmd_a           = src_data_q;
    alu_cmd_weight      = '0;
    alu_cmd_b           = aux_data_q;
    alu_cmd_c           = shortcut_data_q;
    alu_cmd_use_c       = 1'b0;
    if (cmd_q.desc.opcode == OP_RESADD) begin
      alu_cmd_mode  = MODE_VECTOR_ADD;
      alu_cmd_use_c = cmd_q.desc.has_shortcut;
    end else if (dot_opcode_c) begin
      alu_cmd_mode        = MODE_DOT_MAC;
      alu_cmd_group_start = (dot_k_index_c == 0);
      alu_cmd_group_last  = dot_final_k_c;
      for (lane = 0; lane < 4; lane = lane + 1) begin
        alu_cmd_a[lane]      = dot_input_q[dot_k_lane_q];
        alu_cmd_weight[lane] = dot_weight_q[lane];
      end
    end else if ((cmd_q.desc.opcode == OP_AVGPOOL_H) ||
                 (cmd_q.desc.opcode == OP_GAP_W)) begin
      alu_cmd_mode        = MODE_REDUCE_AVG;
      alu_cmd_group_start = (red_index_q == 0);
      alu_cmd_group_last  = reduction_last_input_c;
    end

    alu_err_ready = !flush_i && (state_q != ST_ERROR) && !err_valid_q;
    alu_result_ready = 1'b0;
    eng_result_valid_o = 1'b0;
    eng_result_o       = '0;
    if ((state_q == ST_RESULT) && alu_result_valid) begin
      if (result_context_ok_c) begin
        eng_result_valid_o = !flush_i;
        alu_result_ready   = eng_result_ready_i;
      end else begin
        // Consume a malformed private response and convert it to an error;
        // never expose a bad tag/lane mask architecturally.
        alu_result_ready = 1'b1;
      end
    end
    eng_result_o.job_id       = cmd_q.job_id;
    eng_result_o.op_tag       = cmd_q.op_tag;
    eng_result_o.desc_index   = cmd_q.desc_index;
    eng_result_o.lane_valid   = alu_result_lane_valid;
    eng_result_o.lane_data    = alu_result_data;
    eng_result_o.last_elem    = current_last_c;
    for (lane = 0; lane < 4; lane = lane + 1) begin
      eng_result_o.dst_addr[lane] =
          ((cmd_q.desc.opcode == OP_COPY) ||
           (cmd_q.desc.opcode == OP_RESADD) || dot_meta_opcode_c) ?
          meta_dst_addr_q[lane] :
          (cmd_q.desc.opcode == OP_FC) ?
          dot_dst_group_addr_q[12:0] : red_dst_addr_q[12:0];
      channel_index = int'(current_c_base_c) + lane;
      // Pooling uses one reciprocal/scale record broadcast to every output
      // channel. SSN uses five height-subband records per output channel;
      // ordinary per-channel operations retain base+channel.
      if ((cmd_q.desc.opcode == OP_AVGPOOL_H) ||
          (cmd_q.desc.opcode == OP_GAP_W)) begin
        eng_result_o.param_index[lane] = cmd_q.desc.param_base;
      end else if (cmd_q.desc.fuse_ssn) begin
        if (current_lane_valid_c[lane]) begin
          eng_result_o.param_index[lane] = cmd_q.desc.param_base +
                                           (channel_index * 5) +
                                           ssn_group_c;
        end else begin
          // Invalid tail lanes must not point at a phantom parameter record.
          eng_result_o.param_index[lane] = '0;
        end
      end else begin
        eng_result_o.param_index[lane] =
            cmd_q.desc.param_base + channel_index;
      end
    end

    engine_rsp_valid_o = !flush_i && engine_rsp_valid_q;
    engine_rsp_o       = engine_rsp_q;
    err_valid_o        = !flush_i && err_valid_q;
    err_o              = err_q;

    weight_req_valid_o = !flush_i &&
                         (state_q == ST_DOT_WEIGHT_REQ) &&
                         current_lane_valid_c[dot_oc_lane_q] &&
                         (dot_weight_byte_addr_wide < 8192) &&
                         !(weight_line_valid_q &&
                           (weight_line_row_q ==
                            dot_weight_byte_addr_wide[12:4])) &&
                         !alu_err_valid && !err_valid_q;
    weight_req_row_o   = dot_weight_byte_addr_wide[12:4];
    weight_rsp_ready_o = !flush_i &&
                         (state_q == ST_DOT_WEIGHT_RSP) && !err_valid_q;

    if (spatial_owner_c) begin
      op_cmd_ready_o         = spatial_cmd_ready;
      busy_o                 = spatial_busy;
      spad_src_role_is_b_o   = spatial_spad_src_role_is_b;
      spad_rd_req_valid_o    = spatial_spad_req_valid;
      spad_rd_buffer_o       = spatial_spad_buffer;
      spad_rd_lane_valid_o   = spatial_spad_lane_valid;
      spad_rd_addr_o         = spatial_spad_addr;
      spad_rd_rsp_ready_o    = spatial_spad_rsp_ready;
      weight_req_valid_o     = spatial_weight_req_valid;
      weight_req_row_o       = spatial_weight_req_row;
      weight_rsp_ready_o     = spatial_weight_rsp_ready;
      eng_result_valid_o     = spatial_result_valid;
      eng_result_o           = spatial_result;
      engine_rsp_valid_o     = spatial_rsp_valid;
      engine_rsp_o           = spatial_rsp;
      err_valid_o            = spatial_err_valid;
      err_o                  = spatial_err;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q                 <= ST_IDLE;
      cmd_q                   <= '0;
      produced_count_q        <= '0;
      engine_rsp_q            <= '0;
      engine_rsp_valid_q      <= 1'b0;
      err_q                   <= '0;
      err_valid_q             <= 1'b0;
      error_reported_q        <= 1'b0;
      meta_lane_valid_q       <= '0;
      meta_h_q                <= '0;
      meta_c_base_q           <= '0;
      meta_src_addr_q         <= '0;
      meta_dst_addr_q         <= '0;
      meta_aux_addr_q         <= '0;
      meta_last_q             <= 1'b0;
      agu_active_q            <= 1'b0;
      src_data_q              <= '0;
      aux_data_q              <= '0;
      shortcut_data_q         <= '0;
      red_out_w_q             <= '0;
      red_channel_group_q     <= '0;
      red_index_q             <= '0;
      red_cin_groups_q        <= '0;
      red_cout_groups_q       <= '0;
      red_group_src_base_q    <= '0;
      red_src_addr_q          <= '0;
      red_dst_addr_q          <= '0;
      red_next_w_delta_q      <= '0;
      dot_input_q             <= '0;
      dot_weight_q            <= '0;
      dot_k_group_q           <= '0;
      dot_k_lane_q            <= '0;
      dot_oc_lane_q           <= '0;
      dot_out_group_q         <= '0;
      dot_out_groups_q        <= '0;
      dot_src_group_base_q    <= '0;
      dot_dst_group_addr_q    <= '0;
      weight_line_valid_q     <= 1'b0;
      weight_line_row_q       <= '0;
      weight_line_data_q      <= '0;
    end else if (flush_i) begin
      state_q                 <= ST_IDLE;
      cmd_q                   <= '0;
      produced_count_q        <= '0;
      engine_rsp_q            <= '0;
      engine_rsp_valid_q      <= 1'b0;
      err_q                   <= '0;
      err_valid_q             <= 1'b0;
      error_reported_q        <= 1'b0;
      meta_lane_valid_q       <= '0;
      meta_h_q                <= '0;
      meta_c_base_q           <= '0;
      meta_src_addr_q         <= '0;
      meta_dst_addr_q         <= '0;
      meta_aux_addr_q         <= '0;
      meta_last_q             <= 1'b0;
      agu_active_q            <= 1'b0;
      src_data_q              <= '0;
      aux_data_q              <= '0;
      shortcut_data_q         <= '0;
      red_out_w_q             <= '0;
      red_channel_group_q     <= '0;
      red_index_q             <= '0;
      red_cin_groups_q        <= '0;
      red_cout_groups_q       <= '0;
      red_group_src_base_q    <= '0;
      red_src_addr_q          <= '0;
      red_dst_addr_q          <= '0;
      red_next_w_delta_q      <= '0;
      dot_input_q             <= '0;
      dot_weight_q            <= '0;
      dot_k_group_q           <= '0;
      dot_k_lane_q            <= '0;
      dot_oc_lane_q           <= '0;
      dot_out_group_q         <= '0;
      dot_out_groups_q        <= '0;
      dot_src_group_base_q    <= '0;
      dot_dst_group_addr_q    <= '0;
      weight_line_valid_q     <= 1'b0;
      weight_line_row_q       <= '0;
      weight_line_data_q      <= '0;
    end else begin
      // Private sub-engine errors have priority over ordinary FSM progress.
      if ((state_q != ST_ERROR) && agu_err_valid && agu_err_ready) begin
        err_q              <= agu_err;
        err_valid_q        <= 1'b1;
        error_reported_q   <= 1'b0;
        agu_active_q       <= 1'b0;
        state_q            <= ST_ERROR;
      end else if ((state_q != ST_ERROR) && alu_err_valid && alu_err_ready) begin
        err_q              <= alu_err;
        err_valid_q        <= 1'b1;
        error_reported_q   <= 1'b0;
        state_q            <= ST_ERROR;
      end else begin
        unique case (state_q)
          ST_IDLE: begin
            engine_rsp_valid_q <= 1'b0;
            if (op_cmd_valid_i && op_cmd_ready_o && !spatial_select_c) begin
              cmd_q              <= op_cmd_i;
              produced_count_q   <= '0;
              error_reported_q   <= 1'b0;
              src_data_q         <= '0;
              aux_data_q         <= '0;
              shortcut_data_q    <= '0;
              dot_input_q        <= '0;
              dot_weight_q       <= '0;
              dot_k_group_q      <= '0;
              dot_k_lane_q       <= '0;
              dot_oc_lane_q      <= '0;
              weight_line_valid_q <= 1'b0;
              if (!command_supported_c) begin
                err_q.code             <= NPU_ERR_NFU;
                err_q.desc_index       <= op_cmd_i.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_UNSUPPORTED;
                err_q.address          <= 64'd0;
                err_valid_q            <= 1'b1;
                state_q                <= ST_ERROR;
              end else if (!command_shape_ok_c) begin
                err_q.code             <= NPU_ERR_NFU;
                err_q.desc_index       <= op_cmd_i.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_BAD_COMMAND;
                err_q.address          <= 64'd0;
                err_valid_q            <= 1'b1;
                state_q                <= ST_ERROR;
              end else if ((op_cmd_i.desc.opcode == OP_COPY) ||
                           (op_cmd_i.desc.opcode == OP_RESADD) ||
                           (op_cmd_i.desc.opcode == OP_PWCONV) ||
                           (op_cmd_i.desc.opcode == OP_CONV2D)) begin
                state_q <= ST_AGU_LAUNCH;
              end else if (op_cmd_i.desc.opcode == OP_FC) begin
                dot_out_group_q      <= '0;
                dot_out_groups_q     <= (op_cmd_i.desc.cout + 3) >> 2;
                dot_src_group_base_q <= {1'b0, op_cmd_i.desc.src_base};
                dot_dst_group_addr_q <= {1'b0, op_cmd_i.desc.dst_base};
                state_q              <= ST_DOT_SRC_REQ;
              end else begin
                red_out_w_q          <= '0;
                red_channel_group_q  <= '0;
                red_index_q          <= '0;
                red_cin_groups_q     <= (op_cmd_i.desc.cin + 3) >> 2;
                red_cout_groups_q    <= (op_cmd_i.desc.cout + 3) >> 2;
                red_group_src_base_q <= {1'b0, op_cmd_i.desc.src_base};
                red_src_addr_q       <= {1'b0, op_cmd_i.desc.src_base};
                red_dst_addr_q       <= {1'b0, op_cmd_i.desc.dst_base};
                red_next_w_delta_q   <=
                    (int'(op_cmd_i.desc.hin) *
                     int'((op_cmd_i.desc.cin + 3) >> 2)) -
                    (int'((op_cmd_i.desc.cout + 3) >> 2) - 1);
                state_q <= ST_RED_REQ;
              end
            end
          end

          ST_AGU_LAUNCH: begin
            if (agu_cmd_valid && agu_cmd_ready) begin
              agu_active_q <= 1'b1;
              state_q      <= ST_AGU_META;
            end
          end

          ST_AGU_META: begin
            if (agu_meta_valid && agu_meta_ready) begin
              if ((agu_meta_job_id != cmd_q.job_id) ||
                  (agu_meta_op_tag != cmd_q.op_tag) ||
                  (agu_meta_desc_index != cmd_q.desc_index) ||
                  (agu_src_in_bounds !=
                   (((cmd_q.desc.opcode == OP_PWCONV) ||
                     (cmd_q.desc.opcode == OP_CONV2D)) ?
                    dot_first_input_lane_valid_c : agu_lane_valid))) begin
                err_q.code             <= NPU_ERR_NFU;
                err_q.desc_index       <= cmd_q.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_RESULT_TAG;
                err_q.address          <= 64'd0;
                err_valid_q            <= 1'b1;
                error_reported_q       <= 1'b0;
                state_q                <= ST_ERROR;
              end else begin
                meta_lane_valid_q <= agu_lane_valid;
                meta_h_q          <= agu_meta_h;
                meta_c_base_q     <= agu_meta_c_base;
                meta_src_addr_q   <= agu_src_addr;
                meta_dst_addr_q   <= agu_dst_addr;
                meta_aux_addr_q   <= agu_aux_addr;
                meta_last_q       <= agu_group_last;
                if (agu_group_last) begin
                  agu_active_q <= 1'b0;
                end
                if ((cmd_q.desc.opcode == OP_PWCONV) ||
                    (cmd_q.desc.opcode == OP_CONV2D)) begin
                  dot_src_group_base_q <= {1'b0, agu_src_addr[0]};
                  dot_k_group_q        <= '0;
                  dot_k_lane_q         <= '0;
                  dot_oc_lane_q        <= '0;
                  dot_weight_q         <= '0;
                  state_q              <= ST_DOT_SRC_REQ;
                end else begin
                  state_q <= ST_VEC_SRC_REQ;
                end
              end
            end
          end

          ST_VEC_SRC_REQ: begin
            if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
              state_q <= ST_VEC_SRC_RSP;
            end
          end

          ST_VEC_SRC_RSP: begin
            if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
              if (spad_rd_rsp_bounds_error_i ||
                  (spad_rd_rsp_lane_valid_i != meta_lane_valid_q)) begin
                err_q.code             <= spad_rd_rsp_bounds_error_i ?
                                          NPU_ERR_SPAD_BOUNDS : NPU_ERR_NFU;
                err_q.desc_index       <= cmd_q.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_SPAD_RESPONSE;
                err_q.address          <= 64'd0;
                err_valid_q            <= 1'b1;
                error_reported_q       <= 1'b0;
                state_q                <= ST_ERROR;
              end else begin
                src_data_q <= spad_rd_rsp_data_i;
                if (cmd_q.desc.opcode == OP_COPY) begin
                  state_q <= ST_ALU_ISSUE;
                end else begin
                  state_q <= ST_VEC_AUX_REQ;
                end
              end
            end
          end

          ST_VEC_AUX_REQ: begin
            if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
              state_q <= ST_VEC_AUX_RSP;
            end
          end

          ST_VEC_AUX_RSP: begin
            if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
              if (spad_rd_rsp_bounds_error_i ||
                  (spad_rd_rsp_lane_valid_i != meta_lane_valid_q)) begin
                err_q.code             <= spad_rd_rsp_bounds_error_i ?
                                          NPU_ERR_SPAD_BOUNDS : NPU_ERR_NFU;
                err_q.desc_index       <= cmd_q.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_SPAD_RESPONSE;
                err_q.address          <= 64'd0;
                err_valid_q            <= 1'b1;
                error_reported_q       <= 1'b0;
                state_q                <= ST_ERROR;
              end else begin
                aux_data_q <= spad_rd_rsp_data_i;
                if (cmd_q.desc.has_shortcut) begin
                  state_q <= ST_VEC_SHORT_REQ;
                end else begin
                  shortcut_data_q <= '0;
                  state_q <= ST_ALU_ISSUE;
                end
              end
            end
          end

          ST_VEC_SHORT_REQ: begin
            if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
              state_q <= ST_VEC_SHORT_RSP;
            end
          end

          ST_VEC_SHORT_RSP: begin
            if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
              if (spad_rd_rsp_bounds_error_i ||
                  (spad_rd_rsp_lane_valid_i != meta_lane_valid_q)) begin
                err_q.code             <= spad_rd_rsp_bounds_error_i ?
                                          NPU_ERR_SPAD_BOUNDS : NPU_ERR_NFU;
                err_q.desc_index       <= cmd_q.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_SPAD_RESPONSE;
                err_q.address          <= 64'd0;
                err_valid_q            <= 1'b1;
                error_reported_q       <= 1'b0;
                state_q                <= ST_ERROR;
              end else begin
                shortcut_data_q <= spad_rd_rsp_data_i;
                state_q <= ST_ALU_ISSUE;
              end
            end
          end

          ST_RED_REQ: begin
            if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
              state_q <= ST_RED_RSP;
            end
          end

          ST_RED_RSP: begin
            if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
              if (spad_rd_rsp_bounds_error_i ||
                  (spad_rd_rsp_lane_valid_i != current_lane_valid_c)) begin
                err_q.code             <= spad_rd_rsp_bounds_error_i ?
                                          NPU_ERR_SPAD_BOUNDS : NPU_ERR_NFU;
                err_q.desc_index       <= cmd_q.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_SPAD_RESPONSE;
                err_q.address          <= red_src_addr_q;
                err_valid_q            <= 1'b1;
                error_reported_q       <= 1'b0;
                state_q                <= ST_ERROR;
              end else begin
                src_data_q <= spad_rd_rsp_data_i;
                state_q <= ST_ALU_ISSUE;
              end
            end
          end

          ST_DOT_SRC_REQ: begin
            if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
              state_q <= ST_DOT_SRC_RSP;
            end
          end

          ST_DOT_SRC_RSP: begin
            if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
              if (spad_rd_rsp_bounds_error_i ||
                  (spad_rd_rsp_lane_valid_i != dot_input_lane_valid_c)) begin
                err_q.code             <= spad_rd_rsp_bounds_error_i ?
                                          NPU_ERR_SPAD_BOUNDS : NPU_ERR_NFU;
                err_q.desc_index       <= cmd_q.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_SPAD_RESPONSE;
                err_q.address          <= dot_src_group_base_q +
                                          dot_k_group_q;
                err_valid_q            <= 1'b1;
                error_reported_q       <= 1'b0;
                state_q                <= ST_ERROR;
              end else begin
                dot_input_q   <= spad_rd_rsp_data_i;
                dot_weight_q  <= '0;
                dot_oc_lane_q <= '0;
                state_q       <= ST_DOT_WEIGHT_REQ;
              end
            end
          end

          ST_DOT_WEIGHT_REQ: begin
            // Invalid Cout tail lanes carry zero and consume no SRAM request.
            if (!current_lane_valid_c[dot_oc_lane_q]) begin
              dot_weight_q[dot_oc_lane_q] <= '0;
              if (dot_oc_lane_q == 3) begin
                state_q <= ST_DOT_ALU_ISSUE;
              end else begin
                dot_oc_lane_q <= dot_oc_lane_q + 1'b1;
              end
            end else if (dot_weight_byte_addr_wide >= 8192) begin
              err_q.code             <= NPU_ERR_NFU;
              err_q.desc_index       <= cmd_q.desc_index;
              err_q.controller_state <= CTRL_RUN;
              err_q.detail           <= DETAIL_WEIGHT_BOUNDS;
              err_q.address          <= dot_weight_byte_addr_wide;
              err_valid_q            <= 1'b1;
              error_reported_q       <= 1'b0;
              state_q                <= ST_ERROR;
            end else if (weight_line_valid_q &&
                         (weight_line_row_q ==
                          dot_weight_byte_addr_wide[12:4])) begin
              dot_weight_q[dot_oc_lane_q] <=
                  weight_line_data_q[dot_weight_byte_addr_wide[3:0]*8 +: 8];
              if (dot_oc_lane_q == 3) begin
                state_q <= ST_DOT_ALU_ISSUE;
              end else begin
                dot_oc_lane_q <= dot_oc_lane_q + 1'b1;
              end
            end else if (weight_req_valid_o && weight_req_ready_i) begin
              state_q <= ST_DOT_WEIGHT_RSP;
            end
          end

          ST_DOT_WEIGHT_RSP: begin
            if (weight_rsp_valid_i && weight_rsp_ready_o) begin
              weight_line_valid_q <= 1'b1;
              weight_line_row_q   <= dot_weight_byte_addr_wide[12:4];
              weight_line_data_q  <= weight_rsp_data_i;
              dot_weight_q[dot_oc_lane_q] <=
                  weight_rsp_data_i[dot_weight_byte_addr_wide[3:0]*8 +: 8];
              if (dot_oc_lane_q == 3) begin
                state_q <= ST_DOT_ALU_ISSUE;
              end else begin
                dot_oc_lane_q <= dot_oc_lane_q + 1'b1;
                state_q       <= ST_DOT_WEIGHT_REQ;
              end
            end
          end

          ST_DOT_ALU_ISSUE: begin
            if (alu_cmd_valid && alu_cmd_ready) begin
              if (dot_final_k_c) begin
                state_q <= ST_RESULT;
              end else if (dot_k_lane_q == 3) begin
                dot_k_group_q <= dot_k_group_q + 1'b1;
                dot_k_lane_q  <= '0;
                state_q       <= ST_DOT_SRC_REQ;
              end else begin
                dot_k_lane_q  <= dot_k_lane_q + 1'b1;
                dot_oc_lane_q <= '0;
                dot_weight_q  <= '0;
                state_q       <= ST_DOT_WEIGHT_REQ;
              end
            end
          end

          ST_ALU_ISSUE: begin
            if (alu_cmd_valid && alu_cmd_ready) begin
              if (((cmd_q.desc.opcode == OP_AVGPOOL_H) ||
                   (cmd_q.desc.opcode == OP_GAP_W)) &&
                  !reduction_last_input_c) begin
                red_index_q    <= red_index_q + 1'b1;
                red_src_addr_q <= red_src_addr_q + red_cin_groups_q;
                state_q        <= ST_RED_REQ;
              end else begin
                state_q <= ST_RESULT;
              end
            end
          end

          ST_RESULT: begin
            if (alu_result_valid && alu_result_ready) begin
              if (!result_context_ok_c) begin
                err_q.code             <= NPU_ERR_NFU;
                err_q.desc_index       <= cmd_q.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_RESULT_TAG;
                err_q.address          <= 64'd0;
                err_valid_q            <= 1'b1;
                error_reported_q       <= 1'b0;
                state_q                <= ST_ERROR;
              end else if ((!current_last_c &&
                            (produced_next_c >= cmd_q.expected_output_count)) ||
                           (current_last_c &&
                            (produced_next_c != cmd_q.expected_output_count))) begin
                produced_count_q       <= produced_next_c;
                err_q.code             <= NPU_ERR_NFU;
                err_q.desc_index       <= cmd_q.desc_index;
                err_q.controller_state <= CTRL_RUN;
                err_q.detail           <= DETAIL_RESULT_COUNT;
                err_q.address          <= produced_next_c;
                err_valid_q            <= 1'b1;
                error_reported_q       <= 1'b0;
                state_q                <= ST_ERROR;
              end else begin
                produced_count_q <= produced_next_c;
                if (current_last_c) begin
                  engine_rsp_q.job_id         <= cmd_q.job_id;
                  engine_rsp_q.op_tag         <= cmd_q.op_tag;
                  engine_rsp_q.desc_index     <= cmd_q.desc_index;
                  engine_rsp_q.status         <= NPU_ERR_NONE;
                  engine_rsp_q.produced_count <= produced_next_c;
                  engine_rsp_valid_q          <= 1'b1;
                  state_q                     <= ST_ENGINE_RSP;
                end else if ((cmd_q.desc.opcode == OP_COPY) ||
                             (cmd_q.desc.opcode == OP_RESADD) ||
                             (cmd_q.desc.opcode == OP_PWCONV) ||
                             (cmd_q.desc.opcode == OP_CONV2D)) begin
                  state_q <= ST_AGU_META;
                end else if (cmd_q.desc.opcode == OP_FC) begin
                  dot_out_group_q      <= dot_out_group_q + 1'b1;
                  dot_dst_group_addr_q <= dot_dst_group_addr_q + 1'b1;
                  dot_k_group_q        <= '0;
                  dot_k_lane_q         <= '0;
                  dot_oc_lane_q        <= '0;
                  dot_weight_q         <= '0;
                  state_q              <= ST_DOT_SRC_REQ;
                end else begin
                  red_index_q    <= '0;
                  red_dst_addr_q <= red_dst_addr_q + 1'b1;
                  if (red_channel_group_q != (red_cout_groups_q - 1'b1)) begin
                    red_channel_group_q  <= red_channel_group_q + 1'b1;
                    red_group_src_base_q <= red_group_src_base_q + 1'b1;
                    red_src_addr_q       <= red_group_src_base_q + 1'b1;
                  end else begin
                    red_channel_group_q  <= '0;
                    red_out_w_q          <= red_out_w_q + 1'b1;
                    red_group_src_base_q <= red_group_src_base_q +
                                            red_next_w_delta_q;
                    red_src_addr_q       <= red_group_src_base_q +
                                            red_next_w_delta_q;
                  end
                  state_q <= ST_RED_REQ;
                end
              end
            end
          end

          ST_ENGINE_RSP: begin
            if (engine_rsp_valid_q && engine_rsp_ready_i) begin
              engine_rsp_valid_q <= 1'b0;
              state_q            <= ST_IDLE;
            end
          end

          ST_ERROR: begin
            // Drain a still-running AGU without creating architectural output.
            if (agu_meta_valid && agu_meta_ready && agu_group_last) begin
              agu_active_q <= 1'b0;
            end
            if (agu_err_valid && agu_err_ready) begin
              agu_active_q <= 1'b0;
            end
            if (err_valid_q && err_ready_i) begin
              err_valid_q      <= 1'b0;
              error_reported_q <= 1'b1;
            end
            if (error_reported_q && !agu_active_q && !err_valid_q) begin
              state_q <= ST_IDLE;
            end
          end

          default: state_q <= ST_IDLE;
        endcase
      end
    end
  end

endmodule
