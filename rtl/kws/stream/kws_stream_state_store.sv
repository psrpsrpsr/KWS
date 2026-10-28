`timescale 1ns/1ps
// Four channel lanes, one synchronous access per bank per cycle. Data RAM is
// deliberately unreset; session validity belongs to the stream controller.
module kws_stream_state_store #(parameter integer ENTRIES=8192)(
  input logic clk_i,rst_ni,flush_i,
  input logic rd_valid_i, output logic rd_ready_o,
  input logic [3:0] rd_lanes_i, input logic [3:0][12:0] rd_addr_i,
  output logic rd_valid_o, input logic rd_ready_i,
  output logic [3:0] rd_lanes_o, output logic [3:0][7:0] rd_data_o,
  output logic rd_error_o,
  input logic wr_valid_i, output logic wr_ready_o,
  input logic [3:0] wr_lanes_i, input logic [3:0][12:0] wr_addr_i,
  input logic [3:0][7:0] wr_data_i,
  output logic wr_commit_o,wr_error_o
);
  logic rd_bad,wr_bad,read_fire,write_fire;
  logic [7:0] read_data [0:3];
  always_comb begin
    rd_bad=0;wr_bad=0;
    for(integer b=0;b<4;b=b+1) begin
      if(rd_lanes_i[b] && int'(rd_addr_i[b])>=ENTRIES) rd_bad=1;
      if(wr_lanes_i[b] && int'(wr_addr_i[b])>=ENTRIES) wr_bad=1;
      rd_data_o[b]=read_data[b];
    end
  end
  assign wr_ready_o=rst_ni&&!flush_i;
  assign rd_ready_o=rst_ni&&!flush_i&&!rd_valid_o&&!wr_valid_i;
  assign read_fire=rd_valid_i&&rd_ready_o;
  assign write_fire=wr_valid_i&&wr_ready_o;
  for(genvar b=0;b<4;b=b+1) begin: g_bank
    logic [7:0] mem [0:ENTRIES-1];
    always_ff @(posedge clk_i) begin
      if(write_fire&&!wr_bad&&wr_lanes_i[b]) mem[wr_addr_i[b]]<=wr_data_i[b];
      if(read_fire) begin
        if(!rd_bad&&rd_lanes_i[b]) read_data[b]<=mem[rd_addr_i[b]];
        else read_data[b]<=0;
      end
    end
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin rd_valid_o<=0;rd_lanes_o<=0;rd_error_o<=0;wr_commit_o<=0;wr_error_o<=0;end
    else if(flush_i) begin rd_valid_o<=0;wr_commit_o<=0;wr_error_o<=0;end
    else begin
      wr_commit_o<=write_fire&&!wr_bad;
      wr_error_o<=write_fire&&wr_bad;
      if(rd_valid_o&&rd_ready_i) rd_valid_o<=0;
      if(read_fire) begin rd_valid_o<=1;rd_lanes_o<=rd_lanes_i;rd_error_o<=rd_bad;end
    end
  end
endmodule
