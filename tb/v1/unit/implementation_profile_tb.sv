`timescale 1ns/1ps
`include "rtl/v1/include/kws_npu_impl.svh"

// Standalone build-profile policy tops.  scripts/check_v1_impl_profiles.py
// elaborates each top separately so expected-fatal cases cannot interfere
// with the positive FPGA/ASIC checks.

module implementation_profile_fpga_tb;
  logic clk;
  logic rst_n;

  model_sram_subsys #(
    .IMPLEMENTATION_P  (`KWS_NPU_IMPL_FPGA),
    .WEIGHT_INIT_FILE0 ("implementation_profile_weight.mem")
  ) u_model (
    .clk_i  (clk),
    .rst_ni (rst_n)
  );

  descriptor_store #(
    .IMPLEMENTATION_P    (`KWS_NPU_IMPL_FPGA),
    .BOOT_INIT_FILE      ("implementation_profile_descriptor.mem"),
    .BOOT_PROGRAM_VALID  (1'b1),
    .BOOT_DESC_COUNT     (1)
  ) u_store (
    .clk_i  (clk),
    .rst_ni (rst_n)
  );

  descriptor_mem #(
    .DESC_COUNT       (1),
    .IMPLEMENTATION_P (`KWS_NPU_IMPL_FPGA),
    .INIT_FILE        ("implementation_profile_descriptor.mem")
  ) u_legacy (
    .clk_i  (clk),
    .rst_ni (rst_n)
  );

  initial begin
    clk   = 1'b0;
    rst_n = 1'b0;
    #1;
    if (u_model.weight_mem[0][0] !== 32'h0000_002a) begin
      $fatal(1, "FPGA profile did not initialize model SRAM");
    end
    if (!u_store.desc_bank0_mem[0].w0[7]) begin
      $fatal(1, "FPGA profile did not initialize descriptor_store");
    end
    if (!u_legacy.desc_mem[0].w0[7]) begin
      $fatal(1, "FPGA profile did not initialize descriptor_mem");
    end
    $display("IMPLEMENTATION_PROFILE_FPGA_PASS");
    $finish;
  end
endmodule

module implementation_profile_asic_empty_tb;
  model_sram_subsys #(
    .IMPLEMENTATION_P (`KWS_NPU_IMPL_ASIC)
  ) u_model (
    .clk_i  (1'b0),
    .rst_ni (1'b0)
  );

  descriptor_store #(
    .IMPLEMENTATION_P (`KWS_NPU_IMPL_ASIC)
  ) u_store (
    .clk_i  (1'b0),
    .rst_ni (1'b0)
  );

  descriptor_mem #(
    .DESC_COUNT       (1),
    .IMPLEMENTATION_P (`KWS_NPU_IMPL_ASIC)
  ) u_legacy (
    .clk_i  (1'b0),
    .rst_ni (1'b0)
  );

  initial begin
    #1;
    $display("IMPLEMENTATION_PROFILE_ASIC_EMPTY_PASS");
    $finish;
  end
endmodule

module implementation_profile_asic_model_reject_tb;
  model_sram_subsys #(
    .IMPLEMENTATION_P (`KWS_NPU_IMPL_ASIC),
    .LUT_INIT_FILE    ("must_not_be_opened.mem")
  ) u_model (
    .clk_i  (1'b0),
    .rst_ni (1'b0)
  );

  initial begin
    #2;
    $fatal(1, "ASIC model INIT_FILE guard did not fire");
  end
endmodule

module implementation_profile_asic_store_reject_tb;
  descriptor_store #(
    .IMPLEMENTATION_P (`KWS_NPU_IMPL_ASIC),
    .BOOT_INIT_FILE   ("must_not_be_opened.mem")
  ) u_store (
    .clk_i  (1'b0),
    .rst_ni (1'b0)
  );

  initial begin
    #2;
    $fatal(1, "ASIC descriptor_store INIT_FILE guard did not fire");
  end
endmodule

module implementation_profile_asic_legacy_reject_tb;
  descriptor_mem #(
    .DESC_COUNT       (1),
    .IMPLEMENTATION_P (`KWS_NPU_IMPL_ASIC),
    .INIT_FILE        ("must_not_be_opened.mem")
  ) u_legacy (
    .clk_i  (1'b0),
    .rst_ni (1'b0)
  );

  initial begin
    #2;
    $fatal(1, "ASIC descriptor_mem INIT_FILE guard did not fire");
  end
endmodule

module implementation_profile_illegal_reject_tb;
  model_sram_subsys #(
    .IMPLEMENTATION_P (99)
  ) u_model (
    .clk_i  (1'b0),
    .rst_ni (1'b0)
  );

  initial begin
    #2;
    $fatal(1, "illegal IMPLEMENTATION_P guard did not fire");
  end
endmodule
