`timescale 1ns/1ps
// Independent source clock may stop. Reset both domains only on system reset;
// sessions retire through the FIFO and never reset pointers at STOP/ABORT.
module kws_i2s_async_fifo #(parameter integer ADDR_BITS=9) (
  input logic rst_ni, src_clk_i, dst_clk_i,
  input logic [48:0] src_data_i,
  input logic src_valid_i,
  output logic src_ready_o,
  output logic [48:0] dst_data_o,
  output logic dst_valid_o,
  input logic dst_ready_i,
  output logic dst_empty_o, attached_o
);
  localparam integer P=ADDR_BITS+1;
  logic [48:0] mem [0:(1<<ADDR_BITS)-1];
  logic [P-1:0] wbin,rbin,wgray,rgray,wnext,rnext,wgnext,rgnext;
  (* ASYNC_REG="TRUE" *) logic [P-1:0] rgray_s1,rgray_s2,wgray_d1,wgray_d2;
  (* ASYNC_REG="TRUE" *) logic [1:0] src_reset_q,dst_reset_q;
  logic full_q,empty_q;
  initial begin
    if(ADDR_BITS<2) $error("kws_i2s_async_fifo requires ADDR_BITS >= 2");
  end
  always_ff @(posedge src_clk_i or negedge rst_ni)
    if(!rst_ni) src_reset_q<=0; else src_reset_q<={src_reset_q[0],1'b1};
  always_ff @(posedge dst_clk_i or negedge rst_ni)
    if(!rst_ni) dst_reset_q<=0; else dst_reset_q<={dst_reset_q[0],1'b1};
  assign attached_o=dst_reset_q[1];
  assign src_ready_o=src_reset_q[1]&&!full_q;
  assign dst_valid_o=dst_reset_q[1]&&!empty_q;
  assign dst_empty_o=empty_q;
  // Read address is stable while stalled; an occupied location cannot be rewritten.
  assign dst_data_o=mem[rbin[ADDR_BITS-1:0]];
  assign wnext=wbin+{{(P-1){1'b0}},(src_valid_i&&src_ready_o)};
  assign rnext=rbin+{{(P-1){1'b0}},(dst_valid_o&&dst_ready_i)};
  assign wgnext=(wnext>>1)^wnext;
  assign rgnext=(rnext>>1)^rnext;
  always_ff @(posedge src_clk_i or negedge rst_ni) begin
    if(!rst_ni) begin wbin<=0;wgray<=0;rgray_s1<=0;rgray_s2<=0;full_q<=0;end
    else if(!src_reset_q[1]) begin wbin<=0;wgray<=0;rgray_s1<=0;rgray_s2<=0;full_q<=0;end
    else begin
      rgray_s1<=rgray;rgray_s2<=rgray_s1;
      wbin<=wnext;wgray<=wgnext;
      full_q<=wgnext=={~rgray_s2[P-1:P-2],rgray_s2[P-3:0]};
      if(src_valid_i&&src_ready_o) mem[wbin[ADDR_BITS-1:0]]<=src_data_i;
    end
  end
  always_ff @(posedge dst_clk_i or negedge rst_ni) begin
    if(!rst_ni) begin rbin<=0;rgray<=0;wgray_d1<=0;wgray_d2<=0;empty_q<=1;end
    else if(!dst_reset_q[1]) begin rbin<=0;rgray<=0;wgray_d1<=0;wgray_d2<=0;empty_q<=1;end
    else begin
      wgray_d1<=wgray;wgray_d2<=wgray_d1;
      rbin<=rnext;rgray<=rgnext;empty_q<=rgnext==wgray_d2;
    end
  end
endmodule
