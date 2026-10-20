`timescale 1ns/1ps

// Actual production AXI top and unchanged pin-level Macro model.
module abi2_uvm_w3_top;
  import uvm_pkg::*;
  import abi2_uvm_axil_pkg::*;
  import abi2_uvm_w3_pkg::*;
  logic clk_i = 1'b0;
  always #5 clk_i = ~clk_i;
  abi2_uvm_axil_if axil(clk_i);
  abi2_uvm_w3_status_if status_vif(clk_i);
  abi2_uvm_axi_if axi(clk_i);
  assign axi.rst_n=axil.rst_ni && !axil.flush_i;
  assign status_vif.rst_n=axi.rst_n;
  // Read-only join-order witness; never drives DUT or supplies numerical reference.
  assign status_vif.core_done=dut.core_completion_valid;
  assign status_vif.abort_pulse=dut.csr_soft_abort;
  assign status_vif.descriptor_pending=dut.u_core.preflight_desc_rsp_valid && dut.u_core.preflight_desc_rsp_ready;
  assign status_vif.parameter_pending=dut.u_core.preflight_param_rsp_valid && dut.u_core.preflight_param_rsp_ready;
  logic  macro_cim_en;
  logic [4:0] macro_cim_row_addr;
  logic [511:0] macro_xin;
  logic  macro_wsignd_cfg;
  logic [7:0] macro_reuse_count_cfg;
  logic  macro_compute_ready;
  logic [191:0] macro_acc_out;
  logic  macro_acc_valid;
  logic  macro_global_rw_en;
  logic  macro_global_rw_mode;
  logic [9:0] macro_global_row_addr;
  logic [127:0] macro_global_wdata;
  logic [15:0] macro_global_bwen;
  logic  macro_global_ready;
  logic  macro_global_done;
  logic  macro_err_valid;
  logic [3:0] macro_err_code;

  abi2_kws_axi_top dut (
    .clk_i(clk_i),
    .rst_ni(axil.rst_ni),
    .flush_i(axil.flush_i),
    .s_axil_awaddr(axil.awaddr),
    .s_axil_awprot(axil.awprot),
    .s_axil_awvalid(axil.awvalid),
    .s_axil_awready(axil.awready),
    .s_axil_wdata(axil.wdata),
    .s_axil_wstrb(axil.wstrb),
    .s_axil_wvalid(axil.wvalid),
    .s_axil_wready(axil.wready),
    .s_axil_bresp(axil.bresp),
    .s_axil_bvalid(axil.bvalid),
    .s_axil_bready(axil.bready),
    .s_axil_araddr(axil.araddr),
    .s_axil_arprot(axil.arprot),
    .s_axil_arvalid(axil.arvalid),
    .s_axil_arready(axil.arready),
    .s_axil_rdata(axil.rdata),
    .s_axil_rresp(axil.rresp),
    .s_axil_rvalid(axil.rvalid),
    .s_axil_rready(axil.rready),
    .busy_o(status_vif.busy),
    .irq_o(status_vif.irq),
    .phase_o(status_vif.phase),
    .m_axi_arid(axi.arid),
    .m_axi_araddr(axi.araddr),
    .m_axi_arlen(axi.arlen),
    .m_axi_arsize(axi.arsize),
    .m_axi_arburst(axi.arburst),
    .m_axi_arlock(axi.arlock),
    .m_axi_arcache(axi.arcache),
    .m_axi_arprot(axi.arprot),
    .m_axi_arqos(axi.arqos),
    .m_axi_arvalid(axi.arvalid),
    .m_axi_arready(axi.arready),
    .m_axi_rid(axi.rid),
    .m_axi_rdata(axi.rdata),
    .m_axi_rresp(axi.rresp),
    .m_axi_rlast(axi.rlast),
    .m_axi_rvalid(axi.rvalid),
    .m_axi_rready(axi.rready),
    .m_axi_awid(axi.awid),
    .m_axi_awaddr(axi.awaddr),
    .m_axi_awlen(axi.awlen),
    .m_axi_awsize(axi.awsize),
    .m_axi_awburst(axi.awburst),
    .m_axi_awlock(axi.awlock),
    .m_axi_awcache(axi.awcache),
    .m_axi_awprot(axi.awprot),
    .m_axi_awqos(axi.awqos),
    .m_axi_awvalid(axi.awvalid),
    .m_axi_awready(axi.awready),
    .m_axi_wdata(axi.wdata),
    .m_axi_wstrb(axi.wstrb),
    .m_axi_wlast(axi.wlast),
    .m_axi_wvalid(axi.wvalid),
    .m_axi_wready(axi.wready),
    .m_axi_bid(axi.bid),
    .m_axi_bresp(axi.bresp),
    .m_axi_bvalid(axi.bvalid),
    .m_axi_bready(axi.bready),
    .trace_exec_write_valid_o(),
    .trace_descriptor_index_o(),
    .trace_buffer_o(),
    .trace_lane_valid_o(),
    .trace_addr_o(),
    .trace_data_o(),
    .macro_cim_en_o(macro_cim_en),
    .macro_cim_row_addr_o(macro_cim_row_addr),
    .macro_xin_o(macro_xin),
    .macro_wsignd_cfg_o(macro_wsignd_cfg),
    .macro_reuse_count_cfg_o(macro_reuse_count_cfg),
    .macro_compute_ready_i(macro_compute_ready),
    .macro_acc_out_i(macro_acc_out),
    .macro_acc_valid_i(macro_acc_valid),
    .macro_global_rw_en_o(macro_global_rw_en),
    .macro_global_rw_mode_o(macro_global_rw_mode),
    .macro_global_row_addr_o(macro_global_row_addr),
    .macro_global_wdata_o(macro_global_wdata),
    .macro_global_bwen_o(macro_global_bwen),
    .macro_global_ready_i(macro_global_ready),
    .macro_global_done_i(macro_global_done),
    .macro_err_valid_i(macro_err_valid),
    .macro_err_code_i(macro_err_code)
  );

  abi2_cim_macro_model macro_model (
    .clk_i(clk_i),
    .rst_ni(axil.rst_ni && !axil.flush_i),
    .cim_en_i(macro_cim_en),
    .cim_row_addr_i(macro_cim_row_addr),
    .xin_i(macro_xin),
    .wsignd_cfg_i(macro_wsignd_cfg),
    .reuse_count_cfg_i(macro_reuse_count_cfg),
    .compute_ready_o(macro_compute_ready),
    .acc_out_o(macro_acc_out),
    .acc_valid_o(macro_acc_valid),
    .global_rw_en_i(macro_global_rw_en),
    .global_rw_mode_i(macro_global_rw_mode),
    .global_row_addr_i(macro_global_row_addr),
    .global_wdata_i(macro_global_wdata),
    .global_bwen_i(macro_global_bwen),
    .global_ready_o(macro_global_ready),
    .global_done_o(macro_global_done),
    .err_valid_o(macro_err_valid),
    .err_code_o(macro_err_code)
  );

  initial begin
    axil.rst_ni = 1'b0;
    axil.flush_i = 1'b0;
    repeat (8) @(negedge clk_i);
    axil.rst_ni = 1'b1;
  end

  always @(posedge clk_i) begin
    if (axil.rst_ni && !axil.flush_i) begin
      status_vif.active_cycles++;
      if (macro_cim_en !== 1'b0)
        status_vif.compute_valid_cycles++;
    end
  end

  initial begin
    uvm_config_db#(virtual abi2_uvm_axil_if)::set(null, "uvm_test_top", "axil_vif", axil);
    uvm_config_db#(virtual abi2_uvm_w3_status_if)::set(null, "uvm_test_top", "status_vif", status_vif);
    uvm_config_db#(virtual abi2_uvm_axi_if)::set(null, "uvm_test_top", "axi_vif", axi);
    run_test("abi2_uvm_w3_test");
  end

  // TB watchdog only; never changes the hardware recovery policy.
  initial begin
    #150000000;
    $fatal(1, "ABI2_UVM_W3_TIMEOUT: real job test did not complete");
  end
endmodule
