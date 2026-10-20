`timescale 1ns/1ps
// Continuous framing adapter. Same window/multiply/RNE/write order as the
// fixed-job FRAME leaf; only sample addressing and external frame identity differ.
module kws_fe_continuous_frame_win (
  input logic clk_i, rst_ni, flush_i, abort_i,
  input logic cmd_valid_i, output logic cmd_ready_o,
  input logic [15:0] epoch_i, input logic [31:0] frame_i,
  input logic [39:0] center_i,
  output logic busy_o, done_valid_o, input logic done_ready_i,
  output logic [1:0] status_o, output logic [15:0] epoch_o,
  output logic [31:0] frame_o,
  output logic sample_req_valid_o, input logic sample_req_ready_i,
  output logic [39:0] pcm_addr_o, output logic [8:0] coeff_addr_o,
  output logic [31:0] sample_tag_o,
  input logic sample_rsp_valid_i, output logic sample_rsp_ready_o,
  input logic [15:0] pcm_i, coeff_i, input logic [31:0] sample_tag_i,
  input logic sample_error_i,
  output logic write_req_valid_o, input logic write_req_ready_i,
  output logic [8:0] write_addr_o, output logic [63:0] write_data_o,
  output logic [31:0] write_tag_o,
  input logic write_rsp_valid_i, output logic write_rsp_ready_o,
  input logic [31:0] write_tag_i, input logic write_error_i,
  output logic mul_req_valid_o, input logic mul_req_ready_i,
  output logic [31:0] mul_a_o, mul_b_o, output logic mul_signed_o,
  output logic [31:0] mul_tag_o,
  input logic mul_rsp_valid_i, output logic mul_rsp_ready_o,
  input logic [63:0] mul_product_i, input logic [31:0] mul_tag_i
);
  typedef enum logic [3:0] {IDLE, SAMPLE, SAMPLE_RSP, MUL, MUL_RSP,
    RNE, RNE_RSP, WRITE, WRITE_RSP, NEXT, RESULT} state_t;
  state_t state_q;
  logic cancel_q, down_q;
  logic [8:0] index_q;
  logic [39:0] pcm_addr_q;
  logic [15:0] pcm_q, coeff_q;
  logic [63:0] product_q;
  logic [31:0] result_q, token;
  logic rne_ready, rne_valid, rne_error, rne_sat;
  logic [31:0] rne_value, rne_tag;
  wire active = rst_ni && !flush_i;
  // The top permits only one frame owner and drains before changing it. Local
  // frame zero is therefore sufficient for all existing leaf/service tags.
  assign token = {epoch_o, 7'd0, index_q};
  assign cmd_ready_o = active && state_q == IDLE;
  assign busy_o = state_q != IDLE;
  assign done_valid_o = active && state_q == RESULT;
  assign sample_req_valid_o = active && state_q == SAMPLE;
  assign sample_rsp_ready_o = active && state_q == SAMPLE_RSP;
  assign pcm_addr_o = pcm_addr_q;
  assign coeff_addr_o = index_q;
  assign sample_tag_o = token;
  assign write_req_valid_o = active && state_q == WRITE;
  assign write_rsp_ready_o = active && state_q == WRITE_RSP;
  assign write_addr_o = {index_q[0],index_q[1],index_q[2],index_q[3],index_q[4],
                         index_q[5],index_q[6],index_q[7],index_q[8]};
  assign write_data_o = {32'd0,result_q};
  assign write_tag_o = token;
  assign mul_req_valid_o = active && state_q == MUL;
  assign mul_rsp_ready_o = active && state_q == MUL_RSP;
  assign mul_a_o = {{16{pcm_q[15]}},pcm_q};
  assign mul_b_o = {{16{coeff_q[15]}},coeff_q};
  assign mul_signed_o = 1'b1;
  assign mul_tag_o = token;
  kws_fe_rne_sat rne (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(active && state_q == RNE),.req_ready_o(rne_ready),
    .value_i(product_q),.shift_i(6'd15),.width_i(2'd1),.tag_i(token),
    .rsp_valid_o(rne_valid),.rsp_ready_i(active && state_q == RNE_RSP),
    .value_o(rne_value),.saturated_o(rne_sat),.error_o(rne_error),.tag_o(rne_tag));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q<=IDLE; cancel_q<=0; status_o<=0; epoch_o<=0; frame_o<=0; index_q<=0;
      pcm_addr_q<=0; down_q<=0;
    end else if (flush_i) begin state_q<=IDLE; cancel_q<=0; status_o<=0; end
    else begin
      if (abort_i && state_q!=IDLE && state_q!=RESULT) cancel_q<=1;
      case (state_q)
        IDLE: if (cmd_valid_i) begin
          epoch_o<=epoch_i; frame_o<=frame_i; index_q<=0; cancel_q<=0; status_o<=0;
          pcm_addr_q<=frame_i==0 ? 40'd256 : frame_i==1 ? 40'd96 : center_i-40'd256;
          down_q<=frame_i<2;
          state_q<=SAMPLE;
        end
        // Soft abort never retracts an offered request. Its response is drained.
        SAMPLE: if (sample_req_ready_i) state_q<=SAMPLE_RSP;
        SAMPLE_RSP: if (sample_rsp_valid_i) begin
          if (sample_error_i || sample_tag_i!=token) begin status_o<=2;state_q<=RESULT;end
          else if (cancel_q || abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin pcm_q<=pcm_i;coeff_q<=coeff_i;state_q<=MUL;end
        end
        MUL: if (mul_req_ready_i) state_q<=MUL_RSP;
        MUL_RSP: if (mul_rsp_valid_i) begin
          if (mul_tag_i!=token) begin status_o<=2;state_q<=RESULT;end
          else if (cancel_q || abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin product_q<=mul_product_i;state_q<=RNE;end
        end
        RNE: if (rne_ready) state_q<=RNE_RSP;
        RNE_RSP: if (rne_valid) begin
          if (rne_error || rne_tag!=token) begin status_o<=2;state_q<=RESULT;end
          else if (cancel_q || abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin result_q<=rne_value;state_q<=WRITE;end
        end
        WRITE: if (write_req_ready_i) state_q<=WRITE_RSP;
        WRITE_RSP: if (write_rsp_valid_i) begin
          if (write_error_i || write_tag_i!=token) begin status_o<=2;state_q<=RESULT;end
          else if (cancel_q || abort_i) begin status_o<=1;state_q<=RESULT;end
          else state_q<=NEXT;
        end
        NEXT: begin
          if (cancel_q || abort_i) begin status_o<=1;state_q<=RESULT;end
          else if (index_q==511) state_q<=RESULT;
          else begin
            index_q<=index_q+9'd1;
            if (down_q) begin
              if (pcm_addr_q==0) begin pcm_addr_q<=1;down_q<=0;end
              else pcm_addr_q<=pcm_addr_q-40'd1;
            end else pcm_addr_q<=pcm_addr_q+40'd1;
            // There is no reflection at 15999 or any artificial clip boundary.
            if (index_q>=479) begin result_q<=0;state_q<=WRITE;end
            else state_q<=SAMPLE;
          end
        end
        RESULT: if (done_ready_i) state_q<=IDLE;
        default: begin status_o<=2;state_q<=RESULT;end
      endcase
    end
  end
endmodule
