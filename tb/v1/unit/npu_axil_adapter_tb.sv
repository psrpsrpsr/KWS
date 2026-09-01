`timescale 1ns/1ps

`default_nettype none

module npu_axil_adapter_tb;
  localparam int unsigned ADDR_W = 12;
  localparam logic [1:0] OKAY   = 2'b00;
  localparam logic [1:0] SLVERR = 2'b10;

  logic                  clk_i;
  logic                  rst_ni;

  logic [ADDR_W-1:0]     s_axil_awaddr;
  logic [2:0]            s_axil_awprot;
  logic                  s_axil_awvalid;
  logic                  s_axil_awready;
  logic [31:0]           s_axil_wdata;
  logic [3:0]            s_axil_wstrb;
  logic                  s_axil_wvalid;
  logic                  s_axil_wready;
  logic [1:0]            s_axil_bresp;
  logic                  s_axil_bvalid;
  logic                  s_axil_bready;

  logic [ADDR_W-1:0]     s_axil_araddr;
  logic [2:0]            s_axil_arprot;
  logic                  s_axil_arvalid;
  logic                  s_axil_arready;
  logic [31:0]           s_axil_rdata;
  logic [1:0]            s_axil_rresp;
  logic                  s_axil_rvalid;
  logic                  s_axil_rready;

  logic                  cfg_req_valid_o;
  logic                  cfg_req_ready_i;
  logic                  cfg_req_write_o;
  logic [ADDR_W-1:0]     cfg_req_addr_o;
  logic [31:0]           cfg_req_wdata_o;
  logic [3:0]            cfg_req_wstrb_o;

  logic                  cfg_rsp_valid_i;
  logic                  cfg_rsp_ready_o;
  logic [31:0]           cfg_rsp_rdata_i;
  logic                  cfg_rsp_error_i;

  integer failures;
  integer cfg_req_handshakes;
  integer cfg_rsp_handshakes;

  logic                  req_stalled_q;
  logic                  held_req_write_q;
  logic [ADDR_W-1:0]     held_req_addr_q;
  logic [31:0]           held_req_wdata_q;
  logic [3:0]            held_req_wstrb_q;

  logic                  b_stalled_q;
  logic [1:0]            held_bresp_q;
  logic                  r_stalled_q;
  logic [31:0]           held_rdata_q;
  logic [1:0]            held_rresp_q;

  npu_axil_adapter #(
    .ADDR_W (ADDR_W)
  ) dut (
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
    .cfg_req_valid_o,
    .cfg_req_ready_i,
    .cfg_req_write_o,
    .cfg_req_addr_o,
    .cfg_req_wdata_o,
    .cfg_req_wstrb_o,
    .cfg_rsp_valid_i,
    .cfg_rsp_ready_o,
    .cfg_rsp_rdata_i,
    .cfg_rsp_error_i
  );

  always #5 clk_i = ~clk_i;

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $error("CHECK FAILED: %s", message);
        failures = failures + 1;
      end
    end
  endtask

  // These protocol-neutral monitors make payload stability a continuous
  // property rather than checking it only in one directed transaction.
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cfg_req_handshakes <= 0;
      cfg_rsp_handshakes <= 0;
      req_stalled_q      <= 1'b0;
      held_req_write_q   <= 1'b0;
      held_req_addr_q    <= '0;
      held_req_wdata_q   <= '0;
      held_req_wstrb_q   <= '0;
      b_stalled_q        <= 1'b0;
      held_bresp_q       <= OKAY;
      r_stalled_q        <= 1'b0;
      held_rdata_q       <= '0;
      held_rresp_q       <= OKAY;
    end else begin
      if (cfg_req_valid_o && cfg_req_ready_i) begin
        cfg_req_handshakes <= cfg_req_handshakes + 1;
      end
      if (cfg_rsp_valid_i && cfg_rsp_ready_o) begin
        cfg_rsp_handshakes <= cfg_rsp_handshakes + 1;
      end

      if (req_stalled_q) begin
        check(cfg_req_valid_o,
              "cfg request VALID dropped while waiting for READY");
        check((cfg_req_write_o === held_req_write_q) &&
              (cfg_req_addr_o  === held_req_addr_q) &&
              (cfg_req_wdata_o === held_req_wdata_q) &&
              (cfg_req_wstrb_o === held_req_wstrb_q),
              "cfg request payload changed while waiting for READY");
        if (cfg_req_ready_i) begin
          req_stalled_q <= 1'b0;
        end
      end else if (cfg_req_valid_o && !cfg_req_ready_i) begin
        req_stalled_q    <= 1'b1;
        held_req_write_q <= cfg_req_write_o;
        held_req_addr_q  <= cfg_req_addr_o;
        held_req_wdata_q <= cfg_req_wdata_o;
        held_req_wstrb_q <= cfg_req_wstrb_o;
      end

      if (b_stalled_q) begin
        check(s_axil_bvalid,
              "BVALID dropped while BREADY was low");
        check(s_axil_bresp === held_bresp_q,
              "BRESP changed while BREADY was low");
        if (s_axil_bready) begin
          b_stalled_q <= 1'b0;
        end
      end else if (s_axil_bvalid && !s_axil_bready) begin
        b_stalled_q  <= 1'b1;
        held_bresp_q <= s_axil_bresp;
      end

      if (r_stalled_q) begin
        check(s_axil_rvalid,
              "RVALID dropped while RREADY was low");
        check((s_axil_rdata === held_rdata_q) &&
              (s_axil_rresp === held_rresp_q),
              "read response changed while RREADY was low");
        if (s_axil_rready) begin
          r_stalled_q <= 1'b0;
        end
      end else if (s_axil_rvalid && !s_axil_rready) begin
        r_stalled_q  <= 1'b1;
        held_rdata_q <= s_axil_rdata;
        held_rresp_q <= s_axil_rresp;
      end
    end
  end

  task automatic send_aw(input logic [ADDR_W-1:0] address);
    integer timeout;
    logic accepted;
    begin
      @(negedge clk_i);
      s_axil_awaddr  = address;
      s_axil_awprot  = 3'b010;
      s_axil_awvalid = 1'b1;
      timeout = 0;
      accepted = 1'b0;
      while (!accepted && (timeout < 40)) begin
        @(posedge clk_i);
        accepted = s_axil_awvalid && s_axil_awready;
        timeout = timeout + 1;
      end
      check(accepted, "AW channel timed out");
      @(negedge clk_i);
      s_axil_awvalid = 1'b0;
    end
  endtask

  task automatic send_w(
    input logic [31:0] data,
    input logic [3:0]  strb
  );
    integer timeout;
    logic accepted;
    begin
      @(negedge clk_i);
      s_axil_wdata  = data;
      s_axil_wstrb  = strb;
      s_axil_wvalid = 1'b1;
      timeout = 0;
      accepted = 1'b0;
      while (!accepted && (timeout < 40)) begin
        @(posedge clk_i);
        accepted = s_axil_wvalid && s_axil_wready;
        timeout = timeout + 1;
      end
      check(accepted, "W channel timed out");
      @(negedge clk_i);
      s_axil_wvalid = 1'b0;
    end
  endtask

  task automatic send_ar(input logic [ADDR_W-1:0] address);
    integer timeout;
    logic accepted;
    begin
      @(negedge clk_i);
      s_axil_araddr  = address;
      s_axil_arprot  = 3'b001;
      s_axil_arvalid = 1'b1;
      timeout = 0;
      accepted = 1'b0;
      while (!accepted && (timeout < 40)) begin
        @(posedge clk_i);
        accepted = s_axil_arvalid && s_axil_arready;
        timeout = timeout + 1;
      end
      check(accepted, "AR channel timed out");
      @(negedge clk_i);
      s_axil_arvalid = 1'b0;
    end
  endtask

  task automatic expect_no_cfg_request(
    input integer cycles,
    input string  case_name
  );
    integer cycle;
    begin
      for (cycle = 0; cycle < cycles; cycle = cycle + 1) begin
        @(posedge clk_i);
        #1;
        check(!cfg_req_valid_o,
              $sformatf("%s unexpectedly issued a cfg request", case_name));
      end
    end
  endtask

  task automatic accept_cfg_request(
    input logic                  expected_write,
    input logic [ADDR_W-1:0]     expected_addr,
    input logic [31:0]           expected_wdata,
    input logic [3:0]            expected_wstrb,
    input integer                stall_cycles,
    input string                 case_name
  );
    integer timeout;
    integer cycle;
    integer count_before;
    begin
      cfg_req_ready_i = 1'b0;
      timeout = 0;
      while (!cfg_req_valid_o && (timeout < 40)) begin
        @(negedge clk_i);
        timeout = timeout + 1;
      end
      check(cfg_req_valid_o,
            $sformatf("%s did not produce cfg VALID", case_name));

      for (cycle = 0; cycle < stall_cycles; cycle = cycle + 1) begin
        check(cfg_req_valid_o &&
              (cfg_req_write_o === expected_write) &&
              (cfg_req_addr_o  === expected_addr) &&
              (cfg_req_wdata_o === expected_wdata) &&
              (cfg_req_wstrb_o === expected_wstrb),
              $sformatf("%s cfg request changed during READY stall",
                        case_name));
        @(posedge clk_i);
        #1;
        @(negedge clk_i);
      end

      check(cfg_req_valid_o &&
            (cfg_req_write_o === expected_write) &&
            (cfg_req_addr_o  === expected_addr) &&
            (cfg_req_wdata_o === expected_wdata) &&
            (cfg_req_wstrb_o === expected_wstrb),
            $sformatf("%s cfg payload mismatch", case_name));

      count_before = cfg_req_handshakes;
      cfg_req_ready_i = 1'b1;
      @(posedge clk_i);
      #1;
      check(cfg_req_handshakes == count_before + 1,
            $sformatf("%s did not handshake exactly once", case_name));
      @(negedge clk_i);
      cfg_req_ready_i = 1'b0;
      check(!cfg_req_valid_o,
            $sformatf("%s cfg VALID remained after handshake", case_name));
    end
  endtask

  task automatic send_cfg_response(
    input logic [31:0] data,
    input logic        error,
    input string       case_name
  );
    integer timeout;
    integer count_before;
    begin
      timeout = 0;
      while (!cfg_rsp_ready_o && (timeout < 40)) begin
        @(negedge clk_i);
        timeout = timeout + 1;
      end
      check(cfg_rsp_ready_o,
            $sformatf("%s adapter never became ready for cfg response",
                      case_name));
      count_before = cfg_rsp_handshakes;
      @(negedge clk_i);
      cfg_rsp_rdata_i = data;
      cfg_rsp_error_i = error;
      cfg_rsp_valid_i = 1'b1;
      @(posedge clk_i);
      #1;
      check(cfg_rsp_handshakes == count_before + 1,
            $sformatf("%s cfg response did not handshake once", case_name));
      @(negedge clk_i);
      cfg_rsp_valid_i = 1'b0;
      cfg_rsp_rdata_i = '0;
      cfg_rsp_error_i = 1'b0;
    end
  endtask

  task automatic consume_b(
    input logic [1:0] expected_resp,
    input integer     hold_cycles,
    input string      case_name
  );
    integer cycle;
    integer timeout;
    begin
      s_axil_bready = 1'b0;
      timeout = 0;
      while (!s_axil_bvalid && (timeout < 40)) begin
        @(negedge clk_i);
        timeout = timeout + 1;
      end
      check(s_axil_bvalid && (s_axil_bresp === expected_resp),
            $sformatf("%s B response mismatch", case_name));
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        @(posedge clk_i);
        #1;
        check(s_axil_bvalid && (s_axil_bresp === expected_resp),
              $sformatf("%s B response was not stable", case_name));
      end
      @(negedge clk_i);
      s_axil_bready = 1'b1;
      @(posedge clk_i);
      #1;
      check(!s_axil_bvalid,
            $sformatf("%s B response did not retire", case_name));
      @(negedge clk_i);
      s_axil_bready = 1'b0;
    end
  endtask

  task automatic consume_r(
    input logic [31:0] expected_data,
    input logic [1:0]  expected_resp,
    input integer      hold_cycles,
    input string       case_name
  );
    integer cycle;
    integer timeout;
    begin
      s_axil_rready = 1'b0;
      timeout = 0;
      while (!s_axil_rvalid && (timeout < 40)) begin
        @(negedge clk_i);
        timeout = timeout + 1;
      end
      check(s_axil_rvalid &&
            (s_axil_rdata === expected_data) &&
            (s_axil_rresp === expected_resp),
            $sformatf("%s read response mismatch", case_name));
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        @(posedge clk_i);
        #1;
        check(s_axil_rvalid &&
              (s_axil_rdata === expected_data) &&
              (s_axil_rresp === expected_resp),
              $sformatf("%s read response was not stable", case_name));
      end
      @(negedge clk_i);
      s_axil_rready = 1'b1;
      @(posedge clk_i);
      #1;
      check(!s_axil_rvalid,
            $sformatf("%s read response did not retire", case_name));
      @(negedge clk_i);
      s_axil_rready = 1'b0;
    end
  endtask

  task automatic pulse_reset(input string case_name);
    begin
      @(negedge clk_i);
      rst_ni = 1'b0;
      #1;
      check(!s_axil_awready && !s_axil_wready && !s_axil_arready,
            $sformatf("%s exposed AXI ready during reset", case_name));
      check(!cfg_req_valid_o && !cfg_rsp_ready_o &&
            !s_axil_bvalid && !s_axil_rvalid,
            $sformatf("%s did not clear pending state during reset",
                      case_name));
      repeat (2) @(posedge clk_i);
      @(negedge clk_i);
      rst_ni = 1'b1;
      @(posedge clk_i);
      #1;
      check(s_axil_awready && s_axil_wready && s_axil_arready,
            $sformatf("%s did not recover ready after reset", case_name));
      check(!cfg_req_valid_o && !cfg_rsp_ready_o &&
            !s_axil_bvalid && !s_axil_rvalid,
            $sformatf("%s retained stale transaction after reset",
                      case_name));
    end
  endtask

  initial begin : p_timeout
    #500000;
    $fatal(1, "npu_axil_adapter_tb timeout");
  end

  initial begin : p_test
    clk_i             = 1'b0;
    rst_ni            = 1'b0;
    s_axil_awaddr     = '0;
    s_axil_awprot     = '0;
    s_axil_awvalid    = 1'b0;
    s_axil_wdata      = '0;
    s_axil_wstrb      = '0;
    s_axil_wvalid     = 1'b0;
    s_axil_bready     = 1'b0;
    s_axil_araddr     = '0;
    s_axil_arprot     = '0;
    s_axil_arvalid    = 1'b0;
    s_axil_rready     = 1'b0;
    cfg_req_ready_i   = 1'b0;
    cfg_rsp_valid_i   = 1'b0;
    cfg_rsp_rdata_i   = '0;
    cfg_rsp_error_i   = 1'b0;
    failures          = 0;

    repeat (4) @(posedge clk_i);
    @(negedge clk_i);
    rst_ni = 1'b1;
    @(posedge clk_i);
    #1;
    check(s_axil_awready && s_axil_wready && s_axil_arready,
          "adapter was not ready after reset");
    check(!cfg_req_valid_o && !cfg_rsp_ready_o &&
          !s_axil_bvalid && !s_axil_rvalid,
          "adapter reset state was not empty");

    // AW-first: an address alone must not issue a neutral request.  Once W
    // arrives, hold cfg READY low long enough to exercise payload stability.
    send_aw(12'h118);
    expect_no_cfg_request(2, "AW-only partial write");
    send_w(32'h1122_3344, 4'b0101);
    accept_cfg_request(1'b1, 12'h118, 32'h1122_3344, 4'b0101, 3,
                       "AW-first write");
    expect_no_cfg_request(2, "write waiting for cfg response");
    send_cfg_response(32'h0, 1'b0, "AW-first write");
    consume_b(OKAY, 3, "AW-first write");

    // W-first plus cfg error conversion to AXI SLVERR.
    send_w(32'hdead_beef, 4'b1110);
    expect_no_cfg_request(2, "W-only partial write");
    send_aw(12'h704);
    accept_cfg_request(1'b1, 12'h704, 32'hdead_beef, 4'b1110, 2,
                       "W-first write");
    send_cfg_response(32'h0, 1'b1, "W-first error write");
    consume_b(SLVERR, 2, "W-first error write");

    // Independent AW/W channels may both handshake on the same edge.
    fork
      send_aw(12'h70c);
      send_w(32'hc001_cafe, 4'b1111);
    join
    accept_cfg_request(1'b1, 12'h70c, 32'hc001_cafe, 4'b1111, 1,
                       "same-cycle write");
    send_cfg_response(32'h0, 1'b0, "same-cycle write");
    consume_b(OKAY, 1, "same-cycle write");

    // Normal read with cfg-ready and AXI-R backpressure.
    send_ar(12'h714);
    accept_cfg_request(1'b0, 12'h714, 32'h0, 4'h0, 4,
                       "normal read");
    send_cfg_response(32'h89ab_cdef, 1'b0, "normal read");
    consume_r(32'h89ab_cdef, OKAY, 3, "normal read");

    // A read-side cfg error must become RRESP=SLVERR without corrupting RDATA.
    send_ar(12'hf04);
    accept_cfg_request(1'b0, 12'hf04, 32'h0, 4'h0, 2,
                       "error read");
    send_cfg_response(32'h1357_9bdf, 1'b1, "error read");
    consume_r(32'h1357_9bdf, SLVERR, 2, "error read");

    // If a complete write and a read are buffered together, the documented
    // write priority must not lose the pending read.
    fork
      send_aw(12'h100);
      send_w(32'h0102_0304, 4'b1111);
      send_ar(12'h038);
    join
    accept_cfg_request(1'b1, 12'h100, 32'h0102_0304, 4'b1111, 2,
                       "simultaneous write/read write half");
    send_cfg_response(32'h0, 1'b0,
                      "simultaneous write/read write half");
    consume_b(OKAY, 2, "simultaneous write/read write half");
    accept_cfg_request(1'b0, 12'h038, 32'h0, 4'h0, 2,
                       "simultaneous write/read read half");
    send_cfg_response(32'h0001_4405, 1'b0,
                      "simultaneous write/read read half");
    consume_r(32'h0001_4405, OKAY, 2,
              "simultaneous write/read read half");

    // Reset must discard a half-collected write.
    send_aw(12'h128);
    expect_no_cfg_request(2, "partial write before reset");
    pulse_reset("partial AW reset");

    // Reset must also cancel an already accepted neutral request.  A late
    // response after reset is not accepted and must not create an AXI B.
    fork
      send_aw(12'h108);
      send_w(32'hfeed_face, 4'b1111);
    join
    accept_cfg_request(1'b1, 12'h108, 32'hfeed_face, 4'b1111, 1,
                       "inflight request before reset");
    check(cfg_rsp_ready_o,
          "adapter did not wait for response before inflight reset");
    pulse_reset("inflight cfg reset");
    @(negedge clk_i);
    cfg_rsp_valid_i = 1'b1;
    cfg_rsp_rdata_i = 32'hffff_ffff;
    cfg_rsp_error_i = 1'b0;
    repeat (2) begin
      @(posedge clk_i);
      #1;
      check(!cfg_rsp_ready_o && !s_axil_bvalid && !s_axil_rvalid,
            "stale post-reset cfg response was consumed");
    end
    @(negedge clk_i);
    cfg_rsp_valid_i = 1'b0;
    cfg_rsp_rdata_i = '0;

    // Reset while an AXI read response is held must clear RVALID and permit a
    // clean transaction afterwards.
    send_ar(12'h718);
    accept_cfg_request(1'b0, 12'h718, 32'h0, 4'h0, 1,
                       "read response before reset");
    send_cfg_response(32'ha5a5_5a5a, 1'b0,
                      "read response before reset");
    check(s_axil_rvalid && !s_axil_rready,
          "read response was not pending before reset");
    pulse_reset("pending R reset");

    // A final clean transaction proves no stale AW/W/AR/inflight ownership
    // survived any of the reset cases above.
    fork
      send_aw(12'h004);
      send_w(32'h0000_0001, 4'b0001);
    join
    accept_cfg_request(1'b1, 12'h004, 32'h0000_0001, 4'b0001, 2,
                       "post-reset recovery write");
    send_cfg_response(32'h0, 1'b0, "post-reset recovery write");
    consume_b(OKAY, 2, "post-reset recovery write");

    if (failures == 0) begin
      $display("npu_axil_adapter_tb PASS");
      $finish;
    end
    $fatal(1, "npu_axil_adapter_tb FAIL: %0d check(s) failed", failures);
  end

endmodule

`default_nettype wire
