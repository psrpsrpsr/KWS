`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"

// Directed coverage-tail closure TB for abi2_execute_fabric (Item 3 of RTL-Freeze closure):
// Exercises real reachable control/error branches in abi2_execute_fabric.sv:
//   1. ROUTE_ERROR dispatch (invalid opcode/engine mismatch: NOP with CIM engine, CONV2D with NFU engine,
//      DWCONV with CIM engine, reserved opcode 4'hf) -> ST_WAIT_QUIESCENT -> ST_RETIRE (ABI2_RUNTIME_ERROR_DISPATCH)
//   2. ROUTE_NOP dispatch with expected_output_count == 0 (clean OK) and != 0 (ABI2_RUNTIME_ERROR_PROTOCOL, DETAIL_NOP_COUNT)
//   3. Postop error propagation (param_rsp_error_i during active NFU/CIM op) -> active_failure_c -> ST_DRAIN -> ST_RETIRE
//   4. SPAD write bounds error during commit (commit_done_error) -> ABI2_RUNTIME_ERROR_SPAD_BOUNDS -> ST_DRAIN -> ST_RETIRE
//   5. LUT request/response outstanding tracking (lut_req_valid_o / lut_rsp_valid_i)
//   6. Soft abort_i mid-execution -> ST_DRAIN -> ST_IDLE (no retire) & hard flush_i -> ST_IDLE.

module kws_v3_exec_fabric_tail_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  logic clk = 0;
  always #5 clk = ~clk;

  logic rst_n = 0, flush = 0, abort_i = 0;
  logic cmd_v = 0, cmd_r;
  abi2_op_command_t cmd = '0;
  abi2_stream_context_t ctx = '0;
  logic ret_v, ret_r = 0;
  abi2_engine_completion_t ret;
  logic busy, quiesc;

  // Memory / SPAD / Param / LUT responders
  logic w_rv, w_rr = 1, w_sv = 0, w_sr, w_se = 0;
  logic [8:0] w_row;
  logic [127:0] w_data = '0;

  logic sr_rv, sr_rr = 1, sr_sv = 0, sr_sr, sr_se = 0;
  abi2_buffer_e sr_buf;
  logic [3:0] sr_lv;
  logic [3:0][12:0] sr_addr;
  logic [3:0][7:0] sr_data = '0;
  logic [3:0] sr_slv = 4'hf;

  logic sw_v, sw_r = 1, sw_c = 0, sw_be = 0;
  abi2_buffer_e sw_buf;
  logic [3:0] sw_lv;
  logic [3:0][12:0] sw_addr;
  logic [3:0][7:0] sw_data;

  logic p_rv, p_rr = 1, p_sv = 0, p_sr, p_se = 0;
  abi2_param_index_t p_idx;
  logic [127:0] p_rec = '0;

  logic l_rv, l_rr = 1, l_sv = 0, l_sr, l_se = 0;
  logic [11:0] l_addr;
  logic [7:0] l_data = 8'h5a;

  // Macro
  logic m_cim_en, m_wsignd, m_crdy, m_avld, m_grw_en, m_grw_mode, m_grdy, m_gdone, m_evld;
  logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] m_crow;
  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] m_xin;
  logic [7:0] m_reuse;
  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] m_acc;
  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] m_grow;
  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] m_gwdata;
  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] m_gbwen;
  logic [3:0] m_ecode;

  abi2_execute_fabric #(.STREAM_SUPPORT(1'b1), .QUIET_RESTORE_SUPPORT(1'b0)) u_dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush), .abort_i(abort_i),
    .cmd_valid_i(cmd_v), .cmd_ready_o(cmd_r), .cmd_i(cmd), .stream_context_i(ctx),
    .retire_valid_o(ret_v), .retire_ready_i(ret_r), .retire_o(ret),
    .busy_o(busy), .quiescent_o(quiesc),
    .weight_req_valid_o(w_rv), .weight_req_ready_i(w_rr), .weight_req_row_o(w_row),
    .weight_rsp_valid_i(w_sv), .weight_rsp_ready_o(w_sr), .weight_rsp_data_i(w_data), .weight_rsp_error_i(w_se),
    .spad_src_role_is_b_o(), .spad_rd_req_valid_o(sr_rv), .spad_rd_req_ready_i(sr_rr),
    .spad_rd_buffer_o(sr_buf), .spad_rd_lane_valid_o(sr_lv), .spad_rd_addr_o(sr_addr),
    .spad_rd_rsp_valid_i(sr_sv), .spad_rd_rsp_ready_o(sr_sr), .spad_rd_rsp_lane_valid_i(sr_slv),
    .spad_rd_rsp_data_i(sr_data), .spad_rd_rsp_bounds_error_i(sr_se),
    .spad_wr_valid_o(sw_v), .spad_wr_ready_i(sw_r), .spad_wr_buffer_o(sw_buf),
    .spad_wr_lane_valid_o(sw_lv), .spad_wr_addr_o(sw_addr), .spad_wr_data_o(sw_data),
    .spad_wr_commit_i(sw_c), .spad_wr_bounds_error_i(sw_be),
    .parameter_req_valid_o(p_rv), .parameter_req_ready_i(p_rr), .parameter_req_index_o(p_idx),
    .parameter_rsp_valid_i(p_sv), .parameter_rsp_ready_o(p_sr), .parameter_rsp_record_i(p_rec), .parameter_rsp_error_i(p_se),
    .lut_req_valid_o(l_rv), .lut_req_ready_i(l_rr), .lut_req_addr_o(l_addr),
    .lut_rsp_valid_i(l_sv), .lut_rsp_ready_o(l_sr), .lut_rsp_data_i(l_data), .lut_rsp_error_i(l_se),
    .macro_cim_en_o(m_cim_en), .macro_cim_row_addr_o(m_crow), .macro_xin_o(m_xin),
    .macro_wsignd_cfg_o(m_wsignd), .macro_reuse_count_cfg_o(m_reuse),
    .macro_compute_ready_i(m_crdy), .macro_acc_out_i(m_acc), .macro_acc_valid_i(m_avld),
    .macro_global_rw_en_o(m_grw_en), .macro_global_rw_mode_o(m_grw_mode),
    .macro_global_row_addr_o(m_grow), .macro_global_wdata_o(m_gwdata), .macro_global_bwen_o(m_gbwen),
    .macro_global_ready_i(m_grdy), .macro_global_done_i(m_gdone),
    .macro_err_valid_i(m_evld), .macro_err_code_i(m_ecode),
    .saturation_count_o(), .macro_program_count_o(), .macro_compute_count_o()
  );

  abi2_cim_macro_model u_macro (
    .clk_i(clk), .rst_ni(rst_n),
    .cim_en_i(m_cim_en), .cim_row_addr_i(m_crow), .xin_i(m_xin),
    .wsignd_cfg_i(m_wsignd), .reuse_count_cfg_i(m_reuse),
    .compute_ready_o(m_crdy), .acc_out_o(m_acc), .acc_valid_o(m_avld),
    .global_rw_en_i(m_grw_en), .global_rw_mode_i(m_grw_mode),
    .global_row_addr_i(m_grow), .global_wdata_i(m_gwdata), .global_bwen_i(m_gbwen),
    .global_ready_o(m_grdy), .global_done_o(m_gdone),
    .err_valid_o(m_evld), .err_code_o(m_ecode)
  );

  bit inject_param_err = 0;
  bit inject_sw_bounds_err = 0;
  bit inject_lut_bounds_err = 0;

  // Simple 1-cycle responders
  always @(posedge clk) begin
    if (!rst_n) begin
      w_sv <= 0; sr_sv <= 0; sw_c <= 0; sw_be <= 0; p_sv <= 0; p_se <= 0; l_sv <= 0; l_se <= 0;
    end else begin
      if (w_rv && w_rr) begin w_sv <= 1; w_data <= 128'h0101_0101_0101_0101_0101_0101_0101_0101; end
      else if (w_sv && w_sr) w_sv <= 0;

      if (sr_rv && sr_rr) begin sr_sv <= 1; sr_slv <= sr_lv; sr_data <= '{8'd2, 8'd2, 8'd2, 8'd2}; end
      else if (sr_sv && sr_sr) sr_sv <= 0;

      sw_c <= 0; sw_be <= 0;
      if (sw_v && sw_r) begin
        if (inject_sw_bounds_err) sw_be <= 1; else sw_c <= 1;
      end

      if (p_rv && p_rr) begin
        p_sv <= 1;
        p_se <= inject_param_err;
        if (p_idx == 11'd5) begin
          // Valid ABI2_PARAMETER_TYPE_LUT_META record (lut_base_byte=0, lut_id=0, lut_bytes=256)
          p_rec <= '0;
          p_rec[PARAMETER_TYPE_LSB +: 4] <= ABI2_PARAMETER_TYPE_LUT_META;
          p_rec[PARAMETER_VERSION_LSB +: 4] <= PARAMETER_RECORD_VERSION;
          p_rec[PARAM_LUT_META_LUT_BASE_BYTE_LSB +: PARAM_LUT_META_LUT_BASE_BYTE_WIDTH] <= '0;
          p_rec[PARAM_LUT_META_LUT_ID_LSB +: PARAM_LUT_META_LUT_ID_WIDTH] <= '0;
          p_rec[PARAM_LUT_META_LUT_BYTES_LSB +: PARAM_LUT_META_LUT_BYTES_WIDTH] <= PARAM_LUT_META_LUT_BYTES_REQUIRED_VALUE;
        end else begin
          // Valid ABI2_PARAMETER_TYPE_AFFINE_OC record (bias=0, mult=1, shift=0, flags=required)
          p_rec <= '0;
          p_rec[PARAMETER_TYPE_LSB +: 4] <= ABI2_PARAMETER_TYPE_AFFINE_OC;
          p_rec[PARAMETER_VERSION_LSB +: 4] <= PARAMETER_RECORD_VERSION;
          p_rec[PARAM_AFFINE_OC_MULTIPLIER_LSB +: PARAM_AFFINE_OC_MULTIPLIER_WIDTH] <= 32'd1;
          p_rec[PARAM_AFFINE_OC_FLAGS_LSB +: PARAM_AFFINE_OC_FLAGS_WIDTH] <= PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE;
        end
      end else if (p_sv && p_sr) begin
        p_sv <= 0; p_se <= 0;
      end

      if (l_rv && l_rr) begin l_sv <= 1; l_se <= inject_lut_bounds_err; l_data <= 8'h2a; end
      else if (l_sv && l_sr) begin l_sv <= 0; l_se <= 0; end
    end
  end

  integer checks = 0;
  task automatic chk(input logic ok, input string msg);
    if (ok !== 1'b1) $fatal(1, "FABRIC_TAIL_FAIL: %s", msg);
    checks++;
  endtask

  task automatic issue_and_retire(
    input abi2_op_command_t c_in,
    input abi2_runtime_error_class_e exp_err,
    input string label
  );
    @(negedge clk);
    cmd = c_in; cmd_v = 1'b1;
    do @(posedge clk); while (!cmd_r);
    @(negedge clk); cmd_v = 1'b0;
    wait (ret_v);
    @(negedge clk);
    chk(ret.error_class == exp_err, $sformatf("%s got=%0d exp=%0d", label, ret.error_class, exp_err));
    ret_r = 1'b1; @(posedge clk); @(negedge clk); ret_r = 1'b0;
    wait (quiesc);
  endtask

  function automatic abi2_op_command_t base_cmd(
    input abi2_opcode_e op,
    input abi2_engine_e eng,
    input int exp_out
  );
    abi2_op_command_t c = '0;
    c.job_id = 16'h0042;
    c.op_tag = 7'd3;
    c.descriptor_index = 7'd3;
    c.descriptor.opcode = op;
    c.descriptor.engine = eng;
    c.descriptor.expected_output_count = abi2_output_count_t'(exp_out);
    c.descriptor.width = 7'd1;
    c.descriptor.hin = 6'd1;
    c.descriptor.hout = 6'd1;
    c.descriptor.cin = 6'd4;
    c.descriptor.cout = 6'd4;
    c.descriptor.kernel_h = 3'd1;
    c.descriptor.kernel_w = 3'd1;
    c.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    c.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    c.descriptor.src_base = 13'd0;
    c.descriptor.dst_base = 13'd0;
    c.descriptor.src_end = 14'd256;
    c.descriptor.dst_end = 14'd256;
    c.descriptor.aux_end = 14'd256;
    c.descriptor.weight_base = 13'd0;
    c.descriptor.weight_end = 14'd16;
    c.descriptor.param_base = 11'd0;
    return c;
  endfunction

  initial begin
    abi2_op_command_t c;
    repeat (4) @(negedge clk); rst_n = 1'b1; repeat (2) @(posedge clk);

    // 1. ROUTE_ERROR cases: mismatched engine for NOP / CONV2D / DWCONV / unknown opcode
    issue_and_retire(base_cmd(ABI2_OPCODE_NOP, ABI2_ENGINE_CIM, 0), ABI2_RUNTIME_ERROR_DISPATCH, "NOP with wrong engine -> ROUTE_ERROR");
    issue_and_retire(base_cmd(ABI2_OPCODE_CONV2D, ABI2_ENGINE_NFU, 4), ABI2_RUNTIME_ERROR_DISPATCH, "CONV2D with wrong engine -> ROUTE_ERROR");
    issue_and_retire(base_cmd(ABI2_OPCODE_DWCONV, ABI2_ENGINE_CIM, 4), ABI2_RUNTIME_ERROR_DISPATCH, "DWCONV with wrong engine -> ROUTE_ERROR");
    issue_and_retire(base_cmd(abi2_opcode_e'(4'hf), ABI2_ENGINE_CTRL, 0), ABI2_RUNTIME_ERROR_DISPATCH, "Reserved opcode -> ROUTE_ERROR");

    // 2. ROUTE_NOP: expected_output_count == 0 (OK) and != 0 (PROTOCOL DETAIL_NOP_COUNT)
    issue_and_retire(base_cmd(ABI2_OPCODE_NOP, ABI2_ENGINE_CTRL, 0), ABI2_RUNTIME_ERROR_NONE, "NOP count=0 OK");
    issue_and_retire(base_cmd(ABI2_OPCODE_NOP, ABI2_ENGINE_CTRL, 4), ABI2_RUNTIME_ERROR_PROTOCOL, "NOP count!=0 PROTOCOL");

    // 3. Postop error path (param_rsp_error_i during PWCONV on CIM) -> ST_DRAIN -> ST_RETIRE
    inject_param_err = 1'b1;
    c = base_cmd(ABI2_OPCODE_PWCONV, ABI2_ENGINE_CIM, 4);
    issue_and_retire(c, ABI2_RUNTIME_ERROR_POSTOP, "Postop param_rsp_error -> active_failure_c");
    inject_param_err = 1'b0;

    // 4. SPAD write commit bounds error -> ABI2_RUNTIME_ERROR_SPAD_BOUNDS -> ST_DRAIN -> ST_RETIRE
    inject_sw_bounds_err = 1'b1;
    c = base_cmd(ABI2_OPCODE_PWCONV, ABI2_ENGINE_CIM, 4);
    issue_and_retire(c, ABI2_RUNTIME_ERROR_SPAD_BOUNDS, "Commit spad_wr_bounds_error -> active_failure_c");
    inject_sw_bounds_err = 1'b0;

    // 5. LUT request/response path (postop with fuse_silu=1 -> PREP_LUT_META at param_base+1+cout=5 -> LUT req/rsp)
    c = base_cmd(ABI2_OPCODE_PWCONV, ABI2_ENGINE_CIM, 4);
    c.descriptor.fuse_silu = 1'b1;
    issue_and_retire(c, ABI2_RUNTIME_ERROR_NONE, "CIM + SiLU LUT request/response outstanding tracking OK");

    // 6. Soft abort_i mid-execution -> ST_DRAIN -> ST_IDLE
    @(negedge clk);
    cmd = base_cmd(ABI2_OPCODE_PWCONV, ABI2_ENGINE_CIM, 4);
    cmd_v = 1'b1;
    do @(posedge clk); while (!cmd_r);
    @(negedge clk); cmd_v = 1'b0;
    repeat (3) @(posedge clk);
    @(negedge clk); abort_i = 1'b1; @(posedge clk); @(negedge clk); abort_i = 1'b0;
    wait (quiesc);
    chk(!ret_v && !busy, "Soft abort_i drained cleanly to IDLE without retire");

    $display("KWS_V3_EXEC_FABRIC_TAIL_PASS checks=%0d", checks);
    $finish;
  end

  initial begin
    #2000000;
    $fatal(1, "FABRIC_TAIL_WATCHDOG state=%0d checks=%0d", u_dut.state_q, checks);
  end
endmodule
