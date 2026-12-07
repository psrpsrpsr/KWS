`timescale 1ns/1ps

// Single-command ABI2 execution fabric.
//
// The sequencer has one descriptor in flight.  This block makes that rule a
// physical ready/valid contract: a compute command is accepted by its engine
// and by the shared post-op in the same cycle, dense operators can only reach
// Macro-CIM, and COPY owns a separate overlap-safe path.  Engine completion is
// necessary but not sufficient for retirement.  The fabric waits until the
// last post-op packet has received an explicit SPAD commit response, verifies
// identity and value counts at both boundaries, and only then returns one
// completion to the sequencer.
module abi2_execute_fabric #(
  parameter bit STREAM_SUPPORT = 1'b0,
  parameter bit QUIET_RESTORE_SUPPORT = 1'b0,
  parameter bit K_PRUNE_PROG = 1'b0
) (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  // Hard recovery is system-wide: model memory and SPAD clear any held
  // responses in the same recovery domain, so this input discards ownership
  // immediately.  abort_i is the core-local, drain-preserving cancellation.
  input  logic                                      flush_i,
  input  logic                                      abort_i,

  input  logic                                      cmd_valid_i,
  output logic                                      cmd_ready_o,
  input  abi2_runtime_pkg::abi2_op_command_t        cmd_i,
  input  abi2_runtime_pkg::abi2_stream_context_t    stream_context_i = '0,

  // Restore the complete VB31 streaming GAP state between commands.
  input  logic                                      quiet_gap_restore_valid_i = 1'b0,
  output logic                                      quiet_gap_restore_ready_o,
  input  logic [31:0][31:0]                         quiet_gap_restore_sum_i = '0,
  input  logic [31:0]                               quiet_gap_restore_generation_i = '0,

  output logic                                      retire_valid_o,
  input  logic                                      retire_ready_i,
  output abi2_runtime_pkg::abi2_engine_completion_t retire_o,
  output logic                                      quiescent_o,
  output logic                                      busy_o,
  output logic [31:0]                               saturation_count_o,
  output logic [31:0]                               macro_program_count_o,
  output logic [31:0]                               macro_compute_count_o,

  // Shared logical W8 line port.
  output logic                                      weight_req_valid_o,
  input  logic                                      weight_req_ready_i,
  output logic [8:0]                                weight_req_row_o,
  input  logic                                      weight_rsp_valid_i,
  output logic                                      weight_rsp_ready_o,
  input  logic [127:0]                              weight_rsp_data_i,
  input  logic                                      weight_rsp_error_i,

  // Shared packed-A8 SPAD port.  The role output is the role frozen in the
  // accepted command, never a live sequencer value.
  output logic                                      spad_src_role_is_b_o,
  output logic                                      spad_rd_req_valid_o,
  input  logic                                      spad_rd_req_ready_i,
  output kws_npu_abi2_pkg::abi2_buffer_e            spad_rd_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     spad_rd_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                     spad_rd_addr_o,
  input  logic                                      spad_rd_rsp_valid_i,
  output logic                                      spad_rd_rsp_ready_o,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     spad_rd_rsp_lane_valid_i,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     spad_rd_rsp_data_i,
  input  logic                                      spad_rd_rsp_bounds_error_i,

  output logic                                      spad_wr_valid_o,
  input  logic                                      spad_wr_ready_i,
  output kws_npu_abi2_pkg::abi2_buffer_e            spad_wr_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     spad_wr_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                     spad_wr_addr_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     spad_wr_data_o,
  input  logic                                      spad_wr_commit_i,
  input  logic                                      spad_wr_bounds_error_i,

  // Shared typed-parameter and SiLU LUT ports.
  output logic                                      parameter_req_valid_o,
  input  logic                                      parameter_req_ready_i,
  output abi2_runtime_pkg::abi2_param_index_t       parameter_req_index_o,
  input  logic                                      parameter_rsp_valid_i,
  output logic                                      parameter_rsp_ready_o,
  input  kws_npu_abi2_pkg::abi2_parameter_record_raw_t
                                                     parameter_rsp_record_i,
  input  logic                                      parameter_rsp_error_i,

  output logic                                      lut_req_valid_o,
  input  logic                                      lut_req_ready_i,
  output logic [11:0]                               lut_req_addr_o,
  input  logic                                      lut_rsp_valid_i,
  output logic                                      lut_rsp_ready_o,
  input  logic [7:0]                                lut_rsp_data_i,
  input  logic                                      lut_rsp_error_i,

  // Fixed N64/M8/R18/ACC24 Macro-CIM pins.
  output logic                                      macro_cim_en_o,
  output logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0]                                macro_cim_row_addr_o,
  output logic [kws_macro_profile_pkg::XIN_WIDTH-1:0]                              macro_xin_o,
  output logic                                      macro_wsignd_cfg_o,
  output logic [7:0]                                macro_reuse_count_cfg_o,
  input  logic                                      macro_compute_ready_i,
  input  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0]                              macro_acc_out_i,
  input  logic                                      macro_acc_valid_i,
  output logic                                      macro_global_rw_en_o,
  output logic                                      macro_global_rw_mode_o,
  output logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0]                                macro_global_row_addr_o,
  output logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0]                              macro_global_wdata_o,
  output logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0]                               macro_global_bwen_o,
  input  logic                                      macro_global_ready_i,
  input  logic                                      macro_global_done_i,
  input  logic                                      macro_err_valid_i,
  input  logic [3:0]                                macro_err_code_i
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam logic [7:0] DETAIL_ROUTE             = 8'h41;
  localparam logic [7:0] DETAIL_ENGINE_IDENTITY   = 8'h42;
  localparam logic [7:0] DETAIL_ENGINE_COUNT      = 8'h43;
  localparam logic [7:0] DETAIL_COMMIT_IDENTITY   = 8'h44;
  localparam logic [7:0] DETAIL_COMMIT_COUNT      = 8'h45;
  localparam logic [7:0] DETAIL_COMMIT_LAST       = 8'h46;
  localparam logic [7:0] DETAIL_COMMIT_SPAD       = 8'h47;
  localparam logic [7:0] DETAIL_COPY              = 8'h48;
  localparam logic [7:0] DETAIL_NOP_COUNT         = 8'h49;

  typedef enum logic [2:0] {
    ROUTE_NONE,
    ROUTE_NOP,
    ROUTE_NFU,
    ROUTE_CIM,
    ROUTE_COPY,
    ROUTE_ERROR
  } route_e;

  typedef enum logic [2:0] {
    ST_IDLE,
    ST_ACTIVE,
    ST_WAIT_QUIESCENT,
    ST_DRAIN,
    ST_RETIRE
  } state_e;

  state_e state_q;
  route_e route_q;
  route_e incoming_route_c;
  abi2_op_command_t cmd_q;
  abi2_engine_completion_t retire_q;
  abi2_output_count_t committed_count_q;
  logic engine_completion_seen_q;
  logic last_commit_seen_q;
  logic report_after_drain_q;
  logic internal_abort_q;

  logic weight_outstanding_q;
  logic spad_read_outstanding_q;
  logic spad_write_outstanding_q;
  logic parameter_outstanding_q;
  logic lut_outstanding_q;
  logic macro_program_outstanding_q;
  logic macro_compute_outstanding_q;

  logic child_flush_c;
  logic children_quiet_c;
  logic resources_quiet_c;
  logic launch_clean_c;

  logic nfu_cmd_valid;
  logic nfu_cmd_ready;
  logic nfu_packet_valid;
  logic nfu_packet_ready;
  abi2_acc32_packet_t nfu_packet;
  act8_t [SPAD_BANK_COUNT-1:0] nfu_resadd_branch0;
  act8_t [SPAD_BANK_COUNT-1:0] nfu_resadd_branch1;
  act8_t [SPAD_BANK_COUNT-1:0] nfu_resadd_branch2;
  logic nfu_completion_valid;
  logic nfu_completion_ready;
  abi2_engine_completion_t nfu_completion;
  logic nfu_busy;
  logic nfu_weight_req_valid;
  logic nfu_weight_req_ready;
  logic [8:0] nfu_weight_req_row;
  logic nfu_weight_rsp_valid;
  logic nfu_weight_rsp_ready;
  logic nfu_spad_req_valid;
  logic nfu_spad_req_ready;
  abi2_buffer_e nfu_spad_buffer;
  logic [SPAD_BANK_COUNT-1:0] nfu_spad_lanes;
  logic [SPAD_BANK_COUNT-1:0][12:0] nfu_spad_addr;
  logic nfu_spad_rsp_valid;
  logic nfu_spad_rsp_ready;

  logic cim_cmd_valid;
  logic cim_cmd_ready;
  logic cim_packet_valid;
  logic cim_packet_ready;
  abi2_acc32_packet_t cim_packet;
  logic cim_completion_valid;
  logic cim_completion_ready;
  abi2_engine_completion_t cim_completion;
  logic cim_busy;
  logic cim_weight_req_valid;
  logic cim_weight_req_ready;
  logic [8:0] cim_weight_req_row;
  logic cim_weight_rsp_valid;
  logic cim_weight_rsp_ready;
  logic cim_spad_req_valid;
  logic cim_spad_req_ready;
  abi2_buffer_e cim_spad_buffer;
  logic [SPAD_BANK_COUNT-1:0] cim_spad_lanes;
  logic [SPAD_BANK_COUNT-1:0][12:0] cim_spad_addr;
  logic cim_spad_rsp_valid;
  logic cim_spad_rsp_ready;

  logic copy_cmd_valid;
  logic copy_cmd_ready;
  logic copy_done_valid;
  logic copy_done_ready;
  logic copy_done_error;
  logic copy_done_bounds_error;
  logic copy_busy_c;
  logic copy_role_is_b;
  logic copy_spad_req_valid;
  logic copy_spad_req_ready;
  abi2_buffer_e copy_spad_buffer;
  logic [SPAD_BANK_COUNT-1:0] copy_spad_lanes;
  logic [SPAD_BANK_COUNT-1:0][12:0] copy_spad_addr;
  logic copy_spad_rsp_valid;
  logic copy_spad_rsp_ready;
  logic copy_spad_wr_valid;
  logic copy_spad_wr_ready;
  abi2_buffer_e copy_spad_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0] copy_spad_wr_lanes;
  logic [SPAD_BANK_COUNT-1:0][12:0] copy_spad_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0] copy_spad_wr_data;

  logic postop_cmd_valid;
  logic postop_cmd_ready;
  logic postop_acc_valid;
  logic postop_acc_ready;
  abi2_acc32_packet_t postop_acc;
  act8_t [SPAD_BANK_COUNT-1:0] postop_resadd_branch0;
  act8_t [SPAD_BANK_COUNT-1:0] postop_resadd_branch1;
  act8_t [SPAD_BANK_COUNT-1:0] postop_resadd_branch2;
  logic postop_commit_valid;
  logic postop_commit_ready;
  abi2_a8_commit_packet_t postop_commit;
  logic postop_error_valid;
  logic postop_error_ready;
  abi2_runtime_error_t postop_error;
  logic postop_busy;
  logic postop_parameter_req_valid;
  abi2_param_index_t postop_parameter_req_index;
  logic postop_parameter_rsp_ready;
  logic postop_lut_req_valid;
  logic [11:0] postop_lut_req_addr;
  logic postop_lut_rsp_ready;

  logic commit_done_valid;
  logic commit_done_ready;
  logic commit_done_error;
  logic commit_done_last;
  abi2_job_id_t commit_done_job_id;
  abi2_desc_index_t commit_done_op_tag;
  abi2_desc_index_t commit_done_descriptor_index;
  logic [2:0] commit_done_lane_count;
  logic commit_busy;
  logic commit_spad_wr_valid;
  logic commit_spad_wr_ready;
  abi2_buffer_e commit_spad_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0] commit_spad_wr_lanes;
  logic [SPAD_BANK_COUNT-1:0][12:0] commit_spad_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0] commit_spad_wr_data;

  logic selected_completion_valid_c;
  logic selected_completion_ready_c;
  abi2_engine_completion_t selected_completion_c;
  logic selected_engine_busy_c;
  logic completion_identity_ok_c;
  logic commit_identity_ok_c;
  logic [ABI2_OUTPUT_COUNT_WIDTH:0] committed_after_c;
  logic active_failure_c;
  abi2_runtime_error_class_e active_failure_class_c;
  logic [7:0] active_failure_detail_c;
  logic quiet_gap_restore_request;
  logic nfu_quiet_gap_restore_ready;

  always_comb begin
    unique case (cmd_i.descriptor.opcode)
      ABI2_OPCODE_NOP:
        incoming_route_c = (cmd_i.descriptor.engine == ABI2_ENGINE_CTRL) ?
                           ROUTE_NOP : ROUTE_ERROR;
      ABI2_OPCODE_COPY:
        incoming_route_c = (cmd_i.descriptor.engine == ABI2_ENGINE_NFU) ?
                           ROUTE_COPY : ROUTE_ERROR;
      ABI2_OPCODE_CONV2D,
      ABI2_OPCODE_PWCONV,
      ABI2_OPCODE_FC:
        incoming_route_c = (cmd_i.descriptor.engine == ABI2_ENGINE_CIM) ?
                           ROUTE_CIM : ROUTE_ERROR;
      ABI2_OPCODE_DWCONV,
      ABI2_OPCODE_AVGPOOL_H,
      ABI2_OPCODE_GAP_W,
      ABI2_OPCODE_RESADD:
        incoming_route_c = (cmd_i.descriptor.engine == ABI2_ENGINE_NFU) ?
                           ROUTE_NFU : ROUTE_ERROR;
      default: incoming_route_c = ROUTE_ERROR;
    endcase
  end

  assign child_flush_c = flush_i || abort_i || internal_abort_q;
  assign resources_quiet_c = !weight_outstanding_q &&
      !spad_read_outstanding_q && !spad_write_outstanding_q &&
      !parameter_outstanding_q && !lut_outstanding_q &&
      !macro_program_outstanding_q && !macro_compute_outstanding_q;
  assign children_quiet_c = !nfu_busy && !cim_busy && !copy_busy_c &&
                            !postop_busy && !commit_busy;
  assign launch_clean_c = children_quiet_c && resources_quiet_c;
  assign quiet_gap_restore_request = STREAM_SUPPORT && QUIET_RESTORE_SUPPORT &&
      quiet_gap_restore_valid_i;
  assign quiet_gap_restore_ready_o = STREAM_SUPPORT && QUIET_RESTORE_SUPPORT &&
      quiescent_o && !child_flush_c && nfu_quiet_gap_restore_ready;

  always_comb begin
    cmd_ready_o = 1'b0;
    if (rst_ni && !flush_i && !abort_i && (state_q == ST_IDLE) &&
        launch_clean_c && !quiet_gap_restore_request) begin
      unique case (incoming_route_c)
        ROUTE_NFU:  cmd_ready_o = nfu_cmd_ready && postop_cmd_ready;
        ROUTE_CIM:  cmd_ready_o = cim_cmd_ready && postop_cmd_ready;
        ROUTE_COPY: cmd_ready_o = copy_cmd_ready;
        ROUTE_NOP,
        ROUTE_ERROR: cmd_ready_o = 1'b1;
        default: cmd_ready_o = 1'b0;
      endcase
    end
  end

  // Cross-qualification guarantees that a compute command can never be
  // accepted by only one half of the engine/post-op pair.
  assign nfu_cmd_valid = cmd_valid_i && cmd_ready_o &&
                         (incoming_route_c == ROUTE_NFU);
  assign cim_cmd_valid = cmd_valid_i && cmd_ready_o &&
                         (incoming_route_c == ROUTE_CIM);
  assign copy_cmd_valid = cmd_valid_i && cmd_ready_o &&
                          (incoming_route_c == ROUTE_COPY);
  assign postop_cmd_valid = cmd_valid_i && cmd_ready_o &&
      ((incoming_route_c == ROUTE_NFU) ||
       (incoming_route_c == ROUTE_CIM));

  assign selected_completion_valid_c =
      ((route_q == ROUTE_NFU) && nfu_completion_valid) ||
      ((route_q == ROUTE_CIM) && cim_completion_valid);
  assign selected_completion_c = (route_q == ROUTE_CIM) ?
                                  cim_completion : nfu_completion;
  assign selected_completion_ready_c = (state_q == ST_ACTIVE) &&
                                        !engine_completion_seen_q;
  assign nfu_completion_ready = selected_completion_ready_c &&
                                (route_q == ROUTE_NFU);
  assign cim_completion_ready = selected_completion_ready_c &&
                                (route_q == ROUTE_CIM);
  assign selected_engine_busy_c = (route_q == ROUTE_CIM) ? cim_busy :
                                  (route_q == ROUTE_NFU) ? nfu_busy : 1'b0;

  always_comb begin
    postop_acc_valid = 1'b0;
    postop_acc = '0;
    postop_resadd_branch0 = '0;
    postop_resadd_branch1 = '0;
    postop_resadd_branch2 = '0;
    nfu_packet_ready = 1'b0;
    cim_packet_ready = 1'b0;
    if (state_q == ST_ACTIVE) begin
      if (route_q == ROUTE_NFU) begin
        postop_acc_valid = nfu_packet_valid;
        postop_acc = nfu_packet;
        postop_resadd_branch0 = nfu_resadd_branch0;
        postop_resadd_branch1 = nfu_resadd_branch1;
        postop_resadd_branch2 = nfu_resadd_branch2;
        nfu_packet_ready = postop_acc_ready;
      end else if (route_q == ROUTE_CIM) begin
        postop_acc_valid = cim_packet_valid;
        postop_acc = cim_packet;
        cim_packet_ready = postop_acc_ready;
      end
    end
  end

  assign postop_error_ready = (state_q == ST_ACTIVE);
  assign commit_done_ready = (state_q == ST_ACTIVE);
  assign copy_done_ready = (state_q == ST_ACTIVE) &&
                           (route_q == ROUTE_COPY);

  assign completion_identity_ok_c =
      (selected_completion_c.job_id == cmd_q.job_id) &&
      (selected_completion_c.op_tag == cmd_q.op_tag) &&
      (selected_completion_c.descriptor_index == cmd_q.descriptor_index);
  assign commit_identity_ok_c =
      (commit_done_job_id == cmd_q.job_id) &&
      (commit_done_op_tag == cmd_q.op_tag) &&
      (commit_done_descriptor_index == cmd_q.descriptor_index);
  assign committed_after_c = {1'b0, committed_count_q} +
                             commit_done_lane_count;

  // Synchronous fault priority is deterministic.  A post-op error is closest
  // to the arithmetic source, followed by the engine and committed-SPAD
  // boundaries.  Any fault flushes all children and drains accepted memory
  // transactions before its completion is exposed.
  always_comb begin
    active_failure_c = 1'b0;
    active_failure_class_c = ABI2_RUNTIME_ERROR_PROTOCOL;
    active_failure_detail_c = DETAIL_ROUTE;
    if ((state_q == ST_ACTIVE) && postop_error_valid &&
        postop_error_ready) begin
      active_failure_c = 1'b1;
      active_failure_class_c = postop_error.error_class;
      active_failure_detail_c = postop_error.detail;
    end else if ((state_q == ST_ACTIVE) &&
                 selected_completion_valid_c &&
                 selected_completion_ready_c) begin
      if (!completion_identity_ok_c) begin
        active_failure_c = 1'b1;
        active_failure_class_c = ABI2_RUNTIME_ERROR_PROTOCOL;
        active_failure_detail_c = DETAIL_ENGINE_IDENTITY;
      end else if (selected_completion_c.error_class !=
                   ABI2_RUNTIME_ERROR_NONE) begin
        active_failure_c = 1'b1;
        active_failure_class_c = selected_completion_c.error_class;
        active_failure_detail_c = selected_completion_c.error_detail;
      end else if (selected_completion_c.produced_count !=
                   cmd_q.descriptor.expected_output_count) begin
        active_failure_c = 1'b1;
        active_failure_class_c = ABI2_RUNTIME_ERROR_PROTOCOL;
        active_failure_detail_c = DETAIL_ENGINE_COUNT;
      end
    end else if ((state_q == ST_ACTIVE) && commit_done_valid &&
                 commit_done_ready) begin
      if (!commit_identity_ok_c) begin
        active_failure_c = 1'b1;
        active_failure_class_c = ABI2_RUNTIME_ERROR_PROTOCOL;
        active_failure_detail_c = DETAIL_COMMIT_IDENTITY;
      end else if (commit_done_error) begin
        active_failure_c = 1'b1;
        active_failure_class_c = ABI2_RUNTIME_ERROR_SPAD_BOUNDS;
        active_failure_detail_c = DETAIL_COMMIT_SPAD;
      end else if ((commit_done_lane_count == 0) ||
                   (committed_after_c >
                    cmd_q.descriptor.expected_output_count)) begin
        active_failure_c = 1'b1;
        active_failure_class_c = ABI2_RUNTIME_ERROR_PROTOCOL;
        active_failure_detail_c = DETAIL_COMMIT_COUNT;
      end else if (last_commit_seen_q ||
                   (commit_done_last !=
                    (committed_after_c ==
                     cmd_q.descriptor.expected_output_count))) begin
        active_failure_c = 1'b1;
        active_failure_class_c = ABI2_RUNTIME_ERROR_PROTOCOL;
        active_failure_detail_c = DETAIL_COMMIT_LAST;
      end
    end else if ((state_q == ST_ACTIVE) &&
                 (route_q == ROUTE_COPY) && copy_done_valid &&
                 copy_done_ready && copy_done_error) begin
      active_failure_c = 1'b1;
      active_failure_class_c = copy_done_bounds_error ?
          ABI2_RUNTIME_ERROR_SPAD_BOUNDS : ABI2_RUNTIME_ERROR_PROTOCOL;
      active_failure_detail_c = DETAIL_COPY;
    end
  end

  // Unified weight request/response mux plus drain override.  The override is
  // only used after the selected child has returned idle; a CIM abort state
  // that still needs the response retains ownership through its ready output.
  always_comb begin
    weight_req_valid_o = 1'b0;
    weight_req_row_o = '0;
    nfu_weight_req_ready = 1'b0;
    cim_weight_req_ready = 1'b0;
    nfu_weight_rsp_valid = 1'b0;
    cim_weight_rsp_valid = 1'b0;
    weight_rsp_ready_o = 1'b0;
    if (route_q == ROUTE_NFU) begin
      weight_req_valid_o = nfu_weight_req_valid;
      weight_req_row_o = nfu_weight_req_row;
      nfu_weight_req_ready = weight_req_ready_i;
      nfu_weight_rsp_valid = weight_rsp_valid_i;
      weight_rsp_ready_o = nfu_weight_rsp_ready ||
          ((state_q == ST_DRAIN) && weight_outstanding_q && !nfu_busy);
    end else if (route_q == ROUTE_CIM) begin
      weight_req_valid_o = cim_weight_req_valid;
      weight_req_row_o = cim_weight_req_row;
      cim_weight_req_ready = weight_req_ready_i;
      cim_weight_rsp_valid = weight_rsp_valid_i;
      weight_rsp_ready_o = cim_weight_rsp_ready ||
          ((state_q == ST_DRAIN) && weight_outstanding_q && !cim_busy);
    end else if ((state_q == ST_DRAIN) && weight_outstanding_q) begin
      weight_rsp_ready_o = 1'b1;
    end
  end

  // Unified SPAD read mux.
  always_comb begin
    spad_src_role_is_b_o = cmd_q.src_role_is_b;
    spad_rd_req_valid_o = 1'b0;
    spad_rd_buffer_o = ABI2_BUFFER_ACT_SRC;
    spad_rd_lane_valid_o = '0;
    spad_rd_addr_o = '0;
    nfu_spad_req_ready = 1'b0;
    cim_spad_req_ready = 1'b0;
    copy_spad_req_ready = 1'b0;
    nfu_spad_rsp_valid = 1'b0;
    cim_spad_rsp_valid = 1'b0;
    copy_spad_rsp_valid = 1'b0;
    spad_rd_rsp_ready_o = 1'b0;
    unique case (route_q)
      ROUTE_NFU: begin
        spad_rd_req_valid_o = nfu_spad_req_valid;
        spad_rd_buffer_o = nfu_spad_buffer;
        spad_rd_lane_valid_o = nfu_spad_lanes;
        spad_rd_addr_o = nfu_spad_addr;
        nfu_spad_req_ready = spad_rd_req_ready_i;
        nfu_spad_rsp_valid = spad_rd_rsp_valid_i;
        spad_rd_rsp_ready_o = nfu_spad_rsp_ready ||
            ((state_q == ST_DRAIN) && spad_read_outstanding_q && !nfu_busy);
      end
      ROUTE_CIM: begin
        spad_rd_req_valid_o = cim_spad_req_valid;
        spad_rd_buffer_o = cim_spad_buffer;
        spad_rd_lane_valid_o = cim_spad_lanes;
        spad_rd_addr_o = cim_spad_addr;
        cim_spad_req_ready = spad_rd_req_ready_i;
        cim_spad_rsp_valid = spad_rd_rsp_valid_i;
        spad_rd_rsp_ready_o = cim_spad_rsp_ready ||
            ((state_q == ST_DRAIN) && spad_read_outstanding_q && !cim_busy);
      end
      ROUTE_COPY: begin
        spad_src_role_is_b_o = copy_role_is_b;
        spad_rd_req_valid_o = copy_spad_req_valid;
        spad_rd_buffer_o = copy_spad_buffer;
        spad_rd_lane_valid_o = copy_spad_lanes;
        spad_rd_addr_o = copy_spad_addr;
        copy_spad_req_ready = spad_rd_req_ready_i;
        copy_spad_rsp_valid = spad_rd_rsp_valid_i;
        spad_rd_rsp_ready_o = copy_spad_rsp_ready ||
            ((state_q == ST_DRAIN) && spad_read_outstanding_q &&
             !copy_busy_c);
      end
      default: begin
        if ((state_q == ST_DRAIN) && spad_read_outstanding_q)
          spad_rd_rsp_ready_o = 1'b1;
      end
    endcase
  end

  // COPY writes directly; all arithmetic writes pass through the explicit
  // post-op commit adapter.
  always_comb begin
    spad_wr_valid_o = 1'b0;
    spad_wr_buffer_o = ABI2_BUFFER_ACT_DST;
    spad_wr_lane_valid_o = '0;
    spad_wr_addr_o = '0;
    spad_wr_data_o = '0;
    copy_spad_wr_ready = 1'b0;
    commit_spad_wr_ready = 1'b0;
    if (route_q == ROUTE_COPY) begin
      spad_wr_valid_o = copy_spad_wr_valid;
      spad_wr_buffer_o = copy_spad_wr_buffer;
      spad_wr_lane_valid_o = copy_spad_wr_lanes;
      spad_wr_addr_o = copy_spad_wr_addr;
      spad_wr_data_o = copy_spad_wr_data;
      copy_spad_wr_ready = spad_wr_ready_i;
    end else if ((route_q == ROUTE_NFU) || (route_q == ROUTE_CIM)) begin
      spad_wr_valid_o = commit_spad_wr_valid;
      spad_wr_buffer_o = commit_spad_wr_buffer;
      spad_wr_lane_valid_o = commit_spad_wr_lanes;
      spad_wr_addr_o = commit_spad_wr_addr;
      spad_wr_data_o = commit_spad_wr_data;
      commit_spad_wr_ready = spad_wr_ready_i;
    end
  end

  assign parameter_req_valid_o = postop_parameter_req_valid;
  assign parameter_req_index_o = postop_parameter_req_index;
  assign parameter_rsp_ready_o = postop_parameter_rsp_ready ||
      ((state_q == ST_DRAIN) && parameter_outstanding_q && !postop_busy);
  assign lut_req_valid_o = postop_lut_req_valid;
  assign lut_req_addr_o = postop_lut_req_addr;
  assign lut_rsp_ready_o = postop_lut_rsp_ready ||
      ((state_q == ST_DRAIN) && lut_outstanding_q && !postop_busy);

  assign retire_valid_o = rst_ni && !flush_i && !abort_i &&
                          (state_q == ST_RETIRE);
  assign retire_o = retire_q;
  assign quiescent_o = rst_ni && !flush_i && !abort_i &&
                       (state_q == ST_IDLE) && launch_clean_c;
  assign busy_o = (state_q != ST_IDLE) || !launch_clean_c;

  abi2_nfu_engine #(
    .STREAM_SUPPORT(STREAM_SUPPORT),
    .QUIET_RESTORE_SUPPORT(QUIET_RESTORE_SUPPORT)
  ) u_nfu (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(child_flush_c),
    .hard_flush_i(flush_i),
    .cmd_valid_i(nfu_cmd_valid), .cmd_ready_o(nfu_cmd_ready), .cmd_i(cmd_i),
    .stream_context_i(stream_context_i),
    .quiet_gap_restore_valid_i(quiet_gap_restore_request && quiescent_o && !child_flush_c),
    .quiet_gap_restore_ready_o(nfu_quiet_gap_restore_ready),
    .quiet_gap_restore_sum_i(quiet_gap_restore_sum_i),
    .quiet_gap_restore_generation_i(quiet_gap_restore_generation_i),
    .packet_valid_o(nfu_packet_valid), .packet_ready_i(nfu_packet_ready),
    .packet_o(nfu_packet), .resadd_branch0_o(nfu_resadd_branch0),
    .resadd_branch1_o(nfu_resadd_branch1),
    .resadd_branch2_o(nfu_resadd_branch2),
    .completion_valid_o(nfu_completion_valid),
    .completion_ready_i(nfu_completion_ready), .completion_o(nfu_completion),
    .busy_o(nfu_busy), .weight_req_valid_o(nfu_weight_req_valid),
    .weight_req_ready_i(nfu_weight_req_ready),
    .weight_req_row_o(nfu_weight_req_row),
    .weight_rsp_valid_i(nfu_weight_rsp_valid),
    .weight_rsp_ready_o(nfu_weight_rsp_ready),
    .weight_rsp_data_i(weight_rsp_data_i),
    .weight_rsp_error_i(weight_rsp_error_i),
    .spad_rd_req_valid_o(nfu_spad_req_valid),
    .spad_rd_req_ready_i(nfu_spad_req_ready),
    .spad_rd_buffer_o(nfu_spad_buffer),
    .spad_rd_lane_valid_o(nfu_spad_lanes), .spad_rd_addr_o(nfu_spad_addr),
    .spad_rd_rsp_valid_i(nfu_spad_rsp_valid),
    .spad_rd_rsp_ready_o(nfu_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i(spad_rd_rsp_lane_valid_i),
    .spad_rd_rsp_data_i(spad_rd_rsp_data_i),
    .spad_rd_rsp_bounds_error_i(spad_rd_rsp_bounds_error_i)
  );

  abi2_cim_dense_engine #(
    .STREAM_SUPPORT(STREAM_SUPPORT),
    .K_PRUNE_PROG(K_PRUNE_PROG)
  ) u_cim (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(child_flush_c),
    .hard_flush_i(flush_i),
    .cmd_valid_i(cim_cmd_valid), .cmd_ready_o(cim_cmd_ready), .cmd_i(cmd_i),
    .stream_context_i(stream_context_i),
    .packet_valid_o(cim_packet_valid), .packet_ready_i(cim_packet_ready),
    .packet_o(cim_packet), .completion_valid_o(cim_completion_valid),
    .completion_ready_i(cim_completion_ready), .completion_o(cim_completion),
    .busy_o(cim_busy), .macro_program_count_o(macro_program_count_o),
    .macro_compute_count_o(macro_compute_count_o),
    .weight_req_valid_o(cim_weight_req_valid),
    .weight_req_ready_i(cim_weight_req_ready),
    .weight_req_row_o(cim_weight_req_row),
    .weight_rsp_valid_i(cim_weight_rsp_valid),
    .weight_rsp_ready_o(cim_weight_rsp_ready),
    .weight_rsp_data_i(weight_rsp_data_i),
    .weight_rsp_error_i(weight_rsp_error_i),
    .spad_rd_req_valid_o(cim_spad_req_valid),
    .spad_rd_req_ready_i(cim_spad_req_ready),
    .spad_rd_buffer_o(cim_spad_buffer),
    .spad_rd_lane_valid_o(cim_spad_lanes), .spad_rd_addr_o(cim_spad_addr),
    .spad_rd_rsp_valid_i(cim_spad_rsp_valid),
    .spad_rd_rsp_ready_o(cim_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i(spad_rd_rsp_lane_valid_i),
    .spad_rd_rsp_data_i(spad_rd_rsp_data_i),
    .spad_rd_rsp_bounds_error_i(spad_rd_rsp_bounds_error_i),
    .macro_cim_en_o(macro_cim_en_o),
    .macro_cim_row_addr_o(macro_cim_row_addr_o), .macro_xin_o(macro_xin_o),
    .macro_wsignd_cfg_o(macro_wsignd_cfg_o),
    .macro_reuse_count_cfg_o(macro_reuse_count_cfg_o),
    .macro_compute_ready_i(macro_compute_ready_i),
    .macro_acc_out_i(macro_acc_out_i),
    .macro_acc_valid_i(macro_acc_valid_i),
    .macro_global_rw_en_o(macro_global_rw_en_o),
    .macro_global_rw_mode_o(macro_global_rw_mode_o),
    .macro_global_row_addr_o(macro_global_row_addr_o),
    .macro_global_wdata_o(macro_global_wdata_o),
    .macro_global_bwen_o(macro_global_bwen_o),
    .macro_global_ready_i(macro_global_ready_i),
    .macro_global_done_i(macro_global_done_i),
    .macro_err_valid_i(macro_err_valid_i),
    .macro_err_code_i(macro_err_code_i)
  );

  abi2_copy_engine u_copy (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(child_flush_c),
    .cmd_valid_i(copy_cmd_valid), .cmd_ready_o(copy_cmd_ready),
    .cmd_src_role_is_b_i(cmd_i.src_role_is_b),
    .cmd_src_sel_i(cmd_i.descriptor.src_sel),
    .cmd_dst_sel_i(cmd_i.descriptor.dst_sel),
    .cmd_src_base_i(cmd_i.descriptor.src_base),
    .cmd_dst_base_i(cmd_i.descriptor.dst_base),
    .cmd_width_i(cmd_i.descriptor.width),
    .cmd_height_i(cmd_i.descriptor.hout),
    .cmd_channels_i(cmd_i.descriptor.cout),
    .done_valid_o(copy_done_valid), .done_ready_i(copy_done_ready),
    .done_error_o(copy_done_error),
    .done_bounds_error_o(copy_done_bounds_error),
    .spad_src_role_is_b_o(copy_role_is_b),
    .spad_rd_req_valid_o(copy_spad_req_valid),
    .spad_rd_req_ready_i(copy_spad_req_ready),
    .spad_rd_buffer_o(copy_spad_buffer),
    .spad_rd_lane_valid_o(copy_spad_lanes),
    .spad_rd_addr_o(copy_spad_addr),
    .spad_rd_rsp_valid_i(copy_spad_rsp_valid),
    .spad_rd_rsp_ready_o(copy_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i(spad_rd_rsp_lane_valid_i),
    .spad_rd_rsp_data_i(spad_rd_rsp_data_i),
    .spad_rd_rsp_bounds_error_i(spad_rd_rsp_bounds_error_i),
    .spad_wr_valid_o(copy_spad_wr_valid),
    .spad_wr_ready_i(copy_spad_wr_ready),
    .spad_wr_buffer_o(copy_spad_wr_buffer),
    .spad_wr_lane_valid_o(copy_spad_wr_lanes),
    .spad_wr_addr_o(copy_spad_wr_addr), .spad_wr_data_o(copy_spad_wr_data),
    .spad_wr_commit_i(spad_wr_commit_i),
    .spad_wr_bounds_error_i(spad_wr_bounds_error_i)
  );
  assign copy_busy_c = !copy_cmd_ready || copy_done_valid;

  abi2_shared_postop u_postop (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(child_flush_c),
    .hard_flush_i(flush_i),
    .cmd_valid_i(postop_cmd_valid), .cmd_ready_o(postop_cmd_ready),
    .cmd_i(cmd_i), .acc_valid_i(postop_acc_valid),
    .acc_ready_o(postop_acc_ready), .acc_i(postop_acc),
    .resadd_branch0_i(postop_resadd_branch0),
    .resadd_branch1_i(postop_resadd_branch1),
    .resadd_branch2_i(postop_resadd_branch2),
    .parameter_req_valid_o(postop_parameter_req_valid),
    .parameter_req_ready_i(parameter_req_ready_i),
    .parameter_req_index_o(postop_parameter_req_index),
    .parameter_rsp_valid_i(parameter_rsp_valid_i),
    .parameter_rsp_ready_o(postop_parameter_rsp_ready),
    .parameter_rsp_record_i(parameter_rsp_record_i),
    .parameter_rsp_error_i(parameter_rsp_error_i),
    .lut_req_valid_o(postop_lut_req_valid),
    .lut_req_ready_i(lut_req_ready_i),
    .lut_req_addr_o(postop_lut_req_addr),
    .lut_rsp_valid_i(lut_rsp_valid_i),
    .lut_rsp_ready_o(postop_lut_rsp_ready),
    .lut_rsp_data_i(lut_rsp_data_i), .lut_rsp_error_i(lut_rsp_error_i),
    .commit_valid_o(postop_commit_valid),
    .commit_ready_i(postop_commit_ready), .commit_o(postop_commit),
    .error_valid_o(postop_error_valid), .error_ready_i(postop_error_ready),
    .error_o(postop_error), .saturation_count_o(saturation_count_o),
    .busy_o(postop_busy)
  );

  abi2_spad_commit u_commit (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(child_flush_c),
    .destination_buffer_i(cmd_q.descriptor.dst_sel),
    .packet_valid_i(postop_commit_valid),
    .packet_ready_o(postop_commit_ready), .packet_i(postop_commit),
    .spad_wr_valid_o(commit_spad_wr_valid),
    .spad_wr_ready_i(commit_spad_wr_ready),
    .spad_wr_buffer_o(commit_spad_wr_buffer),
    .spad_wr_lane_valid_o(commit_spad_wr_lanes),
    .spad_wr_addr_o(commit_spad_wr_addr),
    .spad_wr_data_o(commit_spad_wr_data),
    .spad_wr_commit_i(spad_wr_commit_i),
    .spad_wr_bounds_error_i(spad_wr_bounds_error_i),
    .done_valid_o(commit_done_valid), .done_ready_i(commit_done_ready),
    .done_error_o(commit_done_error), .done_last_o(commit_done_last),
    .done_job_id_o(commit_done_job_id), .done_op_tag_o(commit_done_op_tag),
    .done_descriptor_index_o(commit_done_descriptor_index),
    .done_lane_count_o(commit_done_lane_count), .busy_o(commit_busy)
  );

  // Track transactions at the external boundary.  This is intentionally
  // independent of child FSM state: NFU and COPY return idle on flush, while
  // an already accepted SRAM response still has to be consumed by the fabric.
  always_ff @(posedge clk_i or negedge rst_ni) begin : p_outstanding
    if (!rst_ni) begin
      weight_outstanding_q <= 1'b0;
      spad_read_outstanding_q <= 1'b0;
      spad_write_outstanding_q <= 1'b0;
      parameter_outstanding_q <= 1'b0;
      lut_outstanding_q <= 1'b0;
      macro_program_outstanding_q <= 1'b0;
      macro_compute_outstanding_q <= 1'b0;
    end else if (flush_i) begin
      // Hard recovery shares a cancellation domain with the external SRAM
      // services.  Their held responses disappear, so retaining these bits
      // would create a permanent false drain dependency.
      weight_outstanding_q <= 1'b0;
      spad_read_outstanding_q <= 1'b0;
      spad_write_outstanding_q <= 1'b0;
      parameter_outstanding_q <= 1'b0;
      lut_outstanding_q <= 1'b0;
      macro_program_outstanding_q <= 1'b0;
      macro_compute_outstanding_q <= 1'b0;
    end else begin
      if (weight_rsp_valid_i && weight_rsp_ready_o)
        weight_outstanding_q <= 1'b0;
      if (weight_req_valid_o && weight_req_ready_i)
        weight_outstanding_q <= 1'b1;

      if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o)
        spad_read_outstanding_q <= 1'b0;
      if (spad_rd_req_valid_o && spad_rd_req_ready_i)
        spad_read_outstanding_q <= 1'b1;

      if (spad_wr_commit_i || spad_wr_bounds_error_i)
        spad_write_outstanding_q <= 1'b0;
      if (spad_wr_valid_o && spad_wr_ready_i)
        spad_write_outstanding_q <= 1'b1;

      if (parameter_rsp_valid_i && parameter_rsp_ready_o)
        parameter_outstanding_q <= 1'b0;
      if (parameter_req_valid_o && parameter_req_ready_i)
        parameter_outstanding_q <= 1'b1;

      if (lut_rsp_valid_i && lut_rsp_ready_o)
        lut_outstanding_q <= 1'b0;
      if (lut_req_valid_o && lut_req_ready_i)
        lut_outstanding_q <= 1'b1;

      if (macro_global_done_i || macro_err_valid_i)
        macro_program_outstanding_q <= 1'b0;
      else if (macro_global_rw_en_o)
        macro_program_outstanding_q <= 1'b1;

      if (macro_acc_valid_i || macro_err_valid_i)
        macro_compute_outstanding_q <= 1'b0;
      else if (macro_cim_en_o)
        macro_compute_outstanding_q <= 1'b1;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_control
    if (!rst_ni) begin
      state_q <= ST_IDLE;
      route_q <= ROUTE_NONE;
      cmd_q <= '0;
      retire_q <= '0;
      committed_count_q <= '0;
      engine_completion_seen_q <= 1'b0;
      last_commit_seen_q <= 1'b0;
      report_after_drain_q <= 1'b0;
      internal_abort_q <= 1'b0;
    end else begin
      internal_abort_q <= 1'b0;
      if (flush_i) begin
        // System-wide hard cancel: memory/SPAD responses are cancelled in the
        // same domain and p_outstanding clears their ownership bits.
        state_q <= ST_IDLE;
        route_q <= ROUTE_NONE;
        committed_count_q <= '0;
        engine_completion_seen_q <= 1'b0;
        last_commit_seen_q <= 1'b0;
        report_after_drain_q <= 1'b0;
        retire_q <= '0;
      end else if (abort_i) begin
        // Core-local soft abort: keep route_q so the accepted external
        // response still has an owner while all children enter their abort
        // states.  No sequencer retirement is generated for controller abort.
        state_q <= ST_DRAIN;
        committed_count_q <= '0;
        engine_completion_seen_q <= 1'b0;
        last_commit_seen_q <= 1'b0;
        report_after_drain_q <= 1'b0;
        retire_q <= '0;
      end else begin
        unique case (state_q)
          ST_IDLE: begin
            route_q <= ROUTE_NONE;
            if (cmd_valid_i && cmd_ready_o) begin
              cmd_q <= cmd_i;
              route_q <= incoming_route_c;
              committed_count_q <= '0;
              engine_completion_seen_q <= 1'b0;
              last_commit_seen_q <= 1'b0;
              report_after_drain_q <= 1'b0;
              retire_q.job_id <= cmd_i.job_id;
              retire_q.op_tag <= cmd_i.op_tag;
              retire_q.descriptor_index <= cmd_i.descriptor_index;
              retire_q.produced_count <= '0;
              if (incoming_route_c == ROUTE_ERROR) begin
                retire_q.error_class <= ABI2_RUNTIME_ERROR_DISPATCH;
                retire_q.error_detail <= DETAIL_ROUTE;
                state_q <= ST_WAIT_QUIESCENT;
              end else if (incoming_route_c == ROUTE_NOP) begin
                retire_q.error_class <=
                    (cmd_i.descriptor.expected_output_count == 0) ?
                    ABI2_RUNTIME_ERROR_NONE : ABI2_RUNTIME_ERROR_PROTOCOL;
                retire_q.error_detail <=
                    (cmd_i.descriptor.expected_output_count == 0) ?
                    8'h00 : DETAIL_NOP_COUNT;
                state_q <= ST_WAIT_QUIESCENT;
              end else begin
                retire_q.error_class <= ABI2_RUNTIME_ERROR_NONE;
                retire_q.error_detail <= '0;
                state_q <= ST_ACTIVE;
              end
            end
          end

          ST_ACTIVE: begin
            if (active_failure_c) begin
              retire_q.job_id <= cmd_q.job_id;
              retire_q.op_tag <= cmd_q.op_tag;
              retire_q.descriptor_index <= cmd_q.descriptor_index;
              retire_q.error_class <= active_failure_class_c;
              retire_q.error_detail <= active_failure_detail_c;
              retire_q.produced_count <= committed_count_q;
              report_after_drain_q <= 1'b1;
              internal_abort_q <= 1'b1;
              state_q <= ST_DRAIN;
            end else begin
              if (selected_completion_valid_c &&
                  selected_completion_ready_c) begin
                retire_q <= selected_completion_c;
                engine_completion_seen_q <= 1'b1;
              end
              if (commit_done_valid && commit_done_ready) begin
                committed_count_q <= committed_after_c[ABI2_OUTPUT_COUNT_WIDTH-1:0];
                if (commit_done_last)
                  last_commit_seen_q <= 1'b1;
              end
              if ((route_q == ROUTE_COPY) && copy_done_valid &&
                  copy_done_ready) begin
                retire_q.job_id <= cmd_q.job_id;
                retire_q.op_tag <= cmd_q.op_tag;
                retire_q.descriptor_index <= cmd_q.descriptor_index;
                retire_q.error_class <= ABI2_RUNTIME_ERROR_NONE;
                retire_q.error_detail <= 8'h00;
                retire_q.produced_count <=
                    cmd_q.descriptor.expected_output_count;
                state_q <= ST_WAIT_QUIESCENT;
              end else if (((route_q == ROUTE_NFU) ||
                            (route_q == ROUTE_CIM)) &&
                           engine_completion_seen_q &&
                           last_commit_seen_q) begin
                state_q <= ST_WAIT_QUIESCENT;
              end
            end
          end

          ST_WAIT_QUIESCENT: begin
            if (children_quiet_c && resources_quiet_c)
              state_q <= ST_RETIRE;
          end

          ST_DRAIN: begin
            if (children_quiet_c && resources_quiet_c) begin
              state_q <= report_after_drain_q ? ST_RETIRE : ST_IDLE;
              if (!report_after_drain_q)
                route_q <= ROUTE_NONE;
            end
          end

          ST_RETIRE: begin
            if (retire_valid_o && retire_ready_i) begin
              state_q <= ST_IDLE;
              route_q <= ROUTE_NONE;
              report_after_drain_q <= 1'b0;
            end
          end

          default: begin
            retire_q.job_id <= cmd_q.job_id;
            retire_q.op_tag <= cmd_q.op_tag;
            retire_q.descriptor_index <= cmd_q.descriptor_index;
            retire_q.error_class <= ABI2_RUNTIME_ERROR_INTERNAL;
            retire_q.error_detail <= DETAIL_ROUTE;
            retire_q.produced_count <= committed_count_q;
            report_after_drain_q <= 1'b1;
            internal_abort_q <= 1'b1;
            state_q <= ST_DRAIN;
          end
        endcase
      end
    end
  end
endmodule
