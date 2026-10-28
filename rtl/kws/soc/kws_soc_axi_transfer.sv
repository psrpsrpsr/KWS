`timescale 1ns/1ps
// Finite, 1..16 beat AXI transfer used by STR1 descriptor/control/ring operations.
// Complete payload is snapshotted at request handshake, independent of requester
// cancellation. Ordinary tensor DMA remains a separate transaction owner.
module kws_soc_axi_transfer (
  input logic clk_i,rst_ni,
  input logic req_valid_i,output logic req_ready_o,input logic req_write_i,
  input logic [63:0] req_addr_i,input logic [4:0] req_beats_i,
  input logic [1023:0] req_data_i,input logic [127:0] req_strb_i,
  output logic rsp_valid_o,input logic rsp_ready_i,
  output logic [1023:0] rsp_data_o,output logic [1:0] rsp_resp_o,output logic idle_o,
  output logic [63:0] awaddr_o,araddr_o,wdata_o,
  output logic [7:0] awlen_o,arlen_o,wstrb_o,
  output logic awvalid_o,arvalid_o,wvalid_o,wlast_o,bready_o,rready_o,
  input logic awready_i,arready_i,wready_i,bvalid_i,rvalid_i,rlast_i,bid_i,rid_i,
  input logic [1:0] bresp_i,rresp_i,input logic [63:0] rdata_i
);
  typedef enum logic [2:0] {IDLE,WRITE,WRITE_RESP,READ,READ_RESP,READ_DRAIN,DONE} state_t;
  state_t state_q;
  logic [63:0] addr_q;
  logic [1023:0] data_q;
  logic [127:0] strb_q;
  logic [4:0] beats_q,index_q;
  logic aw_done_q,w_done_q;
  logic [64:0] req_end;
  assign req_end={1'b0,req_addr_i}+({60'b0,req_beats_i}<<3);
  assign idle_o=state_q==IDLE;
  assign req_ready_o=rst_ni&&idle_o;
  assign rsp_valid_o=rst_ni&&state_q==DONE;
  assign awaddr_o=addr_q;assign araddr_o=addr_q;
  assign awlen_o={3'b0,beats_q}-8'd1;assign arlen_o=awlen_o;
  assign wdata_o=data_q[index_q[3:0]*64+:64];
  assign wstrb_o=strb_q[index_q[3:0]*8+:8];
  assign wlast_o=index_q==beats_q-5'd1;
  assign awvalid_o=rst_ni&&state_q==WRITE&&!aw_done_q;
  assign wvalid_o=rst_ni&&state_q==WRITE&&!w_done_q;
  assign arvalid_o=rst_ni&&state_q==READ;
  assign bready_o=rst_ni&&state_q==WRITE_RESP;
  assign rready_o=rst_ni&&(state_q==READ_RESP||state_q==READ_DRAIN);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      state_q<=IDLE;addr_q<=0;data_q<=0;strb_q<=0;beats_q<=0;index_q<=0;
      aw_done_q<=0;w_done_q<=0;rsp_data_o<=0;rsp_resp_o<=0;
    end else case(state_q)
      IDLE: if(req_valid_i) begin
        addr_q<=req_addr_i;data_q<=req_data_i;strb_q<=req_strb_i;beats_q<=req_beats_i;
        index_q<=0;aw_done_q<=0;w_done_q<=0;rsp_data_o<=0;rsp_resp_o<=0;
        if(req_beats_i==0||req_beats_i>16||req_addr_i[2:0]!=0||req_end[64]||
           req_end>({1'b0,req_addr_i[63:12],12'b0}+65'd4096)) begin
          rsp_resp_o<=2'b10;state_q<=DONE;
        end else state_q<=req_write_i?WRITE:READ;
      end
      WRITE: begin
        if(awvalid_o&&awready_i) aw_done_q<=1;
        if(wvalid_o&&wready_i) begin
          if(wlast_o) w_done_q<=1; else index_q<=index_q+5'd1;
        end
        if((aw_done_q||awready_i)&&(w_done_q||(wvalid_o&&wready_i&&wlast_o))) state_q<=WRITE_RESP;
      end
      WRITE_RESP: if(bvalid_i) begin rsp_resp_o<=bid_i?2'b10:bresp_i;state_q<=DONE;end
      READ: if(arready_i) state_q<=READ_RESP;
      READ_RESP: if(rvalid_i) begin
        rsp_data_o[index_q[3:0]*64+:64]<=rdata_i;
        if(rresp_i!=0||rid_i) rsp_resp_o<=2'b10;
        if(rlast_i) begin
          if(index_q!=beats_q-5'd1) rsp_resp_o<=2'b10;
          state_q<=DONE;
        end else if(index_q==beats_q-5'd1) begin rsp_resp_o<=2'b10;state_q<=READ_DRAIN;end
        else index_q<=index_q+5'd1;
      end
      READ_DRAIN: if(rvalid_i&&rlast_i) state_q<=DONE;
      DONE: if(rsp_ready_i) state_q<=IDLE;
      default: state_q<=IDLE;
    endcase
  end
endmodule
