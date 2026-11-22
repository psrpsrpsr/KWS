`timescale 1ns/1ps

module kws_quiet_protocol_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  `include "rtl/kws/stream/kws_stream_profile.svh"

  localparam logic [5:0] PREFLIGHT_START=6'd1, PREFLIGHT_WAIT=6'd2, FRAME_WAIT=6'd3;

  logic clk=0, rst_n=0;
  always #5 clk=~clk;
  logic start_valid=0, start_ready, stop=0, abort=0, busy;
  logic done_valid, done_ready=0;
  logic [5:0] phase;
  logic [7:0] status;
  logic [31:0] session=0, done_session, frames, decisions;
  logic [255:0] image_hash=STREAM_IMAGE_SHA256;
  logic param_valid=0, param_ready, param_commit;
  logic [1:0] param_bank=0;
  logic [8:0] param_row=0;
  logic [127:0] param_data=0;
  logic [127:0] parameters [512];
  logic input_valid=0, input_ready, input_last=0;
  logic [31:0] input_frame=0;
  logic [1:0] activity=0;
  logic sleeping, output_valid;
  logic [31:0] restores;
  integer tests=0, preflight_edges=0, restore_writes=0;
  string fixture, param_file;

  kws_npu_stream_top #(.QUIET_ENABLE(1'b1)) u_dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(1'b0),
    .start_valid_i(start_valid), .start_ready_o(start_ready), .session_id_i(session),
    .model_ready_i(1'b1), .model_image_sha256_i(image_hash),
    .stop_i(stop), .abort_i(abort), .busy_o(busy), .phase_o(phase),
    .done_valid_o(done_valid), .done_ready_i(done_ready), .status_o(status),
    .session_id_o(done_session), .frames_committed_o(frames), .decisions_o(decisions),
    .input_valid_i(input_valid), .input_ready_o(input_ready), .input_data_i(64'd0),
    .input_last_i(input_last), .input_frame_i(input_frame),
    .output_valid_o(output_valid), .output_ready_i(1'b1),
    .weight_load_valid_i(1'b0), .weight_load_bank_i(2'd0), .weight_load_row_i(9'd0),
    .weight_load_data_i(32'd0), .weight_load_strb_i(4'd0),
    .parameter_load_valid_i(param_valid), .parameter_load_ready_o(param_ready),
    .parameter_load_bank_i(param_bank), .parameter_load_row_i(param_row),
    .parameter_load_data_i(param_data), .parameter_load_commit_o(param_commit),
    .lut_load_valid_i(1'b0), .lut_load_addr_i(12'd0), .lut_load_data_i(8'd0),
    .macro_compute_ready_i(1'b1), .macro_acc_out_i('0), .macro_acc_valid_i(1'b0),
    .macro_global_ready_i(1'b1), .macro_global_done_i(1'b0),
    .macro_err_valid_i(1'b0), .macro_err_code_i(4'd0),
    .quiet_override_i(1'b1), .quiet_activity_i(activity), .quiet_sleeping_o(sleeping),
    .quiet_restores_o(restores)
  );

  always @(posedge clk) if (rst_n) begin
    if (phase==PREFLIGHT_START || phase==PREFLIGHT_WAIT) begin
      preflight_edges=preflight_edges+1;
      if (input_ready) $fatal(1,"opt-in ingress opens before preflight approval");
    end
    if (u_dut.cmd_valid || output_valid || u_dut.restore_commit)
      $fatal(1,"negative protocol test started computation or committed a restore");
    if (u_dut.restore_owner && u_dut.s_wr_valid && u_dut.s_wr_ready)
      restore_writes=restore_writes+1;
  end

  task automatic load_parameters;
    for (int bank=0;bank<4;bank++) begin
      param_file=$sformatf("%s/model/param_bank%0d.mem",fixture,bank);
      $readmemh(param_file,parameters);
      for (int row=0;row<512;row++) begin
        @(negedge clk);
        param_valid=1;param_bank=2'(bank);param_row=9'(row);param_data=parameters[row];
        if ((^param_data)===1'bx) $fatal(1,"unknown parameter bank %0d row %0d",bank,row);
        do @(posedge clk); while (!param_ready);
        @(negedge clk);
        if (!param_commit) $fatal(1,"parameter write did not commit");
        param_valid=0;
      end
    end
  endtask

  task automatic start_session(input bit expect_ready);
    @(negedge clk);
    session=session+1;
    start_valid=1;
    do @(posedge clk); while (!start_ready);
    @(negedge clk);
    start_valid=0;
    if (expect_ready) begin
      while (!input_ready && !done_valid) @(negedge clk);
      if (!input_ready || phase!=FRAME_WAIT) $fatal(1,"preflight did not open ingress, status=%h",status);
    end
  endtask

  task automatic beat(input logic [31:0] frame_id,input bit last);
    @(negedge clk);
    input_valid=1;input_frame=frame_id;input_last=last;
    do @(posedge clk); while (!input_ready);
    @(negedge clk);
    input_valid=0;
  endtask

  task automatic check_done(input logic [7:0] code);
    while (!done_valid) @(negedge clk);
    repeat (3) begin
      if (status!==code || done_session!==session || frames!==0 || decisions!==0 ||
          input_ready || restores!==0)
        $fatal(1,"terminal session=%0d code=%h expected=%h frames=%0d",session,status,code,frames);
      @(negedge clk);
    end
    done_ready=1;
    @(negedge clk);
    done_ready=0;
    if (busy) $fatal(1,"controller did not release completed session");
    tests=tests+1;
  endtask

  task automatic enter_sleep;
    // Exercise end-of-tail and the real wake/restore FSM without evaluating
    // 267 preceding network frames. The complete-packet classifier still runs.
    force u_dut.g_quiet.u_gate.warm_count_q=8'd217;
    force u_dut.g_quiet.u_gate.tail_count_q=6'd50;
    activity=2'd0;
    for (int n=0;n<5;n++) beat(0,n==4);
    while (!sleeping) @(negedge clk);
    release u_dut.g_quiet.u_gate.warm_count_q;
    release u_dut.g_quiet.u_gate.tail_count_q;
  endtask

  task automatic prepare_wake;
    enter_sleep();
    activity=2'd2;
    for (int n=0;n<5;n++) beat(1,n==4);
    while (u_dut.g_quiet.restore_state_q!=2'd2) @(negedge clk);
  endtask

  initial begin
    if (!$value$plusargs("FIXTURE=%s",fixture)) $fatal(1,"FIXTURE required");
    repeat (3) @(negedge clk);
    rst_n=1;
    load_parameters();

    image_hash='0;
    start_session(0);
    check_done(8'h01);
    image_hash=STREAM_IMAGE_SHA256;

    start_session(1);
    beat(0,1);
    check_done(8'h04);

    start_session(1);
    beat(1,0);
    check_done(8'h04);

    start_session(1);
    beat(0,0);
    beat(0,0);
    stop=1;
    @(negedge clk);
    stop=0;
    check_done(8'h04);

    start_session(1);
    beat(0,0);
    abort=1;
    @(negedge clk);
    abort=0;
    input_valid=1;
    input_frame=0;
    repeat (4) begin
      #1;
      if (input_ready) $fatal(1,"ingress reopened after a one-cycle ABORT");
      @(negedge clk);
    end
    input_valid=0;
    check_done(8'h02);

    start_session(1);
    enter_sleep();
    stop=1;
    @(negedge clk);
    stop=0;
    check_done(8'h00);

    start_session(1);
    prepare_wake();
    force u_dut.s_wr_error=1'b1;
    @(negedge clk);
    release u_dut.s_wr_error;
    check_done(8'h05);

    start_session(1);
    prepare_wake();
    abort=1;
    @(negedge clk);
    abort=0;
    #1;
    if (input_ready) $fatal(1,"ingress reopened after ABORT during restore");
    check_done(8'h02);

    if (tests!=8 || preflight_edges==0 || restore_writes!=2)
      $fatal(1,"missing directed protocol coverage");
    $display("kws_quiet_protocol_tb PASS sessions=%0d preflight_edges=%0d partial_restore_writes=%0d",
      tests,preflight_edges,restore_writes);
    $finish;
  end
  initial begin
    #3000000;
    $fatal(1,"protocol watchdog session=%0d phase=%0d status=%h",session,phase,status);
  end
endmodule
