`timescale 1ns/1ps

// Whole-program ABI2 validation gate.
//
// A start handshake freezes the immutable descriptor count and the logical
// parameter/LUT used prefixes.  The block then walks every descriptor in
// order, applies both the structural decoder and this implementation's strict
// dense-to-CIM routing policy, and asks abi2_param_program_reader to validate
// the descriptor's complete parameter program.  There is deliberately no
// engine-issue port: execution can only begin after an approved result has
// been accepted by the job controller.
//
// Descriptor and parameter ports each allow one outstanding request.  Flush
// cancels the current preflight result and drains any already-accepted stale
// response before another start is accepted. hard_flush_i instead cancels the
// local transaction immediately; its memory endpoints must be cancelled in
// the same recovery domain, so no stale response may survive it.
module abi2_program_preflight #(
  parameter bit SUPPORT_CAUSAL_W = 1'b1
) (
  input  logic                                        clk_i,
  input  logic                                        rst_ni,
  input  logic                                        flush_i,
  input  logic                                        hard_flush_i,

  input  logic                                        start_valid_i,
  output logic                                        start_ready_o,
  input  logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       start_descriptor_count_i,
  input  logic [11:0]                                 start_parameter_used_records_i,
  input  logic [12:0]                                 start_lut_used_bytes_i,

  output logic                                        result_valid_o,
  input  logic                                        result_ready_i,
  output logic                                        result_approved_o,
  output logic [7:0]                                  result_error_class_o,
  // BAD_DESCRIPTOR: descriptor decoder detail (8'h80 means fetch error).
  // BAD_PARAMETER:  abi2_param_program_reader error class.
  output logic [7:0]                                  result_error_detail_o,
  output logic [7:0]                                  result_record_error_detail_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       result_first_descriptor_o,
  // 11'h7ff / 8'hff mean that no parameter record/body is applicable.
  output logic [10:0]                                 result_first_record_o,
  output logic [7:0]                                  result_first_body_ordinal_o,

  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       result_validated_descriptors_o,
  output logic [15:0]                                 result_parameter_records_read_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       result_cim_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       result_nfu_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       result_barrier_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       result_swap_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       result_last_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       result_last_descriptor_index_o,
  output logic                                        busy_o,

  output logic                                        descriptor_req_valid_o,
  input  logic                                        descriptor_req_ready_i,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                       descriptor_req_index_o,
  input  logic                                        descriptor_rsp_valid_i,
  output logic                                        descriptor_rsp_ready_o,
  input  logic [127:0]                                descriptor_rsp_raw_i,
  input  logic                                        descriptor_rsp_error_i,

  output logic                                        param_req_valid_o,
  input  logic                                        param_req_ready_i,
  output logic [10:0]                                 param_req_index_o,
  input  logic                                        param_rsp_valid_i,
  output logic                                        param_rsp_ready_o,
  input  kws_npu_abi2_pkg::abi2_parameter_record_raw_t
                                                       param_rsp_record_i,
  input  logic                                        param_rsp_error_i
);

  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam logic [7:0] DETAIL_DESCRIPTOR_MEMORY = 8'h80;
  localparam logic [7:0] DETAIL_JOB_DESCRIPTOR_COUNT = 8'h01;
  localparam logic [7:0] DETAIL_JOB_PARAMETER_USED = 8'h02;
  localparam logic [7:0] DETAIL_JOB_LUT_USED = 8'h03;

  typedef enum logic [3:0] {
    ST_IDLE,
    ST_DESCRIPTOR_REQ,
    ST_DESCRIPTOR_RSP,
    ST_PARAMETER_CMD,
    ST_PARAMETER_WAIT,
    ST_RESULT,
    ST_ABORT_DESCRIPTOR,
    ST_ABORT_PARAMETER
  } state_e;

  state_e state_q;

  logic [ABI2_DESC_INDEX_WIDTH-1:0] descriptor_count_q;
  logic [11:0] parameter_used_records_q;
  logic [12:0] lut_used_bytes_q;
  abi2_desc_index_t descriptor_index_q;
  abi2_decoded_descriptor_t descriptor_q;

  logic result_approved_q;
  logic [7:0] result_error_class_q;
  logic [7:0] result_error_detail_q;
  logic [7:0] result_record_error_detail_q;
  abi2_desc_index_t result_first_descriptor_q;
  logic [10:0] result_first_record_q;
  logic [7:0] result_first_body_ordinal_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] validated_descriptors_q;
  logic [15:0] parameter_records_read_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] cim_descriptors_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] nfu_descriptors_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] barrier_descriptors_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] swap_descriptors_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] last_descriptors_q;
  abi2_desc_index_t last_descriptor_index_q;

  logic descriptor_valid_c;
  logic [7:0] descriptor_error_detail_c;
  abi2_decoded_descriptor_t decoded_descriptor_c;

  logic param_cmd_valid;
  logic param_cmd_ready;
  logic param_result_valid;
  logic param_result_ready;
  logic param_result_ok;
  logic [6:0] param_result_descriptor_index;
  logic [2:0] param_result_profile_unused;
  logic [10:0] param_result_param_base_unused;
  logic [7:0] param_result_body_count_unused;
  logic [11:0] param_result_end_exclusive_unused;
  logic [7:0] param_result_error_class;
  logic [10:0] param_result_error_record_index;
  logic [7:0] param_result_error_body_ordinal;
  logic [7:0] param_result_record_error_detail;
  logic param_busy;

  logic metadata_descriptor_count_legal_c;
  logic metadata_parameter_used_legal_c;
  logic metadata_lut_used_legal_c;

  abi2_desc_to_runtime #(.SUPPORT_CAUSAL_W(SUPPORT_CAUSAL_W)) u_descriptor_decode (
    .raw_i                    (descriptor_rsp_raw_i),
    .descriptor_index_i       (descriptor_index_q),
    .descriptor_count_i       (descriptor_count_q),
    .descriptor_valid_o       (descriptor_valid_c),
    .error_detail_o           (descriptor_error_detail_c),
    .descriptor_o             (decoded_descriptor_c)
  );

  assign param_cmd_valid = rst_ni && !flush_i && !hard_flush_i &&
                           (state_q == ST_PARAMETER_CMD);
  assign param_result_ready = rst_ni && !flush_i && !hard_flush_i &&
                              (state_q == ST_PARAMETER_WAIT);

  abi2_param_program_reader u_parameter_program (
    .clk_i                           (clk_i),
    .rst_ni                          (rst_ni),
    .flush_i                         (flush_i),
    .hard_flush_i                    (hard_flush_i),
    .cmd_valid_i                     (param_cmd_valid),
    .cmd_ready_o                     (param_cmd_ready),
    .cmd_descriptor_valid_i          (1'b1),
    .cmd_descriptor_index_i          (descriptor_index_q),
    .cmd_opcode_i                    (descriptor_q.opcode),
    .cmd_fuse_ssn_i                  (descriptor_q.fuse_ssn),
    .cmd_fuse_silu_i                 (descriptor_q.fuse_silu),
    .cmd_has_shortcut_i              (descriptor_q.has_shortcut),
    .cmd_cout_i                      (descriptor_q.cout),
    .cmd_hin_i                       (descriptor_q.hin),
    .cmd_width_i                     (descriptor_q.width),
    .cmd_param_base_i                (descriptor_q.param_base),
    .cmd_parameter_used_records_i    (parameter_used_records_q),
    .cmd_lut_used_bytes_i            (lut_used_bytes_q),
    .result_valid_o                  (param_result_valid),
    .result_ready_i                  (param_result_ready),
    .result_ok_o                     (param_result_ok),
    .result_descriptor_index_o       (param_result_descriptor_index),
    .result_profile_o                (param_result_profile_unused),
    .result_param_base_o             (param_result_param_base_unused),
    .result_body_count_o             (param_result_body_count_unused),
    .result_end_exclusive_o          (param_result_end_exclusive_unused),
    .result_error_class_o            (param_result_error_class),
    .result_error_record_index_o     (param_result_error_record_index),
    .result_error_body_ordinal_o     (param_result_error_body_ordinal),
    .result_record_error_detail_o    (param_result_record_error_detail),
    .busy_o                          (param_busy),
    .param_req_valid_o               (param_req_valid_o),
    .param_req_ready_i               (param_req_ready_i),
    .param_req_index_o               (param_req_index_o),
    .param_rsp_valid_i               (param_rsp_valid_i),
    .param_rsp_ready_o               (param_rsp_ready_o),
    .param_rsp_record_i              (param_rsp_record_i),
    .param_rsp_error_i               (param_rsp_error_i)
  );

  always_comb begin
    metadata_descriptor_count_legal_c =
        (start_descriptor_count_i != 0) &&
        (start_descriptor_count_i <= DESCRIPTOR_COUNT_MAX);
    metadata_parameter_used_legal_c =
        (start_parameter_used_records_i <= PARAMETER_RECORD_COUNT);
    metadata_lut_used_legal_c =
        (start_lut_used_bytes_i <= LUT_BACKING_SECTION_BYTES) &&
        ((start_lut_used_bytes_i % LUT_ENTRY_COUNT) == 0);
  end

  assign start_ready_o = rst_ni && !flush_i && !hard_flush_i && (state_q == ST_IDLE);
  assign busy_o = (state_q != ST_IDLE);

  assign descriptor_req_valid_o = rst_ni && !flush_i && !hard_flush_i &&
                                  (state_q == ST_DESCRIPTOR_REQ);
  assign descriptor_req_index_o = descriptor_index_q;
  assign descriptor_rsp_ready_o = rst_ni && !hard_flush_i &&
      (((state_q == ST_DESCRIPTOR_RSP) && !flush_i) ||
       (state_q == ST_ABORT_DESCRIPTOR));

  assign result_valid_o = rst_ni && !flush_i && !hard_flush_i && (state_q == ST_RESULT);
  assign result_approved_o = result_approved_q;
  assign result_error_class_o = result_error_class_q;
  assign result_error_detail_o = result_error_detail_q;
  assign result_record_error_detail_o = result_record_error_detail_q;
  assign result_first_descriptor_o = result_first_descriptor_q;
  assign result_first_record_o = result_first_record_q;
  assign result_first_body_ordinal_o = result_first_body_ordinal_q;
  assign result_validated_descriptors_o = validated_descriptors_q;
  assign result_parameter_records_read_o = parameter_records_read_q;
  assign result_cim_descriptors_o = cim_descriptors_q;
  assign result_nfu_descriptors_o = nfu_descriptors_q;
  assign result_barrier_descriptors_o = barrier_descriptors_q;
  assign result_swap_descriptors_o = swap_descriptors_q;
  assign result_last_descriptors_o = last_descriptors_q;
  assign result_last_descriptor_index_o = last_descriptor_index_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q                         <= ST_IDLE;
      descriptor_count_q              <= '0;
      parameter_used_records_q        <= '0;
      lut_used_bytes_q                <= '0;
      descriptor_index_q              <= '0;
      descriptor_q                    <= '0;
      result_approved_q               <= 1'b0;
      result_error_class_q            <= ABI2_RUNTIME_ERROR_NONE;
      result_error_detail_q           <= '0;
      result_record_error_detail_q    <= '0;
      result_first_descriptor_q       <= {ABI2_DESC_INDEX_WIDTH{1'b1}};
      result_first_record_q           <= 11'h7ff;
      result_first_body_ordinal_q     <= 8'hff;
      validated_descriptors_q         <= '0;
      parameter_records_read_q        <= '0;
      cim_descriptors_q               <= '0;
      nfu_descriptors_q               <= '0;
      barrier_descriptors_q           <= '0;
      swap_descriptors_q              <= '0;
      last_descriptors_q              <= '0;
      last_descriptor_index_q         <= '0;
    end else if (hard_flush_i) begin
      // The memory response is also cancelled: do not enter a soft drain.
      // START reinitializes the descriptor, counters and diagnostic payload.
      state_q <= ST_IDLE;
      result_approved_q <= 1'b0;
      result_error_class_q <= ABI2_RUNTIME_ERROR_NONE;
      result_error_detail_q <= '0;
      result_record_error_detail_q <= '0;
    end else begin
      // Count the physical parameter records actually inspected.  Padding is
      // absent by construction because only reader-accepted requests count.
      if (param_req_valid_o && param_req_ready_i)
        parameter_records_read_q <= parameter_records_read_q + 1'b1;

      case (state_q)
        ST_IDLE: begin
          if (!flush_i && start_valid_i && start_ready_o) begin
            descriptor_count_q           <= start_descriptor_count_i;
            parameter_used_records_q     <= start_parameter_used_records_i;
            lut_used_bytes_q             <= start_lut_used_bytes_i;
            descriptor_index_q           <= '0;
            descriptor_q                 <= '0;
            result_approved_q            <= 1'b0;
            result_error_class_q         <= ABI2_RUNTIME_ERROR_NONE;
            result_error_detail_q        <= '0;
            result_record_error_detail_q <= '0;
            result_first_descriptor_q    <= {ABI2_DESC_INDEX_WIDTH{1'b1}};
            result_first_record_q        <= 11'h7ff;
            result_first_body_ordinal_q  <= 8'hff;
            validated_descriptors_q      <= '0;
            parameter_records_read_q     <= '0;
            cim_descriptors_q            <= '0;
            nfu_descriptors_q            <= '0;
            barrier_descriptors_q        <= '0;
            swap_descriptors_q           <= '0;
            last_descriptors_q           <= '0;
            last_descriptor_index_q      <= '0;

            if (!metadata_descriptor_count_legal_c) begin
              result_error_class_q      <= ABI2_RUNTIME_ERROR_BAD_JOB;
              result_error_detail_q     <= DETAIL_JOB_DESCRIPTOR_COUNT;
              result_first_descriptor_q <= '0;
              state_q                   <= ST_RESULT;
            end else if (!metadata_parameter_used_legal_c) begin
              result_error_class_q      <= ABI2_RUNTIME_ERROR_BAD_JOB;
              result_error_detail_q     <= DETAIL_JOB_PARAMETER_USED;
              result_first_descriptor_q <= '0;
              state_q                   <= ST_RESULT;
            end else if (!metadata_lut_used_legal_c) begin
              result_error_class_q      <= ABI2_RUNTIME_ERROR_BAD_JOB;
              result_error_detail_q     <= DETAIL_JOB_LUT_USED;
              result_first_descriptor_q <= '0;
              state_q                   <= ST_RESULT;
            end else begin
              state_q <= ST_DESCRIPTOR_REQ;
            end
          end
        end

        ST_DESCRIPTOR_REQ: begin
          if (flush_i) begin
            state_q <= ST_IDLE;
          end else if (descriptor_req_valid_o && descriptor_req_ready_i) begin
            state_q <= ST_DESCRIPTOR_RSP;
          end
        end

        ST_DESCRIPTOR_RSP: begin
          if (flush_i) begin
            state_q <= ST_ABORT_DESCRIPTOR;
          end else if (descriptor_rsp_valid_i && descriptor_rsp_ready_o) begin
            result_first_descriptor_q <= descriptor_index_q;
            result_first_record_q <= 11'h7ff;
            result_first_body_ordinal_q <= 8'hff;
            result_record_error_detail_q <= '0;
            if (descriptor_rsp_error_i) begin
              result_error_class_q  <= ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR;
              result_error_detail_q <= DETAIL_DESCRIPTOR_MEMORY;
              state_q               <= ST_RESULT;
            end else if (!descriptor_valid_c) begin
              result_error_class_q  <= ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR;
              result_error_detail_q <= descriptor_error_detail_c;
              state_q               <= ST_RESULT;
            end else begin
              descriptor_q <= decoded_descriptor_c;
              state_q      <= ST_PARAMETER_CMD;
            end
          end
        end

        ST_PARAMETER_CMD: begin
          if (flush_i) begin
            state_q <= ST_ABORT_PARAMETER;
          end else if (param_cmd_valid && param_cmd_ready) begin
            state_q <= ST_PARAMETER_WAIT;
          end
        end

        ST_PARAMETER_WAIT: begin
          if (flush_i) begin
            state_q <= ST_ABORT_PARAMETER;
          end else if (param_result_valid && param_result_ready) begin
            result_first_descriptor_q <= descriptor_index_q;
            if (!param_result_ok) begin
              result_approved_q            <= 1'b0;
              result_error_class_q         <= ABI2_RUNTIME_ERROR_BAD_PARAMETER;
              result_error_detail_q        <= param_result_error_class;
              result_record_error_detail_q <=
                  param_result_record_error_detail;
              result_first_record_q        <=
                  param_result_error_record_index;
              result_first_body_ordinal_q  <=
                  param_result_error_body_ordinal;
              state_q <= ST_RESULT;
            end else if (param_result_descriptor_index != descriptor_index_q) begin
              result_approved_q            <= 1'b0;
              result_error_class_q         <= ABI2_RUNTIME_ERROR_INTERNAL;
              result_error_detail_q        <= 8'h01;
              result_first_record_q        <= 11'h7ff;
              result_first_body_ordinal_q  <= 8'hff;
              state_q <= ST_RESULT;
            end else begin
              validated_descriptors_q <= validated_descriptors_q + 1'b1;
              if (descriptor_q.engine == ABI2_ENGINE_CIM)
                cim_descriptors_q <= cim_descriptors_q + 1'b1;
              if (descriptor_q.engine == ABI2_ENGINE_NFU)
                nfu_descriptors_q <= nfu_descriptors_q + 1'b1;
              if (descriptor_q.phase_barrier)
                barrier_descriptors_q <= barrier_descriptors_q + 1'b1;
              if (descriptor_q.swap_on_done)
                swap_descriptors_q <= swap_descriptors_q + 1'b1;
              if (descriptor_q.last) begin
                last_descriptors_q <= last_descriptors_q + 1'b1;
                last_descriptor_index_q <= descriptor_index_q;
              end

              if (descriptor_index_q + 1'b1 == descriptor_count_q) begin
                result_approved_q            <= 1'b1;
                result_error_class_q         <= ABI2_RUNTIME_ERROR_NONE;
                result_error_detail_q        <= '0;
                result_record_error_detail_q <= '0;
                result_first_descriptor_q    <=
                    {ABI2_DESC_INDEX_WIDTH{1'b1}};
                result_first_record_q        <= 11'h7ff;
                result_first_body_ordinal_q  <= 8'hff;
                state_q <= ST_RESULT;
              end else begin
                descriptor_index_q <= descriptor_index_q + 1'b1;
                state_q <= ST_DESCRIPTOR_REQ;
              end
            end
          end
        end

        ST_RESULT: begin
          if (flush_i) begin
            state_q <= ST_IDLE;
          end else if (result_valid_o && result_ready_i) begin
            state_q <= ST_IDLE;
          end
        end

        ST_ABORT_DESCRIPTOR: begin
          if (descriptor_rsp_valid_i && descriptor_rsp_ready_o)
            state_q <= ST_IDLE;
        end

        ST_ABORT_PARAMETER: begin
          if (!flush_i && !param_busy)
            state_q <= ST_IDLE;
        end

        default: state_q <= ST_IDLE;
      endcase
    end
  end

endmodule
