// SOC_CHANGE BEGIN F045_B001 | source lines 1-70 | annotated lines 3-72 | base insertion anchor after line 0
// SOC_CHANGE NOTE F045_B001 | Capture finite or continuous I2S frames and complete STOP only after pending words drain.
// Finite managed I2S receiver. Snapshot budget is stable until ARM acknowledgement.
// WS changes one serial sample before the MSB; only a complete left frame starts capture.
module i2s_rx_lifecycle (
 input logic sck_i, rstn_i, sd_i, ws_i,
 input logic arm_toggle_i, stop_i, fifo_empty_i, drain_ack_i,
 input logic [31:0] budget_i,
 input logic continuous_i,
 input logic [31:0] seq_i,
 output logic channel_o,
 output logic [31:0] seq_o,
 output logic arm_ack_o, stopped_o, fault_o, drain_toggle_o, drained_o,
 output logic [63:0] produced_o,
 output logic [31:0] data_o,
 output logic valid_o,
 input logic ready_i
);
 logic [1:0] arm_sync, stop_sync, drain_ack_sync;
 logic drain_toggle, drain_sent;
 logic ws_old, capturing, waiting, continuous;
 logic [5:0] bits_left;
 logic [31:0] shift_word, remaining;
 logic ack, stopped, fault, valid, channel;
 logic [31:0] seq;
 assign channel_o=channel;
 assign seq_o=seq;
 logic [31:0] data;
 logic [63:0] produced;
 assign arm_ack_o=ack;
 assign drain_toggle_o=drain_toggle;
 assign drained_o=drain_sent && drain_ack_sync[1]==drain_toggle;
 assign stopped_o=stopped;
 assign fault_o=fault;
 assign produced_o=produced;
 assign data_o=data;
 assign valid_o=valid;
 always_ff @(posedge sck_i or negedge rstn_i) begin
  if(!rstn_i) begin arm_sync<=0; stop_sync<=0; drain_ack_sync<=0; end
  else begin drain_ack_sync<={drain_ack_sync[0],drain_ack_i}; arm_sync<={arm_sync[0],arm_toggle_i}; stop_sync<={stop_sync[0],stop_i}; end
 end
 always_ff @(posedge sck_i or negedge rstn_i) begin
  if(!rstn_i) begin
   channel<=0; seq<=0; continuous<=0; ws_old<=0; capturing<=0; waiting<=0; bits_left<=0; shift_word<=0;
   remaining<=0; drain_toggle<=0; drain_sent<=1; ack<=0; stopped<=1; fault<=0; valid<=0; data<=0; produced<=0;
  end else begin
   ws_old<=ws_i;
   if(valid && ready_i) begin valid<=0; channel<=!channel; end
   // Count is frozen by stopped before this completion request. No runtime FIFO reset.
   if(stopped && !valid && fifo_empty_i && !drain_sent) begin
    drain_toggle<=!drain_toggle; drain_sent<=1;
   end
   if(arm_sync[1]!=ack) begin
    ack<=arm_sync[1]; drain_sent<=0; stopped<=0; fault<=0; produced<=0;
    channel<=0; seq<=seq_i; continuous<=continuous_i; remaining<=budget_i; waiting<=1; capturing<=0; bits_left<=0; shift_word<=0;
   end else if(!stopped) begin
    if(stop_sync[1]) begin stopped<=1; waiting<=0; capturing<=0; end
    else if(waiting) begin
     if(ws_old && !ws_i) begin waiting<=0; capturing<=1; bits_left<=32; shift_word<=0; end
    end else if(capturing) begin
     shift_word<={shift_word[30:0],sd_i};
     if(bits_left==1) begin
      if(valid && !ready_i) begin fault<=1; stopped<=1; capturing<=0; end
      else begin
       data<={shift_word[30:0],sd_i}; valid<=1; produced<=produced+64'd1;
       if(!continuous) remaining<=remaining-1; bits_left<=32;
       if(!continuous && remaining==1) begin stopped<=1; capturing<=0; end
      end
     end else bits_left<=bits_left-1;
    end
   end
  end
 end
endmodule
// SOC_CHANGE END F045_B001 | annotated lines 3-72
