`timescale 1ns/1ps

// Operates on complete 40-code feature frames. The output carries source-frame
// identity through quiet gaps; model history restoration belongs to its consumer.
module kws_quiet_frame_gate #(
  parameter int FIFO_DEPTH = 4,
  parameter int WARM_FRAMES = 217,
  parameter int TAIL_FRAMES = 50
) (
  input  logic clk_i, rst_ni, flush_i,
  input  logic input_valid_i,
  output logic input_ready_o,
  input  logic [63:0] input_data_i,
  input  logic input_last_i,
  input  logic [31:0] input_frame_i,
  // Sample on the first beat. Override levels are low, hysteresis, high, invalid.
  input  logic input_override_i,
  input  logic [1:0] input_activity_i,
  input  logic signed [13:0] threshold_on_i, threshold_off_i,
  output logic output_valid_o,
  input  logic output_ready_i,
  output logic [63:0] output_data_o,
  output logic output_first_o, output_last_o,
  output logic [31:0] output_frame_o,
  output logic output_restore_o,
  output logic sleeping_o, error_o, pending_o,
  output logic [31:0] skipped_frames_o, kept_frames_o, restore_requests_o
);
  localparam int PTR_BITS = (FIFO_DEPTH > 1) ? $clog2(FIFO_DEPTH) : 1;
  localparam int COUNT_BITS = $clog2(FIFO_DEPTH+1);
  localparam int WARM_BITS = (WARM_FRAMES > 0) ? $clog2(WARM_FRAMES+1) : 1;
  localparam int TAIL_BITS = (TAIL_FRAMES > 0) ? $clog2(TAIL_FRAMES+1) : 1;
  localparam logic [1:0] LOW = 2'd0, HYSTERESIS = 2'd1, HIGH = 2'd2;

  logic [319:0] assembled_q;
  logic [2:0] input_beat_q, output_beat_q;
  logic complete_q, override_q;
  logic [1:0] override_activity_q, activity;
  logic [31:0] expected_frame_q, assembled_frame_q;
  logic signed [13:0] beat_sum, score_q, threshold_on_q, threshold_off_q;
  logic [WARM_BITS-1:0] warm_count_q;
  logic [TAIL_BITS-1:0] tail_count_q;

  logic [319:0] fifo_data_q [0:FIFO_DEPTH-1];
  logic [31:0] fifo_frame_q [0:FIFO_DEPTH-1];
  logic fifo_restore_q [0:FIFO_DEPTH-1];
  logic [PTR_BITS-1:0] write_q, read_q;
  logic [COUNT_BITS-1:0] count_q;
  logic input_fire, output_fire, pop, push, classify, in_warmup, keep;
  logic bad_beat, bad_config;

  function automatic logic [PTR_BITS-1:0] next_pointer(input logic [PTR_BITS-1:0] ptr);
    return (ptr == PTR_BITS'(FIFO_DEPTH-1)) ? '0 : ptr+1'b1;
  endfunction

  always_comb begin
    beat_sum = '0;
    for (int lane=0; lane<8; lane++) begin
      beat_sum += $signed({{6{input_data_i[lane*8+7]}}, input_data_i[lane*8+:8]});
    end
    if (override_q) activity = override_activity_q;
    else if (score_q >= threshold_on_q) activity = HIGH;
    else if (score_q < threshold_off_q) activity = LOW;
    else activity = HYSTERESIS;
  end

  assign input_ready_o = rst_ni && !flush_i && !error_o && !complete_q;
  assign input_fire = input_valid_i && input_ready_o;
  assign bad_beat = input_frame_i != expected_frame_q || input_last_i != (input_beat_q == 3'd4) ||
                    (input_beat_q == 3'd4 && input_frame_i == 32'hffffffff);
  assign bad_config = (input_beat_q == 0) &&
      (input_override_i ? input_activity_i == 2'd3 : threshold_off_i > threshold_on_i);

  assign output_valid_o = rst_ni && !flush_i && count_q != 0;
  assign output_fire = output_valid_o && output_ready_i;
  assign output_first_o = output_beat_q == 0;
  assign output_last_o = output_beat_q == 3'd4;
  assign output_data_o = fifo_data_q[read_q][int'(output_beat_q)*64+:64];
  assign output_frame_o = fifo_frame_q[read_q];
  assign output_restore_o = fifo_restore_q[read_q];
  assign pop = output_fire && output_last_o;
  assign pending_o = (input_beat_q != 0) || complete_q || (count_q != 0);

  assign in_warmup = warm_count_q < WARM_BITS'(WARM_FRAMES);
  assign keep = in_warmup || (sleeping_o ? (activity == HIGH) :
                    ((activity != LOW) || (tail_count_q < TAIL_BITS'(TAIL_FRAMES))));
  // Drops need no FIFO space. An accepted voice frame stays in the assembly
  // slot while the FIFO is full and can move on the same edge as a pop.
  assign classify = complete_q && (!keep || count_q < COUNT_BITS'(FIFO_DEPTH) || pop);
  assign push = classify && keep;

  always_ff @(posedge clk_i) begin
    if (input_fire && !bad_beat && !bad_config) begin
      assembled_q[int'(input_beat_q)*64+:64] <= input_data_i;
    end
    if (push && !flush_i && rst_ni) begin
      fifo_data_q[write_q] <= assembled_q;
      fifo_frame_q[write_q] <= assembled_frame_q;
      fifo_restore_q[write_q] <= sleeping_o;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni || flush_i) begin
      input_beat_q <= '0;
      output_beat_q <= '0;
      expected_frame_q <= '0;
      assembled_frame_q <= '0;
      score_q <= '0;
      threshold_on_q <= '0;
      threshold_off_q <= '0;
      override_q <= 1'b0;
      override_activity_q <= LOW;
      complete_q <= 1'b0;
      write_q <= '0;
      read_q <= '0;
      count_q <= '0;
      warm_count_q <= '0;
      tail_count_q <= '0;
      sleeping_o <= 1'b0;
      error_o <= 1'b0;
      skipped_frames_o <= '0;
      kept_frames_o <= '0;
      restore_requests_o <= '0;
    end else begin
      if (input_fire) begin
        if (bad_beat || bad_config) error_o <= 1'b1;
        else begin
          if (input_beat_q == 0) begin
            score_q <= beat_sum;
            assembled_frame_q <= input_frame_i;
            threshold_on_q <= threshold_on_i;
            threshold_off_q <= threshold_off_i;
            override_q <= input_override_i;
            override_activity_q <= input_activity_i;
          end else score_q <= score_q + beat_sum;
          if (input_last_i) begin
            input_beat_q <= '0;
            expected_frame_q <= expected_frame_q + 1'b1;
            complete_q <= 1'b1;
          end else input_beat_q <= input_beat_q + 1'b1;
        end
      end

      if (classify) begin
        complete_q <= 1'b0;
        if (in_warmup) warm_count_q <= warm_count_q + 1'b1;
        if (keep) begin
          if (in_warmup || activity != LOW) tail_count_q <= '0;
          else tail_count_q <= tail_count_q + 1'b1;
          kept_frames_o <= kept_frames_o + 1'b1;
          if (sleeping_o) restore_requests_o <= restore_requests_o + 1'b1;
          sleeping_o <= 1'b0;
        end else begin
          skipped_frames_o <= skipped_frames_o + 1'b1;
          sleeping_o <= 1'b1;
        end
      end

      if (push) write_q <= next_pointer(write_q);
      if (output_fire) output_beat_q <= output_last_o ? '0 : output_beat_q + 1'b1;
      if (pop) read_q <= next_pointer(read_q);
      case ({push, pop})
        2'b10: count_q <= count_q + 1'b1;
        2'b01: count_q <= count_q - 1'b1;
        default: ;
      endcase
    end
  end
endmodule
