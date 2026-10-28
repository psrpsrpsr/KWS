`timescale 1ns/1ps
// Fixed profile only. One scalar in flight. No floating-point arithmetic.
module kws_fe_log_quant #(parameter integer TAG_W=40,parameter bit EXTERNAL_MUL=0)(
  input logic clk_i,rst_ni,flush_i,
  input logic req_valid_i,output logic req_ready_o,input logic [63:0] mel_i,
  input logic [TAG_W-1:0] tag_i,
  output logic rsp_valid_o,input logic rsp_ready_i,
  output logic [31:0] log_q20_o,output logic [7:0] code_o,
  output logic saturated_o,error_o,output logic [TAG_W-1:0] tag_o,
  output logic mul_req_valid_o, input logic mul_req_ready_i=1'b0,
  output logic [31:0] mul_a_o,mul_b_o, output logic mul_signed_o,
  output logic [TAG_W-1:0] mul_tag_o,
  input logic mul_rsp_valid_i=1'b0, output logic mul_rsp_ready_o,
  input logic [63:0] mul_product_i=64'd0, input logic [TAG_W-1:0] mul_tag_i='0
);
  `include "rtl/kws/frontend/kws_fe_log_table.svh"
  // Derive both memories at elaboration from the immutable canonical table.
  // For segment s, base[s]=M[16*s]; delta[i]=M[i]-M[16*(i/16)].
  // All 4096 frozen differences are nonnegative and <=3833, hence 12 bits
  // suffice without rounding. Storage is 256*20+4096*12=54272 table bits.
  wire [19:0] BASE_ROM [0:255];
  wire [11:0] DELTA_ROM [0:4095];
  for(genvar segment=0;segment<256;segment++)begin:g_base_rom
    assign BASE_ROM[segment]=LOG_MANTISSA_Q20[segment*16];
  end
  for(genvar entry=0;entry<4096;entry++)begin:g_delta_rom
    localparam logic [19:0] DELTA_FULL=
      LOG_MANTISSA_Q20[entry]-LOG_MANTISSA_Q20[(entry/16)*16];
    assign DELTA_ROM[entry]=DELTA_FULL[11:0];
  end
  typedef enum logic [4:0] {IDLE,CHECK,LEAD32,LEAD16,LEAD8,LEAD4,LEAD2,LEAD1,
    NORMALIZE,ROM,LOG_SUM,MULTIPLY,WAIT_MUL,REQUANT,WAIT_RNE,RESULT} state_t;
  state_t state_q;
  logic [64:0] positive_q;logic negative_q;
  logic [63:0] search_q,normalized_c,product_q;
  logic [5:0] exponent_q;logic [11:0] index_q;
  logic [19:0] base_q;logic [11:0] delta_q;
  logic signed [31:0] bias_q,bias_plus_base_q;
  logic mv,mready,mrsp,rv,rready,rrsp,rsaturated,rerror;
  logic [63:0] product;logic [31:0] value;logic [TAG_W-1:0] mtag,rtag;
  wire active=rst_ni&&!flush_i;
  assign req_ready_o=active&&state_q==IDLE;assign rsp_valid_o=active&&state_q==RESULT;
  // Valid input is >= epsilon, hence exponent >= 25; no left shift required.
  assign normalized_c=positive_q[63:0]>>(exponent_q-6'd12);
  assign mv=active&&state_q==MULTIPLY;assign rv=active&&state_q==REQUANT;
  assign mul_req_valid_o=EXTERNAL_MUL&&mv;
  assign mul_a_o=log_q20_o;assign mul_b_o=32'd1233805362;assign mul_signed_o=1'b1;
  assign mul_tag_o=tag_o;
  assign mul_rsp_ready_o=EXTERNAL_MUL&&active&&state_q==WAIT_MUL;
  if(EXTERNAL_MUL) begin:g_external_mul
    assign mready=mul_req_ready_i;assign mrsp=mul_rsp_valid_i;
    assign product=mul_product_i;assign mtag=mul_tag_i;
  end else begin:g_private_mul
  kws_fe_mul32 #(.TAG_W(TAG_W)) mul(.clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(mv),.req_ready_o(mready),.a_i(log_q20_o),.b_i(32'd1233805362),.signed_i(1'b1),.tag_i(tag_o),
    .rsp_valid_o(mrsp),.rsp_ready_i(active&&state_q==WAIT_MUL),.product_o(product),.tag_o(mtag));
  end
  kws_fe_rne_sat #(.TAG_W(TAG_W)) rne(.clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(rv),.req_ready_o(rready),.value_i(product_q),.shift_i(6'd47),.width_i(2'd0),.tag_i(tag_o),
    .rsp_valid_o(rrsp),.rsp_ready_i(active&&state_q==WAIT_RNE),.value_o(value),.saturated_o(rsaturated),.error_o(rerror),.tag_o(rtag));
  // Existing state/edge schedule, with independent unreset payload registers:
  // NORMALIZE: index capture + synchronous base and exponent-bias reads.
  // ROM:       synchronous delta read + registered signed bias/base sum.
  // LOG_SUM:   existing output register receives signed sum plus delta.
  // No new state or handshake cycle; invalid CHECK bypass remains unchanged.
  // Preserve the original negative reset/flush guards and plain state case,
  // including their four-state procedural behavior. Do not add VALID/ABORT
  // gating or reuse a read register as an arithmetic destination.
  always_ff @(posedge clk_i) begin
    if(!rst_ni) begin
    end else if(flush_i) begin
    end else case(state_q)
      NORMALIZE: begin
        base_q<=BASE_ROM[normalized_c[11:4]];
        bias_q<=LOG_EXP_BIAS_Q20[exponent_q];
      end
      ROM: begin
        delta_q<=DELTA_ROM[index_q];
        // Zero-extend the unsigned 20-bit base BEFORE the signed addition.
        // The canonical bias range and base/delta bounds fit signed 32 bits.
        bias_plus_base_q<=bias_q+$signed({12'b0,base_q});
      end
      default: begin end
    endcase
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin state_q<=IDLE;error_o<=0;saturated_o<=0;end
    else if(flush_i) begin state_q<=IDLE;error_o<=0;saturated_o<=0;end
    else case(state_q)
      IDLE: if(req_valid_i) begin
        positive_q<={1'b0,mel_i}+65'd35184372;negative_q<=mel_i[63];tag_o<=tag_i;
        error_o<=0;saturated_o<=0;code_o<=0;log_q20_o<=0;state_q<=CHECK;
      end
      CHECK: begin
        if(negative_q||(|positive_q[64:63])) begin error_o<=1;state_q<=RESULT;end
        else begin search_q<=positive_q[63:0];exponent_q<=0;state_q<=LEAD32;end
      end
      LEAD32: begin if(|search_q[63:32]) begin search_q<=search_q>>32;exponent_q<=exponent_q+6'd32;end state_q<=LEAD16;end
      LEAD16: begin if(|search_q[63:16]) begin search_q<=search_q>>16;exponent_q<=exponent_q+6'd16;end state_q<=LEAD8;end
      LEAD8: begin if(|search_q[63:8]) begin search_q<=search_q>>8;exponent_q<=exponent_q+6'd8;end state_q<=LEAD4;end
      LEAD4: begin if(|search_q[63:4]) begin search_q<=search_q>>4;exponent_q<=exponent_q+6'd4;end state_q<=LEAD2;end
      LEAD2: begin if(|search_q[63:2]) begin search_q<=search_q>>2;exponent_q<=exponent_q+6'd2;end state_q<=LEAD1;end
      LEAD1: begin if(|search_q[63:1]) exponent_q<=exponent_q+6'd1;state_q<=NORMALIZE;end
      NORMALIZE: begin index_q<=normalized_c[11:0];state_q<=ROM;end
      ROM: state_q<=LOG_SUM;
      LOG_SUM: begin log_q20_o<=bias_plus_base_q+$signed({20'b0,delta_q});state_q<=MULTIPLY;end
      MULTIPLY: if(mready) state_q<=WAIT_MUL;
      WAIT_MUL: if(mrsp) begin
        if(mtag!=tag_o) begin error_o<=1;log_q20_o<=0;state_q<=RESULT;end
        else begin product_q<=product;state_q<=REQUANT;end
      end
      REQUANT: if(rready) state_q<=WAIT_RNE;
      WAIT_RNE: if(rrsp) begin
        error_o<=rerror||rtag!=tag_o;
        if(rerror||rtag!=tag_o) begin log_q20_o<=0;code_o<=0;saturated_o<=0;end
        else begin code_o<=value[7:0];saturated_o<=rsaturated;end
        state_q<=RESULT;
      end
      RESULT: if(rsp_ready_i) state_q<=IDLE;
      default: begin error_o<=1;log_q20_o<=0;code_o<=0;saturated_o<=0;state_q<=RESULT;end
    endcase
  end
endmodule
