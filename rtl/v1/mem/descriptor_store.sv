`timescale 1ns/1ps
`include "rtl/v1/include/kws_npu_impl.svh"

// Runtime-programmable, double-buffered descriptor storage.
//
// The configuration port always addresses the inactive (staging) bank.  The
// execution port always addresses the active bank.  A successful commit is
// the only operation that changes the active bank and its metadata, so CPU
// writes can never tear the program observed by an executing job.
module descriptor_store #(
  parameter int unsigned IMPLEMENTATION_P        = `KWS_NPU_IMPL_FPGA,
  parameter              BOOT_INIT_FILE         = "",
  parameter logic        BOOT_PROGRAM_VALID     = 1'b0,
  parameter int unsigned BOOT_DESC_COUNT        = 0,
  parameter logic [31:0] BOOT_PROGRAM_ID        = 32'h0000_0000,
  parameter logic [7:0]  BOOT_PROFILE           = 8'h00,
  parameter logic [31:0] BOOT_EXPECTED_MODEL_ID = 32'h0000_0000
) (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,

  // Bus-neutral 32-bit access to one word of one staging descriptor.
  input  logic                                      cfg_req_valid_i,
  output logic                                      cfg_req_ready_o,
  input  logic                                      cfg_req_write_i,
  input  logic [kws_npu_pkg::DESC_INDEX_W-1:0]      cfg_desc_index_i,
  input  logic [1:0]                                cfg_word_index_i,
  input  logic [31:0]                               cfg_wdata_i,
  input  logic [3:0]                                cfg_wstrb_i,
  output logic                                      cfg_rsp_valid_o,
  input  logic                                      cfg_rsp_ready_i,
  output logic [31:0]                               cfg_rsp_rdata_o,
  output logic                                      cfg_rsp_error_o,

  // Clearing invalidates every byte in the staging bank.  RAM data itself
  // need not be cleared because commit is gated by the byte-valid bitmap.
  input  logic                                      staging_clear_valid_i,
  output logic                                      staging_clear_ready_o,

  // Commit request and response.  Validation takes one cycle per descriptor.
  input  logic                                      commit_req_valid_i,
  output logic                                      commit_req_ready_o,
  input  logic                                      commit_allow_i,
  input  logic [kws_npu_pkg::DESC_INDEX_W-1:0]      commit_desc_count_i,
  input  logic [31:0]                               commit_program_id_i,
  input  logic [7:0]                                commit_profile_i,
  input  logic [31:0]                               commit_expected_model_id_i,
  input  logic [31:0]                               current_model_id_i,
  output logic                                      commit_rsp_valid_o,
  input  logic                                      commit_rsp_ready_i,
  output logic                                      commit_rsp_error_o,
  output logic [3:0]                                commit_rsp_detail_o,

  // Atomically published program metadata.
  output logic                                      active_program_valid_o,
  output logic                                      active_bank_o,
  output logic [kws_npu_pkg::DESC_INDEX_W-1:0]      active_desc_count_o,
  output logic [31:0]                               active_program_id_o,
  output logic [7:0]                                active_profile_o,
  output logic [31:0]                               active_expected_model_id_o,
  output logic [31:0]                               active_generation_o,
  output logic                                      staging_bank_o,

  // Synchronous fetch from the active program.  A request outside the active
  // count, or any request while no program is active, returns a normal error
  // response rather than indexing outside the physical memory.
  input  logic                                      exec_req_valid_i,
  output logic                                      exec_req_ready_o,
  input  logic                                      exec_req_bank_i,
  input  logic [kws_npu_pkg::DESC_INDEX_W-1:0]      exec_req_count_i,
  input  logic [kws_npu_pkg::DESC_INDEX_W-1:0]      exec_req_index_i,
  output logic                                      exec_rsp_valid_o,
  input  logic                                      exec_rsp_ready_i,
  output kws_npu_pkg::npu_desc_raw_t                exec_rsp_raw_o,
  output logic                                      exec_rsp_bounds_error_o
);
  import kws_npu_pkg::*;

  localparam logic [3:0] COMMIT_DETAIL_NONE       = 4'h0;
  localparam logic [3:0] COMMIT_DETAIL_NOT_ALLOW  = 4'h1;
  localparam logic [3:0] COMMIT_DETAIL_COUNT      = 4'h2;
  localparam logic [3:0] COMMIT_DETAIL_INCOMPLETE = 4'h3;
  localparam logic [3:0] COMMIT_DETAIL_LAST       = 4'h4;
  localparam logic [3:0] COMMIT_DETAIL_MODEL_ID   = 4'h5;
  localparam int unsigned BOOT_LAST_INDEX =
      (BOOT_DESC_COUNT == 0) ? 0 : (BOOT_DESC_COUNT - 1);
  localparam int unsigned BYTE_VALID_W = DESC_DEPTH * 16;

  typedef enum logic [1:0] {
    COMMIT_IDLE,
    COMMIT_CHECK,
    COMMIT_RESPONSE
  } commit_state_e;

  npu_desc_raw_t desc_bank0_mem [0:DESC_DEPTH-1];
  npu_desc_raw_t desc_bank1_mem [0:DESC_DEPTH-1];

  // One validity bit per byte, per descriptor, per physical bank.
  logic [BYTE_VALID_W-1:0] byte_valid_bank0_q;
  logic [BYTE_VALID_W-1:0] byte_valid_bank1_q;

  logic         cfg_rsp_valid_q;
  logic [31:0]  cfg_rsp_rdata_q;
  logic         cfg_rsp_error_q;

  logic         exec_rsp_valid_q;
  npu_desc_raw_t exec_rsp_raw_q;
  logic         exec_rsp_bounds_error_q;

  commit_state_e commit_state_q;
  logic          commit_bank_q;
  logic [DESC_INDEX_W-1:0] commit_count_q;
  logic [DESC_INDEX_W-1:0] commit_check_index_q;
  logic [31:0]   commit_program_id_q;
  logic [7:0]    commit_profile_q;
  logic [31:0]   commit_expected_model_id_q;
  logic          commit_rsp_error_q;
  logic [3:0]    commit_rsp_detail_q;

  logic          active_program_valid_q;
  logic          active_bank_q;
  logic [DESC_INDEX_W-1:0] active_desc_count_q;
  logic [31:0]   active_program_id_q;
  logic [7:0]    active_profile_q;
  logic [31:0]   active_expected_model_id_q;
  logic [31:0]   active_generation_q;

  integer cfg_byte;

  function automatic logic [31:0] merge_wstrb(
    input logic [31:0] old_value,
    input logic [31:0] new_value,
    input logic [3:0]  byte_enable
  );
    logic [31:0] merged;
    int unsigned byte_index;
    begin
      merged = old_value;
      for (byte_index = 0; byte_index < 4; byte_index++) begin
        if (byte_enable[byte_index]) begin
          merged[byte_index*8 +: 8] = new_value[byte_index*8 +: 8];
        end
      end
      return merged;
    end
  endfunction

  function automatic logic [31:0] descriptor_word(
    input npu_desc_raw_t raw,
    input logic [1:0]    word_index
  );
    begin
      unique case (word_index)
        2'd0: descriptor_word = raw.w0;
        2'd1: descriptor_word = raw.w1;
        2'd2: descriptor_word = raw.w2;
        2'd3: descriptor_word = raw.w3;
        default: descriptor_word = '0;
      endcase
    end
  endfunction

  initial begin : p_parameter_checks
    if ((IMPLEMENTATION_P != `KWS_NPU_IMPL_FPGA) &&
        (IMPLEMENTATION_P != `KWS_NPU_IMPL_ASIC)) begin
      $fatal(1, "descriptor_store: illegal IMPLEMENTATION_P=%0d",
             IMPLEMENTATION_P);
    end
    if (BOOT_DESC_COUNT > DESC_DEPTH) begin
      $fatal(1,
             "descriptor_store: BOOT_DESC_COUNT=%0d exceeds depth %0d",
             BOOT_DESC_COUNT, DESC_DEPTH);
    end
    if (BOOT_PROGRAM_VALID &&
        ((BOOT_DESC_COUNT == 0) || (BOOT_INIT_FILE == ""))) begin
      $fatal(1,
             "descriptor_store: a valid boot program needs count and file");
    end
  end

  generate
    if ((IMPLEMENTATION_P == `KWS_NPU_IMPL_FPGA) &&
        (BOOT_INIT_FILE != "")) begin : g_boot_image
      initial begin : p_boot_init
        if (BOOT_DESC_COUNT == 0) begin
          $fatal(1,
                 "descriptor_store: BOOT_INIT_FILE requires nonzero count");
        end
        $readmemh(BOOT_INIT_FILE, desc_bank0_mem, 0, BOOT_LAST_INDEX);
        if (BOOT_PROGRAM_VALID &&
            !desc_bank0_mem[BOOT_LAST_INDEX].w0[7]) begin
          $fatal(1,
                 "descriptor_store: final boot descriptor must set w0[7]");
        end
      end
    end else if ((IMPLEMENTATION_P == `KWS_NPU_IMPL_ASIC) &&
                 (BOOT_INIT_FILE != "")) begin : g_asic_reject_boot_image
      initial begin
        $fatal(1,
               "descriptor_store: ASIC implementation forbids BOOT_INIT_FILE");
      end
    end
  endgenerate

  assign cfg_req_ready_o = rst_ni &&
                           (commit_state_q == COMMIT_IDLE) &&
                           (!cfg_rsp_valid_q || cfg_rsp_ready_i) &&
                           !commit_req_valid_i &&
                           !staging_clear_valid_i;
  assign cfg_rsp_valid_o = cfg_rsp_valid_q;
  assign cfg_rsp_rdata_o = cfg_rsp_rdata_q;
  assign cfg_rsp_error_o = cfg_rsp_error_q;

  assign staging_clear_ready_o = rst_ni &&
                                  (commit_state_q == COMMIT_IDLE) &&
                                  !cfg_rsp_valid_q &&
                                  !commit_req_valid_i;

  // A commit is accepted even when commit_allow_i is low so that the caller
  // receives a deterministic error response.  No execution transaction may
  // be outstanding at the atomic publication boundary.
  assign commit_req_ready_o = rst_ni &&
                              (commit_state_q == COMMIT_IDLE) &&
                              !cfg_rsp_valid_q &&
                              !exec_req_valid_i &&
                              !exec_rsp_valid_q;
  assign commit_rsp_valid_o  = commit_state_q == COMMIT_RESPONSE;
  assign commit_rsp_error_o  = commit_rsp_error_q;
  assign commit_rsp_detail_o = commit_rsp_detail_q;

  assign active_program_valid_o     = active_program_valid_q;
  assign active_bank_o              = active_bank_q;
  assign active_desc_count_o        = active_desc_count_q;
  assign active_program_id_o        = active_program_id_q;
  assign active_profile_o           = active_profile_q;
  assign active_expected_model_id_o = active_expected_model_id_q;
  assign active_generation_o        = active_generation_q;
  assign staging_bank_o             = ~active_bank_q;

  assign exec_req_ready_o = rst_ni &&
                            (commit_state_q != COMMIT_CHECK) &&
                            (!exec_rsp_valid_q || exec_rsp_ready_i);
  assign exec_rsp_valid_o        = exec_rsp_valid_q;
  assign exec_rsp_raw_o          = exec_rsp_raw_q;
  assign exec_rsp_bounds_error_o = exec_rsp_bounds_error_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cfg_rsp_valid_q              <= 1'b0;
      cfg_rsp_rdata_q              <= '0;
      cfg_rsp_error_q              <= 1'b0;
      exec_rsp_valid_q             <= 1'b0;
      exec_rsp_raw_q               <= '0;
      exec_rsp_bounds_error_q      <= 1'b0;
      commit_state_q               <= COMMIT_IDLE;
      commit_bank_q                <= 1'b1;
      commit_count_q               <= '0;
      commit_check_index_q         <= '0;
      commit_program_id_q          <= '0;
      commit_profile_q             <= '0;
      commit_expected_model_id_q   <= '0;
      commit_rsp_error_q           <= 1'b0;
      commit_rsp_detail_q          <= COMMIT_DETAIL_NONE;
      active_program_valid_q       <= BOOT_PROGRAM_VALID;
      active_bank_q                <= 1'b0;
      active_desc_count_q          <= BOOT_PROGRAM_VALID ?
                                      BOOT_DESC_COUNT[DESC_INDEX_W-1:0] : '0;
      active_program_id_q          <= BOOT_PROGRAM_ID;
      active_profile_q             <= BOOT_PROFILE;
      active_expected_model_id_q   <= BOOT_EXPECTED_MODEL_ID;
      active_generation_q          <= BOOT_PROGRAM_VALID ? 32'd1 : 32'd0;

      // Boot descriptors are executable but are not considered freshly
      // staged data.  If bank0 later becomes staging, software must rewrite
      // all bytes (or explicitly clear first) before it can be committed.
      byte_valid_bank0_q <= '0;
      byte_valid_bank1_q <= '0;
    end else begin
      if (cfg_rsp_valid_q && cfg_rsp_ready_i) begin
        cfg_rsp_valid_q <= 1'b0;
      end

      if (exec_rsp_valid_q && exec_rsp_ready_i) begin
        exec_rsp_valid_q <= 1'b0;
      end

      // Configuration requests are ordered by their held response.  The
      // active bank is never selected on this path.
      if (cfg_req_valid_i && cfg_req_ready_o) begin
        cfg_rsp_valid_q <= 1'b1;
        cfg_rsp_rdata_q <= '0;
        cfg_rsp_error_q <= 1'b0;
        if (int'(cfg_desc_index_i) >= DESC_DEPTH) begin
          cfg_rsp_error_q <= 1'b1;
        end else if (cfg_req_write_i) begin
          if (~active_bank_q) begin
            unique case (cfg_word_index_i)
              2'd0: desc_bank1_mem[cfg_desc_index_i].w0 <=
                        merge_wstrb(desc_bank1_mem[cfg_desc_index_i].w0,
                                    cfg_wdata_i, cfg_wstrb_i);
              2'd1: desc_bank1_mem[cfg_desc_index_i].w1 <=
                        merge_wstrb(desc_bank1_mem[cfg_desc_index_i].w1,
                                    cfg_wdata_i, cfg_wstrb_i);
              2'd2: desc_bank1_mem[cfg_desc_index_i].w2 <=
                        merge_wstrb(desc_bank1_mem[cfg_desc_index_i].w2,
                                    cfg_wdata_i, cfg_wstrb_i);
              2'd3: desc_bank1_mem[cfg_desc_index_i].w3 <=
                        merge_wstrb(desc_bank1_mem[cfg_desc_index_i].w3,
                                    cfg_wdata_i, cfg_wstrb_i);
              default: begin end
            endcase
            for (cfg_byte = 0; cfg_byte < 4; cfg_byte = cfg_byte + 1) begin
              if (cfg_wstrb_i[cfg_byte]) begin
                byte_valid_bank1_q[
                    (int'(cfg_desc_index_i) * 16) +
                    (int'(cfg_word_index_i) * 4) + cfg_byte] <= 1'b1;
              end
            end
          end else begin
            unique case (cfg_word_index_i)
              2'd0: desc_bank0_mem[cfg_desc_index_i].w0 <=
                        merge_wstrb(desc_bank0_mem[cfg_desc_index_i].w0,
                                    cfg_wdata_i, cfg_wstrb_i);
              2'd1: desc_bank0_mem[cfg_desc_index_i].w1 <=
                        merge_wstrb(desc_bank0_mem[cfg_desc_index_i].w1,
                                    cfg_wdata_i, cfg_wstrb_i);
              2'd2: desc_bank0_mem[cfg_desc_index_i].w2 <=
                        merge_wstrb(desc_bank0_mem[cfg_desc_index_i].w2,
                                    cfg_wdata_i, cfg_wstrb_i);
              2'd3: desc_bank0_mem[cfg_desc_index_i].w3 <=
                        merge_wstrb(desc_bank0_mem[cfg_desc_index_i].w3,
                                    cfg_wdata_i, cfg_wstrb_i);
              default: begin end
            endcase
            for (cfg_byte = 0; cfg_byte < 4; cfg_byte = cfg_byte + 1) begin
              if (cfg_wstrb_i[cfg_byte]) begin
                byte_valid_bank0_q[
                    (int'(cfg_desc_index_i) * 16) +
                    (int'(cfg_word_index_i) * 4) + cfg_byte] <= 1'b1;
              end
            end
          end
        end else if (~active_bank_q) begin
          cfg_rsp_rdata_q <= descriptor_word(
              desc_bank1_mem[cfg_desc_index_i], cfg_word_index_i);
        end else begin
          cfg_rsp_rdata_q <= descriptor_word(
              desc_bank0_mem[cfg_desc_index_i], cfg_word_index_i);
        end
      end

      if (staging_clear_valid_i && staging_clear_ready_o) begin
        if (~active_bank_q) begin
          byte_valid_bank1_q <= '0;
        end else begin
          byte_valid_bank0_q <= '0;
        end
      end

      // The fetch response is a registered, backpressure-capable synchronous
      // read.  Metadata publication cannot occur while validation is active.
      if (exec_req_valid_i && exec_req_ready_o) begin
        exec_rsp_valid_q <= 1'b1;
        if (!active_program_valid_q ||
            (exec_req_bank_i != active_bank_q) ||
            (exec_req_count_i == 0) ||
            (int'(exec_req_count_i) > DESC_DEPTH) ||
            (exec_req_count_i != active_desc_count_q) ||
            (int'(exec_req_index_i) >= int'(exec_req_count_i)) ||
            (int'(exec_req_index_i) >= DESC_DEPTH)) begin
          exec_rsp_raw_q          <= '0;
          exec_rsp_bounds_error_q <= 1'b1;
        end else begin
          exec_rsp_raw_q <= exec_req_bank_i ?
                            desc_bank1_mem[exec_req_index_i] :
                            desc_bank0_mem[exec_req_index_i];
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
                         (int'(commit_desc_count_i) > DESC_DEPTH)) begin
              commit_rsp_detail_q <= COMMIT_DETAIL_COUNT;
              commit_state_q      <= COMMIT_RESPONSE;
            end else if (commit_expected_model_id_i != current_model_id_i) begin
              commit_rsp_detail_q <= COMMIT_DETAIL_MODEL_ID;
              commit_state_q      <= COMMIT_RESPONSE;
            end else begin
              commit_bank_q              <= ~active_bank_q;
              commit_count_q             <= commit_desc_count_i;
              commit_check_index_q       <= '0;
              commit_program_id_q        <= commit_program_id_i;
              commit_profile_q           <= commit_profile_i;
              commit_expected_model_id_q <= commit_expected_model_id_i;
              commit_state_q             <= COMMIT_CHECK;
            end
          end
        end

        COMMIT_CHECK: begin
          if (!commit_allow_i) begin
            commit_rsp_error_q  <= 1'b1;
            commit_rsp_detail_q <= COMMIT_DETAIL_NOT_ALLOW;
            commit_state_q      <= COMMIT_RESPONSE;
          end else if ((commit_bank_q &&
                        (byte_valid_bank1_q[
                           int'(commit_check_index_q)*16 +: 16] !=
                         16'hffff)) ||
                       (!commit_bank_q &&
                        (byte_valid_bank0_q[
                           int'(commit_check_index_q)*16 +: 16] !=
                         16'hffff))) begin
            commit_rsp_error_q  <= 1'b1;
            commit_rsp_detail_q <= COMMIT_DETAIL_INCOMPLETE;
            commit_state_q      <= COMMIT_RESPONSE;
          end else if (commit_check_index_q == (commit_count_q - 1'b1)) begin
            if ((commit_bank_q &&
                 !desc_bank1_mem[commit_check_index_q].w0[7]) ||
                (!commit_bank_q &&
                 !desc_bank0_mem[commit_check_index_q].w0[7])) begin
              commit_rsp_error_q  <= 1'b1;
              commit_rsp_detail_q <= COMMIT_DETAIL_LAST;
            end else begin
              // Atomic publication point.  No active metadata changes on any
              // failure path above.
              active_program_valid_q     <= 1'b1;
              active_bank_q              <= commit_bank_q;
              active_desc_count_q        <= commit_count_q;
              active_program_id_q        <= commit_program_id_q;
              active_profile_q           <= commit_profile_q;
              active_expected_model_id_q <= commit_expected_model_id_q;
              active_generation_q        <= active_generation_q + 1'b1;
              commit_rsp_error_q         <= 1'b0;
              commit_rsp_detail_q        <= COMMIT_DETAIL_NONE;
            end
            commit_state_q <= COMMIT_RESPONSE;
          end else begin
            commit_check_index_q <= commit_check_index_q + 1'b1;
          end
        end

        COMMIT_RESPONSE: begin
          if (commit_rsp_valid_o && commit_rsp_ready_i) begin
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
