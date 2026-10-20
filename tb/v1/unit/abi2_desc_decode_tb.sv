`timescale 1ns/1ps

module abi2_desc_decode_tb;

  import kws_npu_abi2_pkg::*;

  logic [127:0] raw;
  logic [6:0] descriptor_index;
  logic [6:0] descriptor_count;
  logic descriptor_valid;
  logic [7:0] error_detail;

  abi2_opcode_e opcode;
  abi2_engine_e engine;
  logic last;
  logic phase_barrier;
  logic swap_on_done;
  logic has_shortcut;
  logic fuse_bias;
  logic fuse_bn;
  logic fuse_ssn;
  logic fuse_relu;
  logic fuse_silu;
  logic [1:0] dilation_log2;
  abi2_pad_e pad_mode;
  logic causal_w;
  logic legacy_descriptor_valid;
  logic [7:0] legacy_error_detail;
  logic stride_h_2;
  logic stride_w_2;
  abi2_kernel_code_e kernel_h_code;
  abi2_kernel_code_e kernel_w_code;
  logic [2:0] kernel_h;
  logic [2:0] kernel_w;
  logic [5:0] cin;
  logic [5:0] cout;
  logic [5:0] hin;
  logic [5:0] hout;
  logic [6:0] width;
  logic [12:0] src_base;
  logic [12:0] dst_base;
  abi2_buffer_e src_sel;
  abi2_buffer_e dst_sel;
  abi2_buffer_e aux_sel;
  logic [12:0] weight_base;
  logic [10:0] param_base;
  logic [13:0] src_end;
  logic [13:0] dst_end;
  logic [13:0] aux_end;
  logic [13:0] weight_end;
  logic [16:0] expected_output_count;

  int unsigned checks;

  abi2_desc_decode dut (
    .raw_i                   (raw),
    .descriptor_index_i      (descriptor_index),
    .descriptor_count_i      (descriptor_count),
    .descriptor_valid_o      (descriptor_valid),
    .error_detail_o          (error_detail),
    .opcode_o                (opcode),
    .engine_o                (engine),
    .last_o                  (last),
    .phase_barrier_o         (phase_barrier),
    .swap_on_done_o          (swap_on_done),
    .has_shortcut_o          (has_shortcut),
    .fuse_bias_o             (fuse_bias),
    .fuse_bn_o               (fuse_bn),
    .fuse_ssn_o              (fuse_ssn),
    .fuse_relu_o             (fuse_relu),
    .fuse_silu_o             (fuse_silu),
    .dilation_log2_o         (dilation_log2),
    .pad_mode_o              (pad_mode),
    .causal_w_o              (causal_w),
    .stride_h_2_o            (stride_h_2),
    .stride_w_2_o            (stride_w_2),
    .kernel_h_code_o         (kernel_h_code),
    .kernel_w_code_o         (kernel_w_code),
    .kernel_h_o              (kernel_h),
    .kernel_w_o              (kernel_w),
    .cin_o                   (cin),
    .cout_o                  (cout),
    .hin_o                   (hin),
    .hout_o                  (hout),
    .width_o                 (width),
    .src_base_o              (src_base),
    .dst_base_o              (dst_base),
    .src_sel_o               (src_sel),
    .dst_sel_o               (dst_sel),
    .aux_sel_o               (aux_sel),
    .weight_base_o           (weight_base),
    .param_base_o            (param_base),
    .src_end_o               (src_end),
    .dst_end_o               (dst_end),
    .aux_end_o               (aux_end),
    .weight_end_o            (weight_end),
    .expected_output_count_o (expected_output_count)
  );
  abi2_desc_decode #(.SUPPORT_CAUSAL_W(1'b0)) legacy_capability (
    .raw_i(raw),
    .descriptor_index_i(descriptor_index),
    .descriptor_count_i(descriptor_count),
    .descriptor_valid_o(legacy_descriptor_valid),
    .error_detail_o(legacy_error_detail)
  );

  function automatic logic [31:0] put_field(
    input logic [31:0] word,
    input logic [31:0] mask,
    input int unsigned shift,
    input logic [31:0] value
  );
    put_field = (word & ~mask) | ((value << shift) & mask);
  endfunction

  task automatic make_valid_pw(input logic last_value);
    abi2_descriptor_raw_t desc;
    begin
      desc = '0;
      desc.w0 = put_field(desc.w0, DESC_OPCODE_MASK, DESC_OPCODE_SHIFT,
                          ABI2_OPCODE_PWCONV);
      desc.w0 = put_field(desc.w0, DESC_ENGINE_MASK, DESC_ENGINE_SHIFT,
                          ABI2_ENGINE_NFU);
      desc.w0 = put_field(desc.w0, DESC_LAST_MASK, DESC_LAST_SHIFT,
                          last_value);
      desc.w0 = put_field(desc.w0, DESC_FUSE_BIAS_MASK,
                          DESC_FUSE_BIAS_SHIFT, 1);
      desc.w0 = put_field(desc.w0, DESC_FUSE_RELU_MASK,
                          DESC_FUSE_RELU_SHIFT, 1);
      desc.w0 = put_field(desc.w0, DESC_PAD_MODE_MASK,
                          DESC_PAD_MODE_SHIFT, ABI2_PAD_MODE_VALID);
      desc.w0 = put_field(desc.w0, DESC_KERNEL_H_CODE_MASK,
                          DESC_KERNEL_H_CODE_SHIFT, ABI2_KERNEL_CODE_K1);
      desc.w0 = put_field(desc.w0, DESC_KERNEL_W_CODE_MASK,
                          DESC_KERNEL_W_CODE_SHIFT, ABI2_KERNEL_CODE_K1);

      desc.w1 = put_field(desc.w1, DESC_CIN_MASK, DESC_CIN_SHIFT, 4);
      desc.w1 = put_field(desc.w1, DESC_COUT_MASK, DESC_COUT_SHIFT, 8);
      desc.w1 = put_field(desc.w1, DESC_HIN_MASK, DESC_HIN_SHIFT, 2);
      desc.w1 = put_field(desc.w1, DESC_HOUT_MASK, DESC_HOUT_SHIFT, 2);
      desc.w1 = put_field(desc.w1, DESC_WIDTH_MASK, DESC_WIDTH_SHIFT, 3);

      desc.w2 = put_field(desc.w2, DESC_SRC_BASE_MASK,
                          DESC_SRC_BASE_SHIFT, 0);
      desc.w2 = put_field(desc.w2, DESC_DST_BASE_MASK,
                          DESC_DST_BASE_SHIFT, 0);
      desc.w2 = put_field(desc.w2, DESC_SRC_SEL_MASK,
                          DESC_SRC_SEL_SHIFT, ABI2_BUFFER_ACT_SRC);
      desc.w2 = put_field(desc.w2, DESC_DST_SEL_MASK,
                          DESC_DST_SEL_SHIFT, ABI2_BUFFER_ACT_DST);
      desc.w2 = put_field(desc.w2, DESC_AUX_SEL_MASK,
                          DESC_AUX_SEL_SHIFT, ABI2_BUFFER_ACT_SRC);

      desc.w3 = put_field(desc.w3, DESC_WEIGHT_BASE_MASK,
                          DESC_WEIGHT_BASE_SHIFT, DENSE_WEIGHT_ALIGNMENT);
      desc.w3 = put_field(desc.w3, DESC_PARAM_BASE_MASK,
                          DESC_PARAM_BASE_SHIFT, OP_HEADER_INDEX_MOD4);
      raw = desc;
    end
  endtask

  task automatic set_w0_field(
    input logic [31:0] mask,
    input int unsigned shift,
    input logic [31:0] value
  );
    abi2_descriptor_raw_t desc;
    begin
      desc = abi2_descriptor_raw_t'(raw);
      desc.w0 = put_field(desc.w0, mask, shift, value);
      raw = desc;
    end
  endtask

  task automatic set_w1_field(
    input logic [31:0] mask,
    input int unsigned shift,
    input logic [31:0] value
  );
    abi2_descriptor_raw_t desc;
    begin
      desc = abi2_descriptor_raw_t'(raw);
      desc.w1 = put_field(desc.w1, mask, shift, value);
      raw = desc;
    end
  endtask

  task automatic set_w2_field(
    input logic [31:0] mask,
    input int unsigned shift,
    input logic [31:0] value
  );
    abi2_descriptor_raw_t desc;
    begin
      desc = abi2_descriptor_raw_t'(raw);
      desc.w2 = put_field(desc.w2, mask, shift, value);
      raw = desc;
    end
  endtask

  task automatic set_w3_field(
    input logic [31:0] mask,
    input int unsigned shift,
    input logic [31:0] value
  );
    abi2_descriptor_raw_t desc;
    begin
      desc = abi2_descriptor_raw_t'(raw);
      desc.w3 = put_field(desc.w3, mask, shift, value);
      raw = desc;
    end
  endtask

  task automatic expect_result(
    input string name,
    input logic expected_valid,
    input logic [7:0] expected_detail
  );
    begin
      #1;
      checks = checks + 1;
      if ((descriptor_valid !== expected_valid) ||
          (error_detail !== expected_detail)) begin
        $fatal(1,
               "%s: got valid=%0b detail=0x%02h, expected valid=%0b detail=0x%02h",
               name, descriptor_valid, error_detail,
               expected_valid, expected_detail);
      end
    end
  endtask

  initial begin
    checks = 0;
    raw = '0;
    descriptor_index = '0;
    descriptor_count = '0;

    // Exact descriptor 0 emitted by compile_kws_w8a8.py for the reviewed
    // 69-op production program (header_conv5x5_bn_relu).
    raw = 128'h00006000_10000000_65528401_02944b41;
    descriptor_index = 0;
    descriptor_count = PRODUCTION_DESCRIPTOR_COUNT;
    expect_result("real descriptor 0", 1'b1, dut.DETAIL_NONE);
    if ((opcode != ABI2_OPCODE_CONV2D) ||
        (engine != ABI2_ENGINE_CIM) ||
        (kernel_h != 5) || (kernel_w != 5) || !stride_h_2 ||
        (cin != 1) || (cout != 16) ||
        (hin != 40) || (hout != 20) || (width != 101) ||
        (src_end != INPUT_ELEMENTS) || (dst_end != 8080) ||
        (weight_end != 400) || (param_base != OP_HEADER_INDEX_MOD4) ||
        (expected_output_count != 32320)) begin
      $fatal(1, "real descriptor decoded/derived field mismatch");
    end

    // Exact descriptor 68 from the same image proves that the production
    // program's sole LAST bit is accepted at count-1 and that an F1->FC route
    // uses the one-position destination footprint.
    raw = 128'h00d2f950_18000000_01041320_00000bc7;
    descriptor_index = PRODUCTION_DESCRIPTOR_COUNT - 1;
    descriptor_count = PRODUCTION_DESCRIPTOR_COUNT;
    expect_result("real descriptor 68", 1'b1, dut.DETAIL_NONE);
    if ((opcode != ABI2_OPCODE_FC) || !last ||
        (src_sel != ABI2_BUFFER_F1_P0) ||
        (src_end != 8) || (dst_end != 3) ||
        (weight_end != 6864) ||
        (expected_output_count != OUTPUT_ELEMENTS)) begin
      $fatal(1, "real final descriptor decoded/derived field mismatch");
    end

    // A compact synthetic legal descriptor also checks the unique final LAST.
    make_valid_pw(1'b1);
    descriptor_index = 0;
    descriptor_count = 1;
    expect_result("synthetic PW final", 1'b1, dut.DETAIL_NONE);
    if ((src_end != 6) || (dst_end != 12) ||
        (weight_end != (DENSE_WEIGHT_ALIGNMENT + 32)) ||
        (expected_output_count != 48)) begin
      $fatal(1, "synthetic descriptor derived field mismatch");
    end

    // CONV/PW/FC are the only operations allowed to select CIM in ABI2.
    set_w0_field(DESC_ENGINE_MASK, DESC_ENGINE_SHIFT, ABI2_ENGINE_CIM);
    expect_result("synthetic PW CIM", 1'b1, dut.DETAIL_NONE);

    // COPY is bit exact: the legal form has no arithmetic fusion at all.
    make_valid_pw(1'b1);
    set_w0_field(DESC_OPCODE_MASK, DESC_OPCODE_SHIFT, ABI2_OPCODE_COPY);
    set_w0_field(DESC_FUSE_BIAS_MASK, DESC_FUSE_BIAS_SHIFT, 0);
    set_w0_field(DESC_FUSE_RELU_MASK, DESC_FUSE_RELU_SHIFT, 0);
    set_w1_field(DESC_COUT_MASK, DESC_COUT_SHIFT, 4);
    set_w3_field(DESC_WEIGHT_BASE_MASK, DESC_WEIGHT_BASE_SHIFT, 0);
    expect_result("synthetic COPY final", 1'b1, dut.DETAIL_NONE);
    set_w0_field(DESC_FUSE_RELU_MASK, DESC_FUSE_RELU_SHIFT, 1);
    expect_result("COPY arithmetic fuse", 1'b0, dut.DETAIL_FLAGS);

    // Temporal K3/K5 at all production dilations preserve width with a full
    // left pad and no right pad. The legacy-capability decoder fails closed.
    for (int kernel = 1; kernel <= 2; kernel = kernel + 1) begin
      for (int dlog = 0; dlog <= 3; dlog = dlog + 1) begin
        make_valid_pw(1'b1);
        set_w0_field(DESC_OPCODE_MASK, DESC_OPCODE_SHIFT, ABI2_OPCODE_DWCONV);
        set_w0_field(DESC_KERNEL_W_CODE_MASK, DESC_KERNEL_W_CODE_SHIFT, kernel);
        set_w0_field(DESC_PAD_MODE_MASK, DESC_PAD_MODE_SHIFT, ABI2_PAD_MODE_SAME_ZERO);
        set_w0_field(DESC_DILATION_LOG2_MASK, DESC_DILATION_LOG2_SHIFT, dlog);
        set_w0_field(DESC_CAUSAL_W_MASK, DESC_CAUSAL_W_SHIFT, 1);
        set_w1_field(DESC_COUT_MASK, DESC_COUT_SHIFT, 4);
        expect_result("causal temporal DW", 1'b1, dut.DETAIL_NONE);
        if (!causal_w || dut.pad_w_c != ((kernel == 1 ? 2 : 4) << dlog) ||
            dut.pad_w_after_c != 0 || legacy_descriptor_valid ||
            legacy_error_detail != dut.DETAIL_CAPABILITY)
          $fatal(1, "causal geometry/capability mismatch");
      end
    end
    make_valid_pw(1'b1);
    set_w0_field(DESC_CAUSAL_W_MASK, DESC_CAUSAL_W_SHIFT, 1);
    expect_result("causal flag on PW", 1'b0, dut.DETAIL_FLAGS);
    make_valid_pw(1'b1);
    set_w0_field(DESC_OPCODE_MASK, DESC_OPCODE_SHIFT, ABI2_OPCODE_CONV2D);
    set_w0_field(DESC_CAUSAL_W_MASK, DESC_CAUSAL_W_SHIFT, 1);
    expect_result("causal flag on K1 VALID", 1'b0, dut.DETAIL_FLAGS);

    // Causal classifier must keep H VALID; causal head must keep H SAME.
    make_valid_pw(1'b1);
    set_w0_field(DESC_OPCODE_MASK, DESC_OPCODE_SHIFT, ABI2_OPCODE_DWCONV);
    set_w0_field(DESC_KERNEL_H_CODE_MASK, DESC_KERNEL_H_CODE_SHIFT, ABI2_KERNEL_CODE_K5);
    set_w0_field(DESC_KERNEL_W_CODE_MASK, DESC_KERNEL_W_CODE_SHIFT, ABI2_KERNEL_CODE_K5);
    set_w0_field(DESC_PAD_MODE_MASK, DESC_PAD_MODE_SHIFT, ABI2_PAD_MODE_VALID_H_SAME_W);
    set_w0_field(DESC_CAUSAL_W_MASK, DESC_CAUSAL_W_SHIFT, 1);
    set_w1_field(DESC_COUT_MASK, DESC_COUT_SHIFT, 4);
    set_w1_field(DESC_HIN_MASK, DESC_HIN_SHIFT, 5);
    set_w1_field(DESC_HOUT_MASK, DESC_HOUT_SHIFT, 1);
    expect_result("causal classifier VALID_H", 1'b1, dut.DETAIL_NONE);
    if (dut.pad_h_c != 0 || dut.pad_w_c != 4)
      $fatal(1, "classifier causal padding altered frequency geometry");
    set_w0_field(DESC_OPCODE_MASK, DESC_OPCODE_SHIFT, ABI2_OPCODE_CONV2D);
    set_w0_field(DESC_ENGINE_MASK, DESC_ENGINE_SHIFT, ABI2_ENGINE_CIM);
    set_w0_field(DESC_PAD_MODE_MASK, DESC_PAD_MODE_SHIFT, ABI2_PAD_MODE_SAME_ZERO);
    set_w0_field(DESC_STRIDE_H_2_MASK, DESC_STRIDE_H_2_SHIFT, 1);
    set_w1_field(DESC_HOUT_MASK, DESC_HOUT_SHIFT, 3);
    expect_result("causal head SAME_H", 1'b1, dut.DETAIL_NONE);
    if (dut.pad_h_c != 2 || dut.pad_w_c != 4)
      $fatal(1, "head causal padding altered frequency geometry");
    $display("ABI2_CAUSAL_DESCRIPTOR_PASS temporal=8 frequency=2 capability_reject=8");

    // Descriptor index/count contract and the unique LAST position.
    make_valid_pw(1'b1);
    descriptor_count = 0;
    expect_result("zero descriptor count", 1'b0, dut.DETAIL_FETCH_RANGE);
    descriptor_count = DESCRIPTOR_COUNT_MAX;
    descriptor_index = DESCRIPTOR_COUNT_MAX;
    expect_result("index outside count", 1'b0, dut.DETAIL_FETCH_RANGE);
    descriptor_index = 0;
    descriptor_count = 2;
    expect_result("early LAST", 1'b0, dut.DETAIL_LAST);
    make_valid_pw(1'b0);
    descriptor_index = 1;
    descriptor_count = 2;
    expect_result("missing final LAST", 1'b0, dut.DETAIL_LAST);

    // Every reserved region must be zero.
    make_valid_pw(1'b1);
    descriptor_index = 0;
    descriptor_count = 1;
    set_w0_field(DESC_RESERVED_W0_MASK, DESC_RESERVED_W0_SHIFT, 1);
    expect_result("reserved W0", 1'b0, dut.DETAIL_RESERVED);
    make_valid_pw(1'b1);
    set_w1_field(DESC_RESERVED_W1_MASK, DESC_RESERVED_W1_SHIFT, 1);
    expect_result("reserved W1", 1'b0, dut.DETAIL_RESERVED);
    make_valid_pw(1'b1);
    set_w3_field(DESC_RESERVED_W3_MASK, DESC_RESERVED_W3_SHIFT, 1);
    expect_result("reserved W3", 1'b0, dut.DETAIL_RESERVED);

    // Unknown/illegal enums and engine/opcode compatibility.
    make_valid_pw(1'b1);
    set_w0_field(DESC_OPCODE_MASK, DESC_OPCODE_SHIFT, DESC_OPCODE_MASK);
    expect_result("unknown opcode", 1'b0, dut.DETAIL_ENUM_ENGINE);
    make_valid_pw(1'b1);
    set_w0_field(DESC_ENGINE_MASK, DESC_ENGINE_SHIFT, ABI2_ENGINE_CTRL);
    expect_result("illegal engine pairing", 1'b0, dut.DETAIL_ENUM_ENGINE);
    make_valid_pw(1'b1);
    set_w0_field(DESC_PAD_MODE_MASK, DESC_PAD_MODE_SHIFT,
                 ABI2_PAD_MODE_ILLEGAL);
    expect_result("illegal pad enum", 1'b0, dut.DETAIL_ENUM_ENGINE);
    make_valid_pw(1'b1);
    set_w0_field(DESC_KERNEL_H_CODE_MASK, DESC_KERNEL_H_CODE_SHIFT,
                 ABI2_KERNEL_CODE_ILLEGAL);
    expect_result("illegal kernel enum", 1'b0, dut.DETAIL_ENUM_ENGINE);
    make_valid_pw(1'b1);
    set_w0_field(DESC_PAD_MODE_MASK, DESC_PAD_MODE_SHIFT,
                 ABI2_PAD_MODE_VALID_H_SAME_W);
    expect_result("asymmetric pad on PW", 1'b0, dut.DETAIL_ENUM_ENGINE);

    // Fusion/control legality, including ABI-required zero fields.
    make_valid_pw(1'b1);
    set_w0_field(DESC_FUSE_BN_MASK, DESC_FUSE_BN_SHIFT, 1);
    expect_result("fuse BN required zero", 1'b0, dut.DETAIL_FLAGS);
    make_valid_pw(1'b1);
    set_w0_field(DESC_FUSE_SILU_MASK, DESC_FUSE_SILU_SHIFT, 1);
    expect_result("ReLU SiLU conflict", 1'b0, dut.DETAIL_FLAGS);
    make_valid_pw(1'b1);
    set_w0_field(DESC_FUSE_RELU_MASK, DESC_FUSE_RELU_SHIFT, 0);
    set_w0_field(DESC_FUSE_SSN_MASK, DESC_FUSE_SSN_SHIFT, 1);
    expect_result("SSN on non-DW", 1'b0, dut.DETAIL_FLAGS);
    make_valid_pw(1'b1);
    set_w0_field(DESC_SWAP_ON_DONE_MASK, DESC_SWAP_ON_DONE_SHIFT, 1);
    expect_result("swap without barrier", 1'b0, dut.DETAIL_FLAGS);
    make_valid_pw(1'b1);
    set_w0_field(DESC_HAS_SHORTCUT_MASK, DESC_HAS_SHORTCUT_SHIFT, 1);
    expect_result("shortcut on PW", 1'b0, dut.DETAIL_FLAGS);
    make_valid_pw(1'b1);
    set_w2_field(DESC_AUX_SEL_MASK, DESC_AUX_SEL_SHIFT,
                 ABI2_BUFFER_F1_P0);
    expect_result("non-RESADD aux route", 1'b0, dut.DETAIL_FLAGS);
    make_valid_pw(1'b1);
    set_w0_field(DESC_STRIDE_W_2_MASK, DESC_STRIDE_W_2_SHIFT, 1);
    expect_result("stride W2 required zero", 1'b0, dut.DETAIL_FLAGS);

    // Schema shape envelope and opcode-specific geometry.
    make_valid_pw(1'b1);
    set_w1_field(DESC_CIN_MASK, DESC_CIN_SHIFT, 0);
    expect_result("zero CIN", 1'b0, dut.DETAIL_SHAPE);
    make_valid_pw(1'b1);
    set_w1_field(DESC_CIN_MASK, DESC_CIN_SHIFT, DESC_CIN_MAX + 1);
    expect_result("CIN above ABI max", 1'b0, dut.DETAIL_SHAPE);
    make_valid_pw(1'b1);
    set_w1_field(DESC_WIDTH_MASK, DESC_WIDTH_SHIFT, DESC_WIDTH_MAX + 1);
    expect_result("width above ABI max", 1'b0, dut.DETAIL_SHAPE);
    // The rev7 field maxima make a 17-bit overflow unreachable for an
    // otherwise valid descriptor (101*40*32 is still representable).  Drive
    // the first out-of-envelope H value to prove the independent overflow
    // detector still rejects the encoded arithmetic before any truncation.
    make_valid_pw(1'b1);
    set_w1_field(DESC_COUT_MASK, DESC_COUT_SHIFT, DESC_COUT_MAX);
    set_w1_field(DESC_HIN_MASK, DESC_HIN_SHIFT, DESC_HIN_MAX + 1);
    set_w1_field(DESC_HOUT_MASK, DESC_HOUT_SHIFT, DESC_HOUT_MAX + 1);
    set_w1_field(DESC_WIDTH_MASK, DESC_WIDTH_SHIFT, DESC_WIDTH_MAX);
    expect_result("17-bit output overflow plus shape violation",
                  1'b0, dut.DETAIL_SHAPE);
    if (dut.output_count_legal_c !== 1'b0) begin
      $fatal(1, "17-bit output overflow detector did not fire");
    end
    make_valid_pw(1'b1);
    set_w2_field(DESC_SRC_SEL_MASK, DESC_SRC_SEL_SHIFT,
                 ABI2_BUFFER_F1_P0);
    expect_result("F1 source with H greater than one",
                  1'b0, dut.DETAIL_SHAPE);
    make_valid_pw(1'b1);
    set_w2_field(DESC_DST_SEL_MASK, DESC_DST_SEL_SHIFT,
                 ABI2_BUFFER_F1_P1);
    expect_result("F1 destination with H greater than one",
                  1'b0, dut.DETAIL_SHAPE);
    make_valid_pw(1'b1);
    set_w1_field(DESC_HOUT_MASK, DESC_HOUT_SHIFT, 1);
    expect_result("PW input/output H mismatch",
                  1'b0, dut.DETAIL_GEOMETRY);
    make_valid_pw(1'b1);
    set_w0_field(DESC_KERNEL_W_CODE_MASK, DESC_KERNEL_W_CODE_SHIFT,
                 ABI2_KERNEL_CODE_K3);
    expect_result("PW non-scalar kernel", 1'b0, dut.DETAIL_GEOMETRY);

    // A8 per-bank footprints: ACT and F1 use different generated capacities.
    make_valid_pw(1'b1);
    set_w2_field(DESC_SRC_BASE_MASK, DESC_SRC_BASE_SHIFT,
                 ACTIVATION_ENTRIES_PER_BANK - 6);
    expect_result("ACT source exact capacity",
                  1'b1, dut.DETAIL_NONE);
    make_valid_pw(1'b1);
    set_w2_field(DESC_SRC_BASE_MASK, DESC_SRC_BASE_SHIFT,
                 ACTIVATION_ENTRIES_PER_BANK - 2);
    expect_result("ACT source footprint overflow",
                  1'b0, dut.DETAIL_SPAD_RANGE);
    make_valid_pw(1'b1);
    set_w1_field(DESC_CIN_MASK, DESC_CIN_SHIFT, DESC_CIN_MAX);
    set_w1_field(DESC_COUT_MASK, DESC_COUT_SHIFT, DESC_COUT_MAX);
    set_w1_field(DESC_HIN_MASK, DESC_HIN_SHIFT, 1);
    set_w1_field(DESC_HOUT_MASK, DESC_HOUT_SHIFT, 1);
    set_w1_field(DESC_WIDTH_MASK, DESC_WIDTH_SHIFT, DESC_WIDTH_MAX);
    set_w2_field(DESC_SRC_SEL_MASK, DESC_SRC_SEL_SHIFT,
                 ABI2_BUFFER_F1_P0);
    expect_result("F1 source footprint overflow",
                  1'b0, dut.DETAIL_SPAD_RANGE);

    // Weighted descriptors require generated opcode alignment and a complete
    // logical dense span inside the 8192-byte weight image.
    make_valid_pw(1'b1);
    set_w3_field(DESC_WEIGHT_BASE_MASK, DESC_WEIGHT_BASE_SHIFT,
                 DW_WEIGHT_ALIGNMENT);
    expect_result("dense weight alignment", 1'b0, dut.DETAIL_WEIGHT);
    make_valid_pw(1'b1);
    set_w3_field(DESC_WEIGHT_BASE_MASK, DESC_WEIGHT_BASE_SHIFT,
                 WEIGHT_BYTES - 32);
    expect_result("dense weight exact image end", 1'b1, dut.DETAIL_NONE);
    make_valid_pw(1'b1);
    set_w3_field(DESC_WEIGHT_BASE_MASK, DESC_WEIGHT_BASE_SHIFT,
                 WEIGHT_BYTES - DENSE_WEIGHT_ALIGNMENT);
    expect_result("dense weight span overflow", 1'b0, dut.DETAIL_WEIGHT);

    // param_base must address an OP_HEADER bank slot (record index mod 4 == 3).
    make_valid_pw(1'b1);
    set_w3_field(DESC_PARAM_BASE_MASK, DESC_PARAM_BASE_SHIFT,
                 PARAMETER_RECORD_COUNT - 1);
    expect_result("final OP_HEADER slot", 1'b1, dut.DETAIL_NONE);
    make_valid_pw(1'b1);
    set_w3_field(DESC_PARAM_BASE_MASK, DESC_PARAM_BASE_SHIFT,
                 OP_HEADER_INDEX_MOD4 + 1);
    expect_result("parameter base modulo", 1'b0, dut.DETAIL_PARAMETER);

    $display("abi2_desc_decode_tb PASS (%0d checks)", checks);
    $finish;
  end

endmodule
