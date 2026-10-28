`timescale 1ns/1ps
// Local opcode-5 adapter: read 40 INT64 Mel words, write 40 INT8 bytes.
// space=0 uses WORD addresses 0..39; space=1 uses BYTE addresses 40*frame+band.
module kws_fe_log_frame #(parameter bit EXTERNAL_MUL=0)(
  input logic clk_i,rst_ni,flush_i,abort_i,
  input logic cmd_valid_i,output logic cmd_ready_o,input logic [15:0] epoch_i,input logic [6:0] frame_i,
  output logic busy_o,done_valid_o,input logic done_ready_i,
  output logic [1:0] status_o,output logic [15:0] epoch_o,output logic [6:0] frame_o,
  output logic mem_req_valid_o,input logic mem_req_ready_i,output logic mem_write_o,mem_space_o,
  output logic [11:0] mem_addr_o,output logic [7:0] mem_wdata_o,output logic [39:0] mem_tag_o,
  input logic mem_rsp_valid_i,output logic mem_rsp_ready_o,input logic [63:0] mem_rdata_i,
  input logic [39:0] mem_tag_i,input logic mem_error_i,
  output logic mul_req_valid_o, input logic mul_req_ready_i=1'b0,
  output logic [31:0] mul_a_o,mul_b_o, output logic mul_signed_o,
  output logic [39:0] mul_tag_o,
  input logic mul_rsp_valid_i=1'b0, output logic mul_rsp_ready_o,
  input logic [63:0] mul_product_i=64'd0, input logic [39:0] mul_tag_i=40'd0
);
  typedef enum logic [3:0] {IDLE,READ,WAIT_READ,ISSUE,WAIT_QUANT,WRITE,WAIT_WRITE,NEXT,RESULT} state_t;
  state_t state_q;logic cancel_q;logic [5:0] band_q;logic [11:0] byte_addr_q;
  logic [63:0] mel_q;logic [7:0] code_q;
  logic qv,qr,rv,re,rs;logic [31:0] log_value;logic [7:0] value;logic [39:0] tag,rt;
  wire active=rst_ni&&!flush_i;
  assign cmd_ready_o=active&&state_q==IDLE;assign busy_o=state_q!=IDLE;
  assign done_valid_o=active&&state_q==RESULT;
  assign mem_req_valid_o=active&&(state_q==READ||state_q==WRITE);
  assign mem_rsp_ready_o=active&&(state_q==WAIT_READ||state_q==WAIT_WRITE);
  assign mem_write_o=state_q==WRITE||state_q==WAIT_WRITE;assign mem_space_o=mem_write_o;
  assign mem_addr_o=mem_write_o ? byte_addr_q : {6'b0,band_q};assign mem_wdata_o=code_q;
  assign tag={epoch_o,frame_o,band_q,11'b0};assign mem_tag_o=tag|{29'b0,mem_write_o,10'b0};
  assign qv=active&&state_q==ISSUE;
  kws_fe_log_quant #(.EXTERNAL_MUL(EXTERNAL_MUL)) quant(.clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(qv),.req_ready_o(qr),.mel_i(mel_q),.tag_i(tag),
    .rsp_valid_o(rv),.rsp_ready_i(active&&state_q==WAIT_QUANT),.log_q20_o(log_value),.code_o(value),.saturated_o(rs),.error_o(re),.tag_o(rt),
    .mul_req_valid_o(mul_req_valid_o),.mul_req_ready_i(mul_req_ready_i),
    .mul_a_o(mul_a_o),.mul_b_o(mul_b_o),.mul_signed_o(mul_signed_o),.mul_tag_o(mul_tag_o),
    .mul_rsp_valid_i(mul_rsp_valid_i),.mul_rsp_ready_o(mul_rsp_ready_o),
    .mul_product_i(mul_product_i),.mul_tag_i(mul_tag_i));
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin state_q<=IDLE;cancel_q<=0;status_o<=0;epoch_o<=0;frame_o<=0;end
    else if(flush_i) begin state_q<=IDLE;cancel_q<=0;status_o<=0;end
    else begin
      if(abort_i&&state_q!=IDLE&&state_q!=RESULT) cancel_q<=1;
      case(state_q)
        IDLE: if(cmd_valid_i) begin
          epoch_o<=epoch_i;frame_o<=frame_i;band_q<=0;cancel_q<=0;
          byte_addr_q<=({5'b0,frame_i}<<5)+({5'b0,frame_i}<<3);
          status_o<=frame_i>100?2'd3:2'd0;state_q<=frame_i>100?RESULT:READ;
        end
        READ: if(mem_req_ready_i) state_q<=WAIT_READ;
        WAIT_READ: if(mem_rsp_valid_i) begin
          // Validation gates ISSUE, not the wide data capture. A rejected
          // response goes to RESULT and cannot issue a quantization request.
          mel_q<=mem_rdata_i;
          if(mem_error_i||mem_tag_i!=mem_tag_o) begin status_o<=2;state_q<=RESULT;end
          else if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else state_q<=ISSUE;
        end
        ISSUE: if(qr) state_q<=WAIT_QUANT;
        WAIT_QUANT: if(rv) begin
          if(re||rt!=tag) begin status_o<=2;state_q<=RESULT;end
          else if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin code_q<=value;state_q<=WRITE;end
        end
        WRITE: if(mem_req_ready_i) state_q<=WAIT_WRITE;
        WAIT_WRITE: if(mem_rsp_valid_i) begin
          if(mem_error_i||mem_tag_i!=mem_tag_o) begin status_o<=2;state_q<=RESULT;end
          else if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else state_q<=NEXT;
        end
        NEXT: begin
          if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else if(band_q==39) state_q<=RESULT;
          else begin band_q<=band_q+6'd1;byte_addr_q<=byte_addr_q+12'd1;state_q<=READ;end
        end
        RESULT: if(done_ready_i) state_q<=IDLE;
        default: begin status_o<=2;state_q<=RESULT;end
      endcase
    end
  end
endmodule
