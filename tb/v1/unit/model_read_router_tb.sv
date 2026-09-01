`timescale 1ns/1ps
module model_read_router_tb;
  import kws_npu_pkg::*;
  logic clk,rst_n,flush,sel;
  logic c0v,c0r,c0rv,c0rr,c1v,c1r,c1rv,c1rr;
  logic [6:0] c0a,c1a,ma;
  logic [511:0] c0d,c1d,md;
  logic mrv,mrr,mrspv,mrspr;
  logic ev,er,busy; npu_error_event_t ee;
  model_read_router #(.ADDR_W(7),.DATA_W(512)) dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.selected_client_i(sel),
    .active_desc_index_i(7'd3),.controller_state_i(CTRL_RUN),
    .client0_req_valid_i(c0v),.client0_req_ready_o(c0r),.client0_req_addr_i(c0a),
    .client0_rsp_valid_o(c0rv),.client0_rsp_ready_i(c0rr),.client0_rsp_data_o(c0d),
    .client1_req_valid_i(c1v),.client1_req_ready_o(c1r),.client1_req_addr_i(c1a),
    .client1_rsp_valid_o(c1rv),.client1_rsp_ready_i(c1rr),.client1_rsp_data_o(c1d),
    .mem_req_valid_o(mrv),.mem_req_ready_i(mrr),.mem_req_addr_o(ma),
    .mem_rsp_valid_i(mrspv),.mem_rsp_ready_o(mrspr),.mem_rsp_data_i(md),
    .error_valid_o(ev),.error_ready_i(er),.error_o(ee),.busy_o(busy));
  always #5 clk=~clk;
  initial begin
    clk=0;rst_n=0;flush=0;sel=0;c0v=0;c1v=0;c0a=7'd5;c1a=7'd9;
    c0rr=0;c1rr=0;mrr=0;mrspv=0;md=512'h1234;er=0;
    repeat(4)@(posedge clk);rst_n=1;
    c0v=1;mrr=1;@(posedge clk);#1;c0v=0;mrr=0;
    sel=1; // live owner change must not redirect the response.
    mrspv=1;#1;if(!c0rv||c1rv||mrspr)$fatal(1,"response owner not locked");
    c0rr=1;@(posedge clk);#1;mrspv=0;c0rr=0;
    c0v=1;c1v=1;@(posedge clk);#1;
    if(!ev||c0r||c1r||ee.detail[0]!=1)$fatal(1,"conflict not reported");
    c0v=0;c1v=0;er=1;@(posedge clk);#1;er=0;
    if(ev)$fatal(1,"error did not retire");
    $display("model_read_router_tb PASS");$finish;
  end
endmodule
