`timescale 1ns/1ps

// One combinational ABI2 post-operation lane.
//
// The lane accepts one already-selected body record and maps it onto the
// shared output-math primitive.  Cross-record ordering remains an upstream
// responsibility.  Error classes are mutually exclusive and all data outputs
// are suppressed whenever the selected record cannot produce a legal result.
module abi2_postop_lane (
  input  kws_npu_abi2_pkg::abi2_parameter_record_raw_t record_i,
  input  kws_npu_abi2_pkg::acc32_t                     acc_i,
  input  logic                                         relu_i,

  output kws_npu_abi2_pkg::abi2_parameter_type_e       ptype_o,
  output kws_npu_abi2_pkg::numerator64_t               numerator_o,
  output kws_npu_abi2_pkg::numerator64_t               rounded_o,
  output kws_npu_abi2_pkg::act8_t                      result_o,
  output logic                                         valid_o,
  output logic                                         record_error_o,
  output logic [7:0]                                   record_error_detail_o,
  output logic                                         type_error_o,
  output logic                                         arithmetic_overflow_o
);

  import kws_npu_abi2_pkg::*;

  logic                   decoded_record_valid_c;
  logic [7:0]             decoded_error_detail_c;
  abi2_parameter_type_e   decoded_ptype_c;
  logic [PARAMETER_TYPE_LSB-PARAMETER_VERSION_LSB-1:0]
                          decoded_pversion_unused_c;

  acc32_t                 affine_bias_c;
  acc32_t                 affine_multiplier_c;
  logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] affine_shift_c;

  acc32_t                 ssn_multiplier_c;
  numerator64_t           ssn_offset_c;
  logic [PARAM_SSN_CG_SHIFT_WIDTH-1:0] ssn_shift_c;

  acc32_t                 scale_multiplier_c;
  logic [PARAM_SCALE_SHIFT_WIDTH-1:0] scale_shift_c;

  logic                   supported_type_c;
  logic                   math_ssn_mode_c;
  acc32_t                 math_bias_c;
  acc32_t                 math_multiplier_c;
  numerator64_t           math_offset_c;
  logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] math_shift_c;

  numerator64_t           math_numerator_c;
  numerator64_t           math_rounded_c;
  act8_t                   math_result_c;
  logic                    math_overflow_c;

  abi2_param_record_decode u_param_record_decode (
    .record_i            (record_i),
    .record_valid_o      (decoded_record_valid_c),
    .error_detail_o      (decoded_error_detail_c),
    .ptype_o             (decoded_ptype_c),
    .pversion_o          (decoded_pversion_unused_c),
    .op_header_op_profile_o      (),
    .op_header_body_count_o      (),
    .op_header_lut_id_o          (),
    .op_header_branch_count_m1_o (),
    .op_header_output_channels_o (),
    .op_header_group_count_o     (),
    .affine_bias_o       (affine_bias_c),
    .affine_multiplier_o (affine_multiplier_c),
    .affine_shift_o      (affine_shift_c),
    .affine_flags_o      (),
    .ssn_multiplier_o    (ssn_multiplier_c),
    .ssn_offset_o        (ssn_offset_c),
    .ssn_shift_o         (ssn_shift_c),
    .ssn_flags_o         (),
    .scale_multiplier_o  (scale_multiplier_c),
    .scale_shift_o       (scale_shift_c),
    .scale_divisor_o     (),
    .scale_branch_id_o   (),
    .scale_flags_o       (),
    .lut_base_byte_o     (),
    .lut_id_o            (),
    .lut_bytes_o         (),
    .lut_hash32_o        ()
  );

  always_comb begin
    supported_type_c  = 1'b0;
    math_ssn_mode_c   = 1'b0;
    math_bias_c       = '0;
    math_multiplier_c = '0;
    math_offset_c     = '0;
    math_shift_c      = '0;

    case (decoded_ptype_c)
      ABI2_PARAMETER_TYPE_AFFINE_OC: begin
        supported_type_c  = 1'b1;
        math_bias_c       = affine_bias_c;
        math_multiplier_c = affine_multiplier_c;
        math_shift_c      = affine_shift_c;
      end

      ABI2_PARAMETER_TYPE_SSN_CG: begin
        supported_type_c  = 1'b1;
        math_ssn_mode_c   = 1'b1;
        math_multiplier_c = ssn_multiplier_c;
        math_offset_c     = ssn_offset_c;
        math_shift_c      = ssn_shift_c;
      end

      ABI2_PARAMETER_TYPE_SCALE: begin
        supported_type_c  = 1'b1;
        math_multiplier_c = scale_multiplier_c;
        math_shift_c      = scale_shift_c;
      end

      default: begin
        supported_type_c = 1'b0;
      end
    endcase
  end

  abi2_output_math u_output_math (
    .ssn_mode_i             (math_ssn_mode_c),
    .acc_i                  (acc_i),
    .bias_i                 (math_bias_c),
    .multiplier_i           (math_multiplier_c),
    .offset_i               (math_offset_c),
    .shift_i                (math_shift_c),
    .relu_i                 (relu_i),
    .numerator_o            (math_numerator_c),
    .rounded_o              (math_rounded_c),
    .result_o               (math_result_c),
    .accumulator_overflow_o (),
    .numerator_overflow_o   (),
    .overflow_o             (math_overflow_c)
  );

  always_comb begin
    ptype_o = decoded_ptype_c;

    record_error_o = !decoded_record_valid_c;
    record_error_detail_o = record_error_o ? decoded_error_detail_c : '0;
    type_error_o = decoded_record_valid_c && !supported_type_c;
    arithmetic_overflow_o = decoded_record_valid_c && supported_type_c &&
                            math_overflow_c;
    valid_o = decoded_record_valid_c && supported_type_c && !math_overflow_c;

    if (valid_o) begin
      numerator_o = math_numerator_c;
      rounded_o   = math_rounded_c;
      result_o    = math_result_c;
    end else begin
      numerator_o = '0;
      rounded_o   = '0;
      result_o    = '0;
    end
  end

endmodule
