`timescale 1ns/1ps

// ASIC-safe, CPU-programmable ABI2 descriptor store.
//
// The configuration port always addresses the inactive (staging) bank and
// the execution port always addresses the active bank.  Only a successful
// COMMIT changes the active-bank selector and its metadata.  The storage is a
// deliberately simple 2 x 96 x 128 register-file baseline: descriptor data
// has no reset value and no simulation/file initialization dependency.
module abi2_descriptor_store (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

  // Bus-neutral 32-bit staging access.  W0/W1/W2/W3 use word indices 0..3.
  input  logic                                      cfg_req_valid_i,
  output logic                                      cfg_req_ready_o,
  input  logic                                      cfg_req_write_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        cfg_desc_index_i,
  input  logic [1:0]                                cfg_word_index_i,
  input  logic [31:0]                               cfg_wdata_i,
  input  logic [3:0]                                cfg_wstrb_i,
  output logic                                      cfg_rsp_valid_o,
  input  logic                                      cfg_rsp_ready_i,
  output logic [31:0]                               cfg_rsp_rdata_o,
  output logic                                      cfg_rsp_error_o,

  // CLEAR invalidates staging bytes without resetting the descriptor array.
  input  logic                                      staging_clear_valid_i,
  output logic                                      staging_clear_ready_o,

  // A request is accepted even with commit_allow_i low, returning a stable,
  // deterministic error response.  A legal COMMIT scans one descriptor/cycle.
  input  logic                                      commit_req_valid_i,
  output logic                                      commit_req_ready_o,
  input  logic                                      commit_allow_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        commit_desc_count_i,
  input  logic [31:0]                               commit_program_id_i,
  input  logic [31:0]                               commit_model_id_i,
  input  logic [7:0]                                commit_profile_i,
  input  logic [31:0]                               current_model_id_i,
  input  logic [7:0]                                current_profile_i,
  output logic                                      commit_rsp_valid_o,
  input  logic                                      commit_rsp_ready_i,
  output logic                                      commit_rsp_error_o,
  output logic [3:0]                                commit_rsp_detail_o,

  // Atomically published active-program state.
  output logic                                      active_program_valid_o,
  output logic                                      active_bank_o,
  output abi2_runtime_pkg::abi2_desc_index_t        active_desc_count_o,
  output logic [31:0]                               active_program_id_o,
  output logic [31:0]                               active_model_id_o,
  output logic [7:0]                                active_profile_o,
  output logic [31:0]                               active_generation_o,
  output logic                                      staging_bank_o,

  // Registered active-bank read.  Bank/count are the job-start snapshot;
  // stale or out-of-range snapshots return an ordinary error response.
  input  logic                                      exec_req_valid_i,
  output logic                                      exec_req_ready_o,
  input  logic                                      exec_req_bank_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        exec_req_count_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        exec_req_index_i,
  output logic                                      exec_rsp_valid_o,
  input  logic                                      exec_rsp_ready_i,
  output kws_npu_abi2_pkg::abi2_descriptor_raw_t    exec_rsp_raw_o,
  output logic                                      exec_rsp_bounds_error_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam logic [3:0] COMMIT_DETAIL_NONE       = 4'h0;
  localparam logic [3:0] COMMIT_DETAIL_NOT_ALLOW  = 4'h1;
  localparam logic [3:0] COMMIT_DETAIL_COUNT      = 4'h2;
  localparam logic [3:0] COMMIT_DETAIL_INCOMPLETE = 4'h3;
  localparam logic [3:0] COMMIT_DETAIL_LAST       = 4'h4;
  localparam logic [3:0] COMMIT_DETAIL_MODEL_ID   = 4'h5;
  localparam logic [3:0] COMMIT_DETAIL_PROFILE    = 4'h6;

  typedef enum logic [1:0] {
    COMMIT_IDLE,
    COMMIT_CHECK,
    COMMIT_RESPONSE
  } commit_state_e;

  // No initial block, reset assignment or readmem construct may be added to
  // these arrays.  Their usability is controlled solely by byte_valid_q.
  logic [127:0] descriptor_bank0_mem [0:DESCRIPTOR_COUNT_MAX-1];
  logic [127:0] descriptor_bank1_mem [0:DESCRIPTOR_COUNT_MAX-1];
  logic [(DESCRIPTOR_COUNT_MAX*16)-1:0] byte_valid_bank0_q;
  logic [(DESCRIPTOR_COUNT_MAX*16)-1:0] byte_valid_bank1_q;

  logic         cfg_rsp_valid_q;
  logic [31:0]  cfg_rsp_rdata_q;
  logic         cfg_rsp_error_q;

  logic                  exec_rsp_valid_q;
  abi2_descriptor_raw_t  exec_rsp_raw_q;
  logic                  exec_rsp_bounds_error_q;

  commit_state_e  commit_state_q;
  logic           commit_bank_q;
  abi2_desc_index_t commit_count_q;
  abi2_desc_index_t commit_check_index_q;
  logic [31:0]    commit_program_id_q;
  logic [31:0]    commit_model_id_q;
  logic [7:0]     commit_profile_q;
  logic           commit_rsp_error_q;
  logic [3:0]     commit_rsp_detail_q;

  logic           active_program_valid_q;
  logic           active_bank_q;
  abi2_desc_index_t active_desc_count_q;
  logic [31:0]    active_program_id_q;
  logic [31:0]    active_model_id_q;
  logic [7:0]     active_profile_q;
  logic [31:0]    active_generation_q;

  logic           staging_bank_c;
  logic           commit_expected_last_c;
  logic           commit_descriptor_last_c;
  logic [15:0]    commit_byte_valid_c;

  function automatic logic [31:0] merge_wstrb(
    input logic [31:0] old_value,
    input logic [31:0] new_value,
    input logic [3:0]  byte_enable
  );
    logic [31:0] merged;
    begin
      merged = old_value;
      for (int unsigned byte_index = 0; byte_index < 4;
           byte_index = byte_index + 1) begin
        if (byte_enable[byte_index]) begin
          merged[byte_index*8 +: 8] = new_value[byte_index*8 +: 8];
        end
      end
      return merged;
    end
  endfunction

  function automatic logic [31:0] descriptor_word(
    input logic [127:0] raw,
    input logic [1:0]   word_index
  );
    begin
      unique case (word_index)
        2'd0: descriptor_word = raw[31:0];
        2'd1: descriptor_word = raw[63:32];
        2'd2: descriptor_word = raw[95:64];
        2'd3: descriptor_word = raw[127:96];
        default: descriptor_word = '0;
      endcase
    end
  endfunction

  function automatic logic [127:0] merge_descriptor_word(
    input logic [127:0] old_value,
    input logic [1:0]   word_index,
    input logic [31:0]  new_value,
    input logic [3:0]   byte_enable
  );
    logic [127:0] merged;
    begin
      merged = old_value;
      unique case (word_index)
        2'd0: merged[31:0]   = merge_wstrb(old_value[31:0],
                                           new_value, byte_enable);
        2'd1: merged[63:32]  = merge_wstrb(old_value[63:32],
                                           new_value, byte_enable);
        2'd2: merged[95:64]  = merge_wstrb(old_value[95:64],
                                           new_value, byte_enable);
        2'd3: merged[127:96] = merge_wstrb(old_value[127:96],
                                           new_value, byte_enable);
        default: begin end
      endcase
      return merged;
    end
  endfunction

  assign staging_bank_c = ~active_bank_q;

  // Configuration and execution may proceed concurrently because they select
  // opposite physical banks.  COMMIT/CLEAR are serialized against cfg state.
  assign cfg_req_ready_o = rst_ni && !flush_i &&
                           (commit_state_q == COMMIT_IDLE) &&
                           (!cfg_rsp_valid_q || cfg_rsp_ready_i) &&
                           !commit_req_valid_i &&
                           !staging_clear_valid_i;
  assign cfg_rsp_valid_o = cfg_rsp_valid_q;
  assign cfg_rsp_rdata_o = cfg_rsp_rdata_q;
  assign cfg_rsp_error_o = cfg_rsp_error_q;

  assign staging_clear_ready_o = rst_ni && !flush_i &&
                                  (commit_state_q == COMMIT_IDLE) &&
                                  !cfg_rsp_valid_q &&
                                  !commit_req_valid_i;

  // Publication is forbidden while an execution transaction is present.
  // commit_allow_i conveys the controller's stronger idle/not-aborting rule.
  assign commit_req_ready_o = rst_ni && !flush_i &&
                              (commit_state_q == COMMIT_IDLE) &&
                              !cfg_rsp_valid_q &&
                              !exec_req_valid_i &&
                              !exec_rsp_valid_q &&
                              !staging_clear_valid_i;
  assign commit_rsp_valid_o  = commit_state_q == COMMIT_RESPONSE;
  assign commit_rsp_error_o  = commit_rsp_error_q;
  assign commit_rsp_detail_o = commit_rsp_detail_q;

  assign active_program_valid_o = active_program_valid_q;
  assign active_bank_o          = active_bank_q;
  assign active_desc_count_o    = active_desc_count_q;
  assign active_program_id_o    = active_program_id_q;
  assign active_model_id_o      = active_model_id_q;
  assign active_profile_o       = active_profile_q;
  assign active_generation_o    = active_generation_q;
  assign staging_bank_o         = staging_bank_c;

  assign exec_req_ready_o = rst_ni && !flush_i &&
                            (commit_state_q == COMMIT_IDLE) &&
                            !commit_req_valid_i &&
                            (!exec_rsp_valid_q || exec_rsp_ready_i);
  assign exec_rsp_valid_o        = exec_rsp_valid_q;
  assign exec_rsp_raw_o          = exec_rsp_raw_q;
  assign exec_rsp_bounds_error_o = exec_rsp_bounds_error_q;

  assign commit_expected_last_c =
      commit_check_index_q == (commit_count_q - 1'b1);
  assign commit_descriptor_last_c = commit_bank_q ?
      descriptor_bank1_mem[commit_check_index_q][DESC_LAST_SHIFT] :
      descriptor_bank0_mem[commit_check_index_q][DESC_LAST_SHIFT];
  assign commit_byte_valid_c = commit_bank_q ?
      byte_valid_bank1_q[int'(commit_check_index_q)*16 +: 16] :
      byte_valid_bank0_q[int'(commit_check_index_q)*16 +: 16];

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_control
    if (!rst_ni) begin
      cfg_rsp_valid_q            <= 1'b0;
      cfg_rsp_rdata_q            <= '0;
      cfg_rsp_error_q            <= 1'b0;
      exec_rsp_valid_q           <= 1'b0;
      exec_rsp_raw_q             <= '0;
      exec_rsp_bounds_error_q    <= 1'b0;
      commit_state_q             <= COMMIT_IDLE;
      commit_bank_q              <= 1'b1;
      commit_count_q             <= '0;
      commit_check_index_q       <= '0;
      commit_program_id_q        <= '0;
      commit_model_id_q          <= '0;
      commit_profile_q           <= '0;
      commit_rsp_error_q         <= 1'b0;
      commit_rsp_detail_q        <= COMMIT_DETAIL_NONE;
      active_program_valid_q     <= 1'b0;
      active_bank_q              <= 1'b0;
      active_desc_count_q        <= '0;
      active_program_id_q        <= '0;
      active_model_id_q          <= '0;
      active_profile_q           <= '0;
      active_generation_q        <= '0;
      byte_valid_bank0_q         <= '0;
      byte_valid_bank1_q         <= '0;
    end else if (flush_i) begin
      // Flush cancels only transient transactions/validation.  Program data,
      // byte validity and already-published metadata remain intact.
      cfg_rsp_valid_q         <= 1'b0;
      cfg_rsp_rdata_q         <= '0;
      cfg_rsp_error_q         <= 1'b0;
      exec_rsp_valid_q        <= 1'b0;
      exec_rsp_raw_q          <= '0;
      exec_rsp_bounds_error_q <= 1'b0;
      commit_state_q          <= COMMIT_IDLE;
      commit_rsp_error_q      <= 1'b0;
      commit_rsp_detail_q     <= COMMIT_DETAIL_NONE;
    end else begin
      if (cfg_rsp_valid_q && cfg_rsp_ready_i) begin
        cfg_rsp_valid_q <= 1'b0;
      end
      if (exec_rsp_valid_q && exec_rsp_ready_i) begin
        exec_rsp_valid_q <= 1'b0;
      end

      if (cfg_req_valid_i && cfg_req_ready_o) begin
        cfg_rsp_valid_q <= 1'b1;
        cfg_rsp_rdata_q <= '0;
        cfg_rsp_error_q <= 1'b0;
        if (int'(cfg_desc_index_i) >= DESCRIPTOR_COUNT_MAX) begin
          cfg_rsp_error_q <= 1'b1;
        end else if (cfg_req_write_i) begin
          if (staging_bank_c) begin
            descriptor_bank1_mem[cfg_desc_index_i] <=
                merge_descriptor_word(
                    descriptor_bank1_mem[cfg_desc_index_i],
                    cfg_word_index_i, cfg_wdata_i, cfg_wstrb_i);
            for (int unsigned byte_index = 0; byte_index < 4;
                 byte_index = byte_index + 1) begin
              if (cfg_wstrb_i[byte_index]) begin
                byte_valid_bank1_q[
                    int'(cfg_desc_index_i)*16 +
                    int'(cfg_word_index_i)*4 + byte_index] <= 1'b1;
              end
            end
          end else begin
            descriptor_bank0_mem[cfg_desc_index_i] <=
                merge_descriptor_word(
                    descriptor_bank0_mem[cfg_desc_index_i],
                    cfg_word_index_i, cfg_wdata_i, cfg_wstrb_i);
            for (int unsigned byte_index = 0; byte_index < 4;
                 byte_index = byte_index + 1) begin
              if (cfg_wstrb_i[byte_index]) begin
                byte_valid_bank0_q[
                    int'(cfg_desc_index_i)*16 +
                    int'(cfg_word_index_i)*4 + byte_index] <= 1'b1;
              end
            end
          end
        end else begin
          cfg_rsp_rdata_q <= staging_bank_c ?
              descriptor_word(descriptor_bank1_mem[cfg_desc_index_i],
                              cfg_word_index_i) :
              descriptor_word(descriptor_bank0_mem[cfg_desc_index_i],
                              cfg_word_index_i);
        end
      end

      if (staging_clear_valid_i && staging_clear_ready_o) begin
        if (staging_bank_c) begin
          byte_valid_bank1_q <= '0;
        end else begin
          byte_valid_bank0_q <= '0;
        end
      end

      // A held response may be consumed and replaced on the same cycle.
      if (exec_req_valid_i && exec_req_ready_o) begin
        exec_rsp_valid_q <= 1'b1;
        if (!active_program_valid_q ||
            (exec_req_bank_i != active_bank_q) ||
            (exec_req_count_i == 0) ||
            (int'(exec_req_count_i) > DESCRIPTOR_COUNT_MAX) ||
            (exec_req_count_i != active_desc_count_q) ||
            (int'(exec_req_index_i) >= int'(exec_req_count_i)) ||
            (int'(exec_req_index_i) >= DESCRIPTOR_COUNT_MAX)) begin
          exec_rsp_raw_q          <= '0;
          exec_rsp_bounds_error_q <= 1'b1;
        end else begin
          exec_rsp_raw_q <= exec_req_bank_i ?
              abi2_descriptor_raw_t'(
                  descriptor_bank1_mem[exec_req_index_i]) :
              abi2_descriptor_raw_t'(
                  descriptor_bank0_mem[exec_req_index_i]);
          exec_rsp_bounds_error_q <= 1'b0;
        end
      end

      unique case (commit_state_q)
        COMMIT_IDLE: begin
          if (commit_req_valid_i && commit_req_ready_o) begin
            commit_rsp_error_q  <= 1'b1;
            commit_rsp_detail_q <= COMMIT_DETAIL_NOT_ALLOW;
            if (!commit_allow_i) begin
              commit_state_q <= COMMIT_RESPONSE;
            end else if ((commit_desc_count_i == 0) ||
                         (int'(commit_desc_count_i) >
                          DESCRIPTOR_COUNT_MAX)) begin
              commit_rsp_detail_q <= COMMIT_DETAIL_COUNT;
              commit_state_q      <= COMMIT_RESPONSE;
            end else if (commit_model_id_i != current_model_id_i) begin
              commit_rsp_detail_q <= COMMIT_DETAIL_MODEL_ID;
              commit_state_q      <= COMMIT_RESPONSE;
            end else if ((commit_profile_i != current_profile_i) ||
                         (commit_profile_i !=
                          NUMERIC_PROFILE_W8A8_SYM_RNE)) begin
              commit_rsp_detail_q <= COMMIT_DETAIL_PROFILE;
              commit_state_q      <= COMMIT_RESPONSE;
            end else begin
              commit_bank_q        <= staging_bank_c;
              commit_count_q       <= commit_desc_count_i;
              commit_check_index_q <= '0;
              commit_program_id_q  <= commit_program_id_i;
              commit_model_id_q    <= commit_model_id_i;
              commit_profile_q     <= commit_profile_i;
              commit_state_q       <= COMMIT_CHECK;
            end
          end
        end

        COMMIT_CHECK: begin
          if (!commit_allow_i) begin
            commit_rsp_error_q  <= 1'b1;
            commit_rsp_detail_q <= COMMIT_DETAIL_NOT_ALLOW;
            commit_state_q      <= COMMIT_RESPONSE;
          end else if (commit_model_id_q != current_model_id_i) begin
            commit_rsp_error_q  <= 1'b1;
            commit_rsp_detail_q <= COMMIT_DETAIL_MODEL_ID;
            commit_state_q      <= COMMIT_RESPONSE;
          end else if ((commit_profile_q != current_profile_i) ||
                       (commit_profile_q !=
                        NUMERIC_PROFILE_W8A8_SYM_RNE)) begin
            commit_rsp_error_q  <= 1'b1;
            commit_rsp_detail_q <= COMMIT_DETAIL_PROFILE;
            commit_state_q      <= COMMIT_RESPONSE;
          end else if (commit_byte_valid_c != 16'hffff) begin
            commit_rsp_error_q  <= 1'b1;
            commit_rsp_detail_q <= COMMIT_DETAIL_INCOMPLETE;
            commit_state_q      <= COMMIT_RESPONSE;
          end else if (commit_descriptor_last_c !==
                       commit_expected_last_c) begin
            // Exactly the final descriptor carries LAST.  This rejects both
            // a missing terminal marker and any premature marker.
            commit_rsp_error_q  <= 1'b1;
            commit_rsp_detail_q <= COMMIT_DETAIL_LAST;
            commit_state_q      <= COMMIT_RESPONSE;
          end else if (commit_expected_last_c) begin
            active_program_valid_q <= 1'b1;
            active_bank_q          <= commit_bank_q;
            active_desc_count_q    <= commit_count_q;
            active_program_id_q    <= commit_program_id_q;
            active_model_id_q      <= commit_model_id_q;
            active_profile_q       <= commit_profile_q;
            active_generation_q    <= active_generation_q + 1'b1;
            commit_rsp_error_q     <= 1'b0;
            commit_rsp_detail_q    <= COMMIT_DETAIL_NONE;
            commit_state_q         <= COMMIT_RESPONSE;
          end else begin
            commit_check_index_q <= commit_check_index_q + 1'b1;
          end
        end

        COMMIT_RESPONSE: begin
          if (commit_rsp_ready_i) begin
            commit_state_q <= COMMIT_IDLE;
          end
        end

        default: begin
          commit_rsp_error_q  <= 1'b1;
          commit_rsp_detail_q <= COMMIT_DETAIL_NOT_ALLOW;
          commit_state_q      <= COMMIT_RESPONSE;
        end
      endcase
    end
  end

endmodule
