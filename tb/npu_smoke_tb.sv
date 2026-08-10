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

  logic [0:0]  mem_arid;
  logic [63:0] mem_araddr;
  logic [7:0]  mem_arlen;
  logic [2:0]  mem_arsize;
  logic [1:0]  mem_arburst;
  logic        mem_arvalid;
  logic        mem_arready;
  logic [0:0]  mem_rid;
  logic [31:0] mem_rdata;
  logic [1:0]  mem_rresp;
  logic        mem_rlast;
  logic        mem_rvalid;
  logic        mem_rready;

  logic [0:0]  mem_awid;
  logic [63:0] mem_awaddr;
  logic [7:0]  mem_awlen;
  logic [2:0]  mem_awsize;
  logic [1:0]  mem_awburst;
  logic        mem_awvalid;
  logic        mem_awready;
  logic [31:0] mem_wdata;
  logic [3:0]  mem_wstrb;
  logic        mem_wlast;
  logic        mem_wvalid;
  logic        mem_wready;
  logic [0:0]  mem_bid;
  logic [1:0]  mem_bresp;
  logic        mem_bvalid;
  logic        mem_bready;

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

  logic              trace_valid;
  npu_trace_event_e  trace_event;
  logic [3:0]        trace_state;
  logic [63:0]       trace_addr;
  logic [31:0]       trace_data;
  logic [7:0]        trace_tag;
  npu_error_e        trace_status;

  logic [31:0] memory_read_count;
  logic [31:0] memory_write_count;
  logic        memory_protocol_error;

  integer cycle_count;
  integer trace_file;
  integer write_response_cycle;
  integer observed_ar_count;
  logic saw_writeback;

  npu_top #(
    .DESC_QUEUE_DEPTH      (1),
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
    .m_axi_arid_o       (mem_arid),
    .m_axi_araddr_o     (mem_araddr),
    .m_axi_arlen_o      (mem_arlen),
    .m_axi_arsize_o     (mem_arsize),
    .m_axi_arburst_o    (mem_arburst),
    .m_axi_arvalid_o    (mem_arvalid),
    .m_axi_arready_i    (mem_arready),
    .m_axi_rid_i        (mem_rid),
    .m_axi_rdata_i      (mem_rdata),
    .m_axi_rresp_i      (mem_rresp),
    .m_axi_rlast_i      (mem_rlast),
    .m_axi_rvalid_i     (mem_rvalid),
    .m_axi_rready_o     (mem_rready),
    .m_axi_awid_o       (mem_awid),
    .m_axi_awaddr_o     (mem_awaddr),
    .m_axi_awlen_o      (mem_awlen),
    .m_axi_awsize_o     (mem_awsize),
    .m_axi_awburst_o    (mem_awburst),
    .m_axi_awvalid_o    (mem_awvalid),
    .m_axi_awready_i    (mem_awready),
    .m_axi_wdata_o      (mem_wdata),
    .m_axi_wstrb_o      (mem_wstrb),
    .m_axi_wlast_o      (mem_wlast),
    .m_axi_wvalid_o     (mem_wvalid),
    .m_axi_wready_i     (mem_wready),
    .m_axi_bid_i        (mem_bid),
    .m_axi_bresp_i      (mem_bresp),
    .m_axi_bvalid_i     (mem_bvalid),
    .m_axi_bready_o     (mem_bready),
    .irq_o              (irq),
    .busy_o             (busy),
    .done_o             (done),
    .error_o            (error),
    .error_code_o       (error_code),
    .writeback_valid_o  (writeback_valid),
    .writeback_addr_o   (writeback_addr),
    .writeback_data_o   (writeback_data),
    .writeback_tag_o    (writeback_tag),
    .debug_state_o      (debug_state),
    .trace_valid_o      (trace_valid),
    .trace_event_o      (trace_event),
    .trace_state_o      (trace_state),
    .trace_addr_o       (trace_addr),
    .trace_data_o       (trace_data),
    .trace_tag_o        (trace_tag),
    .trace_status_o     (trace_status)
  );

  axi_memory_model #(
    .MEM_BYTES           (65536),
    .READ_LATENCY        (2),
    .WRITE_LATENCY       (3),
    .ENABLE_BACKPRESSURE (1'b1)
  ) u_memory (
    .clk_i              (clk),
    .rst_ni             (rst_n),
    .s_axi_arid_i       (mem_arid),
    .s_axi_araddr_i     (mem_araddr),
    .s_axi_arlen_i      (mem_arlen),
    .s_axi_arsize_i     (mem_arsize),
    .s_axi_arburst_i    (mem_arburst),
    .s_axi_arvalid_i    (mem_arvalid),
    .s_axi_arready_o    (mem_arready),
    .s_axi_rid_o        (mem_rid),
    .s_axi_rdata_o      (mem_rdata),
    .s_axi_rresp_o      (mem_rresp),
    .s_axi_rlast_o      (mem_rlast),
    .s_axi_rvalid_o     (mem_rvalid),
    .s_axi_rready_i     (mem_rready),
    .s_axi_awid_i       (mem_awid),
    .s_axi_awaddr_i     (mem_awaddr),
    .s_axi_awlen_i      (mem_awlen),
    .s_axi_awsize_i     (mem_awsize),
    .s_axi_awburst_i    (mem_awburst),
    .s_axi_awvalid_i    (mem_awvalid),
    .s_axi_awready_o    (mem_awready),
    .s_axi_wdata_i      (mem_wdata),
    .s_axi_wstrb_i      (mem_wstrb),
    .s_axi_wlast_i      (mem_wlast),
    .s_axi_wvalid_i     (mem_wvalid),
    .s_axi_wready_o     (mem_wready),
    .s_axi_bid_o        (mem_bid),
    .s_axi_bresp_o      (mem_bresp),
    .s_axi_bvalid_o     (mem_bvalid),
    .s_axi_bready_i     (mem_bready),
    .read_count_o       (memory_read_count),
    .write_count_o      (memory_write_count),
    .protocol_error_o   (memory_protocol_error)
  );

  always #5 clk = ~clk;

  function automatic string event_name(input npu_trace_event_e event_value);
    begin
      unique case (event_value)
        TRACE_DESC_ACCEPT:       event_name = "DESC_ACCEPT";
        TRACE_DMA_WEIGHT_START:  event_name = "DMA_WEIGHT_START";
        TRACE_DMA_WEIGHT_DONE:   event_name = "DMA_WEIGHT_DONE";
        TRACE_DMA_INPUT_START:   event_name = "DMA_INPUT_START";
        TRACE_DMA_INPUT_DONE:    event_name = "DMA_INPUT_DONE";
        TRACE_MACRO_PROGRAM:     event_name = "MACRO_PROGRAM";
        TRACE_COMPUTE_START:     event_name = "COMPUTE_START";
        TRACE_MACRO_RESULT:      event_name = "MACRO_RESULT";
        TRACE_POST_OP_DONE:      event_name = "POST_OP_DONE";
        TRACE_WRITEBACK_START:   event_name = "WRITEBACK_START";
        TRACE_WRITEBACK_DONE:    event_name = "WRITEBACK_DONE";
        TRACE_COMPLETE:          event_name = "COMPLETE";
        default:                 event_name = "UNKNOWN";
      endcase
    end
  endfunction

  function automatic string state_name(input logic [3:0] state_value);
    begin
      unique case (state_value)
        4'd0:  state_name = "IDLE";
        4'd1:  state_name = "WEIGHT_REQ";
        4'd2:  state_name = "WEIGHT_WAIT";
        4'd3:  state_name = "INPUT_REQ";
        4'd4:  state_name = "INPUT_WAIT";
        4'd5:  state_name = "MACRO_REQ";
        4'd6:  state_name = "MACRO_WAIT";
        4'd7:  state_name = "POST_OP";
        4'd8:  state_name = "WRITEBACK_REQ";
        4'd9:  state_name = "WRITEBACK_WAIT";
        4'd10: state_name = "COMPLETE";
        4'd11: state_name = "ERROR";
        default: state_name = "UNKNOWN";
      endcase
    end
  endfunction

  task automatic load_vector(
    input string file_name,
    input logic [63:0] base_address,
    input integer value_count
  );
    integer source_file;
    integer scan_status;
    integer value_index;
    logic [31:0] parsed_value;
    begin
      source_file = $fopen(file_name, "r");
      if (source_file == 0) begin
        $fatal(1, "unable to open vector file %s", file_name);
      end
      for (value_index = 0; value_index < value_count;
           value_index = value_index + 1) begin
        scan_status = $fscanf(source_file, "%h", parsed_value);
        if (scan_status != 1) begin
          $fatal(1, "not enough values in %s at index %0d", file_name,
                 value_index);
        end
        u_memory.write_byte(base_address + value_index, parsed_value[7:0]);
      end
      $fclose(source_file);
    end
  endtask

  task automatic axil_write(
    input logic [7:0] address,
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
        $fatal(1, "AXI-Lite write 0x%02h returned BRESP=%02b", address,
               bresp);
      end
      @(negedge clk);
    end
  endtask

  task automatic axil_read(
    input logic [7:0] address,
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
        $fatal(1, "AXI-Lite read 0x%02h returned RRESP=%02b", address,
               rresp);
      end
      @(negedge clk);
    end
  endtask

  always @(posedge clk) begin
    if (!rst_n) begin
      cycle_count         <= 0;
      write_response_cycle <= -1;
      observed_ar_count     <= 0;
      saw_writeback        <= 1'b0;
    end else begin
      cycle_count <= cycle_count + 1;
      if (mem_bvalid && mem_bready) begin
        write_response_cycle <= cycle_count;
      end
      if (mem_arvalid && mem_arready) begin
        if (observed_ar_count < SMOKE_ELEMENT_COUNT) begin
          if (mem_araddr !== (SMOKE_WEIGHT_ADDR + observed_ar_count)) begin
            $fatal(1,
                   "weight ARADDR mismatch at index %0d: expected=0x%016h actual=0x%016h",
                   observed_ar_count,
                   SMOKE_WEIGHT_ADDR + observed_ar_count, mem_araddr);
          end
        end else if (observed_ar_count < (2 * SMOKE_ELEMENT_COUNT)) begin
          if (mem_araddr !==
              (SMOKE_INPUT_ADDR + observed_ar_count - SMOKE_ELEMENT_COUNT)) begin
            $fatal(1,
                   "input ARADDR mismatch at index %0d: actual=0x%016h",
                   observed_ar_count - SMOKE_ELEMENT_COUNT, mem_araddr);
          end
        end else begin
          $fatal(1, "unexpected extra AXI read at 0x%016h", mem_araddr);
        end
        observed_ar_count <= observed_ar_count + 1;
      end
      if (writeback_valid) begin
        saw_writeback <= 1'b1;
      end
      if (trace_valid) begin
        if (trace_status != NPU_ERR_NONE) begin
          $fdisplay(trace_file,
                    "%0d,%0d,%s,%s,%s,0x%08x,ERR_%0d",
                    cycle_count, trace_tag, event_name(trace_event),
                    state_name(trace_state),
                    (trace_addr == 0) ? "" : $sformatf("0x%016x", trace_addr),
                    trace_data, trace_status);
        end else begin
          $fdisplay(trace_file,
                    "%0d,%0d,%s,%s,%s,0x%08x,OK",
                    cycle_count, trace_tag, event_name(trace_event),
                    state_name(trace_state),
                    (trace_addr == 0) ? "" : $sformatf("0x%016x", trace_addr),
                    trace_data);
        end
      end
    end
  end

  initial begin : smoke_sequence
    logic [31:0] read_value;
    logic [7:0] output_value;
    integer completion_wait;
    integer output_file;
    integer verify_index;

    clk       = 1'b0;
    rst_n     = 1'b0;
    awaddr    = '0;
    awvalid   = 1'b0;
    wdata     = '0;
    wstrb     = '0;
    wvalid    = 1'b0;
    bready    = 1'b1;
    araddr    = '0;
    arvalid   = 1'b0;
    rready    = 1'b1;
    trace_file = $fopen("build/rtl_smoke_trace.csv", "w");
    if (trace_file == 0) begin
      $fatal(1, "unable to create build/rtl_smoke_trace.csv");
    end
    $fdisplay(trace_file, "cycle,tag,event,state,address,data,status");

    #1;
    u_memory.write_byte(SMOKE_OUTPUT_ADDR - 1, 8'ha5);
    u_memory.write_byte(SMOKE_OUTPUT_ADDR,     8'hcc);
    u_memory.write_byte(SMOKE_OUTPUT_ADDR + 1, 8'h5a);
    load_vector("vectors/input/smoke_input.hex", SMOKE_INPUT_ADDR,
                SMOKE_ELEMENT_COUNT);
    load_vector("vectors/weights/smoke_weights.hex", SMOKE_WEIGHT_ADDR,
                SMOKE_ELEMENT_COUNT);

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;

    axil_read(REG_VERSION, read_value);
    if (read_value !== NPU_VERSION) begin
      $fatal(1, "unexpected VERSION: 0x%08h", read_value);
    end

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

    begin : wait_for_completion
      for (completion_wait = 0; completion_wait < 500;
           completion_wait = completion_wait + 1) begin
        @(negedge clk);
        if (error) begin
          $fatal(1, "NPU completed with error code %0d in state %0d",
                 error_code, debug_state);
        end
        if (irq) disable wait_for_completion;
      end
    end

    if (!irq) begin
      $fatal(1, "timeout waiting for completion: busy=%0b state=%0d", busy,
             debug_state);
    end

    output_value = u_memory.read_byte(SMOKE_OUTPUT_ADDR);
    if (output_value !== SMOKE_EXPECTED_OUTPUT[7:0]) begin
      $fatal(1, "memory output mismatch: expected=0x%02h actual=0x%02h",
             SMOKE_EXPECTED_OUTPUT[7:0], output_value);
    end
    if ((u_memory.read_byte(SMOKE_OUTPUT_ADDR - 1) !== 8'ha5) ||
        (u_memory.read_byte(SMOKE_OUTPUT_ADDR + 1) !== 8'h5a)) begin
      $fatal(1, "output guard byte was modified");
    end
    if ((memory_read_count !== (2 * SMOKE_ELEMENT_COUNT)) ||
        (observed_ar_count !== (2 * SMOKE_ELEMENT_COUNT)) ||
        (memory_write_count !== 1) || memory_protocol_error) begin
      $fatal(1,
             "bad memory traffic: reads=%0d ar=%0d writes=%0d protocol_error=%0b",
             memory_read_count, observed_ar_count, memory_write_count,
             memory_protocol_error);
    end
    for (verify_index = 0; verify_index < SMOKE_ELEMENT_COUNT;
         verify_index = verify_index + 1) begin
      if (dut.u_operand_buffer.input_mem[verify_index] !==
          u_memory.read_byte(SMOKE_INPUT_ADDR + verify_index)) begin
        $fatal(1, "input buffer routing mismatch at index %0d", verify_index);
      end
      if (dut.u_operand_buffer.weight_mem[verify_index] !==
          u_memory.read_byte(SMOKE_WEIGHT_ADDR + verify_index)) begin
        $fatal(1, "weight buffer routing mismatch at index %0d", verify_index);
      end
    end
    if ((write_response_cycle < 0) ||
        (cycle_count <= write_response_cycle)) begin
      $fatal(1,
             "IRQ must follow successful write response: b_cycle=%0d irq_cycle=%0d",
             write_response_cycle, cycle_count);
    end
    if (!saw_writeback || (writeback_addr !== SMOKE_OUTPUT_ADDR) ||
        (writeback_data !== SMOKE_EXPECTED_OUTPUT) ||
        (writeback_tag !== SMOKE_TAG)) begin
      $fatal(1, "committed writeback debug fields are incorrect");
    end

    output_file = $fopen("build/rtl_smoke_output.hex", "w");
    if (output_file == 0) begin
      $fatal(1, "unable to create build/rtl_smoke_output.hex");
    end
    $fdisplay(output_file, "@%016h", SMOKE_OUTPUT_ADDR);
    $fdisplay(output_file, "%02x", output_value);
    $fclose(output_file);

    axil_read(REG_STATUS, read_value);
    if ((read_value & 32'h0000_0007) !== 32'h0000_0002) begin
      $fatal(1, "unexpected completion STATUS: 0x%08h", read_value);
    end
    axil_read(REG_IRQ_STATUS, read_value);
    if (read_value[0] !== 1'b1) begin
      $fatal(1, "IRQ pending was not sticky: 0x%08h", read_value);
    end

    axil_write(REG_CONTROL, 32'h0000_000e);
    axil_read(REG_STATUS, read_value);
    if ((read_value & 32'h0000_0007) !== 32'h0000_0000) begin
      $fatal(1, "STATUS did not clear: 0x%08h", read_value);
    end
    axil_read(REG_IRQ_STATUS, read_value);
    if ((read_value[0] !== 1'b0) || irq) begin
      $fatal(1, "IRQ did not clear: status=0x%08h irq=%0b", read_value,
             irq);
    end

    repeat (2) @(posedge clk);
    $fclose(trace_file);
    $display("PASS: real-payload memory-to-Macro-to-memory/IRQ smoke");
    $finish;
  end

  initial begin : watchdog
    #100000;
    $fatal(1, "global testbench timeout");
  end

endmodule
