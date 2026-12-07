`timescale 1ns/1ps

// Standalone CV32E40P (RV32IMC, FPU=0, single-cycle 512 KB TCDM SRAM)
// hardware-accurate cycle-count testbench for pure-software KWS W8A8 baseline.
//
// Memory map:
//   0x1C00_0000 - 0x1C07_FFFF : 512 KB unified single-cycle SRAM (zero wait)
//   0x2000_0000               : Console PUTC write register
//   0x2000_0004               : Benchmark EXIT status write register (0=PASS)
module cv32e40p_kws_bench_tb;
  localparam int unsigned MEM_WORDS = 32768; // 128 KB = 32768 x 32-bit
  localparam logic [31:0] MEM_BASE  = 32'h1C00_0000;
  localparam logic [31:0] MMIO_PUTC = 32'h2000_0000;
  localparam logic [31:0] MMIO_EXIT = 32'h2000_0004;

  logic        clk_i = 1'b0;
  logic        rst_ni = 1'b0;
  logic        fetch_enable_i = 1'b0;
  always #5 clk_i = ~clk_i;

  // Instruction & data OBI ports
  logic        instr_req, instr_gnt, instr_rvalid;
  logic [31:0] instr_addr, instr_rdata;
  logic        data_req, data_gnt, data_rvalid, data_we;
  logic [3:0]  data_be;
  logic [31:0] data_addr, data_wdata, data_rdata;

  // Unified 512 KB SRAM
  logic [31:0] mem [0:MEM_WORDS-1];
  logic [31:0] total_sim_cycles;
  string       hex_file;

  cv32e40p_core #(
    .PULP_XPULP       (0),
    .PULP_CLUSTER     (0),
    .FPU              (0),
    .PULP_ZFINX       (0),
    .NUM_MHPMCOUNTERS (1)
  ) u_cpu (
    .clk_i               (clk_i),
    .rst_ni              (rst_ni),
    .pulp_clock_en_i     (1'b1),
    .scan_cg_en_i        (1'b0),
    .boot_addr_i         (32'h1C00_0080),
    .mtvec_addr_i        (32'h1C00_0000),
    .dm_halt_addr_i      (32'h1A11_0800),
    .hart_id_i           (32'h0),
    .dm_exception_addr_i (32'h1A11_0808),
    .instr_req_o         (instr_req),
    .instr_gnt_i         (instr_gnt),
    .instr_rvalid_i      (instr_rvalid),
    .instr_addr_o        (instr_addr),
    .instr_rdata_i       (instr_rdata),
    .data_req_o          (data_req),
    .data_gnt_i          (data_gnt),
    .data_rvalid_i       (data_rvalid),
    .data_we_o           (data_we),
    .data_be_o           (data_be),
    .data_addr_o         (data_addr),
    .data_wdata_o        (data_wdata),
    .data_rdata_i        (data_rdata),
    .apu_req_o           (),
    .apu_gnt_i           (1'b0),
    .apu_operands_o      (),
    .apu_op_o            (),
    .apu_flags_o         (),
    .apu_rvalid_i        (1'b0),
    .apu_result_i        (32'd0),
    .apu_flags_i         (5'd0),
    .irq_i               (32'd0),
    .irq_ack_o           (),
    .irq_id_o            (),
    .debug_req_i         (1'b0),
    .debug_havereset_o   (),
    .debug_running_o     (),
    .debug_halted_o      (),
    .fetch_enable_i      (fetch_enable_i),
    .core_sleep_o        ()
  );

  // Ideal zero-wait single-cycle instruction & data memory model (optimistic CPU baseline)
  assign instr_gnt = instr_req;
  assign data_gnt  = data_req;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic [31:0] w_idx;
    logic [31:0] cur_w;
    if (!rst_ni) begin
      instr_rvalid     <= 1'b0;
      instr_rdata      <= 32'h0000_0013; // NOP
      data_rvalid      <= 1'b0;
      data_rdata       <= 32'd0;
      total_sim_cycles <= 32'd0;
    end else begin
      total_sim_cycles <= total_sim_cycles + 32'd1;

      // Instruction fetch response
      instr_rvalid <= instr_req;
      if (instr_req) begin
        w_idx = (instr_addr - MEM_BASE) >> 2;
        if (instr_addr >= MEM_BASE && w_idx < MEM_WORDS) begin
          instr_rdata <= mem[w_idx];
        end else begin
          instr_rdata <= 32'h0000_0013;
        end
      end

      // Data load/store response + MMIO console/exit
      data_rvalid <= data_req;
      if (data_req) begin
        if (data_we && (data_addr == MMIO_PUTC)) begin
          $write("%c", data_wdata[7:0]);
        end else if (data_we && (data_addr == MMIO_EXIT)) begin
          if (data_wdata == 32'd0) begin
            $display("\nCV32E40P_KWS_BENCH_PASS sim_cycles=%0d", total_sim_cycles);
            $finish;
          end else begin
            $display("\nCV32E40P_KWS_BENCH_FAIL code=%0d sim_cycles=%0d", data_wdata, total_sim_cycles);
            $fatal(1, "CV32E40P KWS software benchmark failed");
          end
        end else if (data_addr >= MEM_BASE) begin
          w_idx = (data_addr - MEM_BASE) >> 2;
          if (w_idx < MEM_WORDS) begin
            if (data_we) begin
              cur_w = mem[w_idx];
              if (data_be[0]) cur_w[7:0]   = data_wdata[7:0];
              if (data_be[1]) cur_w[15:8]  = data_wdata[15:8];
              if (data_be[2]) cur_w[23:16] = data_wdata[23:16];
              if (data_be[3]) cur_w[31:24] = data_wdata[31:24];
              mem[w_idx] <= cur_w;
              data_rdata <= 32'd0;
            end else begin
              data_rdata <= mem[w_idx];
            end
          end else begin
            data_rdata <= 32'd0;
          end
        end else begin
          data_rdata <= 32'd0;
        end
      end
    end
  end

  initial begin
    if (!$value$plusargs("HEX=%s", hex_file)) begin
      $fatal(1, "Missing +HEX=<path> argument");
    end
    $readmemh(hex_file, mem);
    repeat (5) @(posedge clk_i);
    rst_ni = 1'b1;
    repeat (2) @(posedge clk_i);
    fetch_enable_i = 1'b1;
  end

  // Watchdog: 20M cycles max
  initial begin
    #200000000;
    $fatal(1, "Watchdog timeout in cv32e40p_kws_bench_tb");
  end
endmodule
