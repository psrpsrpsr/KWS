`timescale 1ns/1ps

module descriptor_store_tb;
  import kws_npu_pkg::*;

  localparam logic [3:0] DETAIL_NONE       = 4'h0;
  localparam logic [3:0] DETAIL_NOT_ALLOW  = 4'h1;
  localparam logic [3:0] DETAIL_COUNT      = 4'h2;
  localparam logic [3:0] DETAIL_INCOMPLETE = 4'h3;
  localparam logic [3:0] DETAIL_LAST       = 4'h4;
  localparam logic [3:0] DETAIL_MODEL_ID   = 4'h5;
  localparam logic [31:0] MODEL_ID          = 32'h4b57_5301;

  logic clk;
  logic rst_n;

  logic                        cfg_req_valid;
  logic                        cfg_req_ready;
  logic                        cfg_req_write;
  logic [DESC_INDEX_W-1:0]     cfg_desc_index;
  logic [1:0]                  cfg_word_index;
  logic [31:0]                 cfg_wdata;
  logic [3:0]                  cfg_wstrb;
  logic                        cfg_rsp_valid;
  logic                        cfg_rsp_ready;
  logic [31:0]                 cfg_rsp_rdata;
  logic                        cfg_rsp_error;

  logic                        staging_clear_valid;
  logic                        staging_clear_ready;

  logic                        commit_req_valid;
  logic                        commit_req_ready;
  logic                        commit_allow;
  logic [DESC_INDEX_W-1:0]     commit_desc_count;
  logic [31:0]                 commit_program_id;
  logic [7:0]                  commit_profile;
  logic [31:0]                 commit_expected_model_id;
  logic [31:0]                 current_model_id;
  logic                        commit_rsp_valid;
  logic                        commit_rsp_ready;
  logic                        commit_rsp_error;
  logic [3:0]                  commit_rsp_detail;

  logic                        active_program_valid;
  logic                        active_bank;
  logic [DESC_INDEX_W-1:0]     active_desc_count;
  logic [31:0]                 active_program_id;
  logic [7:0]                  active_profile;
  logic [31:0]                 active_expected_model_id;
  logic [31:0]                 active_generation;
  logic                        staging_bank;

  logic                        exec_req_valid;
  logic                        exec_req_ready;
  logic                        exec_req_bank;
  logic [DESC_INDEX_W-1:0]     exec_req_count;
  logic [DESC_INDEX_W-1:0]     exec_req_index;
  logic                        exec_rsp_valid;
  logic                        exec_rsp_ready;
  npu_desc_raw_t               exec_rsp_raw;
  logic                        exec_rsp_bounds_error;

  descriptor_store u_dut (
    .clk_i                      (clk),
    .rst_ni                     (rst_n),
    .cfg_req_valid_i            (cfg_req_valid),
    .cfg_req_ready_o            (cfg_req_ready),
    .cfg_req_write_i            (cfg_req_write),
    .cfg_desc_index_i           (cfg_desc_index),
    .cfg_word_index_i           (cfg_word_index),
    .cfg_wdata_i                (cfg_wdata),
    .cfg_wstrb_i                (cfg_wstrb),
    .cfg_rsp_valid_o            (cfg_rsp_valid),
    .cfg_rsp_ready_i            (cfg_rsp_ready),
    .cfg_rsp_rdata_o            (cfg_rsp_rdata),
    .cfg_rsp_error_o            (cfg_rsp_error),
    .staging_clear_valid_i      (staging_clear_valid),
    .staging_clear_ready_o      (staging_clear_ready),
    .commit_req_valid_i         (commit_req_valid),
    .commit_req_ready_o         (commit_req_ready),
    .commit_allow_i             (commit_allow),
    .commit_desc_count_i        (commit_desc_count),
    .commit_program_id_i        (commit_program_id),
    .commit_profile_i           (commit_profile),
    .commit_expected_model_id_i (commit_expected_model_id),
    .current_model_id_i         (current_model_id),
    .commit_rsp_valid_o         (commit_rsp_valid),
    .commit_rsp_ready_i         (commit_rsp_ready),
    .commit_rsp_error_o         (commit_rsp_error),
    .commit_rsp_detail_o        (commit_rsp_detail),
    .active_program_valid_o     (active_program_valid),
    .active_bank_o              (active_bank),
    .active_desc_count_o        (active_desc_count),
    .active_program_id_o        (active_program_id),
    .active_profile_o           (active_profile),
    .active_expected_model_id_o (active_expected_model_id),
    .active_generation_o        (active_generation),
    .staging_bank_o             (staging_bank),
    .exec_req_valid_i           (exec_req_valid),
    .exec_req_ready_o           (exec_req_ready),
    .exec_req_bank_i            (exec_req_bank),
    .exec_req_count_i           (exec_req_count),
    .exec_req_index_i           (exec_req_index),
    .exec_rsp_valid_o           (exec_rsp_valid),
    .exec_rsp_ready_i           (exec_rsp_ready),
    .exec_rsp_raw_o             (exec_rsp_raw),
    .exec_rsp_bounds_error_o    (exec_rsp_bounds_error)
  );

  always #5 clk = ~clk;

  function automatic npu_desc_raw_t make_descriptor(
    input logic [7:0] seed,
    input logic       last
  );
    npu_desc_raw_t value;
    begin
      value.w0 = {8'h10 + seed, 8'h20 + seed, 8'h30 + seed, seed};
      value.w0[7] = last;
      value.w1 = {8'h40 + seed, 8'h50 + seed, 8'h60 + seed, 8'h70 + seed};
      value.w2 = {8'h80 + seed, 8'h90 + seed, 8'ha0 + seed, 8'hb0 + seed};
      value.w3 = {8'hc0 + seed, 8'hd0 + seed, 8'he0 + seed, 8'hf0 + seed};
      return value;
    end
  endfunction

  function automatic logic [31:0] raw_word(
    input npu_desc_raw_t raw,
    input logic [1:0]    word_index
  );
    begin
      unique case (word_index)
        2'd0: raw_word = raw.w0;
        2'd1: raw_word = raw.w1;
        2'd2: raw_word = raw.w2;
        2'd3: raw_word = raw.w3;
        default: raw_word = '0;
      endcase
    end
  endfunction

  task automatic check(input logic condition, input string message);
    begin
      if (!condition) $fatal(1, "%s", message);
    end
  endtask

  task automatic cfg_access(
    input logic                    write_access,
    input logic [DESC_INDEX_W-1:0] index,
    input logic [1:0]              word_index,
    input logic [31:0]             write_data,
    input logic [3:0]              write_strobe,
    input logic [31:0]             expected_read_data,
    input logic                    expected_error,
    input integer                  hold_cycles,
    input string                   case_name
  );
    logic [31:0] held_data;
    integer cycle;
    begin
      @(negedge clk);
      cfg_req_write   = write_access;
      cfg_desc_index  = index;
      cfg_word_index  = word_index;
      cfg_wdata       = write_data;
      cfg_wstrb       = write_strobe;
      cfg_req_valid   = 1'b1;
      cfg_rsp_ready   = 1'b0;
      check(cfg_req_ready, {case_name, ": request not ready"});
      @(posedge clk);
      @(negedge clk);
      cfg_req_valid = 1'b0;
      check(cfg_rsp_valid, {case_name, ": missing response"});
      check(cfg_rsp_error === expected_error,
            {case_name, ": response error mismatch"});
      check(cfg_rsp_rdata === expected_read_data,
            {case_name, ": response data mismatch"});

      held_data = cfg_rsp_rdata;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        check(!cfg_req_ready && cfg_rsp_valid,
              {case_name, ": response did not apply backpressure"});
        check((cfg_rsp_rdata === held_data) &&
              (cfg_rsp_error === expected_error),
              {case_name, ": response changed under backpressure"});
        @(posedge clk);
        @(negedge clk);
      end

      cfg_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      cfg_rsp_ready = 1'b0;
      check(!cfg_rsp_valid, {case_name, ": response did not retire"});
    end
  endtask

  task automatic cfg_write_descriptor(
    input logic [DESC_INDEX_W-1:0] index,
    input npu_desc_raw_t           raw,
    input string                   case_name
  );
    integer word_index;
    begin
      for (word_index = 0; word_index < 4; word_index = word_index + 1) begin
        cfg_access(1'b1, index, word_index[1:0],
                   raw_word(raw, word_index[1:0]), 4'hf, 32'h0000_0000,
                   1'b0, 0, case_name);
      end
    end
  endtask

  task automatic clear_staging(input string case_name);
    begin
      @(negedge clk);
      staging_clear_valid = 1'b1;
      check(staging_clear_ready, {case_name, ": clear not ready"});
      @(posedge clk);
      @(negedge clk);
      staging_clear_valid = 1'b0;
    end
  endtask

  task automatic commit_program(
    input logic                    allow,
    input logic [DESC_INDEX_W-1:0] count,
    input logic [31:0]             program_id,
    input logic [7:0]              profile,
    input logic [31:0]             expected_model_id,
    input logic                    expected_error,
    input logic [3:0]              expected_detail,
    input logic                    expect_scan_block,
    input string                   case_name
  );
    integer timeout;
    logic [3:0] held_detail;
    begin
      @(negedge clk);
      commit_allow             = allow;
      commit_desc_count        = count;
      commit_program_id        = program_id;
      commit_profile           = profile;
      commit_expected_model_id = expected_model_id;
      commit_req_valid         = 1'b1;
      commit_rsp_ready         = 1'b0;
      check(commit_req_ready, {case_name, ": commit request not ready"});
      @(posedge clk);
      @(negedge clk);
      commit_req_valid = 1'b0;

      if (expect_scan_block) begin
        check(!cfg_req_ready && !exec_req_ready,
              {case_name, ": commit scan did not block store ports"});
      end

      timeout = 0;
      while (!commit_rsp_valid && (timeout < 200)) begin
        @(posedge clk);
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(commit_rsp_valid, {case_name, ": commit response timeout"});
      check(commit_rsp_error === expected_error,
            {case_name, ": commit error mismatch"});
      check(commit_rsp_detail === expected_detail,
            {case_name, ": commit detail mismatch"});

      held_detail = commit_rsp_detail;
      @(posedge clk);
      @(negedge clk);
      check(commit_rsp_valid &&
            (commit_rsp_detail === held_detail) &&
            (commit_rsp_error === expected_error),
            {case_name, ": commit response changed under backpressure"});

      commit_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      commit_rsp_ready = 1'b0;
      commit_allow     = 1'b0;
      check(!commit_rsp_valid, {case_name, ": commit response did not retire"});
    end
  endtask

  task automatic exec_read(
    input logic                    snapshot_bank,
    input logic [DESC_INDEX_W-1:0] snapshot_count,
    input logic [DESC_INDEX_W-1:0] index,
    input npu_desc_raw_t           expected_raw,
    input logic                    expected_error,
    input integer                  hold_cycles,
    input string                   case_name
  );
    npu_desc_raw_t held_raw;
    integer cycle;
    begin
      @(negedge clk);
      exec_req_bank  = snapshot_bank;
      exec_req_count = snapshot_count;
      exec_req_index = index;
      exec_req_valid = 1'b1;
      exec_rsp_ready = 1'b0;
      check(exec_req_ready, {case_name, ": exec request not ready"});
      @(posedge clk);
      @(negedge clk);
      exec_req_valid = 1'b0;
      check(exec_rsp_valid, {case_name, ": missing exec response"});
      check(exec_rsp_bounds_error === expected_error,
            {case_name, ": exec error mismatch"});
      check(exec_rsp_raw === expected_raw,
            {case_name, ": exec descriptor mismatch"});

      held_raw = exec_rsp_raw;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        check(!exec_req_ready && exec_rsp_valid,
              {case_name, ": exec response did not backpressure requests"});
        check((exec_rsp_raw === held_raw) &&
              (exec_rsp_bounds_error === expected_error),
              {case_name, ": exec response changed under backpressure"});
        @(posedge clk);
        @(negedge clk);
      end

      exec_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      exec_rsp_ready = 1'b0;
      check(!exec_rsp_valid, {case_name, ": exec response did not retire"});
    end
  endtask

  initial begin : p_test
    npu_desc_raw_t first_desc;
    npu_desc_raw_t final_desc;
    npu_desc_raw_t replacement_desc;
    npu_desc_raw_t zero_desc;
    logic [31:0] final_w0_without_last;

    clk                      = 1'b0;
    rst_n                    = 1'b0;
    cfg_req_valid            = 1'b0;
    cfg_req_write            = 1'b0;
    cfg_desc_index           = '0;
    cfg_word_index           = '0;
    cfg_wdata                = '0;
    cfg_wstrb                = '0;
    cfg_rsp_ready            = 1'b0;
    staging_clear_valid      = 1'b0;
    commit_req_valid         = 1'b0;
    commit_allow             = 1'b0;
    commit_desc_count        = '0;
    commit_program_id        = '0;
    commit_profile           = '0;
    commit_expected_model_id = '0;
    current_model_id         = MODEL_ID;
    commit_rsp_ready         = 1'b0;
    exec_req_valid           = 1'b0;
    exec_req_bank            = 1'b0;
    exec_req_count           = '0;
    exec_req_index           = '0;
    exec_rsp_ready           = 1'b0;
    zero_desc                = '0;

    first_desc       = make_descriptor(8'h01, 1'b0);
    final_desc       = make_descriptor(8'h02, 1'b1);
    replacement_desc = make_descriptor(8'h33, 1'b1);

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;
    @(posedge clk);
    @(negedge clk);

    check(!active_program_valid && !active_bank &&
          (active_desc_count == 0) && (active_generation == 0) &&
          staging_bank,
          "reset did not produce invalid bank0 active / bank1 staging");
    exec_read(1'b0, 0, 0, zero_desc, 1'b1, 1,
              "no-active-program fetch");

    cfg_access(1'b0, 7'd96, 2'd0, '0, '0, '0, 1'b1, 1,
               "configuration bounds error");
    clear_staging("initial staging clear");

    cfg_write_descriptor(0, first_desc, "write first descriptor");
    // Write only byte zero of the final W0.  The last bit is present, but the
    // entry is not complete until the other three bytes are strobed.
    cfg_access(1'b1, 1, 2'd0, final_desc.w0, 4'b0001, '0, 1'b0, 0,
               "partial final W0");
    cfg_access(1'b1, 1, 2'd1, final_desc.w1, 4'hf, '0, 1'b0, 0,
               "final W1");
    cfg_access(1'b1, 1, 2'd2, final_desc.w2, 4'hf, '0, 1'b0, 0,
               "final W2");
    cfg_access(1'b1, 1, 2'd3, final_desc.w3, 4'hf, '0, 1'b0, 0,
               "final W3");

    commit_program(1'b1, 2, 32'h1000_0001, 8'h11, MODEL_ID,
                   1'b1, DETAIL_INCOMPLETE, 1'b1,
                   "incomplete byte commit");
    check(!active_program_valid && !active_bank &&
          (active_generation == 0),
          "incomplete commit changed active metadata");

    cfg_access(1'b1, 1, 2'd0, final_desc.w0, 4'b1110, '0, 1'b0, 0,
               "complete final W0 bytes");
    cfg_access(1'b0, 1, 2'd0, '0, '0, final_desc.w0, 1'b0, 1,
               "read back merged final W0");

    commit_program(1'b0, 2, 32'h1000_0001, 8'h11, MODEL_ID,
                   1'b1, DETAIL_NOT_ALLOW, 1'b0,
                   "commit allow rejection");
    commit_program(1'b1, 0, 32'h1000_0001, 8'h11, MODEL_ID,
                   1'b1, DETAIL_COUNT, 1'b0, "zero count rejection");
    commit_program(1'b1, 7'd97, 32'h1000_0001, 8'h11, MODEL_ID,
                   1'b1, DETAIL_COUNT, 1'b0, "large count rejection");
    commit_program(1'b1, 2, 32'h1000_0001, 8'h11, 32'hdead_beef,
                   1'b1, DETAIL_MODEL_ID, 1'b0,
                   "model ID rejection");

    final_w0_without_last = final_desc.w0;
    final_w0_without_last[7] = 1'b0;
    cfg_access(1'b1, 1, 2'd0, final_w0_without_last, 4'hf, '0, 1'b0, 0,
               "clear final last bit");
    commit_program(1'b1, 2, 32'h1000_0001, 8'h11, MODEL_ID,
                   1'b1, DETAIL_LAST, 1'b1, "missing final last bit");
    check(!active_program_valid && !active_bank &&
          (active_generation == 0),
          "last-bit failure changed active metadata");

    cfg_access(1'b1, 1, 2'd0, final_desc.w0, 4'hf, '0, 1'b0, 0,
               "restore final last bit");
    commit_program(1'b1, 2, 32'h1000_0001, 8'h11, MODEL_ID,
                   1'b0, DETAIL_NONE, 1'b1, "first successful commit");
    check(active_program_valid && active_bank &&
          (active_desc_count == 2) &&
          (active_program_id == 32'h1000_0001) &&
          (active_profile == 8'h11) &&
          (active_expected_model_id == MODEL_ID) &&
          (active_generation == 1) && !staging_bank,
          "first commit metadata mismatch");

    exec_read(1'b1, 2, 0, first_desc, 1'b0, 2,
              "active descriptor zero");
    exec_read(1'b1, 2, 1, final_desc, 1'b0, 0,
              "active descriptor one");
    exec_read(1'b1, 2, 2, zero_desc, 1'b1, 0,
              "active count bounds");
    exec_read(1'b0, 2, 0, zero_desc, 1'b1, 0,
              "stale snapshot bank rejection");
    exec_read(1'b1, 1, 0, zero_desc, 1'b1, 0,
              "stale snapshot count rejection");

    // Bank0 is now staging.  Reprogramming it concurrently with an active
    // fetch must not modify bank1, which remains the executing program.
    clear_staging("second staging clear");
    fork
      cfg_access(1'b1, 0, 2'd0, replacement_desc.w0, 4'hf, '0, 1'b0, 1,
                 "concurrent staging write");
      exec_read(1'b1, 2, 0, first_desc, 1'b0, 1,
                "concurrent active fetch");
    join
    cfg_access(1'b1, 0, 2'd1, replacement_desc.w1, 4'hf, '0, 1'b0, 0,
               "replacement W1");
    cfg_access(1'b1, 0, 2'd2, replacement_desc.w2, 4'hf, '0, 1'b0, 0,
               "replacement W2");
    cfg_access(1'b1, 0, 2'd3, replacement_desc.w3, 4'hf, '0, 1'b0, 0,
               "replacement W3");
    exec_read(1'b1, 2, 0, first_desc, 1'b0, 0,
              "staging writes cannot modify active bank");

    commit_program(1'b1, 1, 32'h2000_0002, 8'h22, MODEL_ID,
                   1'b0, DETAIL_NONE, 1'b1, "second successful commit");
    check(active_program_valid && !active_bank &&
          (active_desc_count == 1) &&
          (active_program_id == 32'h2000_0002) &&
          (active_profile == 8'h22) &&
          (active_generation == 2) && staging_bank,
          "second commit metadata mismatch");
    exec_read(1'b0, 1, 0, replacement_desc, 1'b0, 1,
              "replacement program fetch");

    // A failed update after a valid program must leave the active program and
    // every piece of published metadata unchanged.
    clear_staging("failed update staging clear");
    cfg_access(1'b1, 0, 2'd0, final_desc.w0, 4'hf, '0, 1'b0, 0,
               "failed update partial descriptor");
    commit_program(1'b1, 1, 32'h3000_0003, 8'h33, MODEL_ID,
                   1'b1, DETAIL_INCOMPLETE, 1'b1,
                   "failed update atomicity");
    check(active_program_valid && !active_bank &&
          (active_desc_count == 1) &&
          (active_program_id == 32'h2000_0002) &&
          (active_profile == 8'h22) &&
          (active_generation == 2),
          "failed update changed active metadata");
    exec_read(1'b0, 1, 0, replacement_desc, 1'b0, 0,
              "failed update preserved active descriptor");

    $display("descriptor_store_tb PASS");
    $finish;
  end

endmodule
