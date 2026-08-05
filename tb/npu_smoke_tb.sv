`timescale 1ns/1ps

module npu_smoke_tb;
  import npu_types_pkg::*;
  `include "vectors/generated/smoke_params.svh"

  localparam logic [7:0] REG_VERSION       = 8'h00;
  localparam logic [7:0] REG_CONTROL       = 8'h04;
  localparam logic [7:0] REG_STATUS        = 8'h08;
  localparam logic [7:0] REG_IRQ_STATUS    = 8'h0c;
  localparam logic [7:0] REG_INPUT_LO      = 8'h10;
  localparam logic [7:0] REG_INPUT_HI      = 8'h14;
  localparam logic [7:0] REG_WEIGHT_LO     = 8'h18;
  localparam logic [7:0] REG_WEIGHT_HI     = 8'h1c;
  localparam logic [7:0] REG_OUTPUT_LO     = 8'h20;
  localparam logic [7:0] REG_OUTPUT_HI     = 8'h24;
  localparam logic [7:0] REG_ELEMENT_COUNT = 8'h28;
  localparam logic [7:0] REG_QUANT_MULT    = 8'h2c;
  localparam logic [7:0] REG_PARAMS        = 8'h30;

  logic clk;
  logic rst_n;

  logic [7:0]  awaddr;
  logic        awvalid;
  logic        awready;
  logic [31:0] wdata;
  logic [3:0]  wstrb;
  logic        wvalid;
  logic        wready;
  logic [1:0]  bresp;
  logic        bvalid;
  logic        bready;

  logic [7:0]  araddr;
  logic        arvalid;
  logic        arready;
  logic [31:0] rdata;
  logic [1:0]  rresp;
  logic        rvalid;
  logic        rready;

  logic        irq;
  logic        busy;
  logic        done;
  logic        error;
  npu_error_e  error_code;
  logic        writeback_valid;
  logic [63:0] writeback_addr;
  logic signed [7:0] writeback_data;
  logic [7:0]  writeback_tag;
  logic [3:0]  debug_state;

  npu_top #(
    .DESC_QUEUE_DEPTH      (2),
    .DMA_BASE_LATENCY      (1),
    .MACRO_COMPUTE_LATENCY (2)
  ) dut (
    .clk_i              (clk),
    .rst_ni             (rst_n),
    .s_axil_awaddr_i    (awaddr),
    .s_axil_awvalid_i   (awvalid),
    .s_axil_awready_o   (awready),
    .s_axil_wdata_i     (wdata),
    .s_axil_wstrb_i     (wstrb),
    .s_axil_wvalid_i    (wvalid),
    .s_axil_wready_o    (wready),
    .s_axil_bresp_o     (bresp),
    .s_axil_bvalid_o    (bvalid),
    .s_axil_bready_i    (bready),
    .s_axil_araddr_i    (araddr),
    .s_axil_arvalid_i   (arvalid),
    .s_axil_arready_o   (arready),
    .s_axil_rdata_o     (rdata),
    .s_axil_rresp_o     (rresp),
    .s_axil_rvalid_o    (rvalid),
    .s_axil_rready_i    (rready),
    .irq_o              (irq),
    .busy_o             (busy),
    .done_o             (done),
    .error_o            (error),
    .error_code_o       (error_code),
    .writeback_valid_o  (writeback_valid),
    .writeback_addr_o   (writeback_addr),
    .writeback_data_o   (writeback_data),
    .writeback_tag_o    (writeback_tag),
    .debug_state_o      (debug_state)
  );

  always #5 clk = ~clk;

  task automatic axil_write(
    input logic [7:0]  address,
    input logic [31:0] data
  );
    logic aw_done;
    logic w_done;
    begin
      aw_done = 1'b0;
      w_done  = 1'b0;
      @(negedge clk);
      awaddr  = address;
      awvalid = 1'b1;
      wdata   = data;
      wstrb   = 4'hf;
      wvalid  = 1'b1;

      while (!aw_done || !w_done) begin
        @(posedge clk);
        if (awvalid && awready) aw_done = 1'b1;
        if (wvalid && wready)   w_done  = 1'b1;
        @(negedge clk);
        if (aw_done) awvalid = 1'b0;
        if (w_done)  wvalid  = 1'b0;
      end

      while (!bvalid) @(negedge clk);
      if (bresp !== 2'b00) begin
        $error("AXI-Lite write 0x%02h returned BRESP=%02b", address, bresp);
        $fatal(1);
      end
      @(negedge clk);
    end
  endtask

  task automatic axil_read(
    input  logic [7:0]  address,
    output logic [31:0] data
  );
    begin
      @(negedge clk);
      araddr  = address;
      arvalid = 1'b1;
      while (!arready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      arvalid = 1'b0;

      while (!rvalid) @(negedge clk);
      data = rdata;
      if (rresp !== 2'b00) begin
        $error("AXI-Lite read 0x%02h returned RRESP=%02b", address, rresp);
        $fatal(1);
      end
      @(negedge clk);
    end
  endtask

  initial begin : smoke_sequence
    logic [31:0] read_value;
    logic        saw_writeback;
    logic        saw_irq;
    integer      cycle_count;
    integer      output_file;

    clk      = 1'b0;
    rst_n    = 1'b0;
    awaddr   = '0;
    awvalid  = 1'b0;
    wdata    = '0;
    wstrb    = '0;
    wvalid   = 1'b0;
    bready   = 1'b1;
    araddr   = '0;
    arvalid  = 1'b0;
    rready   = 1'b1;

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;

    axil_read(REG_VERSION, read_value);
    if (read_value !== 32'h0001_0000) begin
      $error("unexpected VERSION: 0x%08h", read_value);
      $fatal(1);
    end

    // Parameters are generated with vectors/descriptors/smoke_descriptor.json.
    axil_write(REG_INPUT_LO,      SMOKE_INPUT_ADDR[31:0]);
    axil_write(REG_INPUT_HI,      SMOKE_INPUT_ADDR[63:32]);
    axil_write(REG_WEIGHT_LO,     SMOKE_WEIGHT_ADDR[31:0]);
    axil_write(REG_WEIGHT_HI,     SMOKE_WEIGHT_ADDR[63:32]);
    axil_write(REG_OUTPUT_LO,     SMOKE_OUTPUT_ADDR[31:0]);
    axil_write(REG_OUTPUT_HI,     SMOKE_OUTPUT_ADDR[63:32]);
    axil_write(REG_ELEMENT_COUNT, {16'h0000, SMOKE_ELEMENT_COUNT});
    axil_write(REG_QUANT_MULT,
               {{16{SMOKE_QUANT_MULTIPLIER[15]}}, SMOKE_QUANT_MULTIPLIER});
    axil_write(REG_PARAMS,        SMOKE_PARAMS_WORD);
    axil_write(REG_CONTROL,       32'h0000_0003);

    saw_writeback = 1'b0;
    saw_irq       = 1'b0;
    begin : wait_for_completion
      for (cycle_count = 0; cycle_count < 200; cycle_count = cycle_count + 1) begin
        @(negedge clk);
        if (error) begin
          $error("NPU completed with error code %0d in state %0d",
                 error_code, debug_state);
          $fatal(1);
        end
        if (writeback_valid) begin
          saw_writeback = 1'b1;
          if ((writeback_addr !== SMOKE_OUTPUT_ADDR) ||
              (writeback_data !== SMOKE_EXPECTED_OUTPUT) ||
              (writeback_tag !== SMOKE_TAG)) begin
            $error("bad writeback: addr=0x%016h data=0x%02h tag=0x%02h",
                   writeback_addr, writeback_data, writeback_tag);
            $fatal(1);
          end
          output_file = $fopen("build/rtl_smoke_output.hex", "w");
          if (output_file == 0) begin
            $error("unable to create build/rtl_smoke_output.hex");
            $fatal(1);
          end
          $fdisplay(output_file, "%02x", writeback_data[7:0]);
          $fclose(output_file);
        end
        if (irq) saw_irq = 1'b1;
        if (saw_writeback && saw_irq) disable wait_for_completion;
      end
    end

    if (!saw_writeback || !saw_irq) begin
      $error("timeout: writeback=%0b irq=%0b busy=%0b state=%0d",
             saw_writeback, saw_irq, busy, debug_state);
      $fatal(1);
    end

    axil_read(REG_STATUS, read_value);
    if ((read_value & 32'h0000_0007) !== 32'h0000_0002) begin
      $error("unexpected completion STATUS: 0x%08h", read_value);
      $fatal(1);
    end
    axil_read(REG_IRQ_STATUS, read_value);
    if (read_value[0] !== 1'b1) begin
      $error("IRQ pending was not sticky: 0x%08h", read_value);
      $fatal(1);
    end

    // Keep IRQ enabled while clearing IRQ pending and DONE/ERROR sticky state.
    axil_write(REG_CONTROL, 32'h0000_000e);
    axil_read(REG_STATUS, read_value);
    if ((read_value & 32'h0000_0007) !== 32'h0000_0000) begin
      $error("STATUS did not clear: 0x%08h", read_value);
      $fatal(1);
    end
    axil_read(REG_IRQ_STATUS, read_value);
    if ((read_value[0] !== 1'b0) || irq) begin
      $error("IRQ did not clear: status=0x%08h irq=%0b", read_value, irq);
      $fatal(1);
    end

    $display("PASS: single-Macro descriptor-to-writeback/IRQ smoke");
    $finish;
  end

  initial begin : watchdog
    #100000;
    $error("global testbench timeout");
    $fatal(1);
  end

endmodule
