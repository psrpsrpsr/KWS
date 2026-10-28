`timescale 1ns/1ps
// Local operator op=0 POWER257, op=1 sparse MEL493 -> 40 bands.
// Memory spaces: 0 FFT complex, 1 power INT64, 2 Mel INT64. One outstanding.
module kws_fe_power_mel #(parameter bit EXTERNAL_MUL=0) (
  input logic clk_i,rst_ni,flush_i,abort_i,
  input logic cmd_valid_i,output logic cmd_ready_o,input logic op_i,
  input logic [15:0] epoch_i,input logic [6:0] frame_i,
  output logic busy_o,done_valid_o,input logic done_ready_i,
  output logic [1:0] status_o,output logic [15:0] epoch_o,output logic [6:0] frame_o,output logic op_o,
  output logic mem_req_valid_o,input logic mem_req_ready_i,
  output logic mem_write_o,output logic [1:0] mem_space_o,output logic [8:0] mem_addr_o,
  output logic [63:0] mem_wdata_o,output logic [39:0] mem_tag_o,
  input logic mem_rsp_valid_i,output logic mem_rsp_ready_o,input logic [63:0] mem_rdata_i,
  input logic [39:0] mem_tag_i,input logic mem_error_i,
  output logic mul_req_valid_o, input logic mul_req_ready_i=1'b0,
  output logic [31:0] mul_a_o,mul_b_o, output logic mul_signed_o,mul_tag_o,
  input logic mul_rsp_valid_i=1'b0, output logic mul_rsp_ready_o,
  input logic [63:0] mul_product_i=64'd0, input logic mul_tag_i=1'b0
);
  `include "rtl/kws/frontend/kws_fe_mel_table.svh"
  typedef enum logic [3:0] {IDLE,CLEAR,LOOKUP,ACC_READ,READ,WAIT_READ,ISSUE_MAC,WAIT_MAC,
    COMMIT,WRITE,WAIT_WRITE,NEXT,RESULT} state_t;
  state_t state_q;
  logic active,cancel_q;
  logic [8:0] index_q,bin_q;logic [5:0] band_q,clear_q,out_q;
  logic [14:0] coeff_q;logic [63:0] accum[0:39],accum_read_q,data_q,result_q;
  logic accum_en,accum_write,accum_en_c,accum_write_c;
  logic [5:0] accum_addr;
  logic [63:0] accum_wdata;
  logic mv,mr,rv,re;logic [63:0] value;logic [39:0] tag,rt;
  assign active=rst_ni&&!flush_i;
  assign cmd_ready_o=active&&state_q==IDLE;assign busy_o=state_q!=IDLE;
  assign done_valid_o=active&&state_q==RESULT;
  assign mem_req_valid_o=active&&(state_q==READ||state_q==WRITE);
  assign mem_rsp_ready_o=active&&(state_q==WAIT_READ||state_q==WAIT_WRITE);
  assign mem_write_o=state_q==WRITE||state_q==WAIT_WRITE;
  assign mem_space_o=mem_write_o ? (op_o ? 2'd2 : 2'd1) : (op_o ? 2'd1 : 2'd0);
  assign mem_addr_o=mem_write_o ? (op_o ? {3'b0,out_q} : index_q) : (op_o ? bin_q : index_q);
  assign mem_wdata_o=op_o ? accum_read_q : result_q;
  assign tag={epoch_o,frame_o,op_o,index_q,7'b0};
  assign mem_tag_o=tag | {33'b0,mem_write_o,6'b0};
  assign mv=active&&state_q==ISSUE_MAC;
  kws_fe_energy_mac #(.EXTERNAL_MUL(EXTERNAL_MUL)) mac(.clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(mv),.req_ready_o(mr),.op_i(op_o),.data_i(data_q),.acc_i(op_o ? accum_read_q : 64'd0),.coeff_i(coeff_q),.tag_i(tag),
    .rsp_valid_o(rv),.rsp_ready_i(active&&state_q==WAIT_MAC),.value_o(value),.error_o(re),.tag_o(rt),
    .mul_req_valid_o(mul_req_valid_o),.mul_req_ready_i(mul_req_ready_i),
    .mul_a_o(mul_a_o),.mul_b_o(mul_b_o),.mul_signed_o(mul_signed_o),.mul_tag_o(mul_tag_o),
    .mul_rsp_valid_i(mul_rsp_valid_i),.mul_rsp_ready_o(mul_rsp_ready_o),
    .mul_product_i(mul_product_i),.mul_tag_i(mul_tag_i));
  // One synchronous RAM port and one unreset read register. The existing
  // ACC_READ edge supplies the subsequent MAC input. Once all terms commit,
  // NEXT prefetches band 0; each successful write response prefetches the next
  // band. No request/order/tag/latency changes, and no read-during-write case.
  always_comb begin
    // Address/data are don't-care when enable is low. Decode them from local
    // state only: gating 64 data bits and address bits with the combinational
    // AXI-Lite ABORT/error path adds fanout without changing a RAM operation.
    // Cancellation/error still gate acceptance on the very same edge.
    accum_en_c=0;accum_write_c=0;accum_addr=band_q;accum_wdata=result_q;
    case(state_q)
      CLEAR: begin accum_en_c=1;accum_write_c=1;accum_addr=clear_q;accum_wdata=0;end
      ACC_READ: accum_en_c=1;
      COMMIT: begin accum_en_c=1;accum_write_c=1;end
      NEXT: begin accum_addr=0;accum_en_c=op_o&&index_q==492;end
      WAIT_WRITE: begin
        accum_addr=out_q+6'd1;
        accum_en_c=op_o&&mem_rsp_valid_i&&!mem_error_i&&mem_tag_i==mem_tag_o&&out_q!=39;
      end
      default: begin end
    endcase
    // Keep the original positive qualification, including no RAM access for
    // unknown cancellation controls in four-state simulation.
    accum_en=0;accum_write=0;
    if(active&&!cancel_q&&!abort_i) begin accum_en=accum_en_c;accum_write=accum_write_c;end
  end
  always_ff @(posedge clk_i) begin
    if(accum_en) begin
      if(accum_write) accum[accum_addr]<=accum_wdata;
      else accum_read_q<=accum[accum_addr];
    end
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin state_q<=IDLE;cancel_q<=0;status_o<=0;epoch_o<=0;frame_o<=0;op_o<=0;end
    else if(flush_i) begin state_q<=IDLE;cancel_q<=0;status_o<=0;end
    else begin
      if(abort_i&&state_q!=IDLE&&state_q!=RESULT) cancel_q<=1;
      case(state_q)
        IDLE: if(cmd_valid_i) begin
          epoch_o<=epoch_i;frame_o<=frame_i;op_o<=op_i;index_q<=0;clear_q<=0;out_q<=0;cancel_q<=0;
          coeff_q<=0;status_o<=frame_i>100 ? 2'd3 : 2'd0;
          state_q<=frame_i>100 ? RESULT : (op_i ? CLEAR : READ);
        end
        CLEAR: begin
          if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin if(clear_q==39) state_q<=LOOKUP;else clear_q<=clear_q+6'd1;end
        end
        LOOKUP: begin
          if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin {bin_q,band_q,coeff_q}<=MEL_TERMS[index_q];state_q<=ACC_READ;end
        end
        ACC_READ: begin
          if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else state_q<=READ;
        end
        READ: if(mem_req_ready_i) state_q<=WAIT_READ;
        WAIT_READ: if(mem_rsp_valid_i) begin
          // Only a validated response advances to ISSUE_MAC. Captured data on
          // error/cancel is never consumed and the next read replaces it.
          data_q<=mem_rdata_i;
          if(mem_error_i||mem_tag_i!=mem_tag_o) begin status_o<=2;state_q<=RESULT;end
          else if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else state_q<=ISSUE_MAC;
        end
        ISSUE_MAC: if(mr) state_q<=WAIT_MAC;
        WAIT_MAC: if(rv) begin
          if(re||rt!=tag) begin status_o<=2;state_q<=RESULT;end
          else if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin result_q<=value;state_q<=op_o ? COMMIT : WRITE;end
        end
        COMMIT: begin
          if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else state_q<=NEXT;
        end
        WRITE: if(mem_req_ready_i) state_q<=WAIT_WRITE;
        WAIT_WRITE: if(mem_rsp_valid_i) begin
          // The response retires the old address/tag on this edge. These
          // private iteration words can advance even if the FSM rejects the
          // response: RESULT offers no request and IDLE reinitializes both.
          // Preserve the nested procedural decisions for unknown op/out.
          if(!op_o) begin end
          else if(out_q==39) begin end
          else begin out_q<=out_q+6'd1;index_q<=index_q+9'd1;end
          if(mem_error_i||mem_tag_i!=mem_tag_o) begin status_o<=2;state_q<=RESULT;end
          else if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else if(!op_o) state_q<=NEXT;
          else if(out_q==39) state_q<=RESULT;
          else state_q<=WRITE;
        end
        NEXT: begin
          // NEXT has no outstanding memory owner. Cancellation still selects
          // RESULT on the original edge and still suppresses RAM prefetch;
          // it need not feed this private index clear/increment tree.
          if(index_q==(op_o ? 9'd492 : 9'd256)) begin
            if(op_o) begin out_q<=0;index_q<=0;end
          end else index_q<=index_q+9'd1;
          if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else if(index_q==(op_o ? 9'd492 : 9'd256)) begin
            if(op_o) state_q<=WRITE;
            else state_q<=RESULT;
          end else state_q<=op_o ? LOOKUP : READ;
        end
        RESULT: if(done_ready_i) state_q<=IDLE;
        default: begin status_o<=2;state_q<=RESULT;end
      endcase
    end
  end
endmodule
