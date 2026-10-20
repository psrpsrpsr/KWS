`timescale 1ns/1ps
// One butterfly in flight, four consecutive beats through ONE mul32 service.
// Rotation retains full precision through RNE; saturation occurs only after
// even +/- rotation. No special-case bypass for the Q15 unity value 32767.
module kws_fe_fft_butterfly #(
  parameter integer TAG_W=40,
  parameter bit EXTERNAL_MUL=0
) (
  input logic clk_i, rst_ni, flush_i,
  input logic req_valid_i, output logic req_ready_o,
  input logic [63:0] even_i, odd_i,
  input logic [15:0] wr_i, wi_i,
  input logic [TAG_W-1:0] tag_i,
  output logic rsp_valid_o, input logic rsp_ready_i,
  output logic [63:0] even_o, odd_o,
  output logic [TAG_W-1:0] tag_o, output logic error_o,
  output logic mul_req_valid_o, input logic mul_req_ready_i=1'b0,
  output logic [31:0] mul_a_o,mul_b_o, output logic mul_signed_o,
  output logic [1:0] mul_tag_o,
  input logic mul_rsp_valid_i=1'b0, output logic mul_rsp_ready_o,
  input logic [63:0] mul_product_i=64'd0, input logic [1:0] mul_tag_i=2'd0
);
  typedef enum logic [3:0] {IDLE, PRODUCTS, SUM, MAGNITUDE, ROUND,
    SIGN, ADD, SATURATE, RESULT} state_t;
  state_t state_q;
  logic [63:0] even_q, odd_q;
  logic [15:0] wr_q, wi_q;
  logic [2:0] issued_q, received_q;
  logic [63:0] products_q [0:3];
  // One butterfly is in flight: sum, magnitude, rounded magnitude and signed
  // rotation have disjoint lifetimes. Reuse their 64-bit storage while keeping
  // every state/edge. Unsigned storage makes ROUND's right shift logical;
  // ADD explicitly reinterprets the SIGN result as signed two's complement.
  logic [63:0] rot_work_r_q, rot_work_i_q;
  logic neg_r_q, neg_i_q;
  logic signed [63:0] ar_q, ai_q, br_q, bi_q;
  logic mvalid, mready, rvalid, rready;
  logic [31:0] ma, mb;
  logic [63:0] product;
  logic [1:0] ptag;
  logic active;
  assign active=rst_ni && !flush_i;
  assign req_ready_o=active && state_q==IDLE;
  assign rsp_valid_o=active && state_q==RESULT;
  assign mvalid=active && state_q==PRODUCTS && issued_q<4;
  assign rready=active && state_q==PRODUCTS;
  // Slot 0 br*wr, 1 bi*wi, 2 br*wi, 3 bi*wr.
  assign ma=issued_q[0] ? odd_q[63:32] : odd_q[31:0];
  assign mb=(issued_q[1]^issued_q[0]) ? {{16{wi_q[15]}},wi_q} : {{16{wr_q[15]}},wr_q};
  assign mul_req_valid_o=EXTERNAL_MUL&&mvalid;
  assign mul_a_o=ma;assign mul_b_o=mb;assign mul_signed_o=1'b1;
  assign mul_tag_o=issued_q[1:0];
  assign mul_rsp_ready_o=EXTERNAL_MUL&&rready;
  if(EXTERNAL_MUL) begin:g_external_mul
    assign mready=mul_req_ready_i;assign rvalid=mul_rsp_valid_i;
    assign product=mul_product_i;assign ptag=mul_tag_i;
  end else begin:g_private_mul
  kws_fe_mul32 #(.TAG_W(2)) u_mul (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(mvalid),.req_ready_o(mready),.a_i(ma),.b_i(mb),
    .signed_i(1'b1),.tag_i(issued_q[1:0]),.rsp_valid_o(rvalid),
    .rsp_ready_i(rready),.product_o(product),.tag_o(ptag));
  end
  function automatic [31:0] sat32(input logic signed [63:0] x);
    if (x>64'sd2147483647) sat32=32'h7fffffff;
    else if (x< -64'sd2147483648) sat32=32'h80000000;
    else sat32=x[31:0];
  endfunction
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin state_q<=IDLE; issued_q<=0; received_q<=0; error_o<=0; end
    else if (flush_i) begin state_q<=IDLE; issued_q<=0; received_q<=0; error_o<=0; end
    else case (state_q)
      IDLE: if (req_valid_i) begin
        even_q<=even_i; odd_q<=odd_i; wr_q<=wr_i; wi_q<=wi_i;
        tag_o<=tag_i; issued_q<=0; received_q<=0; error_o<=0; state_q<=PRODUCTS;
      end
      PRODUCTS: begin
        if (mvalid && mready) issued_q<=issued_q+3'd1;
        if (rvalid) begin
          products_q[received_q[1:0]]<=product;
          if (ptag!=received_q[1:0]) error_o<=1;
          received_q<=received_q+3'd1;
          if (received_q==3) state_q<=SUM;
        end
      end
      SUM: begin
        rot_work_r_q<=$signed(products_q[0])-$signed(products_q[1]);
        rot_work_i_q<=$signed(products_q[2])+$signed(products_q[3]); state_q<=MAGNITUDE;
      end
      MAGNITUDE: begin
        neg_r_q<=rot_work_r_q[63]; neg_i_q<=rot_work_i_q[63];
        rot_work_r_q<=rot_work_r_q[63] ? -rot_work_r_q : rot_work_r_q;
        rot_work_i_q<=rot_work_i_q[63] ? -rot_work_i_q : rot_work_i_q; state_q<=ROUND;
      end
      ROUND: begin
        rot_work_r_q<=(rot_work_r_q>>15)+{63'b0,(rot_work_r_q[14:0]>15'h4000 || (rot_work_r_q[14:0]==15'h4000 && rot_work_r_q[15]))};
        rot_work_i_q<=(rot_work_i_q>>15)+{63'b0,(rot_work_i_q[14:0]>15'h4000 || (rot_work_i_q[14:0]==15'h4000 && rot_work_i_q[15]))};
        state_q<=SIGN;
      end
      SIGN: begin rot_work_r_q<=neg_r_q ? -rot_work_r_q : rot_work_r_q; rot_work_i_q<=neg_i_q ? -rot_work_i_q : rot_work_i_q; state_q<=ADD; end
      ADD: begin
        ar_q<=$signed({{32{even_q[31]}},even_q[31:0]})+$signed(rot_work_r_q);
        ai_q<=$signed({{32{even_q[63]}},even_q[63:32]})+$signed(rot_work_i_q);
        br_q<=$signed({{32{even_q[31]}},even_q[31:0]})-$signed(rot_work_r_q);
        bi_q<=$signed({{32{even_q[63]}},even_q[63:32]})-$signed(rot_work_i_q); state_q<=SATURATE;
      end
      SATURATE: begin even_o<={sat32(ai_q),sat32(ar_q)}; odd_o<={sat32(bi_q),sat32(br_q)}; state_q<=RESULT; end
      RESULT: if (rsp_ready_i) state_q<=IDLE;
      default: begin error_o<=1; state_q<=RESULT; end
    endcase
  end
endmodule
