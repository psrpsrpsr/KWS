`timescale 1ns/1ps

`default_nettype none

module npu_cfg_core_tb;
  import kws_npu_pkg::*;

  localparam int unsigned ADDR_W = 12;

  logic clk_i;
  logic rst_ni;

  logic                  cfg_req_valid_i;
  logic                  cfg_req_ready_o;
  logic                  cfg_req_write_i;
  logic [ADDR_W-1:0]     cfg_req_addr_i;
  logic [31:0]           cfg_req_wdata_i;
  logic [3:0]            cfg_req_wstrb_i;
  logic                  cfg_rsp_valid_o;
  logic                  cfg_rsp_ready_i;
  logic [31:0]           cfg_rsp_rdata_o;
  logic                  cfg_rsp_error_o;

  logic                  desc_cfg_req_valid_o;
  logic                  desc_cfg_req_ready_i;
  logic                  desc_cfg_req_write_o;
  logic [ADDR_W-1:0]     desc_cfg_req_addr_o;
  logic [31:0]           desc_cfg_req_wdata_o;
  logic [3:0]            desc_cfg_req_wstrb_o;
  logic                  desc_cfg_rsp_valid_i;
  logic                  desc_cfg_rsp_ready_o;
  logic [31:0]           desc_cfg_rsp_rdata_i;
  logic                  desc_cfg_rsp_error_i;

  logic                  model_valid_i;
  logic [31:0]           model_id_i;
  logic [7:0]            model_profile_i;
  logic                  active_program_valid_i;
  logic                  active_program_compatible_i;
  logic                  active_desc_bank_i;
  logic [6:0]            active_desc_count_i;
  logic [31:0]           active_generation_i;
  logic [31:0]           active_program_id_i;

  logic                  busy_i;
  logic                  aborting_i;
  logic                  fatal_i;
  logic                  completion_valid_i;
  logic                  completion_error_i;
  logic                  error_event_valid_i;
  npu_error_event_t      error_event_i;

  logic [31:0]           total_cycles_i;
  logic [31:0]           op_cycles_i;
  logic [31:0]           stall_cycles_i;
  logic [6:0]            desc_index_i;
  logic [31:0]           dma_cycles_i;
  logic [31:0]           nfu_cycles_i;
  logic [31:0]           cim_cycles_i;
  logic [31:0]           postop_cycles_i;
  logic [31:0]           debug_status_i;

  logic                  start_pulse_o;
  logic                  abort_pulse_o;
  logic                  status_clear_pulse_o;
  job_cfg_t              job_cfg_o;
  logic                  irq_o;
  logic                  irq_enable_o;
  logic                  irq_pending_o;
  logic [1:0]            debug_ctrl_o;
  logic                  done_sticky_o;
  logic                  error_sticky_o;
  npu_error_event_t      error_event_sticky_o;

  // Minimal protocol-neutral descriptor slave.  The response knobs are set
  // before each request so the test can independently exercise forwarding,
  // request backpressure, delayed responses and error propagation.
  logic                  dummy_ready_enable;
  logic [31:0]           dummy_next_rdata;
  logic                  dummy_next_error;
  integer                dummy_next_delay;
  logic                  dummy_pending_q;
  integer                dummy_delay_q;
  integer                dummy_req_count;
  logic                  dummy_last_write;
  logic [ADDR_W-1:0]     dummy_last_addr;
  logic [31:0]           dummy_last_wdata;
  logic [3:0]            dummy_last_wstrb;

  integer failures;
  integer start_count;
  integer abort_count;
  integer clear_count;

  npu_cfg_core #(
    .ADDR_W (ADDR_W)
  ) dut (
    .clk_i,
    .rst_ni,
    .cfg_req_valid_i,
    .cfg_req_ready_o,
    .cfg_req_write_i,
    .cfg_req_addr_i,
    .cfg_req_wdata_i,
    .cfg_req_wstrb_i,
    .cfg_rsp_valid_o,
    .cfg_rsp_ready_i,
    .cfg_rsp_rdata_o,
    .cfg_rsp_error_o,
    .desc_cfg_req_valid_o,
    .desc_cfg_req_ready_i,
    .desc_cfg_req_write_o,
    .desc_cfg_req_addr_o,
    .desc_cfg_req_wdata_o,
    .desc_cfg_req_wstrb_o,
    .desc_cfg_rsp_valid_i,
    .desc_cfg_rsp_ready_o,
    .desc_cfg_rsp_rdata_i,
    .desc_cfg_rsp_error_i,
    .model_valid_i,
    .model_id_i,
    .model_profile_i,
    .active_program_valid_i,
    .active_program_compatible_i,
    .active_desc_bank_i,
    .active_desc_count_i,
    .active_generation_i,
    .active_program_id_i,
    .busy_i,
    .aborting_i,
    .fatal_i,
    .completion_valid_i,
    .completion_error_i,
    .error_event_valid_i,
    .error_event_i,
    .total_cycles_i,
    .op_cycles_i,
    .stall_cycles_i,
    .desc_index_i,
    .dma_cycles_i,
    .nfu_cycles_i,
    .cim_cycles_i,
    .postop_cycles_i,
    .debug_status_i,
    .start_pulse_o,
    .abort_pulse_o,
    .status_clear_pulse_o,
    .job_cfg_o,
    .irq_o,
    .irq_enable_o,
    .irq_pending_o,
    .debug_ctrl_o,
    .done_sticky_o,
    .error_sticky_o,
    .error_event_sticky_o
  );

  always #5 clk_i = ~clk_i;

  assign desc_cfg_req_ready_i = rst_ni && dummy_ready_enable &&
                                !dummy_pending_q &&
                                !desc_cfg_rsp_valid_i;

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $error("CHECK FAILED: %s", message);
        failures = failures + 1;
      end
    end
  endtask

  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      dummy_pending_q         <= 1'b0;
      dummy_delay_q           <= 0;
      desc_cfg_rsp_valid_i    <= 1'b0;
      desc_cfg_rsp_rdata_i    <= '0;
      desc_cfg_rsp_error_i    <= 1'b0;
      dummy_req_count         <= 0;
      dummy_last_write        <= 1'b0;
      dummy_last_addr         <= '0;
      dummy_last_wdata        <= '0;
      dummy_last_wstrb        <= '0;
      start_count             <= 0;
      abort_count             <= 0;
      clear_count             <= 0;
    end else begin
      if (desc_cfg_req_valid_o && desc_cfg_req_ready_i) begin
        dummy_pending_q  <= 1'b1;
        dummy_delay_q    <= dummy_next_delay;
        dummy_req_count  <= dummy_req_count + 1;
        dummy_last_write <= desc_cfg_req_write_o;
        dummy_last_addr  <= desc_cfg_req_addr_o;
        dummy_last_wdata <= desc_cfg_req_wdata_o;
        dummy_last_wstrb <= desc_cfg_req_wstrb_o;
      end

      if (dummy_pending_q) begin
        if (dummy_delay_q > 0) begin
          dummy_delay_q <= dummy_delay_q - 1;
        end else begin
          dummy_pending_q      <= 1'b0;
          desc_cfg_rsp_valid_i <= 1'b1;
          desc_cfg_rsp_rdata_i <= dummy_next_rdata;
          desc_cfg_rsp_error_i <= dummy_next_error;
        end
      end

      if (desc_cfg_rsp_valid_i && desc_cfg_rsp_ready_o) begin
        desc_cfg_rsp_valid_i <= 1'b0;
      end

      if (start_pulse_o)        start_count <= start_count + 1;
      if (abort_pulse_o)        abort_count <= abort_count + 1;
      if (status_clear_pulse_o) clear_count <= clear_count + 1;
    end
  end

  task automatic consume_cfg_response(
    input logic [31:0] expected_data,
    input logic        expected_error,
    input integer      hold_cycles,
    input string       case_name
  );
    integer timeout;
    integer cycle;
    begin
      cfg_rsp_ready_i = 1'b0;
      timeout = 0;
      while (!cfg_rsp_valid_o && (timeout < 80)) begin
        @(negedge clk_i);
        timeout = timeout + 1;
      end
      check(cfg_rsp_valid_o,
            $sformatf("%s response timed out", case_name));
      check((cfg_rsp_rdata_o === expected_data) &&
            (cfg_rsp_error_o === expected_error),
            $sformatf("%s response payload mismatch", case_name));
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        @(posedge clk_i);
        #1;
        check(cfg_rsp_valid_o &&
              (cfg_rsp_rdata_o === expected_data) &&
              (cfg_rsp_error_o === expected_error),
              $sformatf("%s response changed under backpressure",
                        case_name));
      end
      @(negedge clk_i);
      cfg_rsp_ready_i = 1'b1;
      @(posedge clk_i);
      #1;
      check(!cfg_rsp_valid_o,
            $sformatf("%s response did not retire", case_name));
      @(negedge clk_i);
      cfg_rsp_ready_i = 1'b0;
    end
  endtask

  task automatic cfg_access(
    input logic                  write,
    input logic [ADDR_W-1:0]     address,
    input logic [31:0]           wdata,
    input logic [3:0]            wstrb,
    input logic [31:0]           expected_rdata,
    input logic                  expected_error,
    input string                 case_name
  );
    integer timeout;
    logic accepted;
    begin
      @(negedge clk_i);
      cfg_req_write_i = write;
      cfg_req_addr_i  = address;
      cfg_req_wdata_i = wdata;
      cfg_req_wstrb_i = wstrb;
      cfg_req_valid_i = 1'b1;
      timeout = 0;
      accepted = 1'b0;
      while (!accepted && (timeout < 80)) begin
        @(posedge clk_i);
        accepted = cfg_req_valid_i && cfg_req_ready_o;
        timeout = timeout + 1;
      end
      check(accepted, $sformatf("%s request timed out", case_name));
      @(negedge clk_i);
      cfg_req_valid_i = 1'b0;
      consume_cfg_response(expected_rdata, expected_error, 2, case_name);
    end
  endtask

  task automatic cfg_write(
    input logic [ADDR_W-1:0] address,
    input logic [31:0]       data,
    input logic [3:0]        strb,
    input logic              expected_error,
    input string             case_name
  );
    begin
      cfg_access(1'b1, address, data, strb, 32'b0, expected_error,
                 case_name);
    end
  endtask

  task automatic cfg_read(
    input logic [ADDR_W-1:0] address,
    input logic [31:0]       expected_data,
    input logic              expected_error,
    input string             case_name
  );
    begin
      cfg_access(1'b0, address, 32'b0, 4'b0, expected_data,
                 expected_error, case_name);
    end
  endtask

  task automatic pulse_completion(input logic is_error);
    begin
      @(negedge clk_i);
      completion_error_i = is_error;
      completion_valid_i = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      completion_valid_i = 1'b0;
      completion_error_i = 1'b0;
      @(posedge clk_i);
      #1;
    end
  endtask

  task automatic cfg_write_with_completion(
    input logic [ADDR_W-1:0] address,
    input logic [31:0]       data,
    input logic              completion_error,
    input logic              drive_error_event,
    input string             case_name
  );
    begin
      @(negedge clk_i);
      cfg_req_write_i      = 1'b1;
      cfg_req_addr_i       = address;
      cfg_req_wdata_i      = data;
      cfg_req_wstrb_i      = 4'b0001;
      cfg_req_valid_i      = 1'b1;
      completion_error_i   = completion_error;
      completion_valid_i   = 1'b1;
      error_event_valid_i  = drive_error_event;
      check(cfg_req_ready_o,
            $sformatf("%s core was not ready", case_name));
      @(posedge clk_i);
      @(negedge clk_i);
      cfg_req_valid_i     = 1'b0;
      completion_valid_i  = 1'b0;
      completion_error_i  = 1'b0;
      error_event_valid_i = 1'b0;
      consume_cfg_response(32'b0, 1'b0, 2, case_name);
    end
  endtask

  initial begin : p_timeout
    #500000;
    $fatal(1, "npu_cfg_core_tb timeout");
  end

  initial begin : p_test
    integer start_before;
    integer desc_count_before;
    integer cycle;

    clk_i                       = 1'b0;
    rst_ni                      = 1'b0;
    cfg_req_valid_i             = 1'b0;
    cfg_req_write_i             = 1'b0;
    cfg_req_addr_i              = '0;
    cfg_req_wdata_i             = '0;
    cfg_req_wstrb_i             = '0;
    cfg_rsp_ready_i             = 1'b0;
    dummy_ready_enable          = 1'b1;
    dummy_next_rdata            = '0;
    dummy_next_error            = 1'b0;
    dummy_next_delay            = 0;
    model_valid_i               = 1'b1;
    model_id_i                  = 32'hc001_cafe;
    model_profile_i             = 8'h12;
    active_program_valid_i      = 1'b1;
    active_program_compatible_i = 1'b1;
    active_desc_bank_i          = 1'b1;
    active_desc_count_i         = 7'd69;
    active_generation_i         = 32'h1234_5678;
    active_program_id_i         = 32'ha5a5_0069;
    busy_i                      = 1'b0;
    aborting_i                  = 1'b0;
    fatal_i                     = 1'b0;
    completion_valid_i          = 1'b0;
    completion_error_i          = 1'b0;
    error_event_valid_i         = 1'b0;
    error_event_i               = '0;
    total_cycles_i              = 32'd101;
    op_cycles_i                 = 32'd102;
    stall_cycles_i              = 32'd103;
    desc_index_i                = 7'd17;
    dma_cycles_i                = 32'd104;
    nfu_cycles_i                = 32'd105;
    cim_cycles_i                = 32'd106;
    postop_cycles_i             = 32'd107;
    debug_status_i              = 32'h1234_abcd;
    failures                    = 0;

    repeat (4) @(posedge clk_i);
    @(negedge clk_i);
    rst_ni = 1'b1;
    repeat (2) @(posedge clk_i);

    // Direct neutral requests preserve the legacy CSR values and read-only
    // wiring without involving AXI channel timing.
    cfg_read(12'h000, NPU_VERSION, 1'b0, "VERSION read");
    cfg_read(12'h02c, WATCHDOG_RESET_VALUE, 1'b0,
             "WATCHDOG reset read");
    cfg_read(12'h030, DRAIN_RESET_VALUE, 1'b0,
             "DRAIN reset read");
    cfg_read(12'h034, 32'hc001_cafe, 1'b0, "MODEL_ID read");
    cfg_read(12'h038, 32'h0012_4445, 1'b0, "MODEL_INFO read");
    cfg_read(12'h03c, 32'd101, 1'b0, "TOTAL_CYCLES read");
    cfg_read(12'h048, 32'd17, 1'b0, "DESC_INDEX read");

    // START with zero job addresses is rejected and side-effect free.
    start_before = start_count;
    cfg_write(12'h004, 32'h0000_0001, 4'b0001, 1'b1,
              "zero-address START reject");
    repeat (2) @(posedge clk_i);
    check(start_count == start_before,
          "rejected zero-address START generated a pulse");

    // Legacy shadow register merge/readback behavior.
    cfg_write(12'h018, 32'h1122_3344, 4'b0101, 1'b0,
              "INPUT_ADDR partial write");
    cfg_read(12'h018, 32'h0022_0044, 1'b0,
             "INPUT_ADDR partial readback");
    cfg_write(12'h018, 32'h0000_1000, 4'b1111, 1'b0,
              "INPUT_ADDR low");
    cfg_write(12'h01c, 32'h0000_0000, 4'b1111, 1'b0,
              "INPUT_ADDR high");
    cfg_write(12'h020, 32'h0000_2000, 4'b1111, 1'b0,
              "OUTPUT_ADDR low");
    cfg_write(12'h024, 32'h0000_0000, 4'b1111, 1'b0,
              "OUTPUT_ADDR high");
    cfg_write(12'h028, 32'hffff_55aa, 4'b1111, 1'b0, "JOB_ID");
    cfg_write(12'h02c, 32'd123456, 4'b1111, 1'b0, "WATCHDOG");
    cfg_write(12'h030, 32'd789, 4'b1111, 1'b0, "DRAIN_LIMIT");
    cfg_write(12'h010, 32'h0000_0001, 4'b0001, 1'b0, "IRQ enable");

    // Job configuration remains protected while BUSY, and repeated START is
    // rejected without modifying the current shadow value.
    busy_i = 1'b1;
    cfg_write(12'h018, 32'hdead_bee8, 4'b1111, 1'b1,
              "BUSY job-config reject");
    cfg_read(12'h018, 32'h0000_1000, 1'b0,
             "BUSY reject preserved shadow");
    start_before = start_count;
    cfg_write(12'h004, 32'h0000_0001, 4'b0001, 1'b1,
              "BUSY START reject");
    repeat (2) @(posedge clk_i);
    check(start_count == start_before,
          "BUSY START generated a pulse");
    busy_i = 1'b0;

    // All architectural eligibility inputs participate in START acceptance.
    active_program_valid_i      = 1'b0;
    active_program_compatible_i = 1'b0;
    cfg_write(12'h004, 32'h0000_0001, 4'b0001, 1'b1,
              "invalid active program START reject");
    active_program_valid_i      = 1'b1;
    active_program_compatible_i = 1'b0;
    cfg_write(12'h004, 32'h0000_0001, 4'b0001, 1'b1,
              "incompatible active program START reject");
    active_program_compatible_i = 1'b1;
    model_valid_i               = 1'b0;
    cfg_write(12'h004, 32'h0000_0001, 4'b0001, 1'b1,
              "invalid model START reject");
    model_valid_i               = 1'b1;
    active_desc_count_i         = 7'd0;
    cfg_write(12'h004, 32'h0000_0001, 4'b0001, 1'b1,
              "zero descriptor count START reject");
    active_desc_count_i         = 7'd69;

    // A legal START snapshots job and active-program identity atomically.
    start_before = start_count;
    cfg_write(12'h004, 32'h0000_0001, 4'b0001, 1'b0, "legal START");
    repeat (2) @(posedge clk_i);
    check(start_count == start_before + 1,
          "legal START did not pulse exactly once");
    check(job_cfg_o.job_id === 16'h55aa, "START JOB_ID snapshot mismatch");
    check(job_cfg_o.input_addr === 64'h0000_0000_0000_1000,
          "START input address snapshot mismatch");
    check(job_cfg_o.output_addr === 64'h0000_0000_0000_2000,
          "START output address snapshot mismatch");
    check(job_cfg_o.watchdog_limit === 32'd123456,
          "START watchdog snapshot mismatch");
    check(job_cfg_o.drain_limit === 32'd789,
          "START drain snapshot mismatch");
    check(job_cfg_o.desc_bank && (job_cfg_o.desc_count == 7'd69) &&
          (job_cfg_o.program_generation == 32'h1234_5678) &&
          (job_cfg_o.program_id == 32'ha5a5_0069),
          "START active bank/count/generation/program snapshot mismatch");

    active_desc_bank_i   = 1'b0;
    active_desc_count_i  = 7'd5;
    active_generation_i  = 32'h8765_4321;
    active_program_id_i  = 32'h1111_2222;
    repeat (3) @(posedge clk_i);
    check(job_cfg_o.desc_bank && (job_cfg_o.desc_count == 7'd69) &&
          (job_cfg_o.program_generation == 32'h1234_5678) &&
          (job_cfg_o.program_id == 32'ha5a5_0069),
          "job snapshot followed live active-program metadata");

    // Completion creates sticky DONE/pending and IRQ enable only gates the
    // external level.
    pulse_completion(1'b0);
    check(done_sticky_o && !error_sticky_o && irq_pending_o && irq_o,
          "successful completion sticky/IRQ mismatch");

    // Completion must win over IRQ W1C on the same edge.
    cfg_write_with_completion(12'h014, 32'h0000_0001, 1'b0, 1'b0,
                              "completion versus IRQ W1C");
    check(done_sticky_o && !error_sticky_o && irq_pending_o && irq_o,
          "completion did not win over IRQ W1C");

    // Completion and first error context also win over STATUS_CLEAR.
    error_event_i.code             = NPU_ERR_AXI_READ;
    error_event_i.desc_index       = 7'd5;
    error_event_i.controller_state = CTRL_DRAIN;
    error_event_i.detail           = 8'ha5;
    error_event_i.address          = 64'h0123_4567_89ab_cdef;
    cfg_write_with_completion(12'h004, 32'h0000_0004, 1'b1, 1'b1,
                              "completion versus STATUS_CLEAR");
    check(!done_sticky_o && error_sticky_o && irq_pending_o && irq_o,
          "error completion did not win over STATUS_CLEAR");
    check((error_event_sticky_o.code == NPU_ERR_AXI_READ) &&
          (error_event_sticky_o.desc_index == 7'd5) &&
          (error_event_sticky_o.controller_state == CTRL_DRAIN) &&
          (error_event_sticky_o.detail == 8'ha5) &&
          (error_event_sticky_o.address == 64'h0123_4567_89ab_cdef),
          "completion/error priority lost sticky context");

    cfg_write(12'h004, 32'h0000_0004, 4'b0001, 1'b0,
              "idle STATUS_CLEAR");
    cfg_write(12'h014, 32'h0000_0001, 4'b0001, 1'b0,
              "IRQ W1C clear");
    check(!done_sticky_o && !error_sticky_o && !irq_pending_o && !irq_o,
          "sticky/IRQ clear sequence failed");

    // Legacy unmapped addresses fail locally.
    cfg_read(12'h06c, 32'b0, 1'b1, "legacy unmapped read");
    cfg_read(12'he00, 32'b0, 1'b1, "high unmapped read");

    // Hold a 0x100 descriptor request while the dummy slave is not ready.
    // The core must forward every field without treating it as a local CSR.
    dummy_ready_enable = 1'b0;
    dummy_next_rdata   = 32'h55aa_33cc;
    dummy_next_error   = 1'b1;
    dummy_next_delay   = 3;
    desc_count_before  = dummy_req_count;
    @(negedge clk_i);
    cfg_req_write_i = 1'b1;
    cfg_req_addr_i  = 12'h100;
    cfg_req_wdata_i = 32'h0102_0304;
    cfg_req_wstrb_i = 4'b1011;
    cfg_req_valid_i = 1'b1;
    for (cycle = 0; cycle < 4; cycle = cycle + 1) begin
      @(posedge clk_i);
      #1;
      check(!cfg_req_ready_o && desc_cfg_req_valid_o,
            "0x100 request ignored descriptor-slave backpressure");
      check(desc_cfg_req_write_o &&
            (desc_cfg_req_addr_o == 12'h100) &&
            (desc_cfg_req_wdata_o == 32'h0102_0304) &&
            (desc_cfg_req_wstrb_o == 4'b1011),
            "0x100 forwarded payload changed under backpressure");
    end
    @(negedge clk_i);
    dummy_ready_enable = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    cfg_req_valid_i = 1'b0;
    consume_cfg_response(32'h55aa_33cc, 1'b1, 3,
                         "0x100 descriptor response forwarding");
    check(dummy_req_count == desc_count_before + 1,
          "0x100 descriptor request did not handshake exactly once");
    check(dummy_last_write && (dummy_last_addr == 12'h100) &&
          (dummy_last_wdata == 32'h0102_0304) &&
          (dummy_last_wstrb == 4'b1011),
          "dummy slave captured incorrect 0x100 request");

    // 0x104 has low byte 0x04 but belongs to the descriptor aperture.  It
    // must be forwarded and must never alias the legacy CONTROL/START CSR.
    dummy_next_rdata = 32'h0;
    dummy_next_error = 1'b0;
    dummy_next_delay = 1;
    start_before = start_count;
    desc_count_before = dummy_req_count;
    cfg_write(12'h104, 32'h0000_0001, 4'b0001, 1'b0,
              "0x104 descriptor write");
    repeat (2) @(posedge clk_i);
    check(dummy_req_count == desc_count_before + 1,
          "0x104 was not forwarded to descriptor slave");
    check(dummy_last_write && (dummy_last_addr == 12'h104) &&
          (dummy_last_wdata == 32'h0000_0001) &&
          (dummy_last_wstrb == 4'b0001),
          "0x104 descriptor payload mismatch");
    check(start_count == start_before,
          "0x104 incorrectly aliased CONTROL and generated START");
    check(job_cfg_o.desc_count == 7'd69,
          "0x104 descriptor write modified the START snapshot");

    if (failures == 0) begin
      $display("npu_cfg_core_tb PASS");
      $finish;
    end
    $fatal(1, "npu_cfg_core_tb FAIL: %0d check(s) failed", failures);
  end

endmodule

`default_nettype wire
