`timescale 1ns/1ps
// Explicit 16-bit extraction, both source slots retired, selected slot published.
// Configuration remains stable throughout a session. Drain discards only words
// not yet offered to PCM; an already offered word holds until accepted.
module kws_pcm_format_adapter (
  input logic clk_i,rst_ni,begin_i,drain_i,
  input logic [31:0] expected_seq_i,
  input logic channel_i,high_half_i,
  input logic valid_i,output logic ready_o,input logic [64:0] data_i,
  output logic pcm_valid_o,input logic pcm_ready_i,output logic [15:0] pcm_o,
  output logic fault_o,output logic [31:0] slots_o,samples_o,
  output logic idle_o
);
  logic pending_q,channel_q,fault_q;
  logic [15:0] pcm_q;
  logic bad;
  assign bad=(data_i[64:33]!=expected_seq_i)||(data_i[32]!=channel_q);
  assign ready_o=rst_ni&&!begin_i&&(!pending_q||pcm_ready_i);
  assign pcm_valid_o=rst_ni&&pending_q;
  assign pcm_o=pcm_q;
  assign fault_o=fault_q;
  assign idle_o=!pending_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin pending_q<=0;channel_q<=0;fault_q<=0;slots_o<=0;samples_o<=0;pcm_q<=0;end
    else if(begin_i) begin
      // Caller can begin only with idle_o and an empty, drained FIFO.
      pending_q<=0;channel_q<=0;fault_q<=0;slots_o<=0;samples_o<=0;
    end else begin
      if(pcm_valid_o&&pcm_ready_i) begin pending_q<=0;samples_o<=samples_o+32'd1;end
      if(valid_i&&ready_o) begin
        slots_o<=slots_o+32'd1;channel_q<=!channel_q;
        if(bad) fault_q<=1;
        if(!drain_i&&!fault_q&&!bad&&data_i[32]==channel_i) begin
          pending_q<=1;pcm_q<=high_half_i?data_i[31:16]:data_i[15:0];
        end
      end
    end
  end
endmodule
