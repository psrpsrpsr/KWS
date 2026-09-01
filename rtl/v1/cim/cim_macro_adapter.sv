`timescale 1ns/1ps

module cim_macro_adapter #(
  parameter int unsigned N     = kws_npu_pkg::CIM_N,
  parameter int unsigned M     = kws_npu_pkg::CIM_M,
  parameter int unsigned R     = kws_npu_pkg::CIM_R,
  parameter int unsigned ACC_W = kws_npu_pkg::CIM_ACC_W
) (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  // One global-write beat.  The adapter emits one macro request pulse and
  // will not accept another beat until global_done and this response retire.
  input  logic                              prog_req_valid_i,
  output logic                              prog_req_ready_o,
  input  logic [$clog2((N/2)*R)-1:0]        prog_addr_i,
  input  logic [M*16-1:0]                   prog_data_i,
  input  logic [M*2-1:0]                    prog_bwen_i,
  output logic                              prog_rsp_valid_o,
  input  logic                              prog_rsp_ready_i,
  output kws_npu_pkg::npu_error_e           prog_rsp_status_o,
  output logic [3:0]                        prog_rsp_macro_code_o,

  // A compute command is followed by exactly expected_results_i xin packets.
  // All xin packets are buffered before the fresh row is launched so the
  // unstallable Macro reuse window never depends on upstream backpressure.
  input  logic                              compute_cmd_valid_i,
  output logic                              compute_cmd_ready_o,
  input  logic [$clog2(R)-1:0]              compute_row_i,
  input  logic [7:0]                        compute_reuse_count_i,
  input  logic [4:0]                        compute_expected_results_i,
  input  logic                              xin_valid_i,
  output logic                              xin_ready_o,
  input  logic [N*8-1:0]                    xin_i,

  output logic                              result_valid_o,
  input  logic                              result_ready_i,
  output logic [M-1:0][39:0]                result_data_o,
  output logic [4:0]                        result_index_o,
  output logic                              result_last_o,

  output logic                              compute_rsp_valid_o,
  input  logic                              compute_rsp_ready_i,
  output kws_npu_pkg::npu_error_e           compute_rsp_status_o,
  output logic [3:0]                        compute_rsp_macro_code_o,
  output logic [4:0]                        compute_rsp_result_count_o,
  output logic                              busy_o,

  // Published cim_macro_top boundary.
  output logic                              macro_cim_en_o,
  output logic [$clog2(R)-1:0]              macro_cim_row_addr_o,
  output logic [N*8-1:0]                    macro_xin_o,
  output logic                              macro_wsignd_cfg_o,
  output logic [7:0]                        macro_reuse_count_cfg_o,
  input  logic                              macro_compute_ready_i,
  input  logic [M*ACC_W-1:0]                macro_acc_out_i,
  input  logic                              macro_acc_valid_i,
  input  logic                              macro_dbg_compute_done_i,

  output logic                              macro_global_rw_en_o,
  output logic                              macro_global_rw_mode_o,
  output logic [$clog2((N/2)*R)-1:0]        macro_global_row_addr_o,
  output logic [M*16-1:0]                   macro_global_wdata_o,
  output logic [M*2-1:0]                    macro_global_bwen_o,
  input  logic                              macro_global_ready_i,
  input  logic                              macro_global_done_i,

  output logic [1:0]                        macro_mux_sel_o,
  output logic [$clog2(N/2)-1:0]            macro_dbg_icp_sel_o,
  output logic                              macro_sd_o,
  output logic                              macro_slp_o,
  output logic [7:0]                        macro_rt_o,
  output logic [7:0]                        macro_wt_o,
  output logic [3:0]                        macro_tm_o,
  input  logic                              macro_err_valid_i,
  input  logic [3:0]                        macro_err_code_i
);
  import kws_npu_pkg::*;

  localparam int unsigned GLOBAL_ENTRIES = (N / 2) * R;

  typedef enum logic [3:0] {
    AD_IDLE,
    AD_PROG_LAUNCH,
    AD_PROG_WAIT,
    AD_PROG_RSP,
    AD_COMP_COLLECT,
    AD_COMP_WAIT_READY,
    AD_COMP_RUN,
    AD_COMP_DRAIN,
    AD_COMP_RSP
  } adapter_state_e;

  adapter_state_e state_q;

  logic [$clog2((N/2)*R)-1:0] prog_addr_q;
  logic [M*16-1:0]            prog_data_q;
  logic [M*2-1:0]             prog_bwen_q;
  npu_error_e  prog_status_q;
  logic [3:0]  prog_macro_code_q;
  logic [7:0]  prog_wait_count_q;

  logic [$clog2(R)-1:0] compute_row_q;
  logic [7:0] compute_reuse_q;
  logic [4:0] compute_expected_q;
  logic [4:0] xin_count_q;
  logic [4:0] xin_feed_index_q;
  logic [N*8-1:0] xin_buffer [0:15];
  logic [7:0] compute_wait_count_q;
  logic [2:0] drain_guard_q;

  npu_error_e compute_status_q;
  logic [3:0] compute_macro_code_q;
  logic [4:0] observed_result_count_q;
  logic [4:0] compute_rsp_count_q;
  logic       compute_rsp_consumed_q;

  logic [M*40-1:0] result_fifo_data [0:15];
  logic [4:0]  result_fifo_index [0:15];
  logic        result_fifo_last [0:15];
  logic [3:0]  result_wr_ptr_q;
  logic [3:0]  result_rd_ptr_q;
  logic [4:0]  result_fifo_count_q;

  logic result_pop;
  logic result_capture_window;
  logic result_push;
  logic result_overflow_or_extra;
  logic [4:0] observed_count_after_cycle;

  assign prog_req_ready_o    = rst_ni && !flush_i && (state_q == AD_IDLE);
  assign compute_cmd_ready_o = rst_ni && !flush_i && (state_q == AD_IDLE) &&
                               !prog_req_valid_i;
  assign xin_ready_o         = rst_ni && !flush_i &&
                               (state_q == AD_COMP_COLLECT) &&
                               (xin_count_q < compute_expected_q);

  assign prog_rsp_valid_o      = (state_q == AD_PROG_RSP);
  assign prog_rsp_status_o     = prog_status_q;
  assign prog_rsp_macro_code_o = prog_macro_code_q;

  assign compute_rsp_valid_o      = (state_q == AD_COMP_RSP) &&
                                     !compute_rsp_consumed_q;
  assign compute_rsp_status_o     = compute_status_q;
  assign compute_rsp_macro_code_o = compute_macro_code_q;
  assign compute_rsp_result_count_o = compute_rsp_count_q;

  assign result_valid_o = (result_fifo_count_q != 0);
  assign result_data_o = result_fifo_data[result_rd_ptr_q];
  assign result_index_o    = result_fifo_index[result_rd_ptr_q];
  assign result_last_o     = result_fifo_last[result_rd_ptr_q];
  assign result_pop        = result_valid_o && result_ready_i;

  assign result_capture_window = (state_q == AD_COMP_RUN) ||
                                 (state_q == AD_COMP_DRAIN);
  assign result_push = macro_acc_valid_i && result_capture_window &&
                       (observed_result_count_q < compute_expected_q) &&
                       ((result_fifo_count_q < 5'd16) || result_pop);
  assign result_overflow_or_extra = macro_acc_valid_i &&
                                    result_capture_window && !result_push;
  assign observed_count_after_cycle =
      observed_result_count_q +
      ((macro_acc_valid_i && result_capture_window &&
        (observed_result_count_q != 5'h1f)) ? 1'b1 : 1'b0);

  assign macro_cim_en_o          = (state_q == AD_COMP_WAIT_READY) &&
                                   macro_compute_ready_i;
  assign macro_cim_row_addr_o    = compute_row_q;
  assign macro_wsignd_cfg_o      = 1'b1;
  assign macro_reuse_count_cfg_o = compute_reuse_q;

  always_comb begin : p_macro_xin
    macro_xin_o = xin_buffer[0];
    if ((state_q == AD_COMP_RUN) &&
        (xin_feed_index_q < compute_expected_q)) begin
      macro_xin_o = xin_buffer[xin_feed_index_q];
    end
  end

  // The request is deliberately a single-cycle pulse.  global_ready is not
  // used as beat acceptance; only global_done completes the outstanding beat.
  assign macro_global_rw_en_o    = (state_q == AD_PROG_LAUNCH);
  assign macro_global_rw_mode_o  = 1'b1;
  assign macro_global_row_addr_o = prog_addr_q;
  assign macro_global_wdata_o    = prog_data_q;
  assign macro_global_bwen_o     = prog_bwen_q;

  assign macro_mux_sel_o     = 2'b00;
  assign macro_dbg_icp_sel_o = '0;
  assign macro_sd_o          = 1'b0;
  assign macro_slp_o         = 1'b0;
  assign macro_rt_o          = 8'h00;
  assign macro_wt_o          = 8'h00;
  assign macro_tm_o          = 4'h0;

  assign busy_o = (state_q != AD_IDLE) || (result_fifo_count_q != 0);

  initial begin
    if ((N != 64) || (M != 8) || (R != 18) || (ACC_W != 24) ||
        (ACC_W > 40)) begin
      $fatal(1,
             "cim_macro_adapter supports only N=64 M=8 R=18 ACC_W=24");
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_adapter
    logic [4:0] next_fifo_count;
    integer oc;
    if (!rst_ni) begin
      state_q                    <= AD_IDLE;
      prog_addr_q                <= '0;
      prog_data_q                <= '0;
      prog_bwen_q                <= '0;
      prog_status_q              <= NPU_ERR_NONE;
      prog_macro_code_q          <= '0;
      prog_wait_count_q          <= '0;
      compute_row_q              <= '0;
      compute_reuse_q            <= '0;
      compute_expected_q         <= '0;
      xin_count_q                <= '0;
      xin_feed_index_q           <= '0;
      compute_wait_count_q       <= '0;
      drain_guard_q              <= '0;
      compute_status_q           <= NPU_ERR_NONE;
      compute_macro_code_q       <= '0;
      observed_result_count_q    <= '0;
      compute_rsp_count_q        <= '0;
      compute_rsp_consumed_q     <= 1'b0;
      result_wr_ptr_q            <= '0;
      result_rd_ptr_q            <= '0;
      result_fifo_count_q        <= '0;
    end else if (flush_i) begin
      state_q                 <= AD_IDLE;
      result_fifo_count_q     <= '0;
      result_wr_ptr_q         <= '0;
      result_rd_ptr_q         <= '0;
      compute_rsp_consumed_q  <= 1'b0;
    end else begin
      // Result FIFO absorbs the unbackpressurable acc_valid stream.
      case ({result_push, result_pop})
        2'b10: result_fifo_count_q <= result_fifo_count_q + 1'b1;
        2'b01: result_fifo_count_q <= result_fifo_count_q - 1'b1;
        default: begin
        end
      endcase
      if (result_push) begin
        for (oc = 0; oc < M; oc = oc + 1) begin
          result_fifo_data[result_wr_ptr_q][oc*40 +: 40] <=
              {{(40-ACC_W){macro_acc_out_i[oc*ACC_W + ACC_W-1]}},
                macro_acc_out_i[oc*ACC_W +: ACC_W]};
        end
        result_fifo_index[result_wr_ptr_q] <= observed_result_count_q;
        result_fifo_last[result_wr_ptr_q] <=
            (observed_result_count_q + 1'b1 == compute_expected_q);
        result_wr_ptr_q <= result_wr_ptr_q + 1'b1;
      end
      if (result_pop) begin
        result_rd_ptr_q <= result_rd_ptr_q + 1'b1;
      end

      if (macro_acc_valid_i && result_capture_window) begin
        if (observed_result_count_q != 5'h1f) begin
          observed_result_count_q <= observed_result_count_q + 1'b1;
        end
        if (result_overflow_or_extra) begin
          compute_status_q     <= NPU_ERR_CIM;
          compute_macro_code_q <= 4'hc;
        end
      end

      unique case (state_q)
        AD_IDLE: begin
          compute_rsp_consumed_q <= 1'b0;
          if (prog_req_valid_i && prog_req_ready_o) begin
            prog_addr_q       <= prog_addr_i;
            prog_data_q       <= prog_data_i;
            prog_bwen_q       <= prog_bwen_i;
            prog_macro_code_q <= '0;
            if (int'(prog_addr_i) >= GLOBAL_ENTRIES) begin
              prog_status_q <= NPU_ERR_CIM;
              state_q       <= AD_PROG_RSP;
            end else begin
              prog_status_q <= NPU_ERR_NONE;
              state_q       <= AD_PROG_LAUNCH;
            end
          end else if (compute_cmd_valid_i && compute_cmd_ready_o) begin
            compute_row_q           <= compute_row_i;
            compute_reuse_q         <= compute_reuse_count_i;
            compute_expected_q      <= compute_expected_results_i;
            xin_count_q             <= '0;
            xin_feed_index_q        <= '0;
            observed_result_count_q <= '0;
            compute_rsp_count_q     <= '0;
            compute_status_q        <= NPU_ERR_NONE;
            compute_macro_code_q    <= '0;
            result_fifo_count_q     <= '0;
            result_wr_ptr_q         <= '0;
            result_rd_ptr_q         <= '0;
            if ((int'(compute_row_i) >= R) ||
                (compute_reuse_count_i > 8'd15) ||
                (compute_expected_results_i == 0) ||
                (compute_expected_results_i > 5'd16) ||
                (compute_expected_results_i !=
                 ({1'b0, compute_reuse_count_i[3:0]} + 1'b1))) begin
              compute_status_q     <= NPU_ERR_CIM;
              compute_macro_code_q <= 4'he;
              compute_rsp_count_q  <= '0;
              state_q              <= AD_COMP_RSP;
            end else begin
              state_q <= AD_COMP_COLLECT;
            end
          end
        end

        AD_PROG_LAUNCH: begin
          prog_wait_count_q <= '0;
          state_q           <= AD_PROG_WAIT;
        end

        AD_PROG_WAIT: begin
          if (macro_global_done_i) begin
            prog_status_q     <= NPU_ERR_NONE;
            prog_macro_code_q <= '0;
            state_q           <= AD_PROG_RSP;
          end else if (&prog_wait_count_q) begin
            prog_status_q     <= NPU_ERR_CIM;
            prog_macro_code_q <= 4'hd;
            state_q           <= AD_PROG_RSP;
          end else begin
            prog_wait_count_q <= prog_wait_count_q + 1'b1;
          end
        end

        AD_PROG_RSP: begin
          if (prog_rsp_valid_o && prog_rsp_ready_i) begin
            state_q <= AD_IDLE;
          end
        end

        AD_COMP_COLLECT: begin
          if (xin_valid_i && xin_ready_o) begin
            xin_buffer[xin_count_q] <= xin_i;
            if (xin_count_q + 1'b1 == compute_expected_q) begin
              state_q <= AD_COMP_WAIT_READY;
            end
            xin_count_q <= xin_count_q + 1'b1;
          end
        end

        AD_COMP_WAIT_READY: begin
          if (macro_compute_ready_i) begin
            xin_feed_index_q     <= 5'd1;
            compute_wait_count_q <= '0;
            state_q              <= AD_COMP_RUN;
          end else if (&compute_wait_count_q) begin
            compute_status_q     <= NPU_ERR_CIM;
            compute_macro_code_q <= 4'hd;
            compute_rsp_count_q  <= '0;
            state_q              <= AD_COMP_RSP;
          end else begin
            compute_wait_count_q <= compute_wait_count_q + 1'b1;
          end
        end

        AD_COMP_RUN: begin
          if (xin_feed_index_q < compute_expected_q) begin
            xin_feed_index_q <= xin_feed_index_q + 1'b1;
          end
          if (macro_dbg_compute_done_i) begin
            drain_guard_q <= 3'd4;
            state_q       <= AD_COMP_DRAIN;
          end else if (&compute_wait_count_q) begin
            compute_status_q     <= NPU_ERR_CIM;
            compute_macro_code_q <= 4'hd;
            drain_guard_q        <= 3'd4;
            state_q              <= AD_COMP_DRAIN;
          end else begin
            compute_wait_count_q <= compute_wait_count_q + 1'b1;
          end
        end

        AD_COMP_DRAIN: begin
          if (drain_guard_q > 1) begin
            drain_guard_q <= drain_guard_q - 1'b1;
          end else begin
            compute_rsp_count_q <= observed_count_after_cycle;
            if ((compute_status_q == NPU_ERR_NONE) &&
                (observed_count_after_cycle != compute_expected_q)) begin
              compute_status_q     <= NPU_ERR_CIM;
              compute_macro_code_q <= 4'hc;
            end
            compute_rsp_consumed_q <= 1'b0;
            state_q                <= AD_COMP_RSP;
          end
        end

        AD_COMP_RSP: begin
          if (compute_rsp_valid_o && compute_rsp_ready_i) begin
            compute_rsp_consumed_q <= 1'b1;
          end
          next_fifo_count = result_fifo_count_q -
                            (result_pop ? 1'b1 : 1'b0);
          if ((compute_rsp_consumed_q ||
               (compute_rsp_valid_o && compute_rsp_ready_i)) &&
              (next_fifo_count == 0)) begin
            compute_rsp_consumed_q <= 1'b0;
            state_q                <= AD_IDLE;
          end
        end

        default: begin
          state_q <= AD_IDLE;
        end
      endcase

      // Macro errors have priority over nominal state progress.
      if (macro_err_valid_i) begin
        if ((state_q == AD_PROG_LAUNCH) || (state_q == AD_PROG_WAIT)) begin
          prog_status_q     <= NPU_ERR_MACRO;
          prog_macro_code_q <= macro_err_code_i;
          state_q           <= AD_PROG_RSP;
        end else if ((state_q == AD_COMP_WAIT_READY) ||
                     (state_q == AD_COMP_RUN) ||
                     (state_q == AD_COMP_DRAIN)) begin
          compute_status_q     <= NPU_ERR_MACRO;
          compute_macro_code_q <= macro_err_code_i;
          drain_guard_q        <= 3'd4;
          state_q              <= AD_COMP_DRAIN;
        end
      end

      // Deliberately unused: data-sheet global_ready is a status window, not
      // a per-beat acceptance indication.
      if (macro_global_ready_i) begin
      end
    end
  end

endmodule
