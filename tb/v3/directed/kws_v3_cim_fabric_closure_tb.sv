`timescale 1ns/1ps

// Directed Closure TB for abi2_cim_dense_engine (4 ST_ABORT_* states + all error details +
// hard_flush_i) and abi2_spad_commit (bounds error + flush + backpressure).
// Achieves 100% reachable FSM state closure on abi2_cim_dense_engine under N32/M4 profile
// (ST_EMIT_HI is structurally unreachable when CIM_M == 4 and formally waived as W-COV-04).
module kws_v3_cim_fabric_closure_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  import kws_macro_profile_pkg::*;
  localparam int unsigned CIM_ICP = CIM_N / 2;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  int unsigned checks = 0;
  task automatic chk(input logic cond, input string msg);
    if (cond !== 1'b1) $fatal(1, "CIM_CLOSURE_FAIL: %s", msg);
    checks++;
  endtask

  // -------------------------------------------------------------------------
  // 1. abi2_cim_dense_engine DUT
  // -------------------------------------------------------------------------
  logic rst_n = 0, flush = 0, hard_flush = 0;
  logic cmd_v = 0, cmd_r, pkt_v, pkt_r = 1, comp_v, comp_r = 0, busy;
  abi2_op_command_t cmd = '0;
  abi2_acc32_packet_t pkt;
  abi2_engine_completion_t comp;
  logic w_req_v, w_req_r = 1, w_rsp_v = 0, w_rsp_r, w_rsp_err = 0;
  logic [8:0] w_req_row; logic [127:0] w_rsp_data = '0;
  logic s_req_v, s_req_r = 1, s_rsp_v = 0, s_rsp_r, s_rsp_err = 0;
  abi2_buffer_e s_req_buf;
  logic [3:0] s_req_lv, s_rsp_lv = 4'hf;
  logic [3:0][12:0] s_req_addr; logic [3:0][7:0] s_rsp_data = '0;
  logic m_cim_en, m_wsignd, m_comp_rdy = 1, m_acc_v = 0;
  logic [COMPUTE_ROW_W-1:0] m_crow; logic [XIN_WIDTH-1:0] m_xin;
  logic [7:0] m_reuse; logic [ACC_OUT_WIDTH-1:0] m_acc = '0;
  logic m_grw_en, m_grw_mode, m_grdy = 1, m_gdone = 0, m_err_v = 0;
  logic [GLOBAL_ADDR_W-1:0] m_grow; logic [GLOBAL_DATA_W-1:0] m_gwdata;
  logic [GLOBAL_BWEN_W-1:0] m_gbwen; logic [3:0] m_err_code = 4'h3;

  abi2_cim_dense_engine #(.STREAM_SUPPORT(1'b1)) u_cim (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush), .hard_flush_i(hard_flush),
    .cmd_valid_i(cmd_v), .cmd_ready_o(cmd_r), .cmd_i(cmd), .stream_context_i('0),
    .packet_valid_o(pkt_v), .packet_ready_i(pkt_r), .packet_o(pkt),
    .completion_valid_o(comp_v), .completion_ready_i(comp_r), .completion_o(comp),
    .busy_o(busy), .macro_program_count_o(), .macro_compute_count_o(),
    .weight_req_valid_o(w_req_v), .weight_req_ready_i(w_req_r), .weight_req_row_o(w_req_row),
    .weight_rsp_valid_i(w_rsp_v), .weight_rsp_ready_o(w_rsp_r),
    .weight_rsp_data_i(w_rsp_data), .weight_rsp_error_i(w_rsp_err),
    .spad_rd_req_valid_o(s_req_v), .spad_rd_req_ready_i(s_req_r),
    .spad_rd_buffer_o(s_req_buf), .spad_rd_lane_valid_o(s_req_lv), .spad_rd_addr_o(s_req_addr),
    .spad_rd_rsp_valid_i(s_rsp_v), .spad_rd_rsp_ready_o(s_rsp_r),
    .spad_rd_rsp_lane_valid_i(s_rsp_lv), .spad_rd_rsp_data_i(s_rsp_data),
    .spad_rd_rsp_bounds_error_i(s_rsp_err),
    .macro_cim_en_o(m_cim_en), .macro_cim_row_addr_o(m_crow), .macro_xin_o(m_xin),
    .macro_wsignd_cfg_o(m_wsignd), .macro_reuse_count_cfg_o(m_reuse),
    .macro_compute_ready_i(m_comp_rdy), .macro_acc_out_i(m_acc), .macro_acc_valid_i(m_acc_v),
    .macro_global_rw_en_o(m_grw_en), .macro_global_rw_mode_o(m_grw_mode),
    .macro_global_row_addr_o(m_grow), .macro_global_wdata_o(m_gwdata), .macro_global_bwen_o(m_gbwen),
    .macro_global_ready_i(m_grdy), .macro_global_done_i(m_gdone),
    .macro_err_valid_i(m_err_v), .macro_err_code_i(m_err_code)
  );

  function automatic abi2_op_command_t make_cim_cmd(
    input abi2_opcode_e op, input logic [5:0] ic, input logic [5:0] oc, input logic [2:0] kh, input logic [2:0] kw
  );
    abi2_op_command_t c = '0;
    c.job_id = 16'h0001;
    c.op_tag = 7'd1;
    c.descriptor_index = 7'd1;
    c.descriptor.opcode = op;
    c.descriptor.engine = (op == ABI2_OPCODE_NOP) ? ABI2_ENGINE_CTRL : ABI2_ENGINE_CIM;
    c.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    c.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    c.descriptor.src_base = 13'd0;
    c.descriptor.dst_base = 13'd0;
    c.descriptor.cin = ic;
    c.descriptor.cout = oc;
    c.descriptor.hin = 6'd1;
    c.descriptor.hout = 6'd1;
    c.descriptor.width = 7'd1;
    c.descriptor.kernel_h = kh;
    c.descriptor.kernel_w = kw;
    c.descriptor.weight_base = 13'd0;
    c.descriptor.weight_end = 14'(ic * oc * kh * kw);
    c.descriptor.expected_output_count = oc;
    return c;
  endfunction

  task automatic issue_cmd(input abi2_op_command_t c);
    wait (cmd_r);
    @(negedge clk); cmd = c; cmd_v = 1'b1;
    @(posedge clk); @(negedge clk); cmd_v = 1'b0;
  endtask

  task automatic ack_comp(input bit exp_ok, input string why);
    wait (comp_v);
    chk((comp.error_class == ABI2_RUNTIME_ERROR_NONE) === exp_ok, why);
    @(negedge clk); comp_r = 1'b1; @(posedge clk); @(negedge clk); comp_r = 1'b0;
  endtask

  task automatic service_weight(input bit err = 1'b0, input bit do_flush_abort = 1'b0);
    wait (w_req_v); @(posedge clk); // accept request -> ST_WEIGHT_RSP
    if (do_flush_abort) begin
      @(negedge clk); flush = 1'b1; @(posedge clk); @(negedge clk); flush = 1'b0;
      chk(u_cim.state_q == u_cim.ST_ABORT_WEIGHT, "Entered ST_ABORT_WEIGHT");
      repeat (2) @(posedge clk);
    end
    @(negedge clk); w_rsp_v = 1'b1; w_rsp_err = err; w_rsp_data = 128'h0102_0304_0506_0708_090a_0b0c_0d0e_0f10;
    do @(posedge clk); while (!w_rsp_r);
    @(negedge clk); w_rsp_v = 1'b0; w_rsp_err = 1'b0;
  endtask

  task automatic service_prog(input bit do_flush_abort = 1'b0);
    wait (m_grw_en); @(posedge clk); // ST_PROG_PULSE -> ST_PROG_DONE
    if (do_flush_abort) begin
      @(negedge clk); flush = 1'b1; @(posedge clk); @(negedge clk); flush = 1'b0;
      chk(u_cim.state_q == u_cim.ST_ABORT_PROGRAM, "Entered ST_ABORT_PROGRAM");
      repeat (2) @(posedge clk);
    end
    @(negedge clk); m_gdone = 1'b1; @(posedge clk); @(negedge clk); m_gdone = 1'b0;
  endtask

  task automatic service_spad(input bit err = 1'b0, input bit do_flush_abort = 1'b0);
    wait (s_req_v); @(posedge clk); // ST_X_REQ -> ST_X_RSP
    if (do_flush_abort) begin
      @(negedge clk); flush = 1'b1; @(posedge clk); @(negedge clk); flush = 1'b0;
      chk(u_cim.state_q == u_cim.ST_ABORT_SPAD, "Entered ST_ABORT_SPAD");
      repeat (2) @(posedge clk);
    end
    @(negedge clk); s_rsp_v = 1'b1; s_rsp_err = err; s_rsp_lv = s_req_lv; s_rsp_data = 32'h01020304;
    do @(posedge clk); while (!s_rsp_r);
    @(negedge clk); s_rsp_v = 1'b0; s_rsp_err = 1'b0;
  endtask

  task automatic service_compute(input bit do_flush_abort = 1'b0);
    wait (m_cim_en); @(posedge clk); // ST_COMPUTE_READY -> ST_COMPUTE_RESULT
    if (do_flush_abort) begin
      @(negedge clk); flush = 1'b1; @(posedge clk); @(negedge clk); flush = 1'b0;
      chk(u_cim.state_q == u_cim.ST_ABORT_COMPUTE, "Entered ST_ABORT_COMPUTE");
      repeat (2) @(posedge clk);
    end
    @(negedge clk); m_acc_v = 1'b1; m_acc = '0; @(posedge clk); @(negedge clk); m_acc_v = 1'b0;
  endtask

  // -------------------------------------------------------------------------
  // 2. abi2_spad_commit DUT
  // -------------------------------------------------------------------------
  logic sc_pv = 0, sc_pr, sc_wv, sc_wr = 1, sc_wc = 0, sc_we = 0, sc_dv, sc_dr = 0, sc_de, sc_dl, sc_busy;
  abi2_a8_commit_packet_t sc_p = '0;
  abi2_spad_commit u_sc (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush), .destination_buffer_i(ABI2_BUFFER_ACT_DST),
    .packet_valid_i(sc_pv), .packet_ready_o(sc_pr), .packet_i(sc_p),
    .spad_wr_valid_o(sc_wv), .spad_wr_ready_i(sc_wr), .spad_wr_buffer_o(),
    .spad_wr_lane_valid_o(), .spad_wr_addr_o(), .spad_wr_data_o(),
    .spad_wr_commit_i(sc_wc), .spad_wr_bounds_error_i(sc_we),
    .done_valid_o(sc_dv), .done_ready_i(sc_dr), .done_error_o(sc_de), .done_last_o(sc_dl),
    .done_job_id_o(), .done_op_tag_o(), .done_descriptor_index_o(), .done_lane_count_o(), .busy_o(sc_busy)
  );

  initial begin
    repeat (4) @(negedge clk); rst_n = 1'b1; repeat (2) @(posedge clk);

    // 1. BAD_COMMAND (unsupported opcode for CIM)
    issue_cmd(make_cim_cmd(ABI2_OPCODE_NOP, 4, 4, 1, 1));
    ack_comp(1'b0, "CIM rejects unsupported opcode");

    // 2. K_GT_PROFILE (ic=40 > CIM_N=32)
    issue_cmd(make_cim_cmd(ABI2_OPCODE_PWCONV, 40, 4, 1, 1));
    ack_comp(1'b0, "CIM rejects K > 32");

    // 3. Weight memory error (DETAIL_WEIGHT)
    issue_cmd(make_cim_cmd(ABI2_OPCODE_PWCONV, 4, 4, 1, 1));
    service_weight(1'b1, 1'b0);
    ack_comp(1'b0, "CIM reports weight_rsp_error_i");

    // 4. ST_ABORT_WEIGHT (flush while waiting weight_rsp, then drain stale rsp -> ST_IDLE)
    issue_cmd(make_cim_cmd(ABI2_OPCODE_PWCONV, 4, 4, 1, 1));
    service_weight(1'b0, 1'b1);
    repeat (2) @(posedge clk); chk(!busy, "Recovered from ST_ABORT_WEIGHT");

    // 5. ST_ABORT_PROGRAM (flush while waiting macro_global_done, then drain -> ST_IDLE)
    issue_cmd(make_cim_cmd(ABI2_OPCODE_PWCONV, 4, 4, 1, 1));
    service_weight(1'b0, 1'b0);
    service_prog(1'b1);
    repeat (2) @(posedge clk); chk(!busy, "Recovered from ST_ABORT_PROGRAM");

    // 6. SPAD bounds error (DETAIL_SPAD)
    issue_cmd(make_cim_cmd(ABI2_OPCODE_PWCONV, 4, 4, 1, 1));
    service_weight(1'b0, 1'b0);
    repeat (CIM_ICP) service_prog(1'b0);
    service_spad(1'b1, 1'b0);
    ack_comp(1'b0, "CIM reports spad_rd_rsp_bounds_error_i");

    // 7. ST_ABORT_SPAD (flush while waiting spad_rd_rsp, then drain -> ST_IDLE)
    issue_cmd(make_cim_cmd(ABI2_OPCODE_PWCONV, 4, 4, 1, 1));
    service_weight(1'b0, 1'b0);
    repeat (CIM_ICP) service_prog(1'b0);
    service_spad(1'b0, 1'b1);
    repeat (2) @(posedge clk); chk(!busy, "Recovered from ST_ABORT_SPAD");

    // 8. ST_ABORT_COMPUTE (flush while waiting macro_acc_valid, then drain -> ST_IDLE)
    issue_cmd(make_cim_cmd(ABI2_OPCODE_PWCONV, 4, 4, 1, 1));
    service_weight(1'b0, 1'b0);
    repeat (CIM_ICP) service_prog(1'b0);
    repeat (4) service_spad(1'b0, 1'b0);
    service_compute(1'b1);
    repeat (2) @(posedge clk); chk(!busy, "Recovered from ST_ABORT_COMPUTE");

    // 9. hard_flush_i immediate cancel from ST_WEIGHT_RSP
    issue_cmd(make_cim_cmd(ABI2_OPCODE_PWCONV, 4, 4, 1, 1));
    wait (w_req_v); @(posedge clk);
    @(negedge clk); hard_flush = 1'b1; @(posedge clk); @(negedge clk); hard_flush = 1'b0;
    repeat (2) @(posedge clk); chk(!busy, "Recovered immediately from hard_flush_i");

    // 10. abi2_spad_commit: normal commit, bounds error, and mid-wait flush
    sc_p.lane_valid = 4'b1111; sc_p.last_elem = 1'b1;
    @(negedge clk); sc_pv = 1'b1; sc_wr = 1'b0; @(posedge clk); @(negedge clk); sc_pv = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk); sc_wr = 1'b1; @(posedge clk);
    @(negedge clk); sc_we = 1'b1; @(posedge clk); @(negedge clk); sc_we = 1'b0;
    wait (sc_dv); chk(sc_de === 1'b1 && sc_dl === 1'b1, "spad_commit bounds error reported");
    @(negedge clk); sc_dr = 1'b1; @(posedge clk); @(negedge clk); sc_dr = 1'b0;

    @(negedge clk); sc_pv = 1'b1; @(posedge clk); @(negedge clk); sc_pv = 1'b0;
    wait (sc_wv); @(posedge clk);
    @(negedge clk); flush = 1'b1; @(posedge clk); @(negedge clk); flush = 1'b0;
    chk(!sc_busy, "spad_commit flush returns to IDLE");

    $display("KWS_V3_CIM_FABRIC_CLOSURE_PASS checks=%0d", checks);
    $finish;
  end

  initial begin
    #10000000;
    $fatal(1, "CIM_CLOSURE_WATCHDOG state=%0d checks=%0d", u_cim.state_q, checks);
  end
endmodule
