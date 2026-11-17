`timescale 1ns/1ps

// Real serial legacy LINT debug module, two production arbiters, and PER guard.
// TAP-exported shift/capture/update are driven directly: this is a LINT BIU /
// arbiter regression, not a test of the TAP instruction/decode chain.
// Every command and write payload enters through tdi; no internal signal force.
module tb_jtag_arbiter_delta;
  logic clk=0, rst_n=1;
  always #5 clk=~clk;
  logic tck=0, trst_n=1, tdi=0;
  logic shift_dr=0, capture_dr=0, update_dr=0;
  wire tdo;
  XBAR_TCDM_BUS jtag_bus();
  XBAR_TCDM_BUS diag_idle();
  XBAR_TCDM_BUS cpu_idle();
  XBAR_TCDM_BUS debug_bus();
  XBAR_TCDM_BUS merged_bus();

  lint_jtag_wrap #(.ADDRESS_WIDTH(32), .DATA_WIDTH(32)) lint_wrap (
    .tck_i(tck), .tdi_i(tdi), .trstn_i(trst_n), .tdo_o(tdo),
    .shift_dr_i(shift_dr), .pause_dr_i(1'b0), .update_dr_i(update_dr),
    .capture_dr_i(capture_dr), .lint_select_i(1'b1),
    .clk_i(clk), .rst_ni(rst_n), .jtag_lint_master(jtag_bus)
  );
  assign diag_idle.req=1'b0;
  assign diag_idle.add=32'd0;
  assign diag_idle.wen=1'b1;
  assign diag_idle.wdata=32'd0;
  assign diag_idle.be=4'hf;
  assign cpu_idle.req=1'b0;
  assign cpu_idle.add=32'd0;
  assign cpu_idle.wen=1'b1;
  assign cpu_idle.wdata=32'd0;
  assign cpu_idle.be=4'hf;
  tcdm_arbiter_2x1 #(.CANCEL_UNGRANTED_PORT1(1'b1)) debug_arb (
    .clk_i(clk), .rst_ni(rst_n), .tcdm_bus_0_i(jtag_bus),
    .tcdm_bus_1_i(diag_idle), .tcdm_bus_o(debug_bus)
  );
  tcdm_arbiter_2x1 #(.CANCEL_UNGRANTED_PORT1(1'b1)) cpu_arb (
    .clk_i(clk), .rst_ni(rst_n), .tcdm_bus_0_i(cpu_idle),
    .tcdm_bus_1_i(debug_bus), .tcdm_bus_o(merged_bus)
  );

  wire target_req, target_gnt, zero_response;
  logic response_valid=0;
  logic pending=0;
  logic [31:0] memory_word=0, response_data=0, saved_data=0;
  integer delay_left=0, response_delay=3;
  integer accepts=0, writes=0, reads=0, jtag_grants=0, jtag_responses=0;
  soc_debug_per_guard guard (
    .clk_i(clk), .rst_ni(rst_n), .per_required_i(1'b0), .per_ready_i(1'b1),
    .source_req_i(merged_bus.req), .source_gnt_o(merged_bus.gnt),
    .source_r_valid_o(merged_bus.r_valid), .source_r_error_o(merged_bus.r_opc),
    .source_r_zero_o(zero_response), .target_req_o(target_req),
    .target_gnt_i(target_gnt), .target_r_valid_i(response_valid),
    .target_r_error_i(1'b0)
  );
  assign merged_bus.r_rdata=zero_response ? 32'd0 : response_data;
  // Essential reproducer condition: grant is qualified by the combinational
  // request propagated through the guard and both real arbiters.
  assign target_gnt=target_req && !pending;
  always @(posedge clk) begin
    if (!rst_n) begin
      pending<=0;
      response_valid<=0;
      accepts<=0; writes<=0; reads<=0;
      jtag_grants<=0; jtag_responses<=0;
    end else begin
      response_valid<=0;
      if (jtag_bus.req && jtag_bus.gnt) jtag_grants<=jtag_grants+1;
      if (jtag_bus.r_valid) jtag_responses<=jtag_responses+1;
      if (target_req && target_gnt) begin
        if (merged_bus.add!==32'h1c000100 || merged_bus.be!==4'hf)
          $fatal(1,"JTAG_ARB_BAD_REQUEST add=%h be=%h",merged_bus.add,merged_bus.be);
        accepts<=accepts+1;
        pending<=1;
        delay_left<=response_delay;
        saved_data<=memory_word;
        if (!merged_bus.wen) begin
          memory_word<=merged_bus.wdata;
          writes<=writes+1;
        end else reads<=reads+1;
        $display("JTAG_ARB_ACCEPT n=%0d wen=%0d data=%h t=%t",
                 accepts+1,merged_bus.wen,merged_bus.wdata,$realtime);
      end else if (pending) begin
        if (delay_left==0) begin
          response_valid<=1;
          response_data<=saved_data;
          pending<=0;
        end else delay_left<=delay_left-1;
      end
    end
  end

  // Sample TDO before the positive edge, then allow all serial and system
  // domain nonblocking assignments to settle before the next serial bit.
  task automatic serial_tick(input bit sh, input bit cap, input bit upd,
                             input bit din, output logic dout);
    tck=0; shift_dr=sh; capture_dr=cap; update_dr=upd; tdi=din;
    #20; dout=tdo; tck=1; #20; tck=0; #20;
  endtask
  task automatic serial_idle(input integer count);
    logic q;
    repeat(count) serial_tick(0,0,0,0,q);
  endtask
  task automatic command(input logic [3:0] operation);
    logic [63:0] bits;
    logic q;
    // Real 64-bit adbg_lint_module command layout: module/op/address/count.
    bits={1'b0,operation,32'h1c000100,16'd1,11'd0};
    for (integer i=0;i<64;i=i+1) serial_tick(1,0,0,bits[i],q);
    serial_tick(0,0,1,0,q);
    serial_idle(4);
  endtask
  function automatic [31:0] word_crc(input logic [31:0] data);
    logic [31:0] crc;
    crc=32'hffffffff;
    for (integer i=0;i<32;i=i+1)
      crc=(crc>>1) ^ ((crc[0]^data[i]) ? 32'hedb88320 : 32'd0);
    return crc;
  endfunction
  task automatic serial_write(input logic [31:0] data);
    logic q;
    logic [31:0] crc;
    integer before_accepts;
    before_accepts=accepts;
    command(4'h3);
    serial_tick(0,1,0,0,q);
    serial_tick(1,0,0,1,q); // start bit; real serial FSM issues BIU strobe
    for (integer i=0;i<32;i=i+1) serial_tick(1,0,0,data[i],q);
    crc=word_crc(data);
    for (integer i=0;i<32;i=i+1) serial_tick(1,0,0,crc[i],q);
    serial_tick(1,0,0,0,q);
    if (q!==1'b1) $fatal(1,"JTAG_ARB_WRITE_CRC_FAILED");
    serial_tick(0,0,1,0,q);
    serial_idle(6);
    if (accepts!=before_accepts+1 || memory_word!==data)
      $fatal(1,"JTAG_ARB_WRITE_FAILED accepts=%0d prior=%0d data=%h expected=%h",
             accepts,before_accepts,memory_word,data);
  endtask
  task automatic serial_read(output logic [31:0] data);
    logic q;
    logic [31:0] crc;
    integer before_accepts;
    before_accepts=accepts;
    command(4'h7);
    serial_tick(0,1,0,0,q);
    // Rstatus sends ready and loads the real BIU response on this edge.
    serial_tick(1,0,0,0,q);
    if (q!==1'b1) $fatal(1,"JTAG_ARB_READ_NOT_READY");
    for (integer i=0;i<32;i=i+1) serial_tick(1,0,0,0,data[i]);
    for (integer i=0;i<32;i=i+1) serial_tick(1,0,0,0,crc[i]);
    if (crc!==word_crc(data)) $fatal(1,"JTAG_ARB_READ_CRC_FAILED");
    serial_tick(0,0,1,0,q);
    serial_idle(6);
    if (accepts!=before_accepts+1)
      $fatal(1,"JTAG_ARB_READ_DUPLICATE accepts=%0d prior=%0d",accepts,before_accepts);
  endtask

  logic [31:0] readback;
  initial begin
    #1; rst_n=0; trst_n=0;
    #39; rst_n=1; trst_n=1;
    serial_idle(6);
    $display("JTAG_ARB_SERIAL_START t=%t",$realtime);
    serial_write(32'ha55a3cc3);
    serial_read(readback);
    if (readback!==32'ha55a3cc3)
      $fatal(1,"JTAG_ARB_READBACK_FAILED got=%h expected=a55a3cc3",readback);
    repeat(8) @(negedge clk);
    if (accepts!=2 || writes!=1 || reads!=1 || jtag_grants!=2 || jtag_responses!=2)
      $fatal(1,"JTAG_ARB_COUNTS_FAILED accepts=%0d writes=%0d reads=%0d grants=%0d responses=%0d",
             accepts,writes,reads,jtag_grants,jtag_responses);
    $display("JTAG_ARBITER_DELTA_PASS accepts=%0d writes=%0d reads=%0d grants=%0d responses=%0d data=%h",
             accepts,writes,reads,jtag_grants,jtag_responses,readback);
    $finish;
  end
  initial begin
    #100000;
    $fatal(1,"JTAG_ARB_TIMEOUT accepts=%0d",accepts);
  end
endmodule
