`timescale 1ns/1ps
// Diagnostic-only bind: observes settled address-generator metadata, never drives it.
module udma_addrgen_probe #(parameter TRANS_SIZE=20) (
  input wire clk_i, rst_ni, granted, active,
  input wire [1:0] size, current_bytes,
  input wire [TRANS_SIZE-1:0] count,
  input wire compare_last
);
  always @(negedge clk_i) begin
    if(rst_ni && granted)
      $display("UDMA_ADDRGEN_PROBE %m size=%0d count=%0d compare=%b bytes=%0d active=%b",
        size,count,compare_last,current_bytes,active);
  end
endmodule
bind udma_ch_addrgen udma_addrgen_probe #(.TRANS_SIZE(TRANS_SIZE)) rx_probe (
  .clk_i(clk_i),.rst_ni(rstn_i),.granted(int_ch_grant_i),.active(r_en),
  .size(int_datasize_i),.current_bytes(int_ch_curr_bytes_o),
  .count(r_counters),.compare_last(s_compare)
);
