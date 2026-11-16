`timescale 1ns/1ps
// Observe the clocks from the actual production uDMA subsystem. This fixture
// does not reproduce its SYS/PER selection, CG state or ACK synchronizers.
// Its own unused serial instance is idle; the serial source below uses the
// selected production I2S leaf clock and an independent microphone scoreboard.
module i2s_core_clock_fixture #(parameter bit USE_SOC=1)(
  input logic sys_clk_i,per_clk_i,rst_ni,
  input logic [1:0] gate_i,
  output wire [1:0] clk_o,ack_o,value_o
);
  wire [31:0] value,ack;
  wire [31:0] selected = (gate_i[0] ? 32'h8 : 0) | (gate_i[1] ? 32'h1 : 0);
  udma_subsystem #(.APB_ADDR_WIDTH(32),.NPU_I2S_STREAM_ENABLE(1'b0),
    .I2S_USE_SOC_CLK(USE_SOC)) u_dut (
    .sys_clk_i(sys_clk_i),.periph_clk_i(per_clk_i),.sys_resetn_i(rst_ni),
    .udma_apb_paddr(32'b0),.udma_apb_pwdata(32'b0),.udma_apb_pwrite(1'b0),
    .udma_apb_psel(1'b0),.udma_apb_penable(1'b0),
    .resource_managed_i(16'b0),.resource_stop_req_i(16'b0),
    .cg_set_valid_i(1'b1),.cg_set_mask_i(selected),
    .cg_clr_valid_i(1'b1),.cg_clr_mask_i(~selected),
    .udma_global_lock_i(1'b0),.udma_cg_value_o(value),.udma_cg_ack_o(ack),
    .i2s_stream_available_i(1'b0),.i2s_stream_ready_i(1'b0),
    .event_valid_i(1'b0),.event_data_i(8'b0),
    .L2_ro_gnt_i(1'b0),.L2_ro_rvalid_i(1'b0),.L2_ro_rdata_i(32'b0),
    .L2_wo_gnt_i(1'b0),.L2_wo_rvalid_i(1'b0),.L2_wo_error_i(1'b0),.L2_wo_rdata_i(32'b0),
    .dft_test_mode_i(1'b0),.dft_cg_enable_i(1'b0),
    .pad_to_uart('1),.pad_to_i2c('1),.pad_to_i2s('0),.pad_to_qspi('0)
  );
  assign clk_o = {u_dut.s_clk_periphs_per[0],u_dut.s_clk_periphs_per[3]};
  assign value_o = {value[0],value[3]};
  assign ack_o = {ack[0],ack[3]};
endmodule
