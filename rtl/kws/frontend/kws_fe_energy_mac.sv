`timescale 1ns/1ps
// op=0: signed32 real^2 + imag^2; op=1: unsigned64 power * Q15 + acc.
// Exact integer arithmetic, no rounding. INT64 nonnegative range enforced.
module kws_fe_energy_mac # (parameter integer TAG_W=40,parameter bit EXTERNAL_MUL=0) (
  input logic clk_i,rst_ni,flush_i,
  input logic req_valid_i,output logic req_ready_o,input logic op_i,
  input logic [63:0] data_i,acc_i,input logic [14:0] coeff_i,
  input logic [TAG_W-1:0] tag_i,
  output logic rsp_valid_o,input logic rsp_ready_i,
  output logic [63:0] value_o,output logic error_o,output logic [TAG_W-1:0] tag_o,
  output logic mul_req_valid_o, input logic mul_req_ready_i=1'b0,
  output logic [31:0] mul_a_o,mul_b_o, output logic mul_signed_o,mul_tag_o,
  input logic mul_rsp_valid_i=1'b0, output logic mul_rsp_ready_o,
  input logic [63:0] mul_product_i=64'd0, input logic mul_tag_i=1'b0
);
  typedef enum logic [2:0] {IDLE,PRODUCTS,COMBINE,ACCUMULATE,CHECK,RESULT} state_t;
  state_t state_q;
  logic op_q;logic [63:0] data_q,acc_q,prod_q[0:1];logic [14:0] coeff_q;
  logic [1:0] issued_q,received_q;
  logic mv,mr,rv,rt,bad_q;logic [63:0] product;
  logic [31:0] a,b;logic [80:0] combined_q,total_q;
  assign req_ready_o=rst_ni&&!flush_i&&state_q==IDLE;
  assign rsp_valid_o=rst_ni&&!flush_i&&state_q==RESULT;
  assign mv=rst_ni&&!flush_i&&state_q==PRODUCTS&&issued_q<2;
  assign a=issued_q[0] ? data_q[63:32] : data_q[31:0];
  assign b=op_q ? {17'b0,coeff_q} : a;
  assign mul_req_valid_o=EXTERNAL_MUL&&mv;
  assign mul_a_o=a;assign mul_b_o=b;assign mul_signed_o=!op_q;
  assign mul_tag_o=issued_q[0];
  assign mul_rsp_ready_o=EXTERNAL_MUL&&rst_ni&&!flush_i&&state_q==PRODUCTS;
  if(EXTERNAL_MUL) begin:g_external_mul
    assign mr=mul_req_ready_i;assign rv=mul_rsp_valid_i;
    assign product=mul_product_i;assign rt=mul_tag_i;
  end else begin:g_private_mul
  kws_fe_mul32 #(.TAG_W(1)) mul(.clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(mv),.req_ready_o(mr),.a_i(a),.b_i(b),.signed_i(!op_q),.tag_i(issued_q[0]),
    .rsp_valid_o(rv),.rsp_ready_i(state_q==PRODUCTS),.product_o(product),.tag_o(rt));
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin state_q<=IDLE;issued_q<=0;received_q<=0;error_o<=0;end
    else if(flush_i) begin state_q<=IDLE;issued_q<=0;received_q<=0;error_o<=0;end
    else case(state_q)
      IDLE: if(req_valid_i) begin
        op_q<=op_i;data_q<=data_i;acc_q<=acc_i;coeff_q<=coeff_i;tag_o<=tag_i;
        issued_q<=0;received_q<=0;bad_q<=op_i&&(data_i[63]||acc_i[63]);state_q<=PRODUCTS;
      end
      PRODUCTS: begin
        if(mv&&mr) issued_q<=issued_q+2'd1;
        if(rv) begin
          prod_q[received_q[0]]<=product;
          if(rt!=received_q[0]) bad_q<=1;
          received_q<=received_q+2'd1;if(received_q==1) state_q<=COMBINE;
        end
      end
      COMBINE: begin
        // Upper product fits 47 bits (32 x 15), retain 48 for explicit widening.
        combined_q<={17'b0,prod_q[0]}+(op_q ? {1'b0,prod_q[1][47:0],32'b0} : {17'b0,prod_q[1]});
        state_q<=ACCUMULATE;
      end
      ACCUMULATE: begin total_q<=combined_q+(op_q ? {17'b0,acc_q} : 81'b0);state_q<=CHECK;end
      CHECK: begin
        error_o<=bad_q || (|total_q[80:63]);
        value_o<=(bad_q || (|total_q[80:63])) ? 64'b0 : total_q[63:0];state_q<=RESULT;
      end
      RESULT: if(rsp_ready_i) state_q<=IDLE;
      default: begin error_o<=1;value_o<=0;state_q<=RESULT;end
    endcase
  end
endmodule
