`timescale 1ns/1ps

// ABI 2.0/2.1 descriptor decode and structural contract.
//
// This block is deliberately independent of the legacy v1 fetch/decode path.
// It is combinational so it can be reused both by an image loader (validate a
// whole inactive descriptor bank) and by the future ABI2 sequencer (defensive
// validation at issue time).  All ABI encodings, capacities and alignments are
// imported from the generated package; this file does not duplicate them.
module abi2_desc_decode #(
  parameter bit SUPPORT_CAUSAL_W = 1'b1
) (
  input  logic [127:0] raw_i,
  input  logic [6:0]   descriptor_index_i,
  input  logic [6:0]   descriptor_count_i,

  output logic         descriptor_valid_o,
  output logic [7:0]   error_detail_o,

  output kws_npu_abi2_pkg::abi2_opcode_e      opcode_o,
  output kws_npu_abi2_pkg::abi2_engine_e      engine_o,
  output logic                                  last_o,
  output logic                                  phase_barrier_o,
  output logic                                  swap_on_done_o,
  output logic                                  has_shortcut_o,
  output logic                                  fuse_bias_o,
  output logic                                  fuse_bn_o,
  output logic                                  fuse_ssn_o,
  output logic                                  fuse_relu_o,
  output logic                                  fuse_silu_o,
  output logic [1:0]                            dilation_log2_o,
  output kws_npu_abi2_pkg::abi2_pad_e         pad_mode_o,
  output logic                                  causal_w_o,
  output logic                                  stride_h_2_o,
  output logic                                  stride_w_2_o,
  output kws_npu_abi2_pkg::abi2_kernel_code_e kernel_h_code_o,
  output kws_npu_abi2_pkg::abi2_kernel_code_e kernel_w_code_o,
  output logic [2:0]                            kernel_h_o,
  output logic [2:0]                            kernel_w_o,

  output logic [5:0]                            cin_o,
  output logic [5:0]                            cout_o,
  output logic [5:0]                            hin_o,
  output logic [5:0]                            hout_o,
  output logic [6:0]                            width_o,
  output logic [12:0]                           src_base_o,
  output logic [12:0]                           dst_base_o,
  output kws_npu_abi2_pkg::abi2_buffer_e      src_sel_o,
  output kws_npu_abi2_pkg::abi2_buffer_e      dst_sel_o,
  output kws_npu_abi2_pkg::abi2_buffer_e      aux_sel_o,
  output logic [12:0]                           weight_base_o,
  output logic [10:0]                           param_base_o,

  // Derived values are exposed for the AGU/issue path.  End values are
  // exclusive and deliberately one bit wider than their encoded bases.
  output logic [13:0]                           src_end_o,
  output logic [13:0]                           dst_end_o,
  output logic [13:0]                           aux_end_o,
  output logic [13:0]                           weight_end_o,
  output logic [16:0]                           expected_output_count_o
);

  import kws_npu_abi2_pkg::*;

  // BAD_DESCRIPTOR detail subcodes.  They are local to this hardware
  // contract (not descriptor bit encodings) and intentionally match the
  // existing diagnostic grouping used by the legacy controller.
  localparam logic [7:0] DETAIL_NONE        = 8'h00;
  localparam logic [7:0] DETAIL_FETCH_RANGE = 8'h01;
  localparam logic [7:0] DETAIL_RESERVED    = 8'h02;
  localparam logic [7:0] DETAIL_ENUM_ENGINE = 8'h03;
  localparam logic [7:0] DETAIL_FLAGS       = 8'h04;
  localparam logic [7:0] DETAIL_SHAPE       = 8'h05;
  localparam logic [7:0] DETAIL_GEOMETRY    = 8'h06;
  localparam logic [7:0] DETAIL_LAST        = 8'h07;
  localparam logic [7:0] DETAIL_SPAD_RANGE  = 8'h08;
  localparam logic [7:0] DETAIL_WEIGHT      = 8'h09;
  localparam logic [7:0] DETAIL_PARAMETER   = 8'h0a;
  localparam logic [7:0] DETAIL_OUT_COUNT   = 8'h0b;
  localparam logic [7:0] DETAIL_CAPABILITY  = 8'h0d;

  abi2_descriptor_raw_t raw_c;

  logic opcode_known_c;
  logic engine_opcode_legal_c;
  logic enum_legal_c;
  logic flags_legal_c;
  logic shape_legal_c;
  logic geometry_legal_c;
  logic last_legal_c;
  logic spad_legal_c;
  logic weight_legal_c;
  logic parameter_legal_c;
  logic output_count_legal_c;
  logic weighted_opcode_c;
  logic source_is_f1_c;
  logic destination_is_f1_c;
  logic canonical_scalar_c;

  int unsigned kernel_h_int_c;
  int unsigned kernel_w_int_c;
  int unsigned dilation_c;
  int unsigned effective_h_c;
  int unsigned effective_w_c;
  int unsigned pad_h_c;
  int unsigned pad_w_c;
  int unsigned pad_w_after_c;
  int unsigned calc_h_c;
  int unsigned calc_w_c;
  int unsigned cin_groups_c;
  int unsigned cout_groups_c;
  int unsigned source_positions_c;
  int unsigned destination_positions_c;
  int unsigned source_end_c;
  int unsigned destination_end_c;
  int unsigned aux_end_c;
  int unsigned weight_count_c;
  int unsigned weight_end_c;
  int unsigned output_count_c;

  function automatic logic [31:0] field_value(
    input logic [31:0] word,
    input logic [31:0] mask,
    input int unsigned shift
  );
    field_value = (word & mask) >> shift;
  endfunction

  function automatic logic opcode_is_known(input abi2_opcode_e opcode);
    unique case (opcode)
      ABI2_OPCODE_NOP,
      ABI2_OPCODE_CONV2D,
      ABI2_OPCODE_PWCONV,
      ABI2_OPCODE_DWCONV,
      ABI2_OPCODE_AVGPOOL_H,
      ABI2_OPCODE_GAP_W,
      ABI2_OPCODE_RESADD,
      ABI2_OPCODE_FC,
      ABI2_OPCODE_COPY: opcode_is_known = 1'b1;
      default:          opcode_is_known = 1'b0;
    endcase
  endfunction

  function automatic logic engine_opcode_legal(
    input abi2_opcode_e opcode,
    input abi2_engine_e engine
  );
    unique case (opcode)
      ABI2_OPCODE_NOP:
        engine_opcode_legal = (engine == ABI2_ENGINE_CTRL);
      ABI2_OPCODE_CONV2D,
      ABI2_OPCODE_PWCONV,
      ABI2_OPCODE_FC:
        engine_opcode_legal = (engine == ABI2_ENGINE_NFU) ||
                              (engine == ABI2_ENGINE_CIM);
      ABI2_OPCODE_DWCONV,
      ABI2_OPCODE_AVGPOOL_H,
      ABI2_OPCODE_GAP_W,
      ABI2_OPCODE_RESADD,
      ABI2_OPCODE_COPY:
        engine_opcode_legal = (engine == ABI2_ENGINE_NFU);
      default:
        engine_opcode_legal = 1'b0;
    endcase
  endfunction

  function automatic int unsigned kernel_size(
    input abi2_kernel_code_e code
  );
    unique case (code)
      ABI2_KERNEL_CODE_K1: kernel_size = 1;
      ABI2_KERNEL_CODE_K3: kernel_size = 3;
      ABI2_KERNEL_CODE_K5: kernel_size = 5;
      default:             kernel_size = 0;
    endcase
  endfunction

  function automatic int unsigned spad_capacity(
    input abi2_buffer_e selector
  );
    unique case (selector)
      ABI2_BUFFER_ACT_SRC,
      ABI2_BUFFER_ACT_DST: spad_capacity = ACTIVATION_ENTRIES_PER_BANK;
      ABI2_BUFFER_F1_P0,
      ABI2_BUFFER_F1_P1:   spad_capacity = F1_ENTRIES_PER_BANK;
      default:             spad_capacity = 0;
    endcase
  endfunction

  always_comb begin
    raw_c = abi2_descriptor_raw_t'(raw_i);

    opcode_o = abi2_opcode_e'(field_value(
        raw_c.w0, DESC_OPCODE_MASK, DESC_OPCODE_SHIFT));
    engine_o = abi2_engine_e'(field_value(
        raw_c.w0, DESC_ENGINE_MASK, DESC_ENGINE_SHIFT));
    last_o = field_value(raw_c.w0, DESC_LAST_MASK, DESC_LAST_SHIFT);
    phase_barrier_o = field_value(
        raw_c.w0, DESC_PHASE_BARRIER_MASK, DESC_PHASE_BARRIER_SHIFT);
    swap_on_done_o = field_value(
        raw_c.w0, DESC_SWAP_ON_DONE_MASK, DESC_SWAP_ON_DONE_SHIFT);
    has_shortcut_o = field_value(
        raw_c.w0, DESC_HAS_SHORTCUT_MASK, DESC_HAS_SHORTCUT_SHIFT);
    fuse_bias_o = field_value(
        raw_c.w0, DESC_FUSE_BIAS_MASK, DESC_FUSE_BIAS_SHIFT);
    fuse_bn_o = field_value(
        raw_c.w0, DESC_FUSE_BN_MASK, DESC_FUSE_BN_SHIFT);
    fuse_ssn_o = field_value(
        raw_c.w0, DESC_FUSE_SSN_MASK, DESC_FUSE_SSN_SHIFT);
    fuse_relu_o = field_value(
        raw_c.w0, DESC_FUSE_RELU_MASK, DESC_FUSE_RELU_SHIFT);
    fuse_silu_o = field_value(
        raw_c.w0, DESC_FUSE_SILU_MASK, DESC_FUSE_SILU_SHIFT);
    dilation_log2_o = field_value(
        raw_c.w0, DESC_DILATION_LOG2_MASK, DESC_DILATION_LOG2_SHIFT);
    pad_mode_o = abi2_pad_e'(field_value(
        raw_c.w0, DESC_PAD_MODE_MASK, DESC_PAD_MODE_SHIFT));
    causal_w_o = field_value(raw_c.w0, DESC_CAUSAL_W_MASK, DESC_CAUSAL_W_SHIFT);
    stride_h_2_o = field_value(
        raw_c.w0, DESC_STRIDE_H_2_MASK, DESC_STRIDE_H_2_SHIFT);
    stride_w_2_o = field_value(
        raw_c.w0, DESC_STRIDE_W_2_MASK, DESC_STRIDE_W_2_SHIFT);
    kernel_h_code_o = abi2_kernel_code_e'(field_value(
        raw_c.w0, DESC_KERNEL_H_CODE_MASK, DESC_KERNEL_H_CODE_SHIFT));
    kernel_w_code_o = abi2_kernel_code_e'(field_value(
        raw_c.w0, DESC_KERNEL_W_CODE_MASK, DESC_KERNEL_W_CODE_SHIFT));

    cin_o = field_value(raw_c.w1, DESC_CIN_MASK, DESC_CIN_SHIFT);
    cout_o = field_value(raw_c.w1, DESC_COUT_MASK, DESC_COUT_SHIFT);
    hin_o = field_value(raw_c.w1, DESC_HIN_MASK, DESC_HIN_SHIFT);
    hout_o = field_value(raw_c.w1, DESC_HOUT_MASK, DESC_HOUT_SHIFT);
    width_o = field_value(raw_c.w1, DESC_WIDTH_MASK, DESC_WIDTH_SHIFT);

    src_base_o = field_value(
        raw_c.w2, DESC_SRC_BASE_MASK, DESC_SRC_BASE_SHIFT);
    dst_base_o = field_value(
        raw_c.w2, DESC_DST_BASE_MASK, DESC_DST_BASE_SHIFT);
    src_sel_o = abi2_buffer_e'(field_value(
        raw_c.w2, DESC_SRC_SEL_MASK, DESC_SRC_SEL_SHIFT));
    dst_sel_o = abi2_buffer_e'(field_value(
        raw_c.w2, DESC_DST_SEL_MASK, DESC_DST_SEL_SHIFT));
    aux_sel_o = abi2_buffer_e'(field_value(
        raw_c.w2, DESC_AUX_SEL_MASK, DESC_AUX_SEL_SHIFT));

    weight_base_o = field_value(
        raw_c.w3, DESC_WEIGHT_BASE_MASK, DESC_WEIGHT_BASE_SHIFT);
    param_base_o = field_value(
        raw_c.w3, DESC_PARAM_BASE_MASK, DESC_PARAM_BASE_SHIFT);

    kernel_h_int_c = kernel_size(kernel_h_code_o);
    kernel_w_int_c = kernel_size(kernel_w_code_o);
    kernel_h_o = kernel_h_int_c[2:0];
    kernel_w_o = kernel_w_int_c[2:0];

    opcode_known_c = opcode_is_known(opcode_o);
    engine_opcode_legal_c = engine_opcode_legal(opcode_o, engine_o);
    weighted_opcode_c = (opcode_o == ABI2_OPCODE_CONV2D) ||
                        (opcode_o == ABI2_OPCODE_PWCONV) ||
                        (opcode_o == ABI2_OPCODE_DWCONV) ||
                        (opcode_o == ABI2_OPCODE_FC);
    source_is_f1_c = (src_sel_o == ABI2_BUFFER_F1_P0) ||
                     (src_sel_o == ABI2_BUFFER_F1_P1);
    destination_is_f1_c = (dst_sel_o == ABI2_BUFFER_F1_P0) ||
                          (dst_sel_o == ABI2_BUFFER_F1_P1);

    dilation_c = 1 << dilation_log2_o;
    effective_h_c = dilation_c *
                    ((kernel_h_int_c == 0) ? 0 : (kernel_h_int_c - 1)) + 1;
    effective_w_c = dilation_c *
                    ((kernel_w_int_c == 0) ? 0 : (kernel_w_int_c - 1)) + 1;
    pad_h_c = (pad_mode_o == ABI2_PAD_MODE_SAME_ZERO) ?
              ((effective_h_c - 1) >> 1) : 0;
    pad_w_c = causal_w_o ? (effective_w_c - 1) :
              ((pad_mode_o == ABI2_PAD_MODE_SAME_ZERO) ||
               (pad_mode_o == ABI2_PAD_MODE_VALID_H_SAME_W)) ?
              ((effective_w_c - 1) >> 1) : 0;
    pad_w_after_c = causal_w_o ? 0 : pad_w_c;
    calc_h_c = 0;
    calc_w_c = 0;
    if ((int'(hin_o) + (2 * pad_h_c)) >= effective_h_c) begin
      calc_h_c = (int'(hin_o) + (2 * pad_h_c) - effective_h_c) /
                 (stride_h_2_o ? 2 : 1) + 1;
    end
    if ((int'(width_o) + pad_w_c + pad_w_after_c) >= effective_w_c) begin
      calc_w_c = (int'(width_o) + pad_w_c + pad_w_after_c - effective_w_c) /
                 (stride_w_2_o ? 2 : 1) + 1;
    end

    canonical_scalar_c = (kernel_h_code_o == ABI2_KERNEL_CODE_K1) &&
                         (kernel_w_code_o == ABI2_KERNEL_CODE_K1) &&
                         (dilation_log2_o == '0) &&
                         (pad_mode_o == ABI2_PAD_MODE_VALID) &&
                         !stride_h_2_o && !stride_w_2_o;

    geometry_legal_c = 1'b0;
    unique case (opcode_o)
      ABI2_OPCODE_NOP:
        geometry_legal_c = canonical_scalar_c;
      ABI2_OPCODE_CONV2D:
        geometry_legal_c = !stride_w_2_o &&
                           (calc_h_c == int'(hout_o)) &&
                           (calc_w_c == int'(width_o));
      ABI2_OPCODE_PWCONV:
        geometry_legal_c = canonical_scalar_c && (hin_o == hout_o);
      ABI2_OPCODE_DWCONV:
        geometry_legal_c = (cin_o == cout_o) && !stride_w_2_o &&
                           (calc_h_c == int'(hout_o)) &&
                           (calc_w_c == int'(width_o));
      ABI2_OPCODE_AVGPOOL_H:
        geometry_legal_c = canonical_scalar_c && (hout_o == 1) &&
                           (cin_o == cout_o) &&
                           ((src_sel_o == ABI2_BUFFER_ACT_SRC) ||
                            (src_sel_o == ABI2_BUFFER_ACT_DST));
      ABI2_OPCODE_GAP_W:
        geometry_legal_c = canonical_scalar_c && (hin_o == 1) &&
                           (hout_o == 1) && (cin_o == cout_o);
      ABI2_OPCODE_RESADD:
        geometry_legal_c = canonical_scalar_c && (hin_o == hout_o) &&
                           (cin_o == cout_o) &&
                           ((src_sel_o == ABI2_BUFFER_ACT_SRC) ||
                            (src_sel_o == ABI2_BUFFER_ACT_DST));
      ABI2_OPCODE_COPY:
        geometry_legal_c = canonical_scalar_c && (hin_o == hout_o) &&
                           (cin_o == cout_o);
      ABI2_OPCODE_FC:
        geometry_legal_c = canonical_scalar_c && (hin_o == 1) &&
                           (hout_o == 1) && (width_o == 1);
      default:
        geometry_legal_c = 1'b0;
    endcase

    cin_groups_c = (int'(cin_o) + (SPAD_BANK_COUNT - 1)) /
                   SPAD_BANK_COUNT;
    cout_groups_c = (int'(cout_o) + (SPAD_BANK_COUNT - 1)) /
                    SPAD_BANK_COUNT;
    source_positions_c = source_is_f1_c ? int'(width_o) :
                         (int'(width_o) * int'(hin_o));
    if ((opcode_o == ABI2_OPCODE_GAP_W) ||
        (opcode_o == ABI2_OPCODE_FC)) begin
      destination_positions_c = 1;
    end else if ((opcode_o == ABI2_OPCODE_AVGPOOL_H) ||
                 destination_is_f1_c) begin
      destination_positions_c = int'(width_o);
    end else begin
      destination_positions_c = int'(width_o) * int'(hout_o);
    end
    source_end_c = int'(src_base_o) + source_positions_c * cin_groups_c;
    destination_end_c = int'(dst_base_o) +
                        destination_positions_c * cout_groups_c;
    aux_end_c = int'(src_base_o) + int'(width_o) * cout_groups_c;
    src_end_o = source_end_c[13:0];
    dst_end_o = destination_end_c[13:0];
    aux_end_o = aux_end_c[13:0];

    weight_count_c = 0;
    unique case (opcode_o)
      ABI2_OPCODE_CONV2D:
        weight_count_c = int'(cout_o) * int'(cin_o) *
                         kernel_h_int_c * kernel_w_int_c;
      ABI2_OPCODE_PWCONV,
      ABI2_OPCODE_FC:
        weight_count_c = int'(cout_o) * int'(cin_o);
      ABI2_OPCODE_DWCONV:
        weight_count_c = int'(cin_o) * kernel_h_int_c * kernel_w_int_c;
      default:
        weight_count_c = 0;
    endcase
    weight_end_c = int'(weight_base_o) + weight_count_c;
    weight_end_o = weight_end_c[13:0];

    output_count_c = 0;
    unique case (opcode_o)
      ABI2_OPCODE_CONV2D,
      ABI2_OPCODE_PWCONV,
      ABI2_OPCODE_DWCONV,
      ABI2_OPCODE_RESADD,
      ABI2_OPCODE_COPY:
        output_count_c = int'(width_o) * int'(hout_o) * int'(cout_o);
      ABI2_OPCODE_AVGPOOL_H:
        output_count_c = int'(width_o) * int'(cout_o);
      ABI2_OPCODE_GAP_W,
      ABI2_OPCODE_FC:
        output_count_c = int'(cout_o);
      default:
        output_count_c = 0;
    endcase
    expected_output_count_o = output_count_c[16:0];

    enum_legal_c = opcode_known_c &&
                   (engine_o != ABI2_ENGINE_ILLEGAL) &&
                   engine_opcode_legal_c &&
                   (pad_mode_o != ABI2_PAD_MODE_ILLEGAL) &&
                   (kernel_h_code_o != ABI2_KERNEL_CODE_ILLEGAL) &&
                   (kernel_w_code_o != ABI2_KERNEL_CODE_ILLEGAL) &&
                   !((pad_mode_o == ABI2_PAD_MODE_VALID_H_SAME_W) &&
                     ((engine_o != ABI2_ENGINE_NFU) ||
                      ((opcode_o != ABI2_OPCODE_CONV2D) &&
                       (opcode_o != ABI2_OPCODE_DWCONV))));

    flags_legal_c = (fuse_bn_o == DESC_FUSE_BN_REQUIRED_VALUE) &&
                    (stride_w_2_o == DESC_STRIDE_W_2_REQUIRED_VALUE) &&
                    (!causal_w_o ||
                     (((opcode_o == ABI2_OPCODE_CONV2D) ||
                       (opcode_o == ABI2_OPCODE_DWCONV)) &&
                      ((kernel_w_code_o == ABI2_KERNEL_CODE_K3) ||
                       (kernel_w_code_o == ABI2_KERNEL_CODE_K5)) &&
                      ((pad_mode_o == ABI2_PAD_MODE_SAME_ZERO) ||
                       (pad_mode_o == ABI2_PAD_MODE_VALID_H_SAME_W)))) &&
                    !(swap_on_done_o && !phase_barrier_o) &&
                    !(has_shortcut_o &&
                      (opcode_o != ABI2_OPCODE_RESADD)) &&
                    !(fuse_relu_o && fuse_silu_o) &&
                    !(fuse_silu_o &&
                      (!weighted_opcode_c || fuse_ssn_o)) &&
                    !(fuse_bias_o &&
                      (!weighted_opcode_c || fuse_ssn_o)) &&
                    !(fuse_ssn_o &&
                      (opcode_o != ABI2_OPCODE_DWCONV)) &&
                    !((opcode_o != ABI2_OPCODE_RESADD) &&
                      (aux_sel_o != ABI2_BUFFER_ACT_SRC)) &&
                    !((opcode_o == ABI2_OPCODE_RESADD) &&
                      (aux_sel_o != ABI2_BUFFER_F1_P0) &&
                      (aux_sel_o != ABI2_BUFFER_F1_P1)) &&
                    !((opcode_o == ABI2_OPCODE_NOP) &&
                      (last_o || swap_on_done_o || has_shortcut_o ||
                       fuse_bias_o || fuse_bn_o || fuse_ssn_o ||
                       fuse_relu_o || fuse_silu_o)) &&
                    !((opcode_o == ABI2_OPCODE_COPY) &&
                      (fuse_bias_o || fuse_bn_o || fuse_ssn_o ||
                       fuse_relu_o || fuse_silu_o));

    shape_legal_c = (cin_o >= DESC_CIN_MIN) &&
                    (cin_o <= DESC_CIN_MAX) &&
                    (cout_o >= DESC_COUT_MIN) &&
                    (cout_o <= DESC_COUT_MAX) &&
                    (hin_o >= DESC_HIN_MIN) &&
                    (hin_o <= DESC_HIN_MAX) &&
                    (hout_o >= DESC_HOUT_MIN) &&
                    (hout_o <= DESC_HOUT_MAX) &&
                    (width_o >= DESC_WIDTH_MIN) &&
                    (width_o <= DESC_WIDTH_MAX) &&
                    !(source_is_f1_c && (hin_o != 1)) &&
                    !(destination_is_f1_c && (hout_o != 1));

    last_legal_c = (descriptor_count_i != 0) &&
                   (descriptor_count_i <= DESCRIPTOR_COUNT_MAX) &&
                   (descriptor_index_i < descriptor_count_i) &&
                   (last_o ==
                    (descriptor_index_i == (descriptor_count_i - 1'b1)));

    spad_legal_c = (opcode_o == ABI2_OPCODE_NOP) ||
                   ((source_end_c <= spad_capacity(src_sel_o)) &&
                    (destination_end_c <= spad_capacity(dst_sel_o)) &&
                    ((opcode_o != ABI2_OPCODE_RESADD) ||
                     (aux_end_c <= spad_capacity(aux_sel_o))));

    weight_legal_c = !weighted_opcode_c ||
                     (weight_base_valid(weight_base_o, opcode_o) &&
                      (weight_end_c <= WEIGHT_BYTES));

    // With body_count zero this generated helper proves both base mod 4 == 3
    // and that the OP_HEADER record itself fits the parameter-record space.
    parameter_legal_c = op_header_range_valid(param_base_o, 8'd0);
    output_count_legal_c = (output_count_c >>
                            $bits(expected_output_count_o)) == 0;

    descriptor_valid_o = 1'b0;
    error_detail_o = DETAIL_FETCH_RANGE;
    if ((descriptor_count_i == 0) ||
        (descriptor_count_i > DESCRIPTOR_COUNT_MAX) ||
        (descriptor_index_i >= descriptor_count_i)) begin
      error_detail_o = DETAIL_FETCH_RANGE;
    end else if (((raw_c.w0 & DESC_RESERVED_W0_MASK) != 0) ||
                 ((raw_c.w1 & DESC_RESERVED_W1_MASK) != 0) ||
                 ((raw_c.w3 & DESC_RESERVED_W3_MASK) != 0)) begin
      error_detail_o = DETAIL_RESERVED;
    end else if (!enum_legal_c) begin
      error_detail_o = DETAIL_ENUM_ENGINE;
    end else if (causal_w_o && !SUPPORT_CAUSAL_W) begin
      error_detail_o = DETAIL_CAPABILITY;
    end else if (!flags_legal_c) begin
      error_detail_o = DETAIL_FLAGS;
    end else if (!shape_legal_c) begin
      error_detail_o = DETAIL_SHAPE;
    end else if (!geometry_legal_c) begin
      error_detail_o = DETAIL_GEOMETRY;
    end else if (!last_legal_c) begin
      error_detail_o = DETAIL_LAST;
    end else if (!spad_legal_c) begin
      error_detail_o = DETAIL_SPAD_RANGE;
    end else if (!weight_legal_c) begin
      error_detail_o = DETAIL_WEIGHT;
    end else if (!parameter_legal_c) begin
      error_detail_o = DETAIL_PARAMETER;
    end else if (!output_count_legal_c) begin
      error_detail_o = DETAIL_OUT_COUNT;
    end else begin
      descriptor_valid_o = 1'b1;
      error_detail_o = DETAIL_NONE;
    end
  end

endmodule
