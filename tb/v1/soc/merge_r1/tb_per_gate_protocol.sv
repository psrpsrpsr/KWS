// Adapted from imported SoC v4 directed tests for the current production tree.
`timescale 1ns/1ps

// Real PER root, CPU APB guard and CU master. The endpoints supply deliberate
// bus stalls and count every transfer. SYS and raw PER are unrelated clocks.
module tb_per_gate_protocol #(
  parameter integer SYS_HALF = 5,
  parameter integer PER_HALF = 41,
  parameter bit GATING = 1
);
  logic sys_clk = 0, raw_clk = 0, rst_n = 0, test_en = 0, sleep_allowed = 0;
  always #(SYS_HALF) sys_clk = ~sys_clk;
  always #(PER_HALF) raw_clk = ~raw_clk;

  logic per_clk, per_ready, cu_wake, apb_wake;
  logic sleep_req;
  logic [31:0] cg_value = 32'h8, cg_ack = 32'h8; // Bit 3 is the SYS I2S leaf.
  logic [15:0] resource_busy = 16'h0010; // SYS I2S ownership resource stays busy.
  logic req_valid = 0, req_ready, req_write = 0, rsp_valid, rsp_ready = 0;
  logic [31:0] req_addr = 0, req_data = 0, rsp_data;
  logic [1:0] rsp_resp;
  logic [31:0] awaddr, wdata, araddr;
  logic [3:0] wstrb;
  logic awvalid, wvalid, arvalid, bready, rready;
  logic awready = 0, wready = 0, arready = 0, bvalid = 0, rvalid = 0;
  logic psel = 0, penable = 0, pready, needs_per = 1;
  logic dev_psel, dev_penable, dev_pready = 0, dev_setup = 0;
  integer raw_edges = 0, per_edges = 0, aw_count = 0, w_count = 0, ar_count = 0;
  integer apb_setups = 0, apb_commits = 0, wake_checks = 0, checks = 0;
  time raw_rise_time, per_rise_time;

  soc_per_root_gate #(.PER_CLK_GATING_ENABLE(GATING)) u_root (
    .sys_clk_i(sys_clk), .sys_rst_ni(rst_n), .per_clk_raw_i(raw_clk),
    .per_rst_ni(rst_n), .test_en_i(test_en),
    .sleep_req_i(sleep_req),
    .per_clk_o(per_clk), .per_clk_ready_o(per_ready)
  );
  soc_per_sleep_guard #(.PER_CG_MASK(32'h000000f7), .PER_RESOURCE_MASK(16'h00ef)) u_guard (
    .sleep_ok_i(sleep_allowed), .wake_req_i(cu_wake || apb_wake),
    .cg_value_i(cg_value), .cg_ack_i(cg_ack), .resource_busy_i(resource_busy), .sleep_req_o(sleep_req)
  );
  soc_per_apb_gate u_apb (
    .clk_i(sys_clk), .rst_ni(rst_n), .per_clk_ready_i(per_ready),
    .access_requires_per_i(needs_per), .psel_i(psel), .penable_i(penable),
    .pready_i(dev_pready), .wake_req_o(apb_wake), .psel_o(dev_psel),
    .penable_o(dev_penable), .pready_o(pready)
  );
  kws_soc_ctrl_master #(.PER_CLK_GATING_ENABLE(GATING)) u_cu (
    .clk_i(sys_clk), .rst_ni(rst_n), .req_valid_i(req_valid), .req_ready_o(req_ready),
    .req_write_i(req_write), .req_addr_i(req_addr), .req_data_i(req_data),
    .rsp_valid_o(rsp_valid), .rsp_ready_i(rsp_ready), .rsp_data_o(rsp_data),
    .rsp_resp_o(rsp_resp), .idle_o(), .per_clk_ready_i(per_ready), .per_wake_req_o(cu_wake),
    .awaddr_o(awaddr), .wdata_o(wdata), .araddr_o(araddr), .wstrb_o(wstrb),
    .awvalid_o(awvalid), .wvalid_o(wvalid), .arvalid_o(arvalid),
    .bready_o(bready), .rready_o(rready), .awready_i(awready), .wready_i(wready),
    .arready_i(arready), .bvalid_i(bvalid), .rvalid_i(rvalid),
    .bresp_i(2'b10), .rresp_i(2'b00), .rdata_i(32'h89abcdef)
  );

  task automatic check(input logic ok, input string description);
    if (ok !== 1'b1) $fatal(1,"PROTOCOL_CHECK_FAIL %s",description);
    checks++;
  endtask

  always @(posedge raw_clk) begin
    raw_rise_time = $time;
    raw_edges++;
  end
  always @(posedge per_clk) begin
    per_rise_time = $time;
    #0.001;
    check(per_rise_time == raw_rise_time, "PER rising edge follows raw clock");
    per_edges++;
  end
  always @(negedge per_clk) begin
    if (per_edges > 0) check(($time - per_rise_time) == PER_HALF, "PER high pulse width");
  end

  always @(posedge sys_clk) begin
    if (!rst_n) dev_setup <= 0;
    else begin
      if (cu_wake && !per_ready)
        check(!awvalid && !wvalid && !arvalid && !bready && !rready,
              "PER command cannot reach AXI before root ready");
      if (awvalid && awready) aw_count++;
      if (wvalid && wready) w_count++;
      if (arvalid && arready) ar_count++;
      if (needs_per && !per_ready)
        check(!dev_psel && !pready, "off-clock APB access blocked upstream and downstream");
      if (dev_psel && !dev_penable) begin
        check(!dev_setup, "APB setup appears exactly once before ACCESS");
        dev_setup <= 1;
        apb_setups++;
      end
      if (dev_psel && dev_penable) begin
        check(dev_setup, "downstream APB ACCESS has a preceding SETUP");
        if (dev_pready) begin
          dev_setup <= 0;
          apb_commits++;
        end
      end
    end
  end

  task automatic verify_off;
    integer before_raw, before_per;
    wait (!per_ready);
    repeat (12) @(negedge raw_clk);
    before_raw = raw_edges;
    before_per = per_edges;
    repeat (5) @(negedge raw_clk);
    check(!per_ready && !per_clk && per_edges == before_per && raw_edges - before_raw == 5,
          "raw clock continues while the root output stops low");
  endtask

  task automatic offer(input logic write_cmd, input logic [31:0] address);
    @(negedge sys_clk);
    check(req_ready, "master ready before local request");
    req_valid = 1;
    req_write = write_cmd;
    req_addr = address;
    req_data = 32'h12345678;
    @(negedge sys_clk);
    req_valid = 0;
    req_write = !write_cmd;
    req_addr = 32'hdeadbeec;
    req_data = 32'h0;
    check(!req_ready, "accepted request survives withdrawal and source quiesce");
  endtask

  task automatic retire(input logic wake_expected, input logic [1:0] response,
                        input logic [31:0] data);
    wait (rsp_valid);
    repeat (4) begin
      @(negedge sys_clk);
      check(rsp_valid && !req_ready && cu_wake == wake_expected &&
            rsp_resp == response && rsp_data == data, "local response held until retirement");
    end
    rsp_ready = 1;
    @(negedge sys_clk);
    rsp_ready = 0;
    check(!rsp_valid && req_ready && !cu_wake, "retirement releases the wake hold");
  endtask

  task automatic write_cmd(input logic [31:0] address, input logic w_first);
    integer a_before, w_before, edges_before;
    a_before = aw_count;
    w_before = w_count;
    edges_before = per_edges;
    offer(1, address);
    check(cu_wake == GATING, "resource write wake classification");
    wait (awvalid && wvalid);
    check(per_ready && (!GATING || per_edges > edges_before), "fresh PER edge precedes CU AXI write");
    wake_checks++;
    repeat (3) begin
      @(negedge sys_clk);
      check(awvalid && wvalid && awaddr == address && wdata == 32'h12345678 && wstrb == 4'hf,
            "latched write address and data stable under independent backpressure");
    end
    awready = !w_first;
    wready = w_first;
    @(negedge sys_clk);
    awready = 0;
    wready = 0;
    repeat (4) begin
      @(negedge sys_clk);
      check(awvalid == w_first && wvalid == !w_first && !bready && cu_wake == GATING,
            "only the unaccepted AXI write half remains pending");
    end
    awready = w_first;
    wready = !w_first;
    @(negedge sys_clk);
    awready = 0;
    wready = 0;
    repeat (4) begin
      @(negedge sys_clk);
      check(bready && !awvalid && !wvalid && !rsp_valid && cu_wake == GATING,
            "wake holds through B response latency");
    end
    bvalid = 1;
    @(negedge sys_clk);
    bvalid = 0;
    retire(GATING, 2'b10, 0);
    check(aw_count == a_before + 1 && w_count == w_before + 1,
          "one AXI write address and one data transfer");
  endtask

  task automatic read_cmd(input logic [31:0] address, input logic expect_wake);
    integer before_ar, before_per;
    before_ar = ar_count;
    before_per = per_edges;
    offer(0, address);
    check(cu_wake == expect_wake, "read wake classification");
    wait (arvalid);
    if (expect_wake) begin
      check(per_ready && per_edges > before_per, "fresh PER edge precedes CU AXI read");
      wake_checks++;
    end
    repeat (4) begin
      @(negedge sys_clk);
      check(arvalid && araddr == address && !rready, "read address stable until handshake");
    end
    arready = 1;
    @(negedge sys_clk);
    arready = 0;
    repeat (4) begin
      @(negedge sys_clk);
      check(!arvalid && rready && !rsp_valid && cu_wake == expect_wake, "wake holds through R latency");
    end
    rvalid = 1;
    @(negedge sys_clk);
    rvalid = 0;
    retire(expect_wake, 0, 32'h89abcdef);
    check(ar_count == before_ar + 1, "one AXI read address transfer");
    if (GATING && !expect_wake)
      check(!per_ready && per_edges == before_per, "SYS-only read leaves PER stopped");
  endtask

  task automatic apb_access(input logic start_sleep, input logic requires_per);
    integer before_setups, before_commits;
    before_setups = apb_setups;
    before_commits = apb_commits;
    @(negedge sys_clk);
    needs_per = requires_per;
    psel = 1;
    if (start_sleep) sleep_allowed = 1;
    @(negedge sys_clk);
    penable = 1;
    repeat (4) begin
      @(negedge sys_clk);
      check(!pready && apb_wake == requires_per, "APB stalls and holds wake until completion");
    end
    wait (dev_psel && dev_penable);
    @(negedge sys_clk);
    dev_pready = 1;
    @(posedge sys_clk);
    check(pready, "APB completion reaches upstream on downstream side effect");
    @(negedge sys_clk);
    psel = 0;
    penable = 0;
    dev_pready = 0;
    check(apb_setups == before_setups + 1 && apb_commits == before_commits + 1,
          "exactly one APB setup and side effect");
  endtask

  initial begin : campaign
    integer before_edges, before_missed;
    repeat (8) @(negedge sys_clk);
    rst_n = 1;
    wait (per_ready);
    @(negedge sys_clk);
    if (GATING) begin
      apb_access(1, 1);  // CPU setup wins over sleep becoming eligible that cycle.
      verify_off();
      @(negedge sys_clk);
      cg_value[0] = 1;
      wait (per_ready);
      repeat (8) @(negedge raw_clk);
      check(per_ready && !sleep_req, "PER CG VALUE independently keeps root awake");
      @(negedge sys_clk);
      cg_ack[0] = 1;
      cg_value[0] = 0;
      repeat (8) @(negedge raw_clk);
      check(per_ready && !sleep_req, "PER CG ACK independently blocks closing");
      @(negedge sys_clk);
      cg_ack[0] = 0;
      resource_busy[0] = 1;
      repeat (8) @(negedge raw_clk);
      check(per_ready && !sleep_req, "busy PER resource blocks closing");
      @(negedge sys_clk);
      resource_busy[0] = 0;
      verify_off();  // SYS I2S VALUE, ACK and resource busy stayed high throughout.
      apb_access(0, 0);  // An always-SYS decode can complete with PER stopped.
      verify_off();
      apb_access(0, 1);  // CPU SETUP arrives while off and must be replayed.
      verify_off();
      read_cmd(32'h1a107090, 0);
      offer(0, 32'h1a102201);
      check(!cu_wake && !arvalid, "malformed request cannot wake or reach AXI");
      retire(0, 2'b10, 0);
      write_cmd(32'h1a102224, 0);  // Actual CU I2S clock configuration address.
      verify_off();
      write_cmd(32'h1a107080, 1);
      verify_off();
      write_cmd(32'h1a107084, 0);
      verify_off();
      write_cmd(32'h1a107420, 1);
      verify_off();
      write_cmd(32'h1a107424, 0);
      verify_off();
      read_cmd(32'h1a102254, 1);  // Actual CU I2S status address.
      verify_off();

      @(negedge sys_clk);
      test_en = 1;
      wait (per_ready);
      @(negedge raw_clk);
      before_edges = per_edges;
      repeat (8) @(negedge raw_clk);
      check(per_edges - before_edges == 8, "DFT forces every raw PER pulse through");
      @(negedge sys_clk);
      test_en = 0;
      verify_off();

      // Withdraw sleep while the root is closing, before the raw-domain
      // four-cycle close flush completes. The old ready must not reopen it.
      @(negedge sys_clk);
      sleep_allowed = 0;
      wait (per_ready);
      @(negedge sys_clk);
      sleep_allowed = 1;
      wait (!per_ready);
      #0.001;
      before_missed = raw_edges - per_edges;
      apb_access(0, 1);
      check(raw_edges - per_edges > before_missed, "closing wake waits for closed ACK before reopening");
      verify_off();

      offer(1, 32'h1a102250);
      check(cu_wake, "pending command asserts wake before reset");
      rst_n = 0;
      #0.001;
      check(!cu_wake && !awvalid && !wvalid && !arvalid && !rsp_valid,
            "reset clears pending wake and all bus handshakes");
      repeat (8) @(negedge raw_clk);
      before_edges = per_edges;
      repeat (4) @(negedge raw_clk);
      check(per_edges - before_edges == 4, "reset forces the actual PER gate open");
      @(negedge sys_clk);
      sleep_allowed = 0;
      rst_n = 1;
      wait (per_ready);
      check(req_ready && !cu_wake && !rsp_valid, "reset command does not reappear");
    end else begin
      sleep_allowed = 1;
      @(negedge raw_clk);
      before_edges = per_edges;
      repeat (8) @(negedge raw_clk);
      check(per_ready && per_edges - before_edges == 8, "disabled gate is clock and ready passthrough");
      write_cmd(32'h1a102224, 1);
      read_cmd(32'h1a102254, 0);
      apb_access(0, 1);
    end
    $display("PER_GATE_PROTOCOL_PASS checks=%0d wake_checks=%0d apb_setups=%0d apb_commits=%0d aw=%0d w=%0d ar=%0d", checks, wake_checks, apb_setups, apb_commits, aw_count, w_count, ar_count);
    $finish;
  end

  initial begin
    #200000;
    $fatal(1,"PROTOCOL_WATCHDOG ready=%b wake=%b apb=%b/%b",per_ready,cu_wake,dev_psel,dev_penable);
  end
endmodule
