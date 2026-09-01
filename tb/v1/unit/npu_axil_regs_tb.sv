`timescale 1ns/1ps

`default_nettype none

module npu_axil_regs_tb;
  import kws_npu_pkg::*;

  localparam logic [1:0] OKAY   = 2'b00;
  localparam logic [1:0] SLVERR = 2'b10;

  logic clk_i;
  logic rst_ni;

  logic [7:0]  s_axil_awaddr;
  logic [2:0]  s_axil_awprot;
  logic        s_axil_awvalid;
  logic        s_axil_awready;
  logic [31:0] s_axil_wdata;
  logic [3:0]  s_axil_wstrb;
  logic        s_axil_wvalid;
  logic        s_axil_wready;
  logic [1:0]  s_axil_bresp;
  logic        s_axil_bvalid;
  logic        s_axil_bready;
  logic [7:0]  s_axil_araddr;
  logic [2:0]  s_axil_arprot;
  logic        s_axil_arvalid;
  logic        s_axil_arready;
  logic [31:0] s_axil_rdata;
  logic [1:0]  s_axil_rresp;
  logic        s_axil_rvalid;
  logic        s_axil_rready;

  logic        model_valid_i;
  logic [31:0] model_id_i;
  logic [7:0]  model_profile_i;
  logic [7:0]  desc_count_i;
  logic        busy_i;
  logic        aborting_i;
  logic        fatal_i;
  logic        completion_valid_i;
  logic        completion_error_i;
  logic        error_event_valid_i;
  npu_error_event_t error_event_i;

  logic [31:0] total_cycles_i;
  logic [31:0] op_cycles_i;
  logic [31:0] stall_cycles_i;
  logic [6:0]  desc_index_i;
  logic [31:0] dma_cycles_i;
  logic [31:0] nfu_cycles_i;
  logic [31:0] cim_cycles_i;
  logic [31:0] postop_cycles_i;
  logic [31:0] debug_status_i;

  logic        start_pulse_o;
  logic        abort_pulse_o;
  logic        status_clear_pulse_o;
  job_cfg_t    job_cfg_o;
  logic        irq_o;
  logic        irq_enable_o;
  logic        irq_pending_o;
  logic [1:0]  debug_ctrl_o;
  logic        done_sticky_o;
  logic        error_sticky_o;
  npu_error_event_t error_event_sticky_o;

  int unsigned start_count;
  int unsigned abort_count;
  int unsigned clear_count;

  npu_axil_regs dut (
    .clk_i,
    .rst_ni,
    .s_axil_awaddr,
    .s_axil_awprot,
    .s_axil_awvalid,
    .s_axil_awready,
    .s_axil_wdata,
    .s_axil_wstrb,
    .s_axil_wvalid,
    .s_axil_wready,
    .s_axil_bresp,
    .s_axil_bvalid,
    .s_axil_bready,
    .s_axil_araddr,
    .s_axil_arprot,
    .s_axil_arvalid,
    .s_axil_arready,
    .s_axil_rdata,
    .s_axil_rresp,
    .s_axil_rvalid,
    .s_axil_rready,
    .model_valid_i,
    .model_id_i,
    .model_profile_i,
    .desc_count_i,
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

  always @(posedge clk_i) begin
    if (!rst_ni) begin
      start_count <= 0;
      abort_count <= 0;
      clear_count <= 0;
    end else begin
      if (start_pulse_o)        start_count <= start_count + 1;
      if (abort_pulse_o)        abort_count <= abort_count + 1;
      if (status_clear_pulse_o) clear_count <= clear_count + 1;
    end
  end

  task automatic fail(input string message);
    $error("TB failure: %s", message);
    $fatal(1);
  endtask

  task automatic send_aw(input logic [7:0] address);
    @(negedge clk_i);
    s_axil_awaddr  = address;
    s_axil_awprot  = 3'b010;
    s_axil_awvalid = 1'b1;
    while (!s_axil_awready) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    s_axil_awvalid = 1'b0;
  endtask

  task automatic send_w(
    input logic [31:0] data,
    input logic [3:0]  strb
  );
    @(negedge clk_i);
    s_axil_wdata  = data;
    s_axil_wstrb  = strb;
    s_axil_wvalid = 1'b1;
    while (!s_axil_wready) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    s_axil_wvalid = 1'b0;
  endtask

  task automatic collect_b(input logic [1:0] expected_resp);
    while (!s_axil_bvalid) @(negedge clk_i);
    if (s_axil_bresp !== expected_resp) begin
      fail($sformatf("BRESP got %b expected %b", s_axil_bresp,
                     expected_resp));
    end
    s_axil_bready = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    s_axil_bready = 1'b0;
  endtask

  task automatic axil_write_aw_first(
    input logic [7:0]  address,
    input logic [31:0] data,
    input logic [3:0]  strb,
    input logic [1:0]  expected_resp
  );
    send_aw(address);
    @(posedge clk_i);
    send_w(data, strb);
    collect_b(expected_resp);
  endtask

  task automatic axil_write_w_first(
    input logic [7:0]  address,
    input logic [31:0] data,
    input logic [3:0]  strb,
    input logic [1:0]  expected_resp
  );
    send_w(data, strb);
    @(posedge clk_i);
    send_aw(address);
    collect_b(expected_resp);
  endtask

  task automatic axil_write_same_cycle(
    input logic [7:0]  address,
    input logic [31:0] data,
    input logic [3:0]  strb,
    input logic [1:0]  expected_resp
  );
    fork
      send_aw(address);
      send_w(data, strb);
    join
    collect_b(expected_resp);
  endtask

  task automatic axil_read_check(
    input logic [7:0]  address,
    input logic [31:0] expected_data,
    input logic [1:0]  expected_resp
  );
    @(negedge clk_i);
    s_axil_araddr  = address;
    s_axil_arprot  = 3'b001;
    s_axil_arvalid = 1'b1;
    while (!s_axil_arready) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    s_axil_arvalid = 1'b0;
    if (!s_axil_rvalid) fail("RVALID was not asserted after AR handshake");
    if (s_axil_rresp !== expected_resp) begin
      fail($sformatf("RRESP at 0x%02x got %b expected %b", address,
                     s_axil_rresp, expected_resp));
    end
    if (s_axil_rdata !== expected_data) begin
      fail($sformatf("RDATA at 0x%02x got 0x%08x expected 0x%08x",
                     address, s_axil_rdata, expected_data));
    end
    s_axil_rready = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    s_axil_rready = 1'b0;
  endtask

  task automatic pulse_completion(input logic is_error);
    @(negedge clk_i);
    completion_error_i = is_error;
    completion_valid_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    completion_valid_i = 1'b0;
    completion_error_i = 1'b0;
  endtask

  initial begin
    clk_i                = 1'b0;
    rst_ni               = 1'b0;
    s_axil_awaddr        = 8'b0;
    s_axil_awprot        = 3'b0;
    s_axil_awvalid       = 1'b0;
    s_axil_wdata         = 32'b0;
    s_axil_wstrb         = 4'b0;
    s_axil_wvalid        = 1'b0;
    s_axil_bready        = 1'b0;
    s_axil_araddr        = 8'b0;
    s_axil_arprot        = 3'b0;
    s_axil_arvalid       = 1'b0;
    s_axil_rready        = 1'b0;
    model_valid_i        = 1'b1;
    model_id_i           = 32'hc001_cafe;
    model_profile_i      = 8'h12;
    desc_count_i         = 8'd69;
    busy_i               = 1'b0;
    aborting_i           = 1'b0;
    fatal_i              = 1'b0;
    completion_valid_i   = 1'b0;
    completion_error_i   = 1'b0;
    error_event_valid_i  = 1'b0;
    error_event_i        = '0;
    total_cycles_i       = 32'd101;
    op_cycles_i          = 32'd102;
    stall_cycles_i       = 32'd103;
    desc_index_i         = 7'd17;
    dma_cycles_i         = 32'd104;
    nfu_cycles_i         = 32'd105;
    cim_cycles_i         = 32'd106;
    postop_cycles_i      = 32'd107;
    debug_status_i       = 32'h1234_abcd;

    repeat (4) @(posedge clk_i);
    @(negedge clk_i);
    rst_ni = 1'b1;

    // Reset values and model/performance RO wiring.
    axil_read_check(8'h00, NPU_VERSION, OKAY);
    axil_read_check(8'h2c, WATCHDOG_RESET_VALUE, OKAY);
    axil_read_check(8'h30, DRAIN_RESET_VALUE, OKAY);
    axil_read_check(8'h34, 32'hc001_cafe, OKAY);
    axil_read_check(8'h38, 32'h0012_4445, OKAY);
    axil_read_check(8'h3c, 32'd101, OKAY);
    axil_read_check(8'h48, 32'd17, OKAY);
    axil_read_check(8'h68, 32'h1234_abcd, OKAY);

    // AW-first plus byte-lane merge.  Bytes 2 and 0 are enabled.
    axil_write_aw_first(8'h18, 32'h1122_3344, 4'b0101, OKAY);
    axil_read_check(8'h18, 32'h0022_0044, OKAY);
    axil_write_aw_first(8'h18, 32'h0000_1000, 4'b1111, OKAY);
    axil_write_aw_first(8'h1c, 32'h0000_0000, 4'b1111, OKAY);

    // W-first and same-cycle writes exercise independent channels.
    axil_write_w_first(8'h20, 32'h0000_2000, 4'b1111, OKAY);
    axil_write_w_first(8'h24, 32'h0000_0000, 4'b1111, OKAY);
    axil_write_same_cycle(8'h28, 32'hffff_55aa, 4'b1111, OKAY);
    axil_write_same_cycle(8'h2c, 32'd123456, 4'b1111, OKAY);
    axil_write_same_cycle(8'h30, 32'd789, 4'b1111, OKAY);
    axil_write_same_cycle(8'h10, 32'h0000_0001, 4'b0001, OKAY);

    // A legal START snapshots all shadow fields and creates one pulse.
    axil_write_same_cycle(8'h04, 32'h0000_0001, 4'b0001, OKAY);
    repeat (2) @(posedge clk_i);
    if (start_count != 1) fail("legal START did not produce exactly one pulse");
    if (job_cfg_o.job_id !== 16'h55aa) fail("JOB_ID snapshot mismatch");
    if (job_cfg_o.input_addr !== 64'h0000_0000_0000_1000)
      fail("input address snapshot mismatch");
    if (job_cfg_o.output_addr !== 64'h0000_0000_0000_2000)
      fail("output address snapshot mismatch");
    if (job_cfg_o.watchdog_limit !== 32'd123456)
      fail("watchdog snapshot mismatch");
    if (job_cfg_o.drain_limit !== 32'd789)
      fail("drain snapshot mismatch");

    // Configuration is immutable while busy; repeated START is rejected.
    busy_i = 1'b1;
    axil_write_aw_first(8'h18, 32'hdead_bee8, 4'b1111, SLVERR);
    axil_read_check(8'h18, 32'h0000_1000, OKAY);
    axil_write_w_first(8'h04, 32'h0000_0001, 4'b0001, SLVERR);
    repeat (2) @(posedge clk_i);
    if (start_count != 1) fail("rejected repeated START generated a pulse");

    // SOFT_ABORT is legal while busy and pulses once.
    axil_write_same_cycle(8'h04, 32'h0000_0002, 4'b0001, OKAY);
    repeat (2) @(posedge clk_i);
    if (abort_count != 1) fail("SOFT_ABORT pulse missing");
    busy_i = 1'b0;

    // Writes to RO, unmapped and unaligned locations must fail.
    axil_write_same_cycle(8'h00, 32'hffff_ffff, 4'b1111, SLVERR);
    axil_write_same_cycle(8'h6c, 32'hffff_ffff, 4'b1111, SLVERR);
    axil_write_same_cycle(8'h11, 32'h0000_0001, 4'b0001, SLVERR);
    axil_read_check(8'h6c, 32'b0, SLVERR);
    axil_read_check(8'h01, 32'b0, SLVERR);

    // Reserved fields and ambiguous multi-command CONTROL writes fail rather
    // than being silently truncated into a different software operation.
    axil_write_same_cycle(8'h10, 32'h0000_0002, 4'b0001, SLVERR);
    axil_write_same_cycle(8'h14, 32'h0000_0002, 4'b0001, SLVERR);
    axil_write_same_cycle(8'h04, 32'h0000_0005, 4'b0001, SLVERR);
    axil_write_same_cycle(8'h64, 32'h0000_0004, 4'b0001, SLVERR);

    // An invalid START is side-effect free.
    model_valid_i = 1'b0;
    axil_write_same_cycle(8'h04, 32'h0000_0001, 4'b0001, SLVERR);
    repeat (2) @(posedge clk_i);
    if (start_count != 1) fail("invalid START generated a pulse");
    model_valid_i = 1'b1;

    // Successful completion sets DONE and pending; mask only gates irq_o.
    pulse_completion(1'b0);
    if (!done_sticky_o || error_sticky_o || !irq_pending_o || !irq_o)
      fail("successful completion sticky/IRQ state mismatch");
    axil_read_check(8'h08, 32'h0000_0052, OKAY);

    // IRQ_STATUS is RW1C and does not clear DONE.
    axil_write_same_cycle(8'h14, 32'h0000_0001, 4'b0001, OKAY);
    if (irq_pending_o || irq_o || !done_sticky_o)
      fail("IRQ RW1C modified the wrong sticky state");

    // Arrange STATUS_CLEAR and an error completion on the same edge.  The
    // completion and first error context must win over the software clear.
    fork
      send_aw(8'h04);
      send_w(32'h0000_0004, 4'b0001);
    join
    error_event_i.code             = NPU_ERR_AXI_READ;
    error_event_i.desc_index       = 7'd5;
    error_event_i.controller_state = CTRL_DRAIN;
    error_event_i.detail           = 8'ha5;
    error_event_i.address          = 64'h0123_4567_89ab_cdef;
    completion_error_i             = 1'b1;
    completion_valid_i             = 1'b1;
    error_event_valid_i            = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    completion_error_i             = 1'b0;
    completion_valid_i             = 1'b0;
    error_event_valid_i            = 1'b0;
    collect_b(OKAY);
    repeat (2) @(posedge clk_i);
    if (done_sticky_o || !error_sticky_o || !irq_pending_o || !irq_o)
      fail("completion did not win over STATUS_CLEAR");
    if (clear_count != 1) fail("effective STATUS_CLEAR pulse missing");
    axil_read_check(8'h0c, 32'ha509_0503, OKAY);
    axil_read_check(8'h5c, 32'h89ab_cdef, OKAY);
    axil_read_check(8'h60, 32'h0123_4567, OKAY);

    // STATUS_CLEAR when idle removes DONE/ERROR/context but not IRQ pending.
    axil_write_same_cycle(8'h04, 32'h0000_0004, 4'b0001, OKAY);
    if (done_sticky_o || error_sticky_o || !irq_pending_o)
      fail("STATUS_CLEAR semantics mismatch");
    axil_read_check(8'h0c, 32'b0, OKAY);
    axil_write_same_cycle(8'h14, 32'h0000_0001, 4'b0001, OKAY);
    if (irq_pending_o || irq_o) fail("final IRQ RW1C failed");

    $display("npu_axil_regs_tb PASS");
    $finish;
  end

endmodule

`default_nettype wire
