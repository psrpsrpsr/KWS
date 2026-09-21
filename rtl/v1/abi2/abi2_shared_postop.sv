`timescale 1ns/1ps

// Shared ABI2/W8A8 post-operation pipeline.
//
// Numeric contract (OUTPUT_MATH_VERSION=1):
//   AFFINE_OC : RNE(((ACC32 + optional bias32) * multiplier32), shift)
//   SSN_CG    : RNE((ACC32 * multiplier32 + offset64), shift)
//   SCALE     : RNE((ACC32 * multiplier32), shift)
//   RESADD    : align two/three scaled A8 branches in INT64, add, then RNE
// Every path applies optional ReLU before signed-A8 saturation.  A SiLU layer
// uses the saturated A8 value as LUT index (value + 128), exactly matching the
// frozen Python reference.  There is no A24-to-A8 precision bridge here.
//
// The parameter program must have passed abi2_param_program_reader before the
// command reaches this block.  Records are nevertheless decoded again at use
// time so memory/protocol corruption cannot silently become an output.
//
// RESADD has a deliberately explicit sideband.  The common ACC32 packet still
// carries identity, lane validity, destination, coordinates and last_elem;
// resadd_branch{0,1,2}_i carry graph-order A8 values for the same lanes:
//   branch 0 = pointwise F1, branch 1 = spatial full-H,
//   branch 2 = previous-block shortcut (only when has_shortcut is set).
// This avoids narrowing the aligned INT64 numerator through ACC32.
module abi2_shared_postop (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,
  // Common-domain cancellation: responders/Macro cancel the same requests.
  input  logic                                      hard_flush_i,

  input  logic                                      cmd_valid_i,
  output logic                                      cmd_ready_o,
  input  abi2_runtime_pkg::abi2_op_command_t        cmd_i,

  input  logic                                      acc_valid_i,
  output logic                                      acc_ready_o,
  input  abi2_runtime_pkg::abi2_acc32_packet_t      acc_i,
  input  kws_npu_abi2_pkg::act8_t
      [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]       resadd_branch0_i,
  input  kws_npu_abi2_pkg::act8_t
      [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]       resadd_branch1_i,
  input  kws_npu_abi2_pkg::act8_t
      [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]       resadd_branch2_i,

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

  output logic                                      commit_valid_o,
  input  logic                                      commit_ready_i,
  output abi2_runtime_pkg::abi2_a8_commit_packet_t  commit_o,

  output logic                                      error_valid_o,
  input  logic                                      error_ready_i,
  output abi2_runtime_pkg::abi2_runtime_error_t     error_o,

  // Per-command count of values clipped before an optional SiLU LUT.  It is
  // cleared on command acceptance and retained after successful retirement.
  output logic [31:0]                               saturation_count_o,
  output logic                                      busy_o
);

  import kws_npu_abi2_pkg::*;
  logic cancel_c;
  assign cancel_c = flush_i || hard_flush_i;
  import abi2_runtime_pkg::*;

  localparam logic [7:0] DETAIL_UNSUPPORTED_OPCODE = 8'h01;
  localparam logic [7:0] DETAIL_PACKET_IDENTITY    = 8'h02;
  localparam logic [7:0] DETAIL_PACKET_METADATA    = 8'h03;
  localparam logic [7:0] DETAIL_PARAMETER_MEMORY   = 8'h04;
  localparam logic [7:0] DETAIL_PARAMETER_RECORD   = 8'h05;
  localparam logic [7:0] DETAIL_PARAMETER_TYPE     = 8'h06;
  localparam logic [7:0] DETAIL_PARAMETER_INDEX    = 8'h07;
  localparam logic [7:0] DETAIL_ARITHMETIC         = 8'h08;
  localparam logic [7:0] DETAIL_LUT_MEMORY         = 8'h09;
  localparam logic [7:0] DETAIL_RESADD_SCALE       = 8'h0a;
  localparam logic [7:0] DETAIL_RESADD_OVERFLOW    = 8'h0b;

  // Keep all stage-5S encodings; packet-check stages append.
  typedef enum logic [4:0] {
    ST_IDLE,
    ST_PREP_REQ,
    ST_PREP_RSP,
    ST_PACKET,
    ST_PARAM_REQ,
    ST_PARAM_RSP,
    ST_NUM_CAPTURE,
    ST_LUT_REQ,
    ST_LUT_RSP,
    ST_OUTPUT,
    ST_ERROR,
    ST_ABORT_PARAM,
    ST_ABORT_LUT,
    ST_CFG_MAX,
    ST_CFG_DELTA,
    ST_ROUND_CLIP_CAPTURE,
    ST_APPLY,
    ST_RNE_PREP_CAPTURE,
    ST_RNE_ROUND_CAPTURE,
    ST_RESADD_MUL_CAPTURE,
    ST_RESADD_ALIGN_CAPTURE,
    ST_RESADD_PREFIX_CAPTURE,
    ST_PACKET_BASE_CAPTURE,
    ST_PACKET_OFFSET_CAPTURE,
    ST_PACKET_INDEX_CAPTURE,
    ST_PACKET_CHECK_APPLY
  } state_e;

  typedef enum logic {
    PREP_LUT_META,
    PREP_RESADD_SCALE
  } prep_kind_e;

  state_e state_q;
  prep_kind_e prep_kind_q;
  abi2_op_command_t cmd_q;
  abi2_acc32_packet_t packet_q;
  abi2_a8_commit_packet_t commit_q;
  abi2_runtime_error_t error_q;

  act8_t [SPAD_BANK_COUNT-1:0] resadd_branch0_q;
  act8_t [SPAD_BANK_COUNT-1:0] resadd_branch1_q;
  act8_t [SPAD_BANK_COUNT-1:0] resadd_branch2_q;
  abi2_parameter_record_raw_t [SPAD_BANK_COUNT-1:0] lane_record_q;
  abi2_parameter_record_raw_t [RESADD_MAX_BRANCHES-1:0] scale_record_q;
  act8_t [SPAD_BANK_COUNT-1:0] pre_lut_q;

  logic [SPAD_BANK_COUNT-1:0] pending_lane_q;
  logic [1:0] current_lane_q;
  logic [1:0] prep_ordinal_q;
  abi2_param_index_t prep_index_q;
  logic [11:0] lut_base_q;
  logic [31:0] saturation_count_q;

  // One packet remains owned until OUTPUT/ERROR. The FSM is the validity
  // token; cmd_q/packet_q retain all identity, mask, address and last metadata.
  // No same-cycle arithmetic error is allowed to gate candidate capture.
  logic [PARAM_SCALE_SHIFT_WIDTH-1:0] common_shift_q;
  logic [RESADD_MAX_BRANCHES-1:0][PARAM_SCALE_SHIFT_WIDTH-1:0]
      branch_delta_q;
  numerator64_t [SPAD_BANK_COUNT-1:0] num_candidate_q;
  logic [SPAD_BANK_COUNT-1:0][PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] num_shift_q;
  logic [SPAD_BANK_COUNT-1:0] num_error_q;
  typedef logic signed [39:0] resadd_product_t;
  typedef logic signed [127:0] resadd_wide_t;
  resadd_product_t [SPAD_BANK_COUNT-1:0][RESADD_MAX_BRANCHES-1:0]
      resadd_product_q;
  resadd_wide_t [SPAD_BANK_COUNT-1:0][RESADD_MAX_BRANCHES-1:0]
      resadd_term_q;
  resadd_wide_t [SPAD_BANK_COUNT-1:0] resadd_prefix01_q;
  logic [SPAD_BANK_COUNT-1:0] resadd_prefix_error_q;
  numerator64_t [SPAD_BANK_COUNT-1:0] rne_quotient_q;
  logic [SPAD_BANK_COUNT-1:0] rne_increment_q;
  logic [SPAD_BANK_COUNT-1:0] rne_prep_error_q;
  numerator64_t [SPAD_BANK_COUNT-1:0] rne_rounded_q;
  logic [SPAD_BANK_COUNT-1:0] rne_round_error_q;
  act8_t [SPAD_BANK_COUNT-1:0] result_candidate_q;
  logic [2:0] result_saturation_q;
  logic result_error_q;

  // Shared scalar decoder for command-preload responses.
  logic prep_record_valid_c;
  logic [7:0] prep_record_error_detail_c;
  abi2_parameter_type_e prep_ptype_c;
  logic [PARAMETER_TYPE_LSB-PARAMETER_VERSION_LSB-1:0]
      prep_pversion_unused_c;
  acc32_t prep_scale_multiplier_c;
  logic [PARAM_SCALE_SHIFT_WIDTH-1:0] prep_scale_shift_c;
  logic [PARAM_SCALE_DIVISOR_WIDTH-1:0] prep_scale_divisor_c;
  logic [PARAM_SCALE_BRANCH_ID_WIDTH-1:0] prep_scale_branch_id_c;
  logic [PARAM_LUT_META_LUT_BASE_BYTE_WIDTH-1:0] prep_lut_base_c;
  logic [PARAM_LUT_META_LUT_BYTES_WIDTH-1:0] prep_lut_bytes_c;

  abi2_param_record_decode u_prep_decode (
    .record_i                         (parameter_rsp_record_i),
    .record_valid_o                   (prep_record_valid_c),
    .error_detail_o                   (prep_record_error_detail_c),
    .ptype_o                          (prep_ptype_c),
    .pversion_o                       (prep_pversion_unused_c),
    .op_header_op_profile_o           (),
    .op_header_body_count_o           (),
    .op_header_lut_id_o               (),
    .op_header_branch_count_m1_o      (),
    .op_header_output_channels_o      (),
    .op_header_group_count_o          (),
    .affine_bias_o                    (),
    .affine_multiplier_o              (),
    .affine_shift_o                   (),
    .affine_flags_o                   (),
    .ssn_multiplier_o                 (),
    .ssn_offset_o                     (),
    .ssn_shift_o                      (),
    .ssn_flags_o                      (),
    .scale_multiplier_o               (prep_scale_multiplier_c),
    .scale_shift_o                    (prep_scale_shift_c),
    .scale_divisor_o                  (prep_scale_divisor_c),
    .scale_branch_id_o                (prep_scale_branch_id_c),
    .scale_flags_o                    (),
    .lut_base_byte_o                  (prep_lut_base_c),
    .lut_id_o                         (),
    .lut_bytes_o                      (prep_lut_bytes_c),
    .lut_hash32_o                     ()
  );

  function automatic logic supported_opcode(input abi2_opcode_e opcode);
    begin
      unique case (opcode)
        ABI2_OPCODE_CONV2D,
        ABI2_OPCODE_PWCONV,
        ABI2_OPCODE_DWCONV,
        ABI2_OPCODE_AVGPOOL_H,
        ABI2_OPCODE_GAP_W,
        ABI2_OPCODE_RESADD,
        ABI2_OPCODE_FC: supported_opcode = 1'b1;
        default:        supported_opcode = 1'b0;
      endcase
    end
  endfunction

  function automatic logic supported_profile(
    input abi2_decoded_descriptor_t descriptor
  );
    logic legal;
    begin
      legal = !descriptor.fuse_bn &&
              !(descriptor.fuse_relu && descriptor.fuse_silu);
      unique case (descriptor.opcode)
        ABI2_OPCODE_CONV2D,
        ABI2_OPCODE_PWCONV,
        ABI2_OPCODE_FC:
          legal = legal && !descriptor.fuse_ssn &&
                  !descriptor.has_shortcut;
        ABI2_OPCODE_DWCONV:
          legal = legal && !descriptor.has_shortcut &&
                  !(descriptor.fuse_ssn && descriptor.fuse_silu) &&
                  !(descriptor.fuse_ssn && descriptor.fuse_bias);
        ABI2_OPCODE_AVGPOOL_H,
        ABI2_OPCODE_GAP_W:
          legal = legal && !descriptor.fuse_bias &&
                  !descriptor.fuse_ssn && !descriptor.fuse_silu &&
                  !descriptor.has_shortcut;
        ABI2_OPCODE_RESADD:
          legal = legal && !descriptor.fuse_bias &&
                  !descriptor.fuse_ssn && !descriptor.fuse_silu;
        default: legal = 1'b0;
      endcase
      supported_profile = legal;
    end
  endfunction

  function automatic abi2_parameter_type_e expected_ptype(
    input abi2_decoded_descriptor_t descriptor
  );
    begin
      unique case (descriptor.opcode)
        ABI2_OPCODE_CONV2D,
        ABI2_OPCODE_PWCONV,
        ABI2_OPCODE_FC:
          expected_ptype = ABI2_PARAMETER_TYPE_AFFINE_OC;
        ABI2_OPCODE_DWCONV:
          expected_ptype = descriptor.fuse_ssn ?
              ABI2_PARAMETER_TYPE_SSN_CG : ABI2_PARAMETER_TYPE_AFFINE_OC;
        ABI2_OPCODE_AVGPOOL_H,
        ABI2_OPCODE_GAP_W,
        ABI2_OPCODE_RESADD:
          expected_ptype = ABI2_PARAMETER_TYPE_SCALE;
        default:
          expected_ptype = ABI2_PARAMETER_TYPE_OP_HEADER;
      endcase
    end
  endfunction

  function automatic logic [1:0] first_lane(
    input logic [SPAD_BANK_COUNT-1:0] mask
  );
    logic found;
    begin
      first_lane = '0;
      found = 1'b0;
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        if (mask[lane] && !found) begin
          first_lane = lane[1:0];
          found = 1'b1;
        end
      end
    end
  endfunction

  function automatic act8_t saturate_a8(input numerator64_t value);
    begin
      if (value > numerator64_t'(A8_MAX))
        saturate_a8 = act8_t'(A8_MAX);
      else if (value < numerator64_t'(A8_MIN))
        saturate_a8 = act8_t'(A8_MIN);
      else
        saturate_a8 = act8_t'(value);
    end
  endfunction

  // Scalar records are decoded on the response handshake below.  Arithmetic
  // retains every 33/65-bit guard. Numerator, rounding and architectural
  // publication are separated by real sampling edges below.

  // Packet E0 owns packet_q/sidebands. E1 captures group, lane base and
  // independent contract errors; E2 captures group*Cout; E3 checks each
  // full-width index; E4 alone chooses ERROR or the existing execution path.
  // The existing FSM is the validity token: no additional wide packet bank.
  // Preserve the 12-bit comparison (NOT modulo 2048): maximum encoded sum
  // is 2047+1+4*63+63=2363. Extend BEFORE every operation.
  localparam int unsigned PACKET_INDEX_W = ABI2_PARAM_INDEX_WIDTH + 1;
  localparam int unsigned PACKET_OFFSET_W = ABI2_SSN_GROUP_WIDTH + ABI2_CHANNEL_WIDTH;
  typedef logic [PACKET_INDEX_W-1:0] packet_index_sum_t;
  typedef logic [PACKET_OFFSET_W-1:0] packet_offset_t;
  packet_index_sum_t [SPAD_BANK_COUNT-1:0] packet_lane_base_c, packet_lane_base_q;
  logic [ABI2_SSN_GROUP_WIDTH-1:0] packet_group_q;
  packet_offset_t packet_offset_q;
  logic packet_identity_bad_c, packet_identity_bad_q;
  logic packet_height_bad_q;
  logic [SPAD_BANK_COUNT-1:0] packet_channel_bad_c, packet_channel_bad_q;
  logic [SPAD_BANK_COUNT-1:0] packet_index_bad_c, packet_index_bad_q;

  always_comb begin : p_packet_base
    packet_identity_bad_c =
        (packet_q.job_id != cmd_q.job_id) ||
        (packet_q.op_tag != cmd_q.op_tag) ||
        (packet_q.descriptor_index != cmd_q.descriptor_index);
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      packet_lane_base_c[lane] = packet_index_sum_t'(cmd_q.descriptor.param_base) +
                                  packet_index_sum_t'(1);
      if ((expected_ptype(cmd_q.descriptor) == ABI2_PARAMETER_TYPE_AFFINE_OC) ||
          (expected_ptype(cmd_q.descriptor) == ABI2_PARAMETER_TYPE_SSN_CG)) begin
        packet_lane_base_c[lane] = packet_lane_base_c[lane] +
                                    packet_index_sum_t'(packet_q.oc[lane]);
      end
      packet_channel_bad_c[lane] = packet_q.lane_valid[lane] &&
                                  (packet_q.oc[lane] >= cmd_q.descriptor.cout);
    end
  end

  always_comb begin : p_packet_index
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      packet_index_bad_c[lane] = packet_q.lane_valid[lane] &&
          (cmd_q.descriptor.opcode != ABI2_OPCODE_RESADD) &&
          ((packet_lane_base_q[lane] + packet_index_sum_t'(packet_offset_q)) !=
           packet_index_sum_t'(packet_q.param_index[lane]));
    end
  end

  logic [SPAD_BANK_COUNT-1:0] normal_error_c;
  numerator64_t [SPAD_BANK_COUNT-1:0] normal_numerator_c;
  logic [SPAD_BANK_COUNT-1:0][PARAM_AFFINE_OC_SHIFT_WIDTH-1:0]
      normal_shift_c;

  always_comb begin : p_normal_math
    logic signed [31:0] bias;
    logic signed [31:0] multiplier;
    logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] shift;
    logic signed [63:0] offset;
    logic signed [32:0] accumulator_full;
    logic signed [63:0] operand_a;
    logic signed [63:0] operand_b;
    logic signed [63:0] product;
    logic signed [64:0] numerator_full;
    numerator64_t numerator;
    normal_error_c = '0;
    normal_numerator_c = '0;
    normal_shift_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      bias = '0;
      multiplier = '0;
      shift = '0;
      offset = '0;
      accumulator_full = '0;
      operand_a = '0;
      operand_b = '0;
      product = '0;
      numerator_full = '0;
      numerator = '0;
      if (packet_q.lane_valid[lane]) begin
        unique case (expected_ptype(cmd_q.descriptor))
          ABI2_PARAMETER_TYPE_AFFINE_OC: begin
            bias = cmd_q.descriptor.fuse_bias ?
                $signed(lane_record_q[lane][PARAM_AFFINE_OC_BIAS_LSB +:
                    PARAM_AFFINE_OC_BIAS_WIDTH]) : '0;
            multiplier = $signed(lane_record_q[lane]
                [PARAM_AFFINE_OC_MULTIPLIER_LSB +:
                 PARAM_AFFINE_OC_MULTIPLIER_WIDTH]);
            shift = lane_record_q[lane][PARAM_AFFINE_OC_SHIFT_LSB +:
                PARAM_AFFINE_OC_SHIFT_WIDTH];
            accumulator_full =
                $signed({packet_q.lane_data[lane][ACCUMULATOR_BITS-1],
                         packet_q.lane_data[lane]}) +
                $signed({bias[ACCUMULATOR_BITS-1], bias});
            operand_a = {{(64-33){accumulator_full[32]}}, accumulator_full};
            operand_b = {{32{multiplier[31]}}, multiplier};
            numerator_full = $signed({operand_a[63], operand_a}) *
                             $signed({operand_b[63], operand_b});
            if ((accumulator_full[32] != accumulator_full[31]) ||
                (numerator_full[64] != numerator_full[63])) begin
              normal_error_c[lane] = 1'b1;
            end
            numerator = numerator_full[63:0];
          end

          ABI2_PARAMETER_TYPE_SSN_CG: begin
            multiplier = $signed(lane_record_q[lane]
                [PARAM_SSN_CG_MULTIPLIER_LSB +:
                 PARAM_SSN_CG_MULTIPLIER_WIDTH]);
            offset = $signed(lane_record_q[lane][PARAM_SSN_CG_OFFSET_LSB +:
                PARAM_SSN_CG_OFFSET_WIDTH]);
            shift = lane_record_q[lane][PARAM_SSN_CG_SHIFT_LSB +:
                PARAM_SSN_CG_SHIFT_WIDTH];
            operand_a = {{32{packet_q.lane_data[lane][31]}},
                         packet_q.lane_data[lane]};
            operand_b = {{32{multiplier[31]}}, multiplier};
            product = operand_a * operand_b;
            numerator_full =
                $signed({product[63], product}) +
                $signed({offset[63], offset});
            if (numerator_full[64] != numerator_full[63])
              normal_error_c[lane] = 1'b1;
            numerator = numerator_full[63:0];
          end

          ABI2_PARAMETER_TYPE_SCALE: begin
            multiplier = $signed(lane_record_q[lane]
                [PARAM_SCALE_MULTIPLIER_LSB +:
                 PARAM_SCALE_MULTIPLIER_WIDTH]);
            shift = lane_record_q[lane][PARAM_SCALE_SHIFT_LSB +:
                PARAM_SCALE_SHIFT_WIDTH];
            operand_a = {{32{packet_q.lane_data[lane][31]}},
                         packet_q.lane_data[lane]};
            operand_b = {{32{multiplier[31]}}, multiplier};
            product = operand_a * operand_b;
            numerator = product;
          end

          default: begin
            normal_error_c[lane] = 1'b1;
          end
        endcase

        // Invalid candidates are speculative only; ST_APPLY suppresses the
        // complete packet. Do not chain one lane's error into another lane.
        normal_numerator_c[lane] = numerator;
        normal_shift_c[lane] = shift;
      end
    end
  end

  // Exact RESADD alignment/reduction.  A 128-bit implementation temporary
  // makes a potential INT64 overflow observable before any narrowing.
  logic [SPAD_BANK_COUNT-1:0] resadd_error_c;
  numerator64_t [SPAD_BANK_COUNT-1:0] resadd_numerator_c;
  logic [PARAM_SCALE_SHIFT_WIDTH-1:0] common_shift_c;

  // Command-static work, captured after the final validated SCALE record.
  // Two branches must never include a stale third record from an older job.
  always_comb begin : p_resadd_config
    common_shift_c = '0;
    for (integer branch = 0; branch < RESADD_MAX_BRANCHES;
         branch = branch + 1) begin
      if (((branch < 2) || cmd_q.descriptor.has_shortcut) &&
          (scale_record_q[branch][PARAM_SCALE_SHIFT_LSB +:
              PARAM_SCALE_SHIFT_WIDTH] > common_shift_c)) begin
        common_shift_c = scale_record_q[branch][PARAM_SCALE_SHIFT_LSB +:
            PARAM_SCALE_SHIFT_WIDTH];
      end
    end
  end

  resadd_product_t [SPAD_BANK_COUNT-1:0][RESADD_MAX_BRANCHES-1:0]
      resadd_product_c;
  resadd_wide_t [SPAD_BANK_COUNT-1:0][RESADD_MAX_BRANCHES-1:0]
      resadd_term_c;
  resadd_wide_t [SPAD_BANK_COUNT-1:0] resadd_prefix01_c;
  logic [SPAD_BANK_COUNT-1:0] resadd_prefix_error_c;

  function automatic logic resadd_fits_int64(input resadd_wide_t value);
    resadd_fits_int64 = value[127:64] == {64{value[63]}};
  endfunction

  // Full signed A8 x signed32 products. Validated RESADD multipliers are
  // nonnegative, but preserve the original complete 40-bit signed result.
  always_comb begin : p_resadd_multiply
    logic signed [31:0] multiplier;
    logic signed [7:0] branch_value;
    multiplier = '0;
    branch_value = '0;
    resadd_product_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      if (packet_q.lane_valid[lane]) begin
        for (integer branch = 0; branch < RESADD_MAX_BRANCHES;
             branch = branch + 1) begin
          if ((branch < 2) || cmd_q.descriptor.has_shortcut) begin
            multiplier = $signed(scale_record_q[branch]
                [PARAM_SCALE_MULTIPLIER_LSB +: PARAM_SCALE_MULTIPLIER_WIDTH]);
            unique case (branch)
              0: branch_value = resadd_branch0_q[lane];
              1: branch_value = resadd_branch1_q[lane];
              default: branch_value = resadd_branch2_q[lane];
            endcase
            resadd_product_c[lane][branch] =
                $signed({{32{branch_value[7]}}, branch_value}) *
                $signed({{8{multiplier[31]}}, multiplier});
          end
        end
      end
    end
  end

  // Extend BEFORE shifting. All 128 bits are retained: a term outside
  // INT64 can still legally cancel against the preceding valid prefix.
  always_comb begin : p_resadd_align
    resadd_product_t product;
    resadd_wide_t extended;
    product = '0;
    extended = '0;
    resadd_term_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      for (integer branch = 0; branch < RESADD_MAX_BRANCHES;
           branch = branch + 1) begin
        if (packet_q.lane_valid[lane] &&
            ((branch < 2) || cmd_q.descriptor.has_shortcut)) begin
          product = $signed(resadd_product_q[lane][branch]);
          extended = {{88{product[39]}}, product};
          resadd_term_c[lane][branch] = extended <<< branch_delta_q[branch];
        end
      end
    end
  end

  always_comb begin : p_resadd_prefix01
    resadd_wide_t term0;
    resadd_wide_t prefix01;
    term0 = '0;
    prefix01 = '0;
    resadd_prefix01_c = '0;
    resadd_prefix_error_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      if (packet_q.lane_valid[lane]) begin
        term0 = $signed(resadd_term_q[lane][0]);
        prefix01 = term0 + $signed(resadd_term_q[lane][1]);
        resadd_prefix01_c[lane] = prefix01;
        // Both graph-order prefixes matter. Do NOT check term1 alone or
        // discard prefix0 overflow when prefix01 returns to INT64 range.
        resadd_prefix_error_c[lane] = !resadd_fits_int64(term0) ||
                                     !resadd_fits_int64(prefix01);
      end
    end
  end

  always_comb begin : p_resadd_final
    resadd_wide_t final_prefix;
    final_prefix = '0;
    resadd_error_c = '0;
    resadd_numerator_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      if (packet_q.lane_valid[lane]) begin
        final_prefix = $signed(resadd_prefix01_q[lane]);
        if (cmd_q.descriptor.has_shortcut)
          final_prefix = final_prefix + $signed(resadd_term_q[lane][2]);
        resadd_numerator_c[lane] = final_prefix[63:0];
        resadd_error_c[lane] = resadd_prefix_error_q[lane] ||
                              !resadd_fits_int64(final_prefix);
      end
    end
  end

  numerator64_t [SPAD_BANK_COUNT-1:0] rne_quotient_c;
  logic [SPAD_BANK_COUNT-1:0] rne_increment_c;

  // For s > 0, signed arithmetic shift is floor(value / 2**s), and the
  // original two's-complement low s bits are its NONNEGATIVE remainder.
  // Nearest-even therefore increments the floor quotient iff the guard bit
  // and (sticky OR quotient parity) are set, for both positive and negative
  // values. No absolute value, wide remainder subtract, or sign restore.
  always_comb begin : p_rne_prepare
    numerator64_t value;
    numerator64_t quotient;
    logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] shift;
    logic [63:0] sticky_mask;
    logic guard_bit;
    logic sticky_bit;
    rne_quotient_c = '0;
    rne_increment_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      value = $signed(num_candidate_q[lane]);
      shift = num_shift_q[lane];
      quotient = $signed(value) >>> shift;
      sticky_mask = '0;
      guard_bit = 1'b0;
      sticky_bit = 1'b0;
      // s == 0 returns the original signed64 value with increment == 0.
      // Keep s-1 indexing inside this branch to avoid an invalid bit index.
      if (shift != 0) begin
        guard_bit = value[shift - 6'd1];
        // Seven-bit shift distance is essential: s == 1 must shift by 64
        // (zero sticky mask), not wrap to zero and select every value bit.
        // s == 63 selects exactly value[61:0], below guard value[62].
        sticky_mask = 64'hffff_ffff_ffff_ffff >>
                      (7'd65 - {1'b0, shift});
        sticky_bit = |($unsigned(value) & sticky_mask);
      end
      rne_quotient_c[lane] = quotient;
      rne_increment_c[lane] = guard_bit && (sticky_bit || quotient[0]);
    end
  end

  act8_t [SPAD_BANK_COUNT-1:0] rounded_result_c;
  logic [2:0] rounded_saturation_c;

  // RNE has already rounded exactly once into signed64. This stage performs
  // only ReLU and A8 clipping; it cannot feed a rounding carry chain.
  always_comb begin : p_round_clip
    numerator64_t rounded;
    numerator64_t activated;
    rounded = '0;
    activated = '0;
    rounded_result_c = '0;
    rounded_saturation_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      if (packet_q.lane_valid[lane]) begin
        rounded = rne_rounded_q[lane];
        activated = (cmd_q.descriptor.fuse_relu && rounded[NUMERATOR_BITS-1]) ?
                    '0 : rounded;
        rounded_result_c[lane] = saturate_a8(activated);
        if ((activated > numerator64_t'(A8_MAX)) ||
            (activated < numerator64_t'(A8_MIN))) begin
          rounded_saturation_c = rounded_saturation_c + 1'b1;
        end
      end
    end
  end

  logic [SPAD_BANK_COUNT-1:0] pending_after_current_c;
  logic [31:0] saturation_sum_c;
  logic saturation_sum_overflow_c;

  always_comb begin
    pending_after_current_c = pending_lane_q;
    pending_after_current_c[current_lane_q] = 1'b0;
    saturation_sum_c = saturation_count_q + {29'd0, result_saturation_q};
    saturation_sum_overflow_c = saturation_sum_c < saturation_count_q;
  end

  assign cmd_ready_o = rst_ni && !cancel_c && (state_q == ST_IDLE);
  assign acc_ready_o = rst_ni && !cancel_c && (state_q == ST_PACKET);
  assign busy_o = state_q != ST_IDLE;

  assign parameter_req_valid_o = rst_ni && !cancel_c &&
      ((state_q == ST_PREP_REQ) || (state_q == ST_PARAM_REQ));
  assign parameter_req_index_o = (state_q == ST_PREP_REQ) ?
                                 prep_index_q :
                                 packet_q.param_index[current_lane_q];
  assign parameter_rsp_ready_o = rst_ni && !hard_flush_i &&
      (((state_q == ST_PREP_RSP) && !cancel_c) ||
       ((state_q == ST_PARAM_RSP) && !cancel_c) ||
       (state_q == ST_ABORT_PARAM) ||
       (cancel_c && ((state_q == ST_PREP_RSP) ||
                    (state_q == ST_PARAM_RSP))));

  assign lut_req_valid_o = rst_ni && !cancel_c && (state_q == ST_LUT_REQ);
  // XORing the sign bit is the exact two's-complement implementation of
  // int(pre_lut)+128 over the complete signed-A8 domain.
  assign lut_req_addr_o = lut_base_q +
      {4'b0000, (pre_lut_q[current_lane_q] ^ 8'h80)};
  assign lut_rsp_ready_o = rst_ni && !hard_flush_i &&
      (((state_q == ST_LUT_RSP) && !cancel_c) ||
       (state_q == ST_ABORT_LUT) ||
       (cancel_c && (state_q == ST_LUT_RSP)));

  assign commit_valid_o = rst_ni && !cancel_c && (state_q == ST_OUTPUT);
  assign commit_o = commit_q;
  assign error_valid_o = rst_ni && !cancel_c && (state_q == ST_ERROR);
  assign error_o = error_q;
  assign saturation_count_o = saturation_count_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_control
    logic [SPAD_BANK_COUNT-1:0] initial_pending;
    logic [31:0] next_saturation;
    if (!rst_ni) begin
      state_q <= ST_IDLE;
      prep_kind_q <= PREP_LUT_META;
      cmd_q <= '0;
      packet_q <= '0;
      packet_lane_base_q <= '0;
      packet_group_q <= '0;
      packet_offset_q <= '0;
      packet_identity_bad_q <= 1'b0;
      packet_height_bad_q <= 1'b0;
      packet_channel_bad_q <= '0;
      packet_index_bad_q <= '0;
      commit_q <= '0;
      error_q <= '0;
      pending_lane_q <= '0;
      current_lane_q <= '0;
      prep_ordinal_q <= '0;
      prep_index_q <= '0;
      lut_base_q <= '0;
      saturation_count_q <= '0;
      common_shift_q <= '0;
      branch_delta_q <= '0;
      num_candidate_q <= '0;
      num_shift_q <= '0;
      num_error_q <= '0;
      resadd_product_q <= '0;
      resadd_term_q <= '0;
      resadd_prefix01_q <= '0;
      resadd_prefix_error_q <= '0;
      rne_quotient_q <= '0;
      rne_increment_q <= '0;
      rne_prep_error_q <= '0;
      rne_rounded_q <= '0;
      rne_round_error_q <= '0;
      result_candidate_q <= '0;
      result_saturation_q <= '0;
      result_error_q <= 1'b0;
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        resadd_branch0_q[lane] <= '0;
        resadd_branch1_q[lane] <= '0;
        resadd_branch2_q[lane] <= '0;
        lane_record_q[lane] <= '0;
        pre_lut_q[lane] <= '0;
      end
      for (integer branch = 0; branch < RESADD_MAX_BRANCHES;
           branch = branch + 1) begin
        scale_record_q[branch] <= '0;
      end
    end else if (cancel_c) begin
      pending_lane_q <= '0;
      saturation_count_q <= '0;
      if (hard_flush_i) begin
        state_q <= ST_IDLE;
      end else if ((state_q == ST_PREP_RSP) || (state_q == ST_PARAM_RSP)) begin
        state_q <= (parameter_rsp_valid_i && parameter_rsp_ready_o) ?
                   ST_IDLE : ST_ABORT_PARAM;
      end else if (state_q == ST_LUT_RSP) begin
        state_q <= (lut_rsp_valid_i && lut_rsp_ready_o) ?
                   ST_IDLE : ST_ABORT_LUT;
      end else if (state_q == ST_ABORT_PARAM) begin
        if (parameter_rsp_valid_i && parameter_rsp_ready_o)
          state_q <= ST_IDLE;
      end else if (state_q == ST_ABORT_LUT) begin
        if (lut_rsp_valid_i && lut_rsp_ready_o)
          state_q <= ST_IDLE;
      end else begin
        state_q <= ST_IDLE;
      end
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            cmd_q <= cmd_i;
            saturation_count_q <= '0;
            error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
            error_q.detail <= DETAIL_UNSUPPORTED_OPCODE;
            error_q.descriptor_index <= cmd_i.descriptor_index;
            if (!supported_opcode(cmd_i.descriptor.opcode) ||
                !supported_profile(cmd_i.descriptor)) begin
              state_q <= ST_ERROR;
            end else if (cmd_i.descriptor.fuse_silu) begin
              prep_kind_q <= PREP_LUT_META;
              prep_ordinal_q <= '0;
              prep_index_q <= cmd_i.descriptor.param_base + 1'b1 +
                              cmd_i.descriptor.cout;
              state_q <= ST_PREP_REQ;
            end else if (cmd_i.descriptor.opcode == ABI2_OPCODE_RESADD) begin
              prep_kind_q <= PREP_RESADD_SCALE;
              prep_ordinal_q <= '0;
              prep_index_q <= cmd_i.descriptor.param_base + 1'b1;
              state_q <= ST_PREP_REQ;
            end else begin
              state_q <= ST_PACKET;
            end
          end
        end

        ST_PREP_REQ: begin
          if (parameter_req_valid_o && parameter_req_ready_i)
            state_q <= ST_PREP_RSP;
        end

        ST_PREP_RSP: begin
          if (parameter_rsp_valid_i && parameter_rsp_ready_o) begin
            if (parameter_rsp_error_i) begin
              error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
              error_q.detail <= DETAIL_PARAMETER_MEMORY;
              error_q.descriptor_index <= cmd_q.descriptor_index;
              state_q <= ST_ERROR;
            end else if (!prep_record_valid_c) begin
              error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
              error_q.detail <= DETAIL_PARAMETER_RECORD;
              error_q.descriptor_index <= cmd_q.descriptor_index;
              state_q <= ST_ERROR;
            end else if (prep_kind_q == PREP_LUT_META) begin
              if ((prep_ptype_c != ABI2_PARAMETER_TYPE_LUT_META) ||
                  (prep_lut_bytes_c != LUT_ENTRY_COUNT)) begin
                error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
                error_q.detail <= DETAIL_PARAMETER_TYPE;
                error_q.descriptor_index <= cmd_q.descriptor_index;
                state_q <= ST_ERROR;
              end else begin
                lut_base_q <= prep_lut_base_c;
                state_q <= ST_PACKET;
              end
            end else begin
              if ((prep_ptype_c != ABI2_PARAMETER_TYPE_SCALE) ||
                  (prep_scale_multiplier_c < 0) ||
                  (prep_scale_divisor_c != 1) ||
                  (prep_scale_branch_id_c != prep_ordinal_q)) begin
                error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
                error_q.detail <= DETAIL_RESADD_SCALE;
                error_q.descriptor_index <= cmd_q.descriptor_index;
                state_q <= ST_ERROR;
              end else begin
                scale_record_q[prep_ordinal_q] <= parameter_rsp_record_i;
                if (prep_ordinal_q + 1'b1 ==
                    (cmd_q.descriptor.has_shortcut ? 3 : 2)) begin
                  // The last record becomes visible after this edge. Never
                  // compute max/deltas from the old scale_record_q here.
                  state_q <= ST_CFG_MAX;
                end else begin
                  prep_ordinal_q <= prep_ordinal_q + 1'b1;
                  prep_index_q <= prep_index_q + 1'b1;
                  state_q <= ST_PREP_REQ;
                end
              end
            end
          end
        end

        ST_CFG_MAX: begin
          common_shift_q <= common_shift_c;
          state_q <= ST_CFG_DELTA;
        end

        ST_CFG_DELTA: begin
          for (integer branch = 0; branch < RESADD_MAX_BRANCHES;
               branch = branch + 1) begin
            branch_delta_q[branch] <=
                ((branch < 2) || cmd_q.descriptor.has_shortcut) ?
                (common_shift_q - scale_record_q[branch]
                    [PARAM_SCALE_SHIFT_LSB +: PARAM_SCALE_SHIFT_WIDTH]) : '0;
          end
          state_q <= ST_PACKET;
        end

        ST_PACKET: begin
          if (acc_valid_i && acc_ready_o) begin
            packet_q <= acc_i;
            pending_lane_q <= acc_i.lane_valid;
            current_lane_q <= first_lane(acc_i.lane_valid);
            for (integer lane = 0; lane < SPAD_BANK_COUNT;
                 lane = lane + 1) begin
              lane_record_q[lane] <= '0;
              resadd_branch0_q[lane] <= resadd_branch0_i[lane];
              resadd_branch1_q[lane] <= resadd_branch1_i[lane];
              resadd_branch2_q[lane] <= resadd_branch2_i[lane];
            end
            state_q <= ST_PACKET_BASE_CAPTURE;
          end
        end

        ST_PACKET_BASE_CAPTURE: begin
          packet_lane_base_q <= packet_lane_base_c;
          packet_group_q <= abi2_ssn_group(packet_q.h, cmd_q.descriptor.hout);
          packet_identity_bad_q <= packet_identity_bad_c;
          packet_height_bad_q <= (packet_q.h >= cmd_q.descriptor.hout);
          packet_channel_bad_q <= packet_channel_bad_c;
          state_q <= ST_PACKET_OFFSET_CAPTURE;
        end

        ST_PACKET_OFFSET_CAPTURE: begin
          packet_offset_q <= (expected_ptype(cmd_q.descriptor) == ABI2_PARAMETER_TYPE_SSN_CG) ?
              (packet_offset_t'(packet_group_q) * packet_offset_t'(cmd_q.descriptor.cout)) : '0;
          state_q <= ST_PACKET_INDEX_CAPTURE;
        end

        ST_PACKET_INDEX_CAPTURE: begin
          packet_index_bad_q <= packet_index_bad_c;
          state_q <= ST_PACKET_CHECK_APPLY;
        end

        ST_PACKET_CHECK_APPLY: begin
          // Only registered flags select architectural errors. A rejected
          // packet has not issued a lane PARAM/LUT request or applied a count.
          error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
          error_q.descriptor_index <= cmd_q.descriptor_index;
          if (packet_identity_bad_q) begin
            error_q.detail <= DETAIL_PACKET_IDENTITY;
            state_q <= ST_ERROR;
          end else if (packet_height_bad_q || (|packet_channel_bad_q)) begin
            error_q.detail <= DETAIL_PACKET_METADATA;
            state_q <= ST_ERROR;
          end else if (|packet_index_bad_q) begin
            error_q.detail <= DETAIL_PARAMETER_INDEX;
            state_q <= ST_ERROR;
          end else if (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD) begin
            state_q <= ST_RESADD_MUL_CAPTURE;
          end else if (packet_q.lane_valid == 0) begin
            state_q <= ST_NUM_CAPTURE;
          end else begin
            state_q <= ST_PARAM_REQ;
          end
        end

        ST_PARAM_REQ: begin
          if (parameter_req_valid_o && parameter_req_ready_i)
            state_q <= ST_PARAM_RSP;
        end

        ST_PARAM_RSP: begin
          if (parameter_rsp_valid_i && parameter_rsp_ready_o) begin
            if (parameter_rsp_error_i) begin
              error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
              error_q.detail <= DETAIL_PARAMETER_MEMORY;
              error_q.descriptor_index <= cmd_q.descriptor_index;
              state_q <= ST_ERROR;
            end else if (!prep_record_valid_c) begin
              error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
              error_q.detail <= DETAIL_PARAMETER_RECORD;
              error_q.descriptor_index <= cmd_q.descriptor_index;
              state_q <= ST_ERROR;
            end else if (prep_ptype_c != expected_ptype(cmd_q.descriptor)) begin
              error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
              error_q.detail <= DETAIL_PARAMETER_TYPE;
              error_q.descriptor_index <= cmd_q.descriptor_index;
              state_q <= ST_ERROR;
            end else if ((expected_ptype(cmd_q.descriptor) ==
                          ABI2_PARAMETER_TYPE_SCALE) &&
                         ((prep_scale_branch_id_c != 0) ||
                          (((cmd_q.descriptor.opcode ==
                             ABI2_OPCODE_AVGPOOL_H) &&
                            (prep_scale_divisor_c !=
                             cmd_q.descriptor.hin)) ||
                           ((cmd_q.descriptor.opcode == ABI2_OPCODE_GAP_W) &&
                            (prep_scale_divisor_c !=
                             cmd_q.descriptor.width))))) begin
              error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
              error_q.detail <= DETAIL_PARAMETER_RECORD;
              error_q.descriptor_index <= cmd_q.descriptor_index;
              state_q <= ST_ERROR;
            end else begin
              lane_record_q[current_lane_q] <= parameter_rsp_record_i;
              pending_lane_q <= pending_after_current_c;
              if (pending_after_current_c == 0) begin
                state_q <= ST_NUM_CAPTURE;
              end else begin
                current_lane_q <= first_lane(pending_after_current_c);
                state_q <= ST_PARAM_REQ;
              end
            end
          end
        end

        ST_RESADD_MUL_CAPTURE: begin
          // RESADD E1: products only. No same-cycle arithmetic error gating.
          resadd_product_q <= resadd_product_c;
          state_q <= ST_RESADD_ALIGN_CAPTURE;
        end

        ST_RESADD_ALIGN_CAPTURE: begin
          // RESADD E2: retain complete signed128 aligned terms.
          resadd_term_q <= resadd_term_c;
          state_q <= ST_RESADD_PREFIX_CAPTURE;
        end

        ST_RESADD_PREFIX_CAPTURE: begin
          // RESADD E3: prefix01 and sticky prefix0/prefix01 error together.
          resadd_prefix01_q <= resadd_prefix01_c;
          resadd_prefix_error_q <= resadd_prefix_error_c;
          state_q <= ST_NUM_CAPTURE;
        end

        ST_NUM_CAPTURE: begin
          // Normal E1 / RESADD E4: numerator and error captured together.
          // Even an invalid candidate is captured; only publication is gated.
          for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
            num_candidate_q[lane] <=
                (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD) ?
                resadd_numerator_c[lane] : normal_numerator_c[lane];
            num_shift_q[lane] <=
                (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD) ?
                common_shift_q : normal_shift_c[lane];
            num_error_q[lane] <=
                (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD) ?
                resadd_error_c[lane] : normal_error_c[lane];
          end
          state_q <= ST_RNE_PREP_CAPTURE;
        end

        ST_RNE_PREP_CAPTURE: begin
          // Normal E2 / RESADD E5: floor quotient and RNE increment bit.
          // The packet ownership token also carries all lane error bits.
          rne_quotient_q <= rne_quotient_c;
          rne_increment_q <= rne_increment_c;
          rne_prep_error_q <= num_error_q;
          state_q <= ST_RNE_ROUND_CAPTURE;
        end

        ST_RNE_ROUND_CAPTURE: begin
          // Normal E3 / RESADD E6: signed64 carry, no shift/clip/sign restore.
          // For s >= 1 q+inc fits signed64; s == 0 has inc == 0 even at
          // INT64_MIN/MAX. A signed one-bit 1 would mean -1: use 64'sd1.
          for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
            rne_rounded_q[lane] <= $signed(rne_quotient_q[lane]) +
                (rne_increment_q[lane] ? 64'sd1 : 64'sd0);
          end
          rne_round_error_q <= rne_prep_error_q;
          state_q <= ST_ROUND_CLIP_CAPTURE;
        end

        ST_ROUND_CLIP_CAPTURE: begin
          // Normal E4 / RESADD E7: ReLU/A8 candidates, count and error.
          // No counter, LUT request or architectural result is exposed yet.
          result_candidate_q <= rounded_result_c;
          result_saturation_q <= rounded_saturation_c;
          result_error_q <= |rne_round_error_q;
          state_q <= ST_APPLY;
        end

        ST_APPLY: begin
          // Normal E5 / RESADD E8: atomically apply registered candidates.
          // Earliest public sampling is normal E6 / RESADD E9.
          commit_q.job_id <= packet_q.job_id;
          commit_q.op_tag <= packet_q.op_tag;
          commit_q.descriptor_index <= packet_q.descriptor_index;
          commit_q.lane_valid <= packet_q.lane_valid;
          commit_q.dst_addr <= packet_q.dst_addr;
          commit_q.last_elem <= packet_q.last_elem;
          for (integer lane = 0; lane < SPAD_BANK_COUNT;
               lane = lane + 1) begin
            commit_q.lane_data[lane] <= '0;
          end

          if (result_error_q) begin
            error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
            error_q.detail <= (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD) ?
                              DETAIL_RESADD_OVERFLOW : DETAIL_ARITHMETIC;
            error_q.descriptor_index <= cmd_q.descriptor_index;
            state_q <= ST_ERROR;
          end else begin
            next_saturation = saturation_sum_overflow_c ?
                              32'hffff_ffff : saturation_sum_c;
            saturation_count_q <= next_saturation;
            // Count is pre-LUT clipping, not successful output retirement.
            // A later LUT error must retain this already accepted increment.
            if (cmd_q.descriptor.fuse_silu &&
                         (packet_q.lane_valid != 0)) begin
              initial_pending = packet_q.lane_valid;
              pending_lane_q <= initial_pending;
              current_lane_q <= first_lane(initial_pending);
              for (integer lane = 0; lane < SPAD_BANK_COUNT;
                   lane = lane + 1) begin
                pre_lut_q[lane] <= result_candidate_q[lane];
              end
              state_q <= ST_LUT_REQ;
            end else begin
              for (integer lane = 0; lane < SPAD_BANK_COUNT;
                   lane = lane + 1) begin
                commit_q.lane_data[lane] <= result_candidate_q[lane];
              end
              state_q <= ST_OUTPUT;
            end
          end
        end

        ST_LUT_REQ: begin
          if (lut_req_valid_o && lut_req_ready_i)
            state_q <= ST_LUT_RSP;
        end

        ST_LUT_RSP: begin
          if (lut_rsp_valid_i && lut_rsp_ready_o) begin
            if (lut_rsp_error_i) begin
              error_q.error_class <= ABI2_RUNTIME_ERROR_POSTOP;
              error_q.detail <= DETAIL_LUT_MEMORY;
              error_q.descriptor_index <= cmd_q.descriptor_index;
              state_q <= ST_ERROR;
            end else begin
              commit_q.lane_data[current_lane_q] <=
                  act8_t'($signed(lut_rsp_data_i));
              pending_lane_q <= pending_after_current_c;
              if (pending_after_current_c == 0) begin
                state_q <= ST_OUTPUT;
              end else begin
                current_lane_q <= first_lane(pending_after_current_c);
                state_q <= ST_LUT_REQ;
              end
            end
          end
        end

        ST_OUTPUT: begin
          if (commit_valid_o && commit_ready_i) begin
            state_q <= commit_q.last_elem ? ST_IDLE : ST_PACKET;
          end
        end

        ST_ERROR: begin
          if (error_valid_o && error_ready_i)
            state_q <= ST_IDLE;
        end

        ST_ABORT_PARAM: begin
          if (parameter_rsp_valid_i && parameter_rsp_ready_o)
            state_q <= ST_IDLE;
        end

        ST_ABORT_LUT: begin
          if (lut_rsp_valid_i && lut_rsp_ready_o)
            state_q <= ST_IDLE;
        end

        default: state_q <= ST_IDLE;
      endcase
    end
  end

endmodule
