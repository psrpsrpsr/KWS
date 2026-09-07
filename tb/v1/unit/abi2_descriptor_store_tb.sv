`timescale 1ns/1ps

module abi2_descriptor_store_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam logic [3:0] DETAIL_NONE       = 4'h0;
  localparam logic [3:0] DETAIL_NOT_ALLOW  = 4'h1;
  localparam logic [3:0] DETAIL_COUNT      = 4'h2;
  localparam logic [3:0] DETAIL_INCOMPLETE = 4'h3;
  localparam logic [3:0] DETAIL_LAST       = 4'h4;
  localparam logic [3:0] DETAIL_MODEL_ID   = 4'h5;
  localparam logic [3:0] DETAIL_PROFILE    = 4'h6;
  localparam logic [31:0] MODEL_ID         = 32'h4b57_5302;
  localparam logic [7:0]  PROFILE          =
      NUMERIC_PROFILE_W8A8_SYM_RNE;

  logic clk;
  logic rst_n;
  logic flush;

  logic             cfg_req_valid;
  logic             cfg_req_ready;
  logic             cfg_req_write;
  abi2_desc_index_t cfg_desc_index;
  logic [1:0]       cfg_word_index;
  logic [31:0]      cfg_wdata;
  logic [3:0]       cfg_wstrb;
  logic             cfg_rsp_valid;
  logic             cfg_rsp_ready;
  logic [31:0]      cfg_rsp_rdata;
  logic             cfg_rsp_error;

  logic staging_clear_valid;
  logic staging_clear_ready;

  logic             commit_req_valid;
  logic             commit_req_ready;
  logic             commit_allow;
  abi2_desc_index_t commit_desc_count;
  logic [31:0]      commit_program_id;
  logic [31:0]      commit_model_id;
  logic [7:0]       commit_profile;
  logic [31:0]      current_model_id;
  logic [7:0]       current_profile;
  logic             commit_rsp_valid;
  logic             commit_rsp_ready;
  logic             commit_rsp_error;
  logic [3:0]       commit_rsp_detail;

  logic             active_program_valid;
  logic             active_bank;
  abi2_desc_index_t active_desc_count;
  logic [31:0]      active_program_id;
  logic [31:0]      active_model_id;
  logic [7:0]       active_profile;
  logic [31:0]      active_generation;
  logic             staging_bank;

  logic                  exec_req_valid;
  logic                  exec_req_ready;
  logic                  exec_req_bank;
  abi2_desc_index_t      exec_req_count;
  abi2_desc_index_t      exec_req_index;
  logic                  exec_rsp_valid;
  logic                  exec_rsp_ready;
  abi2_descriptor_raw_t  exec_rsp_raw;
  logic                  exec_rsp_bounds_error;

  abi2_descriptor_store dut (
    .clk_i(clk),
    .rst_ni(rst_n),
    .flush_i(flush),
    .cfg_req_valid_i(cfg_req_valid),
    .cfg_req_ready_o(cfg_req_ready),
    .cfg_req_write_i(cfg_req_write),
    .cfg_desc_index_i(cfg_desc_index),
    .cfg_word_index_i(cfg_word_index),
    .cfg_wdata_i(cfg_wdata),
    .cfg_wstrb_i(cfg_wstrb),
    .cfg_rsp_valid_o(cfg_rsp_valid),
    .cfg_rsp_ready_i(cfg_rsp_ready),
    .cfg_rsp_rdata_o(cfg_rsp_rdata),
    .cfg_rsp_error_o(cfg_rsp_error),
    .staging_clear_valid_i(staging_clear_valid),
    .staging_clear_ready_o(staging_clear_ready),
    .commit_req_valid_i(commit_req_valid),
    .commit_req_ready_o(commit_req_ready),
    .commit_allow_i(commit_allow),
    .commit_desc_count_i(commit_desc_count),
    .commit_program_id_i(commit_program_id),
    .commit_model_id_i(commit_model_id),
    .commit_profile_i(commit_profile),
    .current_model_id_i(current_model_id),
    .current_profile_i(current_profile),
    .commit_rsp_valid_o(commit_rsp_valid),
    .commit_rsp_ready_i(commit_rsp_ready),
    .commit_rsp_error_o(commit_rsp_error),
    .commit_rsp_detail_o(commit_rsp_detail),
    .active_program_valid_o(active_program_valid),
    .active_bank_o(active_bank),
    .active_desc_count_o(active_desc_count),
    .active_program_id_o(active_program_id),
    .active_model_id_o(active_model_id),
    .active_profile_o(active_profile),
    .active_generation_o(active_generation),
    .staging_bank_o(staging_bank),
    .exec_req_valid_i(exec_req_valid),
    .exec_req_ready_o(exec_req_ready),
    .exec_req_bank_i(exec_req_bank),
    .exec_req_count_i(exec_req_count),
    .exec_req_index_i(exec_req_index),
    .exec_rsp_valid_o(exec_rsp_valid),
    .exec_rsp_ready_i(exec_rsp_ready),
    .exec_rsp_raw_o(exec_rsp_raw),
    .exec_rsp_bounds_error_o(exec_rsp_bounds_error)
  );

  always #5 clk = ~clk;

  function automatic abi2_descriptor_raw_t make_descriptor(
    input logic [7:0] seed,
    input logic       last
  );
    abi2_descriptor_raw_t value;
    begin
      value.w0 = {8'h10 + seed, 8'h20 + seed, 8'h30 + seed, seed};
      value.w0[DESC_LAST_SHIFT] = last;
      value.w1 = {8'h40 + seed, 8'h50 + seed, 8'h60 + seed,
                  8'h70 + seed};
      value.w2 = {8'h80 + seed, 8'h90 + seed, 8'ha0 + seed,
                  8'hb0 + seed};
      value.w3 = {8'hc0 + seed, 8'hd0 + seed, 8'he0 + seed,
                  8'hf0 + seed};
      return value;
    end
  endfunction

  function automatic logic [31:0] raw_word(
    input abi2_descriptor_raw_t raw,
    input logic [1:0]           word_index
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
    if (condition !== 1'b1) begin
      $fatal(1, "%s", message);
    end
  endtask

  task automatic cfg_access(
    input logic                  write_access,
    input abi2_desc_index_t      index,
    input logic [1:0]            word_index,
    input logic [31:0]           write_data,
    input logic [3:0]            write_strobe,
    input logic [31:0]           expected_read_data,
    input logic                  expected_error,
    input int unsigned           hold_cycles,
    input string                 case_name
  );
    logic [31:0] held_data;
    logic held_error;
    begin
      @(negedge clk);
      cfg_req_write  = write_access;
      cfg_desc_index = index;
      cfg_word_index = word_index;
      cfg_wdata      = write_data;
      cfg_wstrb      = write_strobe;
      cfg_req_valid  = 1'b1;
      cfg_rsp_ready  = 1'b0;
      check(cfg_req_ready, {case_name, ": cfg request not ready"});
      @(posedge clk);
      #1;
      cfg_req_valid = 1'b0;
      check(cfg_rsp_valid, {case_name, ": missing cfg response"});
      check(cfg_rsp_error === expected_error,
            {case_name, ": cfg error mismatch"});
      check(cfg_rsp_rdata === expected_read_data,
            {case_name, ": cfg read data mismatch"});
      held_data  = cfg_rsp_rdata;
      held_error = cfg_rsp_error;
      repeat (hold_cycles) begin
        @(negedge clk);
        check(!cfg_req_ready && cfg_rsp_valid,
              {case_name, ": cfg backpressure missing"});
        check((cfg_rsp_rdata === held_data) &&
              (cfg_rsp_error === held_error),
              {case_name, ": cfg response changed while stalled"});
      end
      @(negedge clk);
      cfg_rsp_ready = 1'b1;
      @(posedge clk);
      #1;
      cfg_rsp_ready = 1'b0;
      check(!cfg_rsp_valid, {case_name, ": cfg response did not retire"});
    end
  endtask

  task automatic write_descriptor(
    input abi2_desc_index_t      index,
    input abi2_descriptor_raw_t  raw,
    input string                 case_name
  );
    begin
      for (int unsigned word_index = 0; word_index < 4;
           word_index = word_index + 1) begin
        cfg_access(1'b1, index, word_index[1:0],
                   raw_word(raw, word_index[1:0]), 4'hf, '0, 1'b0, 0,
                   case_name);
      end
    end
  endtask

  task automatic clear_staging(input string case_name);
    begin
      @(negedge clk);
      staging_clear_valid = 1'b1;
      check(staging_clear_ready, {case_name, ": CLEAR not ready"});
      @(posedge clk);
      #1;
      staging_clear_valid = 1'b0;
    end
  endtask

  task automatic commit_program(
    input logic             allow,
    input abi2_desc_index_t count,
    input logic [31:0]      program_id,
    input logic [31:0]      model_id,
    input logic [7:0]       profile,
    input logic             expected_error,
    input logic [3:0]       expected_detail,
    input int unsigned      hold_cycles,
    input string            case_name
  );
    int unsigned timeout;
    begin
      @(negedge clk);
      commit_allow      = allow;
      commit_desc_count = count;
      commit_program_id = program_id;
      commit_model_id   = model_id;
      commit_profile    = profile;
      commit_req_valid  = 1'b1;
      commit_rsp_ready  = 1'b0;
      check(commit_req_ready, {case_name, ": COMMIT request not ready"});
      @(posedge clk);
      #1;
      commit_req_valid = 1'b0;

      timeout = 0;
      while (!commit_rsp_valid && (timeout < 150)) begin
        @(posedge clk);
        #1;
        timeout = timeout + 1;
      end
      check(commit_rsp_valid, {case_name, ": COMMIT response timeout"});
      check(commit_rsp_error === expected_error,
            {case_name, ": COMMIT error mismatch"});
      check(commit_rsp_detail === expected_detail,
            {case_name, ": COMMIT detail mismatch"});
      repeat (hold_cycles) begin
        @(posedge clk);
        #1;
        check(commit_rsp_valid &&
              (commit_rsp_error === expected_error) &&
              (commit_rsp_detail === expected_detail),
              {case_name, ": COMMIT response changed while stalled"});
      end
      @(negedge clk);
      commit_rsp_ready = 1'b1;
      @(posedge clk);
      #1;
      commit_rsp_ready = 1'b0;
      commit_allow     = 1'b0;
      check(!commit_rsp_valid,
            {case_name, ": COMMIT response did not retire"});
    end
  endtask

  task automatic exec_read(
    input logic                  snapshot_bank,
    input abi2_desc_index_t      snapshot_count,
    input abi2_desc_index_t      index,
    input abi2_descriptor_raw_t  expected_raw,
    input logic                  expected_error,
    input int unsigned           hold_cycles,
    input string                 case_name
  );
    abi2_descriptor_raw_t held_raw;
    logic held_error;
    begin
      @(negedge clk);
      exec_req_bank  = snapshot_bank;
      exec_req_count = snapshot_count;
      exec_req_index = index;
      exec_req_valid = 1'b1;
      exec_rsp_ready = 1'b0;
      check(exec_req_ready, {case_name, ": exec request not ready"});
      @(posedge clk);
      #1;
      exec_req_valid = 1'b0;
      check(exec_rsp_valid, {case_name, ": missing exec response"});
      check(exec_rsp_bounds_error === expected_error,
            {case_name, ": exec error mismatch"});
      check(exec_rsp_raw === expected_raw,
            {case_name, ": exec data mismatch"});
      held_raw   = exec_rsp_raw;
      held_error = exec_rsp_bounds_error;
      repeat (hold_cycles) begin
        @(negedge clk);
        check(!exec_req_ready && exec_rsp_valid,
              {case_name, ": exec backpressure missing"});
        check((exec_rsp_raw === held_raw) &&
              (exec_rsp_bounds_error === held_error),
              {case_name, ": exec response changed while stalled"});
      end
      @(negedge clk);
      exec_rsp_ready = 1'b1;
      @(posedge clk);
      #1;
      exec_rsp_ready = 1'b0;
      check(!exec_rsp_valid,
            {case_name, ": exec response did not retire"});
    end
  endtask

  task automatic check_active(
    input logic             expected_valid,
    input logic             expected_bank,
    input abi2_desc_index_t expected_count,
    input logic [31:0]      expected_program,
    input logic [31:0]      expected_model,
    input logic [7:0]       expected_profile,
    input logic [31:0]      expected_generation,
    input string            case_name
  );
    check((active_program_valid === expected_valid) &&
          (active_bank === expected_bank) &&
          (active_desc_count === expected_count) &&
          (active_program_id === expected_program) &&
          (active_model_id === expected_model) &&
          (active_profile === expected_profile) &&
          (active_generation === expected_generation) &&
          (staging_bank === ~expected_bank),
          {case_name, ": active metadata mismatch"});
  endtask

  initial begin : p_test
    abi2_descriptor_raw_t desc0;
    abi2_descriptor_raw_t desc1;
    abi2_descriptor_raw_t replacement;
    abi2_descriptor_raw_t endpoint_desc;
    abi2_descriptor_raw_t zero_desc;
    logic [31:0] modified_w2;

    clk                   = 1'b0;
    rst_n                 = 1'b0;
    flush                 = 1'b0;
    cfg_req_valid         = 1'b0;
    cfg_req_write         = 1'b0;
    cfg_desc_index        = '0;
    cfg_word_index        = '0;
    cfg_wdata             = '0;
    cfg_wstrb             = '0;
    cfg_rsp_ready         = 1'b0;
    staging_clear_valid   = 1'b0;
    commit_req_valid      = 1'b0;
    commit_allow          = 1'b0;
    commit_desc_count     = '0;
    commit_program_id     = '0;
    commit_model_id       = '0;
    commit_profile        = '0;
    current_model_id      = MODEL_ID;
    current_profile       = PROFILE;
    commit_rsp_ready      = 1'b0;
    exec_req_valid        = 1'b0;
    exec_req_bank         = 1'b0;
    exec_req_count        = '0;
    exec_req_index        = '0;
    exec_rsp_ready        = 1'b0;
    zero_desc             = '0;
    desc0                 = make_descriptor(8'h01, 1'b0);
    desc1                 = make_descriptor(8'h02, 1'b1);
    replacement           = make_descriptor(8'h33, 1'b1);
    endpoint_desc         = make_descriptor(8'h5f, 1'b1);

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;
    @(posedge clk);
    #1;

    check_active(1'b0, 1'b0, '0, '0, '0, '0, '0, "reset");
    exec_read(1'b0, '0, '0, zero_desc, 1'b1, 1,
              "fetch without active program");
    cfg_access(1'b0, abi2_desc_index_t'(DESCRIPTOR_COUNT_MAX), 2'd0,
               '0, '0, '0, 1'b1, 1, "cfg index 96 rejection");

    clear_staging("first CLEAR");
    write_descriptor(0, desc0, "first descriptor");
    cfg_access(1'b1, 1, 2'd0, desc1.w0, 4'b0001, '0, 1'b0, 0,
               "partial descriptor byte");
    cfg_access(1'b1, 1, 2'd1, desc1.w1, 4'hf, '0, 1'b0, 0,
               "partial descriptor W1");
    cfg_access(1'b1, 1, 2'd2, desc1.w2, 4'hf, '0, 1'b0, 0,
               "partial descriptor W2");
    cfg_access(1'b1, 1, 2'd3, desc1.w3, 4'hf, '0, 1'b0, 0,
               "partial descriptor W3");
    commit_program(1'b1, 2, 32'h1000_0001, MODEL_ID, PROFILE,
                   1'b1, DETAIL_INCOMPLETE, 1,
                   "incomplete descriptor rejection");
    check_active(1'b0, 1'b0, '0, '0, '0, '0, '0,
                 "incomplete COMMIT atomicity");

    cfg_access(1'b1, 1, 2'd0, desc1.w0, 4'b1110, '0, 1'b0, 0,
               "complete descriptor bytes");
    cfg_access(1'b0, 1, 2'd0, '0, '0, desc1.w0, 1'b0, 2,
               "partial-strobe merge readback");
    commit_program(1'b0, 2, 32'h1000_0001, MODEL_ID, PROFILE,
                   1'b1, DETAIL_NOT_ALLOW, 1,
                   "busy COMMIT rejection");
    commit_program(1'b1, 0, 32'h1000_0001, MODEL_ID, PROFILE,
                   1'b1, DETAIL_COUNT, 0, "zero count rejection");
    commit_program(1'b1, abi2_desc_index_t'(DESCRIPTOR_COUNT_MAX + 1),
                   32'h1000_0001, MODEL_ID, PROFILE,
                   1'b1, DETAIL_COUNT, 0, "count 97 rejection");
    commit_program(1'b1, 2, 32'h1000_0001, 32'hdead_beef, PROFILE,
                   1'b1, DETAIL_MODEL_ID, 0, "model mismatch rejection");
    commit_program(1'b1, 2, 32'h1000_0001, MODEL_ID, 8'h01,
                   1'b1, DETAIL_PROFILE, 0, "profile mismatch rejection");

    // LAST is exclusive: an early LAST is rejected even when the final entry
    // also carries LAST.
    cfg_access(1'b1, 0, 2'd0,
               desc0.w0 | DESC_LAST_MASK, 4'hf, '0, 1'b0, 0,
               "insert premature LAST");
    commit_program(1'b1, 2, 32'h1000_0001, MODEL_ID, PROFILE,
                   1'b1, DETAIL_LAST, 0, "premature LAST rejection");
    cfg_access(1'b1, 0, 2'd0, desc0.w0, 4'hf, '0, 1'b0, 0,
               "remove premature LAST");
    cfg_access(1'b1, 1, 2'd0,
               desc1.w0 & ~DESC_LAST_MASK, 4'hf, '0, 1'b0, 0,
               "remove terminal LAST");
    commit_program(1'b1, 2, 32'h1000_0001, MODEL_ID, PROFILE,
                   1'b1, DETAIL_LAST, 0, "missing terminal LAST rejection");
    cfg_access(1'b1, 1, 2'd0, desc1.w0, 4'hf, '0, 1'b0, 0,
               "restore terminal LAST");

    commit_program(1'b1, 2, 32'h1000_0001, MODEL_ID, PROFILE,
                   1'b0, DETAIL_NONE, 2, "first successful COMMIT");
    check_active(1'b1, 1'b1, 2, 32'h1000_0001, MODEL_ID, PROFILE,
                 32'd1, "first publication");
    exec_read(1'b1, 2, 0, desc0, 1'b0, 2, "active descriptor zero");
    exec_read(1'b1, 2, 1, desc1, 1'b0, 0, "active descriptor one");
    exec_read(1'b1, 2, 2, zero_desc, 1'b1, 0,
              "exec index equals count");
    exec_read(1'b0, 2, 0, zero_desc, 1'b1, 0,
              "stale bank snapshot");
    exec_read(1'b1, 1, 0, zero_desc, 1'b1, 0,
              "stale count snapshot");

    // Rewrite inactive bank while the active program is being fetched.  A
    // low commit_allow models BUSY but must not block staging traffic.
    clear_staging("second CLEAR");
    commit_allow = 1'b0;
    fork
      cfg_access(1'b1, 0, 2'd0, replacement.w0, 4'hf, '0, 1'b0, 1,
                 "BUSY staging rewrite");
      exec_read(1'b1, 2, 0, desc0, 1'b0, 1,
                "active fetch during staging rewrite");
    join
    cfg_access(1'b1, 0, 2'd1, replacement.w1, 4'hf, '0, 1'b0, 0,
               "replacement W1");
    cfg_access(1'b1, 0, 2'd2, replacement.w2, 4'hf, '0, 1'b0, 0,
               "replacement W2");
    cfg_access(1'b1, 0, 2'd3, replacement.w3, 4'hf, '0, 1'b0, 0,
               "replacement W3");
    exec_read(1'b1, 2, 0, desc0, 1'b0, 0,
              "staging did not tear active program");

    // A cfg response held by backpressure is transient and is cancelled by
    // flush, while the accepted write itself remains in staging storage.
    modified_w2 = replacement.w2 ^ 32'h00aa_0055;
    @(negedge clk);
    cfg_req_write  = 1'b1;
    cfg_desc_index = 0;
    cfg_word_index = 2;
    cfg_wdata      = modified_w2;
    cfg_wstrb      = 4'hf;
    cfg_req_valid  = 1'b1;
    cfg_rsp_ready  = 1'b0;
    check(cfg_req_ready, "cfg-flush request not ready");
    @(posedge clk);
    #1;
    cfg_req_valid = 1'b0;
    check(cfg_rsp_valid, "cfg-flush response missing");
    flush = 1'b1;
    @(posedge clk);
    #1;
    flush = 1'b0;
    check(!cfg_rsp_valid, "flush did not cancel cfg response");
    cfg_access(1'b0, 0, 2'd2, '0, '0, modified_w2, 1'b0, 0,
               "flush preserved staging write");
    replacement.w2 = modified_w2;

    // Likewise, flushing a held fetch response cannot damage active storage.
    @(negedge clk);
    exec_req_bank  = 1'b1;
    exec_req_count = 2;
    exec_req_index = 1;
    exec_req_valid = 1'b1;
    exec_rsp_ready = 1'b0;
    check(exec_req_ready, "exec-flush request not ready");
    @(posedge clk);
    #1;
    exec_req_valid = 1'b0;
    check(exec_rsp_valid, "exec-flush response missing");
    flush = 1'b1;
    @(posedge clk);
    #1;
    flush = 1'b0;
    check(!exec_rsp_valid, "flush did not cancel exec response");
    exec_read(1'b1, 2, 1, desc1, 1'b0, 0,
              "flush preserved active descriptor");

    // Flush during validation aborts publication, but does not invalidate the
    // fully staged bank.  The same request succeeds when retried.
    @(negedge clk);
    commit_allow      = 1'b1;
    commit_desc_count = 1;
    commit_program_id = 32'h2000_0002;
    commit_model_id   = MODEL_ID;
    commit_profile    = PROFILE;
    commit_req_valid  = 1'b1;
    check(commit_req_ready, "commit-flush request not ready");
    @(posedge clk);
    #1;
    commit_req_valid = 1'b0;
    flush = 1'b1;
    @(posedge clk);
    #1;
    flush = 1'b0;
    commit_allow = 1'b0;
    check(!commit_rsp_valid, "flush did not abort COMMIT validation");
    check_active(1'b1, 1'b1, 2, 32'h1000_0001, MODEL_ID, PROFILE,
                 32'd1, "flush-aborted COMMIT atomicity");
    commit_program(1'b1, 1, 32'h2000_0002, MODEL_ID, PROFILE,
                   1'b0, DETAIL_NONE, 1, "second successful COMMIT");
    check_active(1'b1, 1'b0, 1, 32'h2000_0002, MODEL_ID, PROFILE,
                 32'd2, "second publication");
    exec_read(1'b0, 1, 0, replacement, 1'b0, 0,
              "replacement active descriptor");

    // Failure after a valid publication must leave every active field and
    // descriptor unchanged.
    clear_staging("failed-update CLEAR");
    cfg_access(1'b1, 0, 2'd0, desc1.w0, 4'hf, '0, 1'b0, 0,
               "failed-update partial write");
    commit_program(1'b1, 1, 32'h3000_0003, MODEL_ID, PROFILE,
                   1'b1, DETAIL_INCOMPLETE, 1,
                   "failed update does not switch");
    check_active(1'b1, 1'b0, 1, 32'h2000_0002, MODEL_ID, PROFILE,
                 32'd2, "failed-update atomicity");
    exec_read(1'b0, 1, 0, replacement, 1'b0, 0,
              "failed update preserved active data");

    // Legal maximum count and the final physical entry (index 95).
    clear_staging("maximum-count CLEAR");
    for (int unsigned descriptor = 0;
         descriptor < DESCRIPTOR_COUNT_MAX;
         descriptor = descriptor + 1) begin
      endpoint_desc = make_descriptor(descriptor[7:0],
                                      descriptor ==
                                      (DESCRIPTOR_COUNT_MAX - 1));
      write_descriptor(abi2_desc_index_t'(descriptor), endpoint_desc,
                       "maximum-count descriptor load");
    end
    commit_program(1'b1, abi2_desc_index_t'(DESCRIPTOR_COUNT_MAX),
                   32'h6000_0060, MODEL_ID, PROFILE,
                   1'b0, DETAIL_NONE, 1, "maximum-count COMMIT");
    check_active(1'b1, 1'b1,
                 abi2_desc_index_t'(DESCRIPTOR_COUNT_MAX),
                 32'h6000_0060, MODEL_ID, PROFILE, 32'd3,
                 "maximum-count publication");
    endpoint_desc = make_descriptor(8'd95, 1'b1);
    exec_read(1'b1, abi2_desc_index_t'(DESCRIPTOR_COUNT_MAX), 7'd95,
              endpoint_desc, 1'b0, 1, "physical endpoint fetch");

    // Response replacement: consume index94 and accept index95 on the same
    // edge.  The valid flag remains asserted and payload changes atomically.
    @(negedge clk);
    exec_req_bank  = 1'b1;
    exec_req_count = abi2_desc_index_t'(DESCRIPTOR_COUNT_MAX);
    exec_req_index = 7'd94;
    exec_req_valid = 1'b1;
    exec_rsp_ready = 1'b0;
    check(exec_req_ready, "replacement first request not ready");
    @(posedge clk);
    #1;
    exec_req_valid = 1'b0;
    check(exec_rsp_valid &&
          (exec_rsp_raw === make_descriptor(8'd94, 1'b0)),
          "replacement first response mismatch");
    @(negedge clk);
    exec_rsp_ready = 1'b1;
    exec_req_index = 7'd95;
    exec_req_valid = 1'b1;
    #1;
    check(exec_req_ready, "replacement second request not ready");
    @(posedge clk);
    #1;
    exec_req_valid = 1'b0;
    exec_rsp_ready = 1'b0;
    check(exec_rsp_valid && !exec_rsp_bounds_error &&
          (exec_rsp_raw === make_descriptor(8'd95, 1'b1)),
          "response replacement failed");
    @(negedge clk);
    exec_rsp_ready = 1'b1;
    @(posedge clk);
    #1;
    exec_rsp_ready = 1'b0;
    check(!exec_rsp_valid, "replacement response did not retire");

    $display("abi2_descriptor_store_tb PASS");
    $finish;
  end

endmodule
