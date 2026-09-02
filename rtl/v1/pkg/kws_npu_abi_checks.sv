`timescale 1ns/1ps

module kws_npu_abi_checks;
  import kws_npu_pkg::*;

  initial begin
    if ($bits(npu_desc_raw_t) != 128) begin
      $fatal(1, "npu_desc_raw_t ABI must remain 128 bits");
    end
    if ($bits(act24_t) != 24) begin
      $fatal(1, "act24_t ABI must remain 24 bits");
    end
    if ($bits(acc40_t) != 40) begin
      $fatal(1, "acc40_t ABI must remain 40 bits");
    end
    if (DESC_DEPTH != 96) begin
      $fatal(1, "KWS-NPU v1.2 descriptor depth must remain 96");
    end
    if ((ACT_BANKS != 4) || (NFU_CLUSTERS != 4) || (NFU_LANES != 4)) begin
      $fatal(1, "KWS-NPU v1.2 four-bank/four-cluster/four-lane profile changed");
    end
    if ((CIM_N != 64) || (CIM_M != 8) || (CIM_R != 18) ||
        (CIM_ACC_W != 24) || (CIM_ICP_N != 32) ||
        (CIM_XIN_W != 512) || (CIM_PROG_W != 128)) begin
      $fatal(1, "Macro-CIM release point must remain N64/M8/R18/ACC24");
    end
    if ((PARAM_RECORDS != 2048) || (PARAM_BANK_DEPTH != 512) ||
        (PARAM_INDEX_W != 11) || (PARAM_ROW_W != 9)) begin
      $fatal(1, "KWS-NPU v1.2 parameter SRAM/ABI must be 2048 records, 11-bit index");
    end
    if (kws_model_meta_pkg::DESC_COUNT > DESC_DEPTH) begin
      $fatal(1, "boot model descriptor count exceeds one 96-entry bank");
    end
    if (kws_model_meta_pkg::WEIGHT_BYTES > 8192) begin
      $fatal(1, "model weights exceed the v1.2 on-chip image");
    end
    if (kws_model_meta_pkg::PARAM_RECORDS > PARAM_RECORDS) begin
      $fatal(1, "model parameters exceed the v1.2 on-chip image");
    end
    if ((kws_model_meta_pkg::INPUT_ELEMENTS != INPUT_ELEMENTS) ||
        (kws_model_meta_pkg::OUTPUT_ELEMENTS != OUTPUT_ELEMENTS)) begin
      $fatal(1, "model tensor ABI does not match the fixed KWS profile");
    end
  end

endmodule
