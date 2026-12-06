`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"

// M-A2 Gap 2B (SCN-SUB-05): Quiet Template 4,839-Cycle Restore Mid-Flight Concurrent Exception TB
// Drives real VQ04 schedule + VQ04 quiet template (QUIET_ENABLE=1) through abi2_kws_axi_top
// and injects every concurrent exception strictly DURING the 4,839-cycle restore window
// (REST_WRITE / REST_ACK / REST_GAP), crossed with L2 AXI backpressure, followed by a clean
// subsequent session WITHOUT reloading the 44KB model SRAM (verifying zero residual deadlock
// and exact bit-for-bit VQ04 sparse golden logits + window_end + startup!).
//
// Injected mid-restore scenarios (all verified against real VQ04 PCM & template):
//   0. Normal full VQ04 quiet wake + 4,839-cycle restore + sparse golden logits verification
//   1. Mid-restore (REST_WRITE) cu_abort_req_i -> ERR_ABORTED, clean drain, I2S release
//   2. Mid-restore (REST_ACK)   cu_quiesce_req_i + cu_reclaim_req_i -> ERR_ABORTED, clean drain
//   3. Mid-restore (REST_WRITE) cooperative flush_i -> ERR_ABORTED, model+gen survive (B-02)
//   4. Mid-restore (REST_WRITE) i2s_fault_i -> ERR_PCM, clean drain
//   5. Mid-restore (REST_GAP)   cu_abort_req_i -> ERR_ABORTED on the exact atomic GAP commit boundary
//   6. Post-restore first-frame compute macro_err_valid_i -> ERR_CORE, clean drain (B-01 + VQ04)
//   7. Clean follow-up session WITHOUT model reload after all exceptions -> exact VQ04 golden match!

module kws_quiet_restore_exc_tb;
  import kws_soc_pkg::*;
  import kws_npu_abi2_pkg::*;

  logic clk = 0;
  logic i2s_clk = 0;
  always #5 clk = ~clk;
  always #7 i2s_clk = ~i2s_clk;

  integer checks = 0;
  integer seed_val = 1;
  integer mode_sel = -1;
  integer run_followup = 0;
  integer restore_exc_hits = 0;
  integer quiet_golden_recs = 0;

  task automatic check(input logic cond, input string msg);
    if (cond !== 1'b1) $fatal(1, "QUIET_RESTORE_EXC_FAIL: %s", msg);
    checks++;
  endtask

  // DUT ports
  logic rst_ni = 0, flush_i = 0;
  logic [11:0] s_awaddr = 0, s_araddr = 0;
  logic [31:0] s_wdata = 0, s_rdata;
  logic [3:0]  s_wstrb = 4'hf;
  logic s_awvalid = 0, s_awready, s_wvalid = 0, s_wready, s_bvalid, s_bready = 0;
  logic s_arvalid = 0, s_arready, s_rvalid, s_rready = 0;
  logic [1:0] s_bresp, s_rresp;
  logic irq_o, busy_o;
  logic [3:0] phase_o;

  logic [0:0] m_arid, m_awid;
  logic [63:0] m_araddr, m_awaddr, m_wdata, m_rdata = 0;
  logic [7:0] m_arlen, m_awlen, m_wstrb;
  logic [2:0] m_arsize, m_awsize, m_arprot, m_awprot;
  logic [1:0] m_arburst, m_awburst, m_rresp = 0, m_bresp = 0;
  logic m_arlock, m_awlock;
  logic [3:0] m_arcache, m_awcache, m_arqos, m_awqos;
  logic m_arvalid, m_arready, m_rvalid = 0, m_rready, m_rlast = 0;
  logic m_awvalid, m_awready, m_wvalid, m_wready, m_wlast, m_bvalid = 0, m_bready;

  logic macro_cim_en, macro_wsignd, macro_comp_rdy, macro_acc_vld;
  logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] macro_crow;
  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] macro_xin;
  logic [7:0] macro_reuse;
  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc;
  logic macro_grw_en, macro_grw_mode, macro_grdy, macro_gdone;
  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] macro_grow;
  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] macro_gwdata;
  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] macro_gbwen;
  logic model_macro_err, inject_macro_err = 0;
  logic [3:0] model_macro_code;

  logic [31:0] cu_awaddr, cu_wdata, cu_araddr, cu_rdata = 0;
  logic [3:0] cu_wstrb;
  logic cu_awvalid, cu_awready = 1, cu_wvalid, cu_wready = 1, cu_bvalid = 0, cu_bready;
  logic cu_arvalid, cu_arready = 1, cu_rvalid = 0, cu_rready;
  logic [1:0] cu_bresp = 0, cu_rresp = 0;

  logic cu_be_ready, cu_be_audio_ready;
  logic [2:0] cu_be_cap;
  logic [31:0] cu_be_audio_cap, cu_model_gen;
  logic cu_res_valid, cu_res_ready = 0;
  logic [31:0] cu_res_seq, cu_res_id, cu_res_err, cu_res_bytes;
  logic [63:0] cu_res_faddr;

  logic cu_task_act = 0, cu_task_vld = 0, cu_task_rdy, cu_task_aud_vld = 0;
  logic [31:0] cu_task_seq = 0, cu_task_id = 0, cu_task_rmask = 0, cu_task_flags = 0;
  logic [31:0] cu_task_gen = 0, cu_task_desc_b = 0;
  logic [63:0] cu_task_desc_a = 0;

  logic cu_evt_vld = 0, cu_evt_rdy;
  logic [7:0] cu_evt_id = 0;
  logic cu_quiesce = 0, cu_reclaim = 0, cu_quiesce_ack, cu_abort = 0, cu_abort_ack, cu_idle, cu_soc_fault = 0;

  logic [31:0] i2s_data = 0, i2s_seq = 1;
  logic i2s_chan = 0, i2s_vld = 0, i2s_rdy, i2s_act = 0, i2s_flt = 0, i2s_att;

  abi2_kws_axi_top #(
    .QUIET_ENABLE(1'b1),
    .QUIET_ON_SUM(-14'sd2200),
    .QUIET_OFF_SUM(-14'sd2240)
  ) u_dut (
    .clk_i(clk), .rst_ni(rst_ni), .flush_i(flush_i),
    .s_axil_awaddr(s_awaddr), .s_axil_awprot(3'b0), .s_axil_awvalid(s_awvalid), .s_axil_awready(s_awready),
    .s_axil_wdata(s_wdata), .s_axil_wstrb(s_wstrb), .s_axil_wvalid(s_wvalid), .s_axil_wready(s_wready),
    .s_axil_bresp(s_bresp), .s_axil_bvalid(s_bvalid), .s_axil_bready(s_bready),
    .s_axil_araddr(s_araddr), .s_axil_arprot(3'b0), .s_axil_arvalid(s_arvalid), .s_axil_arready(s_arready),
    .s_axil_rdata(s_rdata), .s_axil_rresp(s_rresp), .s_axil_rvalid(s_rvalid), .s_axil_rready(s_rready),
    .irq_o(irq_o), .busy_o(busy_o), .phase_o(phase_o),
    .m_axi_arid(m_arid), .m_axi_araddr(m_araddr), .m_axi_arlen(m_arlen), .m_axi_arsize(m_arsize),
    .m_axi_arburst(m_arburst), .m_axi_arlock(m_arlock), .m_axi_arcache(m_arcache), .m_axi_arprot(m_arprot),
    .m_axi_arqos(m_arqos), .m_axi_arvalid(m_arvalid), .m_axi_arready(m_arready),
    .m_axi_rid(1'b0), .m_axi_rdata(m_rdata), .m_axi_rresp(m_rresp), .m_axi_rlast(m_rlast),
    .m_axi_rvalid(m_rvalid), .m_axi_rready(m_rready),
    .m_axi_awid(m_awid), .m_axi_awaddr(m_awaddr), .m_axi_awlen(m_awlen), .m_axi_awsize(m_awsize),
    .m_axi_awburst(m_awburst), .m_axi_awlock(m_awlock), .m_axi_awcache(m_awcache), .m_axi_awprot(m_awprot),
    .m_axi_awqos(m_awqos), .m_axi_awvalid(m_awvalid), .m_axi_awready(m_awready),
    .m_axi_wdata(m_wdata), .m_axi_wstrb(m_wstrb), .m_axi_wlast(m_wlast), .m_axi_wvalid(m_wvalid), .m_axi_wready(m_wready),
    .m_axi_bid(1'b0), .m_axi_bresp(m_bresp), .m_axi_bvalid(m_bvalid), .m_axi_bready(m_bready),
    .trace_exec_write_valid_o(), .trace_descriptor_index_o(), .trace_buffer_o(),
    .trace_lane_valid_o(), .trace_addr_o(), .trace_data_o(),
    .macro_cim_en_o(macro_cim_en), .macro_cim_row_addr_o(macro_crow), .macro_xin_o(macro_xin),
    .macro_wsignd_cfg_o(macro_wsignd), .macro_reuse_count_cfg_o(macro_reuse),
    .macro_compute_ready_i(macro_comp_rdy), .macro_acc_out_i(macro_acc), .macro_acc_valid_i(macro_acc_vld),
    .macro_global_rw_en_o(macro_grw_en), .macro_global_rw_mode_o(macro_grw_mode),
    .macro_global_row_addr_o(macro_grow), .macro_global_wdata_o(macro_gwdata), .macro_global_bwen_o(macro_gbwen),
    .macro_global_ready_i(macro_grdy), .macro_global_done_i(macro_gdone),
    .macro_err_valid_i(model_macro_err || inject_macro_err), .macro_err_code_i(inject_macro_err ? 4'h5 : model_macro_code),
    .cu_awaddr_o(cu_awaddr), .cu_awvalid_o(cu_awvalid), .cu_awready_i(cu_awready),
    .cu_wdata_o(cu_wdata), .cu_wstrb_o(cu_wstrb), .cu_wvalid_o(cu_wvalid), .cu_wready_i(cu_wready),
    .cu_bresp_i(cu_bresp), .cu_bvalid_i(cu_bvalid), .cu_bready_o(cu_bready),
    .cu_araddr_o(cu_araddr), .cu_arvalid_o(cu_arvalid), .cu_arready_i(cu_arready),
    .cu_rdata_i(cu_rdata), .cu_rresp_i(cu_rresp), .cu_rvalid_i(cu_rvalid), .cu_rready_o(cu_rready),
    .cu_backend_ready_o(cu_be_ready), .cu_backend_cap_o(cu_be_cap),
    .cu_backend_audio_ready_o(cu_be_audio_ready), .cu_backend_audio_cap_o(cu_be_audio_cap),
    .cu_model_generation_o(cu_model_gen),
    .cu_result_valid_o(cu_res_valid), .cu_result_ready_i(cu_res_ready),
    .cu_result_seq_o(cu_res_seq), .cu_result_id_o(cu_res_id), .cu_result_error_o(cu_res_err),
    .cu_result_bytes_o(cu_res_bytes), .cu_result_fault_addr_o(cu_res_faddr),
    .cu_task_active_i(cu_task_act), .cu_task_valid_i(cu_task_vld), .cu_task_ready_o(cu_task_rdy),
    .cu_task_seq_i(cu_task_seq), .cu_task_id_i(cu_task_id),
    .cu_task_input_addr_i(64'd0), .cu_task_output_addr_i(64'd0),
    .cu_task_input_bytes_i(32'd0), .cu_task_output_capacity_i(32'd0),
    .cu_task_resource_mask_i(cu_task_rmask), .cu_task_flags_i(cu_task_flags),
    .cu_task_generation_i(cu_task_gen), .cu_task_audio_valid_i(cu_task_aud_vld),
    .cu_task_audio_desc_addr_i(cu_task_desc_a), .cu_task_audio_desc_bytes_i(cu_task_desc_b),
    .cu_evt_valid_i(cu_evt_vld), .cu_evt_id_i(cu_evt_id), .cu_evt_ready_o(cu_evt_rdy),
    .cu_quiesce_req_i(cu_quiesce), .cu_reclaim_req_i(cu_reclaim), .cu_quiesce_ack_o(cu_quiesce_ack),
    .cu_abort_req_i(cu_abort), .cu_abort_ack_o(cu_abort_ack), .cu_idle_o(cu_idle), .cu_soc_fault_i(cu_soc_fault),
    .i2s_clk_i(i2s_clk), .i2s_data_i(i2s_data), .i2s_channel_i(i2s_chan),
    .i2s_seq_i(i2s_seq), .i2s_valid_i(i2s_vld), .i2s_ready_o(i2s_rdy),
    .i2s_active_i(i2s_act), .i2s_fault_i(i2s_flt), .i2s_attached_o(i2s_att)
  );

  abi2_cim_macro_model u_macro (
    .clk_i(clk), .rst_ni(rst_ni),
    .cim_en_i(macro_cim_en), .cim_row_addr_i(macro_crow), .xin_i(macro_xin),
    .wsignd_cfg_i(macro_wsignd), .reuse_count_cfg_i(macro_reuse),
    .compute_ready_o(macro_comp_rdy), .acc_out_o(macro_acc), .acc_valid_o(macro_acc_vld),
    .global_rw_en_i(macro_grw_en), .global_rw_mode_i(macro_grw_mode),
    .global_row_addr_i(macro_grow), .global_wdata_i(macro_gwdata), .global_bwen_i(macro_gbwen),
    .global_ready_o(macro_grdy), .global_done_o(macro_gdone),
    .err_valid_o(model_macro_err), .err_code_o(model_macro_code)
  );

  // L2 memory with seeded AXI backpressure
  logic [63:0] mem [0:8191];
  logic m_aw_act = 0, m_ar_act = 0;
  logic [63:0] m_wa = 0, m_ra = 0;
  integer m_wi = 0, m_wn = 0, m_ri = 0, m_rn = 0;
  logic [31:0] lfsr = 32'h89ab_cdef;
  bit axi_bp_en = 1'b1;
  logic bp_ok;
  assign bp_ok = !axi_bp_en || (lfsr[1:0] != 2'b00);
  assign m_awready = rst_ni && !m_aw_act && !m_bvalid && bp_ok;
  assign m_wready  = rst_ni && m_aw_act && bp_ok;
  assign m_arready = rst_ni && !m_ar_act && !m_rvalid && bp_ok;

  always @(posedge clk) begin
    if (!rst_ni) begin
      m_aw_act <= 0; m_ar_act <= 0; m_bvalid <= 0; m_rvalid <= 0;
      lfsr <= 32'h89ab_cdef ^ seed_val;
    end else begin
      lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
      if (m_awvalid && m_awready) begin m_aw_act <= 1; m_wa <= m_awaddr; m_wi <= 0; m_wn <= int'(m_awlen) + 1; end
      if (m_wvalid && m_wready) begin
        for (int b = 0; b < 8; b++)
          if (m_wstrb[b]) mem[((m_wa - 64'h1c010000) >> 3) + m_wi][b*8+:8] <= m_wdata[b*8+:8];
        if (m_wlast) begin m_aw_act <= 0; m_bvalid <= 1; m_bresp <= 2'b00; end
        else m_wi <= m_wi + 1;
      end
      if (m_bvalid && m_bready) m_bvalid <= 0;
      if (m_arvalid && m_arready) begin m_ar_act <= 1; m_ra <= m_araddr; m_ri <= 0; m_rn <= int'(m_arlen) + 1; end
      if (m_ar_act && !m_rvalid && bp_ok) begin
        m_rvalid <= 1;
        m_rdata <= mem[((m_ra - 64'h1c010000) >> 3) + m_ri];
        m_rlast <= (m_ri == m_rn - 1);
      end
      if (m_rvalid && m_rready) begin
        m_rvalid <= 0;
        if (m_rlast) m_ar_act <= 0; else m_ri <= m_ri + 1;
      end
    end
  end

  // CU peripheral responder
  logic [31:0] mgr_seq = 1, mgr_grant = 0, evt_idx = 0, evt_mask = 0;
  logic src_run = 0, src_stop = 0, src_done = 0;
  logic [31:0] src_cnt = 0, src_seq = 10;
  logic cu_aw_seen = 0, cu_w_seen = 0;
  logic [31:0] cu_aw_lat = 0, cu_w_lat = 0;

  always @(posedge clk) begin
    if (!rst_ni) begin
      cu_bvalid <= 0; cu_rvalid <= 0; cu_aw_seen <= 0; cu_w_seen <= 0;
      mgr_grant <= 0; evt_mask <= 0; src_run <= 0; src_stop <= 0; i2s_act <= 0;
    end else begin
      if (cu_awvalid && cu_awready) begin cu_aw_seen <= 1; cu_aw_lat <= cu_awaddr; end
      if (cu_wvalid  && cu_wready)  begin cu_w_seen  <= 1; cu_w_lat  <= cu_wdata; end
      if ((cu_aw_seen || (cu_awvalid && cu_awready)) && (cu_w_seen || (cu_wvalid && cu_wready)) && !cu_bvalid) begin
        automatic logic [31:0] a = cu_aw_seen ? cu_aw_lat : cu_awaddr;
        automatic logic [31:0] d = cu_w_seen  ? cu_w_lat  : cu_wdata;
        cu_aw_seen <= 0; cu_w_seen <= 0; cu_bvalid <= 1;
        case (a)
          32'h1a107080: begin mgr_grant <= I2S_RESOURCE_MASK; mgr_seq <= mgr_seq + 1; end
          32'h1a107084: mgr_grant <= 0;
          32'h1a107200: evt_idx <= d;
          32'h1a107208: if (d == 1) evt_mask[evt_idx - 12] <= 1; else evt_mask[evt_idx - 12] <= 0;
          32'h1a102250: begin src_run <= 1; src_stop <= 0; i2s_act <= 1; src_seq <= src_seq + 1; end
          32'h1a102248: begin src_stop <= 1; src_run <= 0; end
          default: ;
        endcase
      end
      if (cu_bvalid && cu_bready) cu_bvalid <= 0;
      if (cu_arvalid && cu_arready) begin
        cu_rvalid <= 1; cu_rdata <= 0;
        case (cu_araddr)
          32'h1a107090: cu_rdata <= mgr_seq;
          32'h1a107088: cu_rdata <= mgr_grant;
          32'h1a10708c, 32'h1a10720c, 32'h1a102260: cu_rdata <= 0;
          32'h1a107204: cu_rdata <= 32'h400 | (evt_mask[evt_idx - 12] ? 32'h200 : 32'h0);
          32'h1a102254: cu_rdata <= {31'b0, i2s_act};
          32'h1a102258: cu_rdata <= src_cnt;
          32'h1a10225c: cu_rdata <= src_seq;
          default: ;
        endcase
      end
      if (cu_rvalid && cu_rready) cu_rvalid <= 0;
      if (src_stop && src_done) i2s_act <= 0;
    end
  end

  typedef enum int {
    QEXC_NONE_GOLDEN = 0,
    QEXC_ABORT_IN_WRITE = 1,
    QEXC_QUIESCE_RECLAIM_IN_ACK = 2,
    QEXC_FLUSH_IN_WRITE = 3,
    QEXC_I2S_FAULT_IN_WRITE = 4,
    QEXC_ABORT_IN_GAP = 5,
    QEXC_MACRO_ERR_POST_RESTORE = 6
  } qexc_e;

  covergroup cg_quiet_restore_exc with function sample(qexc_e mode);
    option.per_instance = 1;
    cp_mode : coverpoint mode;
  endgroup
  cg_quiet_restore_exc cov_qexc = new();

  task automatic axil_w(input logic [11:0] addr, input logic [31:0] val);
    @(negedge clk);
    s_awaddr = addr; s_awvalid = 1; s_wdata = val; s_wvalid = 1; s_wstrb = 4'hf;
    fork
      begin do @(posedge clk); while (!s_awready); @(negedge clk); s_awvalid = 0; end
      begin do @(posedge clk); while (!s_wready);  @(negedge clk); s_wvalid  = 0; end
    join
    s_bready = 1;
    do @(posedge clk); while (!s_bvalid);
    check(s_bresp === 2'b00, $sformatf("AXIL write addr=%h resp=%b", addr, s_bresp));
    @(negedge clk); s_bready = 0;
  endtask

  task automatic axil_r(input logic [11:0] addr, output logic [31:0] val);
    @(negedge clk);
    s_araddr = addr; s_arvalid = 1;
    do @(posedge clk); while (!s_arready);
    @(negedge clk); s_arvalid = 0; s_rready = 1;
    do @(posedge clk); while (!s_rvalid);
    check(s_rresp === 2'b00, $sformatf("AXIL read addr=%h resp=%b", addr, s_rresp));
    val = s_rdata;
    @(negedge clk); s_rready = 0;
  endtask

  string fixture;
  logic [31:0] wb0[512], wb1[512], wb2[512], wb3[512];
  logic [127:0] pb0[512], pb1[512], pb2[512], pb3[512];
  logic [15:0] pcm_samples[65536];
  logic [31:0] quiet_counts[8], quiet_windows[256];
  logic [7:0]  quiet_startup[256], quiet_logits[3072];

  task automatic load_vq04_model;
    logic [31:0] w, rd;
    logic [127:0] p;
    axil_w(12'h800, 1);
    axil_w(CSR_MODEL_CONTROL, CSR_MODEL_BEGIN);
    axil_w(12'h808, MODEL_ID);
    axil_w(12'h80c, NUMERIC_PROFILE_W8A8_SYM_RNE);
    axil_w(12'h810, MODEL_PARAMETER_RECORDS);
    axil_w(12'h814, MODEL_LUT_BYTES);
    axil_w(12'h828, 15);
    for (int row = 0; row < 512; row++) begin
      for (int bank = 0; bank < 4; bank++) begin
        case (bank)
          0: begin w = wb0[row]; p = pb0[row]; end
          1: begin w = wb1[row]; p = pb1[row]; end
          2: begin w = wb2[row]; p = pb2[row]; end
          3: begin w = wb3[row]; p = pb3[row]; end
        endcase
        axil_w(12'h820, row * 4 + bank);
        axil_w(12'h824, w);
        axil_w(12'h82c, 1);
        if (row * 4 + bank < MODEL_PARAMETER_RECORDS) begin
          axil_w(12'h830, row * 4 + bank);
          for (int j = 0; j < 4; j++) axil_w(12'h834 + j * 4, p[j*32+:32]);
          axil_w(12'h844, 1);
        end
      end
    end
    axil_w(12'h800, 2);
    for (int i = 0; i < 8; i++) axil_w(CSR_IMAGE_SHA_BASE + i * 4, MODEL_IMAGE_SHA256[i*32+:32]);
    axil_w(CSR_MODEL_CONTROL, CSR_MODEL_PUBLISH);
    axil_r(CSR_MODEL_STATUS, rd);
    check(rd[0] && rd[2] && cu_be_audio_ready && cu_model_gen == 32'd1, "VQ04 model published gen=1");
  endtask

  task automatic run_quiet_session(
    input logic [31:0] seq_v,
    input qexc_e mode,
    input logic [31:0] exp_err,
    input bit verify_golden
  );
    int total_samples = int'(quiet_counts[0]);
    int exp_recs      = int'(quiet_counts[3]);
    logic [31:0] cons_idx = 0;
    int unsigned peak_skips = 0, peak_restores = 0, max_restore_cyc = 0;
    logic [1023:0] d = '0;
    bit stop_feed = 0;

    d[DESC_W_MAGIC*32+:32]        = DESC_MAGIC;
    d[DESC_W_VERSION*32+:32]      = STR1_SESSION_ABI_VERSION;
    d[DESC_W_BYTES*32+:32]        = DESC_BYTES;
    d[DESC_W_MODEL*32+:32]        = MODEL_ID;
    d[DESC_W_PROGRAM*32+:32]      = PROGRAM_ID;
    d[DESC_W_GENERATION*32+:32]   = 32'd1;
    d[DESC_W_SAMPLE_RATE*32+:32]  = SAMPLE_RATE;
    d[DESC_W_RING_LO*32+:32]      = 32'h1c011000;
    d[DESC_W_RING_SLOTS*32+:32]   = 32'd32;
    d[DESC_W_CONTROL_LO*32+:32]   = 32'h1c010080;
    d[DESC_W_SAMPLE_LIMIT*32+:32] = (mode == QEXC_NONE_GOLDEN) ? quiet_counts[0] : 32'd0;
    for (int i = 0; i < 16; i++) mem[i] = d[i*64+:64];
    mem[16] = {seq_v, 32'd1};
    mem[17] = 64'd0;
    mem[18] = 64'd0;

    src_cnt = 0; src_done = 0; stop_feed = 0;
    @(negedge clk);
    cu_task_seq = seq_v; cu_task_id = seq_v + 50; cu_task_gen = 32'd1;
    cu_task_flags = TASK_FLAG_STREAM; cu_task_aud_vld = 1'b1;
    cu_task_desc_a = 64'h1c010000; cu_task_desc_b = DESC_BYTES;
    cu_task_rmask = I2S_RESOURCE_MASK;
    cu_task_vld = 1; cu_task_act = 1;
    do @(posedge clk); while (!cu_task_rdy);
    @(negedge clk); cu_task_vld = 0;

    fork
      begin
        wait(src_run);
        src_done = 0; src_cnt = 0;
        for (int n = 0; n < total_samples * 2; n++) begin
          if (src_stop || flush_i || stop_feed) break;
          @(negedge i2s_clk);
          i2s_seq = src_seq; i2s_chan = n[0];
          i2s_data = n[0] ? 32'hdeadbeef : {16'd0, pcm_samples[n >> 1]};
          i2s_vld = 1;
          do @(posedge i2s_clk); while (!i2s_rdy && !src_stop && !flush_i && !stop_feed);
          if (i2s_vld && i2s_rdy) src_cnt++;
          @(negedge i2s_clk); i2s_vld = 0;
        end
        repeat(4) @(negedge i2s_clk);
        src_done = 1;
      end
      begin
        // Live ring consumer + golden checker + peak restore monitor
        while (!cu_res_valid) begin
          @(posedge clk);
          if (u_dut.u_core.quiet_skipped_frames_o > peak_skips)
            peak_skips = u_dut.u_core.quiet_skipped_frames_o;
          if (u_dut.u_core.quiet_restores_o > peak_restores)
            peak_restores = u_dut.u_core.quiet_restores_o;
          if (u_dut.u_core.quiet_restore_max_cycles_o > max_restore_cyc)
            max_restore_cyc = u_dut.u_core.quiet_restore_max_cycles_o;
          while (cons_idx < mem[18][31:0]) begin
            automatic int r = int'(cons_idx);
            automatic int slot = r % 32;
            automatic logic [63:0] rw0 = mem[512 + 2 * slot];
            automatic logic [63:0] rw1 = mem[512 + 2 * slot + 1];
            if (verify_golden) begin
              check(rw1[63:32] === {quiet_startup[r][0], quiet_windows[r][30:0]},
                    $sformatf("VQ04 rec[%0d] window/startup mismatch", r));
              for (int b = 0; b < 12; b++) begin
                automatic logic [7:0] gb = (b < 8) ? rw0[b*8+:8] : rw1[(b-8)*8+:8];
                check(gb === quiet_logits[r * 12 + b],
                      $sformatf("VQ04 rec[%0d] logit[%0d] got=%02h exp=%02h", r, b, gb, quiet_logits[r*12+b]));
              end
              quiet_golden_recs++;
            end
            cons_idx = cons_idx + 1;
            mem[17][31:0] = cons_idx;
          end
        end
      end
      begin
        // Mid-flight 4,839-cycle restore exception injector!
        if (mode == QEXC_ABORT_IN_WRITE) begin
          // Trigger cu_abort_req_i right inside REST_WRITE around addr 600 of 2419!
          wait(u_dut.u_core.g_quiet.restore_state_q == 2'd1 && u_dut.u_core.g_quiet.restore_addr_q == 13'd600);
          @(negedge clk); cu_abort = 1; restore_exc_hits++;
          wait(cu_res_valid);
          @(negedge clk); cu_abort = 0;
        end else if (mode == QEXC_QUIESCE_RECLAIM_IN_ACK) begin
          // Trigger cu_quiesce + cu_reclaim right inside REST_ACK around addr 1200!
          wait(u_dut.u_core.g_quiet.restore_state_q == 2'd2 && u_dut.u_core.g_quiet.restore_addr_q == 13'd1200);
          @(negedge clk); cu_quiesce = 1; cu_reclaim = 1; restore_exc_hits++;
          wait(cu_res_valid);
          @(negedge clk); cu_quiesce = 0; cu_reclaim = 0;
        end else if (mode == QEXC_FLUSH_IN_WRITE) begin
          // Trigger cooperative flush_i mid-restore around addr 1800 -> model MUST survive!
          wait(u_dut.u_core.g_quiet.restore_state_q == 2'd1 && u_dut.u_core.g_quiet.restore_addr_q == 13'd1800);
          @(negedge clk); flush_i = 1; restore_exc_hits++;
          wait(cu_res_valid);
          @(negedge clk); flush_i = 0;
        end else if (mode == QEXC_I2S_FAULT_IN_WRITE) begin
          // Trigger i2s_fault_i mid-restore around addr 900!
          wait(u_dut.u_core.g_quiet.restore_state_q == 2'd1 && u_dut.u_core.g_quiet.restore_addr_q == 13'd900);
          @(negedge clk); i2s_flt = 1; restore_exc_hits++;
          repeat(4) @(posedge clk);
          @(negedge clk); i2s_flt = 0;
        end else if (mode == QEXC_ABORT_IN_GAP) begin
          // Trigger cu_abort_req_i on the exact atomic REST_GAP state!
          wait(u_dut.u_core.g_quiet.restore_state_q == 2'd3);
          @(negedge clk); cu_abort = 1; restore_exc_hits++;
          wait(cu_res_valid);
          @(negedge clk); cu_abort = 0;
        end else if (mode == QEXC_MACRO_ERR_POST_RESTORE) begin
          // Wait for restore to finish (quiet_restores_o >= 1) and inject macro_err on the first post-restore compute!
          wait(u_dut.u_core.quiet_restores_o >= 1 && macro_cim_en);
          @(negedge clk); inject_macro_err = 1; restore_exc_hits++;
          @(posedge clk);
          @(negedge clk); inject_macro_err = 0;
        end
      end
      begin
        wait(cu_res_valid);
        stop_feed = 1;
        @(negedge clk);
        check(cu_res_err == exp_err,
              $sformatf("quiet mode=%0d result err got=%h exp=%h", mode, cu_res_err, exp_err));
        check(cu_idle === 1'b1, "CU idle on result offer");
        cu_res_ready = 1; @(negedge clk); cu_res_ready = 0; cu_task_act = 0;
      end
    join

    // Drain any final records on clean golden run
    if (verify_golden) begin
      while (cons_idx < mem[18][31:0]) begin
        automatic int r = int'(cons_idx);
        automatic int slot = r % 32;
        automatic logic [63:0] rw0 = mem[512 + 2 * slot];
        automatic logic [63:0] rw1 = mem[512 + 2 * slot + 1];
        check(rw1[63:32] === {quiet_startup[r][0], quiet_windows[r][30:0]},
              $sformatf("VQ04 tail rec[%0d] window/startup", r));
        for (int b = 0; b < 12; b++) begin
          automatic logic [7:0] gb = (b < 8) ? rw0[b*8+:8] : rw1[(b-8)*8+:8];
          check(gb === quiet_logits[r * 12 + b], "VQ04 tail logit");
        end
        quiet_golden_recs++;
        cons_idx = cons_idx + 1;
        mem[17][31:0] = cons_idx;
      end
      check(int'(mem[18][31:0]) == exp_recs,
            $sformatf("VQ04 golden record count got=%0d exp=%0d", mem[18][31:0], exp_recs));
      check(peak_skips == quiet_counts[4] && peak_restores == quiet_counts[5],
            $sformatf("VQ04 skips=%0d/%0d restores=%0d/%0d", peak_skips, quiet_counts[4], peak_restores, quiet_counts[5]));
      check(max_restore_cyc == 4839, $sformatf("VQ04 restore cycles got=%0d exp=4839", max_restore_cyc));
    end

    // Verify zero residual lockup: restore FSM returned to REST_IDLE, I2S released, model still published!
    // Note: in QEXC_QUIESCE_RECLAIM_IN_ACK (mode=2), CPU reclaim intentionally takes ownership back
    // without waiting for NPU RELEASE write (step_q=25 skips RELEASE under reclaim_i=1), so the mock
    // RM responder clears mgr_grant on reclaim_i completion rather than expecting a 0x1a107084 write.
    check(u_dut.u_core.g_quiet.restore_state_q == 2'd0, "restore FSM returned to REST_IDLE");
    if (mode == QEXC_QUIESCE_RECLAIM_IN_ACK) begin
      check(!i2s_act, "I2S stopped cleanly under CPU reclaim");
      @(negedge clk); mgr_grant = 0; // CPU reclaim takes back resource ownership in real SoC RM
    end else begin
      check(mgr_grant == 0 && !i2s_act, "I2S cleanly released");
    end
    check(cu_be_audio_ready && cu_model_gen == 32'd1, "VQ04 published model & gen=1 intact without reload");
    cov_qexc.sample(mode);
    $display("QUIET_EXC_CASE_PASS mode=%0d seq=%0d err=%h skips=%0d restores=%0d restore_cyc=%0d",
             mode, seq_v, cu_res_err, peak_skips, peak_restores, max_restore_cyc);
  endtask

  initial begin
    string p;
    if (!$value$plusargs("FIXTURE=%s", fixture))
      fixture = "build/str_e24/fixture";
    if ($value$plusargs("SEED=%d", seed_val)) begin end
    if ($value$plusargs("MODE=%d", mode_sel)) begin end
    if ($value$plusargs("FOLLOWUP=%d", run_followup)) begin end

    p = $sformatf("%s/model/weight_bank0.mem", fixture); $readmemh(p, wb0);
    p = $sformatf("%s/model/weight_bank1.mem", fixture); $readmemh(p, wb1);
    p = $sformatf("%s/model/weight_bank2.mem", fixture); $readmemh(p, wb2);
    p = $sformatf("%s/model/weight_bank3.mem", fixture); $readmemh(p, wb3);
    p = $sformatf("%s/model/param_bank0.mem", fixture);  $readmemh(p, pb0);
    p = $sformatf("%s/model/param_bank1.mem", fixture);  $readmemh(p, pb1);
    p = $sformatf("%s/model/param_bank2.mem", fixture);  $readmemh(p, pb2);
    p = $sformatf("%s/model/param_bank3.mem", fixture);  $readmemh(p, pb3);
    p = $sformatf("%s/quiet_pcm_counts.mem", fixture);   $readmemh(p, quiet_counts);
    p = $sformatf("%s/quiet_pcm_samples.mem", fixture);  $readmemh(p, pcm_samples);
    p = $sformatf("%s/quiet_pcm_windows.mem", fixture);  $readmemh(p, quiet_windows);
    p = $sformatf("%s/quiet_pcm_startup.mem", fixture);  $readmemh(p, quiet_startup);
    p = $sformatf("%s/quiet_pcm_logits.mem", fixture);   $readmemh(p, quiet_logits);

    repeat(5) @(negedge clk);
    rst_ni = 1;
    load_vq04_model();

    if (mode_sel < 0) begin
      // Run all 6 mid-restore / post-restore exceptions + full clean VQ04 golden run sequentially
      run_quiet_session(32'd1, QEXC_ABORT_IN_WRITE,         ERR_ABORTED, 1'b0);
      run_quiet_session(32'd2, QEXC_QUIESCE_RECLAIM_IN_ACK, ERR_ABORTED, 1'b0);
      run_quiet_session(32'd3, QEXC_FLUSH_IN_WRITE,         ERR_ABORTED, 1'b0);
      run_quiet_session(32'd4, QEXC_I2S_FAULT_IN_WRITE,     ERR_PCM,     1'b0);
      run_quiet_session(32'd5, QEXC_ABORT_IN_GAP,           ERR_ABORTED, 1'b0);
      run_quiet_session(32'd6, QEXC_MACRO_ERR_POST_RESTORE, ERR_CORE,    1'b0);
      run_quiet_session(32'd7, QEXC_NONE_GOLDEN,            ERR_NONE,    1'b1);
      check(restore_exc_hits == 6, "all 6 mid-restore/post-restore exceptions injected");
      check(cov_qexc.get_inst_coverage() == 100.0, "quiet restore exception coverage 100%");
    end else begin
      case (mode_sel)
        0: run_quiet_session(32'd1, QEXC_NONE_GOLDEN,            ERR_NONE,    1'b1);
        1: run_quiet_session(32'd1, QEXC_ABORT_IN_WRITE,         ERR_ABORTED, 1'b0);
        2: run_quiet_session(32'd1, QEXC_QUIESCE_RECLAIM_IN_ACK, ERR_ABORTED, 1'b0);
        3: run_quiet_session(32'd1, QEXC_FLUSH_IN_WRITE,         ERR_ABORTED, 1'b0);
        4: run_quiet_session(32'd1, QEXC_I2S_FAULT_IN_WRITE,     ERR_PCM,     1'b0);
        5: run_quiet_session(32'd1, QEXC_ABORT_IN_GAP,           ERR_ABORTED, 1'b0);
        6: run_quiet_session(32'd1, QEXC_MACRO_ERR_POST_RESTORE, ERR_CORE,    1'b0);
        default: $fatal(1, "Invalid MODE=%0d", mode_sel);
      endcase
      if (mode_sel != 0) check(restore_exc_hits == 1, "selected mid-restore exception injected");
      if (run_followup != 0) begin
        // Immediately follow exception with a full clean VQ04 golden run WITHOUT reloading model!
        run_quiet_session(32'd2, QEXC_NONE_GOLDEN, ERR_NONE, 1'b1);
      end
    end

    $display("KWS_QUIET_RESTORE_EXC_PASS mode=%0d followup=%0d checks=%0d exc_hits=%0d golden_recs=%0d cov=%0.2f%%",
             mode_sel, run_followup, checks, restore_exc_hits, quiet_golden_recs, cov_qexc.get_inst_coverage());
    $finish;
  end
endmodule
