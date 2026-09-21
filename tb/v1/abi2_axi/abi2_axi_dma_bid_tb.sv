`timescale 1ns/1ps

module abi2_axi_dma_bid_tb;
  import abi2_runtime_pkg::*;

  localparam logic [1:0] AXI_RESP_OKAY   = 2'b00;
  localparam logic [1:0] AXI_RESP_SLVERR = 2'b10;

  logic clk_i;
  logic rst_ni;
  logic flush_i;

  logic        job_valid_i;
  logic        job_ready_o;
  logic [63:0] job_input_addr_i;
  logic [63:0] job_output_addr_i;
  logic        abort_i;
  logic        core_completion_valid_i;
  logic        core_completion_success_i;

  logic        input_valid_o;
  logic        input_ready_i;
  logic [63:0] input_data_o;
  logic [7:0]  input_keep_o;
  logic        input_last_o;

  logic        output_valid_i;
  logic        output_ready_o;
  logic [63:0] output_data_i;
  logic [7:0]  output_keep_i;
  logic        output_last_i;

  logic                  result_valid_o;
  logic                  result_ready_i;
  abi2_runtime_error_t   result_error_o;
  logic [63:0]           result_error_address_o;
  logic                  transport_abort_o;
  logic                  busy_o;
  logic                  axi_outstanding_o;

  logic [0:0]  m_axi_arid;
  logic [63:0] m_axi_araddr;
  logic [7:0]  m_axi_arlen;
  logic [2:0]  m_axi_arsize;
  logic [1:0]  m_axi_arburst;
  logic        m_axi_arlock;
  logic [3:0]  m_axi_arcache;
  logic [2:0]  m_axi_arprot;
  logic [3:0]  m_axi_arqos;
  logic        m_axi_arvalid;
  logic        m_axi_arready;
  logic [0:0]  m_axi_rid;
  logic [63:0] m_axi_rdata;
  logic [1:0]  m_axi_rresp;
  logic        m_axi_rlast;
  logic        m_axi_rvalid;
  logic        m_axi_rready;

  logic [0:0]  m_axi_awid;
  logic [63:0] m_axi_awaddr;
  logic [7:0]  m_axi_awlen;
  logic [2:0]  m_axi_awsize;
  logic [1:0]  m_axi_awburst;
  logic        m_axi_awlock;
  logic [3:0]  m_axi_awcache;
  logic [2:0]  m_axi_awprot;
  logic [3:0]  m_axi_awqos;
  logic        m_axi_awvalid;
  logic        m_axi_awready;
  logic [63:0] m_axi_wdata;
  logic [7:0]  m_axi_wstrb;
  logic        m_axi_wlast;
  logic        m_axi_wvalid;
  logic        m_axi_wready;
  logic [0:0]  m_axi_bid;
  logic [1:0]  m_axi_bresp;
  logic        m_axi_bvalid;
  logic        m_axi_bready;

  int unsigned checks;
  int unsigned input_beats_seen;
  int unsigned write_beats_seen;

  abi2_axi_dma #(
    .INPUT_BYTES_P  (24),
    .OUTPUT_BYTES_P (16)
  ) dut (
    .clk_i,
    .rst_ni,
    .flush_i,
    .job_valid_i,
    .job_ready_o,
    .job_input_addr_i,
    .job_output_addr_i,
    .abort_i,
    .core_completion_valid_i,
    .core_completion_success_i,
    .input_valid_o,
    .input_ready_i,
    .input_data_o,
    .input_keep_o,
    .input_last_o,
    .output_valid_i,
    .output_ready_o,
    .output_data_i,
    .output_keep_i,
    .output_last_i,
    .result_valid_o,
    .result_ready_i,
    .result_error_o,
    .result_error_address_o,
    .transport_abort_o,
    .busy_o,
    .axi_outstanding_o,
    .m_axi_arid,
    .m_axi_araddr,
    .m_axi_arlen,
    .m_axi_arsize,
    .m_axi_arburst,
    .m_axi_arlock,
    .m_axi_arcache,
    .m_axi_arprot,
    .m_axi_arqos,
    .m_axi_arvalid,
    .m_axi_arready,
    .m_axi_rid,
    .m_axi_rdata,
    .m_axi_rresp,
    .m_axi_rlast,
    .m_axi_rvalid,
    .m_axi_rready,
    .m_axi_awid,
    .m_axi_awaddr,
    .m_axi_awlen,
    .m_axi_awsize,
    .m_axi_awburst,
    .m_axi_awlock,
    .m_axi_awcache,
    .m_axi_awprot,
    .m_axi_awqos,
    .m_axi_awvalid,
    .m_axi_awready,
    .m_axi_wdata,
    .m_axi_wstrb,
    .m_axi_wlast,
    .m_axi_wvalid,
    .m_axi_wready,
    .m_axi_bid,
    .m_axi_bresp,
    .m_axi_bvalid,
    .m_axi_bready
  );

  always #5 clk_i = ~clk_i;

  task automatic check(input logic condition, input string message);
    begin
      checks = checks + 1;
      if (condition !== 1'b1)
        $fatal(1, "abi2_axi_dma_bid_tb check %0d failed: %s", checks, message);
    end
  endtask

  task automatic wait_cycles(input int unsigned count);
    int unsigned index;
    begin
      for (index = 0; index < count; index = index + 1)
        @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask

  task automatic wait_for_job_ready;
    int unsigned timeout;
    begin
      timeout = 0;
      while (!job_ready_o) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for job_ready_o");
      end
    end
  endtask

  task automatic launch_job(
    input logic [63:0] input_address,
    input logic [63:0] output_address
  );
    begin
      wait_for_job_ready();
      job_input_addr_i  = input_address;
      job_output_addr_i = output_address;
      job_valid_i       = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      job_valid_i = 1'b0;
      check(busy_o, "DMA did not become busy after accepting a job");
    end
  endtask

  task automatic expect_ar(
    input logic [63:0] expected_address,
    input logic [7:0] expected_len
  );
    int unsigned timeout;
    begin
      timeout = 0;
      while (!m_axi_arvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for ARVALID");
      end
      check(m_axi_araddr == expected_address, "unexpected AXI read address");
      check(m_axi_arlen == expected_len, "unexpected AXI read burst length");
      check(m_axi_arid == 1'b0, "read ID must be zero");
      check(m_axi_arsize == 3'd3, "read beat size must be 64 bits");
      check(m_axi_arburst == 2'b01, "read burst must be INCR");
      check(!m_axi_arlock, "read LOCK must be low");
      check(m_axi_arcache == 4'b0011, "read CACHE attributes changed");
      check(m_axi_arprot == 3'b000, "read PROT attributes changed");
      check(m_axi_arqos == 4'b0000, "read QOS attributes changed");
      @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask

  task automatic wait_for_stalled_ar;
    int unsigned timeout;
    begin
      check(!m_axi_arready,
            "AR stability helper requires ARREADY backpressure");
      timeout = 0;
      while (!m_axi_arvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for stalled ARVALID");
      end
    end
  endtask

  task automatic check_ar_held(
    input logic [63:0] expected_address,
    input logic [7:0] expected_len
  );
    begin
      check(m_axi_arvalid, "ARVALID was withdrawn under backpressure");
      check(m_axi_araddr == expected_address,
            "ARADDR changed under backpressure");
      check(m_axi_arlen == expected_len, "ARLEN changed under backpressure");
      check(m_axi_arid == 1'b0 && m_axi_arsize == 3'd3 &&
            m_axi_arburst == 2'b01 && !m_axi_arlock &&
            m_axi_arcache == 4'b0011 && m_axi_arprot == 3'b000 &&
            m_axi_arqos == 4'b0000,
            "AR sideband payload changed under backpressure");
    end
  endtask

  task automatic send_r_beat(
    input logic [63:0] data,
    input logic [1:0] response,
    input logic last,
    input logic expect_forward,
    input logic expect_command_last
  );
    int unsigned timeout;
    begin
      m_axi_rid    = 1'b0;
      m_axi_rdata  = data;
      m_axi_rresp  = response;
      m_axi_rlast  = last;
      m_axi_rvalid = 1'b1;
      #1;
      timeout = 0;
      while (!m_axi_rready) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for RREADY");
      end
      check(input_valid_o == expect_forward,
            "read beat forwarding decision was incorrect");
      if (expect_forward) begin
        check(input_data_o == data, "forwarded input data changed");
        check(input_keep_o == 8'hff, "forwarded input keep was not full-width");
        check(input_last_o == expect_command_last,
              "forwarded input command LAST was incorrect");
      end
      @(posedge clk_i);
      @(negedge clk_i);
      m_axi_rvalid = 1'b0;
      m_axi_rlast  = 1'b0;
      if (expect_forward)
        input_beats_seen = input_beats_seen + 1;
    end
  endtask

  task automatic expect_aw(
    input logic [63:0] expected_address,
    input logic [7:0] expected_len
  );
    int unsigned timeout;
    begin
      timeout = 0;
      while (!m_axi_awvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for AWVALID");
      end
      check(m_axi_awaddr == expected_address, "unexpected AXI write address");
      check(m_axi_awlen == expected_len, "unexpected AXI write burst length");
      check(m_axi_awid == 1'b0, "write ID must be zero");
      check(m_axi_awsize == 3'd3, "write beat size must be 64 bits");
      check(m_axi_awburst == 2'b01, "write burst must be INCR");
      check(!m_axi_awlock, "write LOCK must be low");
      check(m_axi_awcache == 4'b0011, "write CACHE attributes changed");
      check(m_axi_awprot == 3'b000, "write PROT attributes changed");
      check(m_axi_awqos == 4'b0000, "write QOS attributes changed");
      @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask

  task automatic wait_for_stalled_aw;
    int unsigned timeout;
    begin
      check(!m_axi_awready,
            "AW stability helper requires AWREADY backpressure");
      timeout = 0;
      while (!m_axi_awvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for stalled AWVALID");
      end
    end
  endtask

  task automatic check_aw_held(
    input logic [63:0] expected_address,
    input logic [7:0] expected_len
  );
    begin
      check(m_axi_awvalid, "AWVALID was withdrawn under backpressure");
      check(m_axi_awaddr == expected_address,
            "AWADDR changed under backpressure");
      check(m_axi_awlen == expected_len, "AWLEN changed under backpressure");
      check(m_axi_awid == 1'b0 && m_axi_awsize == 3'd3 &&
            m_axi_awburst == 2'b01 && !m_axi_awlock &&
            m_axi_awcache == 4'b0011 && m_axi_awprot == 3'b000 &&
            m_axi_awqos == 4'b0000,
            "AW sideband payload changed under backpressure");
    end
  endtask

  task automatic check_w_held(
    input logic [63:0] expected_data,
    input logic [7:0] expected_strb,
    input logic expected_last
  );
    begin
      check(m_axi_wvalid, "WVALID was withdrawn under backpressure");
      check(m_axi_wdata == expected_data, "WDATA changed under backpressure");
      check(m_axi_wstrb == expected_strb,
            "WSTRB changed under backpressure");
      check(m_axi_wlast == expected_last,
            "WLAST changed under backpressure");
    end
  endtask

  task automatic expect_padding_w(input logic expected_last);
    int unsigned timeout;
    begin
      timeout = 0;
      while (!m_axi_wvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for cancel padding W");
      end
      check_w_held(64'b0, 8'b0, expected_last);
      @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask

  task automatic drop_output_beat(
    input logic [63:0] data,
    input logic command_last
  );
    int unsigned timeout;
    begin
      output_data_i  = data;
      output_keep_i  = 8'hff;
      output_last_i  = command_last;
      output_valid_i = 1'b1;
      #1;
      timeout = 0;
      while (!output_ready_o) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out draining core output");
      end
      @(posedge clk_i);
      @(negedge clk_i);
      output_valid_i = 1'b0;
      output_last_i  = 1'b0;
    end
  endtask

  task automatic send_output_beat(
    input logic [63:0] data,
    input logic command_last,
    input logic burst_last
  );
    int unsigned timeout;
    begin
      output_data_i  = data;
      output_keep_i  = 8'hff;
      output_last_i  = command_last;
      output_valid_i = 1'b1;
      #1;
      timeout = 0;
      while (!output_ready_o) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for output_ready_o");
      end
      // The bridge first accepts the core beat into a holding register, then
      // presents a stable AXI W payload independently of WREADY.
      @(posedge clk_i);
      @(negedge clk_i);
      output_valid_i = 1'b0;
      output_last_i  = 1'b0;
      timeout = 0;
      while (!m_axi_wvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for WVALID");
      end
      check(m_axi_wdata == data, "AXI WDATA changed core output data");
      check(m_axi_wstrb == 8'hff, "AXI WSTRB must cover a full 64-bit beat");
      check(m_axi_wlast == burst_last, "AXI WLAST did not match burst boundary");
      @(posedge clk_i);
      @(negedge clk_i);
      write_beats_seen = write_beats_seen + 1;
    end
  endtask

  task automatic send_b(input logic [1:0] response);
    int unsigned timeout;
    begin
      m_axi_bid    = 1'b0;
      m_axi_bresp  = response;
      m_axi_bvalid = 1'b1;
      timeout = 0;
      while (!m_axi_bready) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_bid_tb timed out waiting for BREADY");
      end
      @(posedge clk_i);
      @(negedge clk_i);
      m_axi_bvalid = 1'b0;
    end
  endtask

  task automatic consume_result;
    begin
      result_ready_i = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      result_ready_i = 1'b0;
      check(!result_valid_o, "result did not retire after ready handshake");
    end
  endtask

  integer split_case, response_case, core_done_case, window_case, first_error, terminal_count=0;
  logic [63:0] output_base;
  always @(posedge clk_i) if(rst_ni && result_valid_o && result_ready_i) terminal_count++;
  initial begin #100000; $fatal(1,"BID probe timeout"); end
  initial begin
    clk_i                    = 1'b0;
    rst_ni                   = 1'b0;
    flush_i                  = 1'b0;
    job_valid_i              = 1'b0;
    job_input_addr_i         = 64'b0;
    job_output_addr_i        = 64'b0;
    abort_i                  = 1'b0;
    core_completion_valid_i  = 1'b0;
    core_completion_success_i = 1'b1;
    input_ready_i            = 1'b1;
    output_valid_i           = 1'b0;
    output_data_i            = 64'b0;
    output_keep_i            = 8'hff;
    output_last_i            = 1'b0;
    result_ready_i           = 1'b0;
    m_axi_arready            = 1'b1;
    m_axi_rid                = 1'b0;
    m_axi_rdata              = 64'b0;
    m_axi_rresp              = AXI_RESP_OKAY;
    m_axi_rlast              = 1'b0;
    m_axi_rvalid             = 1'b0;
    m_axi_awready            = 1'b1;
    m_axi_wready             = 1'b1;
    m_axi_bid                = 1'b0;
    m_axi_bresp              = AXI_RESP_OKAY;
    m_axi_bvalid             = 1'b0;
    checks                   = 0;
    input_beats_seen         = 0;
    write_beats_seen         = 0;

    repeat (4) @(posedge clk_i);
    @(negedge clk_i);
    check(!job_ready_o, "job_ready_o asserted while reset was active");
    rst_ni = 1'b1;
    wait_cycles(2);
    check(job_ready_o, "job_ready_o did not assert after reset");
    check(!busy_o && !axi_outstanding_o && !result_valid_o,
          "DMA was not quiescent after reset");



    split_case=0; response_case=0; window_case=0; first_error=0;
    if(!$value$plusargs("SPLIT=%d",split_case)) split_case=0;
    if(!$value$plusargs("LATE_RESP=%d",response_case)) response_case=0;
    if(!$value$plusargs("WINDOW=%d",window_case)) window_case=0;
    if(!$value$plusargs("FIRST=%d",first_error)) first_error=0;
    check(window_case>=0 && window_case<=4,"invalid window");
    output_base=split_case?64'h2345678900004ff8:64'h2345678900004000;
    launch_job(64'h1234567800003000,output_base);
    expect_ar(64'h1234567800003000,8'd2);
    for(int i=0;i<3;i++) send_r_beat(64'h1000+i,AXI_RESP_OKAY,i==2,1,i==2);
    output_valid_i=1;
    expect_aw(output_base,split_case?0:1);
    if(first_error) begin
      output_keep_i=0; output_last_i=0; output_valid_i=1;
      #1; check(output_ready_o,"bad core beat not accepted");
      @(posedge clk_i); @(negedge clk_i); output_valid_i=0; output_keep_i=8'hff;
      expect_padding_w(split_case!=0);
      if(!split_case) expect_padding_w(1);
    end else begin
      send_output_beat(64'h123456789abcdef0,0,split_case!=0);
      if(!split_case) send_output_beat(64'h0000000012345678,1,1);
    end
    core_completion_valid_i=0;
    check(axi_outstanding_o && !result_valid_o && m_axi_bready,"original B not outstanding");
    m_axi_bid=1; m_axi_bresp=2; m_axi_bvalid=1;
    @(posedge clk_i); @(negedge clk_i); m_axi_bvalid=0;
    wait_cycles(2);
    check(axi_outstanding_o && busy_o && !job_ready_o && !result_valid_o,
          "foreign BID released owner or skipped core closure");
    check(result_error_o.detail==(first_error?8'h21:8'h24) &&
          result_error_address_o==output_base,"first fault changed");
    check(!m_axi_awvalid && !m_axi_wvalid,"new write escaped poisoned owner");
    // Another wrong BID cannot release ownership or replace the diagnosis.
    m_axi_bid=1; m_axi_bresp=0; m_axi_bvalid=1;
    #1; check(m_axi_bready,"wrong BID drain stalled");
    @(posedge clk_i); @(negedge clk_i); m_axi_bvalid=0;
    check(axi_outstanding_o && !job_ready_o,"repeated wrong BID released owner");
    if(window_case==3) begin
      send_b(response_case);
      check(!axi_outstanding_o && !job_ready_o && !result_valid_o,
            "matching B before core closure mishandled");
    end
    if(split_case || first_error) drop_output_beat(64'h0000000012345678,1);
    else core_completion_valid_i=1;
    wait_cycles(2);
    check(result_valid_o && result_error_o.error_class==ABI2_RUNTIME_ERROR_PROTOCOL &&
          result_error_o.detail==(first_error?8'h21:8'h24),"fault result missing");
    if(window_case==4) begin
      result_ready_i=1; wait_cycles(1); result_ready_i=0;
      check(axi_outstanding_o && !job_ready_o && terminal_count==1,"reported error lost owner");
      // Standalone DMA test models coordinated fabric recovery, not a live slave reset.
      flush_i=1; wait_cycles(2); flush_i=0; wait_cycles(2);
    end else begin
      if(window_case==2) begin result_ready_i=1; wait_cycles(1); result_ready_i=0; end
      if(window_case==1) result_ready_i=1;
      if(window_case!=3) send_b(response_case);
      if(window_case==1) result_ready_i=0;
      wait_cycles(2);
      check(!axi_outstanding_o,"matching BID failed to retire owner");
      if(window_case==0 || window_case==3) begin
        check(result_valid_o && !job_ready_o && result_error_o.detail==(first_error?8'h21:8'h24),
              "pending result changed or allowed new job");
        consume_result();
      end
    end
    wait_cycles(2);
    check(job_ready_o && !busy_o && !axi_outstanding_o && !result_valid_o && terminal_count==1,
          "write poison did not retire exactly once");
    core_completion_valid_i=0;
    launch_job(64'h1234567800005000,64'h2345678900006000);
    expect_ar(64'h1234567800005000,8'd2);
    for(int i=0;i<3;i++) send_r_beat(64'h2000+i,AXI_RESP_OKAY,i==2,1,i==2);
    output_valid_i=1;
    expect_aw(64'h2345678900006000,1);
    send_output_beat(64'h1122334455667788,0,0);
    send_output_beat(64'h0000000099aabbcc,1,1);
    core_completion_valid_i=1;
    wait_cycles(2);
    check(axi_outstanding_o && !result_valid_o,"second job did not wait for B");
    // Old ownership has been resolved; this is the second job's own response.
    send_b(AXI_RESP_OKAY);
    check(result_valid_o && result_error_o.error_class==ABI2_RUNTIME_ERROR_NONE,
          "new job did not complete from its own B");
    consume_result();
    check(job_ready_o && !busy_o && terminal_count==2,"second terminal accounting");
    flush_i=1; wait_cycles(2); flush_i=0;
    $display("D12_UNIT_PASS split=%0d late_resp=%0d window=%0d first=%0d checks=%0d terminal=2",split_case,response_case,window_case,first_error,checks);
    $finish;
  end
endmodule
