`timescale 1ns/1ps

// Production wrapper around the generic ABI2 descriptor decoder.
//
// The generated ABI permits a dense NFU compatibility implementation, but
// this NPU's frozen execution policy is stricter: CONV2D/PWCONV/FC must reach
// Macro-CIM.  Keeping that policy in this wrapper lets image tooling continue
// to understand the generic ABI while every hardware issue path fails closed.
module abi2_desc_to_runtime #(
  parameter bit SUPPORT_CAUSAL_W = 1'b1
) (
  input  logic [127:0]                            raw_i,
  input  abi2_runtime_pkg::abi2_desc_index_t      descriptor_index_i,
  input  logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                   descriptor_count_i,

  output logic                                    descriptor_valid_o,
  output logic [7:0]                              error_detail_o,
  output abi2_runtime_pkg::abi2_decoded_descriptor_t descriptor_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam logic [7:0] DETAIL_ENGINE_POLICY = 8'h0c;
  localparam logic [7:0] DETAIL_MACRO_K_LIMIT = 8'h0d;
  logic macro_k_valid;

  logic structural_valid;
  logic [7:0] structural_detail;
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
  logic policy_valid;

  abi2_desc_decode #(.SUPPORT_CAUSAL_W(SUPPORT_CAUSAL_W)) u_decode (
    .raw_i(raw_i),
    .descriptor_index_i(descriptor_index_i),
    .descriptor_count_i(descriptor_count_i),
    .descriptor_valid_o(structural_valid),
    .error_detail_o(structural_detail),
    .opcode_o(opcode),
    .engine_o(engine),
    .last_o(last),
    .phase_barrier_o(phase_barrier),
    .swap_on_done_o(swap_on_done),
    .has_shortcut_o(has_shortcut),
    .fuse_bias_o(fuse_bias),
    .fuse_bn_o(fuse_bn),
    .fuse_ssn_o(fuse_ssn),
    .fuse_relu_o(fuse_relu),
    .fuse_silu_o(fuse_silu),
    .dilation_log2_o(dilation_log2),
    .pad_mode_o(pad_mode),
    .causal_w_o(causal_w),
    .stride_h_2_o(stride_h_2),
    .stride_w_2_o(stride_w_2),
    .kernel_h_code_o(kernel_h_code),
    .kernel_w_code_o(kernel_w_code),
    .kernel_h_o(kernel_h),
    .kernel_w_o(kernel_w),
    .cin_o(cin),
    .cout_o(cout),
    .hin_o(hin),
    .hout_o(hout),
    .width_o(width),
    .src_base_o(src_base),
    .dst_base_o(dst_base),
    .src_sel_o(src_sel),
    .dst_sel_o(dst_sel),
    .aux_sel_o(aux_sel),
    .weight_base_o(weight_base),
    .param_base_o(param_base),
    .src_end_o(src_end),
    .dst_end_o(dst_end),
    .aux_end_o(aux_end),
    .weight_end_o(weight_end),
    .expected_output_count_o(expected_output_count)
  );

  always_comb begin
    descriptor_o = '0;
    descriptor_o.opcode = opcode;
    descriptor_o.engine = engine;
    descriptor_o.last = last;
    descriptor_o.phase_barrier = phase_barrier;
    descriptor_o.swap_on_done = swap_on_done;
    descriptor_o.has_shortcut = has_shortcut;
    descriptor_o.fuse_bias = fuse_bias;
    descriptor_o.fuse_bn = fuse_bn;
    descriptor_o.fuse_ssn = fuse_ssn;
    descriptor_o.fuse_relu = fuse_relu;
    descriptor_o.fuse_silu = fuse_silu;
    descriptor_o.dilation_log2 = dilation_log2;
    descriptor_o.pad_mode = pad_mode;
    descriptor_o.causal_w = causal_w;
    descriptor_o.stride_h_2 = stride_h_2;
    descriptor_o.stride_w_2 = stride_w_2;
    descriptor_o.kernel_h_code = kernel_h_code;
    descriptor_o.kernel_w_code = kernel_w_code;
    descriptor_o.kernel_h = kernel_h;
    descriptor_o.kernel_w = kernel_w;
    descriptor_o.cin = cin;
    descriptor_o.cout = cout;
    descriptor_o.hin = hin;
    descriptor_o.hout = hout;
    descriptor_o.width = width;
    descriptor_o.src_base = src_base;
    descriptor_o.dst_base = dst_base;
    descriptor_o.src_sel = src_sel;
    descriptor_o.dst_sel = dst_sel;
    descriptor_o.aux_sel = aux_sel;
    descriptor_o.weight_base = weight_base;
    descriptor_o.param_base = param_base;
    descriptor_o.src_end = src_end;
    descriptor_o.dst_end = dst_end;
    descriptor_o.aux_end = aux_end;
    descriptor_o.weight_end = weight_end;
    descriptor_o.expected_output_count = expected_output_count;

    policy_valid = engine == abi2_engine_policy(opcode);
    macro_k_valid = !abi2_dense_opcode(opcode) ||
        (int'(kernel_h)*int'(kernel_w)*int'(cin) <= kws_macro_profile_pkg::CIM_N);
    descriptor_valid_o = structural_valid && policy_valid && macro_k_valid;
    if (!structural_valid) begin
      error_detail_o = structural_detail;
    end else if (!policy_valid) begin
      error_detail_o = DETAIL_ENGINE_POLICY;
    end else if (!macro_k_valid) begin
      error_detail_o = DETAIL_MACRO_K_LIMIT;
    end else begin
      error_detail_o = 8'h00;
    end
  end
endmodule
