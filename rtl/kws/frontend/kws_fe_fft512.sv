`timescale 1ns/1ps
// One 512-point frame, nine radix-2 DIT stages. Input must be bit reversed.
// Bank/address memory service is synchronous, tagged, and one outstanding.
// All destination writes are acknowledged before the stage bank swap.
module kws_fe_fft512 #(parameter bit EXTERNAL_MUL=0) (
  input logic clk_i, rst_ni, flush_i, abort_i,
  input logic cmd_valid_i, output logic cmd_ready_o,
  input logic [15:0] epoch_i, input logic [6:0] frame_i,
  input logic input_bank_i,
  output logic busy_o, done_valid_o, input logic done_ready_i,
  output logic [1:0] status_o,
  output logic [15:0] epoch_o, output logic [6:0] frame_o,
  output logic result_bank_o,
  output logic mem_req_valid_o, input logic mem_req_ready_i,
  output logic mem_write_o, mem_bank_o, output logic [8:0] mem_addr_o,
  output logic [63:0] mem_wdata_o, output logic [39:0] mem_tag_o,
  input logic mem_rsp_valid_i, output logic mem_rsp_ready_o,
  input logic [63:0] mem_rdata_i, input logic [39:0] mem_tag_i,
  input logic mem_error_i,
  output logic mul_req_valid_o, input logic mul_req_ready_i=1'b0,
  output logic [31:0] mul_a_o,mul_b_o, output logic mul_signed_o,
  output logic [1:0] mul_tag_o,
  input logic mul_rsp_valid_i=1'b0, output logic mul_rsp_ready_o,
  input logic [63:0] mul_product_i=64'd0, input logic [1:0] mul_tag_i=2'd0
);
  `include "rtl/kws/frontend/kws_fe_twiddle_table.svh"
  typedef enum logic [3:0] {IDLE, ADDRESS, READ_A, WAIT_A, READ_B, WAIT_B,
    BUTTERFLY, WAIT_BUTTERFLY, WRITE_A, ACK_A, WRITE_B, ACK_B, NEXT, RESULT} state_t;
  state_t state_q;
  logic active, cancel_q, source_bank_q, slot;
  logic [3:0] stage_q;
  logic [7:0] butterfly_q, twiddle_q;
  logic [8:0] half_q, step_q, base_q, k_q, a_q, b_q;
  logic [15:0] wr_q, wi_q;
  logic [63:0] even_q, odd_q, even_out_q, odd_out_q;
  logic [39:0] token, bf_tag;
  logic bf_valid, bf_ready, bf_rsp, bf_accept, bf_error;
  logic [63:0] bf_even, bf_odd;
  assign active=rst_ni && !flush_i;
  assign cmd_ready_o=active && state_q==IDLE;
  assign busy_o=state_q!=IDLE;
  assign done_valid_o=active && state_q==RESULT;
  assign mem_req_valid_o=active && (state_q==READ_A || state_q==READ_B || state_q==WRITE_A || state_q==WRITE_B);
  assign mem_rsp_ready_o=active && (state_q==WAIT_A || state_q==WAIT_B || state_q==ACK_A || state_q==ACK_B);
  assign mem_write_o=state_q==WRITE_A || state_q==WRITE_B || state_q==ACK_A || state_q==ACK_B;
  assign slot=state_q==READ_B || state_q==WAIT_B || state_q==WRITE_B || state_q==ACK_B;
  assign mem_bank_o=mem_write_o ? !source_bank_q : source_bank_q;
  assign mem_addr_o=slot ? b_q : a_q;
  assign mem_wdata_o=slot ? odd_out_q : even_out_q;
  assign token={epoch_o,frame_o,stage_q,butterfly_q,5'b0};
  assign mem_tag_o=token | {35'b0,slot,mem_write_o,3'b0};
  assign bf_valid=active && state_q==BUTTERFLY;
  assign bf_accept=active && state_q==WAIT_BUTTERFLY;
  kws_fe_fft_butterfly #(.EXTERNAL_MUL(EXTERNAL_MUL)) u_butterfly (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),.req_valid_i(bf_valid),.req_ready_o(bf_ready),
    .even_i(even_q),.odd_i(odd_q),.wr_i(wr_q),.wi_i(wi_q),.tag_i(token),
    .rsp_valid_o(bf_rsp),.rsp_ready_i(bf_accept),.even_o(bf_even),.odd_o(bf_odd),.tag_o(bf_tag),.error_o(bf_error),
    .mul_req_valid_o(mul_req_valid_o),.mul_req_ready_i(mul_req_ready_i),
    .mul_a_o(mul_a_o),.mul_b_o(mul_b_o),.mul_signed_o(mul_signed_o),.mul_tag_o(mul_tag_o),
    .mul_rsp_valid_i(mul_rsp_valid_i),.mul_rsp_ready_o(mul_rsp_ready_o),
    .mul_product_i(mul_product_i),.mul_tag_i(mul_tag_i));
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin state_q<=IDLE; cancel_q<=0; status_o<=0; epoch_o<=0; frame_o<=0; result_bank_o<=0; end
    else if (flush_i) begin state_q<=IDLE; cancel_q<=0; status_o<=0; end
    else begin
      if (abort_i && state_q!=IDLE && state_q!=RESULT) cancel_q<=1;
      case (state_q)
        IDLE: if (cmd_valid_i) begin
          epoch_o<=epoch_i; frame_o<=frame_i; source_bank_q<=input_bank_i;
          stage_q<=1; butterfly_q<=0; half_q<=1; step_q<=256; base_q<=0; k_q<=0; twiddle_q<=0;
          cancel_q<=0; status_o<=frame_i>100 ? 2'd3 : 2'd0; state_q<=frame_i>100 ? RESULT : ADDRESS;
        end
        ADDRESS: begin
          if (cancel_q || abort_i) begin status_o<=1; state_q<=RESULT; end
          else begin
            a_q<=base_q+k_q; b_q<=base_q+k_q+half_q;
            wr_q<=TWIDDLE_REAL_Q15[twiddle_q]; wi_q<=TWIDDLE_IMAG_Q15[twiddle_q]; state_q<=READ_A;
          end
        end
        // Soft abort cannot retract an offered request. Drain its response.
        READ_A: if (mem_req_ready_i) state_q<=WAIT_A;
        READ_B: if (mem_req_ready_i) state_q<=WAIT_B;
        WRITE_A: if (mem_req_ready_i) state_q<=ACK_A;
        WRITE_B: if (mem_req_ready_i) state_q<=ACK_B;
        WAIT_A,WAIT_B,ACK_A,ACK_B: if (mem_rsp_valid_i) begin
          // The state transition below validates the response before any
          // consumer runs. Error/cancel data is dead in RESULT; a new command
          // rereads both operands. Do not put ABORT in the 128-bit capture gate.
          case (state_q)
            WAIT_A: even_q<=mem_rdata_i;
            WAIT_B: odd_q<=mem_rdata_i;
            default: begin end
          endcase
          if (mem_error_i || mem_tag_i!=mem_tag_o) begin status_o<=2; state_q<=RESULT; end
          else if (cancel_q || abort_i) begin status_o<=1; state_q<=RESULT; end
          else case (state_q)
            WAIT_A: state_q<=READ_B;
            WAIT_B: state_q<=BUTTERFLY;
            ACK_A: state_q<=WRITE_B;
            ACK_B: state_q<=NEXT;
            default: state_q<=RESULT;
          endcase
        end
        BUTTERFLY: if (bf_ready) state_q<=WAIT_BUTTERFLY;
        WAIT_BUTTERFLY: if (bf_rsp) begin
          if (bf_error || bf_tag!=token) begin status_o<=2; state_q<=RESULT; end
          else if (cancel_q || abort_i) begin status_o<=1; state_q<=RESULT; end
          else begin even_out_q<=bf_even; odd_out_q<=bf_odd; state_q<=WRITE_A; end
        end
        NEXT: begin
          // ACK_B has drained before NEXT. These iteration words have no
          // consumer if cancellation selects RESULT below, and the next
          // accepted command initializes all of them. Keep their recurrence
          // off the same-cycle ABORT control path without delaying ABORT.
          if (butterfly_q==255) begin
            if (stage_q==9) begin
              // Final stage has no next iteration, including on cancellation.
            end else begin
              half_q<=half_q<<1; step_q<=step_q>>1; butterfly_q<=0;
              base_q<=0; k_q<=0; twiddle_q<=0;
            end
          end else begin
            butterfly_q<=butterfly_q+8'd1;
            if (k_q==half_q-9'd1) begin base_q<=base_q+(half_q<<1); k_q<=0; twiddle_q<=0; end
            else begin k_q<=k_q+9'd1; twiddle_q<=twiddle_q+step_q[7:0]; end
          end
          if (cancel_q || abort_i) begin status_o<=1; state_q<=RESULT; end
          else if (butterfly_q==255) begin
            if (stage_q==9) begin result_bank_o<=!source_bank_q; state_q<=RESULT; end
            else begin
              source_bank_q<=!source_bank_q; stage_q<=stage_q+4'd1;
              state_q<=ADDRESS;
            end
          end else begin
            state_q<=ADDRESS;
          end
        end
        RESULT: if (done_ready_i) state_q<=IDLE;
        default: begin status_o<=2; state_q<=RESULT; end
      endcase
    end
  end
endmodule
