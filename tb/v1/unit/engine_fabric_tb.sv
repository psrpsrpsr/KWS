`timescale 1ns/1ps

module engine_fabric_tb;
  import kws_npu_pkg::*;

  logic clk;
  logic rst_n;
  logic owner_valid;
  npu_engine_e owner;
  logic ctrl_v, ctrl_r, nfu_v, nfu_r, cim_v, cim_r;
  engine_rsp_t ctrl_rsp, nfu_rsp, cim_rsp, merged_rsp;
  logic rsp_v, rsp_r, rsp_err_v, rsp_err_r;
  npu_error_event_t rsp_err;

  logic nfu_result_v, nfu_result_r, cim_result_v, cim_result_r;
  eng_result_t nfu_result, cim_result, merged_result;
  logic result_v, result_r, result_err_v, result_err_r;
  npu_error_event_t result_err;

  logic [2:0] err_src_valid;
  logic [2:0] err_src_ready;
  npu_error_event_t err_src [2:0];
  logic err_out_valid;
  logic err_out_ready;
  npu_error_event_t err_out;

  engine_rsp_mux dut_rsp (.*,
    .owner_valid_i(owner_valid), .owner_i(owner),
    .ctrl_valid_i(ctrl_v), .ctrl_ready_o(ctrl_r), .ctrl_rsp_i(ctrl_rsp),
    .nfu_valid_i(nfu_v), .nfu_ready_o(nfu_r), .nfu_rsp_i(nfu_rsp),
    .cim_valid_i(cim_v), .cim_ready_o(cim_r), .cim_rsp_i(cim_rsp),
    .rsp_valid_o(rsp_v), .rsp_ready_i(rsp_r), .rsp_o(merged_rsp),
    .err_valid_o(rsp_err_v), .err_ready_i(rsp_err_r), .err_o(rsp_err)
  );

  engine_result_mux dut_result (
    .owner_valid_i(owner_valid), .owner_i(owner),
    .nfu_valid_i(nfu_result_v), .nfu_ready_o(nfu_result_r),
    .nfu_result_i(nfu_result),
    .cim_valid_i(cim_result_v), .cim_ready_o(cim_result_r),
    .cim_result_i(cim_result),
    .result_valid_o(result_v), .result_ready_i(result_r),
    .result_o(merged_result),
    .err_valid_o(result_err_v), .err_ready_i(result_err_r),
    .err_o(result_err)
  );

  npu_error_arbiter #(.NUM_SOURCES(3)) dut_error (
    .clk_i(clk), .rst_ni(rst_n), .src_valid_i(err_src_valid),
    .src_ready_o(err_src_ready), .src_event_i(err_src),
    .event_valid_o(err_out_valid), .event_ready_i(err_out_ready),
    .event_o(err_out)
  );

  always #5 clk = ~clk;

  initial begin
    npu_error_event_t held;
    clk = 1'b0;
    rst_n = 1'b0;
    owner_valid = 1'b0;
    owner = ENG_CTRL;
    ctrl_v = 1'b0; nfu_v = 1'b0; cim_v = 1'b0; rsp_r = 1'b0;
    ctrl_rsp = '0; nfu_rsp = '0; cim_rsp = '0;
    rsp_err_r = 1'b0;
    nfu_result_v = 1'b0; cim_result_v = 1'b0; result_r = 1'b0;
    nfu_result = '0; cim_result = '0; result_err_r = 1'b0;
    err_src_valid = '0; err_out_ready = 1'b0;
    err_src[0] = '0; err_src[1] = '0; err_src[2] = '0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;

    // Legal owner response is routed and held by its producer.
    owner_valid = 1'b1;
    owner = ENG_NFU;
    nfu_rsp.job_id = 16'h1111;
    nfu_rsp.desc_index = 7'd3;
    nfu_v = 1'b1;
    #1;
    if (!rsp_v || rsp_err_v || (merged_rsp !== nfu_rsp) || nfu_r) begin
      $fatal(1, "legal NFU response route mismatch");
    end
    rsp_r = 1'b1;
    #1;
    if (!nfu_r) $fatal(1, "NFU response ready was not returned");
    nfu_v = 1'b0; rsp_r = 1'b0;

    // Simultaneous responses are an error, never priority-selected.
    ctrl_v = 1'b1; nfu_v = 1'b1;
    #1;
    if (rsp_v || !rsp_err_v || ctrl_r || nfu_r) begin
      $fatal(1, "response conflict was not losslessly rejected");
    end
    rsp_err_r = 1'b1;
    #1;
    if (!ctrl_r || !nfu_r) $fatal(1, "conflicting responses did not drain");
    ctrl_v = 1'b0; nfu_v = 1'b0; rsp_err_r = 1'b0;

    // A CIM result from an NFU owner is likewise rejected.
    cim_result.desc_index = 7'd5;
    cim_result_v = 1'b1;
    #1;
    if (result_v || !result_err_v || cim_result_r) begin
      $fatal(1, "wrong-owner result was not rejected");
    end
    result_err_r = 1'b1;
    #1;
    if (!cim_result_r) $fatal(1, "wrong-owner result did not drain");
    cim_result_v = 1'b0; result_err_r = 1'b0;

    // Arbiter registers source 1.  A later higher-priority source 0 must not
    // alter the visible event while downstream is stalled.
    err_src[1].code = NPU_ERR_CIM;
    err_src[1].detail = 8'h21;
    err_src_valid[1] = 1'b1;
    @(posedge clk);
    #1;
    if (!err_out_valid || (err_out.code != NPU_ERR_CIM)) begin
      $fatal(1, "error arbiter did not capture source 1");
    end
    err_src_valid[1] = 1'b0;
    held = err_out;
    err_src[0].code = NPU_ERR_NFU;
    err_src_valid[0] = 1'b1;
    repeat (3) begin
      @(posedge clk);
      #1;
      if (!err_out_valid || (err_out !== held) || (err_src_ready != 0)) begin
        $fatal(1, "registered error changed under backpressure");
      end
    end
    err_out_ready = 1'b1;
    @(posedge clk);
    #1;
    if (!err_out_valid || (err_out.code != NPU_ERR_NFU)) begin
      $fatal(1, "error arbiter did not replace consumed event");
    end
    err_src_valid[0] = 1'b0;
    @(posedge clk);
    #1 err_out_ready = 1'b0;
    if (err_out_valid) $fatal(1, "error arbiter output did not retire");

    $display("engine_fabric_tb PASS");
    $finish;
  end

endmodule
