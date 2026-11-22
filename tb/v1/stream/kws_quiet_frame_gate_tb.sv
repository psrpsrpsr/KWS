`timescale 1ns/1ps

module kws_quiet_frame_gate_tb;
  localparam logic [1:0] LOW = 2'd0, MID = 2'd1, HIGH = 2'd2;
  logic clk=0, rst_n=0, flush=0;
  always #5 clk = ~clk;
  logic input_valid=0, input_ready, input_last=0, input_override=0;
  logic [63:0] input_data='0;
  logic [31:0] input_frame='0;
  logic [1:0] input_activity=LOW;
  logic output_valid, output_ready=1, output_first, output_last, output_restore;
  logic [63:0] output_data;
  logic [31:0] output_frame;
  logic sleeping, error, pending;
  logic [31:0] skipped, kept, restore_requests;
  int unsigned next_frame=0, expected_writes=0, expected_reads=0, expected_beat=0;
  int unsigned checks=0, held_cycles=0;
  logic [31:0] expected_ids [0:511];
  logic [63:0] expected_data [0:511];
  logic expected_restore [0:511];
  logic held=0;
  logic [98:0] held_beat;

  kws_quiet_frame_gate dut (
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .input_valid_i(input_valid),.input_ready_o(input_ready),.input_data_i(input_data),
    .input_last_i(input_last),.input_frame_i(input_frame),
    .input_override_i(input_override),.input_activity_i(input_activity),
    .threshold_on_i(14'sd40),.threshold_off_i(-14'sd120),
    .output_valid_o(output_valid),.output_ready_i(output_ready),.output_data_o(output_data),
    .output_first_o(output_first),.output_last_o(output_last),.output_frame_o(output_frame),
    .output_restore_o(output_restore),.sleeping_o(sleeping),.error_o(error),.pending_o(pending),
    .skipped_frames_o(skipped),.kept_frames_o(kept),.restore_requests_o(restore_requests)
  );

  task automatic check(input bit ok, input string label);
    checks++;
    if (!ok) $fatal(1,"QUIET GATE: %s @%0t", label, $time);
  endtask

  always @(posedge clk) begin
    if (!rst_n || flush) held = 1'b0;
    else begin
      if (held) begin
        check(output_valid && {output_first,output_last,output_restore,output_frame,output_data}
              === held_beat,"stalled output payload and markers changed");
        held_cycles++;
      end
      held = output_valid && !output_ready;
      if (held) held_beat = {output_first,output_last,output_restore,output_frame,output_data};
      if (output_valid && output_ready) begin
        check(expected_reads<expected_writes,"unexpected output");
        check(output_frame===expected_ids[expected_reads],"out-of-order source frame");
        check(output_data===expected_data[expected_reads],"incorrect feature beat");
        check(output_restore===expected_restore[expected_reads],"unexpected restore tag");
        check(output_first===(expected_beat==0) && output_last===(expected_beat==4),"bad beat framing");
        if (expected_beat==4) begin expected_reads++; expected_beat=0; end
        else expected_beat++;
      end
    end
  end

  task automatic send_frame(input logic signed [7:0] sample, input bit want_kept,
      input bit want_restore=0, input bit override_mode=0, input logic [1:0] activity=LOW);
    if (want_kept) begin
      expected_ids[expected_writes]=next_frame;
      expected_data[expected_writes]={8{sample}};
      expected_restore[expected_writes]=want_restore;
      expected_writes++;
    end
    for (int beat=0; beat<5; beat++) begin
      @(negedge clk);
      input_valid=1'b1;
      input_frame=next_frame;
      input_data={8{sample}};
      input_last=(beat==4);
      input_override=override_mode;
      input_activity=activity;
      do @(posedge clk); while (!input_ready);
    end
    @(negedge clk);
    input_valid=1'b0;
    next_frame++;
  endtask

  task automatic wait_idle();
    for (int i=0; pending && i<90; i++) @(negedge clk);
    check(!pending,"gate failed to drain");
    check(!error,"unexpected input failure");
    check(expected_reads==expected_writes,"missing kept feature output");
    check(kept==expected_writes,"kept frame counter");
  endtask

  task automatic clear_gate();
    @(negedge clk); flush=1'b1;
    @(negedge clk); flush=1'b0;
    next_frame=0;
    expected_writes=0;
    expected_reads=0;
    expected_beat=0;
    #1;
    check(!pending && !error && !sleeping && kept==0 && skipped==0 && restore_requests==0,
          "flush did not clear session state");
  endtask

  initial begin
    repeat (4) @(negedge clk);
    rst_n=1'b1;
    // -4 maps to sum -160, -3 to -120 (exact off), +1 to 40 (exact on).
    repeat (217) send_frame(-8'sd4,1);
    repeat (49) send_frame(-8'sd4,1);
    send_frame(8'sd1,1);
    repeat (50) send_frame(-8'sd4,1);
    send_frame(-8'sd3,1);
    repeat (50) send_frame(-8'sd4,1);
    send_frame(8'sd1,1);
    wait_idle();
    check(!sleeping && skipped==0 && restore_requests==0,"49/50 tails must not sleep");

    repeat (50) send_frame(-8'sd4,1);
    send_frame(-8'sd4,0);
    send_frame(-8'sd3,0);
    wait_idle();
    check(sleeping && skipped==2,"first drop after 50 low frames, hysteresis keeps sleep");
    send_frame(8'sd1,1,1);
    send_frame(8'sd1,1);
    wait_idle();
    check(!sleeping && restore_requests==1,"one restore on threshold equality wake");

    // Fill the four-entry FIFO with the last four tail frames. A low and then
    // a band frame can still be dropped. The actual wake must be held whole
    // in the assembly slot until space becomes available.
    repeat (46) send_frame(-8'sd4,1,0,1,LOW);
    wait_idle();
    output_ready=0;
    repeat (4) send_frame(-8'sd4,1,0,1,LOW);
    send_frame(-8'sd4,0,0,1,LOW);
    send_frame(-8'sd4,0,0,1,MID);
    repeat (2) @(negedge clk);
    check(input_ready && sleeping && skipped==4,"full output FIFO must accept quiet drops");
    send_frame(-8'sd4,1,1,1,HIGH);
    repeat (4) @(negedge clk);
    check(!input_ready && pending && restore_requests==1,"full FIFO must hold complete wake frame");
    output_ready=1;
    wait_idle();
    check(!sleeping && restore_requests==2 && held_cycles>0,"queued wake after a stalled tail");

    @(negedge clk);
    input_valid=1; input_frame=next_frame+1; input_last=0; input_override=0;
    @(negedge clk);
    input_valid=0;
    check(error && !input_ready,"reject source frame gap");
    clear_gate();
    @(negedge clk);
    input_valid=1; input_frame=0; input_last=1;
    @(negedge clk);
    input_valid=0;
    check(error && !input_ready,"reject early last");
    clear_gate();
    send_frame(-8'sd4,1);
    wait_idle();
    $display("QUIET FRAME GATE PASS checks=%0d stalled_edges=%0d", checks, held_cycles);
    $finish;
  end

  initial begin
    #100000;
    $fatal(1,"QUIET FRAME GATE timeout");
  end
endmodule
