`timescale 1ns/1ps

module cim_interface_tb;
  import kws_npu_pkg::*;

  localparam int unsigned PROG_ADDR_W = CIM_GLOBAL_ADDR_W;

  logic clk;
  logic rst_n;

  logic bridge_clear_count;
  logic bridge_req_valid;
  logic bridge_req_ready;
  logic [CIM_N-1:0][23:0] bridge_act;
  logic signed [15:0] bridge_mult;
  logic [5:0] bridge_shift;
  npu_round_e bridge_round;
  logic bridge_rsp_valid;
  logic bridge_rsp_ready;
  logic [CIM_N*8-1:0] bridge_xin;
  logic [CIM_N-1:0] bridge_sat_lane;
  logic bridge_param_error;
  logic [31:0] bridge_sat_count;

  logic flush;
  logic prog_req_valid;
  logic prog_req_ready;
  logic [PROG_ADDR_W-1:0] prog_addr;
  logic [CIM_M*16-1:0] prog_data;
  logic [CIM_M*2-1:0] prog_bwen;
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
  logic [CIM_N*8-1:0] adapter_xin;
  logic result_valid;
  logic result_ready;
  logic [CIM_M-1:0][39:0] result_data;
  logic [4:0] result_index;
  logic result_last;
  logic compute_rsp_valid;
  logic compute_rsp_ready;
  npu_error_e compute_rsp_status;
  logic [3:0] compute_rsp_macro_code;
  logic [4:0] compute_rsp_count;
  logic adapter_busy;

  logic macro_cim_en;
  logic [4:0] macro_cim_row;
  logic [CIM_N*8-1:0] macro_xin;
  logic macro_wsignd;
  logic [7:0] macro_reuse;
  logic model_compute_ready;
  logic adapter_compute_ready;
  logic [CIM_M*CIM_ACC_W-1:0] model_acc_out;
  logic model_acc_valid;
  logic adapter_acc_valid;
  logic model_compute_done;
  logic macro_global_en;
  logic macro_global_mode;
  logic [PROG_ADDR_W-1:0] macro_global_addr;
  logic [CIM_M*16-1:0] macro_global_data;
  logic [CIM_M*2-1:0] macro_global_bwen;
  logic model_global_ready;
  logic adapter_global_ready;
  logic model_global_done;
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

  logic [CIM_M*4-1:0] model_gread_data;
  logic model_gread_valid;
  logic model_all_aligned;
  logic model_dbg_aligned;
  logic model_dbg_grant;
  logic model_dbg_seen;
  logic [7:0] model_dbg_conflicts;

  logic compute_ready_gate;
  logic global_ready_gate;
  logic inject_macro_error;
  logic [3:0] injected_macro_code;
  logic drop_first_result;
  integer drop_target_count;
  integer global_pulse_count;
  integer compute_pulse_count;
  integer model_acc_pulse_count;

  cim_precision_bridge dut_bridge (
    .clk_i               (clk),
    .rst_ni              (rst_n),
    .clear_sat_count_i   (bridge_clear_count),
    .req_valid_i         (bridge_req_valid),
    .req_ready_o         (bridge_req_ready),
    .act_i               (bridge_act),
    .pre_mult_i          (bridge_mult),
    .pre_shift_i         (bridge_shift),
    .pre_round_i         (bridge_round),
    .rsp_valid_o         (bridge_rsp_valid),
    .rsp_ready_i         (bridge_rsp_ready),
    .xin_o               (bridge_xin),
    .saturated_lane_o    (bridge_sat_lane),
    .param_error_o       (bridge_param_error),
    .saturation_count_o  (bridge_sat_count)
  );

  cim_macro_adapter #(
    .N     (CIM_N),
    .M     (CIM_M),
    .R     (CIM_R),
    .ACC_W (CIM_ACC_W)
  ) dut_adapter (
    .clk_i                       (clk),
    .rst_ni                      (rst_n),
    .flush_i                     (flush),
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
    .result_valid_o              (result_valid),
    .result_ready_i              (result_ready),
    .result_data_o               (result_data),
    .result_index_o              (result_index),
    .result_last_o               (result_last),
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
    .macro_compute_ready_i       (adapter_compute_ready),
    .macro_acc_out_i             (model_acc_out),
    .macro_acc_valid_i           (adapter_acc_valid),
    .macro_dbg_compute_done_i    (model_compute_done),
    .macro_global_rw_en_o        (macro_global_en),
    .macro_global_rw_mode_o      (macro_global_mode),
    .macro_global_row_addr_o     (macro_global_addr),
    .macro_global_wdata_o        (macro_global_data),
    .macro_global_bwen_o         (macro_global_bwen),
    .macro_global_ready_i        (adapter_global_ready),
    .macro_global_done_i         (model_global_done),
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

  cim_macro_model #(
    .N     (CIM_N),
    .M     (CIM_M),
    .R     (CIM_R),
    .ACC_W (CIM_ACC_W)
  ) dut_model (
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
    .acc_out                (model_acc_out),
    .acc_valid              (model_acc_valid),
    .gread_data             (model_gread_data),
    .gread_valid            (model_gread_valid),
    .compute_ready          (model_compute_ready),
    .global_ready           (model_global_ready),
    .dbg_compute_done       (model_compute_done),
    .global_done            (model_global_done),
    .ALL_ALIGNED            (model_all_aligned),
    .ERR_CODE               (model_err_code),
    .ERR_VALID              (model_err_valid),
    .dbg_icp_epoch_aligned  (model_dbg_aligned),
    .dbg_icp_access_grant   (model_dbg_grant),
    .dbg_icp_pg_sel_seen    (model_dbg_seen),
    .dbg_icp_conflict_count (model_dbg_conflicts)
  );

  assign adapter_compute_ready = model_compute_ready && compute_ready_gate;
  assign adapter_global_ready  = model_global_ready && global_ready_gate;
  assign adapter_err_valid     = model_err_valid || inject_macro_error;
  assign adapter_err_code      = inject_macro_error ?
                                 injected_macro_code : model_err_code;
  assign adapter_acc_valid = model_acc_valid &&
      !(drop_first_result && (model_acc_pulse_count == drop_target_count));

  always #5 clk = ~clk;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      global_pulse_count    <= 0;
      compute_pulse_count   <= 0;
      model_acc_pulse_count <= 0;
    end else begin
      if (macro_global_en) begin
        global_pulse_count <= global_pulse_count + 1;
      end
      if (macro_cim_en) begin
        compute_pulse_count <= compute_pulse_count + 1;
      end
      if (model_acc_valid) begin
        model_acc_pulse_count <= model_acc_pulse_count + 1;
      end
    end
  end

  task automatic bridge_case(
    input logic [CIM_N-1:0][23:0] activation,
    input logic signed [15:0] multiplier,
    input logic [5:0] shift,
    input npu_round_e round_mode,
    input logic [CIM_N*8-1:0] expected_xin,
    input logic [CIM_N-1:0] expected_sat,
    input logic expected_param_error,
    input logic [31:0] expected_total_count,
    input integer hold_cycles,
    input string case_name
  );
    logic [CIM_N*8-1:0] held_xin;
    logic [CIM_N-1:0] held_sat;
    integer cycle;
    begin
      @(negedge clk);
      bridge_act       = activation;
      bridge_mult      = multiplier;
      bridge_shift     = shift;
      bridge_round     = round_mode;
      bridge_req_valid = 1'b1;
      bridge_rsp_ready = 1'b0;
      if (!bridge_req_ready) begin
        $fatal(1, "%s: precision bridge not ready", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      bridge_req_valid = 1'b0;
      if (!bridge_rsp_valid || (bridge_xin !== expected_xin) ||
          (bridge_sat_lane !== expected_sat) ||
          (bridge_param_error !== expected_param_error) ||
          (bridge_sat_count !== expected_total_count)) begin
        $fatal(1,
               "%s: bridge mismatch xin=%h/%h sat=%h/%h err=%0b/%0b count=%0d/%0d",
               case_name, bridge_xin, expected_xin, bridge_sat_lane,
               expected_sat, bridge_param_error, expected_param_error,
               bridge_sat_count, expected_total_count);
      end
      held_xin = bridge_xin;
      held_sat = bridge_sat_lane;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        if (bridge_req_ready || !bridge_rsp_valid ||
            (bridge_xin !== held_xin) || (bridge_sat_lane !== held_sat)) begin
          $fatal(1, "%s: bridge response changed under backpressure",
                 case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      bridge_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      bridge_rsp_ready = 1'b0;
      if (bridge_rsp_valid) begin
        $fatal(1, "%s: bridge response did not retire", case_name);
      end
    end
  endtask

  task automatic program_beat(
    input logic [PROG_ADDR_W-1:0] address,
    input logic [CIM_M*16-1:0] data,
    input npu_error_e expected_status,
    input logic [3:0] expected_code,
    input integer rsp_stall_cycles,
    input logic inject_error,
    input string case_name
  );
    integer cycle;
    integer pulses_before;
    begin
      while (!prog_req_ready) @(negedge clk);
      @(negedge clk);
      pulses_before = global_pulse_count;
      prog_addr      = address;
      prog_data      = data;
      prog_bwen      = '0;
      prog_req_valid = 1'b1;
      @(posedge clk);
      @(negedge clk);
      prog_req_valid = 1'b0;

      if (inject_error) begin
        inject_macro_error = 1'b1;
        injected_macro_code = expected_code;
        @(posedge clk);
        @(negedge clk);
        inject_macro_error = 1'b0;
      end

      prog_rsp_ready = 1'b0;
      while (!prog_rsp_valid) @(negedge clk);
      if ((prog_rsp_status != expected_status) ||
          (prog_rsp_macro_code != expected_code)) begin
        $fatal(1, "%s: program response status=%h/%h code=%h/%h",
               case_name, prog_rsp_status, expected_status,
               prog_rsp_macro_code, expected_code);
      end
      if ((int'(address) < (CIM_ICP_N*CIM_R)) &&
          (global_pulse_count != pulses_before + 1)) begin
        $fatal(1, "%s: expected exactly one global request pulse", case_name);
      end
      for (cycle = 0; cycle < rsp_stall_cycles; cycle = cycle + 1) begin
        if (!prog_rsp_valid || prog_req_ready || macro_global_en) begin
          $fatal(1, "%s: single-outstanding programming violated", case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      prog_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      prog_rsp_ready = 1'b0;
    end
  endtask

  task automatic issue_compute(
    input logic [4:0] row,
    input logic [7:0] reuse_count,
    input logic [4:0] expected_results,
    input string case_name
  );
    begin
      while (!compute_cmd_ready) @(negedge clk);
      @(negedge clk);
      compute_row       = row;
      compute_reuse     = reuse_count;
      compute_expected  = expected_results;
      compute_cmd_valid = 1'b1;
      if (!compute_cmd_ready) begin
        $fatal(1, "%s: compute command not ready", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      compute_cmd_valid = 1'b0;
    end
  endtask

  task automatic send_xin(
    input logic [CIM_N*8-1:0] value,
    input integer stall_cycles,
    input string case_name
  );
    integer cycle;
    begin
      for (cycle = 0; cycle < stall_cycles; cycle = cycle + 1) begin
        @(posedge clk);
        @(negedge clk);
      end
      while (!xin_ready) @(negedge clk);
      adapter_xin = value;
      xin_valid   = 1'b1;
      @(posedge clk);
      @(negedge clk);
      xin_valid = 1'b0;
      if (adapter_xin !== value) begin
        $fatal(1, "%s: xin source payload changed", case_name);
      end
    end
  endtask

  task automatic expect_result(
    input logic [4:0] index,
    input logic signed [CIM_M-1:0][39:0] expected_data,
    input logic expected_last,
    input integer hold_cycles,
    input string case_name
  );
    logic [CIM_M-1:0][39:0] held_data;
    integer cycle;
    begin
      result_ready = 1'b0;
      while (!result_valid) @(negedge clk);
      if ((result_index != index) || (result_data !== expected_data) ||
          (result_last !== expected_last)) begin
        $fatal(1,
               "%s: result idx=%0d/%0d data=%h expected=%h last=%0b/%0b",
               case_name, result_index, index, result_data,
               expected_data, result_last, expected_last);
      end
      held_data = result_data;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        if (!result_valid || (result_data !== held_data) ||
            (result_index != index) || (result_last != expected_last)) begin
          $fatal(1, "%s: result changed while backpressured", case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      result_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      result_ready = 1'b0;
    end
  endtask

  task automatic drain_result_without_check;
    begin
      result_ready = 1'b0;
      while (!result_valid) @(negedge clk);
      result_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      result_ready = 1'b0;
    end
  endtask

  task automatic expect_compute_response(
    input npu_error_e expected_status,
    input logic [3:0] expected_code,
    input logic [4:0] expected_count,
    input integer hold_cycles,
    input string case_name
  );
    integer cycle;
    begin
      compute_rsp_ready = 1'b0;
      while (!compute_rsp_valid) @(negedge clk);
      if ((compute_rsp_status != expected_status) ||
          (compute_rsp_macro_code != expected_code) ||
          (compute_rsp_count != expected_count)) begin
        $fatal(1,
               "%s: compute rsp status=%h/%h code=%h/%h count=%0d/%0d",
               case_name, compute_rsp_status, expected_status,
               compute_rsp_macro_code, expected_code,
               compute_rsp_count, expected_count);
      end
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        if (!compute_rsp_valid || compute_cmd_ready) begin
          $fatal(1, "%s: compute response not stable", case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      compute_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      compute_rsp_ready = 1'b0;
    end
  endtask

  function automatic logic [CIM_N*8-1:0] repeated_byte(
    input logic [7:0] value
  );
    logic [CIM_N*8-1:0] packed_value;
    integer lane;
    begin
      packed_value = '0;
      for (lane = 0; lane < CIM_N; lane = lane + 1) begin
        packed_value[lane*8 +: 8] = value;
      end
      return packed_value;
    end
  endfunction

  function automatic logic [CIM_M*16-1:0] row_program_data(
    input logic row_one
  );
    logic [CIM_M*16-1:0] packed_value;
    logic signed [7:0] weight;
    integer oc;
    begin
      packed_value = '0;
      for (oc = 0; oc < CIM_M; oc = oc + 1) begin
        if (row_one) begin
          weight = oc + 2;
        end else begin
          unique case (oc)
            0: weight = 8'sd1;
            1: weight = -8'sd1;
            2: weight = 8'sd2;
            3: weight = -8'sd2;
            4: weight = 8'sd3;
            5: weight = -8'sd3;
            6: weight = 8'sd127;
            default: weight = -8'sd128;
          endcase
        end
        packed_value[(2*oc)*8 +: 8] = weight;
        packed_value[(2*oc+1)*8 +: 8] = weight;
      end
      return packed_value;
    end
  endfunction

  initial begin : p_test
    logic [CIM_N-1:0][23:0] act64;
    logic [CIM_N*8-1:0] expected_xin;
    logic [CIM_N*8-1:0] xin_position0;
    logic [CIM_N*8-1:0] xin_position1;
    logic [CIM_N*8-1:0] xin_position2;
    logic [CIM_N*8-1:0] xin_tail;
    logic signed [CIM_M-1:0][39:0] expected_result;
    logic [CIM_M*16-1:0] row0_program;
    logic [CIM_M*16-1:0] row1_program;
    integer lane;
    integer icp;
    integer oc;
    integer compute_pulses_before;

    clk                  = 1'b0;
    rst_n                = 1'b0;
    bridge_clear_count   = 1'b0;
    bridge_req_valid     = 1'b0;
    bridge_act           = '0;
    bridge_mult          = '0;
    bridge_shift         = '0;
    bridge_round         = ROUND_ARSHIFT;
    bridge_rsp_ready     = 1'b0;
    flush                = 1'b0;
    prog_req_valid       = 1'b0;
    prog_addr            = '0;
    prog_data            = '0;
    prog_bwen            = '0;
    prog_rsp_ready       = 1'b0;
    compute_cmd_valid    = 1'b0;
    compute_row          = '0;
    compute_reuse        = '0;
    compute_expected     = '0;
    xin_valid            = 1'b0;
    adapter_xin          = '0;
    result_ready         = 1'b0;
    compute_rsp_ready    = 1'b0;
    compute_ready_gate   = 1'b1;
    global_ready_gate    = 1'b1;
    inject_macro_error   = 1'b0;
    injected_macro_code = '0;
    drop_first_result    = 1'b0;
    drop_target_count    = 0;

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;
    #1;

    // Precision bridge saturation, response stall, ties-away and error range.
    act64 = '0;
    expected_xin = '0;
    act64[0] = 24'sd200;
    act64[1] = -24'sd200;
    act64[2] = 24'sd127;
    act64[3] = -24'sd128;
    expected_xin[0*8 +: 8] = 8'h7f;
    expected_xin[1*8 +: 8] = 8'h80;
    expected_xin[2*8 +: 8] = 8'h7f;
    expected_xin[3*8 +: 8] = 8'h80;
    bridge_case(act64, 16'sd1, 6'd0, ROUND_ARSHIFT, expected_xin,
                64'h0000_0000_0000_0003, 1'b0, 32'd2, 3,
                "precision signed A8 saturation");

    act64 = '0;
    expected_xin = '0;
    act64[0] = 24'sd3;
    act64[1] = -24'sd3;
    act64[2] = 24'sd1;
    act64[3] = -24'sd1;
    expected_xin[0*8 +: 8] = 8'sd2;
    expected_xin[1*8 +: 8] = -8'sd2;
    expected_xin[2*8 +: 8] = 8'sd1;
    expected_xin[3*8 +: 8] = -8'sd1;
    bridge_case(act64, 16'sd1, 6'd1, ROUND_TIES_AWAY, expected_xin,
                '0, 1'b0, 32'd2, 0,
                "precision positive/negative ties-away");

    act64 = '0;
    expected_xin = '0;
    bridge_case(act64, 16'sd1, 6'd40, ROUND_ARSHIFT, expected_xin,
                '0, 1'b1, 32'd2, 0,
                "precision invalid shift");

    @(negedge clk);
    bridge_clear_count = 1'b1;
    @(posedge clk);
    @(negedge clk);
    bridge_clear_count = 1'b0;
    if (bridge_sat_count != 0) begin
      $fatal(1, "precision saturation counter did not clear");
    end

    row0_program = row_program_data(1'b0);
    row1_program = row_program_data(1'b1);

    // Program row 0 for all eight output channels. global_ready is
    // deliberately hidden for the first beat; completion must still use
    // global_done.
    global_ready_gate = 1'b0;
    program_beat('0, row0_program, NPU_ERR_NONE, 4'h0, 3, 1'b0,
                 "program row0 icp0 ignoring global_ready");
    global_ready_gate = 1'b1;
    for (icp = 1; icp < CIM_ICP_N; icp = icp + 1) begin
      program_beat(icp*CIM_R, row0_program,
                   NPU_ERR_NONE, 4'h0, 0, 1'b0,
                   "program remaining row0 ICP");
    end

    // Program row 1 differently to prove row/address dependence across all M.
    for (icp = 0; icp < CIM_ICP_N; icp = icp + 1) begin
      program_beat(icp*CIM_R + 1, row1_program,
                   NPU_ERR_NONE, 4'h0, 0, 1'b0,
                   "program row1 distinct weights");
    end

    // The widened address reaches 0..575. Entry 576 must be rejected by the
    // adapter without issuing a physical global request.
    program_beat(PROG_ADDR_W'(CIM_GLOBAL_ENTRIES), row0_program,
                 NPU_ERR_CIM, 4'h0, 0, 1'b0,
                 "reject first out-of-range N64 programming entry");

    // Injected real-boundary Macro error propagates through programming rsp.
    program_beat('0, row0_program, NPU_ERR_MACRO, 4'h3, 0, 1'b1,
                 "programming Macro error propagation");

    // Signed row0 DOT over three reuse opportunities.
    xin_position0 = '0;
    for (lane = 0; lane < CIM_N; lane = lane + 1) begin
      xin_position0[lane*8 +: 8] = lane + 1;
    end
    xin_position1 = repeated_byte(8'hfe); // sixty-four -2 values.
    xin_position2 = '0;
    for (lane = 0; lane < CIM_N; lane = lane + 1) begin
      xin_position2[lane*8 +: 8] = lane[0] ? 8'h80 : 8'h7f;
    end

    compute_ready_gate  = 1'b0;
    compute_pulses_before = compute_pulse_count;
    issue_compute(5'd0, 8'd2, 5'd3, "row0 signed compute");
    send_xin(xin_position0, 0, "position0");
    send_xin(xin_position1, 2, "position1 stalled source");
    send_xin(xin_position2, 1, "position2 stalled source");
    repeat (4) begin
      @(posedge clk);
      @(negedge clk);
      if (macro_cim_en) begin
        $fatal(1, "adapter launched compute while compute_ready was gated low");
      end
    end
    compute_ready_gate = 1'b1;

    expected_result = '0;
    expected_result[0] = 40'sd2080;
    expected_result[1] = -40'sd2080;
    expected_result[2] = 40'sd4160;
    expected_result[3] = -40'sd4160;
    expected_result[4] = 40'sd6240;
    expected_result[5] = -40'sd6240;
    expected_result[6] = 40'sd264160;
    expected_result[7] = -40'sd266240;
    expect_result(5'd0, expected_result, 1'b0, 4,
                  "signed DOT position0/backpressure");
    expected_result[0] = -40'sd128;
    expected_result[1] = 40'sd128;
    expected_result[2] = -40'sd256;
    expected_result[3] = 40'sd256;
    expected_result[4] = -40'sd384;
    expected_result[5] = 40'sd384;
    expected_result[6] = -40'sd16256;
    expected_result[7] = 40'sd16384;
    expect_result(5'd1, expected_result, 1'b0, 0,
                  "signed DOT position1");
    expected_result[0] = -40'sd32;
    expected_result[1] = 40'sd32;
    expected_result[2] = -40'sd64;
    expected_result[3] = 40'sd64;
    expected_result[4] = -40'sd96;
    expected_result[5] = 40'sd96;
    expected_result[6] = -40'sd4064;
    expected_result[7] = 40'sd4096;
    expect_result(5'd2, expected_result, 1'b1, 0,
                  "signed DOT position2");
    expect_compute_response(NPU_ERR_NONE, 4'h0, 5'd3, 3,
                            "signed DOT result count");
    if (compute_pulse_count != compute_pulses_before + 1) begin
      $fatal(1, "fresh row cim_en was not exactly one pulse");
    end

    // Row 1 has OCm=m+2, proving the model is not address-independent and
    // that every M=8 result lane is programmed and observed.
    issue_compute(5'd1, 8'd0, 5'd1, "row1 address-dependent compute");
    send_xin(repeated_byte(8'h01), 0, "row1 input");
    for (oc = 0; oc < CIM_M; oc = oc + 1) begin
      expected_result[oc] = $signed(CIM_N * (oc + 2));
    end
    expect_result(5'd0, expected_result, 1'b1, 0,
                  "row1 address-dependent DOT");
    expect_compute_response(NPU_ERR_NONE, 4'h0, 5'd1, 0,
                            "row1 completion");

    // The all -128 activation/weight combination reaches +1,048,576 on OC7.
    // This is the boundary that overflows a signed 21-bit reduction but must
    // be represented exactly by the N64 model's explicitly sized adder tree.
    issue_compute(5'd0, 8'd0, 5'd1, "N64 signed positive extreme");
    send_xin(repeated_byte(8'h80), 0, "all minus128 input");
    expected_result[0] = -40'sd8192;
    expected_result[1] = 40'sd8192;
    expected_result[2] = -40'sd16384;
    expected_result[3] = 40'sd16384;
    expected_result[4] = -40'sd24576;
    expected_result[5] = 40'sd24576;
    expected_result[6] = -40'sd1040384;
    expected_result[7] = 40'sd1048576;
    expect_result(5'd0, expected_result, 1'b1, 0,
                  "N64 signed positive extreme result");
    expect_compute_response(NPU_ERR_NONE, 4'h0, 5'd1, 0,
                            "N64 signed positive extreme completion");

    // There is no physical valid mask at the published Macro boundary.  K
    // tail semantics are zero-fill: only the first 37 of 64 xin bytes carry
    // data and the remaining bytes must make no contribution.
    xin_tail = '0;
    for (lane = 0; lane < 37; lane = lane + 1) begin
      xin_tail[lane*8 +: 8] = 8'sd1;
    end
    issue_compute(5'd0, 8'd0, 5'd1, "N64 zero-filled K tail");
    send_xin(xin_tail, 0, "37-of-64 tail input");
    expected_result[0] = 40'sd37;
    expected_result[1] = -40'sd37;
    expected_result[2] = 40'sd74;
    expected_result[3] = -40'sd74;
    expected_result[4] = 40'sd111;
    expected_result[5] = -40'sd111;
    expected_result[6] = 40'sd4699;
    expected_result[7] = -40'sd4736;
    expect_result(5'd0, expected_result, 1'b1, 0,
                  "N64 zero-filled K tail result");
    expect_compute_response(NPU_ERR_NONE, 4'h0, 5'd1, 0,
                            "N64 zero-filled K tail completion");

    // Drop one qualified acc_valid at the adapter boundary.  dbg_compute_done
    // plus the drain guard must turn the short count into a CIM error.
    drop_target_count = model_acc_pulse_count;
    drop_first_result = 1'b1;
    issue_compute(5'd0, 8'd2, 5'd3, "missing-result compute");
    send_xin(xin_position0, 0, "missing-result position0");
    send_xin(xin_position1, 0, "missing-result position1");
    send_xin(xin_position2, 0, "missing-result position2");
    drain_result_without_check();
    drain_result_without_check();
    drop_first_result = 1'b0;
    expect_compute_response(NPU_ERR_CIM, 4'hc, 5'd2, 2,
                            "missing acc_valid count error");

    // Command-side expected count must equal reuse+1 and is rejected without
    // issuing any fresh Macro request.
    compute_pulses_before = compute_pulse_count;
    issue_compute(5'd0, 8'd2, 5'd2, "invalid expected-count command");
    expect_compute_response(NPU_ERR_CIM, 4'he, 5'd0, 1,
                            "invalid expected-count response");
    if (compute_pulse_count != compute_pulses_before) begin
      $fatal(1, "invalid compute command reached Macro");
    end

    if (adapter_busy || !prog_req_ready || !compute_cmd_ready) begin
      $fatal(1, "CIM adapter did not return idle");
    end

    $display("PASS: CIM FAST_A8 bridge, real-port adapter and N64/M8/R18 model");
    $finish;
  end

endmodule
