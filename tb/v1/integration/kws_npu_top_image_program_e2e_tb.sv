`timescale 1ns/1ps

// Image-driven public-top E2E harness for production-width NFU programs.
//
// The CPU side publishes descriptors exclusively through AXI-Lite.  Input
// samples arrive through the AXI4 master read channel, model SRAMs use the
// generated image, and both the final twelve AXI4 output values and the whole
// logical ACT_SRC tensor are checked after completion.  Arithmetic expectations
// are frozen by tools/gen_npu_image.py in input.mem, dma_output.mem, and
// final_tensor.mem; the testbench does not duplicate the network equations.
// The full69 legacy-A24 profile additionally stages a simulation-only flattened
// descriptor trace from manifest.json and checks the logical destination tensor
// at every architectural commit.  That trace is deliberately not an A8 golden.
module kws_npu_top_image_program_e2e_tb #(
  parameter int unsigned TEST_W          = 101,
  parameter int unsigned TEST_H          = 5,
  parameter int unsigned TEST_C          = 20,
  parameter int unsigned TEST_OUTPUT_W   = 1,
  parameter int unsigned TEST_OUTPUT_H   = 1,
  parameter int unsigned TEST_OUTPUT_C   = 12,
  parameter int unsigned TEST_DESC_COUNT = 4,
  parameter logic [31:0] TEST_MODEL_ID   = 32'h434c_0001,
  parameter logic [31:0] TEST_PROGRAM_ID = 32'h434c_1001,
  parameter logic [7:0]  TEST_PROFILE    = 8'h01,
  parameter integer TEST_EXPECTED_BARRIERS = -1,
  parameter integer TEST_EXPECTED_SWAPS    = -1,
  parameter bit TEST_ENABLE_A24_DESC_TRACE = 1'b0,
  parameter int unsigned TEST_A24_TRACE_ELEMENTS = 0,
  parameter int unsigned MAX_JOB_CYCLES  = 100_000_000
);

  import kws_npu_pkg::*;

  localparam logic [1:0]  AXI_RESP_OKAY = 2'b00;
  localparam logic [63:0] INPUT_BASE  = 64'h0000_0000_0000_1000;
  localparam logic [63:0] OUTPUT_BASE = 64'h0000_0000_0010_0000;
  localparam logic [15:0] TEST_JOB_ID = 16'h69e2;
  localparam int unsigned TEST_INPUT_ELEMENTS = TEST_W * TEST_H * TEST_C;
  localparam int unsigned TEST_INPUT_BYTES = TEST_INPUT_ELEMENTS * 4;
  localparam int unsigned TEST_INPUT_BEATS = TEST_INPUT_BYTES / 8;
  localparam int unsigned TEST_OUTPUT_BEATS = OUTPUT_BYTES / 8;
  localparam int unsigned AXIL_TIMEOUT_CYCLES = DESC_DEPTH + 160;
  localparam int unsigned TEST_FINAL_ELEMENTS =
      TEST_OUTPUT_W * TEST_OUTPUT_H * TEST_OUTPUT_C;
  localparam int unsigned TEST_FINAL_CGROUPS = (TEST_OUTPUT_C + 3) / 4;
  localparam int unsigned TEST_A24_TRACE_STORAGE =
      (TEST_A24_TRACE_ELEMENTS == 0) ? 1 : TEST_A24_TRACE_ELEMENTS;

  logic clk;
  logic rst_n;

  logic [11:0] s_axil_awaddr;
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
  logic [11:0] s_axil_araddr;
  logic [2:0]  s_axil_arprot;
  logic        s_axil_arvalid;
  logic        s_axil_arready;
  logic [31:0] s_axil_rdata;
  logic [1:0]  s_axil_rresp;
  logic        s_axil_rvalid;
  logic        s_axil_rready;

  logic        irq;

  logic        m_axi_arid;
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
  logic        m_axi_rid;
  logic [63:0] m_axi_rdata;
  logic [1:0]  m_axi_rresp;
  logic        m_axi_rlast;
  logic        m_axi_rvalid;
  logic        m_axi_rready;

  logic        m_axi_awid;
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
  logic        m_axi_bid;
  logic [1:0]  m_axi_bresp;
  logic        m_axi_bvalid;
  logic        m_axi_bready;

  npu_desc_raw_t descriptor_program [0:TEST_DESC_COUNT-1];
  logic [31:0]   input_words [0:TEST_INPUT_ELEMENTS-1];
  logic [23:0]   expected_output [0:OUTPUT_ELEMENTS-1];
  logic [23:0]   expected_final [0:TEST_FINAL_ELEMENTS-1];
  logic [31:0]   output_words [0:OUTPUT_ELEMENTS-1];
  logic [23:0]   expected_a24_desc_trace [0:TEST_A24_TRACE_STORAGE-1];
  logic [31:0]   expected_a24_desc_count [0:TEST_DESC_COUNT-1];
  logic [31:0]   expected_a24_desc_offset [0:TEST_DESC_COUNT-1];
  logic [63:0]   expected_a24_desc_hash [0:TEST_DESC_COUNT-1];

  integer failures;
  integer ar_burst_count;
  integer r_beat_count;
  integer aw_burst_count;
  integer w_beat_count;
  integer b_response_count;
  integer completion_count;
  integer irq_rise_count;
  integer dispatch_count;
  integer nfu_launch_count;
  integer cim_launch_count;
  integer engine_rsp_count;
  integer commit_rsp_count;
  integer role_swap_count;
  integer barrier_entry_count;
  integer expected_swap_count;
  integer expected_barrier_count;
  integer sequencer_error_count;
  integer runtime_error_count;
  integer program_desc;
  integer output_index;
  integer final_w;
  integer final_h;
  integer final_c;
  integer final_row;
  integer final_bank;
  integer final_index;
  integer job_cycle_count;
  integer timeout;
  integer a24_trace_commit_count;
  integer a24_trace_load_index;
  integer a24_trace_expected_offset;

  logic signed [23:0] actual_spad_value;

  logic irq_q;
  npu_ctrl_state_e sequencer_state_q;

  logic        read_active_q;
  logic [63:0] read_addr_q;
  logic [7:0]  read_len_q;
  logic [7:0]  read_index_q;

  logic        write_active_q;
  logic [63:0] write_addr_q;
  logic [7:0]  write_len_q;
  logic [7:0]  write_index_q;

  logic [31:0] csr_data;
  logic [31:0] csr_total_cycles;
  logic [1:0]  csr_resp;

  kws_npu_top #(
    .INPUT_WIDTH_P        (TEST_W),
    .INPUT_HEIGHT_P       (TEST_H),
    .INPUT_CHANNELS_P     (TEST_C),
    .MODEL_IMAGE_VALID_P  (1'b1),
    .MODEL_ID_P           (TEST_MODEL_ID),
    .MODEL_PROFILE_P      (TEST_PROFILE),
    .DESC_COUNT_P         (0),
    .DESC_INIT_FILE_P     (""),
    .WEIGHT_INIT_FILE0_P  ("model_image/weight_bank0.mem"),
    .WEIGHT_INIT_FILE1_P  ("model_image/weight_bank1.mem"),
    .WEIGHT_INIT_FILE2_P  ("model_image/weight_bank2.mem"),
    .WEIGHT_INIT_FILE3_P  ("model_image/weight_bank3.mem"),
    .PARAM_INIT_FILE0_P   ("model_image/param_bank0.mem"),
    .PARAM_INIT_FILE1_P   ("model_image/param_bank1.mem"),
    .PARAM_INIT_FILE2_P   ("model_image/param_bank2.mem"),
    .PARAM_INIT_FILE3_P   ("model_image/param_bank3.mem"),
    .LUT_INIT_FILE_P      ("model_image/lut.mem")
  ) u_dut (
    .clk_i(clk), .rst_ni(rst_n),
    .s_axil_awaddr(s_axil_awaddr), .s_axil_awprot(s_axil_awprot),
    .s_axil_awvalid(s_axil_awvalid), .s_axil_awready(s_axil_awready),
    .s_axil_wdata(s_axil_wdata), .s_axil_wstrb(s_axil_wstrb),
    .s_axil_wvalid(s_axil_wvalid), .s_axil_wready(s_axil_wready),
    .s_axil_bresp(s_axil_bresp), .s_axil_bvalid(s_axil_bvalid),
    .s_axil_bready(s_axil_bready), .s_axil_araddr(s_axil_araddr),
    .s_axil_arprot(s_axil_arprot), .s_axil_arvalid(s_axil_arvalid),
    .s_axil_arready(s_axil_arready), .s_axil_rdata(s_axil_rdata),
    .s_axil_rresp(s_axil_rresp), .s_axil_rvalid(s_axil_rvalid),
    .s_axil_rready(s_axil_rready), .irq_o(irq),
    .m_axi_arid(m_axi_arid), .m_axi_araddr(m_axi_araddr),
    .m_axi_arlen(m_axi_arlen), .m_axi_arsize(m_axi_arsize),
    .m_axi_arburst(m_axi_arburst), .m_axi_arlock(m_axi_arlock),
    .m_axi_arcache(m_axi_arcache), .m_axi_arprot(m_axi_arprot),
    .m_axi_arqos(m_axi_arqos), .m_axi_arvalid(m_axi_arvalid),
    .m_axi_arready(m_axi_arready), .m_axi_rid(m_axi_rid),
    .m_axi_rdata(m_axi_rdata), .m_axi_rresp(m_axi_rresp),
    .m_axi_rlast(m_axi_rlast), .m_axi_rvalid(m_axi_rvalid),
    .m_axi_rready(m_axi_rready), .m_axi_awid(m_axi_awid),
    .m_axi_awaddr(m_axi_awaddr), .m_axi_awlen(m_axi_awlen),
    .m_axi_awsize(m_axi_awsize), .m_axi_awburst(m_axi_awburst),
    .m_axi_awlock(m_axi_awlock), .m_axi_awcache(m_axi_awcache),
    .m_axi_awprot(m_axi_awprot), .m_axi_awqos(m_axi_awqos),
    .m_axi_awvalid(m_axi_awvalid), .m_axi_awready(m_axi_awready),
    .m_axi_wdata(m_axi_wdata), .m_axi_wstrb(m_axi_wstrb),
    .m_axi_wlast(m_axi_wlast), .m_axi_wvalid(m_axi_wvalid),
    .m_axi_wready(m_axi_wready), .m_axi_bid(m_axi_bid),
    .m_axi_bresp(m_axi_bresp), .m_axi_bvalid(m_axi_bvalid),
    .m_axi_bready(m_axi_bready)
  );

  always #5 clk = ~clk;

  assign m_axi_rid   = 1'b0;
  assign m_axi_rresp = AXI_RESP_OKAY;
  assign m_axi_bid   = 1'b0;
  assign m_axi_bresp = AXI_RESP_OKAY;

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $error("CHECK FAILED: %s", message);
        failures = failures + 1;
      end
    end
  endtask

  // FNV-1a is a compact diagnostic summary, not the source of truth.  Every
  // element is still compared below.  Bytes are the canonical little-endian
  // two's-complement A24 representation emitted by the staging helper.
  function automatic logic [63:0] fnv1a_a24_update(
    input logic [63:0] state,
    input logic [23:0] value
  );
    logic [63:0] next_state;
    begin
      next_state = (state ^ {56'b0, value[7:0]}) *
                   64'h0000_0100_0000_01b3;
      next_state = (next_state ^ {56'b0, value[15:8]}) *
                   64'h0000_0100_0000_01b3;
      next_state = (next_state ^ {56'b0, value[23:16]}) *
                   64'h0000_0100_0000_01b3;
      fnv1a_a24_update = next_state;
    end
  endfunction

  task automatic check_a24_descriptor_trace(
    input integer desc_index,
    input logic   src_role_is_b_at_commit,
    input logic [31:0] committed_count
  );
    integer count;
    integer offset;
    integer opcode;
    integer width;
    integer hout;
    integer cout;
    integer cout_groups;
    integer geometry_count;
    integer local_index;
    integer spatial_index;
    integer logical_w;
    integer logical_h;
    integer logical_c;
    integer row;
    integer bank;
    integer row_depth;
    integer mismatch_count;
    integer first_mismatch;
    integer first_row;
    integer first_bank;
    logic [1:0] dst_sel;
    logic signed [23:0] actual_value;
    logic signed [23:0] expected_value;
    logic signed [23:0] first_actual;
    logic signed [23:0] first_expected;
    logic [63:0] actual_hash;
    logic hash_mismatch;
    begin
      count    = $unsigned(expected_a24_desc_count[desc_index]);
      offset   = $unsigned(expected_a24_desc_offset[desc_index]);
      opcode   = $unsigned(descriptor_program[desc_index].w0[4:0]);
      width    = $unsigned(descriptor_program[desc_index].w1[30:24]);
      hout     = $unsigned(descriptor_program[desc_index].w1[23:18]);
      cout     = $unsigned(descriptor_program[desc_index].w1[11:6]);
      dst_sel  = descriptor_program[desc_index].w2[29:28];
      cout_groups = (cout + ACT_BANKS - 1) / ACT_BANKS;
      geometry_count = ((opcode == OP_GAP_W) || (opcode == OP_FC)) ?
                       cout : width * hout * cout;

      mismatch_count = 0;
      first_mismatch = -1;
      first_row = -1;
      first_bank = -1;
      first_actual = 'x;
      first_expected = 'x;
      actual_hash = 64'hcbf2_9ce4_8422_2325;

      if ((count <= 0) || (offset < 0) ||
          ((offset + count) > TEST_A24_TRACE_ELEMENTS) ||
          (count != committed_count) || (count != geometry_count) ||
          (cout <= 0) || (cout_groups <= 0)) begin
        $error("A24 TRACE METADATA desc=%0d count=%0d commit=%0d geometry=%0d offset=%0d total=%0d raw=%032h",
               desc_index, count, committed_count, geometry_count, offset,
               TEST_A24_TRACE_ELEMENTS, descriptor_program[desc_index]);
        failures = failures + 1;
      end else begin
        row_depth = ((dst_sel == BUF_F1_P0) || (dst_sel == BUF_F1_P1)) ?
                    F1_BANK_DEPTH : ACT_BANK_DEPTH;
        for (local_index = 0; local_index < count;
             local_index = local_index + 1) begin
          if ((opcode == OP_GAP_W) || (opcode == OP_FC)) begin
            logical_w = 0;
            logical_h = 0;
            logical_c = local_index;
          end else begin
            logical_c = local_index % cout;
            spatial_index = local_index / cout;
            logical_h = spatial_index % hout;
            logical_w = spatial_index / hout;
          end
          bank = logical_c % ACT_BANKS;
          row = $unsigned(descriptor_program[desc_index].w2[25:13]) +
                ((logical_w * ((opcode == OP_GAP_W) || (opcode == OP_FC) ?
                               1 : hout) + logical_h) * cout_groups) +
                (logical_c / ACT_BANKS);
          expected_value = $signed(expected_a24_desc_trace[offset + local_index]);
          actual_value = 'x;
          if ((row >= 0) && (row < row_depth)) begin
            // A commit occurs in CTRL_RUN; swap_on_done is applied later in
            // CTRL_BARRIER.  Therefore this snapshot is the descriptor's
            // pre-swap logical-role mapping.  F1 buffers never role-swap.
            case (dst_sel)
              BUF_ACT_SRC: begin
                if (src_role_is_b_at_commit) begin
                  actual_value =
                      u_dut.u_activation_spad.act_b_mem[bank][row];
                end else begin
                  actual_value =
                      u_dut.u_activation_spad.act_a_mem[bank][row];
                end
              end
              BUF_ACT_DST: begin
                if (src_role_is_b_at_commit) begin
                  actual_value =
                      u_dut.u_activation_spad.act_a_mem[bank][row];
                end else begin
                  actual_value =
                      u_dut.u_activation_spad.act_b_mem[bank][row];
                end
              end
              BUF_F1_P0: begin
                actual_value =
                    u_dut.u_activation_spad.f1_p0_mem[bank][row];
              end
              BUF_F1_P1: begin
                actual_value =
                    u_dut.u_activation_spad.f1_p1_mem[bank][row];
              end
              default: actual_value = 'x;
            endcase
          end
          actual_hash = fnv1a_a24_update(actual_hash, actual_value);
          if (actual_value !== expected_value) begin
            mismatch_count = mismatch_count + 1;
            if (first_mismatch < 0) begin
              first_mismatch = local_index;
              first_row = row;
              first_bank = bank;
              first_actual = actual_value;
              first_expected = expected_value;
            end
          end
        end

        hash_mismatch =
            actual_hash !== expected_a24_desc_hash[desc_index];
        if ((mismatch_count != 0) || hash_mismatch) begin
          $error("A24 TRACE MISMATCH desc=%0d opcode=%0d dst_sel=%0d role_b=%0b count=%0d mismatches=%0d first_index=%0d bank=%0d row=%0d actual=%0d expected=%0d actual_fnv64=%016h expected_fnv64=%016h raw=%032h",
                 desc_index, opcode, dst_sel, src_role_is_b_at_commit,
                 count, mismatch_count, first_mismatch, first_bank, first_row,
                 first_actual, first_expected, actual_hash,
                 expected_a24_desc_hash[desc_index],
                 descriptor_program[desc_index]);
          failures = failures + 1;
        end else begin
          $display("A24 TRACE PASS desc=%0d count=%0d fnv64=%016h",
                   desc_index, count, actual_hash);
        end
      end
    end
  endtask

  task automatic axil_write(
    input logic [11:0] address,
    input logic [31:0] data
  );
    logic aw_done;
    logic w_done;
    integer local_timeout;
    begin
      @(negedge clk);
      s_axil_awaddr  = address;
      s_axil_awvalid = 1'b1;
      s_axil_wdata   = data;
      s_axil_wstrb   = 4'hf;
      s_axil_wvalid  = 1'b1;
      aw_done = 1'b0;
      w_done  = 1'b0;
      local_timeout = 0;
      while (!(aw_done && w_done) &&
             (local_timeout < AXIL_TIMEOUT_CYCLES)) begin
        @(posedge clk);
        aw_done = aw_done || (s_axil_awvalid && s_axil_awready);
        w_done  = w_done  || (s_axil_wvalid && s_axil_wready);
        @(negedge clk);
        if (aw_done) s_axil_awvalid = 1'b0;
        if (w_done)  s_axil_wvalid  = 1'b0;
        local_timeout = local_timeout + 1;
      end
      check(aw_done && w_done, "AXI-Lite write request timed out");
      local_timeout = 0;
      while (!s_axil_bvalid &&
             (local_timeout < AXIL_TIMEOUT_CYCLES)) begin
        @(posedge clk);
        local_timeout = local_timeout + 1;
      end
      check(s_axil_bvalid && (s_axil_bresp == AXI_RESP_OKAY),
            "AXI-Lite write response failed");
      @(negedge clk);
    end
  endtask

  task automatic axil_read(
    input  logic [11:0] address,
    output logic [31:0] data,
    output logic [1:0] response
  );
    integer local_timeout;
    begin
      @(negedge clk);
      s_axil_araddr  = address;
      s_axil_arvalid = 1'b1;
      local_timeout = 0;
      while (!(s_axil_arvalid && s_axil_arready) &&
             (local_timeout < AXIL_TIMEOUT_CYCLES)) begin
        @(posedge clk);
        local_timeout = local_timeout + 1;
      end
      check(s_axil_arvalid && s_axil_arready,
            "AXI-Lite read address timed out");
      @(negedge clk);
      s_axil_arvalid = 1'b0;
      local_timeout = 0;
      while (!s_axil_rvalid &&
             (local_timeout < AXIL_TIMEOUT_CYCLES)) begin
        @(posedge clk);
        local_timeout = local_timeout + 1;
      end
      data = s_axil_rdata;
      response = s_axil_rresp;
      check(s_axil_rvalid && (response == AXI_RESP_OKAY),
            "AXI-Lite read response failed");
      @(negedge clk);
    end
  endtask

  function automatic logic [63:0] input_beat(input logic [63:0] address);
    integer element;
    begin
      element = (address - INPUT_BASE) >> 2;
      input_beat = {input_words[element + 1], input_words[element]};
    end
  endfunction

  // AXI read memory.  It can accept a new burst immediately after the prior
  // last beat, but keeps R payload stable under DUT backpressure.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_axi_arready <= 1'b0;
      m_axi_rvalid  <= 1'b0;
      m_axi_rdata   <= '0;
      m_axi_rlast   <= 1'b0;
      read_active_q <= 1'b0;
      read_addr_q   <= '0;
      read_len_q    <= '0;
      read_index_q  <= '0;
      ar_burst_count <= 0;
      r_beat_count   <= 0;
    end else begin
      m_axi_arready <= !read_active_q && !m_axi_rvalid;
      if (m_axi_arvalid && m_axi_arready) begin
        check((m_axi_arsize == 3'd3) && (m_axi_arburst == 2'b01),
              "input DMA did not use 64-bit INCR bursts");
        check((m_axi_araddr >= INPUT_BASE) &&
              (m_axi_araddr + ((m_axi_arlen + 1) << 3) <=
               INPUT_BASE + TEST_INPUT_BYTES),
              "input DMA escaped the configured input tensor");
        check(({1'b0, m_axi_araddr[11:0]} +
               ((m_axi_arlen + 1) << 3)) <= 13'd4096,
              "input DMA crossed a 4-KiB boundary");
        read_active_q <= 1'b1;
        read_addr_q   <= m_axi_araddr;
        read_len_q    <= m_axi_arlen;
        read_index_q  <= 0;
        ar_burst_count <= ar_burst_count + 1;
      end
      if (m_axi_rvalid && m_axi_rready) begin
        m_axi_rvalid <= 1'b0;
        r_beat_count <= r_beat_count + 1;
        if (read_index_q == read_len_q) begin
          read_active_q <= 1'b0;
        end else begin
          read_index_q <= read_index_q + 1'b1;
        end
      end
      if (read_active_q && !m_axi_rvalid) begin
        m_axi_rvalid <= 1'b1;
        m_axi_rdata  <= input_beat(read_addr_q +
                                   ({56'b0, read_index_q} << 3));
        m_axi_rlast  <= (read_index_q == read_len_q);
      end
    end
  end

  // AXI write memory and final-logit capture.
  always @(posedge clk or negedge rst_n) begin
    integer beat;
    if (!rst_n) begin
      m_axi_awready <= 1'b0;
      m_axi_wready  <= 1'b0;
      m_axi_bvalid  <= 1'b0;
      write_active_q <= 1'b0;
      write_addr_q   <= '0;
      write_len_q    <= '0;
      write_index_q  <= '0;
      aw_burst_count <= 0;
      w_beat_count   <= 0;
      b_response_count <= 0;
      for (beat = 0; beat < OUTPUT_ELEMENTS; beat = beat + 1) begin
        output_words[beat] <= 32'hdead_beef;
      end
    end else begin
      m_axi_awready <= !write_active_q && !m_axi_bvalid;
      m_axi_wready  <= write_active_q;
      if (m_axi_awvalid && m_axi_awready) begin
        check((m_axi_awaddr == OUTPUT_BASE) &&
              (m_axi_awlen == TEST_OUTPUT_BEATS - 1) &&
              (m_axi_awsize == 3'd3) && (m_axi_awburst == 2'b01),
              "output DMA address/burst was not the fixed 48-byte contract");
        write_active_q <= 1'b1;
        write_addr_q   <= m_axi_awaddr;
        write_len_q    <= m_axi_awlen;
        write_index_q  <= 0;
        aw_burst_count <= aw_burst_count + 1;
      end
      if (m_axi_wvalid && m_axi_wready) begin
        beat = ((write_addr_q - OUTPUT_BASE) >> 3) + write_index_q;
        check(m_axi_wstrb == 8'hff, "output DMA emitted partial WSTRB");
        check(m_axi_wlast == (write_index_q == write_len_q),
              "output DMA WLAST was misplaced");
        check((beat >= 0) && (beat < TEST_OUTPUT_BEATS),
              "output DMA escaped the output buffer");
        if ((beat >= 0) && (beat < TEST_OUTPUT_BEATS)) begin
          output_words[beat*2]     <= m_axi_wdata[31:0];
          output_words[beat*2 + 1] <= m_axi_wdata[63:32];
        end
        w_beat_count <= w_beat_count + 1;
        if (write_index_q == write_len_q) begin
          write_active_q <= 1'b0;
          m_axi_bvalid   <= 1'b1;
        end else begin
          write_index_q <= write_index_q + 1'b1;
        end
      end
      if (m_axi_bvalid && m_axi_bready) begin
        m_axi_bvalid <= 1'b0;
        b_response_count <= b_response_count + 1;
      end
    end
  end

  // Architectural control monitor.  Per-op math is checked through the final
  // frozen golden; these assertions verify descriptor-driven dynamic routing.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      completion_count <= 0;
      irq_rise_count <= 0;
      dispatch_count <= 0;
      nfu_launch_count <= 0;
      cim_launch_count <= 0;
      engine_rsp_count <= 0;
      commit_rsp_count <= 0;
      role_swap_count <= 0;
      barrier_entry_count <= 0;
      a24_trace_commit_count <= 0;
      sequencer_error_count <= 0;
      runtime_error_count <= 0;
      irq_q <= 1'b0;
      sequencer_state_q <= CTRL_IDLE;
    end else begin
      irq_q <= irq;
      sequencer_state_q <= u_dut.sequencer_state;
      if (u_dut.completion_valid) begin
        completion_count <= completion_count + 1;
        check(!u_dut.completion_error,
              "successful image program completed with error");
        check((b_response_count == 1) ||
              (m_axi_bvalid && m_axi_bready),
              "completion was reported before the output DMA B response");
      end
      if (irq && !irq_q) begin
        check((completion_count == 1) || u_dut.completion_valid,
              "IRQ rose before architectural completion");
        irq_rise_count <= irq_rise_count + 1;
      end
      if (u_dut.dispatch_valid && u_dut.dispatch_ready) begin
        check(u_dut.dispatch_cmd.desc_index == dispatch_count,
              "descriptor indices were not dispatched sequentially");
        check(u_dut.dispatch_cmd.desc.engine == ENG_NFU,
              "NFU baseline dispatched a descriptor to another engine");
        check(u_dut.dispatch_cmd.desc.last ==
              (dispatch_count == TEST_DESC_COUNT - 1),
              "LAST did not match the final descriptor");
        dispatch_count <= dispatch_count + 1;
      end
      if (u_dut.nfu_cmd_valid && u_dut.nfu_cmd_ready)
        nfu_launch_count <= nfu_launch_count + 1;
      if (u_dut.cim_dispatch_valid && u_dut.cim_dispatch_ready)
        cim_launch_count <= cim_launch_count + 1;
      if (u_dut.engine_rsp_valid && u_dut.engine_rsp_ready)
        engine_rsp_count <= engine_rsp_count + 1;
      if (u_dut.commit_rsp_valid && u_dut.commit_rsp_ready) begin
        commit_rsp_count <= commit_rsp_count + 1;
        if (TEST_ENABLE_A24_DESC_TRACE) begin
          // Do not let a malformed DUT index turn into an out-of-bounds
          // scoreboard access that hides the original protocol failure.
          if (!$isunknown(u_dut.commit_rsp.desc_index) &&
              (u_dut.commit_rsp.desc_index < TEST_DESC_COUNT) &&
              (a24_trace_commit_count < TEST_DESC_COUNT) &&
              (u_dut.commit_rsp.desc_index == a24_trace_commit_count)) begin
            check_a24_descriptor_trace(
                u_dut.commit_rsp.desc_index,
                u_dut.src_role_is_b,
                u_dut.commit_rsp.committed_count
            );
          end else begin
            $error("A24 TRACE BAD COMMIT INDEX actual=%0d expected=%0d count=%0d",
                   u_dut.commit_rsp.desc_index, a24_trace_commit_count,
                   TEST_DESC_COUNT);
            failures = failures + 1;
          end
          a24_trace_commit_count <= a24_trace_commit_count + 1;
        end
      end
      if (u_dut.role_swap_pulse)
        role_swap_count <= role_swap_count + 1;
      if ((u_dut.sequencer_state == CTRL_BARRIER) &&
          (sequencer_state_q != CTRL_BARRIER))
        barrier_entry_count <= barrier_entry_count + 1;
      if (u_dut.sequencer_error_valid) begin
        sequencer_error_count <= sequencer_error_count + 1;
        $display("SEQUENCER ERROR code=%02h desc=%0d detail=%02h addr=%016h",
                 u_dut.sequencer_error.code,
                 u_dut.sequencer_error.desc_index,
                 u_dut.sequencer_error.detail,
                 u_dut.sequencer_error.address);
      end
      if (u_dut.runtime_error_valid) begin
        runtime_error_count <= runtime_error_count + 1;
        $display("RUNTIME ERROR code=%02h desc=%0d detail=%02h addr=%016h",
                 u_dut.runtime_error.code,
                 u_dut.runtime_error.desc_index,
                 u_dut.runtime_error.detail,
                 u_dut.runtime_error.address);
      end
    end
  end

  initial begin
    clk = 1'b0;
    rst_n = 1'b0;
    failures = 0;
    expected_swap_count = 0;
    expected_barrier_count = 0;

    s_axil_awaddr = '0;
    s_axil_awprot = '0;
    s_axil_awvalid = 1'b0;
    s_axil_wdata = '0;
    s_axil_wstrb = '0;
    s_axil_wvalid = 1'b0;
    s_axil_bready = 1'b1;
    s_axil_araddr = '0;
    s_axil_arprot = '0;
    s_axil_arvalid = 1'b0;
    s_axil_rready = 1'b1;

    check(TEST_DESC_COUNT >= 1 && TEST_DESC_COUNT <= DESC_DEPTH,
          "descriptor count is outside the architectural range");
    check((TEST_INPUT_ELEMENTS % 2) == 0,
          "image-driven E2E requires an even input element count");

    for (final_index = 0; final_index < TEST_FINAL_ELEMENTS;
         final_index = final_index + 1) begin
      expected_final[final_index] = 'x;
    end
    $readmemh("model_image/descriptors.mem", descriptor_program);
    $readmemh("model_image/input.mem", input_words);
    $readmemh("model_image/dma_output.mem", expected_output);
    $readmemh("model_image/final_tensor.mem", expected_final);
    if (TEST_ENABLE_A24_DESC_TRACE) begin
      check(TEST_PROFILE == 8'h01,
            "legacy A24 descriptor trace requires profile 1");
      check(TEST_A24_TRACE_ELEMENTS > 0,
            "legacy A24 descriptor trace has no storage");
      for (a24_trace_load_index = 0;
           a24_trace_load_index < TEST_A24_TRACE_ELEMENTS;
           a24_trace_load_index = a24_trace_load_index + 1) begin
        expected_a24_desc_trace[a24_trace_load_index] = 'x;
      end
      for (program_desc = 0; program_desc < TEST_DESC_COUNT;
           program_desc = program_desc + 1) begin
        expected_a24_desc_count[program_desc] = 'x;
        expected_a24_desc_offset[program_desc] = 'x;
        expected_a24_desc_hash[program_desc] = 'x;
      end
      $readmemh("model_image/a24_desc_trace.mem",
                expected_a24_desc_trace);
      $readmemh("model_image/a24_desc_trace_count.mem",
                expected_a24_desc_count);
      $readmemh("model_image/a24_desc_trace_offset.mem",
                expected_a24_desc_offset);
      $readmemh("model_image/a24_desc_trace_fnv64.mem",
                expected_a24_desc_hash);
    end
    #1;
    for (final_index = 0; final_index < TEST_FINAL_ELEMENTS;
         final_index = final_index + 1) begin
      check(!$isunknown(expected_final[final_index]),
            $sformatf("final_tensor.mem is missing element %0d", final_index));
    end
    for (program_desc = 0; program_desc < TEST_DESC_COUNT;
         program_desc = program_desc + 1) begin
      expected_barrier_count = expected_barrier_count +
                               descriptor_program[program_desc].w0[8];
      expected_swap_count = expected_swap_count +
                            descriptor_program[program_desc].w0[9];
      check(descriptor_program[program_desc].w0[6:5] == ENG_NFU,
            "generated NFU baseline contains a non-NFU engine field");
      check(descriptor_program[program_desc].w0[7] ==
            (program_desc == TEST_DESC_COUNT - 1),
            "generated descriptor LAST encoding is inconsistent");
    end
    if (TEST_ENABLE_A24_DESC_TRACE) begin
      a24_trace_expected_offset = 0;
      for (program_desc = 0; program_desc < TEST_DESC_COUNT;
           program_desc = program_desc + 1) begin
        check(!$isunknown(expected_a24_desc_count[program_desc]) &&
              !$isunknown(expected_a24_desc_offset[program_desc]) &&
              !$isunknown(expected_a24_desc_hash[program_desc]),
              $sformatf("A24 trace metadata is missing descriptor %0d",
                        program_desc));
        check(expected_a24_desc_offset[program_desc] ==
              a24_trace_expected_offset,
              $sformatf("A24 trace offset is discontinuous at descriptor %0d",
                        program_desc));
        a24_trace_expected_offset = a24_trace_expected_offset +
                                    expected_a24_desc_count[program_desc];
      end
      check(a24_trace_expected_offset == TEST_A24_TRACE_ELEMENTS,
            "A24 trace element total differs from the elaborated contract");
      check(!$isunknown(expected_a24_desc_trace[0]) &&
            !$isunknown(
                expected_a24_desc_trace[TEST_A24_TRACE_ELEMENTS-1]),
            "A24 descriptor trace data is incomplete");
    end
    if (TEST_EXPECTED_BARRIERS >= 0) begin
      check(expected_barrier_count == TEST_EXPECTED_BARRIERS,
            "descriptor image barrier count differs from the frozen program");
    end
    if (TEST_EXPECTED_SWAPS >= 0) begin
      check(expected_swap_count == TEST_EXPECTED_SWAPS,
            "descriptor image swap count differs from the frozen program");
    end

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;
    wait (u_dut.core_rst_ni === 1'b1);
    repeat (2) @(posedge clk);

    // Clear the inactive bank, stage every 128-bit descriptor, then publish
    // count/id/profile/model as one atomic program generation.
    axil_write(12'h700, 32'h0000_0001);
    axil_write(12'h704, TEST_DESC_COUNT);
    axil_write(12'h708, TEST_PROGRAM_ID);
    axil_write(12'h70c, TEST_MODEL_ID);
    axil_write(12'h710, {24'b0, TEST_PROFILE});
    for (program_desc = 0; program_desc < TEST_DESC_COUNT;
         program_desc = program_desc + 1) begin
      axil_write(12'h100 + (program_desc * 16),
                 descriptor_program[program_desc].w0);
      axil_write(12'h104 + (program_desc * 16),
                 descriptor_program[program_desc].w1);
      axil_write(12'h108 + (program_desc * 16),
                 descriptor_program[program_desc].w2);
      axil_write(12'h10c + (program_desc * 16),
                 descriptor_program[program_desc].w3);
    end
    axil_write(12'h700, 32'h0000_0002);

    axil_read(12'h714, csr_data, csr_resp);
    check(csr_data[9] && csr_data[8] &&
          (csr_data[6:0] == TEST_DESC_COUNT) &&
          (csr_data[23:16] == TEST_PROFILE),
          "descriptor bank was not atomically published");
    axil_read(12'h71c, csr_data, csr_resp);
    check(csr_data == TEST_PROGRAM_ID,
          "published program ID did not match the generated image");

    axil_write(12'h010, 32'h0000_0001);
    axil_write(12'h018, INPUT_BASE[31:0]);
    axil_write(12'h01c, INPUT_BASE[63:32]);
    axil_write(12'h020, OUTPUT_BASE[31:0]);
    axil_write(12'h024, OUTPUT_BASE[63:32]);
    axil_write(12'h028, {16'b0, TEST_JOB_ID});
    // Zero disables the architectural watchdog for long production-width
    // simulations; the independent testbench timeout below remains active.
    axil_write(12'h02c, 32'd0);
    axil_write(12'h004, 32'h0000_0001);

    timeout = 0;
    while ((completion_count == 0) && (timeout < MAX_JOB_CYCLES)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    job_cycle_count = timeout;
    check(completion_count == 1, "image program did not complete");
    timeout = 0;
    while (((u_dut.sequencer_state != CTRL_IDLE) || !irq) &&
           (timeout < 200)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    repeat (3) @(posedge clk);

    for (output_index = 0; output_index < OUTPUT_ELEMENTS;
         output_index = output_index + 1) begin
      check($signed(output_words[output_index]) ==
            $signed(expected_output[output_index]),
            $sformatf("DMA output[%0d]=%0d expected=%0d",
                      output_index, $signed(output_words[output_index]),
                      $signed(expected_output[output_index])));
      check(output_words[output_index][31:24] ==
            {8{output_words[output_index][23]}},
            "DMA output was not canonical sign-extended A24");
    end

    // The fixed output DMA contract exposes only twelve values.  Inspect the
    // final logical ACT_SRC as well so a Transition fixture validates every
    // spatial/channel result rather than only its first twelve elements.
    for (final_w = 0; final_w < TEST_OUTPUT_W; final_w = final_w + 1) begin
      for (final_h = 0; final_h < TEST_OUTPUT_H; final_h = final_h + 1) begin
        for (final_c = 0; final_c < TEST_OUTPUT_C; final_c = final_c + 1) begin
          final_row = ((final_w * TEST_OUTPUT_H + final_h) *
                       TEST_FINAL_CGROUPS) + (final_c / ACT_BANKS);
          final_bank = final_c % ACT_BANKS;
          final_index = ((final_w * TEST_OUTPUT_H + final_h) *
                         TEST_OUTPUT_C) + final_c;
          if (u_dut.src_role_is_b) begin
            actual_spad_value =
                u_dut.u_activation_spad.act_b_mem[final_bank][final_row];
          end else begin
            actual_spad_value =
                u_dut.u_activation_spad.act_a_mem[final_bank][final_row];
          end
          check(actual_spad_value === $signed(expected_final[final_index]),
                $sformatf("final[%0d,%0d,%0d]=%0d expected=%0d",
                          final_w, final_h, final_c, actual_spad_value,
                          $signed(expected_final[final_index])));
        end
      end
    end

    check(r_beat_count == TEST_INPUT_BEATS,
          "input DMA beat count did not match W*H*C");
    check((aw_burst_count == 1) &&
          (w_beat_count == TEST_OUTPUT_BEATS) &&
          (b_response_count == 1),
          "output DMA did not complete exactly one 48-byte transfer");
    check((dispatch_count == TEST_DESC_COUNT) &&
          (nfu_launch_count == TEST_DESC_COUNT) &&
          (cim_launch_count == 0),
          "descriptors did not execute exactly once through the NFU");
    check((engine_rsp_count == TEST_DESC_COUNT) &&
          (commit_rsp_count == TEST_DESC_COUNT),
          "engine/commit response counts did not match descriptors");
    check(!TEST_ENABLE_A24_DESC_TRACE ||
          (a24_trace_commit_count == TEST_DESC_COUNT),
          "A24 descriptor trace did not observe every architectural commit");
    check(role_swap_count == expected_swap_count,
          "role-swap count did not match descriptor flags");
    check(barrier_entry_count == expected_barrier_count,
          "barrier count did not match descriptor flags");
    check(u_dut.src_role_is_b == expected_swap_count[0],
          "final logical ACT_SRC role did not match swap parity");
    check((irq_rise_count == 1) &&
          (sequencer_error_count == 0) && (runtime_error_count == 0) &&
          !u_dut.error_sticky && !u_dut.sequencer_fatal,
          "successful image program reported an architectural error");

    axil_read(12'h00c, csr_data, csr_resp);
    check(csr_data == 0, "ERROR_STATUS was nonzero");
    axil_read(12'h03c, csr_data, csr_resp);
    csr_total_cycles = csr_data;
    check((csr_total_cycles != 0) &&
          (csr_total_cycles == u_dut.total_cycles),
          "TOTAL_CYCLES CSR was zero or differed from the sequencer counter");
    axil_read(12'h014, csr_data, csr_resp);
    check(csr_data[0], "IRQ_STATUS did not latch completion");
    axil_write(12'h014, 32'h0000_0001);
    repeat (3) @(posedge clk);
    check(!irq, "IRQ did not clear through RW1C");

    if (failures == 0) begin
      $display("PASS: image-driven public-top NFU program E2E (%0d descriptors, %0d inputs, tb=%0d cycles, csr=%0d cycles)",
               TEST_DESC_COUNT, TEST_INPUT_ELEMENTS, job_cycle_count,
               csr_total_cycles);
      $finish;
    end
    $fatal(1, "FAIL: %0d image-driven public-top E2E checks failed",
           failures);
  end

endmodule

module kws_npu_top_classifier_w101_e2e_tb;
  kws_npu_top_image_program_e2e_tb #(
    .TEST_W(101), .TEST_H(5), .TEST_C(20), .TEST_DESC_COUNT(4),
    .TEST_OUTPUT_W(1), .TEST_OUTPUT_H(1), .TEST_OUTPUT_C(12),
    .TEST_MODEL_ID(32'h434c_0001), .TEST_PROGRAM_ID(32'h434c_1001),
    .MAX_JOB_CYCLES(100_000_000)
  ) u_test();
endmodule

module kws_npu_top_transition_block2_w101_e2e_tb;
  kws_npu_top_image_program_e2e_tb #(
    .TEST_W(101), .TEST_H(20), .TEST_C(8), .TEST_DESC_COUNT(6),
    .TEST_OUTPUT_W(101), .TEST_OUTPUT_H(10), .TEST_OUTPUT_C(12),
    .TEST_MODEL_ID(32'h5452_0002), .TEST_PROGRAM_ID(32'h5452_1002),
    .MAX_JOB_CYCLES(100_000_000)
  ) u_test();
endmodule

module kws_npu_top_transition_block4_w101_e2e_tb;
  kws_npu_top_image_program_e2e_tb #(
    .TEST_W(101), .TEST_H(10), .TEST_C(12), .TEST_DESC_COUNT(6),
    .TEST_OUTPUT_W(101), .TEST_OUTPUT_H(5), .TEST_OUTPUT_C(16),
    .TEST_MODEL_ID(32'h5452_0004), .TEST_PROGRAM_ID(32'h5452_1004),
    .MAX_JOB_CYCLES(100_000_000)
  ) u_test();
endmodule

module kws_npu_top_transition_block8_w101_e2e_tb;
  kws_npu_top_image_program_e2e_tb #(
    .TEST_W(101), .TEST_H(5), .TEST_C(16), .TEST_DESC_COUNT(6),
    .TEST_OUTPUT_W(101), .TEST_OUTPUT_H(5), .TEST_OUTPUT_C(20),
    .TEST_MODEL_ID(32'h5452_0008), .TEST_PROGRAM_ID(32'h5452_1008),
    .MAX_JOB_CYCLES(100_000_000)
  ) u_test();
endmodule

// Full public-top KWS execution: the CPU-facing BFM publishes all 69
// descriptors, the AXI master reads only the original 101x40 feature image,
// and every intermediate tensor remains in the architectural A/B/F1 SPADs.
module kws_npu_top_kws_nfu69_e2e_tb;
  kws_npu_top_image_program_e2e_tb #(
    .TEST_W(101), .TEST_H(40), .TEST_C(1), .TEST_DESC_COUNT(69),
    .TEST_OUTPUT_W(1), .TEST_OUTPUT_H(1), .TEST_OUTPUT_C(12),
    .TEST_MODEL_ID(32'h4b57_5369), .TEST_PROGRAM_ID(32'h4b57_1069),
    .TEST_PROFILE(8'h01),
    .TEST_EXPECTED_BARRIERS(44), .TEST_EXPECTED_SWAPS(20),
    .TEST_ENABLE_A24_DESC_TRACE(1'b1),
    .TEST_A24_TRACE_ELEMENTS(418_588),
    .MAX_JOB_CYCLES(20_000_000)
  ) u_test();
endmodule
