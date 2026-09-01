`timescale 1ns/1ps

module cim_linear_engine_tb;
  import kws_npu_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;

  logic cmd_valid;
  logic cmd_ready;
  op_cmd_t cmd;
  logic signed [15:0] pre_mult;
  logic [5:0] pre_shift;
  npu_round_e pre_round;

  logic result_valid;
  logic result_ready;
  eng_result_t result;
  logic engine_rsp_valid;
  logic engine_rsp_ready;
  engine_rsp_t engine_rsp;
  logic error_valid;
  logic error_ready;
  npu_error_event_t error_event;
  logic engine_busy;
  logic [31:0] precision_sat_count;

  logic spad_req_valid;
  logic spad_req_ready;
  npu_buffer_e spad_buffer;
  logic [12:0] spad_position;
  logic [10:0] spad_channel_base;
  logic [12:0] spad_row_base;
  logic [6:0] spad_valid_count;
  logic spad_spatial;
  op_cmd_t spad_cmd;
  logic [6:0] spad_output_w;
  logic [5:0] spad_output_h;
  logic [10:0] spad_k_base;
  logic spad_rsp_valid;
  logic spad_rsp_ready;
  logic [CIM_N-1:0][23:0] spad_rsp_data;
  logic spad_rsp_fast_a8;
  logic [CIM_XIN_W-1:0] spad_rsp_xin;
  logic spad_rsp_error;
  npu_error_event_t spad_rsp_error_event;

  logic weight_req_valid;
  logic weight_req_ready;
  logic [12:0] weight_base;
  logic [3:0] weight_oc_group;
  logic [4:0] weight_k_tile;
  logic [6:0] weight_valid_count;
  logic [10:0] weight_k_total;
  logic [5:0] weight_cout;
  logic weight_rsp_valid;
  logic weight_rsp_ready;
  logic [CIM_M-1:0][CIM_N-1:0][7:0] weight_rsp_data;
  logic weight_rsp_error;

  logic adapter_flush;
  logic prog_req_valid;
  logic prog_req_ready;
  logic [CIM_GLOBAL_ADDR_W-1:0] prog_addr;
  logic [CIM_PROG_W-1:0] prog_data;
  logic [CIM_PROG_BE_W-1:0] prog_bwen;
  logic prog_rsp_valid;
  logic prog_rsp_ready;
  npu_error_e prog_rsp_status;
  logic [3:0] prog_rsp_macro_code;
  logic compute_cmd_valid;
  logic compute_cmd_ready;
  logic [4:0] compute_row;
  logic [7:0] compute_reuse;
  logic [4:0] compute_expected;
  logic xin_valid;
  logic xin_ready;
  logic [CIM_XIN_W-1:0] adapter_xin;
  logic adapter_result_valid;
  logic adapter_result_ready;
  logic [CIM_M-1:0][39:0] adapter_result_data;
  logic [4:0] adapter_result_index;
  logic adapter_result_last;
  logic compute_rsp_valid;
  logic compute_rsp_ready;
  npu_error_e compute_rsp_status;
  logic [3:0] compute_rsp_macro_code;
  logic [4:0] compute_rsp_count;
  logic adapter_busy;

  logic macro_cim_en;
  logic [4:0] macro_cim_row;
  logic [CIM_XIN_W-1:0] macro_xin;
  logic macro_wsignd;
  logic [7:0] macro_reuse;
  logic macro_compute_ready;
  logic [CIM_ACC_OUT_W-1:0] macro_acc_out;
  logic macro_acc_valid;
  logic macro_compute_done;
  logic macro_global_en;
  logic macro_global_mode;
  logic [CIM_GLOBAL_ADDR_W-1:0] macro_global_addr;
  logic [CIM_PROG_W-1:0] macro_global_data;
  logic [CIM_PROG_BE_W-1:0] macro_global_bwen;
  logic macro_global_ready;
  logic macro_global_done;
  logic [1:0] macro_mux_sel;
  logic [$clog2(CIM_ICP_N)-1:0] macro_dbg_icp_sel;
  logic macro_sd;
  logic macro_slp;
  logic [7:0] macro_rt;
  logic [7:0] macro_wt;
  logic [3:0] macro_tm;
  logic model_err_valid;
  logic [3:0] model_err_code;
  logic adapter_err_valid;
  logic [3:0] adapter_err_code;
  logic inject_macro_error;
  logic [3:0] injected_macro_code;

  logic [CIM_M*4-1:0] model_gread_data;
  logic model_gread_valid;
  logic model_all_aligned;
  logic model_dbg_aligned;
  logic model_dbg_grant;
  logic model_dbg_seen;
  logic [7:0] model_dbg_conflicts;

  logic signed [23:0] activation_mem [0:31][0:1199];
  logic signed [7:0]  weight_mem [0:63][0:1199];
  logic force_spad_error;
  logic force_weight_error;
  logic use_fast_a8_service;
  logic service_stall_enable;
  integer service_cycle;
  integer spad_request_count;
  integer weight_request_count;
  integer program_pulse_count;
  integer compute_pulse_count;
  logic [4:0] compute_row_trace [0:511];

  cim_linear_engine dut (
    .clk_i                              (clk),
    .rst_ni                             (rst_n),
    .flush_i                            (flush),
    .cmd_valid_i                        (cmd_valid),
    .cmd_ready_o                        (cmd_ready),
    .cmd_i                              (cmd),
    .cim_pre_mult_i                     (pre_mult),
    .cim_pre_shift_i                    (pre_shift),
    .cim_pre_round_i                    (pre_round),
    .result_valid_o                     (result_valid),
    .result_ready_i                     (result_ready),
    .result_o                           (result),
    .engine_rsp_valid_o                 (engine_rsp_valid),
    .engine_rsp_ready_i                 (engine_rsp_ready),
    .engine_rsp_o                       (engine_rsp),
    .error_valid_o                      (error_valid),
    .error_ready_i                      (error_ready),
    .error_o                            (error_event),
    .busy_o                             (engine_busy),
    .precision_sat_count_o              (precision_sat_count),
    .spad_line_req_valid_o              (spad_req_valid),
    .spad_line_req_ready_i              (spad_req_ready),
    .spad_line_buffer_o                 (spad_buffer),
    .spad_line_position_o               (spad_position),
    .spad_line_channel_base_o           (spad_channel_base),
    .spad_line_row_base_o               (spad_row_base),
    .spad_line_valid_count_o            (spad_valid_count),
    .spad_line_spatial_o                (spad_spatial),
    .spad_line_cmd_o                    (spad_cmd),
    .spad_line_output_w_o               (spad_output_w),
    .spad_line_output_h_o               (spad_output_h),
    .spad_line_k_base_o                 (spad_k_base),
    .spad_line_rsp_valid_i              (spad_rsp_valid),
    .spad_line_rsp_ready_o              (spad_rsp_ready),
    .spad_line_rsp_data_i               (spad_rsp_data),
    .spad_line_rsp_fast_a8_i            (spad_rsp_fast_a8),
    .spad_line_rsp_xin_i                (spad_rsp_xin),
    .spad_line_rsp_error_i              (spad_rsp_error),
    .spad_line_rsp_error_event_i        (spad_rsp_error_event),
    .weight_line_req_valid_o            (weight_req_valid),
    .weight_line_req_ready_i            (weight_req_ready),
    .weight_line_base_o                 (weight_base),
    .weight_line_oc_group_o             (weight_oc_group),
    .weight_line_k_tile_o               (weight_k_tile),
    .weight_line_valid_count_o          (weight_valid_count),
    .weight_line_k_total_o              (weight_k_total),
    .weight_line_cout_o                 (weight_cout),
    .weight_line_rsp_valid_i            (weight_rsp_valid),
    .weight_line_rsp_ready_o            (weight_rsp_ready),
    .weight_line_rsp_data_i             (weight_rsp_data),
    .weight_line_rsp_error_i            (weight_rsp_error),
    .adapter_flush_o                    (adapter_flush),
    .adapter_prog_req_valid_o           (prog_req_valid),
    .adapter_prog_req_ready_i           (prog_req_ready),
    .adapter_prog_addr_o                (prog_addr),
    .adapter_prog_data_o                (prog_data),
    .adapter_prog_bwen_o                (prog_bwen),
    .adapter_prog_rsp_valid_i           (prog_rsp_valid),
    .adapter_prog_rsp_ready_o           (prog_rsp_ready),
    .adapter_prog_rsp_status_i          (prog_rsp_status),
    .adapter_prog_rsp_macro_code_i      (prog_rsp_macro_code),
    .adapter_compute_cmd_valid_o        (compute_cmd_valid),
    .adapter_compute_cmd_ready_i        (compute_cmd_ready),
    .adapter_compute_row_o              (compute_row),
    .adapter_compute_reuse_count_o      (compute_reuse),
    .adapter_compute_expected_results_o (compute_expected),
    .adapter_xin_valid_o                (xin_valid),
    .adapter_xin_ready_i                (xin_ready),
    .adapter_xin_o                      (adapter_xin),
    .adapter_result_valid_i             (adapter_result_valid),
    .adapter_result_ready_o             (adapter_result_ready),
    .adapter_result_data_i              (adapter_result_data),
    .adapter_result_index_i             (adapter_result_index),
    .adapter_result_last_i              (adapter_result_last),
    .adapter_compute_rsp_valid_i        (compute_rsp_valid),
    .adapter_compute_rsp_ready_o        (compute_rsp_ready),
    .adapter_compute_rsp_status_i       (compute_rsp_status),
    .adapter_compute_rsp_macro_code_i   (compute_rsp_macro_code),
    .adapter_compute_rsp_result_count_i (compute_rsp_count),
    .adapter_busy_i                     (adapter_busy)
  );

  cim_macro_adapter u_adapter (
    .clk_i                       (clk),
    .rst_ni                      (rst_n),
    .flush_i                     (adapter_flush),
    .prog_req_valid_i            (prog_req_valid),
    .prog_req_ready_o            (prog_req_ready),
    .prog_addr_i                 (prog_addr),
    .prog_data_i                 (prog_data),
    .prog_bwen_i                 (prog_bwen),
    .prog_rsp_valid_o            (prog_rsp_valid),
    .prog_rsp_ready_i            (prog_rsp_ready),
    .prog_rsp_status_o           (prog_rsp_status),
    .prog_rsp_macro_code_o       (prog_rsp_macro_code),
    .compute_cmd_valid_i         (compute_cmd_valid),
    .compute_cmd_ready_o         (compute_cmd_ready),
    .compute_row_i               (compute_row),
    .compute_reuse_count_i       (compute_reuse),
    .compute_expected_results_i  (compute_expected),
    .xin_valid_i                 (xin_valid),
    .xin_ready_o                 (xin_ready),
    .xin_i                       (adapter_xin),
    .result_valid_o              (adapter_result_valid),
    .result_ready_i              (adapter_result_ready),
    .result_data_o               (adapter_result_data),
    .result_index_o              (adapter_result_index),
    .result_last_o               (adapter_result_last),
    .compute_rsp_valid_o         (compute_rsp_valid),
    .compute_rsp_ready_i         (compute_rsp_ready),
    .compute_rsp_status_o        (compute_rsp_status),
    .compute_rsp_macro_code_o    (compute_rsp_macro_code),
    .compute_rsp_result_count_o  (compute_rsp_count),
    .busy_o                      (adapter_busy),
    .macro_cim_en_o              (macro_cim_en),
    .macro_cim_row_addr_o        (macro_cim_row),
    .macro_xin_o                 (macro_xin),
    .macro_wsignd_cfg_o          (macro_wsignd),
    .macro_reuse_count_cfg_o     (macro_reuse),
    .macro_compute_ready_i       (macro_compute_ready),
    .macro_acc_out_i             (macro_acc_out),
    .macro_acc_valid_i           (macro_acc_valid),
    .macro_dbg_compute_done_i    (macro_compute_done),
    .macro_global_rw_en_o        (macro_global_en),
    .macro_global_rw_mode_o      (macro_global_mode),
    .macro_global_row_addr_o     (macro_global_addr),
    .macro_global_wdata_o        (macro_global_data),
    .macro_global_bwen_o         (macro_global_bwen),
    .macro_global_ready_i        (macro_global_ready),
    .macro_global_done_i         (macro_global_done),
    .macro_mux_sel_o             (macro_mux_sel),
    .macro_dbg_icp_sel_o         (macro_dbg_icp_sel),
    .macro_sd_o                  (macro_sd),
    .macro_slp_o                 (macro_slp),
    .macro_rt_o                  (macro_rt),
    .macro_wt_o                  (macro_wt),
    .macro_tm_o                  (macro_tm),
    .macro_err_valid_i           (adapter_err_valid),
    .macro_err_code_i            (adapter_err_code)
  );

  cim_macro_model u_model (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .cim_en                 (macro_cim_en),
    .cim_row_addr           (macro_cim_row),
    .global_rw_en           (macro_global_en),
    .global_rw_mode         (macro_global_mode),
    .global_row_addr        (macro_global_addr),
    .global_wdata           (macro_global_data),
    .global_bwen            (macro_global_bwen),
    .MUX_SEL                (macro_mux_sel),
    .wsignd_cfg             (macro_wsignd),
    .reuse_count_cfg        (macro_reuse),
    .dbg_icp_sel            (macro_dbg_icp_sel),
    .xin                    (macro_xin),
    .SD                     (macro_sd),
    .SLP                    (macro_slp),
    .RT                     (macro_rt),
    .WT                     (macro_wt),
    .TM                     (macro_tm),
    .acc_out                (macro_acc_out),
    .acc_valid              (macro_acc_valid),
    .gread_data             (model_gread_data),
    .gread_valid            (model_gread_valid),
    .compute_ready          (macro_compute_ready),
    .global_ready           (macro_global_ready),
    .dbg_compute_done       (macro_compute_done),
    .global_done            (macro_global_done),
    .ALL_ALIGNED            (model_all_aligned),
    .ERR_CODE               (model_err_code),
    .ERR_VALID              (model_err_valid),
    .dbg_icp_epoch_aligned  (model_dbg_aligned),
    .dbg_icp_access_grant   (model_dbg_grant),
    .dbg_icp_pg_sel_seen    (model_dbg_seen),
    .dbg_icp_conflict_count (model_dbg_conflicts)
  );

  assign adapter_err_valid = model_err_valid || inject_macro_error;
  assign adapter_err_code = inject_macro_error ?
                            injected_macro_code : model_err_code;

  // Deterministic line services.  Responses are one-entry elastic registers,
  // so they also check that the engine does not depend on combinational RAM.
  assign spad_req_ready = rst_n && !spad_rsp_valid &&
                          (!service_stall_enable || (service_cycle[1:0] != 0));
  assign weight_req_ready = rst_n && !weight_rsp_valid &&
                             (!service_stall_enable || (service_cycle[2:0] != 0));

  always_comb begin
    spad_rsp_error_event = '0;
    if (spad_rsp_error) begin
      spad_rsp_error_event.code = NPU_ERR_SPAD_BOUNDS;
      spad_rsp_error_event.desc_index = cmd.desc_index;
      spad_rsp_error_event.controller_state = CTRL_RUN;
      spad_rsp_error_event.detail = 8'h30;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin : p_line_services
    integer lane;
    integer channel;
    integer oc0;
    integer oc_lane;
    if (!rst_n) begin
      service_cycle       <= 0;
      spad_rsp_valid      <= 1'b0;
      spad_rsp_data       <= '0;
      spad_rsp_fast_a8    <= 1'b0;
      spad_rsp_xin        <= '0;
      spad_rsp_error      <= 1'b0;
      weight_rsp_valid    <= 1'b0;
      weight_rsp_data     <= '0;
      weight_rsp_error    <= 1'b0;
      spad_request_count  <= 0;
      weight_request_count <= 0;
      program_pulse_count <= 0;
      compute_pulse_count <= 0;
    end else if (flush) begin
      service_cycle    <= service_cycle + 1;
      spad_rsp_valid   <= 1'b0;
      weight_rsp_valid <= 1'b0;
    end else begin
      service_cycle <= service_cycle + 1;
      if (spad_rsp_valid && spad_rsp_ready) begin
        spad_rsp_valid <= 1'b0;
      end
      if (weight_rsp_valid && weight_rsp_ready) begin
        weight_rsp_valid <= 1'b0;
      end
      if (spad_req_valid && spad_req_ready) begin
        spad_rsp_data    <= '0;
        spad_rsp_xin     <= '0;
        spad_rsp_fast_a8 <= use_fast_a8_service;
        spad_rsp_error   <= force_spad_error;
        for (lane = 0; lane < CIM_N; lane = lane + 1) begin
          channel = spad_channel_base + lane;
          if ((lane < spad_valid_count) && (channel < 1200) &&
              (spad_position < 32)) begin
            spad_rsp_data[lane] <= activation_mem[spad_position][channel];
            spad_rsp_xin[lane*8 +: 8] <=
                activation_mem[spad_position][channel][7:0];
          end
        end
        spad_rsp_valid     <= 1'b1;
        spad_request_count <= spad_request_count + 1;
      end
      if (weight_req_valid && weight_req_ready) begin
        weight_rsp_data  <= '0;
        weight_rsp_error <= force_weight_error;
        oc0 = weight_oc_group * CIM_M;
        for (oc_lane = 0; oc_lane < CIM_M; oc_lane = oc_lane + 1) begin
          for (lane = 0; lane < CIM_N; lane = lane + 1) begin
            channel = int'(weight_k_tile) * CIM_N + lane;
            if ((lane < weight_valid_count) &&
                (channel < weight_k_total) &&
                ((oc0 + oc_lane) < weight_cout)) begin
              weight_rsp_data[oc_lane][lane] <=
                  weight_mem[oc0 + oc_lane][channel];
            end
          end
        end
        weight_rsp_valid     <= 1'b1;
        weight_request_count <= weight_request_count + 1;
      end
      if (macro_global_en) begin
        program_pulse_count <= program_pulse_count + 1;
      end
      if (macro_cim_en) begin
        compute_row_trace[compute_pulse_count] <= macro_cim_row;
        compute_pulse_count <= compute_pulse_count + 1;
      end
    end
  end

  always #5 clk = ~clk;

  task automatic clear_memories;
    integer p;
    integer c;
    begin
      for (p = 0; p < 32; p = p + 1) begin
        for (c = 0; c < 1200; c = c + 1) begin
          activation_mem[p][c] = '0;
        end
      end
      for (p = 0; p < 64; p = p + 1) begin
        for (c = 0; c < 1200; c = c + 1) begin
          weight_mem[p][c] = '0;
        end
      end
    end
  endtask

  function automatic op_cmd_t make_cmd(
    input npu_opcode_e opcode,
    input logic [5:0] cin,
    input logic [5:0] cout,
    input logic [6:0] width,
    input logic [5:0] hout,
    input logic [12:0] src_base,
    input logic [12:0] dst_base,
    input logic [12:0] weight_base_value,
    input logic [PARAM_INDEX_W-1:0] param_base_value,
    input logic [16:0] expected_count,
    input logic [6:0] tag
  );
    op_cmd_t value;
    begin
      value = '0;
      value.job_id                     = 16'h1234;
      value.op_tag                     = tag;
      value.desc_index                 = tag + 1'b1;
      value.desc.opcode                = opcode;
      value.desc.engine                = ENG_CIM;
      value.desc.cin                   = cin;
      value.desc.cout                  = cout;
      value.desc.width                 = width;
      value.desc.hin                   = hout;
      value.desc.hout                  = hout;
      value.desc.src_base              = src_base;
      value.desc.dst_base              = dst_base;
      value.desc.src_sel               = BUF_ACT_SRC;
      value.desc.dst_sel               = BUF_ACT_DST;
      value.desc.weight_base           = weight_base_value;
      value.desc.param_base            = param_base_value;
      value.expected_output_count      = expected_count;
      return value;
    end
  endfunction

  task automatic send_command(input op_cmd_t value);
    integer timeout;
    begin
      timeout = 0;
      while (!cmd_ready) begin
        @(posedge clk);
        timeout = timeout + 1;
        if (timeout > 1000) begin
          $fatal(1, "timeout waiting for cmd_ready");
        end
      end
      @(negedge clk);
      cmd       = value;
      cmd_valid = 1'b1;
      @(posedge clk);
      #1;
      if (!engine_busy) begin
        $fatal(1, "busy_o did not assert after command acceptance");
      end
      @(negedge clk);
      cmd_valid = 1'b0;
    end
  endtask

  task automatic check_packet(
    input eng_result_t expected,
    input integer hold_cycles,
    input string case_name
  );
    eng_result_t held;
    integer timeout;
    integer cycle;
    begin
      timeout = 0;
      while (!result_valid) begin
        @(posedge clk);
        #1;
        timeout = timeout + 1;
        if (engine_rsp_valid) begin
          $fatal(1, "%s: engine response preceded final result", case_name);
        end
        if (timeout > 10000) begin
          $fatal(1, "%s: timeout waiting for result", case_name);
        end
      end
      held = result;
      if (result !== expected) begin
        $display("%s expected=%h", case_name, expected);
        $display("%s actual  =%h", case_name, result);
        $fatal(1, "%s: result packet mismatch", case_name);
      end
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        @(posedge clk);
        #1;
        if (!result_valid || (result !== held)) begin
          $fatal(1, "%s: result changed under backpressure", case_name);
        end
      end
      result_ready = 1'b1;
      @(posedge clk);
      #1;
      result_ready = 1'b0;
    end
  endtask

  task automatic check_success_rsp(
    input logic [31:0] expected_count,
    input integer hold_cycles,
    input string case_name
  );
    engine_rsp_t held;
    integer timeout;
    integer cycle;
    begin
      timeout = 0;
      while (!engine_rsp_valid) begin
        @(posedge clk);
        #1;
        timeout = timeout + 1;
        if (timeout > 1000) begin
          $fatal(1, "%s: timeout waiting for engine response", case_name);
        end
      end
      if ((engine_rsp.status != NPU_ERR_NONE) ||
          (engine_rsp.produced_count != expected_count)) begin
        $fatal(1, "%s: bad response status/count %h/%0d", case_name,
               engine_rsp.status, engine_rsp.produced_count);
      end
      held = engine_rsp;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        @(posedge clk);
        #1;
        if (!engine_rsp_valid || (engine_rsp !== held) || !engine_busy) begin
          $fatal(1, "%s: response/busy changed under backpressure", case_name);
        end
      end
      engine_rsp_ready = 1'b1;
      @(posedge clk);
      #1;
      engine_rsp_ready = 1'b0;
      timeout = 0;
      while (engine_busy) begin
        @(posedge clk);
        #1;
        timeout = timeout + 1;
        if (timeout > 100) begin
          $fatal(1, "%s: busy did not clear after response", case_name);
        end
      end
    end
  endtask

  task automatic make_expected_packet(
    input logic [3:0] lane_mask,
    input integer d0,
    input integer d1,
    input integer d2,
    input integer d3,
    input integer row0,
    input integer row1,
    input integer row2,
    input integer row3,
    input integer param0,
    input integer param1,
    input integer param2,
    input integer param3,
    input logic is_last,
    input logic [6:0] tag,
    output eng_result_t expected
  );
    begin
      expected = '0;
      expected.job_id     = 16'h1234;
      expected.op_tag     = tag;
      expected.desc_index = tag + 1'b1;
      expected.lane_valid = lane_mask;
      expected.lane_data[0] = d0;
      expected.lane_data[1] = d1;
      expected.lane_data[2] = d2;
      expected.lane_data[3] = d3;
      expected.dst_addr[0] = row0;
      expected.dst_addr[1] = row1;
      expected.dst_addr[2] = row2;
      expected.dst_addr[3] = row3;
      expected.param_index[0] = param0;
      expected.param_index[1] = param1;
      expected.param_index[2] = param2;
      expected.param_index[3] = param3;
      expected.last_elem = is_last;
    end
  endtask

  task automatic check_error_outputs(
    input npu_error_e expected_status,
    input string case_name
  );
    engine_rsp_t held_rsp;
    npu_error_event_t held_error;
    integer timeout;
    begin
      timeout = 0;
      while (!engine_rsp_valid || !error_valid) begin
        @(posedge clk);
        #1;
        timeout = timeout + 1;
        if (timeout > 2000) begin
          $fatal(1, "%s: timeout waiting for error outputs", case_name);
        end
      end
      if ((engine_rsp.status != expected_status) ||
          (error_event.code != expected_status)) begin
        $fatal(1, "%s: unexpected error status rsp=%h event=%h", case_name,
               engine_rsp.status, error_event.code);
      end
      held_rsp   = engine_rsp;
      held_error = error_event;
      repeat (3) begin
        @(posedge clk);
        #1;
        if (!engine_rsp_valid || !error_valid ||
            (engine_rsp !== held_rsp) || (error_event !== held_error) ||
            !engine_busy) begin
          $fatal(1, "%s: error output/busy unstable under backpressure",
                 case_name);
        end
      end
      @(negedge clk);
      engine_rsp_ready = 1'b1;
      error_ready      = 1'b1;
      @(posedge clk);
      #1;
      @(negedge clk);
      engine_rsp_ready = 1'b0;
      error_ready      = 1'b0;
      timeout = 0;
      while (engine_busy) begin
        @(posedge clk);
        #1;
        timeout = timeout + 1;
        if (timeout > 100) begin
          $fatal(1, "%s: busy did not clear after error retirement",
                 case_name);
        end
      end
    end
  endtask

  initial begin : p_test
    integer k;
    integer p;
    integer group;
    integer half;
    integer oc_base;
    integer tile_base;
    integer tile_count;
    integer row;
    integer spad_before;
    integer weight_before;
    integer prog_before;
    integer compute_before;
    integer data0;
    integer data1;
    integer data2;
    integer data3;
    logic [3:0] mask;
    eng_result_t expected_packet;
    op_cmd_t command_value;

    clk                  = 1'b0;
    rst_n                = 1'b0;
    flush                = 1'b0;
    cmd_valid            = 1'b0;
    cmd                  = '0;
    pre_mult             = 16'sd1;
    pre_shift            = 6'd0;
    pre_round            = ROUND_ARSHIFT;
    result_ready         = 1'b0;
    engine_rsp_ready     = 1'b0;
    error_ready          = 1'b0;
    force_spad_error     = 1'b0;
    force_weight_error   = 1'b0;
    use_fast_a8_service  = 1'b0;
    service_stall_enable = 1'b1;
    inject_macro_error   = 1'b0;
    injected_macro_code  = 4'ha;
    clear_memories();

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // Signed FC: K=18 is a K64 tail and COUT=3 proves that an M8 result does
    // not emit an empty upper-half packet.  The architectural packet is
    // stalled deliberately.
    clear_memories();
    for (k = 0; k < 18; k = k + 1) begin
      activation_mem[0][k] = k - 9;
      weight_mem[0][k] = 8'sd1;
      weight_mem[1][k] = -8'sd1;
      weight_mem[2][k] = 8'sd2;
    end
    spad_before    = spad_request_count;
    weight_before  = weight_request_count;
    prog_before    = program_pulse_count;
    compute_before = compute_pulse_count;
    command_value = make_cmd(OP_FC, 6'd18, 6'd3, 7'd1, 6'd1,
                             13'd20, 13'd100, 13'd7, 9'd10, 17'd3, 7'd1);
    send_command(command_value);

    make_expected_packet(4'b0111, -9, 9, -18, 0,
                         100, 100, 100, 0, 10, 11, 12, 0,
                         1'b1, 7'd1, expected_packet);
    check_packet(expected_packet, 3, "signed FC M8 tail");
    check_success_rsp(32'd3, 3, "signed FC");
    if ((spad_request_count - spad_before) != 1 ||
        (weight_request_count - weight_before) != 1 ||
        (program_pulse_count - prog_before) != 32 ||
        (compute_pulse_count - compute_before) != 1) begin
      $fatal(1, "FC schedule counts spad=%0d weight=%0d prog=%0d compute=%0d",
             spad_request_count-spad_before,
             weight_request_count-weight_before,
             program_pulse_count-prog_before,
             compute_pulse_count-compute_before);
    end
    if (precision_sat_count != 0) begin
      $fatal(1, "FC unexpectedly saturated precision bridge");
    end

    // Pointwise convolution: four positions use Macro reuse=3.  K=5 and
    // COUT=5 cover both input and output tails.  Every M8 Macro result drains
    // as a full four-lane packet followed by a one-lane upper-half packet.
    clear_memories();
    for (p = 0; p < 4; p = p + 1) begin
      for (k = 0; k < 5; k = k + 1) begin
        activation_mem[p][k] = p + 1;
      end
    end
    for (p = 0; p < 5; p = p + 1) begin
      for (k = 0; k < 5; k = k + 1) begin
        weight_mem[p][k] = p + 1;
      end
    end
    spad_before    = spad_request_count;
    weight_before  = weight_request_count;
    prog_before    = program_pulse_count;
    compute_before = compute_pulse_count;
    command_value = make_cmd(OP_PWCONV, 6'd5, 6'd5, 7'd2, 6'd2,
                             13'd40, 13'd200, 13'd11, 11'd20,
                             17'd20, 7'd2);
    send_command(command_value);
    for (p = 0; p < 4; p = p + 1) begin
      row = 200 + p*2;
      make_expected_packet(4'b1111,
                           5*(p+1), 10*(p+1), 15*(p+1), 20*(p+1),
                           row, row, row, row,
                           20, 21, 22, 23,
                           1'b0, 7'd2, expected_packet);
      check_packet(expected_packet, (p == 1) ? 2 : 0,
                   "PW M8 lower half");
      row = row + 1;
      make_expected_packet(4'b0001, 25*(p+1), 0, 0, 0,
                           row, 0, 0, 0,
                           24, 0, 0, 0,
                           (p == 3), 7'd2, expected_packet);
      check_packet(expected_packet, 0, "PW M8 upper tail");
    end
    check_success_rsp(32'd20, 2, "PW");
    if ((spad_request_count - spad_before) != 4 ||
        (weight_request_count - weight_before) != 1 ||
        (program_pulse_count - prog_before) != 32 ||
        (compute_pulse_count - compute_before) != 1) begin
      $fatal(1, "PW schedule counts spad=%0d weight=%0d prog=%0d compute=%0d",
             spad_request_count-spad_before,
             weight_request_count-weight_before,
             program_pulse_count-prog_before,
             compute_pulse_count-compute_before);
    end

    // More than sixteen positions are split into two reuse tiles.  This
    // covers the normal W*H schedule, including a short final tile.
    clear_memories();
    for (p = 0; p < 18; p = p + 1) begin
      activation_mem[p][0] = p - 9;
    end
    weight_mem[0][0] = 8'sd2;
    spad_before    = spad_request_count;
    weight_before  = weight_request_count;
    prog_before    = program_pulse_count;
    compute_before = compute_pulse_count;
    command_value = make_cmd(OP_PWCONV, 6'd1, 6'd1, 7'd6, 6'd3,
                             13'd60, 13'd300, 13'd13, 9'd30,
                             17'd18, 7'd5);
    send_command(command_value);
    for (p = 0; p < 18; p = p + 1) begin
      make_expected_packet(4'b0001, 2*(p-9), 0, 0, 0,
                           300+p, 0, 0, 0, 30, 0, 0, 0,
                           (p == 17), 7'd5, expected_packet);
      check_packet(expected_packet, (p == 15) ? 2 : 0,
                   "PW position tile");
    end
    check_success_rsp(32'd18, 1, "PW position tiling");
    if ((spad_request_count - spad_before) != 18 ||
        (weight_request_count - weight_before) != 1 ||
        (program_pulse_count - prog_before) != 32 ||
        (compute_pulse_count - compute_before) != 2) begin
      $fatal(1,
             "PW tile counts spad=%0d weight=%0d prog=%0d compute=%0d",
             spad_request_count-spad_before,
             weight_request_count-weight_before,
             program_pulse_count-prog_before,
             compute_pulse_count-compute_before);
    end

    // Header FAST_A8: one K64 tile, two resident M8 output groups and twenty
    // H-fast positions (16+4). The first group fills the engine's 16-entry
    // XIN replay tile and the second group must not request the same activation
    // vectors again. Each M8 result drains as two four-lane packets.
    clear_memories();
    for (p = 0; p < 20; p = p + 1) begin
      for (k = 0; k < 25; k = k + 1) begin
        activation_mem[p][k] = 24'sd1;
      end
    end
    for (group = 0; group < 16; group = group + 1) begin
      for (k = 0; k < 25; k = k + 1) begin
        weight_mem[group][k] = group + 1;
      end
    end
    spad_before    = spad_request_count;
    weight_before  = weight_request_count;
    prog_before    = program_pulse_count;
    compute_before = compute_pulse_count;
    use_fast_a8_service = 1'b1;
    command_value = make_cmd(OP_CONV2D, 6'd1, 6'd16, 7'd1, 6'd20,
                             13'd0, 13'd500, 13'd0, 11'd80,
                             17'd320, 7'd9);
    command_value.desc.hin            = 6'd40;
    command_value.desc.kernel_h       = 3'd5;
    command_value.desc.kernel_w       = 3'd5;
    command_value.desc.pad_mode       = PAD_SAME_ZERO;
    command_value.desc.stride_h_2     = 1'b1;
    command_value.desc.stride_w_2     = 1'b0;
    command_value.desc.dilation_log2  = 2'd0;
    send_command(command_value);
    for (tile_base = 0; tile_base < 20; tile_base = tile_base + 16) begin
      tile_count = ((20 - tile_base) > 16) ? 16 : (20 - tile_base);
      for (group = 0; group < 2; group = group + 1) begin
        for (p = tile_base; p < tile_base + tile_count; p = p + 1) begin
          for (half = 0; half < 2; half = half + 1) begin
            oc_base = group*8 + half*4;
            row = 500 + p*4 + group*2 + half;
            make_expected_packet(4'b1111,
                                 25*(oc_base+1),
                                 25*(oc_base+2),
                                 25*(oc_base+3),
                                 25*(oc_base+4),
                                 row, row, row, row,
                                 80+oc_base, 81+oc_base,
                                 82+oc_base, 83+oc_base,
                                 (p == 19) && (group == 1) && (half == 1),
                                 7'd9, expected_packet);
            check_packet(expected_packet,
                         ((p == 7) && (group == 0) && (half == 0)) ? 2 : 0,
                         "Header FAST_A8 replay");
          end
        end
      end
    end
    check_success_rsp(32'd320, 1, "Header FAST_A8 replay");
    use_fast_a8_service = 1'b0;
    if ((spad_request_count - spad_before) != 20 ||
        (weight_request_count - weight_before) != 2 ||
        (program_pulse_count - prog_before) != 64 ||
        (compute_pulse_count - compute_before) != 4) begin
      $fatal(1,
             "Header replay counts spad=%0d weight=%0d prog=%0d compute=%0d",
             spad_request_count-spad_before,
             weight_request_count-weight_before,
             program_pulse_count-prog_before,
             compute_pulse_count-compute_before);
    end
    if (precision_sat_count != 0) begin
      $fatal(1, "Header FAST_A8 unexpectedly used/saturated engine bridge");
    end

    // K=3x3x29=261 requires five K64 tiles. Four M8 output groups therefore
    // occupy 20 logical rows and force two R18 pages. The first page uses
    // rows 0..14 and the second restarts at row 0. This also verifies K-tail,
    // signed accumulation and a one-channel final M8 group.
    clear_memories();
    for (k = 0; k < 261; k = k + 1) begin
      activation_mem[0][k] = 24'sd1;
    end
    for (p = 0; p < 25; p = p + 1) begin
      for (k = 0; k < 261; k = k + 1) begin
        weight_mem[p][k] = p - 12;
      end
    end
    spad_before    = spad_request_count;
    weight_before  = weight_request_count;
    prog_before    = program_pulse_count;
    compute_before = compute_pulse_count;
    command_value = make_cmd(OP_CONV2D, 6'd29, 6'd25, 7'd1, 6'd1,
                             13'd0, 13'd400, 13'd17, 9'd50,
                             17'd25, 7'd8);
    command_value.desc.kernel_h = 3'd3;
    command_value.desc.kernel_w = 3'd3;
    command_value.desc.pad_mode = PAD_SAME_ZERO;
    send_command(command_value);
    for (group = 0; group < 4; group = group + 1) begin
      for (half = 0; half < 2; half = half + 1) begin
        oc_base = group*8 + half*4;
        if (oc_base < 25) begin
          mask = '0;
          data0 = 0;
          data1 = 0;
          data2 = 0;
          data3 = 0;
          if (oc_base + 0 < 25) begin
            mask[0] = 1'b1;
            data0 = 261*((oc_base + 0)-12);
          end
          if (oc_base + 1 < 25) begin
            mask[1] = 1'b1;
            data1 = 261*((oc_base + 1)-12);
          end
          if (oc_base + 2 < 25) begin
            mask[2] = 1'b1;
            data2 = 261*((oc_base + 2)-12);
          end
          if (oc_base + 3 < 25) begin
            mask[3] = 1'b1;
            data3 = 261*((oc_base + 3)-12);
          end
          row = 400 + (oc_base >> 2);
          make_expected_packet(mask, data0, data1, data2, data3,
                               (mask[0] ? row : 0),
                               (mask[1] ? row : 0),
                               (mask[2] ? row : 0),
                               (mask[3] ? row : 0),
                               (mask[0] ? (50 + oc_base + 0) : 0),
                               (mask[1] ? (50 + oc_base + 1) : 0),
                               (mask[2] ? (50 + oc_base + 2) : 0),
                               (mask[3] ? (50 + oc_base + 3) : 0),
                               (oc_base + 4 >= 25), 7'd8,
                               expected_packet);
          check_packet(expected_packet,
                       ((group == 2) && (half == 1)) ? 1 : 0,
                       "CONV R18 page");
        end
      end
    end
    check_success_rsp(32'd25, 1, "CONV R18 paging");
    if ((spad_request_count - spad_before) != 20 ||
        (weight_request_count - weight_before) != 20 ||
        (program_pulse_count - prog_before) != 640 ||
        (compute_pulse_count - compute_before) != 20) begin
      $fatal(1,
             "CONV page counts spad=%0d weight=%0d prog=%0d compute=%0d",
             spad_request_count-spad_before,
             weight_request_count-weight_before,
             program_pulse_count-prog_before,
             compute_pulse_count-compute_before);
    end
    for (k = 0; k < 20; k = k + 1) begin
      if (compute_row_trace[compute_before+k] !=
          ((k < 15) ? k : (k-15))) begin
        $fatal(1, "CONV page row[%0d]=%0d", k,
               compute_row_trace[compute_before+k]);
      end
    end

    // Flush after a complete resident-page load, but before compute launch.
    // The restarted command must perform all thirty-two ICP writes again.
    clear_memories();
    activation_mem[0][0] = 24'sd7;
    weight_mem[0][0] = -8'sd2;
    command_value = make_cmd(OP_FC, 6'd1, 6'd1, 7'd1, 6'd1,
                             13'd0, 13'd350, 13'd0, 9'd40,
                             17'd1, 7'd6);
    send_command(command_value);
    wait (compute_cmd_valid);
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    #1;
    if (result_valid || engine_rsp_valid || error_valid) begin
      $fatal(1, "flush leaked an architectural output");
    end
    @(negedge clk);
    flush = 1'b0;
    @(posedge clk);
    #1;
    if (engine_busy || !cmd_ready) begin
      $fatal(1, "engine did not return idle after flush");
    end
    prog_before = program_pulse_count;
    send_command(command_value);
    make_expected_packet(4'b0001, -14, 0, 0, 0,
                         350, 0, 0, 0, 40, 0, 0, 0,
                         1'b1, 7'd6, expected_packet);
    check_packet(expected_packet, 0, "post-flush reload");
    check_success_rsp(32'd1, 0, "post-flush reload");
    if ((program_pulse_count - prog_before) != 32) begin
      $fatal(1, "post-flush command did not reload all ICPs");
    end

    // Runtime Macro error: both ready signals are withheld to prove that the
    // response and event remain stable and busy remains asserted.
    clear_memories();
    activation_mem[0][0] = 24'sd3;
    weight_mem[0][0] = 8'sd4;
    fork
      begin
        wait (macro_global_en);
        @(negedge clk);
        inject_macro_error = 1'b1;
        @(negedge clk);
        inject_macro_error = 1'b0;
      end
    join_none
    command_value = make_cmd(OP_FC, 6'd1, 6'd1, 7'd1, 6'd1,
                             13'd0, 13'd0, 13'd0, 9'd0,
                             17'd1, 7'd3);
    send_command(command_value);
    check_error_outputs(NPU_ERR_MACRO, "injected Macro error");

    // The same fault during compute can retire with fewer than the requested
    // acc_valid beats.  The engine must consume the errored adapter response
    // directly rather than deadlocking while waiting for missing results.
    clear_memories();
    for (p = 0; p < 4; p = p + 1) begin
      activation_mem[p][0] = p + 1;
    end
    weight_mem[0][0] = 8'sd3;
    fork
      begin
        wait (macro_cim_en);
        @(negedge clk);
        inject_macro_error = 1'b1;
        @(negedge clk);
        inject_macro_error = 1'b0;
      end
    join_none
    command_value = make_cmd(OP_PWCONV, 6'd1, 6'd1, 7'd2, 6'd2,
                             13'd0, 13'd0, 13'd0, 9'd0,
                             17'd4, 7'd7);
    send_command(command_value);
    check_error_outputs(NPU_ERR_MACRO, "compute-time Macro error");

    // Preserve the logical line service's architectural error code through
    // the engine response/event path.
    clear_memories();
    activation_mem[0][0] = 24'sd3;
    weight_mem[0][0] = 8'sd4;
    force_spad_error = 1'b1;
    command_value = make_cmd(OP_FC, 6'd1, 6'd1, 7'd1, 6'd1,
                             13'd0, 13'd0, 13'd0, 9'd0,
                             17'd1, 7'd2);
    send_command(command_value);
    check_error_outputs(NPU_ERR_SPAD_BOUNDS, "line-service SPAD error");
    force_spad_error = 1'b0;

    // A weight-line failure is reported before any Macro programming or
    // activation traffic and retains the CIM engine's error semantics.
    clear_memories();
    weight_mem[0][0] = 8'sd1;
    spad_before    = spad_request_count;
    prog_before    = program_pulse_count;
    compute_before = compute_pulse_count;
    force_weight_error = 1'b1;
    command_value = make_cmd(OP_FC, 6'd1, 6'd1, 7'd1, 6'd1,
                             13'd0, 13'd0, 13'd0, 9'd0,
                             17'd1, 7'd10);
    send_command(command_value);
    check_error_outputs(NPU_ERR_CIM, "line-service weight error");
    force_weight_error = 1'b0;
    if ((spad_request_count != spad_before) ||
        (program_pulse_count != prog_before) ||
        (compute_pulse_count != compute_before)) begin
      $fatal(1, "weight-line error generated downstream traffic");
    end

    // A spatial CONV2D whose reduction needs more than the resident R18 page
    // is a capability error. Supported CONV2D is covered by the production
    // Header-CIM E2E; this negative case proves oversized K cannot launch
    // lower-interface traffic or deadlock the engine.
    spad_before    = spad_request_count;
    weight_before  = weight_request_count;
    prog_before    = program_pulse_count;
    compute_before = compute_pulse_count;
    command_value = make_cmd(OP_CONV2D, 6'd3, 6'd4, 7'd2, 6'd2,
                             13'd0, 13'd0, 13'd0, 9'd0,
                             17'd16, 7'd4);
    command_value.desc.kernel_h = 3'd5;
    command_value.desc.kernel_w = 3'd5;
    command_value.desc.cin      = 6'd47;
    send_command(command_value);
    check_error_outputs(NPU_ERR_CIM, "CONV2D K exceeds R18 capability");
    if ((spad_request_count != spad_before) ||
        (weight_request_count != weight_before) ||
        (program_pulse_count != prog_before) ||
        (compute_pulse_count != compute_before)) begin
      $fatal(1, "oversized CONV2D generated lower-interface traffic");
    end

    $display("cim_linear_engine_tb: PASS");
    $finish;
  end

endmodule
