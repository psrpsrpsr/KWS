`timescale 1ns/1ps
// One FRAME_WIN operation (one frame). Future FE sequencer owns the 101-frame
// loop and FFT dependencies. Workspace byte layout: imag[63:32], real[31:0].
module kws_fe_frame_win #(parameter bit EXTERNAL_MUL=0) (
  input logic clk_i, rst_ni, flush_i, abort_i,
  input logic cmd_valid_i, output logic cmd_ready_o,
  input logic [15:0] epoch_i, input logic [6:0] frame_i,
  output logic busy_o,
  output logic done_valid_o, input logic done_ready_i,
  output logic [1:0] status_o, // 0 OK, 1 ABORTED, 2 memory/tag error, 3 bad frame
  output logic [15:0] epoch_o, output logic [6:0] frame_o,
  output logic sample_req_valid_o, input logic sample_req_ready_i,
  output logic [13:0] pcm_addr_o, output logic [8:0] coeff_addr_o,
  output logic [31:0] sample_tag_o,
  input logic sample_rsp_valid_i, output logic sample_rsp_ready_o,
  input logic [15:0] pcm_i, coeff_i, input logic [31:0] sample_tag_i,
  input logic sample_error_i,
  output logic write_req_valid_o, input logic write_req_ready_i,
  output logic [8:0] write_addr_o, output logic [63:0] write_data_o,
  output logic [31:0] write_tag_o,
  input logic write_rsp_valid_i, output logic write_rsp_ready_o,
  input logic [31:0] write_tag_i, input logic write_error_i,
  output logic mul_req_valid_o, input logic mul_req_ready_i=1'b0,
  output logic [31:0] mul_a_o,mul_b_o, output logic mul_signed_o,
  output logic [31:0] mul_tag_o,
  input logic mul_rsp_valid_i=1'b0, output logic mul_rsp_ready_o,
  input logic [63:0] mul_product_i=64'd0, input logic [31:0] mul_tag_i=32'd0
);
  typedef enum logic [3:0] {IDLE, ISSUE_SAMPLE, WAIT_SAMPLE, ISSUE_MUL,
    WAIT_MUL, ISSUE_RNE, WAIT_RNE, ISSUE_WRITE, WAIT_WRITE, NEXT_SAMPLE, RESULT} state_t;
  state_t state_q;
  logic cancel_q;
  logic [8:0] index_q;
  logic [13:0] pcm_addr_q;
  logic down_q;
  logic [15:0] pcm_q, coeff_q;
  logic [63:0] product_q;
  logic [31:0] result_q, token;
  logic mul_in_valid, mul_in_ready, mul_out_valid, mul_out_ready;
  logic [63:0] mul_product;
  logic [31:0] mul_tag;
  logic rne_in_valid, rne_in_ready, rne_out_valid, rne_out_ready;
  logic [31:0] rne_value, rne_tag;
  logic rne_error, rne_saturated;
  logic active;
  assign active = rst_ni && !flush_i;
  assign token = {epoch_o,frame_o,index_q};
  assign busy_o = state_q != IDLE;
  assign cmd_ready_o = active && state_q == IDLE;
  assign done_valid_o = active && state_q == RESULT;
  assign sample_req_valid_o = active && state_q == ISSUE_SAMPLE;
  assign sample_rsp_ready_o = active && state_q == WAIT_SAMPLE;
  assign coeff_addr_o = index_q;
  assign sample_tag_o = token;
  assign pcm_addr_o = pcm_addr_q;
  assign write_req_valid_o = active && state_q == ISSUE_WRITE;
  assign write_rsp_ready_o = active && state_q == WAIT_WRITE;
  assign write_addr_o = {index_q[0],index_q[1],index_q[2],index_q[3],index_q[4],
                         index_q[5],index_q[6],index_q[7],index_q[8]};
  assign write_data_o = {32'b0,result_q};
  assign write_tag_o = token;
  assign mul_in_valid = active && state_q == ISSUE_MUL;
  assign mul_out_ready = active && state_q == WAIT_MUL;
  assign rne_in_valid = active && state_q == ISSUE_RNE;
  assign rne_out_ready = active && state_q == WAIT_RNE;
  assign mul_req_valid_o=EXTERNAL_MUL&&mul_in_valid;
  assign mul_a_o={{16{pcm_q[15]}},pcm_q};
  assign mul_b_o={{16{coeff_q[15]}},coeff_q};
  assign mul_signed_o=1'b1;
  assign mul_tag_o=token;
  assign mul_rsp_ready_o=EXTERNAL_MUL&&mul_out_ready;
  if(EXTERNAL_MUL) begin:g_external_mul
    assign mul_in_ready=mul_req_ready_i;
    assign mul_out_valid=mul_rsp_valid_i;
    assign mul_product=mul_product_i;
    assign mul_tag=mul_tag_i;
  end else begin:g_private_mul
  kws_fe_mul32 u_mul (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(mul_in_valid),.req_ready_o(mul_in_ready),
    .a_i({{16{pcm_q[15]}},pcm_q}),.b_i({{16{coeff_q[15]}},coeff_q}),.signed_i(1'b1),.tag_i(token),
    .rsp_valid_o(mul_out_valid),.rsp_ready_i(mul_out_ready),.product_o(mul_product),.tag_o(mul_tag));
  end
  kws_fe_rne_sat u_rne (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(rne_in_valid),.req_ready_o(rne_in_ready),.value_i(product_q),
    .shift_i(6'd15),.width_i(2'd1),.tag_i(token),
    .rsp_valid_o(rne_out_valid),.rsp_ready_i(rne_out_ready),.value_o(rne_value),
    .saturated_o(rne_saturated),.error_o(rne_error),.tag_o(rne_tag));
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin state_q<=IDLE; cancel_q<=0; status_o<=0; epoch_o<=0; frame_o<=0; index_q<=0; end
    else if (flush_i) begin state_q<=IDLE; cancel_q<=0; status_o<=0; end
    else begin
      if (abort_i && state_q != IDLE && state_q != RESULT) cancel_q<=1;
      case (state_q)
        IDLE: if (cmd_valid_i) begin
          epoch_o<=epoch_i; frame_o<=frame_i; index_q<=0; cancel_q<=0;
          pcm_addr_q <= frame_i==0 ? 14'd256 : frame_i==1 ? 14'd96 :
                        ({7'b0,frame_i} * 14'd160) - 14'd256;
          down_q <= frame_i<2;
          status_o<=frame_i > 100 ? 2'd3 : 2'd0;
          state_q<=frame_i > 100 ? RESULT : ISSUE_SAMPLE;
        end
        // Never withdraw an offered request on soft abort. Drain its response,
        // then stop. RESULT is stable until consumed; late abort is ignored.
        ISSUE_SAMPLE: if (sample_req_ready_i) state_q<=WAIT_SAMPLE;
        WAIT_SAMPLE: if (sample_rsp_valid_i) begin
          if (sample_error_i || sample_tag_i != token) begin status_o<=2; state_q<=RESULT; end
          else if (cancel_q || abort_i) begin status_o<=1; state_q<=RESULT; end
          else begin pcm_q<=pcm_i; coeff_q<=coeff_i; state_q<=ISSUE_MUL; end
        end
        ISSUE_MUL: if (mul_in_ready) state_q<=WAIT_MUL;
        WAIT_MUL: if (mul_out_valid) begin
          if (mul_tag != token) begin status_o<=2; state_q<=RESULT; end
          else if (cancel_q || abort_i) begin status_o<=1; state_q<=RESULT; end
          else begin product_q<=mul_product; state_q<=ISSUE_RNE; end
        end
        ISSUE_RNE: if (rne_in_ready) state_q<=WAIT_RNE;
        WAIT_RNE: if (rne_out_valid) begin
          if (rne_error || rne_tag != token) begin status_o<=2; state_q<=RESULT; end
          else if (cancel_q || abort_i) begin status_o<=1; state_q<=RESULT; end
          else begin result_q<=rne_value; state_q<=ISSUE_WRITE; end
        end
        ISSUE_WRITE: if (write_req_ready_i) state_q<=WAIT_WRITE;
        WAIT_WRITE: if (write_rsp_valid_i) begin
          if (write_error_i || write_tag_i != token) begin status_o<=2; state_q<=RESULT; end
          else if (cancel_q || abort_i) begin status_o<=1; state_q<=RESULT; end
          else state_q<=NEXT_SAMPLE;
        end
        NEXT_SAMPLE: begin
          if (cancel_q || abort_i) begin status_o<=1; state_q<=RESULT; end
          else if (index_q == 511) state_q<=RESULT;
          else begin
            index_q<=index_q+9'd1;
            // Reflect without putting compare/subtract/mux logic on the
            // sample-request address path. Advance only at the original
            // NEXT_SAMPLE boundary, including all 32 padding indices.
            if(down_q) begin
              if(pcm_addr_q==0) begin pcm_addr_q<=1;down_q<=0;end
              else pcm_addr_q<=pcm_addr_q-14'd1;
            end else begin
              if(pcm_addr_q==15999) begin pcm_addr_q<=15998;down_q<=1;end
              else pcm_addr_q<=pcm_addr_q+14'd1;
            end
            if (index_q >= 479) begin result_q<=0; state_q<=ISSUE_WRITE; end
            else state_q<=ISSUE_SAMPLE;
          end
        end
        RESULT: if (done_ready_i) state_q<=IDLE;
        default: begin status_o<=2; state_q<=RESULT; end
      endcase
    end
  end
endmodule
