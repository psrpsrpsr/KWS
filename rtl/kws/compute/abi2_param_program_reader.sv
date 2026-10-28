`timescale 1ns/1ps

// ABI 2.0 parameter-program reader and cross-record validator.
//
// One decoder-approved descriptor is accepted at a time.  The block walks the
// OP_HEADER and its contiguous body through a global-record ready/valid port,
// reusing abi2_param_record_decode for every scalar record check.  A descriptor
// may be dispatched only after a successful result handshake.  No parameter
// or execution side effect is produced by this block.
//
// The memory interface permits one outstanding request.  Every accepted
// request must eventually produce exactly one response, including across
// flush.  A flush with a response outstanding enters ABORT_DRAIN so that a
// stale response can never be consumed by the following command. The distinct
// synchronous hard_flush_i cancels this owner and requires the memory endpoint
// to cancel its old response in the same recovery domain.
module abi2_param_program_reader (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,
  input  logic                                      hard_flush_i,

  input  logic                                      cmd_valid_i,
  output logic                                      cmd_ready_o,
  input  logic                                      cmd_descriptor_valid_i,
  input  logic [6:0]                                cmd_descriptor_index_i,
  input  kws_npu_abi2_pkg::abi2_opcode_e            cmd_opcode_i,
  input  logic                                      cmd_fuse_ssn_i,
  input  logic                                      cmd_fuse_silu_i,
  input  logic                                      cmd_has_shortcut_i,
  input  logic [5:0]                                cmd_cout_i,
  input  logic [5:0]                                cmd_hin_i,
  input  logic [6:0]                                cmd_width_i,
  input  logic [10:0]                               cmd_param_base_i,
  // Job-level logical used prefixes.  These values must remain stable for the
  // active immutable model bank; they are latched with each command.
  input  logic [11:0]                               cmd_parameter_used_records_i,
  input  logic [12:0]                               cmd_lut_used_bytes_i,

  output logic                                      result_valid_o,
  input  logic                                      result_ready_i,
  output logic                                      result_ok_o,
  output logic [6:0]                                result_descriptor_index_o,
  output logic [2:0]                                result_profile_o,
  output logic [10:0]                               result_param_base_o,
  output logic [7:0]                                result_body_count_o,
  output logic [11:0]                               result_end_exclusive_o,
  output logic [7:0]                                result_error_class_o,
  output logic [10:0]                               result_error_record_index_o,
  // 8'hff identifies a command/header error; otherwise this is body ordinal.
  output logic [7:0]                                result_error_body_ordinal_o,
  output logic [7:0]                                result_record_error_detail_o,
  output logic                                      busy_o,

  output logic                                      param_req_valid_o,
  input  logic                                      param_req_ready_i,
  output logic [10:0]                               param_req_index_o,
  input  logic                                      param_rsp_valid_i,
  output logic                                      param_rsp_ready_o,
  input  kws_npu_abi2_pkg::abi2_parameter_record_raw_t
                                                     param_rsp_record_i,
  input  logic                                      param_rsp_error_i
);

  import kws_npu_abi2_pkg::*;

  // Internal execution profiles.  These values are diagnostic/control
  // encodings, not new ABI encodings.
  localparam logic [2:0] PROFILE_NONE        = 3'd0;
  localparam logic [2:0] PROFILE_AFFINE      = 3'd1;
  localparam logic [2:0] PROFILE_AFFINE_LUT  = 3'd2;
  localparam logic [2:0] PROFILE_SSN         = 3'd3;
  localparam logic [2:0] PROFILE_POOL        = 3'd4;
  localparam logic [2:0] PROFILE_RESADD2     = 3'd5;
  localparam logic [2:0] PROFILE_RESADD3     = 3'd6;

  // Result error classes.  Scalar record failures preserve the existing
  // decoder's more specific detail in result_record_error_detail_o.
  localparam logic [7:0] ERR_NONE            = 8'h00;
  localparam logic [7:0] ERR_COMMAND         = 8'h01;
  localparam logic [7:0] ERR_HEADER_ADDRESS  = 8'h02;
  localparam logic [7:0] ERR_USED_RANGE      = 8'h03;
  localparam logic [7:0] ERR_MEMORY          = 8'h04;
  localparam logic [7:0] ERR_RECORD          = 8'h05;
  localparam logic [7:0] ERR_HEADER_TYPE     = 8'h06;
  localparam logic [7:0] ERR_HEADER_CONTRACT = 8'h07;
  localparam logic [7:0] ERR_BODY_COUNT      = 8'h08;
  localparam logic [7:0] ERR_BODY_TYPE       = 8'h09;
  localparam logic [7:0] ERR_SCALE_CONTRACT  = 8'h0a;
  localparam logic [7:0] ERR_LUT_CONTRACT    = 8'h0b;

  typedef enum logic [2:0] {
    ST_IDLE,
    ST_HEADER_REQ,
    ST_HEADER_RSP,
    ST_BODY_REQ,
    ST_BODY_RSP,
    ST_RESULT,
    ST_ABORT_DRAIN
  } state_e;

  state_e state_q;

  logic [6:0]   descriptor_index_q;
  abi2_opcode_e opcode_q;
  logic [2:0]   profile_q;
  logic [5:0]   cout_q;
  logic [5:0]   hin_q;
  logic [6:0]   width_q;
  logic [10:0]  param_base_q;
  logic [11:0]  parameter_used_records_q;
  logic [12:0]  lut_used_bytes_q;
  logic [8:0]   expected_body_count_q;
  logic [7:0]   body_ordinal_q;
  logic [3:0]   header_lut_id_q;

  logic         result_ok_q;
  logic [7:0]   result_error_class_q;
  logic [10:0]  result_error_record_index_q;
  logic [7:0]   result_error_body_ordinal_q;
  logic [7:0]   result_record_error_detail_q;
  logic [7:0]   result_body_count_q;
  logic [11:0]  result_end_exclusive_q;

  logic [2:0]   command_profile_c;
  logic [8:0]   command_expected_body_count_c;
  logic         command_profile_legal_c;
  logic [11:0]  command_expected_end_c;
  logic         command_metadata_legal_c;
  logic         command_base_legal_c;
  logic         command_used_range_legal_c;

  logic [11:0]  body_index_c;
  abi2_parameter_type_e expected_body_type_c;
  logic         header_contract_legal_c;
  logic [11:0]  header_end_c;
  logic         body_scale_legal_c;
  logic         body_lut_legal_c;

  logic                       decoded_record_valid_c;
  logic [7:0]                 decoded_error_detail_c;
  abi2_parameter_type_e       decoded_ptype_c;
  logic [PARAMETER_TYPE_LSB-PARAMETER_VERSION_LSB-1:0]
                              decoded_pversion_unused_c;
  logic [PARAM_OP_HEADER_OP_PROFILE_WIDTH-1:0]
                              header_op_profile_unused_c;
  logic [PARAM_OP_HEADER_BODY_COUNT_WIDTH-1:0]
                              header_body_count_c;
  logic [PARAM_OP_HEADER_LUT_ID_WIDTH-1:0]
                              header_lut_id_c;
  logic [PARAM_OP_HEADER_BRANCH_COUNT_M1_WIDTH-1:0]
                              header_branch_count_m1_c;
  logic [PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH-1:0]
                              header_output_channels_c;
  logic [PARAM_OP_HEADER_GROUP_COUNT_WIDTH-1:0]
                              header_group_count_c;
  logic [PARAM_SCALE_DIVISOR_WIDTH-1:0] scale_divisor_c;
  logic [PARAM_SCALE_BRANCH_ID_WIDTH-1:0] scale_branch_id_c;
  logic [PARAM_LUT_META_LUT_BASE_BYTE_WIDTH-1:0] lut_base_byte_c;
  logic [PARAM_LUT_META_LUT_ID_WIDTH-1:0] lut_id_c;
  logic [PARAM_LUT_META_LUT_BYTES_WIDTH-1:0] lut_bytes_c;
  logic [12:0] lut_end_c;

  abi2_param_record_decode u_record_decode (
    .record_i                         (param_rsp_record_i),
    .record_valid_o                   (decoded_record_valid_c),
    .error_detail_o                   (decoded_error_detail_c),
    .ptype_o                          (decoded_ptype_c),
    .pversion_o                       (decoded_pversion_unused_c),
    .op_header_op_profile_o           (header_op_profile_unused_c),
    .op_header_body_count_o           (header_body_count_c),
    .op_header_lut_id_o               (header_lut_id_c),
    .op_header_branch_count_m1_o      (header_branch_count_m1_c),
    .op_header_output_channels_o      (header_output_channels_c),
    .op_header_group_count_o          (header_group_count_c),
    .affine_bias_o                    (),
    .affine_multiplier_o              (),
    .affine_shift_o                   (),
    .affine_flags_o                   (),
    .ssn_multiplier_o                 (),
    .ssn_offset_o                     (),
    .ssn_shift_o                      (),
    .ssn_flags_o                      (),
    .scale_multiplier_o               (),
    .scale_shift_o                    (),
    .scale_divisor_o                  (scale_divisor_c),
    .scale_branch_id_o                (scale_branch_id_c),
    .scale_flags_o                    (),
    .lut_base_byte_o                  (lut_base_byte_c),
    .lut_id_o                         (lut_id_c),
    .lut_bytes_o                      (lut_bytes_c),
    .lut_hash32_o                     ()
  );

  always_comb begin
    command_profile_c = PROFILE_NONE;
    command_expected_body_count_c = 9'd0;
    command_profile_legal_c = 1'b1;

    case (cmd_opcode_i)
      ABI2_OPCODE_NOP,
      ABI2_OPCODE_COPY: begin
        command_profile_c = PROFILE_NONE;
        command_profile_legal_c = !cmd_fuse_ssn_i && !cmd_fuse_silu_i &&
                                  !cmd_has_shortcut_i;
      end

      ABI2_OPCODE_CONV2D,
      ABI2_OPCODE_PWCONV,
      ABI2_OPCODE_FC: begin
        command_profile_legal_c = !cmd_fuse_ssn_i && !cmd_has_shortcut_i;
        if (cmd_fuse_silu_i) begin
          command_profile_c = PROFILE_AFFINE_LUT;
          command_expected_body_count_c = {3'b000, cmd_cout_i} + 9'd1;
        end else begin
          command_profile_c = PROFILE_AFFINE;
          command_expected_body_count_c = {3'b000, cmd_cout_i};
        end
      end

      ABI2_OPCODE_DWCONV: begin
        command_profile_legal_c = !cmd_has_shortcut_i &&
                                  !(cmd_fuse_ssn_i && cmd_fuse_silu_i);
        if (cmd_fuse_ssn_i) begin
          command_profile_c = PROFILE_SSN;
          command_expected_body_count_c =
              {3'b000, cmd_cout_i} * SSN_GROUP_COUNT;
        end else if (cmd_fuse_silu_i) begin
          command_profile_c = PROFILE_AFFINE_LUT;
          command_expected_body_count_c = {3'b000, cmd_cout_i} + 9'd1;
        end else begin
          command_profile_c = PROFILE_AFFINE;
          command_expected_body_count_c = {3'b000, cmd_cout_i};
        end
      end

      ABI2_OPCODE_AVGPOOL_H,
      ABI2_OPCODE_GAP_W: begin
        command_profile_c = PROFILE_POOL;
        command_expected_body_count_c = 9'd1;
        command_profile_legal_c = !cmd_fuse_ssn_i && !cmd_fuse_silu_i &&
                                  !cmd_has_shortcut_i;
      end

      ABI2_OPCODE_RESADD: begin
        command_profile_c = cmd_has_shortcut_i ?
                            PROFILE_RESADD3 : PROFILE_RESADD2;
        command_expected_body_count_c = cmd_has_shortcut_i ? 9'd3 : 9'd2;
        command_profile_legal_c = !cmd_fuse_ssn_i && !cmd_fuse_silu_i;
      end

      default: begin
        command_profile_c = PROFILE_NONE;
        command_expected_body_count_c = 9'd0;
        command_profile_legal_c = 1'b0;
      end
    endcase

    command_expected_end_c = {1'b0, cmd_param_base_i} + 12'd1 +
                             command_expected_body_count_c;
    command_metadata_legal_c = cmd_descriptor_valid_i &&
        (cmd_cout_i >= DESC_COUT_MIN) &&
        (cmd_cout_i <= DESC_COUT_MAX) &&
        (cmd_hin_i >= DESC_HIN_MIN) &&
        (cmd_hin_i <= DESC_HIN_MAX) &&
        (cmd_width_i >= DESC_WIDTH_MIN) &&
        (cmd_width_i <= DESC_WIDTH_MAX) &&
        (cmd_parameter_used_records_i <= PARAMETER_RECORD_COUNT) &&
        (cmd_lut_used_bytes_i <= LUT_BACKING_SECTION_BYTES) &&
        ((cmd_lut_used_bytes_i % LUT_ENTRY_COUNT) == 0) &&
        command_profile_legal_c;
    command_base_legal_c =
        (cmd_param_base_i[1:0] == OP_HEADER_INDEX_MOD4) &&
        ({1'b0, cmd_param_base_i} < PARAMETER_RECORD_COUNT) &&
        ({1'b0, cmd_param_base_i} < cmd_parameter_used_records_i);
    command_used_range_legal_c =
        (command_expected_end_c <= PARAMETER_RECORD_COUNT) &&
        (command_expected_end_c <= cmd_parameter_used_records_i);
  end

  always_comb begin
    body_index_c = {1'b0, param_base_q} + 12'd1 +
                   {4'b0000, body_ordinal_q};
    expected_body_type_c = ABI2_PARAMETER_TYPE_AFFINE_OC;
    case (profile_q)
      PROFILE_AFFINE:
        expected_body_type_c = ABI2_PARAMETER_TYPE_AFFINE_OC;
      PROFILE_AFFINE_LUT:
        expected_body_type_c =
            ({3'b000, body_ordinal_q} < {3'b000, cout_q}) ?
            ABI2_PARAMETER_TYPE_AFFINE_OC :
            ABI2_PARAMETER_TYPE_LUT_META;
      PROFILE_SSN:
        expected_body_type_c = ABI2_PARAMETER_TYPE_SSN_CG;
      PROFILE_POOL,
      PROFILE_RESADD2,
      PROFILE_RESADD3:
        expected_body_type_c = ABI2_PARAMETER_TYPE_SCALE;
      default:
        expected_body_type_c = ABI2_PARAMETER_TYPE_OP_HEADER;
    endcase

    header_end_c = {1'b0, param_base_q} + 12'd1 +
                   {4'b0000, header_body_count_c};
    header_contract_legal_c =
        (header_output_channels_c == {10'b0, cout_q});
    case (profile_q)
      PROFILE_NONE,
      PROFILE_AFFINE,
      PROFILE_POOL: begin
        header_contract_legal_c = header_contract_legal_c &&
            (header_group_count_c == 0) &&
            (header_branch_count_m1_c == 0) &&
            (header_lut_id_c == 0);
      end
      PROFILE_AFFINE_LUT: begin
        header_contract_legal_c = header_contract_legal_c &&
            (header_group_count_c == 0) &&
            (header_branch_count_m1_c == 0);
      end
      PROFILE_SSN: begin
        header_contract_legal_c = header_contract_legal_c &&
            (header_group_count_c == SSN_GROUP_COUNT) &&
            (header_branch_count_m1_c == 0) &&
            (header_lut_id_c == 0);
      end
      PROFILE_RESADD2: begin
        header_contract_legal_c = header_contract_legal_c &&
            (header_group_count_c == 0) &&
            (header_branch_count_m1_c == 1) &&
            (header_lut_id_c == 0);
      end
      PROFILE_RESADD3: begin
        header_contract_legal_c = header_contract_legal_c &&
            (header_group_count_c == 0) &&
            (header_branch_count_m1_c == 2) &&
            (header_lut_id_c == 0);
      end
      default:
        header_contract_legal_c = 1'b0;
    endcase

    body_scale_legal_c = 1'b1;
    if (profile_q == PROFILE_POOL) begin
      body_scale_legal_c = (scale_branch_id_c == 0) &&
          (((opcode_q == ABI2_OPCODE_AVGPOOL_H) &&
            (scale_divisor_c == hin_q)) ||
           ((opcode_q == ABI2_OPCODE_GAP_W) &&
            (scale_divisor_c == width_q)));
    end else if ((profile_q == PROFILE_RESADD2) ||
                 (profile_q == PROFILE_RESADD3)) begin
      body_scale_legal_c = (scale_divisor_c == 1) &&
                           (scale_branch_id_c == body_ordinal_q[1:0]);
    end

    lut_end_c = {1'b0, lut_base_byte_c} + {1'b0, lut_bytes_c[11:0]};
    body_lut_legal_c = (header_lut_id_q == lut_id_c) &&
                       (lut_end_c <= lut_used_bytes_q) &&
                       (lut_end_c <= LUT_BACKING_SECTION_BYTES);
  end

  assign cmd_ready_o = rst_ni && !flush_i && !hard_flush_i && (state_q == ST_IDLE);
  assign busy_o = (state_q != ST_IDLE);

  assign param_req_valid_o = rst_ni && !flush_i && !hard_flush_i &&
      ((state_q == ST_HEADER_REQ) || (state_q == ST_BODY_REQ));
  assign param_req_index_o = (state_q == ST_HEADER_REQ) ?
                             param_base_q : body_index_c[10:0];
  assign param_rsp_ready_o = rst_ni && !hard_flush_i &&
      (((state_q == ST_HEADER_RSP) && !flush_i) ||
       ((state_q == ST_BODY_RSP) && !flush_i) ||
       (state_q == ST_ABORT_DRAIN));

  assign result_valid_o = rst_ni && !flush_i && !hard_flush_i && (state_q == ST_RESULT);
  assign result_ok_o = result_ok_q;
  assign result_descriptor_index_o = descriptor_index_q;
  assign result_profile_o = profile_q;
  assign result_param_base_o = param_base_q;
  assign result_body_count_o = result_body_count_q;
  assign result_end_exclusive_o = result_end_exclusive_q;
  assign result_error_class_o = result_error_class_q;
  assign result_error_record_index_o = result_error_record_index_q;
  assign result_error_body_ordinal_o = result_error_body_ordinal_q;
  assign result_record_error_detail_o = result_record_error_detail_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q                       <= ST_IDLE;
      descriptor_index_q            <= '0;
      opcode_q                      <= ABI2_OPCODE_NOP;
      profile_q                     <= PROFILE_NONE;
      cout_q                        <= '0;
      hin_q                         <= '0;
      width_q                       <= '0;
      param_base_q                  <= '0;
      parameter_used_records_q      <= '0;
      lut_used_bytes_q              <= '0;
      expected_body_count_q         <= '0;
      body_ordinal_q                <= '0;
      header_lut_id_q               <= '0;
      result_ok_q                   <= 1'b0;
      result_error_class_q          <= ERR_NONE;
      result_error_record_index_q   <= '0;
      result_error_body_ordinal_q   <= 8'hff;
      result_record_error_detail_q  <= '0;
      result_body_count_q           <= '0;
      result_end_exclusive_q        <= '0;
    end else if (flush_i || hard_flush_i) begin
      result_ok_q                  <= 1'b0;
      result_error_class_q         <= ERR_NONE;
      result_record_error_detail_q <= '0;
      body_ordinal_q               <= '0;
      if (hard_flush_i) begin
        state_q <= ST_IDLE;
      end else if ((state_q == ST_HEADER_RSP) || (state_q == ST_BODY_RSP)) begin
        state_q <= ST_ABORT_DRAIN;
      end else if (state_q == ST_ABORT_DRAIN) begin
        if (param_rsp_valid_i && param_rsp_ready_o)
          state_q <= ST_IDLE;
      end else begin
        state_q <= ST_IDLE;
      end
    end else begin
      case (state_q)
        ST_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            descriptor_index_q           <= cmd_descriptor_index_i;
            opcode_q                     <= cmd_opcode_i;
            profile_q                    <= command_profile_c;
            cout_q                       <= cmd_cout_i;
            hin_q                        <= cmd_hin_i;
            width_q                      <= cmd_width_i;
            param_base_q                 <= cmd_param_base_i;
            parameter_used_records_q     <= cmd_parameter_used_records_i;
            lut_used_bytes_q             <= cmd_lut_used_bytes_i;
            expected_body_count_q        <= command_expected_body_count_c;
            body_ordinal_q               <= '0;
            header_lut_id_q              <= '0;
            result_ok_q                  <= 1'b0;
            result_error_class_q         <= ERR_NONE;
            result_error_record_index_q  <= cmd_param_base_i;
            result_error_body_ordinal_q  <= 8'hff;
            result_record_error_detail_q <= '0;
            result_body_count_q          <= command_expected_body_count_c[7:0];
            result_end_exclusive_q       <= command_expected_end_c;

            if (!command_metadata_legal_c) begin
              result_error_class_q <= ERR_COMMAND;
              state_q <= ST_RESULT;
            end else if (!command_base_legal_c) begin
              result_error_class_q <= ERR_HEADER_ADDRESS;
              state_q <= ST_RESULT;
            end else if (!command_used_range_legal_c) begin
              result_error_class_q <= ERR_USED_RANGE;
              state_q <= ST_RESULT;
            end else begin
              state_q <= ST_HEADER_REQ;
            end
          end
        end

        ST_HEADER_REQ: begin
          if (param_req_valid_o && param_req_ready_i)
            state_q <= ST_HEADER_RSP;
        end

        ST_HEADER_RSP: begin
          if (param_rsp_valid_i && param_rsp_ready_o) begin
            result_error_record_index_q <= param_base_q;
            result_error_body_ordinal_q <= 8'hff;
            if (param_rsp_error_i) begin
              result_error_class_q <= ERR_MEMORY;
              state_q <= ST_RESULT;
            end else if (!decoded_record_valid_c) begin
              result_error_class_q <= ERR_RECORD;
              result_record_error_detail_q <= decoded_error_detail_c;
              state_q <= ST_RESULT;
            end else if (decoded_ptype_c != ABI2_PARAMETER_TYPE_OP_HEADER) begin
              result_error_class_q <= ERR_HEADER_TYPE;
              state_q <= ST_RESULT;
            end else if ((header_end_c > PARAMETER_RECORD_COUNT) ||
                         (header_end_c > parameter_used_records_q)) begin
              result_error_class_q <= ERR_USED_RANGE;
              result_body_count_q <= header_body_count_c;
              result_end_exclusive_q <= header_end_c;
              state_q <= ST_RESULT;
            end else if (!header_contract_legal_c) begin
              result_error_class_q <= ERR_HEADER_CONTRACT;
              result_body_count_q <= header_body_count_c;
              result_end_exclusive_q <= header_end_c;
              state_q <= ST_RESULT;
            end else if ({1'b0, header_body_count_c} !=
                         expected_body_count_q) begin
              result_error_class_q <= ERR_BODY_COUNT;
              result_body_count_q <= header_body_count_c;
              result_end_exclusive_q <= header_end_c;
              state_q <= ST_RESULT;
            end else begin
              header_lut_id_q <= header_lut_id_c;
              result_body_count_q <= header_body_count_c;
              result_end_exclusive_q <= header_end_c;
              if (expected_body_count_q == 0) begin
                result_ok_q <= 1'b1;
                state_q <= ST_RESULT;
              end else begin
                body_ordinal_q <= '0;
                state_q <= ST_BODY_REQ;
              end
            end
          end
        end

        ST_BODY_REQ: begin
          if (param_req_valid_o && param_req_ready_i)
            state_q <= ST_BODY_RSP;
        end

        ST_BODY_RSP: begin
          if (param_rsp_valid_i && param_rsp_ready_o) begin
            result_error_record_index_q <= body_index_c[10:0];
            result_error_body_ordinal_q <= body_ordinal_q;
            if (param_rsp_error_i) begin
              result_error_class_q <= ERR_MEMORY;
              state_q <= ST_RESULT;
            end else if (!decoded_record_valid_c) begin
              result_error_class_q <= ERR_RECORD;
              result_record_error_detail_q <= decoded_error_detail_c;
              state_q <= ST_RESULT;
            end else if (decoded_ptype_c != expected_body_type_c) begin
              result_error_class_q <= ERR_BODY_TYPE;
              state_q <= ST_RESULT;
            end else if ((expected_body_type_c == ABI2_PARAMETER_TYPE_SCALE) &&
                         !body_scale_legal_c) begin
              result_error_class_q <= ERR_SCALE_CONTRACT;
              state_q <= ST_RESULT;
            end else if ((expected_body_type_c == ABI2_PARAMETER_TYPE_LUT_META) &&
                         !body_lut_legal_c) begin
              result_error_class_q <= ERR_LUT_CONTRACT;
              state_q <= ST_RESULT;
            end else if ({1'b0, body_ordinal_q} + 9'd1 ==
                         expected_body_count_q) begin
              result_ok_q <= 1'b1;
              state_q <= ST_RESULT;
            end else begin
              body_ordinal_q <= body_ordinal_q + 1'b1;
              state_q <= ST_BODY_REQ;
            end
          end
        end

        ST_RESULT: begin
          if (result_valid_o && result_ready_i)
            state_q <= ST_IDLE;
        end

        ST_ABORT_DRAIN: begin
          if (param_rsp_valid_i && param_rsp_ready_o)
            state_q <= ST_IDLE;
        end

        default: state_q <= ST_IDLE;
      endcase
    end
  end

endmodule
