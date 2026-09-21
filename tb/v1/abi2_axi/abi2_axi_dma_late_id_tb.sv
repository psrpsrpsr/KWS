`timescale 1ns/1ps

module abi2_axi_dma_late_id_tb;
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
    .INPUT_BYTES_P  (4040),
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
        $fatal(1, "abi2_axi_dma_late_id_tb check %0d failed: %s", checks, message);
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
          $fatal(1, "abi2_axi_dma_late_id_tb timed out waiting for job_ready_o");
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
          $fatal(1, "abi2_axi_dma_late_id_tb timed out waiting for ARVALID");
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
          $fatal(1, "abi2_axi_dma_late_id_tb timed out waiting for stalled ARVALID");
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
          $fatal(1, "abi2_axi_dma_late_id_tb timed out waiting for RREADY");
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

  integer window_mode, first_resp, late_resp;
  integer terminal_count=0;
  always @(posedge clk_i) if(rst_ni && result_valid_o && result_ready_i) terminal_count++;
  initial begin #100000; $fatal(1,"D10 watchdog"); end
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



    window_mode=0; first_resp=0; late_resp=0;
    if(!$value$plusargs("WINDOW=%d",window_mode)) window_mode=0;
    if(!$value$plusargs("FIRST_RESP=%d",first_resp)) first_resp=0;
    if(!$value$plusargs("LATE_RESP=%d",late_resp)) late_resp=0;
    check(window_mode>=0 && window_mode<=2,"invalid window");
    launch_job(64'h1234567800001000,64'h2345678900002000);
    expect_ar(64'h1234567800001000,8'd15);
    for(int i=0;i<16;i++) begin
      if(i==15) input_ready_i=0;
      send_r_beat(64'h1000+i,(i==0 && first_resp)?AXI_RESP_SLVERR:AXI_RESP_OKAY,
                  0,(!first_resp && i<15),0);
    end
    core_completion_valid_i=1; core_completion_success_i=0;
    wait_cycles(2);
    check(result_valid_o && busy_o && axi_outstanding_o && !job_ready_o,"missing last hold");
    if(window_mode==2) begin
      result_ready_i=1; wait_cycles(1); result_ready_i=0;
    end
    // Wrong-ID LAST coincides with result consumption in window 1.
    result_ready_i=(window_mode==1);
    m_axi_rid=1; m_axi_rresp=2; m_axi_rlast=1; m_axi_rvalid=1;
    #1; check(m_axi_rready && !input_valid_o,"wrong ID must drain, never forward");
    @(posedge clk_i); @(negedge clk_i);
    m_axi_rvalid=0; m_axi_rlast=0; result_ready_i=0;
    check(busy_o && axi_outstanding_o && !job_ready_o,"wrong RID released owner");
    check(result_error_o.error_class==ABI2_RUNTIME_ERROR_PROTOCOL &&
          result_error_o.detail==(first_resp?8'h13:8'h12) &&
          result_error_address_o==(first_resp?64'h1234567800001000:64'h1234567800001078),
          "wrong RID overwrote first diagnostic");
    check(terminal_count==(window_mode==0?0:1) &&
          result_valid_o==(window_mode==0),"result duplication/loss");
    job_valid_i=1;
    repeat(8) begin
      wait_cycles(1);
      check(!job_ready_o && busy_o && axi_outstanding_o && !m_axi_arvalid && !m_axi_awvalid,
            "new job accepted during wrong-ID hold");
    end
    job_valid_i=0;
    // Even another wrong-ID non-LAST beat must not release the old owner.
    m_axi_rvalid=1; m_axi_rlast=0;
    @(posedge clk_i); @(negedge clk_i); m_axi_rvalid=0;
    check(busy_o && axi_outstanding_o && !job_ready_o,"wrong ID non-LAST released owner");
    $display("D10_RETAIN window=%0d first=%0d late_resp=%0d wrong_beats=2 owner=1 ready=0",window_mode,first_resp,late_resp);
    m_axi_rid=0; m_axi_rresp=late_resp; m_axi_rlast=1; m_axi_rvalid=1;
    #1; check(m_axi_rready && !input_valid_o,"matching late beat leaked to core");
    @(posedge clk_i); @(negedge clk_i);
    m_axi_rvalid=0; m_axi_rlast=0;
    if(window_mode==0) begin
      check(result_valid_o && !axi_outstanding_o && !job_ready_o,"pending result lost after matching LAST");
      check(result_error_o.detail==(first_resp?8'h13:8'h12),"matching late response overwrote first error");
      result_ready_i=1; wait_cycles(1); result_ready_i=0;
    end
    check(job_ready_o && !busy_o && !axi_outstanding_o && !result_valid_o && terminal_count==1,
          "matching RID failed release or duplicate result");
    core_completion_valid_i=0; core_completion_success_i=1; input_ready_i=1;
    launch_job(64'h1234567800003000,64'h2345678900004000);
    expect_ar(64'h1234567800003000,8'd15);
    send_r_beat(64'h123456789abcdef0,AXI_RESP_OKAY,0,1,0);
    // Local cleanup, not a complete numerical inference.
    flush_i=1; wait_cycles(2); flush_i=0; wait_cycles(2);
    check(job_ready_o && !busy_o && !axi_outstanding_o && terminal_count==1,"cleanup");
    $display("D10_UNIT_PASS window=%0d first=%0d late_resp=%0d checks=%0d terminal=1",window_mode,first_resp,late_resp,checks);
    $finish;
  end
endmodule
