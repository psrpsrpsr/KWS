`timescale 1ns/1ps

// Production-shape Header integration test:
//   DMA 101x40x1 -> CONV5x5/BN/ReLU -> 101x20x16 -> DMA/IRQ.
// The descriptor is supplied only through the public AXI-Lite staging,
// COMMIT and START path.  Weight/parameter/LUT data use the generated model
// image exactly like the other generated-image integration fixtures.
module kws_npu_top_header_w101_e2e_tb #(
  parameter bit COMBINED_P   = 1'b0,
  parameter bit CIM_HEADER_P = 1'b0
);

  import kws_npu_pkg::*;

  localparam logic [1:0]  AXI_RESP_OKAY    = 2'b00;
  localparam logic [63:0] INPUT_BASE       = 64'h0000_0000_0000_1000;
  localparam logic [63:0] OUTPUT_BASE      = 64'h0000_0000_0001_0000;
  localparam logic [15:0] TEST_JOB_ID      = 16'h4801;
  localparam logic [31:0] TEST_MODEL_ID    =
      COMBINED_P ? 32'h4854_0001 :
      (CIM_HEADER_P ? 32'h4845_0001 : 32'h4844_0001);
  localparam logic [31:0] TEST_PROGRAM_ID  =
      COMBINED_P ? 32'h4854_1001 :
      (CIM_HEADER_P ? 32'h4845_1001 : 32'h4844_1001);
  localparam logic [7:0]  TEST_PROFILE     = 8'h01;
  localparam integer INPUT_BEATS           = INPUT_BYTES / 8;
  localparam integer OUTPUT_BEATS          = OUTPUT_BYTES / 8;
  localparam integer MAX_JOB_CYCLES        =
      (COMBINED_P || CIM_HEADER_P) ? 15_000_000 : 5_000_000;
  localparam integer PROGRAM_DESC_COUNT    = COMBINED_P ? 7 : 1;

  localparam integer TEST_W                = 101;
  localparam integer TEST_HIN              = 40;
  localparam integer TEST_HOUT             = 20;
  localparam integer HEADER_COUT            = 16;
  localparam integer HEADER_OUTPUT_ELEMENTS =
      TEST_W * TEST_HOUT * HEADER_COUT;
  localparam integer FINAL_COUT             = COMBINED_P ? 8 : HEADER_COUT;
  localparam integer FINAL_CGROUPS          = FINAL_COUT / 4;
  localparam integer FINAL_OUTPUT_ELEMENTS  =
      TEST_W * TEST_HOUT * FINAL_COUT;
  localparam integer FINAL_OUTPUT_ROWS      =
      TEST_W * TEST_HOUT * FINAL_CGROUPS;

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

  logic irq;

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

  npu_desc_raw_t descriptor_program [0:PROGRAM_DESC_COUNT-1];
  logic [31:0] output_words [0:OUTPUT_ELEMENTS-1];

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
  integer cim_program_count;
  integer cim_compute_count;
  integer cim_spatial_line_count;
  integer cim_header_spad_read_count;
  integer postop_cfg_count;
  integer commit_cfg_count;
  integer engine_rsp_count;
  integer commit_rsp_count;
  integer barrier_entry_count;
  integer role_swap_count;
  logic [6:0] barrier_desc_seen;
  logic [6:0] swap_desc_seen;
  integer sequencer_error_count;
  integer runtime_error_count;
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
  logic        write_rsp_pending_q;

  integer timeout;
  integer job_cycle_count;
  integer w;
  integer h;
  integer c;
  integer row;
  integer bank;
  integer output_index;
  integer output_w;
  integer output_h;
  integer output_c;
  integer program_desc;
  integer observed_nonzero;
  integer observed_min;
  integer observed_max;
  longint signed observed_checksum;
  logic signed [23:0] actual_spad_value;
  logic [31:0] csr_data;
  logic [1:0]  csr_resp;
  integer signed cached_pool [0:TEST_W*8-1];
  integer signed cached_f1   [0:TEST_W*8-1];
  integer signed expected_value;
  integer signed cache_affine;
  integer cache_address;
  integer cache_lut_value;

  kws_npu_top #(
    .MODEL_IMAGE_VALID_P (1'b1),
    .MODEL_ID_P          (TEST_MODEL_ID),
    .MODEL_PROFILE_P     (TEST_PROFILE),
    .DESC_COUNT_P        (0),
    .DESC_INIT_FILE_P    (""),
    .WEIGHT_INIT_FILE0_P ("model_image/weight_bank0.mem"),
    .WEIGHT_INIT_FILE1_P ("model_image/weight_bank1.mem"),
    .WEIGHT_INIT_FILE2_P ("model_image/weight_bank2.mem"),
    .WEIGHT_INIT_FILE3_P ("model_image/weight_bank3.mem"),
    .PARAM_INIT_FILE0_P  ("model_image/param_bank0.mem"),
    .PARAM_INIT_FILE1_P  ("model_image/param_bank1.mem"),
    .PARAM_INIT_FILE2_P  ("model_image/param_bank2.mem"),
    .PARAM_INIT_FILE3_P  ("model_image/param_bank3.mem"),
    .LUT_INIT_FILE_P     ("model_image/lut.mem")
  ) u_dut (
    .clk_i             (clk),
    .rst_ni            (rst_n),
    .s_axil_awaddr     (s_axil_awaddr),
    .s_axil_awprot     (s_axil_awprot),
    .s_axil_awvalid    (s_axil_awvalid),
    .s_axil_awready    (s_axil_awready),
    .s_axil_wdata      (s_axil_wdata),
    .s_axil_wstrb      (s_axil_wstrb),
    .s_axil_wvalid     (s_axil_wvalid),
    .s_axil_wready     (s_axil_wready),
    .s_axil_bresp      (s_axil_bresp),
    .s_axil_bvalid     (s_axil_bvalid),
    .s_axil_bready     (s_axil_bready),
    .s_axil_araddr     (s_axil_araddr),
    .s_axil_arprot     (s_axil_arprot),
    .s_axil_arvalid    (s_axil_arvalid),
    .s_axil_arready    (s_axil_arready),
    .s_axil_rdata      (s_axil_rdata),
    .s_axil_rresp      (s_axil_rresp),
    .s_axil_rvalid     (s_axil_rvalid),
    .s_axil_rready     (s_axil_rready),
    .irq_o             (irq),
    .m_axi_arid        (m_axi_arid),
    .m_axi_araddr      (m_axi_araddr),
    .m_axi_arlen       (m_axi_arlen),
    .m_axi_arsize      (m_axi_arsize),
    .m_axi_arburst     (m_axi_arburst),
    .m_axi_arlock      (m_axi_arlock),
    .m_axi_arcache     (m_axi_arcache),
    .m_axi_arprot      (m_axi_arprot),
    .m_axi_arqos       (m_axi_arqos),
    .m_axi_arvalid     (m_axi_arvalid),
    .m_axi_arready     (m_axi_arready),
    .m_axi_rid         (m_axi_rid),
    .m_axi_rdata       (m_axi_rdata),
    .m_axi_rresp       (m_axi_rresp),
    .m_axi_rlast       (m_axi_rlast),
    .m_axi_rvalid      (m_axi_rvalid),
    .m_axi_rready      (m_axi_rready),
    .m_axi_awid        (m_axi_awid),
    .m_axi_awaddr      (m_axi_awaddr),
    .m_axi_awlen       (m_axi_awlen),
    .m_axi_awsize      (m_axi_awsize),
    .m_axi_awburst     (m_axi_awburst),
    .m_axi_awlock      (m_axi_awlock),
    .m_axi_awcache     (m_axi_awcache),
    .m_axi_awprot      (m_axi_awprot),
    .m_axi_awqos       (m_axi_awqos),
    .m_axi_awvalid     (m_axi_awvalid),
    .m_axi_awready     (m_axi_awready),
    .m_axi_wdata       (m_axi_wdata),
    .m_axi_wstrb       (m_axi_wstrb),
    .m_axi_wlast       (m_axi_wlast),
    .m_axi_wvalid      (m_axi_wvalid),
    .m_axi_wready      (m_axi_wready),
    .m_axi_bid         (m_axi_bid),
    .m_axi_bresp       (m_axi_bresp),
    .m_axi_bvalid      (m_axi_bvalid),
    .m_axi_bready      (m_axi_bready)
  );

  always #5 clk = ~clk;

  assign m_axi_rid   = 1'b0;
  assign m_axi_rresp = AXI_RESP_OKAY;
  assign m_axi_bid   = 1'b0;
  assign m_axi_bresp = AXI_RESP_OKAY;

  task automatic check(input logic condition, input string message);
    if (condition !== 1'b1) begin
      $error("CHECK FAILED: %s", message);
      failures = failures + 1;
    end
  endtask

  function automatic integer signed input_value(
    input integer in_w,
    input integer in_h
  );
    return ((in_w*17 + in_h*5 + 11) % 127) - 63;
  endfunction

  function automatic integer signed weight_value(
    input integer out_c,
    input integer tap
  );
    return ((out_c*7 + tap*5 + 2) % 13) - 6;
  endfunction

  function automatic integer signed golden_value(
    input integer out_w,
    input integer out_h,
    input integer out_c
  );
    integer kh;
    integer kw;
    integer ih;
    integer iw;
    integer tap;
    integer signed acc;
    integer signed affine;
    begin
      acc = 0;
      for (kh = 0; kh < 5; kh = kh + 1) begin
        for (kw = 0; kw < 5; kw = kw + 1) begin
          ih = out_h*2 - 2 + kh;
          iw = out_w - 2 + kw;
          if ((ih >= 0) && (ih < TEST_HIN) &&
              (iw >= 0) && (iw < TEST_W)) begin
            tap = kh*5 + kw;
            acc = acc + input_value(iw, ih) * weight_value(out_c, tap);
          end
        end
      end
      affine = (acc * 3) >>> 2;
      affine = affine + 17;
      if (affine < 0) affine = 0;
      if (affine > 8_388_607) affine = 8_388_607;
      golden_value = affine;
    end
  endfunction

  function automatic integer signed sat24_int(input integer signed value);
    if (value > 8_388_607) return 8_388_607;
    if (value < -8_388_608) return -8_388_608;
    return value;
  endfunction

  function automatic integer signed transition_pw_value(
    input integer out_w,
    input integer out_h,
    input integer out_c
  );
    integer signed affine;
    begin
      affine = golden_value(out_w, out_h, out_c) +
               golden_value(out_w, out_h, out_c + 8) + 65_536;
      if (affine < 0) affine = 0;
      transition_pw_value = sat24_int(affine);
    end
  endfunction

  function automatic integer signed transition_dw_h_value(
    input integer out_w,
    input integer out_h,
    input integer out_c
  );
    integer signed acc;
    begin
      acc = 2 * transition_pw_value(out_w, out_h, out_c);
      if (out_h > 0)
        acc = acc + transition_pw_value(out_w, out_h - 1, out_c);
      if (out_h + 1 < TEST_HOUT)
        acc = acc - transition_pw_value(out_w, out_h + 1, out_c);
      transition_dw_h_value = sat24_int(acc - 32_768);
    end
  endfunction

  function automatic integer signed transition_pool_value(
    input integer out_w,
    input integer out_c
  );
    integer pool_h;
    integer signed acc;
    begin
      acc = 0;
      for (pool_h = 0; pool_h < TEST_HOUT; pool_h = pool_h + 1)
        acc = acc + transition_dw_h_value(out_w, pool_h, out_c);
      transition_pool_value = sat24_int(acc >>> 4);
    end
  endfunction

  function automatic integer signed transition_f1_value(
    input integer out_w,
    input integer out_c
  );
    integer address;
    integer lut_value;
    integer signed affine;
    begin
      affine = -transition_pool_value(out_w, out_c);
      if (out_w > 0)
        affine = affine + transition_pool_value(out_w - 1, out_c);
      if (out_w + 1 < TEST_W)
        affine = affine + transition_pool_value(out_w + 1, out_c);
      affine = affine + 65_536;
      address = (affine >>> 16) + 128;
      if (address < 0) address = 0;
      if (address > 255) address = 255;
      lut_value = 32 + ((3 * address) / 4);
      transition_f1_value = sat24_int((affine * lut_value) >>> 8);
    end
  endfunction

  function automatic integer signed combined_final_value(
    input integer out_w,
    input integer out_h,
    input integer out_c
  );
    integer signed residual;
    begin
      residual = transition_dw_h_value(out_w, out_h, out_c) +
                 transition_f1_value(out_w, out_c);
      if (residual < 0) residual = 0;
      combined_final_value = sat24_int(residual);
    end
  endfunction

  function automatic integer signed expected_final_value(
    input integer out_w,
    input integer out_h,
    input integer out_c
  );
    if (COMBINED_P)
      return combined_final_value(out_w, out_h, out_c);
    return golden_value(out_w, out_h, out_c);
  endfunction

  function automatic integer expected_desc_count(input integer desc_index);
    if (!COMBINED_P) return HEADER_OUTPUT_ELEMENTS;
    case (desc_index)
      0: return 32_320;
      1, 2, 6: return 16_160;
      3, 4, 5: return 808;
      default: return -1;
    endcase
  endfunction

  function automatic logic [31:0] input_word(input integer index);
    integer in_w;
    integer in_h;
    logic signed [23:0] value;
    begin
      in_w = index / TEST_HIN;
      in_h = index % TEST_HIN;
      value = input_value(in_w, in_h);
      input_word = {{8{value[23]}}, value};
    end
  endfunction

  function automatic logic [63:0] input_memory_beat(
    input logic [63:0] byte_address
  );
    integer element_index;
    begin
      element_index = (byte_address - INPUT_BASE) >> 2;
      input_memory_beat = {input_word(element_index + 1),
                           input_word(element_index)};
    end
  endfunction

  task automatic axil_write(
    input logic [11:0] address,
    input logic [31:0] data
  );
    logic aw_done;
    logic w_done;
    logic aw_now;
    logic w_now;
    integer local_timeout;
    begin
      @(negedge clk);
      s_axil_awaddr  = address;
      s_axil_awprot  = 3'b0;
      s_axil_awvalid = 1'b1;
      s_axil_wdata   = data;
      s_axil_wstrb   = 4'hf;
      s_axil_wvalid  = 1'b1;
      aw_done = 1'b0;
      w_done  = 1'b0;
      local_timeout = 0;
      while (!(aw_done && w_done) && (local_timeout < 40)) begin
        @(posedge clk);
        aw_now = s_axil_awvalid && s_axil_awready;
        w_now  = s_axil_wvalid && s_axil_wready;
        aw_done = aw_done || aw_now;
        w_done  = w_done || w_now;
        @(negedge clk);
        if (aw_now) s_axil_awvalid = 1'b0;
        if (w_now)  s_axil_wvalid  = 1'b0;
        local_timeout = local_timeout + 1;
      end
      check(aw_done && w_done, "AXI-Lite write request timeout");
      local_timeout = 0;
      while (!s_axil_bvalid && (local_timeout < 40)) begin
        @(negedge clk);
        local_timeout = local_timeout + 1;
      end
      check(s_axil_bvalid && (s_axil_bresp == AXI_RESP_OKAY),
            "AXI-Lite write response was not OKAY");
      @(negedge clk);
      s_axil_bready = 1'b1;
      @(posedge clk);
      #1;
      s_axil_bready = 1'b0;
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
      s_axil_arprot  = 3'b0;
      s_axil_arvalid = 1'b1;
      local_timeout = 0;
      while (!(s_axil_arvalid && s_axil_arready) &&
             (local_timeout < 40)) begin
        @(posedge clk);
        local_timeout = local_timeout + 1;
      end
      check(s_axil_arvalid && s_axil_arready,
            "AXI-Lite read address timeout");
      @(negedge clk);
      s_axil_arvalid = 1'b0;
      local_timeout = 0;
      while (!s_axil_rvalid && (local_timeout < 40)) begin
        @(negedge clk);
        local_timeout = local_timeout + 1;
      end
      check(s_axil_rvalid, "AXI-Lite read response timeout");
      data = s_axil_rdata;
      response = s_axil_rresp;
      @(negedge clk);
      s_axil_rready = 1'b1;
      @(posedge clk);
      #1;
      s_axil_rready = 1'b0;
    end
  endtask

  // Simple protocol-correct AXI read memory.  It deliberately inserts one
  // empty cycle between accepted R beats and holds R payload until accepted.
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
              "input DMA did not issue 64-bit INCR burst");
        check(m_axi_arlen <= 8'd15,
              "input DMA exceeded the 16-beat burst limit");
        check((m_axi_araddr >= INPUT_BASE) &&
              ((m_axi_araddr + ((m_axi_arlen + 1) << 3)) <=
               (INPUT_BASE + INPUT_BYTES)),
              "input DMA AR escaped the 4040-element buffer");
        check(({1'b0, m_axi_araddr[11:0]} +
               ((m_axi_arlen + 1) << 3)) <= 13'd4096,
              "input DMA burst crossed a 4-KiB boundary");
        read_active_q  <= 1'b1;
        read_addr_q    <= m_axi_araddr;
        read_len_q     <= m_axi_arlen;
        read_index_q   <= 0;
        ar_burst_count <= ar_burst_count + 1;
      end
      if (read_active_q && !m_axi_rvalid) begin
        m_axi_rvalid <= 1'b1;
        m_axi_rdata  <= input_memory_beat(
            read_addr_q + ({56'b0, read_index_q} << 3));
        m_axi_rlast  <= (read_index_q == read_len_q);
      end
      if (m_axi_rvalid && m_axi_rready) begin
        m_axi_rvalid <= 1'b0;
        r_beat_count <= r_beat_count + 1;
        if (m_axi_rlast) begin
          read_active_q <= 1'b0;
        end else begin
          read_index_q <= read_index_q + 1'b1;
        end
      end
    end
  end

  // AXI write memory captures the fixed 12-element architectural output.
  always @(posedge clk or negedge rst_n) begin : p_output_memory
    integer beat_number;
    if (!rst_n) begin
      m_axi_awready         <= 1'b0;
      m_axi_wready          <= 1'b0;
      m_axi_bvalid          <= 1'b0;
      write_active_q        <= 1'b0;
      write_addr_q          <= '0;
      write_len_q           <= '0;
      write_index_q         <= '0;
      write_rsp_pending_q   <= 1'b0;
      aw_burst_count        <= 0;
      w_beat_count          <= 0;
      b_response_count      <= 0;
      for (beat_number = 0; beat_number < OUTPUT_ELEMENTS;
           beat_number = beat_number + 1) begin
        output_words[beat_number] <= 32'hdead_beef;
      end
    end else begin
      m_axi_awready <= !write_active_q && !write_rsp_pending_q &&
                       !m_axi_bvalid;
      m_axi_wready  <= write_active_q;
      if (m_axi_awvalid && m_axi_awready) begin
        check((m_axi_awaddr == OUTPUT_BASE) &&
              (m_axi_awlen == OUTPUT_BEATS-1) &&
              (m_axi_awsize == 3'd3) && (m_axi_awburst == 2'b01),
              "output DMA AW payload mismatch");
        write_active_q  <= 1'b1;
        write_addr_q    <= m_axi_awaddr;
        write_len_q     <= m_axi_awlen;
        write_index_q   <= 0;
        aw_burst_count  <= aw_burst_count + 1;
      end
      if (m_axi_wvalid && m_axi_wready) begin
        check(m_axi_wstrb == 8'hff,
              "output DMA emitted partial WSTRB");
        check(m_axi_wlast == (write_index_q == write_len_q),
              "output DMA WLAST mismatch");
        beat_number = ((write_addr_q - OUTPUT_BASE) >> 3) + write_index_q;
        check((beat_number >= 0) && (beat_number < OUTPUT_BEATS),
              "output DMA W escaped the output buffer");
        if ((beat_number >= 0) && (beat_number < OUTPUT_BEATS)) begin
          output_words[beat_number*2]     <= m_axi_wdata[31:0];
          output_words[beat_number*2 + 1] <= m_axi_wdata[63:32];
        end
        w_beat_count <= w_beat_count + 1;
        if (m_axi_wlast) begin
          write_active_q      <= 1'b0;
          write_rsp_pending_q <= 1'b1;
        end else begin
          write_index_q <= write_index_q + 1'b1;
        end
      end
      if (write_rsp_pending_q && !m_axi_bvalid) begin
        m_axi_bvalid        <= 1'b1;
        write_rsp_pending_q <= 1'b0;
      end
      if (m_axi_bvalid && m_axi_bready) begin
        m_axi_bvalid     <= 1'b0;
        b_response_count <= b_response_count + 1;
      end
    end
  end

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      completion_count      <= 0;
      irq_rise_count        <= 0;
      dispatch_count        <= 0;
      nfu_launch_count      <= 0;
      cim_launch_count      <= 0;
      cim_program_count     <= 0;
      cim_compute_count     <= 0;
      cim_spatial_line_count <= 0;
      cim_header_spad_read_count <= 0;
      postop_cfg_count      <= 0;
      commit_cfg_count      <= 0;
      engine_rsp_count      <= 0;
      commit_rsp_count      <= 0;
      barrier_entry_count   <= 0;
      role_swap_count       <= 0;
      barrier_desc_seen     <= '0;
      swap_desc_seen        <= '0;
      sequencer_error_count <= 0;
      runtime_error_count   <= 0;
      irq_q                 <= 1'b0;
      sequencer_state_q     <= CTRL_IDLE;
    end else begin
      irq_q             <= irq;
      sequencer_state_q <= u_dut.sequencer_state;
      if (u_dut.completion_valid) begin
        completion_count <= completion_count + 1;
        check(!u_dut.completion_error,
              "Header job completed with completion_error");
        check(b_response_count == 1,
              "completion preceded the output B handshake");
      end
      if (irq && !irq_q) irq_rise_count <= irq_rise_count + 1;
      if (u_dut.dispatch_valid && u_dut.dispatch_ready)
        dispatch_count <= dispatch_count + 1;
      if (u_dut.nfu_cmd_valid && u_dut.nfu_cmd_ready)
        nfu_launch_count <= nfu_launch_count + 1;
      if (u_dut.cim_dispatch_valid && u_dut.cim_dispatch_ready)
        cim_launch_count <= cim_launch_count + 1;
      if (u_dut.adapter_prog_req_valid && u_dut.adapter_prog_req_ready)
        cim_program_count <= cim_program_count + 1;
      if (u_dut.adapter_compute_cmd_valid &&
          u_dut.adapter_compute_cmd_ready)
        cim_compute_count <= cim_compute_count + 1;
      if (u_dut.cim_spad_line_req_valid &&
          u_dut.cim_spad_line_req_ready &&
          u_dut.cim_spad_line_spatial)
        cim_spatial_line_count <= cim_spatial_line_count + 1;
      if (u_dut.cim_header_spad_rd_valid &&
          u_dut.cim_header_spad_rd_ready)
        cim_header_spad_read_count <= cim_header_spad_read_count + 1;
      if (u_dut.postop_cfg_valid && u_dut.postop_cfg_ready)
        postop_cfg_count <= postop_cfg_count + 1;
      if (u_dut.commit_cfg_valid && u_dut.commit_cfg_ready)
        commit_cfg_count <= commit_cfg_count + 1;
      if (u_dut.engine_rsp_valid && u_dut.engine_rsp_ready) begin
        engine_rsp_count <= engine_rsp_count + 1;
        check(u_dut.engine_rsp.produced_count ==
              expected_desc_count(u_dut.engine_rsp.desc_index),
              "engine response produced_count did not match descriptor");
      end
      if (u_dut.commit_rsp_valid && u_dut.commit_rsp_ready) begin
        commit_rsp_count <= commit_rsp_count + 1;
        check(u_dut.commit_rsp.committed_count ==
              expected_desc_count(u_dut.commit_rsp.desc_index),
              "commit response committed_count did not match descriptor");
      end
      if ((u_dut.sequencer_state == CTRL_BARRIER) &&
          (sequencer_state_q != CTRL_BARRIER)) begin
        barrier_entry_count <= barrier_entry_count + 1;
        if (u_dut.current_desc_index < 7)
          barrier_desc_seen[u_dut.current_desc_index] <= 1'b1;
        check(COMBINED_P ?
              ((u_dut.current_desc_index == 0) ||
               (u_dut.current_desc_index == 1) ||
               (u_dut.current_desc_index == 2) ||
               (u_dut.current_desc_index == 5) ||
               (u_dut.current_desc_index == 6)) :
              (u_dut.current_desc_index == 0),
              "barrier was entered for an unexpected descriptor");
      end
      if (u_dut.role_swap_pulse) begin
        role_swap_count <= role_swap_count + 1;
        // The PC advances in the same barrier-release edge for non-last
        // descriptors.  dispatch_cmd retains the completed descriptor tag;
        // current_desc_index already names the following descriptor.
        if (u_dut.dispatch_cmd.desc_index < 7)
          swap_desc_seen[u_dut.dispatch_cmd.desc_index] <= 1'b1;
        check((COMBINED_P ?
               ((u_dut.dispatch_cmd.desc_index == 0) ||
                (u_dut.dispatch_cmd.desc_index == 1) ||
                (u_dut.dispatch_cmd.desc_index == 6)) :
               (u_dut.dispatch_cmd.desc_index == 0)) &&
              (sequencer_state_q == CTRL_BARRIER),
              "role swap was not released at an expected barrier");
      end
      if (u_dut.sequencer_error_valid) begin
        sequencer_error_count <= sequencer_error_count + 1;
        $display("SEQUENCER ERROR code=%02h detail=%02h addr=%016h",
                 u_dut.sequencer_error.code,
                 u_dut.sequencer_error.detail,
                 u_dut.sequencer_error.address);
      end
      if (u_dut.runtime_error_valid) begin
        runtime_error_count <= runtime_error_count + 1;
        $display("RUNTIME ERROR code=%02h detail=%02h addr=%016h",
                 u_dut.runtime_error.code,
                 u_dut.runtime_error.detail,
                 u_dut.runtime_error.address);
      end
    end
  end

  initial begin
    if (COMBINED_P && CIM_HEADER_P)
      $fatal(1, "COMBINED_P and CIM_HEADER_P are mutually exclusive");
    clk = 1'b0;
    rst_n = 1'b0;
    failures = 0;
    s_axil_awaddr  = '0;
    s_axil_awprot  = '0;
    s_axil_awvalid = 1'b0;
    s_axil_wdata   = '0;
    s_axil_wstrb   = '0;
    s_axil_wvalid  = 1'b0;
    s_axil_bready  = 1'b0;
    s_axil_araddr  = '0;
    s_axil_arprot  = '0;
    s_axil_arvalid = 1'b0;
    s_axil_rready  = 1'b0;

    $readmemh("model_image/descriptors.mem", descriptor_program);
    #1;
    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;
    wait (u_dut.core_rst_ni === 1'b1);
    repeat (2) @(posedge clk);

    // Publish the selected program through the same software-visible path
    // that a CPU uses; no hierarchical DUT descriptor preload is used.
    axil_write(12'h700, 32'h0000_0001);
    axil_write(12'h704, PROGRAM_DESC_COUNT);
    axil_write(12'h708, TEST_PROGRAM_ID);
    axil_write(12'h70c, TEST_MODEL_ID);
    axil_write(12'h710, {24'b0, TEST_PROFILE});
    for (program_desc = 0; program_desc < PROGRAM_DESC_COUNT;
         program_desc = program_desc + 1) begin
      axil_write(12'h100 + program_desc*16,
                 descriptor_program[program_desc].w0);
      axil_write(12'h104 + program_desc*16,
                 descriptor_program[program_desc].w1);
      axil_write(12'h108 + program_desc*16,
                 descriptor_program[program_desc].w2);
      axil_write(12'h10c + program_desc*16,
                 descriptor_program[program_desc].w3);
    end
    axil_write(12'h700, 32'h0000_0002);

    axil_read(12'h714, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && csr_data[9] && csr_data[8] &&
          (csr_data[6:0] == PROGRAM_DESC_COUNT),
          "descriptor program was not atomically published");
    axil_read(12'h718, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 32'd1),
          "Header descriptor generation was not one");
    axil_read(12'h71c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == TEST_PROGRAM_ID),
          "Header program ID was not published atomically");

    axil_write(12'h010, 32'h0000_0001);
    axil_write(12'h018, INPUT_BASE[31:0]);
    axil_write(12'h01c, INPUT_BASE[63:32]);
    axil_write(12'h020, OUTPUT_BASE[31:0]);
    axil_write(12'h024, OUTPUT_BASE[63:32]);
    axil_write(12'h028, {16'b0, TEST_JOB_ID});
    axil_write(12'h02c, MAX_JOB_CYCLES);
    axil_read(12'h038, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) &&
          (csr_data == (32'h0001_4400 | PROGRAM_DESC_COUNT)),
          "MODEL_INFO did not expose the selected descriptor count");
    axil_write(12'h004, 32'h0000_0001);

    timeout = 0;
    while ((completion_count == 0) && (timeout < MAX_JOB_CYCLES)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check(completion_count == 1,
          "production-shape Header did not complete exactly once");
    job_cycle_count = timeout;
    timeout = 0;
    while (((u_dut.sequencer_state != CTRL_IDLE) || !irq) &&
           (timeout < 100)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check((u_dut.sequencer_state == CTRL_IDLE) && irq,
          "Header completion did not return IDLE with IRQ asserted");
    @(posedge clk);
    #1;

    // In the Header-only job physical A still contains the loaded input.  In
    // the combined job descriptor 1 intentionally reuses physical A for its
    // 16->8 PW output, so the input is proven by DMA transaction coverage and
    // the downstream full-tensor golden instead of inspected after overwrite.
    if (!COMBINED_P) begin
      for (w = 0; w < TEST_W; w = w + 1) begin
        for (h = 0; h < TEST_HIN; h = h + 1) begin
          actual_spad_value =
              u_dut.u_activation_spad.act_a_mem[0][w*TEST_HIN+h];
          check($signed(actual_spad_value) == input_value(w, h),
                $sformatf("input SPAD mismatch w=%0d h=%0d got=%0d expected=%0d",
                          w, h, $signed(actual_spad_value), input_value(w, h)));
        end
      end
    end

    // Cache the width-only Transition branch once.  This avoids recomputing
    // the H reduction for each of the 20 final-height positions while keeping
    // the golden equations independent from the DUT implementation.
    if (COMBINED_P) begin
      for (w = 0; w < TEST_W; w = w + 1) begin
        for (c = 0; c < 8; c = c + 1)
          cached_pool[w*8+c] = transition_pool_value(w, c);
      end
      for (w = 0; w < TEST_W; w = w + 1) begin
        for (c = 0; c < 8; c = c + 1) begin
          cache_affine = -cached_pool[w*8+c];
          if (w > 0)
            cache_affine = cache_affine + cached_pool[(w-1)*8+c];
          if (w + 1 < TEST_W)
            cache_affine = cache_affine + cached_pool[(w+1)*8+c];
          cache_affine = cache_affine + 65_536;
          cache_address = (cache_affine >>> 16) + 128;
          if (cache_address < 0) cache_address = 0;
          if (cache_address > 255) cache_address = 255;
          cache_lut_value = 32 + ((3 * cache_address) / 4);
          cached_f1[w*8+c] =
              sat24_int((cache_affine * cache_lut_value) >>> 8);
        end
      end
    end

    observed_checksum = 0;
    observed_nonzero = 0;
    observed_min = 8_388_607;
    observed_max = -8_388_608;
    for (w = 0; w < TEST_W; w = w + 1) begin
      for (h = 0; h < TEST_HOUT; h = h + 1) begin
        for (c = 0; c < FINAL_COUT; c = c + 1) begin
          row = ((w*TEST_HOUT+h)*FINAL_CGROUPS) + (c/4);
          bank = c % 4;
          actual_spad_value =
              u_dut.u_activation_spad.act_b_mem[bank][row];
          if (COMBINED_P) begin
            expected_value = sat24_int(
                transition_dw_h_value(w, h, c) + cached_f1[w*8+c]);
            if (expected_value < 0) expected_value = 0;
          end else begin
            expected_value = golden_value(w, h, c);
          end
          check($signed(actual_spad_value) == expected_value,
                $sformatf("final SPAD mismatch w=%0d h=%0d c=%0d got=%0d expected=%0d",
                          w, h, c, $signed(actual_spad_value),
                          expected_value));
          observed_checksum = observed_checksum + $signed(actual_spad_value);
          if ($signed(actual_spad_value) != 0)
            observed_nonzero = observed_nonzero + 1;
          if ($signed(actual_spad_value) < observed_min)
            observed_min = $signed(actual_spad_value);
          if ($signed(actual_spad_value) > observed_max)
            observed_max = $signed(actual_spad_value);
        end
      end
    end

    for (output_index = 0; output_index < OUTPUT_ELEMENTS;
         output_index = output_index + 1) begin
      output_w = (output_index / FINAL_COUT) / TEST_HOUT;
      output_h = (output_index / FINAL_COUT) % TEST_HOUT;
      output_c = output_index % FINAL_COUT;
      if (COMBINED_P) begin
        expected_value = sat24_int(
            transition_dw_h_value(output_w, output_h, output_c) +
            cached_f1[output_w*8+output_c]);
        if (expected_value < 0) expected_value = 0;
      end else begin
        expected_value = golden_value(output_w, output_h, output_c);
      end
      check($signed(output_words[output_index]) ==
            expected_value,
            $sformatf("DMA output[%0d]=%0d expected=%0d",
                      output_index, $signed(output_words[output_index]),
                      expected_value));
    end

    check(observed_checksum ==
          (COMBINED_P ? 64'sd3_123_227_321 : 64'sd6_270_149),
          "full-tensor checksum did not match generated manifest");
    check(COMBINED_P ?
          ((observed_nonzero == 16_160) &&
           (observed_min == 65_108) && (observed_max == 262_754)) :
          ((observed_nonzero == 16_515) &&
           (observed_min == 0) && (observed_max == 1_287)),
          "full-tensor nonzero/min/max did not match manifest");

    check(FINAL_OUTPUT_ELEMENTS == (COMBINED_P ? 16_160 : 32_320),
          "selected final output element count is inconsistent");
    check(FINAL_OUTPUT_ROWS == (COMBINED_P ? 4_040 : 8_080),
          "selected final output row count is inconsistent");
    check(ar_burst_count == 127,
          "4040-element input used unexpected AR burst count");
    check(r_beat_count == INPUT_BEATS,
          "input DMA did not accept exactly 2020 R beats");
    check((aw_burst_count == 1) && (w_beat_count == OUTPUT_BEATS) &&
          (b_response_count == 1),
          "output DMA transaction counts were not 1/6/1");
    check((dispatch_count == PROGRAM_DESC_COUNT) &&
          (nfu_launch_count == (CIM_HEADER_P ? 0 : PROGRAM_DESC_COUNT)) &&
          (cim_launch_count == (CIM_HEADER_P ? 1 : 0)) &&
          (postop_cfg_count == PROGRAM_DESC_COUNT) &&
          (commit_cfg_count == PROGRAM_DESC_COUNT),
          "program engine/post-op/commit launch counts were incorrect");
    if (CIM_HEADER_P) begin
      // N64/M8: 2 resident M8 groups x 32 ICP programming beats;
      // 127 position tiles x 2 groups; only the first group issues 2,032
      // logical Header windows because the second group replays K64 cache.
      check(cim_program_count == 64,
            $sformatf("CIM Header program count=%0d expected=64",
                      cim_program_count));
      check(cim_compute_count == 254,
            $sformatf("CIM Header compute count=%0d expected=254",
                      cim_compute_count));
      check(cim_spatial_line_count == 2020,
            $sformatf("CIM Header logical window count=%0d expected=2020",
                      cim_spatial_line_count));
      check(cim_header_spad_read_count == 4040,
            $sformatf("CIM Header line-buffer SPAD reads=%0d expected=4040",
                      cim_header_spad_read_count));
      check(u_dut.cim_precision_sat_count == 0,
            "CIM Header A8-exact-range fixture unexpectedly saturated");
    end else begin
      check((cim_program_count == 0) && (cim_compute_count == 0) &&
            (cim_spatial_line_count == 0),
            "NFU-only fixture generated CIM traffic");
    end
    check((engine_rsp_count == PROGRAM_DESC_COUNT) &&
          (commit_rsp_count == PROGRAM_DESC_COUNT),
          "program did not retire one engine and commit response per descriptor");
    check(COMBINED_P ?
          ((barrier_entry_count == 5) &&
           (barrier_desc_seen == 7'b110_0111) &&
           (role_swap_count == 3) &&
           (swap_desc_seen == 7'b100_0011)) :
          ((barrier_entry_count == 1) &&
           (barrier_desc_seen == 7'b000_0001) &&
           (role_swap_count == 1) &&
           (swap_desc_seen == 7'b000_0001)),
          "barrier/swap descriptor sets did not match the selected program");
    check(u_dut.src_role_is_b,
          "physical B was not the final logical ACT_SRC role");
    check((completion_count == 1) && (irq_rise_count == 1),
          "Header did not generate one completion and one IRQ edge");
    check((sequencer_error_count == 0) && (runtime_error_count == 0) &&
          !u_dut.error_sticky && !u_dut.sequencer_fatal,
          "successful Header left an architectural error");

    axil_read(12'h008, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) &&
          (csr_data == 32'h0000_01d2),
          "STATUS did not report successful Header completion");
    axil_read(12'h00c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 0),
          "ERROR_STATUS was nonzero after Header completion");
    axil_read(12'h014, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 1),
          "IRQ_STATUS did not latch Header completion");
    axil_write(12'h014, 32'h0000_0001);
    repeat (3) @(posedge clk);
    check(!irq, "Header IRQ did not clear through IRQ_STATUS.W1C");

    if (failures == 0) begin
      $display("W101_E2E_SUMMARY combined=%0d cim_header=%0d checksum=%0d nonzero=%0d min=%0d max=%0d cycles=%0d",
               COMBINED_P, CIM_HEADER_P,
               observed_checksum, observed_nonzero,
               observed_min, observed_max, job_cycle_count);
      if (COMBINED_P)
        $display("PASS: kws_npu_top Header plus Transition block0 W101 end-to-end test");
      else if (CIM_HEADER_P)
        $display("PASS: kws_npu_top production W101 Header CIM spatial end-to-end test");
      else
        $display("PASS: kws_npu_top production W101 Header end-to-end test");
      $finish;
    end
    $fatal(1, "FAIL: %0d production W101 E2E checks failed", failures);
  end

endmodule
