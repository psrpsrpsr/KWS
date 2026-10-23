`timescale 1ns/1ps

// Top-level control FSM for the fixed-profile ABI2/W8A8 KWS job.
//
// The controller does not instantiate datapath blocks.  Each child stage has
// a decoupled command and result handshake so integration can insert arbiters
// without changing the architectural ordering:
//
//   snapshot -> whole-program preflight -> input load -> 69-op execution
//            -> 12-logit output write -> sticky completion/IRQ
//
// A soft abort emits one child flush pulse, waits until every child command
// port is idle again, and then reports ABORTED.  The output stage is the one
// exception: once selected, soft abort is deferred until its complete two-beat
// framed transfer retires, so an external sink can never observe a half frame
// without LAST.  flush_i is the hard recovery path: it cancels the job and any
// held completion without reporting a result.
// Configuration publication and model loading are allowed only while the FSM
// and all child stages are idle.  They are also blocked combinationally in the
// cycle that a START is accepted, making the metadata snapshot atomic.
module abi2_kws_job_controller (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,
  input  logic                                      soft_abort_i,

  input  logic                                      start_valid_i,
  output logic                                      start_ready_o,
  input  abi2_runtime_pkg::abi2_job_id_t            start_job_id_i,
  input  logic                                      start_active_program_valid_i,
  input  logic                                      start_descriptor_bank_i,
  input  logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     start_descriptor_count_i,
  input  logic [31:0]                               start_program_generation_i,
  input  logic [31:0]                               start_program_id_i,
  input  logic [31:0]                               start_model_id_i,
  input  logic [7:0]                                start_numeric_profile_i,
  input  logic                                      start_model_image_valid_i,
  input  logic [11:0]                               start_parameter_used_records_i,
  input  logic [12:0]                               start_lut_used_bytes_i,

  output logic                                      busy_o,
  output logic [3:0]                                phase_o,
  output logic                                      descriptor_commit_allow_o,
  output logic                                      active_switch_allow_o,
  output logic                                      model_load_locked_o,
  output logic                                      child_flush_o,

  // Frozen job metadata.  These outputs remain unchanged through completion
  // backpressure and are replaced only by the next accepted START.
  output abi2_runtime_pkg::abi2_job_id_t            job_id_o,
  output logic                                      job_descriptor_bank_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     job_descriptor_count_o,
  output logic [31:0]                               job_program_generation_o,
  output logic [31:0]                               job_program_id_o,
  output logic [31:0]                               job_model_id_o,
  output logic [7:0]                                job_numeric_profile_o,
  output logic [11:0]                               job_parameter_used_records_o,
  output logic [12:0]                               job_lut_used_bytes_o,

  // Whole-program preflight command/result.
  output logic                                      preflight_start_valid_o,
  input  logic                                      preflight_start_ready_i,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     preflight_descriptor_count_o,
  output logic [11:0]                               preflight_parameter_used_records_o,
  output logic [12:0]                               preflight_lut_used_bytes_o,
  input  logic                                      preflight_result_valid_i,
  output logic                                      preflight_result_ready_o,
  input  logic                                      preflight_result_approved_i,
  input  abi2_runtime_pkg::abi2_runtime_error_t     preflight_result_error_i,

  // Fixed W101 x H40 x C1 A8 input-loader command/result.
  output logic                                      input_start_valid_o,
  input  logic                                      input_start_ready_i,
  output abi2_runtime_pkg::abi2_job_id_t            input_job_id_o,
  output abi2_runtime_pkg::abi2_desc_index_t        input_op_tag_o,
  output abi2_runtime_pkg::abi2_desc_index_t        input_descriptor_index_o,
  output logic                                      input_src_role_is_b_o,
  output kws_npu_abi2_pkg::abi2_buffer_e            input_target_sel_o,
  output abi2_runtime_pkg::abi2_spad_addr_t         input_base_o,
  output abi2_runtime_pkg::abi2_width_t             input_width_o,
  output abi2_runtime_pkg::abi2_height_t            input_height_o,
  output abi2_runtime_pkg::abi2_channel_t           input_channels_o,
  input  logic                                      input_done_valid_i,
  output logic                                      input_done_ready_o,
  input  abi2_runtime_pkg::abi2_engine_completion_t input_done_i,

  // Descriptor sequencer / execute-fabric command/result.
  output logic                                      sequencer_start_valid_o,
  input  logic                                      sequencer_start_ready_i,
  output abi2_runtime_pkg::abi2_job_id_t            sequencer_job_id_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     sequencer_descriptor_count_o,
  output logic                                      sequencer_initial_src_role_is_b_o,
  input  logic                                      sequencer_result_valid_i,
  output logic                                      sequencer_result_ready_o,
  input  logic                                      sequencer_result_success_i,
  input  abi2_runtime_pkg::abi2_runtime_error_t     sequencer_result_error_i,
  input  logic                                      sequencer_final_src_role_is_b_i,
  input  logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     sequencer_retired_descriptors_i,
  input  logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     sequencer_cim_descriptors_i,
  input  logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     sequencer_nfu_descriptors_i,
  input  logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     sequencer_barriers_i,
  input  logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     sequencer_swaps_i,

  // Fixed 12-logit output-writer command/result.  The selector is the logical
  // ACT_SRC at base zero; final_src_role_is_b selects its physical bank.
  output logic                                      output_start_valid_o,
  input  logic                                      output_start_ready_i,
  output abi2_runtime_pkg::abi2_job_id_t            output_job_id_o,
  output abi2_runtime_pkg::abi2_desc_index_t        output_op_tag_o,
  output abi2_runtime_pkg::abi2_desc_index_t        output_descriptor_index_o,
  output logic                                      output_src_role_is_b_o,
  output kws_npu_abi2_pkg::abi2_buffer_e            output_source_sel_o,
  output abi2_runtime_pkg::abi2_spad_addr_t         output_base_o,
  input  logic                                      output_done_valid_i,
  output logic                                      output_done_ready_o,
  input  abi2_runtime_pkg::abi2_engine_completion_t output_done_i,

  // Architectural completion.  All payload fields and irq_o remain stable
  // until completion_ready_i acknowledges them.
  output logic                                      completion_valid_o,
  input  logic                                      completion_ready_i,
  output logic                                      completion_success_o,
  output abi2_runtime_pkg::abi2_job_id_t            completion_job_id_o,
  output abi2_runtime_pkg::abi2_runtime_error_t     completion_error_o,
  output logic                                      completion_final_src_role_is_b_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     completion_retired_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     completion_cim_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     completion_nfu_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     completion_barriers_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     completion_swaps_o,
  output logic                                      irq_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam int unsigned KWS_PARAMETER_USED_RECORDS = 1700;
  localparam int unsigned KWS_LUT_USED_BYTES = 3072;
  localparam int unsigned KWS_INPUT_WIDTH = 101;
  localparam int unsigned KWS_INPUT_HEIGHT = 40;
  localparam int unsigned KWS_INPUT_CHANNELS = 1;
  localparam int unsigned KWS_CIM_DESCRIPTORS = 19;
  localparam int unsigned KWS_NFU_DESCRIPTORS = 50;

  localparam logic [7:0] DETAIL_BAD_PROGRAM_VALID = 8'h41;
  localparam logic [7:0] DETAIL_BAD_MODEL_VALID = 8'h42;
  localparam logic [7:0] DETAIL_BAD_DESCRIPTOR_COUNT = 8'h43;
  localparam logic [7:0] DETAIL_BAD_PARAMETER_USED = 8'h44;
  localparam logic [7:0] DETAIL_BAD_LUT_USED = 8'h45;
  localparam logic [7:0] DETAIL_BAD_NUMERIC_PROFILE = 8'h46;
  localparam logic [7:0] DETAIL_PREFLIGHT_PROTOCOL = 8'h50;
  localparam logic [7:0] DETAIL_INPUT_IDENTITY = 8'h51;
  localparam logic [7:0] DETAIL_INPUT_COUNT = 8'h52;
  localparam logic [7:0] DETAIL_SEQUENCER_PROTOCOL = 8'h53;
  localparam logic [7:0] DETAIL_SEQUENCER_COUNT = 8'h54;
  localparam logic [7:0] DETAIL_ENGINE_SPLIT = 8'h55;
  localparam logic [7:0] DETAIL_OUTPUT_IDENTITY = 8'h56;
  localparam logic [7:0] DETAIL_OUTPUT_COUNT = 8'h57;
  localparam logic [7:0] DETAIL_SOFT_ABORT = 8'h58;
  localparam logic [7:0] DETAIL_SOFT_ABORT_OUTPUT = 8'h59;
  localparam logic [7:0] DETAIL_INTERNAL = 8'h5f;

  typedef enum logic [3:0] {
    ST_IDLE,
    ST_PREFLIGHT_START,
    ST_PREFLIGHT_WAIT,
    ST_INPUT_START,
    ST_INPUT_WAIT,
    ST_SEQUENCER_START,
    ST_SEQUENCER_WAIT,
    ST_OUTPUT_START,
    ST_OUTPUT_WAIT,
    ST_ABORT_PULSE,
    ST_ABORT_DRAIN,
    ST_RESULT
  } state_e;

  state_e state_q;

  abi2_job_id_t job_id_q;
  logic job_descriptor_bank_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] job_descriptor_count_q;
  logic [31:0] job_program_generation_q;
  logic [31:0] job_program_id_q;
  logic [31:0] job_model_id_q;
  logic [7:0] job_numeric_profile_q;
  logic [11:0] job_parameter_used_records_q;
  logic [12:0] job_lut_used_bytes_q;

  logic final_src_role_is_b_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] retired_descriptors_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] cim_descriptors_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] nfu_descriptors_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] barriers_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] swaps_q;

  logic completion_success_q;
  abi2_runtime_error_t completion_error_q;
  logic irq_pending_q;
  abi2_desc_index_t abort_descriptor_q;
  logic output_abort_pending_q;

  logic all_children_idle_c;
  logic input_identity_c;
  logic output_identity_c;
  logic sequencer_counts_c;
  logic sequencer_split_c;
  abi2_desc_index_t last_descriptor_index_c;

  assign all_children_idle_c = preflight_start_ready_i &&
                               input_start_ready_i &&
                               sequencer_start_ready_i &&
                               output_start_ready_i;

  assign start_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE) &&
                         all_children_idle_c;
  assign busy_o = rst_ni && ((state_q != ST_IDLE) || !all_children_idle_c);
  assign phase_o = state_q;

  // START wins over a concurrent configuration request.  The external
  // descriptor store uses *_allow_o; model SRAM loaders use *_locked_o.
  assign descriptor_commit_allow_o = rst_ni && !flush_i &&
      (state_q == ST_IDLE) && all_children_idle_c &&
      !(start_valid_i && start_ready_o);
  assign active_switch_allow_o = descriptor_commit_allow_o;
  assign model_load_locked_o = !descriptor_commit_allow_o;

  assign child_flush_o = flush_i || (state_q == ST_ABORT_PULSE);

  assign job_id_o = job_id_q;
  assign job_descriptor_bank_o = job_descriptor_bank_q;
  assign job_descriptor_count_o = job_descriptor_count_q;
  assign job_program_generation_o = job_program_generation_q;
  assign job_program_id_o = job_program_id_q;
  assign job_model_id_o = job_model_id_q;
  assign job_numeric_profile_o = job_numeric_profile_q;
  assign job_parameter_used_records_o = job_parameter_used_records_q;
  assign job_lut_used_bytes_o = job_lut_used_bytes_q;

  assign preflight_start_valid_o = rst_ni && !flush_i && !soft_abort_i &&
                                   (state_q == ST_PREFLIGHT_START);
  assign preflight_descriptor_count_o = job_descriptor_count_q;
  assign preflight_parameter_used_records_o =
      job_parameter_used_records_q;
  assign preflight_lut_used_bytes_o = job_lut_used_bytes_q;
  assign preflight_result_ready_o = rst_ni && !flush_i && !soft_abort_i &&
                                    (state_q == ST_PREFLIGHT_WAIT);

  assign input_start_valid_o = rst_ni && !flush_i && !soft_abort_i &&
                               (state_q == ST_INPUT_START);
  assign input_job_id_o = job_id_q;
  assign input_op_tag_o = '0;
  assign input_descriptor_index_o = '0;
  assign input_src_role_is_b_o = 1'b0;
  assign input_target_sel_o = ABI2_BUFFER_ACT_SRC;
  assign input_base_o = '0;
  assign input_width_o = abi2_width_t'(KWS_INPUT_WIDTH);
  assign input_height_o = abi2_height_t'(KWS_INPUT_HEIGHT);
  assign input_channels_o = abi2_channel_t'(KWS_INPUT_CHANNELS);
  assign input_done_ready_o = rst_ni && !flush_i && !soft_abort_i &&
                              (state_q == ST_INPUT_WAIT);

  assign sequencer_start_valid_o = rst_ni && !flush_i && !soft_abort_i &&
                                   (state_q == ST_SEQUENCER_START);
  assign sequencer_job_id_o = job_id_q;
  assign sequencer_descriptor_count_o = job_descriptor_count_q;
  assign sequencer_initial_src_role_is_b_o = 1'b0;
  assign sequencer_result_ready_o = rst_ni && !flush_i && !soft_abort_i &&
                                    (state_q == ST_SEQUENCER_WAIT);

  assign last_descriptor_index_c =
      job_descriptor_count_q - abi2_desc_index_t'(1);
  assign output_start_valid_o = rst_ni && !flush_i &&
                                (!soft_abort_i || output_abort_pending_q) &&
                                (state_q == ST_OUTPUT_START);
  assign output_job_id_o = job_id_q;
  assign output_op_tag_o = last_descriptor_index_c;
  assign output_descriptor_index_o = last_descriptor_index_c;
  assign output_src_role_is_b_o = final_src_role_is_b_q;
  assign output_source_sel_o = ABI2_BUFFER_ACT_SRC;
  assign output_base_o = '0;
  assign output_done_ready_o = rst_ni && !flush_i &&
                               (!soft_abort_i || output_abort_pending_q) &&
                               (state_q == ST_OUTPUT_WAIT);

  assign input_identity_c =
      (input_done_i.job_id == job_id_q) &&
      (input_done_i.op_tag == abi2_desc_index_t'(0)) &&
      (input_done_i.descriptor_index == abi2_desc_index_t'(0));
  assign output_identity_c =
      (output_done_i.job_id == job_id_q) &&
      (output_done_i.op_tag == last_descriptor_index_c) &&
      (output_done_i.descriptor_index == last_descriptor_index_c);
  assign sequencer_counts_c =
      sequencer_retired_descriptors_i == job_descriptor_count_q;
  assign sequencer_split_c =
      (sequencer_cim_descriptors_i ==
       abi2_desc_index_t'(KWS_CIM_DESCRIPTORS)) &&
      (sequencer_nfu_descriptors_i ==
       abi2_desc_index_t'(KWS_NFU_DESCRIPTORS)) &&
      ({1'b0, sequencer_cim_descriptors_i} +
       {1'b0, sequencer_nfu_descriptors_i} ==
       {1'b0, job_descriptor_count_q});

  assign completion_valid_o = rst_ni && !flush_i &&
                              (state_q == ST_RESULT);
  assign completion_success_o = completion_success_q;
  assign completion_job_id_o = job_id_q;
  assign completion_error_o = completion_error_q;
  assign completion_final_src_role_is_b_o = final_src_role_is_b_q;
  assign completion_retired_descriptors_o = retired_descriptors_q;
  assign completion_cim_descriptors_o = cim_descriptors_q;
  assign completion_nfu_descriptors_o = nfu_descriptors_q;
  assign completion_barriers_o = barriers_q;
  assign completion_swaps_o = swaps_q;
  assign irq_o = rst_ni && !flush_i && irq_pending_q;

  task automatic finish_error(
    input abi2_runtime_error_class_e error_class,
    input logic [ABI2_ERROR_DETAIL_WIDTH-1:0] detail,
    input abi2_desc_index_t descriptor_index
  );
    begin
      completion_success_q <= 1'b0;
      completion_error_q.error_class <= error_class;
      completion_error_q.detail <= detail;
      completion_error_q.descriptor_index <= descriptor_index;
      irq_pending_q <= 1'b1;
      state_q <= ST_RESULT;
    end
  endtask

  task automatic finish_child_error(
    input abi2_runtime_error_t child_error,
    input logic [ABI2_ERROR_DETAIL_WIDTH-1:0] protocol_detail,
    input abi2_desc_index_t protocol_descriptor
  );
    begin
      if (child_error.error_class == ABI2_RUNTIME_ERROR_NONE)
        finish_error(ABI2_RUNTIME_ERROR_PROTOCOL, protocol_detail,
                     protocol_descriptor);
      else
        finish_error(child_error.error_class, child_error.detail,
                     child_error.descriptor_index);
    end
  endtask

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_job_controller
    if (!rst_ni) begin
      state_q                       <= ST_IDLE;
      job_id_q                      <= '0;
      job_descriptor_bank_q         <= 1'b0;
      job_descriptor_count_q        <= '0;
      job_program_generation_q      <= '0;
      job_program_id_q              <= '0;
      job_model_id_q                <= '0;
      job_numeric_profile_q         <= '0;
      job_parameter_used_records_q  <= '0;
      job_lut_used_bytes_q          <= '0;
      final_src_role_is_b_q         <= 1'b0;
      retired_descriptors_q         <= '0;
      cim_descriptors_q             <= '0;
      nfu_descriptors_q             <= '0;
      barriers_q                    <= '0;
      swaps_q                       <= '0;
      completion_success_q          <= 1'b0;
      completion_error_q            <= '0;
      irq_pending_q                 <= 1'b0;
      abort_descriptor_q            <= '0;
      output_abort_pending_q         <= 1'b0;
    end else if (flush_i) begin
      // Hard recovery explicitly produces no architectural completion.
      state_q                       <= ST_IDLE;
      final_src_role_is_b_q         <= 1'b0;
      retired_descriptors_q         <= '0;
      cim_descriptors_q             <= '0;
      nfu_descriptors_q             <= '0;
      barriers_q                    <= '0;
      swaps_q                       <= '0;
      completion_success_q          <= 1'b0;
      completion_error_q            <= '0;
      irq_pending_q                 <= 1'b0;
      abort_descriptor_q            <= '0;
      output_abort_pending_q         <= 1'b0;
    end else if (soft_abort_i && !output_abort_pending_q &&
                 ((state_q == ST_OUTPUT_START) ||
                  (state_q == ST_OUTPUT_WAIT))) begin
      // Do not flush a framed output transaction.  The writer may already
      // have transferred beat zero; it must be allowed to emit beat one/LAST.
      output_abort_pending_q <= 1'b1;
    end else if (soft_abort_i &&
                 (state_q != ST_IDLE) &&
                 (state_q != ST_RESULT) &&
                 (state_q != ST_ABORT_PULSE) &&
                 (state_q != ST_ABORT_DRAIN) &&
                 (state_q != ST_OUTPUT_START) &&
                 (state_q != ST_OUTPUT_WAIT)) begin
      // Soft abort has priority over a same-cycle child result.
      if ((state_q == ST_SEQUENCER_START) ||
               (state_q == ST_SEQUENCER_WAIT))
        abort_descriptor_q <= {ABI2_DESC_INDEX_WIDTH{1'b1}};
      else
        abort_descriptor_q <= '0;
      state_q <= ST_ABORT_PULSE;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (start_valid_i && start_ready_o) begin
            // Atomically freeze all live publication/model metadata.
            job_id_q                     <= start_job_id_i;
            job_descriptor_bank_q        <= start_descriptor_bank_i;
            job_descriptor_count_q       <= start_descriptor_count_i;
            job_program_generation_q     <= start_program_generation_i;
            job_program_id_q             <= start_program_id_i;
            job_model_id_q               <= start_model_id_i;
            job_numeric_profile_q        <= start_numeric_profile_i;
            job_parameter_used_records_q <= start_parameter_used_records_i;
            job_lut_used_bytes_q         <= start_lut_used_bytes_i;
            final_src_role_is_b_q        <= 1'b0;
            retired_descriptors_q        <= '0;
            cim_descriptors_q            <= '0;
            nfu_descriptors_q            <= '0;
            barriers_q                   <= '0;
            swaps_q                      <= '0;
            completion_success_q         <= 1'b0;
            completion_error_q           <= '0;
            irq_pending_q                <= 1'b0;
            output_abort_pending_q        <= 1'b0;

            if (!start_active_program_valid_i)
              finish_error(ABI2_RUNTIME_ERROR_BAD_JOB,
                           DETAIL_BAD_PROGRAM_VALID, '0);
            else if (!start_model_image_valid_i)
              finish_error(ABI2_RUNTIME_ERROR_BAD_JOB,
                           DETAIL_BAD_MODEL_VALID, '0);
            else if (start_descriptor_count_i !=
                     abi2_desc_index_t'(PRODUCTION_DESCRIPTOR_COUNT))
              finish_error(ABI2_RUNTIME_ERROR_BAD_JOB,
                           DETAIL_BAD_DESCRIPTOR_COUNT, '0);
            else if (start_parameter_used_records_i !=
                     KWS_PARAMETER_USED_RECORDS)
              finish_error(ABI2_RUNTIME_ERROR_BAD_JOB,
                           DETAIL_BAD_PARAMETER_USED, '0);
            else if (start_lut_used_bytes_i != KWS_LUT_USED_BYTES)
              finish_error(ABI2_RUNTIME_ERROR_BAD_JOB,
                           DETAIL_BAD_LUT_USED, '0);
            else if (start_numeric_profile_i !=
                     NUMERIC_PROFILE_W8A8_SYM_RNE)
              finish_error(ABI2_RUNTIME_ERROR_BAD_JOB,
                           DETAIL_BAD_NUMERIC_PROFILE, '0);
            else
              state_q <= ST_PREFLIGHT_START;
          end
        end

        ST_PREFLIGHT_START: begin
          if (preflight_start_valid_o && preflight_start_ready_i)
            state_q <= ST_PREFLIGHT_WAIT;
        end

        ST_PREFLIGHT_WAIT: begin
          if (preflight_result_valid_i && preflight_result_ready_o) begin
            if (!preflight_result_approved_i)
              finish_child_error(preflight_result_error_i,
                                 DETAIL_PREFLIGHT_PROTOCOL, '0);
            else if (preflight_result_error_i.error_class !=
                     ABI2_RUNTIME_ERROR_NONE)
              finish_error(ABI2_RUNTIME_ERROR_PROTOCOL,
                           DETAIL_PREFLIGHT_PROTOCOL,
                           preflight_result_error_i.descriptor_index);
            else
              state_q <= ST_INPUT_START;
          end
        end

        ST_INPUT_START: begin
          if (input_start_valid_o && input_start_ready_i)
            state_q <= ST_INPUT_WAIT;
        end

        ST_INPUT_WAIT: begin
          if (input_done_valid_i && input_done_ready_o) begin
            if (!input_identity_c)
              finish_error(ABI2_RUNTIME_ERROR_PROTOCOL,
                           DETAIL_INPUT_IDENTITY, '0);
            else if (input_done_i.error_class != ABI2_RUNTIME_ERROR_NONE)
              finish_error(input_done_i.error_class,
                           input_done_i.error_detail,
                           input_done_i.descriptor_index);
            else if (input_done_i.produced_count !=
                     abi2_output_count_t'(INPUT_ELEMENTS))
              finish_error(ABI2_RUNTIME_ERROR_PROTOCOL,
                           DETAIL_INPUT_COUNT, '0);
            else
              state_q <= ST_SEQUENCER_START;
          end
        end

        ST_SEQUENCER_START: begin
          if (sequencer_start_valid_o && sequencer_start_ready_i)
            state_q <= ST_SEQUENCER_WAIT;
        end

        ST_SEQUENCER_WAIT: begin
          if (sequencer_result_valid_i && sequencer_result_ready_o) begin
            if (!sequencer_result_success_i)
              finish_child_error(sequencer_result_error_i,
                                 DETAIL_SEQUENCER_PROTOCOL,
                                 sequencer_result_error_i.descriptor_index);
            else if (sequencer_result_error_i.error_class !=
                     ABI2_RUNTIME_ERROR_NONE)
              finish_error(ABI2_RUNTIME_ERROR_PROTOCOL,
                           DETAIL_SEQUENCER_PROTOCOL,
                           sequencer_result_error_i.descriptor_index);
            else if (!sequencer_counts_c)
              finish_error(ABI2_RUNTIME_ERROR_PROTOCOL,
                           DETAIL_SEQUENCER_COUNT,
                           abi2_desc_index_t'(PRODUCTION_DESCRIPTOR_COUNT-1));
            else if (!sequencer_split_c)
              finish_error(ABI2_RUNTIME_ERROR_PROTOCOL,
                           DETAIL_ENGINE_SPLIT,
                           abi2_desc_index_t'(PRODUCTION_DESCRIPTOR_COUNT-1));
            else begin
              final_src_role_is_b_q <= sequencer_final_src_role_is_b_i;
              retired_descriptors_q <= sequencer_retired_descriptors_i;
              cim_descriptors_q     <= sequencer_cim_descriptors_i;
              nfu_descriptors_q     <= sequencer_nfu_descriptors_i;
              barriers_q           <= sequencer_barriers_i;
              swaps_q              <= sequencer_swaps_i;
              state_q              <= ST_OUTPUT_START;
            end
          end
        end

        ST_OUTPUT_START: begin
          if (output_start_valid_o && output_start_ready_i)
            state_q <= ST_OUTPUT_WAIT;
        end

        ST_OUTPUT_WAIT: begin
          if (output_done_valid_i && output_done_ready_o) begin
            if (!output_identity_c)
              finish_error(ABI2_RUNTIME_ERROR_PROTOCOL,
                           DETAIL_OUTPUT_IDENTITY,
                           last_descriptor_index_c);
            else if (output_done_i.error_class != ABI2_RUNTIME_ERROR_NONE)
              finish_error(output_done_i.error_class,
                           output_done_i.error_detail,
                           output_done_i.descriptor_index);
            else if (output_done_i.produced_count !=
                     abi2_output_count_t'(OUTPUT_ELEMENTS))
              finish_error(ABI2_RUNTIME_ERROR_PROTOCOL,
                           DETAIL_OUTPUT_COUNT,
                           last_descriptor_index_c);
            else if (output_abort_pending_q)
              finish_error(ABI2_RUNTIME_ERROR_ABORTED,
                           DETAIL_SOFT_ABORT_OUTPUT,
                           last_descriptor_index_c);
            else begin
              completion_success_q <= 1'b1;
              completion_error_q   <= '0;
              irq_pending_q        <= 1'b1;
              state_q              <= ST_RESULT;
            end
          end
        end

        ST_ABORT_PULSE: begin
          // child_flush_o is asserted throughout this state.
          state_q <= ST_ABORT_DRAIN;
        end

        ST_ABORT_DRAIN: begin
          // In particular, the input loader may need to drain through LAST.
          if (all_children_idle_c)
            finish_error(ABI2_RUNTIME_ERROR_ABORTED,
                         DETAIL_SOFT_ABORT, abort_descriptor_q);
        end

        ST_RESULT: begin
          if (completion_valid_o && completion_ready_i) begin
            irq_pending_q        <= 1'b0;
            completion_success_q <= 1'b0;
            completion_error_q   <= '0;
            output_abort_pending_q <= 1'b0;
            state_q              <= ST_IDLE;
          end
        end

        default: finish_error(ABI2_RUNTIME_ERROR_INTERNAL,
                              DETAIL_INTERNAL, '0);
      endcase
    end
  end
endmodule
