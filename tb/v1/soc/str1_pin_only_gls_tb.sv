`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"

// Pure Pin-Only / Force-Free Gate-Level Simulation (GLS) & Power-Ready Testbench (P5)
// Strictly ZERO hierarchical references (no u_dut.internal_sig) and ZERO force statements!
// Works identically on RTL and synthesized post-synthesis gate-level netlists (funcsim + glbl).

module str1_pin_only_gls_tb;
  import kws_soc_pkg::*;
  import kws_npu_abi2_pkg::*;

  logic clk_i = 0;
  logic i2s_clk_i = 0;
  always #10 clk_i = ~clk_i;     // 50 MHz
  always #23 i2s_clk_i = ~i2s_clk_i;

  logic rst_ni = 0;
  logic flush_i = 0;
  logic [11:0] s_axil_awaddr = 0, s_axil_araddr = 0;
  logic [2:0] s_axil_awprot = 0, s_axil_arprot = 0;
  logic s_axil_awvalid = 0, s_axil_awready;
  logic [31:0] s_axil_wdata = 0, s_axil_rdata;
  logic [3:0] s_axil_wstrb = 4'hf;
  logic s_axil_wvalid = 0, s_axil_wready;
  logic [1:0] s_axil_bresp, s_axil_rresp;
  logic s_axil_bvalid, s_axil_bready = 0;
  logic s_axil_arvalid = 0, s_axil_arready;
  logic s_axil_rvalid, s_axil_rready = 0;

  logic irq_o, busy_o;
  logic [3:0] phase_o;
  logic cu_per_clk_ready_i = 1'b1;
  logic cu_per_sleep_ok_o, cu_per_wake_req_o;

  logic [0:0] m_axi_arid, m_axi_awid;
  logic [63:0] m_axi_araddr, m_axi_rdata = 0, m_axi_awaddr, m_axi_wdata;
  logic [7:0] m_axi_arlen, m_axi_awlen, m_axi_wstrb;
  logic [2:0] m_axi_arsize, m_axi_awsize, m_axi_arprot, m_axi_awprot;
  logic [1:0] m_axi_arburst, m_axi_awburst;
  logic m_axi_arlock, m_axi_awlock;
  logic [3:0] m_axi_arcache, m_axi_awcache, m_axi_arqos, m_axi_awqos;
  logic m_axi_arvalid, m_axi_arready;
  logic m_axi_rlast = 0, m_axi_rvalid = 0, m_axi_rready;
  logic m_axi_awvalid, m_axi_awready;
  logic m_axi_wlast, m_axi_wvalid, m_axi_wready;
  logic m_axi_bvalid = 0, m_axi_bready;

  logic trace_exec_write_valid_o;
  logic [6:0] trace_descriptor_index_o;
  logic [1:0] trace_buffer_o;
  logic [3:0] trace_lane_valid_o;
  logic [51:0] trace_addr_flat;
  logic [31:0] trace_data_flat;

  logic macro_cim_en_o, macro_wsignd_cfg_o, macro_compute_ready_i, macro_acc_valid_i;
  logic [4:0] macro_cim_row_addr_o;
  logic [255:0] macro_xin_o;
  logic [7:0] macro_reuse_count_cfg_o;
  logic [95:0] macro_acc_out_i;
  logic macro_global_rw_en_o, macro_global_rw_mode_o, macro_global_ready_i, macro_global_done_i;
  logic [8:0] macro_global_row_addr_o;
  logic [63:0] macro_global_wdata_o;
  logic [7:0] macro_global_bwen_o;
  logic macro_err_valid_i;
  logic [3:0] macro_err_code_i;

  logic [31:0] cu_awaddr_o, cu_wdata_o, cu_araddr_o, cu_rdata_i = 0;
  logic [3:0] cu_wstrb_o;
  logic cu_awvalid_o, cu_awready_i = 1, cu_wvalid_o, cu_wready_i = 1;
  logic cu_bvalid_i = 0, cu_bready_o;
  logic cu_arvalid_o, cu_arready_i = 1, cu_rvalid_i = 0, cu_rready_o;

  logic cu_backend_ready_o, cu_backend_audio_ready_o;
  logic [2:0] cu_backend_cap_o;
  logic [31:0] cu_backend_audio_cap_o, cu_model_generation_o;
  logic cu_result_valid_o, cu_result_ready_i = 0;
  logic [31:0] cu_result_seq_o, cu_result_id_o, cu_result_error_o, cu_result_bytes_o;
  logic [63:0] cu_result_fault_addr_o;

  logic cu_task_active_i = 0, cu_task_valid_i = 0, cu_task_ready_o;
  logic [31:0] cu_task_seq_i = 0, cu_task_id_i = 0;
  logic [63:0] cu_task_input_addr_i = 0, cu_task_output_addr_i = 0, cu_task_audio_desc_addr_i = 0;
  logic [31:0] cu_task_input_bytes_i = 0, cu_task_output_capacity_i = 0;
  logic [31:0] cu_task_resource_mask_i = 0, cu_task_flags_i = 0, cu_task_generation_i = 0;
  logic cu_task_audio_valid_i = 0;
  logic [31:0] cu_task_audio_desc_bytes_i = 0;
  logic cu_evt_valid_i = 0, cu_evt_ready_o;
  logic [7:0] cu_evt_id_i = 0;
  logic cu_quiesce_req_i = 0, cu_reclaim_req_i = 0, cu_quiesce_ack_o;
  logic cu_abort_req_i = 0, cu_abort_ack_o, cu_idle_o, cu_soc_fault_i = 0;

  logic [31:0] i2s_data_i = 0, i2s_seq_i = 0;
  logic i2s_channel_i = 0, i2s_valid_i = 0, i2s_ready_o;
  logic i2s_active_i = 0, i2s_fault_i = 0, i2s_attached_o;

  abi2_kws_axi_top u_dut (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .s_axil_awaddr(s_axil_awaddr), .s_axil_awprot(s_axil_awprot),
    .s_axil_awvalid(s_axil_awvalid), .s_axil_awready(s_axil_awready),
    .s_axil_wdata(s_axil_wdata), .s_axil_wstrb(s_axil_wstrb),
    .s_axil_wvalid(s_axil_wvalid), .s_axil_wready(s_axil_wready),
    .s_axil_bresp(s_axil_bresp), .s_axil_bvalid(s_axil_bvalid), .s_axil_bready(s_axil_bready),
    .s_axil_araddr(s_axil_araddr), .s_axil_arprot(s_axil_arprot),
    .s_axil_arvalid(s_axil_arvalid), .s_axil_arready(s_axil_arready),
    .s_axil_rdata(s_axil_rdata), .s_axil_rresp(s_axil_rresp),
    .s_axil_rvalid(s_axil_rvalid), .s_axil_rready(s_axil_rready),
    .irq_o(irq_o), .busy_o(busy_o), .phase_o(phase_o),
    .cu_per_clk_ready_i(cu_per_clk_ready_i), .cu_per_sleep_ok_o(cu_per_sleep_ok_o), .cu_per_wake_req_o(cu_per_wake_req_o),
    .m_axi_arid(m_axi_arid), .m_axi_araddr(m_axi_araddr), .m_axi_arlen(m_axi_arlen),
    .m_axi_arsize(m_axi_arsize), .m_axi_arburst(m_axi_arburst), .m_axi_arlock(m_axi_arlock),
    .m_axi_arcache(m_axi_arcache), .m_axi_arprot(m_axi_arprot), .m_axi_arqos(m_axi_arqos),
    .m_axi_arvalid(m_axi_arvalid), .m_axi_arready(m_axi_arready),
    .m_axi_rid(1'b0), .m_axi_rdata(m_axi_rdata), .m_axi_rresp(2'b00),
    .m_axi_rlast(m_axi_rlast), .m_axi_rvalid(m_axi_rvalid), .m_axi_rready(m_axi_rready),
    .m_axi_awid(m_axi_awid), .m_axi_awaddr(m_axi_awaddr), .m_axi_awlen(m_axi_awlen),
    .m_axi_awsize(m_axi_awsize), .m_axi_awburst(m_axi_awburst), .m_axi_awlock(m_axi_awlock),
    .m_axi_awcache(m_axi_awcache), .m_axi_awprot(m_axi_awprot), .m_axi_awqos(m_axi_awqos),
    .m_axi_awvalid(m_axi_awvalid), .m_axi_awready(m_axi_awready),
    .m_axi_wdata(m_axi_wdata), .m_axi_wstrb(m_axi_wstrb), .m_axi_wlast(m_axi_wlast),
    .m_axi_wvalid(m_axi_wvalid), .m_axi_wready(m_axi_wready),
    .m_axi_bid(1'b0), .m_axi_bresp(2'b00), .m_axi_bvalid(m_axi_bvalid), .m_axi_bready(m_axi_bready),
    .macro_cim_en_o(macro_cim_en_o), .macro_cim_row_addr_o(macro_cim_row_addr_o),
    .macro_xin_o(macro_xin_o), .macro_wsignd_cfg_o(macro_wsignd_cfg_o),
    .macro_reuse_count_cfg_o(macro_reuse_count_cfg_o), .macro_compute_ready_i(macro_compute_ready_i),
    .macro_acc_out_i(macro_acc_out_i), .macro_acc_valid_i(macro_acc_valid_i),
    .macro_global_rw_en_o(macro_global_rw_en_o), .macro_global_rw_mode_o(macro_global_rw_mode_o),
    .macro_global_row_addr_o(macro_global_row_addr_o), .macro_global_wdata_o(macro_global_wdata_o),
    .macro_global_bwen_o(macro_global_bwen_o), .macro_global_ready_i(macro_global_ready_i),
    .macro_global_done_i(macro_global_done_i), .macro_err_valid_i(macro_err_valid_i), .macro_err_code_i(macro_err_code_i),
    .cu_awaddr_o(cu_awaddr_o), .cu_awvalid_o(cu_awvalid_o), .cu_awready_i(cu_awready_i),
    .cu_wdata_o(cu_wdata_o), .cu_wstrb_o(cu_wstrb_o), .cu_wvalid_o(cu_wvalid_o), .cu_wready_i(cu_wready_i),
    .cu_bresp_i(2'b00), .cu_bvalid_i(cu_bvalid_i), .cu_bready_o(cu_bready_o),
    .cu_araddr_o(cu_araddr_o), .cu_arvalid_o(cu_arvalid_o), .cu_arready_i(cu_arready_i),
    .cu_rdata_i(cu_rdata_i), .cu_rresp_i(2'b00), .cu_rvalid_i(cu_rvalid_i), .cu_rready_o(cu_rready_o),
    .cu_backend_ready_o(cu_backend_ready_o), .cu_backend_cap_o(cu_backend_cap_o),
    .cu_backend_audio_ready_o(cu_backend_audio_ready_o), .cu_backend_audio_cap_o(cu_backend_audio_cap_o),
    .cu_model_generation_o(cu_model_generation_o),
    .cu_result_valid_o(cu_result_valid_o), .cu_result_ready_i(cu_result_ready_i),
    .cu_result_seq_o(cu_result_seq_o), .cu_result_id_o(cu_result_id_o),
    .cu_result_error_o(cu_result_error_o), .cu_result_bytes_o(cu_result_bytes_o),
    .cu_result_fault_addr_o(cu_result_fault_addr_o),
    .cu_task_active_i(cu_task_active_i), .cu_task_valid_i(cu_task_valid_i), .cu_task_ready_o(cu_task_ready_o),
    .cu_task_seq_i(cu_task_seq_i), .cu_task_id_i(cu_task_id_i),
    .cu_task_input_addr_i(cu_task_input_addr_i), .cu_task_output_addr_i(cu_task_output_addr_i),
    .cu_task_input_bytes_i(cu_task_input_bytes_i), .cu_task_output_capacity_i(cu_task_output_capacity_i),
    .cu_task_resource_mask_i(cu_task_resource_mask_i), .cu_task_flags_i(cu_task_flags_i),
    .cu_task_generation_i(cu_task_generation_i), .cu_task_audio_valid_i(cu_task_audio_valid_i),
    .cu_task_audio_desc_addr_i(cu_task_audio_desc_addr_i), .cu_task_audio_desc_bytes_i(cu_task_audio_desc_bytes_i),
    .cu_evt_valid_i(cu_evt_valid_i), .cu_evt_id_i(cu_evt_id_i), .cu_evt_ready_o(cu_evt_ready_o),
    .cu_quiesce_req_i(cu_quiesce_req_i), .cu_reclaim_req_i(cu_reclaim_req_i), .cu_quiesce_ack_o(cu_quiesce_ack_o),
    .cu_abort_req_i(cu_abort_req_i), .cu_abort_ack_o(cu_abort_ack_o), .cu_idle_o(cu_idle_o), .cu_soc_fault_i(cu_soc_fault_i),
    .i2s_clk_i(i2s_clk_i), .i2s_data_i(i2s_data_i), .i2s_channel_i(i2s_channel_i),
    .i2s_seq_i(i2s_seq_i), .i2s_valid_i(i2s_valid_i), .i2s_ready_o(i2s_ready_o),
    .i2s_active_i(i2s_active_i), .i2s_fault_i(i2s_fault_i), .i2s_attached_o(i2s_attached_o)
  );

  abi2_cim_macro_model u_macro (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .cim_en_i(macro_cim_en_o), .cim_row_addr_i(macro_cim_row_addr_o),
    .xin_i(macro_xin_o), .wsignd_cfg_i(macro_wsignd_cfg_o),
    .reuse_count_cfg_i(macro_reuse_count_cfg_o), .compute_ready_o(macro_compute_ready_i),
    .acc_out_o(macro_acc_out_i), .acc_valid_o(macro_acc_valid_i),
    .global_rw_en_i(macro_global_rw_en_o), .global_rw_mode_i(macro_global_rw_mode_o),
    .global_row_addr_i(macro_global_row_addr_o), .global_wdata_i(macro_global_wdata_o),
    .global_bwen_i(macro_global_bwen_o), .global_ready_o(macro_global_ready_i),
    .global_done_o(macro_global_done_i), .err_valid_o(macro_err_valid_i), .err_code_o(macro_err_code_i)
  );

  // Pin-only X-propagation monitor on all primary control outputs after reset!
  integer checks = 0;
  always @(posedge clk_i) begin
    if (rst_ni) begin
      if ($isunknown({s_axil_awready, s_axil_wready, s_axil_bvalid, s_axil_arready, s_axil_rvalid,
                      irq_o, busy_o, cu_idle_o, cu_task_ready_o, cu_result_valid_o,
                      m_axi_awvalid, m_axi_wvalid, m_axi_arvalid, cu_awvalid_o, cu_wvalid_o, cu_arvalid_o})) begin
        $fatal(1, "PIN_ONLY_GLS_X_PROPAGATION_DETECTED on primary control pins!");
      end
    end
  end

  logic [63:0] mem [0:8191];
  logic aw_act = 0, ar_act = 0;
  logic [63:0] wa = 0, ra = 0;
  integer wi = 0, wn = 0, ri = 0, rn = 0;
  assign m_axi_awready = rst_ni && !aw_act && !m_axi_bvalid;
  assign m_axi_wready  = rst_ni && aw_act;
  assign m_axi_arready = rst_ni && !ar_act && !m_axi_rvalid;

  always @(posedge clk_i) begin
    if (!rst_ni) begin aw_act <= 0; ar_act <= 0; m_axi_bvalid <= 0; m_axi_rvalid <= 0; end
    else begin
      if (m_axi_awvalid && m_axi_awready) begin aw_act <= 1; wa <= m_axi_awaddr; wi <= 0; wn <= int'(m_axi_awlen) + 1; end
      if (m_axi_wvalid && m_axi_wready) begin
        for (int b = 0; b < 8; b++)
          if (m_axi_wstrb[b]) mem[((wa - 64'h1c010000) >> 3) + wi][b*8+:8] <= m_axi_wdata[b*8+:8];
        if (m_axi_wlast) begin aw_act <= 0; m_axi_bvalid <= 1; end else wi <= wi + 1;
      end
      if (m_axi_bvalid && m_axi_bready) m_axi_bvalid <= 0;
      if (m_axi_arvalid && m_axi_arready) begin ar_act <= 1; ra <= m_axi_araddr; ri <= 0; rn <= int'(m_axi_arlen) + 1; end
      if (ar_act && !m_axi_rvalid) begin
        m_axi_rvalid <= 1; m_axi_rdata <= mem[((ra - 64'h1c010000) >> 3) + ri]; m_axi_rlast <= (ri == rn - 1);
      end
      if (m_axi_rvalid && m_axi_rready) begin m_axi_rvalid <= 0; if (m_axi_rlast) ar_act <= 0; else ri <= ri + 1; end
    end
  end

  logic [31:0] mgr_seq = 1, mgr_grant = 0, evt_idx = 0, evt_mask = 0, src_cnt = 0, src_seq = 10;
  logic src_run = 0, src_stop = 0, src_done = 0, c_aw = 0, c_w = 0;
  logic [31:0] c_awa = 0, c_wd = 0;
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      cu_bvalid_i <= 0; cu_rvalid_i <= 0; c_aw <= 0; c_w <= 0; mgr_grant <= 0; evt_mask <= 0;
      src_run <= 0; src_stop <= 0; i2s_active_i <= 0;
    end else begin
      if (cu_awvalid_o && cu_awready_i) begin c_aw <= 1; c_awa <= cu_awaddr_o; end
      if (cu_wvalid_o && cu_wready_i)   begin c_w  <= 1; c_wd  <= cu_wdata_o;  end
      if ((c_aw || (cu_awvalid_o && cu_awready_i)) && (c_w || (cu_wvalid_o && cu_wready_i))) begin
        logic [31:0] a, d;
        a = c_aw ? c_awa : cu_awaddr_o; d = c_w ? c_wd : cu_wdata_o;
        c_aw <= 0; c_w <= 0; cu_bvalid_i <= 1;
        case (a)
          32'h1a107080: begin mgr_grant <= d; mgr_seq <= mgr_seq + 1; end
          32'h1a107084: mgr_grant <= 0;
          32'h1a107200: evt_idx <= d;
          32'h1a107208: if (d == 1) evt_mask[evt_idx - 12] <= 1; else evt_mask[evt_idx - 12] <= 0;
          32'h1a102250: begin src_run <= 1; src_stop <= 0; i2s_active_i <= 1; src_seq <= src_seq + 1; end
          32'h1a102248: begin src_stop <= 1; src_run <= 0; end
          default: ;
        endcase
      end
      if (cu_bvalid_i && cu_bready_o) cu_bvalid_i <= 0;
      if (cu_arvalid_o && cu_arready_i) begin
        cu_rvalid_i <= 1; cu_rdata_i <= 0;
        case (cu_araddr_o)
          32'h1a107090: cu_rdata_i <= mgr_seq;
          32'h1a107088: cu_rdata_i <= mgr_grant;
          32'h1a107204: cu_rdata_i <= 32'h400 | (evt_mask[evt_idx - 12] ? 32'h200 : 32'h0);
          32'h1a102254: cu_rdata_i <= {31'b0, i2s_active_i};
          32'h1a102258: cu_rdata_i <= src_cnt;
          32'h1a10225c: cu_rdata_i <= src_seq;
          default: ;
        endcase
      end
      if (cu_rvalid_i && cu_rready_o) cu_rvalid_i <= 0;
      if (src_stop && src_done) i2s_active_i <= 0;
    end
  end

  task automatic check(input logic cond, input string why);
    if (cond !== 1'b1) $fatal(1, "PIN_GLS_FAIL: %s", why);
    checks++;
  endtask

  task automatic w32(input logic [11:0] addr, input logic [31:0] val);
    @(negedge clk_i); s_axil_awaddr = addr; s_axil_awvalid = 1; s_axil_wdata = val; s_axil_wvalid = 1;
    fork
      begin do @(posedge clk_i); while (!s_axil_awready); @(negedge clk_i); s_axil_awvalid = 0; end
      begin do @(posedge clk_i); while (!s_axil_wready);  @(negedge clk_i); s_axil_wvalid  = 0; end
    join
    s_axil_bready = 1; do @(posedge clk_i); while (!s_axil_bvalid);
    check(s_axil_bresp === 2'b00, "AXIL write OKAY");
    @(negedge clk_i); s_axil_bready = 0;
  endtask

  task automatic r32(input logic [11:0] addr, output logic [31:0] val);
    @(negedge clk_i); s_axil_araddr = addr; s_axil_arvalid = 1;
    do @(posedge clk_i); while (!s_axil_arready);
    @(negedge clk_i); s_axil_arvalid = 0; s_axil_rready = 1;
    do @(posedge clk_i); while (!s_axil_rvalid);
    check(s_axil_rresp === 2'b00 && !$isunknown(s_axil_rdata), "AXIL read OKAY & known");
    val = s_axil_rdata;
    @(negedge clk_i); s_axil_rready = 0;
  endtask

  string fixture;
  logic [31:0] wb0[512], wb1[512], wb2[512], wb3[512], rd;
  logic [127:0] pb0[512], pb1[512], pb2[512], pb3[512];
  logic [7:0] lutb[3072];
  logic [15:0] pcm_mem[64000];
  logic [7:0] gold_logits[4320];

  initial begin
    int samples = 16500; // Produces 1st decision (n=100) + L2 compact ring write + IRQ!
    string p;
    if (!$value$plusargs("FIXTURE=%s", fixture)) fixture = "build/kws_v3/stream_r1";
    if ($value$plusargs("SAMPLES=%d", samples)) begin end

    for (int i = 0; i < 8192; i++) mem[i] = 64'd0;
    p = $sformatf("%s/model/weight_bank0.mem", fixture); $readmemh(p, wb0);
    p = $sformatf("%s/model/weight_bank1.mem", fixture); $readmemh(p, wb1);
    p = $sformatf("%s/model/weight_bank2.mem", fixture); $readmemh(p, wb2);
    p = $sformatf("%s/model/weight_bank3.mem", fixture); $readmemh(p, wb3);
    p = $sformatf("%s/model/param_bank0.mem", fixture);  $readmemh(p, pb0);
    p = $sformatf("%s/model/param_bank1.mem", fixture);  $readmemh(p, pb1);
    p = $sformatf("%s/model/param_bank2.mem", fixture);  $readmemh(p, pb2);
    p = $sformatf("%s/model/param_bank3.mem", fixture);  $readmemh(p, pb3);
    p = $sformatf("%s/model/lut.mem", fixture);          $readmemh(p, lutb);
    p = $sformatf("%s/pcm_fixture/pcm.mem", fixture);    $readmemh(p, pcm_mem);
    p = $sformatf("%s/pcm_fixture/logits.mem", fixture); $readmemh(p, gold_logits);

    repeat(8) @(negedge clk_i);
    rst_ni = 1;
    repeat(6) @(posedge i2s_clk_i);
    repeat(6) @(posedge clk_i);

    r32(CSR_VERSION, rd);
    check(rd == STR1_SESSION_ABI_VERSION, "GLS CSR_VERSION == 1.2");

    // Load model through external AXI-Lite portal only (zero backdoor!)
    w32(12'h800, 1); w32(CSR_MODEL_CONTROL, CSR_MODEL_BEGIN);
    w32(12'h808, MODEL_ID); w32(12'h80c, NUMERIC_PROFILE_W8A8_SYM_RNE);
    w32(12'h810, MODEL_PARAMETER_RECORDS); w32(12'h814, MODEL_LUT_BYTES); w32(12'h828, 15);
    for (int row = 0; row < 512; row++) begin
      for (int bank = 0; bank < 4; bank++) begin
        logic [31:0] w; logic [127:0] pv;
        case (bank)
          0: begin w = wb0[row]; pv = pb0[row]; end
          1: begin w = wb1[row]; pv = pb1[row]; end
          2: begin w = wb2[row]; pv = pb2[row]; end
          3: begin w = wb3[row]; pv = pb3[row]; end
        endcase
        w32(12'h820, row * 4 + bank); w32(12'h824, w); w32(12'h82c, 1);
        if (row * 4 + bank < MODEL_PARAMETER_RECORDS) begin
          w32(12'h830, row * 4 + bank);
          for (int j = 0; j < 4; j++) w32(12'h834 + j * 4, pv[j*32+:32]);
          w32(12'h844, 1);
        end
      end
    end
    for (int i = 0; i < MODEL_LUT_BYTES; i++) begin
      w32(12'h848, i); w32(12'h84c, {24'b0, lutb[i]}); w32(12'h850, 1);
    end
    w32(12'h800, 2);
    for (int i = 0; i < 8; i++) w32(CSR_IMAGE_SHA_BASE + i * 4, MODEL_IMAGE_SHA256[i*32+:32]);
    w32(CSR_MODEL_CONTROL, CSR_MODEL_PUBLISH);
    r32(CSR_MODEL_STATUS, rd);
    check(rd[0] && rd[2] && cu_model_generation_o == 32'd1, "GLS model published");

    // Prepare STR1 1.2 descriptor in external memory
    begin
      logic [1023:0] d = '0;
      d[DESC_W_MAGIC*32+:32]        = DESC_MAGIC;
      d[DESC_W_VERSION*32+:32]      = STR1_SESSION_ABI_VERSION;
      d[DESC_W_BYTES*32+:32]        = DESC_BYTES;
      d[DESC_W_MODEL*32+:32]        = MODEL_ID;
      d[DESC_W_PROGRAM*32+:32]      = PROGRAM_ID;
      d[DESC_W_GENERATION*32+:32]   = 32'd1;
      d[DESC_W_SAMPLE_RATE*32+:32]  = SAMPLE_RATE;
      d[DESC_W_RING_LO*32+:32]      = 32'h1c011000;
      d[DESC_W_RING_SLOTS*32+:32]   = 32'd16;
      d[DESC_W_CONTROL_LO*32+:32]   = 32'h1c010080;
      d[DESC_W_SAMPLE_LIMIT*32+:32] = samples;
      for (int i = 0; i < 16; i++) mem[i] = d[i*64+:64];
      mem[16] = {32'd77, 32'd1};
      mem[17] = 64'd0;
    end

    @(negedge clk_i);
    cu_task_seq_i = 32'd77; cu_task_id_i = 32'd88; cu_task_generation_i = 32'd1;
    cu_task_flags_i = TASK_FLAG_STREAM; cu_task_audio_valid_i = 1'b1;
    cu_task_audio_desc_addr_i = 64'h1c010000; cu_task_audio_desc_bytes_i = DESC_BYTES;
    cu_task_resource_mask_i = I2S_RESOURCE_MASK;
    cu_task_valid_i = 1'b1; cu_task_active_i = 1'b1;
    do @(posedge clk_i); while (!cu_task_ready_o);
    @(negedge clk_i); cu_task_valid_i = 1'b0;

    fork
      begin
        wait(src_run);
        src_done = 0; src_cnt = 0;
        for (int n = 0; n < samples * 2; n++) begin
          if (src_stop) break;
          @(negedge i2s_clk_i);
          i2s_seq_i = src_seq; i2s_channel_i = n[0];
          i2s_data_i = n[0] ? 32'habcd1234 : {16'd0, pcm_mem[n >> 1]};
          i2s_valid_i = 1'b1;
          do @(posedge i2s_clk_i); while (!i2s_ready_o && !src_stop);
          if (i2s_valid_i && i2s_ready_o) src_cnt++;
          @(negedge i2s_clk_i); i2s_valid_i = 1'b0;
        end
        repeat(4) @(negedge i2s_clk_i);
        src_done = 1;
      end
      begin
        wait(cu_result_valid_o);
        @(negedge clk_i);
        check(cu_result_error_o == ERR_NONE, "GLS STR1 session clean completion");
        cu_result_ready_i = 1'b1; @(negedge clk_i); cu_result_ready_i = 1'b0; cu_task_active_i = 1'b0;
      end
    join

    begin
      int published_n = int'(mem[18][31:0]);
      if (samples >= 16416) begin
        check(published_n >= 1, "GLS published at least 1 compact logit record");
        for (int r = 0; r < published_n; r++) begin
          logic [127:0] rec;
          rec = {mem[512 + 2*r + 1], mem[512 + 2*r]};
          check(!$isunknown(rec), "GLS compact record completely X-free");
          for (int b = 0; b < 12; b++)
            check(rec[b*8+:8] === gold_logits[r*12 + b], "GLS bit-exact A8 logit vs golden");
        end
      end
      $display("PIN_ONLY_GLS_PASS samples=%0d published=%0d checks=%0d", samples, published_n, checks);
    end
    $finish;
  end

  initial begin
    #1200000000;
    $fatal(1, "PIN_ONLY_GLS_WATCHDOG");
  end
endmodule
