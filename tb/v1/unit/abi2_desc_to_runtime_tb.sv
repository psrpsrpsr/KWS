`timescale 1ns/1ps

module abi2_desc_to_runtime_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  logic [127:0] raw;
  abi2_desc_index_t index;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] count;
  logic valid;
  logic [7:0] detail;
  abi2_decoded_descriptor_t descriptor;
  int unsigned checks;

  abi2_desc_to_runtime dut (
    .raw_i(raw),
    .descriptor_index_i(index),
    .descriptor_count_i(count),
    .descriptor_valid_o(valid),
    .error_detail_o(detail),
    .descriptor_o(descriptor)
  );

  task automatic check(input logic condition, input string name);
    checks = checks + 1;
    if (!condition)
      $fatal(1, "abi2_desc_to_runtime_tb check %0d failed: %s", checks, name);
  endtask

  initial begin
    abi2_descriptor_raw_t words;
    checks = 0;
    count = abi2_desc_index_t'(PRODUCTION_DESCRIPTOR_COUNT);

    // Hybrid production descriptor 0: Header dense CONV5x5 must be CIM.
    raw = 128'h00006000_10000000_65528401_02944b41;
    index = '0;
    #1;
    check(valid && detail == 0, "hybrid descriptor 0 accepted");
    check(descriptor.engine == ABI2_ENGINE_CIM &&
          descriptor.opcode == ABI2_OPCODE_CONV2D,
          "descriptor 0 dense engine/type");
    check((descriptor.cin == 1) && (descriptor.cout == 16) &&
          (descriptor.hin == 40) && (descriptor.hout == 20) &&
          (descriptor.width == 101),
          "descriptor 0 shape bundle");
    check(descriptor.src_end == INPUT_ELEMENTS &&
          descriptor.dst_end == 8080 &&
          descriptor.expected_output_count == 32320,
          "descriptor 0 derived values");
    raw[26] = 1'b1;
    #1;
    check(valid && descriptor.causal_w, "causal flag reaches frozen runtime command");
    raw[26] = 1'b0;
    #1;

    // Generic ABI compatibility permits dense-on-NFU, but this production
    // wrapper must reject that fallback even though the child decoder accepts.
    words = abi2_descriptor_raw_t'(raw);
    words.w0 = (words.w0 & ~DESC_ENGINE_MASK) |
               ((32'(ABI2_ENGINE_NFU) << DESC_ENGINE_SHIFT) &
                DESC_ENGINE_MASK);
    raw = words;
    #1;
    check(!valid && detail == dut.DETAIL_ENGINE_POLICY,
          "dense NFU fallback rejected");

    // Production descriptor 2 is a depthwise SSN NFU operation.
    raw = 128'h00046210_10000000_65514208_00442123;
    index = abi2_desc_index_t'(2);
    #1;
    check(valid && descriptor.opcode == ABI2_OPCODE_DWCONV &&
          descriptor.engine == ABI2_ENGINE_NFU && descriptor.fuse_ssn,
          "depthwise NFU accepted");

    // Preserve structural diagnostics rather than masking them as policy.
    words = abi2_descriptor_raw_t'(raw);
    words.w0[31] = 1'b1;
    raw = words;
    #1;
    check(!valid && detail != dut.DETAIL_ENGINE_POLICY,
          "structural error has priority");

    // Hybrid production descriptor 68: FC is CIM and is the sole LAST.
    raw = 128'h00d2f950_18000000_01041320_00000bc7;
    index = abi2_desc_index_t'(PRODUCTION_DESCRIPTOR_COUNT - 1);
    #1;
    check(valid && descriptor.last &&
          descriptor.opcode == ABI2_OPCODE_FC &&
          descriptor.engine == ABI2_ENGINE_CIM &&
          descriptor.expected_output_count == OUTPUT_ELEMENTS,
          "hybrid descriptor 68 accepted");

    $display("abi2_desc_to_runtime_tb PASS checks=%0d", checks);
    $finish;
  end
endmodule
